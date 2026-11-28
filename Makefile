# glassmux — native macOS app. See docs/MAC_APP_PLAN.md.

# With only the Command Line Tools installed (no Xcode.app), SwiftPM can't
# find the swift-testing macro plugin on its own; point it there.
CLT_TESTING_PLUGINS := /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing
SWIFT_TEST_FLAGS := $(if $(filter /Library/Developer/CommandLineTools,$(shell xcode-select -p 2>/dev/null)),-Xswiftc -plugin-path -Xswiftc $(CLT_TESTING_PLUGINS))

.PHONY: bootstrap test core

## Check the toolchain needed to build the app.
bootstrap:
	@Scripts/bootstrap.sh

## Build GlassmuxCore (no Xcode needed).
core:
	swift build

## Run GlassmuxCore unit tests (no Xcode needed).
test:
	swift test $(SWIFT_TEST_FLAGS)

DERIVED := build/DerivedData
APP := $(DERIVED)/Build/Products/Debug/Glassmux.app
XCODEBUILD := xcodebuild -project glassmux.xcodeproj -scheme Glassmux -destination 'platform=macOS,arch=arm64' -derivedDataPath $(DERIVED)

.PHONY: project build run

## Generate glassmux.xcodeproj from project.yml.
project:
	xcodegen generate --quiet

## Build the app (Debug).
build: project
	$(XCODEBUILD) -configuration Debug build -quiet

## Build and launch the app.
run: build
	open $(APP)
