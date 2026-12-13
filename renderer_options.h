// Metal renderer options FIFA 19 uses on every host.
#pragma once

#include <cstdlib>
#include <string>

namespace fifa19 {

// Where the app's Background shader compilation switch starts. On is the renderer's own default:
// new shaders build behind the game, and until one is ready a draw may wait, be left out or go
// through a stand-in. Off compiles each new shader before its first draw, which pauses that frame
// but never draws it wrong.
inline constexpr bool kBackgroundByDefault = true;

// Call before the app initializes, so the driver sees it; options already in REX_METAL_OPTIONS
// are kept and come after, so they can override these.
inline void ConfigureShaders(bool background = kBackgroundByDefault) {
  std::string options = "--async_shader_compilation=";
  options += background ? "true" : "false";
  if (const char* given = std::getenv("REX_METAL_OPTIONS"); given && *given) {
    options += std::string(" ") + given;
  }
  setenv("REX_METAL_OPTIONS", options.c_str(), 1);
}

}  // namespace fifa19
