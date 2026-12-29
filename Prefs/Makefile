ARCHS = arm64 arm64e
TARGET = iphone:clang:latest:15.0
include $(THEOS)/makefiles/common.mk
BUNDLE_NAME = JiBoThermalPrefs
JiBoThermalPrefs_FILES = Prefs.m
JiBoThermalPrefs_INSTALL_PATH = /Library/PreferenceBundles
JiBoThermalPrefs_FRAMEWORKS = UIKit QuartzCore
JiBoThermalPrefs_PRIVATE_FRAMEWORKS = Preferences
JiBoThermalPrefs_CFLAGS = -fobjc-arc
include $(THEOS_MAKE_PATH)/bundle.mk
