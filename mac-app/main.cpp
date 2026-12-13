// Windowed macOS host for the same translated code, for testing without a phone.

#include <rex/app/title_app.h>

#include "generated/default/fifa19_init.h"
#include "renderer_options.h"

class Fifa19App : public rex::app::TitleApp {
 public:
  Fifa19App() : TitleApp("fifa19", kPPCImageConfig) {
    // FIFA19_BACKGROUND_SHADERS=1 or 0 stands for the switch in the iOS app's settings.
    const char* background = std::getenv("FIFA19_BACKGROUND_SHADERS");
    fifa19::ConfigureShaders(background ? *background == '1' : fifa19::kBackgroundByDefault);
  }
};

REX_TITLE_APP(Fifa19App)
