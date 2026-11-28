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

# ".noindex" keeps Spotlight from listing every intermediate Glassmux.app.
DERIVED := build/DerivedData.noindex
APP := $(DERIVED)/Build/Products/Debug/Glassmux.app
XCODEBUILD := xcodebuild -project glassmux.xcodeproj -scheme Glassmux -destination 'platform=macOS,arch=arm64' -derivedDataPath $(DERIVED)

.PHONY: project build run app dmg icon clean release

## Generate glassmux.xcodeproj from project.yml.
project:
	xcodegen generate --quiet

## Build the app (Debug).
build: project
	$(XCODEBUILD) -configuration Debug build -quiet

## Build and launch the app.
run: build
	open $(APP)

RELEASE_APP := $(DERIVED)/Build/Products/Release/Glassmux.app
VERSION := $(shell /usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' App/Info.plist 2>/dev/null || echo 0.0.0)

## Build an optimized Glassmux.app into build/release (ad-hoc signed).
app: project
	$(XCODEBUILD) -configuration Release build -quiet
	rm -rf build/release && mkdir -p build/release
	cp -R $(RELEASE_APP) build/release/
	@echo "built build/release/Glassmux.app ($(VERSION))"

## Package build/release/Glassmux.app as an unsigned DMG with an Applications link.
dmg: app
	rm -rf build/dmg && mkdir -p build/dmg
	cp -R build/release/Glassmux.app build/dmg/
	ln -s /Applications build/dmg/Applications
	hdiutil create -volname "Glassmux $(VERSION)" -srcfolder build/dmg -ov -format UDZO \
		build/Glassmux-$(VERSION).dmg -quiet
	rm -rf build/dmg
	@echo "built build/Glassmux-$(VERSION).dmg"

## Regenerate the placeholder app icon.
icon:
	swift Scripts/make-icon.swift

## Delete all build outputs (apps, DMG, Xcode's build folder).
clean:
	rm -rf build

## Publish a GitHub release for the current version: builds the DMG, writes
## its checksum, and uploads both with that version's CHANGELOG section as
## notes. Needs the GitHub CLI (brew install gh; gh auth login) and main pushed.
release: dmg
	cd build && shasum -a 256 Glassmux-$(VERSION).dmg > Glassmux-$(VERSION).dmg.sha256
	awk '/^## $(VERSION) /{on=1; next} /^## /{on=0} on' CHANGELOG.md > build/release-notes.md
	gh release create v$(VERSION) build/Glassmux-$(VERSION).dmg build/Glassmux-$(VERSION).dmg.sha256 \
		--title "Glassmux $(VERSION)" --notes-file build/release-notes.md --target main
