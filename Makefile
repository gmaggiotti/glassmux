# glassmux — native macOS app (docs/MAC_APP_PLAN.md), and its Linux port
# (docs/LINUX_APP_PLAN.md). build, run and check pick the platform.

# Recipes use bash features (pipefail); Linux's /bin/sh is often dash.
SHELL := /bin/bash

# With only the Command Line Tools installed (no Xcode.app), SwiftPM can't
# find the swift-testing macro plugin on its own; point it there.
CLT_TESTING_PLUGINS := /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing
SWIFT_TEST_FLAGS := $(if $(filter /Library/Developer/CommandLineTools,$(shell xcode-select -p 2>/dev/null)),-Xswiftc -plugin-path -Xswiftc $(CLT_TESTING_PLUGINS))

.PHONY: bootstrap test test-libghostty core lint format check smoke

## Check the toolchain needed to build the app.
bootstrap:
	@Scripts/bootstrap.sh

## Build GlassmuxCore (no Xcode needed).
core:
	swift build

## Run GlassmuxCore unit tests (no Xcode needed).
test:
	swift test $(SWIFT_TEST_FLAGS)

## Linux: check the patched libghostty headlessly (needs make bootstrap).
test-libghostty:
	@Scripts/test-libghostty.sh

SWIFT_SOURCES := App Sources Tests Scripts Linux Package.swift

## Check formatting and style with swift-format (ships with Xcode); see .swift-format.
lint:
	swift format lint --strict --recursive --parallel $(SWIFT_SOURCES)

## Rewrite the sources in place to satisfy `make lint`.
format:
	swift format --in-place --recursive --parallel $(SWIFT_SOURCES)

# ".noindex" keeps Spotlight from listing every intermediate Glassmux.app.
DERIVED := build/DerivedData.noindex
APP := $(DERIVED)/Build/Products/Debug/Glassmux.app
XCODEBUILD := xcodebuild -project glassmux.xcodeproj -scheme Glassmux -destination 'platform=macOS,arch=arm64' -derivedDataPath $(DERIVED)

.PHONY: project build run app dmg signed-dmg icon clean release-check release

## Generate glassmux.xcodeproj from project.yml.
project:
	xcodegen generate --quiet

ifeq ($(shell uname -s),Linux)

# The Linux targets exist in Package.swift only with this set (see there).
LINUX_APP := GLASSMUX_LINUX_APP=1
LINUX_BIN := .build/debug/GlassmuxLinux
# SwiftPM's own warnings about GTK's pkg-config flags and swift-cross-ui's
# unused GTK 3 target. Not from our code; see ARCHITECTURE.md. Swift 6.2
# prints them without the package name.
KNOWN_SWIFTPM_WARNINGS := ^warning: ('(glassmux|swift-cross-ui)': )?(prohibited flag|you may be able to install gtk\+-3\.0)

## Build the Linux app (Debug), and the glassmux CLI its agents and hooks
## call, which it finds next to itself. Needs make bootstrap first.
build:
	$(LINUX_APP) swift build --product GlassmuxLinux
	$(LINUX_APP) swift build --product glassmux

## What CI runs on Linux: tests, lint, the libghostty check, and a build of
## everything that fails on any compiler warning.
check: test lint test-libghostty
	@mkdir -p build
	set -o pipefail; $(LINUX_APP) swift build --build-tests 2>&1 | tee build/check.log
	@if grep 'warning:' build/check.log | grep -Ev "$(KNOWN_SWIFTPM_WARNINGS)" | grep -q .; then \
		echo "✗ build has warnings (see above)"; exit 1; fi
	@echo "✓ make check passed"

## Launch the built Linux app headlessly and check a terminal works
## (Xvfb and software rendering when there's no display, as in CI).
smoke: build
	Scripts/smoke-linux.sh

## Build and launch the Linux app.
run: build
	$(LINUX_BIN)

else

## Build the app (Debug).
build: project
	$(XCODEBUILD) -configuration Debug build -quiet

## What CI runs: tests, lint, and a Debug build that fails on any warning.
## With -quiet, xcodebuild prints only warnings and errors, so any line
## containing "warning:" fails the check (AGENTS.md asks for zero warnings).
check: test lint project
	@mkdir -p build
	set -o pipefail; $(XCODEBUILD) -configuration Debug build -quiet 2>&1 | tee build/check.log
	@if grep -q 'warning:' build/check.log; then echo "✗ build has warnings (see above)"; exit 1; fi
	@echo "✓ make check passed"

## Build and launch the app.
run: build
	open $(APP)

endif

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

SIGN_IDENTITY ?= Developer ID Application
NOTARY_PROFILE ?= glassmux-notary
# Kept apart from `make dmg`'s output, so neither can overwrite the other.
SIGNED := build/signed
SIGNED_DMG := $(SIGNED)/Glassmux-$(VERSION).dmg
NOTARIZE := xcrun notarytool submit --keychain-profile "$(NOTARY_PROFILE)" --wait

## Build a Developer ID signed, notarized and stapled DMG in build/signed.
## Uploads the app and the DMG to Apple. If Apple rejects one there is no
## ticket, so stapling fails and stops the build.
signed-dmg: app
	rm -rf $(SIGNED) && mkdir -p $(SIGNED)/dmg
	ditto build/release/Glassmux.app $(SIGNED)/dmg/Glassmux.app
	codesign --force --options runtime --timestamp --sign "$(SIGN_IDENTITY)" \
		$(SIGNED)/dmg/Glassmux.app/Contents/MacOS/glassmux-cli
	codesign --force --options runtime --timestamp --entitlements App/Glassmux.entitlements \
		--sign "$(SIGN_IDENTITY)" $(SIGNED)/dmg/Glassmux.app
	codesign --verify --deep --strict $(SIGNED)/dmg/Glassmux.app
	ditto -c -k --keepParent $(SIGNED)/dmg/Glassmux.app $(SIGNED)/app.zip
	$(NOTARIZE) $(SIGNED)/app.zip
	xcrun stapler staple $(SIGNED)/dmg/Glassmux.app
	ln -s /Applications $(SIGNED)/dmg/Applications
	hdiutil create -volname "Glassmux $(VERSION)" -srcfolder $(SIGNED)/dmg -ov -format UDZO $(SIGNED_DMG) -quiet
	codesign --force --timestamp --sign "$(SIGN_IDENTITY)" $(SIGNED_DMG)
	$(NOTARIZE) $(SIGNED_DMG)
	xcrun stapler staple $(SIGNED_DMG)
	spctl -a -t exec $(SIGNED)/dmg/Glassmux.app
	spctl -a -t open --context context:primary-signature $(SIGNED_DMG)
	rm -rf $(SIGNED)/dmg $(SIGNED)/app.zip
	@echo "built $(SIGNED_DMG) (signed and notarized)"

## Refuse to release anything but pushed, unpublished source, before the slow
## build: the DMG should match its tag, and a published version is never replaced.
release-check:
	@test -z "$$(git status --porcelain)" || { echo "✗ uncommitted changes: commit them first"; exit 1; }
	@git fetch --quiet origin main
	@test "$$(git rev-parse HEAD)" = "$$(git rev-parse FETCH_HEAD)" || { echo "✗ HEAD isn't origin/main: push or pull first"; exit 1; }
	@grep -qF 'CFBundleShortVersionString: "$(VERSION)"' project.yml || { echo "✗ App/Info.plist is stale: run make project"; exit 1; }
	@grep -q '^## $(VERSION) ' CHANGELOG.md || { echo "✗ CHANGELOG.md has no $(VERSION) section: add one"; exit 1; }
	@gh auth status >/dev/null 2>&1 || { echo "✗ not logged in to GitHub: run gh auth login"; exit 1; }
	@if gh release view v$(VERSION) >/dev/null 2>&1; then echo "✗ v$(VERSION) is already published: bump the version in project.yml"; exit 1; fi

## Publish a GitHub release for the current version: builds the signed DMG,
## writes its checksum, and uploads both with that version's CHANGELOG section
## as notes. Needs the GitHub CLI (brew install gh; gh auth login) and main pushed.
release: release-check
	$(MAKE) signed-dmg
	cd $(SIGNED) && shasum -a 256 Glassmux-$(VERSION).dmg > Glassmux-$(VERSION).dmg.sha256
	awk '/^## $(VERSION) /{on=1; next} /^## /{on=0} on' CHANGELOG.md > build/release-notes.md
	gh release create v$(VERSION) $(SIGNED_DMG) $(SIGNED_DMG).sha256 \
		--title "Glassmux $(VERSION)" --notes-file build/release-notes.md --target main
	cp $(SIGNED_DMG) $(SIGNED)/Glassmux.dmg
	gh release upload v$(VERSION) $(SIGNED)/Glassmux.dmg
