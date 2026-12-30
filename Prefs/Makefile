ARCHS = arm64 arm64e
TARGET = iphone:clang:latest:15.0
include $(THEOS)/makefiles/common.mk

BUNDLE_NAME = JiBoThermalPrefs
JiBoThermalPrefs_FILES = Prefs.m
JiBoThermalPrefs_INSTALL_PATH = /Library/PreferenceBundles
JiBoThermalPrefs_FRAMEWORKS = UIKit QuartzCore IOKit Foundation
JiBoThermalPrefs_CFLAGS = -fobjc-arc -Wno-error -Wno-deprecated-declarations
# Preferences 是私有框架，SDK 没有存根：运行时由设置 App 提供
JiBoThermalPrefs_LDFLAGS = -undefined dynamic_lookup
include $(THEOS_MAKE_PATH)/bundle.mk
