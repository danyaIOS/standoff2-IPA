TARGET := iphone:clang:latest:14.0
ARCHS := arm64 arm64e

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = SilentEye
SilentEye_FILES = src/main.mm src/game.mm src/esp.mm src/menu.mm src/aim.mm src/antiban.mm src/signatures.mm src/dumper.mm
SilentEye_CFLAGS = -fobjc-arc -O2 -fvisibility=hidden -std=c++17 -Isrc
SilentEye_FRAMEWORKS = Foundation UIKit CoreGraphics QuartzCore
SilentEye_LDFLAGS = -dead_strip
SilentEye_INSTALL_PATH = /usr/lib

include $(THEOS_MAKE_PATH)/tweak.mk
