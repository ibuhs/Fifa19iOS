#pragma once

#import <UIKit/UIKit.h>

#include <string>
#include <vector>

void AppendGraphicsPreferences(std::vector<std::string>& arguments);
UIView* CreateGameSettingsPanel(BOOL showHUD, void (^setHUDVisible)(BOOL), BOOL fillAvailable,
                                BOOL fill, BOOL (^setFill)(BOOL), void (^close)(void));
