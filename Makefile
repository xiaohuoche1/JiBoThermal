ARCHS = arm64 arm64e
TARGET = iphone:clang:latest:15.0
include $(THEOS)/makefiles/common.mk
TWEAK_NAME = JiBoThermal
JiBoThermal_FILES = Src/Tweak.x
JiBoThermal_CFLAGS = -fobjc-arc -Wno-error
JiBoThermal_FRAMEWORKS = UIKit QuartzCore IOKit
include $(THEOS_MAKE_PATH)/tweak.mk
SUBPROJECTS += Prefs
include $(THEOS_MAKE_PATH)/aggregate.mk
