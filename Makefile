TARGET := iphone:clang:latest:15.0
ARCHS := arm64
THEOS_PACKAGE_SCHEME := rootless

TWEAK_NAME := SwiftNetworkExt
SwiftNetworkExt_FILES := Tweak.xm
SwiftNetworkExt_FRAMEWORKS := Foundation CoreLocation UIKit QuartzCore SystemConfiguration
SwiftNetworkExt_LIBRARIES := substrate
SwiftNetworkExt_PRIVATE_FRAMEWORKS := MobileWiFi

include $(THEOS)/makefiles/common.mk
include $(THEOS_MAKE_PATH)/tweak.mk
