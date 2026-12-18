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

# AppScope.app: the SwiftUI app wrapped in a bundle, ad-hoc signed.
# (Developer ID signing and notarization come with the release milestone.)
VERSION := $(shell sed -n 's/.*version = "\(.*\)".*/\1/p' Sources/AppScopeKit/Version.swift)
APP := build/AppScope.app

# Brand artwork (icon sizes, .icns, SVG mark and wordmarks), drawn by branding/make-brand.swift.
brand:
	mkdir -p build
	swiftc branding/make-brand.swift -o build/make-brand
	build/make-brand branding
	iconutil -c icns branding/AppIcon.iconset -o branding/AppIcon.icns

app:
	swift build -c release --product AppScopeApp
	rm -rf $(APP)
	mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/Resources
	cp .build/release/AppScopeApp $(APP)/Contents/MacOS/AppScope
	cp branding/AppIcon.icns $(APP)/Contents/Resources/AppIcon.icns
	sed 's/__VERSION__/$(VERSION)/g' Packaging/Info.plist > $(APP)/Contents/Info.plist
	codesign --force --sign - $(APP)
	@echo "Built $(APP)"

run-app: app
	open $(APP)

clean:
	swift package clean
	rm -rf build
