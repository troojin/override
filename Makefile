TARGET := iphone:clang:latest:14.0
ARCHS = arm64
INSTALL_TARGET_PROCESSES = SpringBoard

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = ModMenu

ModMenu_FILES = Tweak.xm OverrideMenu.mm ModMenuView.mm
ModMenu_FRAMEWORKS = UIKit Foundation CoreGraphics
ModMenu_CFLAGS = -fobjc-arc

include $(THEOS_MAKE_PATH)/tweak.mk
