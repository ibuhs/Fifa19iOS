#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import <UIKit/UIKit.h>

#include <algorithm>
#include <array>
#include <atomic>
#include <chrono>
#include <cstring>
#include <format>
#include <thread>

#include <rex/apu/audio_driver.h>
#include <rex/driver_module.h>
#include <rex/driver_registration.h>
#include <rex/logging/log_category.h>

namespace {

using namespace rex;
using namespace rex::apu;

constexpr u32 kChannels = 2;
constexpr u32 kRingFrames = 8192;
constexpr u32 kTargetFrames = 1536;
constexpr AudioUnitElement kOutputBus = 0;
using Clock = std::chrono::steady_clock;
constexpr auto kPeriod = std::chrono::nanoseconds(1'000'000'000LL * kAudioChannelSamples /
                                                  kAudioSampleRate);

class RemoteIODriver final : public IAudioDriver {
 public:
  std::string_view GetName() const override { return "remoteio"; }
  Result<void> Initialize(IDriverContext&) override { return Ok(); }
  void Shutdown() override { CloseDevice(); }

  Result<u32> OpenDevice(u32, AudioFill fill) override {
    CloseDevice();
    @autoreleasepool {
      AVAudioSession* session = AVAudioSession.sharedInstance;
      NSError* error = nil;
      if (![session setCategory:AVAudioSessionCategoryPlayback error:&error]) {
        return SessionError(error);
      }
      [session setPreferredSampleRate:kAudioSampleRate error:nullptr];
      if (![session setActive:YES error:&error]) {
        return SessionError(error);
      }
    }

    const AudioComponentDescription description{
        .componentType = kAudioUnitType_Output,
        .componentSubType = kAudioUnitSubType_RemoteIO,
        .componentManufacturer = kAudioUnitManufacturer_Apple,
    };
    const AudioComponent component = AudioComponentFindNext(nullptr, &description);
    if (!component) {
      return Err<u32>(ErrorCategory::kPlatform, "Could not find the RemoteIO audio unit");
    }
    if (const OSStatus result = AudioComponentInstanceNew(component, &unit_)) {
      return Fail("create", result);
    }

    const AudioStreamBasicDescription format{
        .mSampleRate = kAudioSampleRate,
        .mFormatID = kAudioFormatLinearPCM,
        .mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
        .mBytesPerPacket = kChannels * sizeof(f32),
        .mFramesPerPacket = 1,
        .mBytesPerFrame = kChannels * sizeof(f32),
        .mChannelsPerFrame = kChannels,
        .mBitsPerChannel = 8 * sizeof(f32),
    };
    if (const OSStatus result = AudioUnitSetProperty(unit_, kAudioUnitProperty_StreamFormat,
                                                     kAudioUnitScope_Input, kOutputBus, &format,
                                                     sizeof(format))) {
      return Fail("set the stream format", result);
    }
    const AURenderCallbackStruct callback{&RemoteIODriver::Render, this};
    if (const OSStatus result = AudioUnitSetProperty(unit_, kAudioUnitProperty_SetRenderCallback,
                                                     kAudioUnitScope_Input, kOutputBus, &callback,
                                                     sizeof(callback))) {
      return Fail("set the render callback", result);
    }
    if (const OSStatus result = AudioUnitInitialize(unit_)) {
      return Fail("initialize", result);
    }

    underruns_ = 0;
    reader_ = 0;
    writer_ = 0;
    fill_ = std::move(fill);
    for (u32 i = 0; i < kTargetFrames / kAudioChannelSamples; ++i) {
      FillPeriod();
    }
    mixer_ = std::jthread([this](std::stop_token stop) {
      auto next = Clock::now();
      while (!stop.stop_requested()) {
        // Ask the game for one 256-sample period at a time. Mixing several
        // periods in one host callback caused a title to repeat audio blocks.
        FillPeriod();
        next += kPeriod;
        if (next <= Clock::now()) {
          next = Clock::now() + kPeriod;
        }
        std::this_thread::sleep_until(next);
      }
    });
    if (const OSStatus result = AudioOutputUnitStart(unit_)) {
      return Fail("start", result);
    }
    lost_.store(false, std::memory_order_release);
    opened_at_ = Clock::now();
    ObserveSession();
    REXAPU_INFO("RemoteIO audio opened at {} Hz, {} channels", kAudioSampleRate, kChannels);
    return kChannels;
  }

  void CloseDevice() override {
    StopObservingSession();
    if (unit_) {
      AudioOutputUnitStop(unit_);
      AudioUnitUninitialize(unit_);
      AudioComponentInstanceDispose(unit_);
      unit_ = nullptr;
    }
    if (mixer_.joinable()) {
      mixer_.request_stop();
      mixer_.join();
      const u32 underruns = underruns_.load(std::memory_order_relaxed);
      if (underruns != 0) {
        REXAPU_INFO("RemoteIO had {} short output callbacks", underruns);
      }
    }
    fill_ = nullptr;
  }

  bool IsDeviceLost() const override {
    if (unit_ && lost_.load(std::memory_order_acquire)) {
      return true;
    }
    UInt32 running = false;
    UInt32 size = sizeof(running);
    return unit_ && (AudioUnitGetProperty(unit_, kAudioOutputUnitProperty_IsRunning,
                                         kAudioUnitScope_Global, 0, &running, &size) != noErr ||
                     !running);
  }

 private:
  // iOS can leave the unit "running" with an inactive session after the app returns from the
  // background, an interruption or a change of output (headphones), so nothing is heard. Report
  // the device lost then, and the audio system closes it and opens it again.
  void MarkLost(const char* reason) {
    if (!lost_.exchange(true, std::memory_order_acq_rel)) {
      REXAPU_INFO("RemoteIO reopening after {}", reason);
    }
  }

  void ObserveSession() {
    StopObservingSession();
    NSNotificationCenter* center = NSNotificationCenter.defaultCenter;
    RemoteIODriver* driver = this;
    NSMutableArray* tokens = [NSMutableArray array];
    [tokens addObject:[center addObserverForName:UIApplicationDidBecomeActiveNotification
                                          object:nil
                                           queue:nil
                                      usingBlock:^(NSNotification*) {
                                        driver->MarkLost("the app became active");
                                      }]];
    [tokens addObject:[center addObserverForName:AVAudioSessionInterruptionNotification
                                          object:nil
                                           queue:nil
                                      usingBlock:^(NSNotification* note) {
                                        const auto type = [note.userInfo[AVAudioSessionInterruptionTypeKey]
                                            unsignedIntegerValue];
                                        driver->MarkLost(type == AVAudioSessionInterruptionTypeEnded
                                                             ? "an audio interruption ended"
                                                             : "an audio interruption");
                                      }]];
    [tokens addObject:[center addObserverForName:AVAudioSessionRouteChangeNotification
                                          object:nil
                                           queue:nil
                                      usingBlock:^(NSNotification* note) {
                                        const auto reason = static_cast<AVAudioSessionRouteChangeReason>(
                                            [note.userInfo[AVAudioSessionRouteChangeReasonKey]
                                                unsignedIntegerValue]);
                                        if (reason == AVAudioSessionRouteChangeReasonCategoryChange ||
                                            Clock::now() - driver->opened_at_ < std::chrono::seconds(1)) {
                                          return;
                                        }
                                        driver->MarkLost("an audio route change");
                                      }]];
    [tokens addObject:[center addObserverForName:AVAudioSessionMediaServicesWereResetNotification
                                          object:nil
                                           queue:nil
                                      usingBlock:^(NSNotification*) {
                                        driver->MarkLost("a media services reset");
                                      }]];
    observers_ = tokens;
  }

  void StopObservingSession() {
    if (!observers_) {
      return;
    }
    for (id token in observers_) {
      [NSNotificationCenter.defaultCenter removeObserver:token];
    }
    observers_ = nil;
  }

  static Result<u32> SessionError(NSError* error) {
    NSString* description = error.localizedDescription;
    const char* message = description.UTF8String;
    return Err<u32>(ErrorCategory::kPlatform, message ? message : "Audio session failed");
  }

  Result<u32> Fail(std::string_view operation, OSStatus result) {
    CloseDevice();
    return Err<u32>(ErrorCategory::kPlatform,
                    std::format("Could not {} RemoteIO, error {}", operation, result));
  }

  void FillPeriod() {
    const u64 writer = writer_.load(std::memory_order_relaxed);
    const u64 reader = reader_.load(std::memory_order_acquire);
    if (writer - reader + kAudioChannelSamples > kTargetFrames) {
      return;
    }
    const auto offset = static_cast<size_t>(writer % kRingFrames) * kChannels;
    auto samples = std::span(ring_).subspan(offset, kAudioChannelSamples * kChannels);
    fill_(samples, kChannels);
    writer_.store(writer + kAudioChannelSamples, std::memory_order_release);
  }

  static OSStatus Render(void* user, AudioUnitRenderActionFlags*, const AudioTimeStamp*,
                         UInt32, UInt32 requested, AudioBufferList* data) {
    auto& self = *static_cast<RemoteIODriver*>(user);
    if (!data || data->mNumberBuffers != 1 || !data->mBuffers[0].mData) {
      return kAudio_ParamError;
    }
    auto& buffer = data->mBuffers[0];
    if (buffer.mDataByteSize < requested * kChannels * sizeof(f32)) {
      return kAudio_ParamError;
    }
    auto* output = static_cast<f32*>(buffer.mData);
    const u64 reader = self.reader_.load(std::memory_order_relaxed);
    const u64 writer = self.writer_.load(std::memory_order_acquire);
    const auto frames = static_cast<u32>(std::min<u64>(requested, writer - reader));
    const auto offset = static_cast<u32>(reader % kRingFrames);
    const auto first = std::min(frames, kRingFrames - offset);
    std::memcpy(output, self.ring_.data() + offset * kChannels, first * kChannels * sizeof(f32));
    std::memcpy(output + first * kChannels, self.ring_.data(),
                (frames - first) * kChannels * sizeof(f32));
    self.reader_.store(reader + frames, std::memory_order_release);
    if (frames != requested) {
      std::fill_n(output + frames * kChannels, (requested - frames) * kChannels, 0.0f);
      self.underruns_.fetch_add(1, std::memory_order_relaxed);
    }
    return noErr;
  }

  AudioUnit unit_ = nullptr;
  AudioFill fill_;
  std::array<f32, kRingFrames * kChannels> ring_{};
  std::atomic<u64> writer_{0};
  std::atomic<u64> reader_{0};
  std::atomic<u32> underruns_{0};
  std::atomic<bool> lost_{false};
  Clock::time_point opened_at_{};
  NSArray* observers_ = nil;
  std::jthread mixer_;
};

std::unique_ptr<IDriver> CreateRemoteIODriver() {
  return std::make_unique<RemoteIODriver>();
}

class RemoteIOProvider final : public IModule, public IDriverModule {
 public:
  REX_MODULE_SERVES(::rex::IDriverModule)
  std::string_view GetName() const override { return "rexapu-remoteio"; }
  Result<void> Connect(IInterfaceFactory&) override { return Ok(); }
  Result<void> Init() override { return Ok(); }
  void Shutdown() override {}
  void Disconnect() override {}
  std::span<const DriverRegistration> GetDrivers() const override {
    static constexpr std::array drivers{
        DriverRegistration{DriverType::kAudio, "remoteio", {}, &CreateRemoteIODriver}};
    return drivers;
  }
  IInterface* QueryInterface(std::string_view name, u32 version) override {
    return FindModuleInterface<IDriverModule>(*this, name, version);
  }
};

}  // namespace

REX_DECLARE_MODULE(RemoteIOProvider)
