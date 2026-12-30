ARCHS = arm64 arm64e
TARGET = iphone:clang:latest:15.0
include $(THEOS)/makefiles/common.mk

TWEAK_NAME = JiBoThermal
JiBoThermal_FILES = Src/Tweak.x
JiBoThermal_CFLAGS = -fobjc-arc -Wno-error -Wno-deprecated-declarations
JiBoThermal_FRAMEWORKS = UIKit QuartzCore IOKit Foundation
# notify_* 在 libsystem 里已有，但显式声明更稳（不额外加 -l，避免低版本找不到）
JiBoThermal_PRIVATE_FRAMEWORKS =
include $(THEOS_MAKE_PATH)/tweak.mk

SUBPROJECTS += Prefs
include $(THEOS_MAKE_PATH)/aggregate.mk
