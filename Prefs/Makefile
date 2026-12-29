ARCHS = arm64 arm64e
TARGET = iphone:clang:latest:15.0
include $(THEOS)/makefiles/common.mk
BUNDLE_NAME = JiBoThermalPrefs
JiBoThermalPrefs_FILES = Prefs.m
JiBoThermalPrefs_INSTALL_PATH = /Library/PreferenceBundles
JiBoThermalPrefs_FRAMEWORKS = UIKit QuartzCore IOKit
JiBoThermalPrefs_CFLAGS = -fobjc-arc -Wno-error
# Preferences 是私有框架，SDK 里没有它的 framework 存根：运行时由设置 App 提供，链接期用动态查找
JiBoThermalPrefs_LDFLAGS = -undefined dynamic_lookup
include $(THEOS_MAKE_PATH)/bundle.mk
