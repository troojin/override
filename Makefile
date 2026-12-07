TARGET := iphone:clang:latest:14.0
ARCHS = arm64
INSTALL_TARGET_PROCESSES = SpringBoard

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = ModMenu

ModMenu_FILES = src/Tweak.mm src/hooks/Hooks.mm src/fs/VirtualFS.mm src/runtime/OverrideNetworking.mm src/runtime/OverrideEnvAPI.mm src/runtime/OverrideEnvLib.mm src/runtime/OverrideEnvRoblox.mm src/runtime/ScriptBridge.mm src/menu/OverrideMenu.mm src/ui/ModMenuView.mm
ModMenu_FRAMEWORKS = UIKit Foundation CoreGraphics QuartzCore Security UniformTypeIdentifiers
ModMenu_CFLAGS = -fobjc-arc -Isrc

include $(THEOS_MAKE_PATH)/tweak.mk
