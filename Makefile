TARGET := iphone:clang:latest:15.0
ARCHS := arm64 arm64e

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = dclient
dclient_FILES = src/main.mm src/game.mm src/esp.mm src/menu.mm src/aim.mm src/antiban.mm src/dumper.mm src/key.mm
dclient_CFLAGS = -fobjc-arc -O2 -fvisibility=hidden -std=c++17 -Isrc
dclient_FRAMEWORKS = Foundation UIKit CoreGraphics QuartzCore Security
dclient_LDFLAGS = -dead_strip
dclient_INSTALL_PATH = /usr/lib

include $(THEOS_MAKE_PATH)/tweak.mk
