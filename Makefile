# Thin wrapper over SwiftPM. `make test` also works with only the Command Line
# Tools installed: SwiftPM doesn't add the Testing framework's search paths
# there, so we pass them ourselves. With full Xcode, plain `swift test` works.

PREFIX ?= /usr/local
DEV_DIR := $(shell xcode-select -p 2>/dev/null)

ifeq ($(notdir $(DEV_DIR)),CommandLineTools)
CLT_FW  := $(DEV_DIR)/Library/Developer/Frameworks
CLT_LIB := $(DEV_DIR)/Library/Developer/usr/lib
TEST_FLAGS := -Xswiftc -F -Xswiftc $(CLT_FW) \
              -Xlinker -F -Xlinker $(CLT_FW) \
              -Xlinker -rpath -Xlinker $(CLT_FW) \
              -Xlinker -rpath -Xlinker $(CLT_LIB)
endif

.PHONY: build release test install brand app run-app clean

build:
	swift build

release:
	swift build -c release

test:
	swift test $(TEST_FLAGS)

install: release
	install -d $(PREFIX)/bin
	install .build/release/appscope $(PREFIX)/bin/appscope

# AppScope.app: the SwiftUI app, the privileged helper (Contents/MacOS/appscope-helper and its
# launchd plist) and the CLI (Contents/Helpers/appscope). Ad-hoc signed unless SIGN_IDENTITY names
# a certificate. The helper turns on only in a build signed by team U7X9DNSQ7Z, because it answers
# only code that meets AppScopeKit's HelperIdentity.clientRequirement.
#   make app SIGN_IDENTITY="Developer ID Application: <name> (U7X9DNSQ7Z)"
VERSION := $(shell sed -n 's/.*version = "\(.*\)".*/\1/p' Sources/AppScopeKit/Version.swift)
APP := build/AppScope.app
SIGN_IDENTITY ?= -
ARCHS ?= $(shell uname -m)
ARCH_FLAGS := $(foreach a,$(ARCHS),--arch $(a))
ifeq ($(SIGN_IDENTITY),-)
SIGN_FLAGS := --force --sign -
else
SIGN_FLAGS := --force --sign "$(SIGN_IDENTITY)" --options runtime --timestamp
endif

# Brand artwork (icon sizes, .icns, SVG mark and wordmarks), drawn by branding/make-brand.swift.
brand:
	mkdir -p build
	swiftc branding/make-brand.swift -o build/make-brand
	build/make-brand branding
	iconutil -c icns branding/AppIcon.iconset -o branding/AppIcon.icns

app:
	swift build -c release $(ARCH_FLAGS) --product AppScopeApp
	swift build -c release $(ARCH_FLAGS) --product appscope
	swift build -c release $(ARCH_FLAGS) --product appscope-helper
	rm -rf $(APP)
	mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/Helpers $(APP)/Contents/Resources $(APP)/Contents/Library/LaunchDaemons
	BIN="$$(swift build -c release $(ARCH_FLAGS) --show-bin-path)" && \
	cp "$$BIN/AppScopeApp" $(APP)/Contents/MacOS/AppScope && \
	cp "$$BIN/appscope-helper" $(APP)/Contents/MacOS/appscope-helper && \
	cp "$$BIN/appscope" $(APP)/Contents/Helpers/appscope
	cp Packaging/LaunchDaemons/com.aes256.appscope.helper.plist $(APP)/Contents/Library/LaunchDaemons/
	cp branding/AppIcon.icns $(APP)/Contents/Resources/AppIcon.icns
	sed 's/__VERSION__/$(VERSION)/g' Packaging/Info.plist > $(APP)/Contents/Info.plist
	codesign $(SIGN_FLAGS) --identifier com.aes256.appscope.helper $(APP)/Contents/MacOS/appscope-helper
	codesign $(SIGN_FLAGS) --identifier com.aes256.appscope.cli $(APP)/Contents/Helpers/appscope
	codesign $(SIGN_FLAGS) $(APP)
	codesign --verify --strict $(APP)
	@echo "Built $(APP) ($(ARCHS), signed: $(SIGN_IDENTITY))"

run-app: app
	open $(APP)

clean:
	swift package clean
	rm -rf build
