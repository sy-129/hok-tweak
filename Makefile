TARGET := iphone:clang:latest:15.0
ARCHS := arm64
THEOS_PACKAGE_SCHEME := rootless

TWEAK_NAME := SwiftNetworkExt
SwiftNetworkExt_FILES := Tweak.xm fishhook.c
SwiftNetworkExt_CFLAGS := -fno-modules -Wno-deprecated-declarations
SwiftNetworkExt_FRAMEWORKS := Foundation CoreLocation UIKit QuartzCore SystemConfiguration
include $(THEOS)/makefiles/common.mk
include $(THEOS_MAKE_PATH)/tweak.mk
