#!/bin/bash
# Checks the toolchain glassmux needs, and says how to fix what's missing.
set -u
ok=1
fail() { echo "✗ $1"; echo "  → $2"; ok=0; }
pass() { echo "✓ $1"; }

# Linux (docs/LINUX_APP_PLAN.md): system packages, then libghostty, which
# Scripts/build-libghostty.sh builds from source with a pinned Zig.
if [ "$(uname -s)" = Linux ]; then
    if swift --version >/dev/null 2>&1; then
        pass "$(swift --version 2>/dev/null | grep --color=never -o 'Swift version [0-9.]*')"
    else
        fail "swift not found" "install Swift 6.2 or later from https://swift.org/install/linux"
    fi
    for tool in git curl make pkg-config; do
        if command -v "$tool" >/dev/null 2>&1; then
            pass "$tool"
        else
            fail "$tool not found" "sudo apt install $tool"
        fi
    done
    # pkg-config module → Debian/Ubuntu package.
    for pair in sqlite3:libsqlite3-dev gtk4:libgtk-4-dev egl:libegl-dev; do
        module=${pair%%:*} package=${pair#*:}
        if pkg-config --exists "$module" 2>/dev/null; then
            pass "$module $(pkg-config --modversion "$module")"
        else
            fail "$module not found" "sudo apt install $package"
        fi
    done
    [ "$ok" = 1 ] || { echo "toolchain incomplete"; exit 1; }
    "$(dirname "$0")/build-libghostty.sh" || {
        echo "✗ libghostty build failed"
        echo "  → see the output above; with little free memory, try JOBS=1"
        exit 1
    }
    echo "toolchain ready"
    exit 0
fi

# libghostty-spm needs Swift 6.2, i.e. Xcode 26 or later; the app is built
# with xcodebuild, which the Command Line Tools alone don't provide.
if xcodebuild -version >/dev/null 2>&1; then
    version=$(xcodebuild -version | awk 'NR==1 {print $2}')
    major=${version%%.*}
    if [ "$major" -ge 26 ]; then
        pass "Xcode $version"
    else
        fail "Xcode $version is too old" "install Xcode 26 or later from the App Store"
    fi
else
    fail "Xcode not found (active developer dir: $(xcode-select -p 2>/dev/null || echo none))" \
         "install Xcode from the App Store, then: sudo xcode-select -s /Applications/Xcode.app"
fi

if command -v xcodegen >/dev/null 2>&1; then
    pass "xcodegen $(xcodegen --version | awk '{print $2}')"
else
    fail "xcodegen not found" "brew install xcodegen"
fi

if command -v git >/dev/null 2>&1; then
    pass "$(git --version)"
else
    fail "git not found" "xcode-select --install"
fi

if swift --version >/dev/null 2>&1; then
    pass "$(swift --version 2>/dev/null | grep --color=never -o 'Swift version [0-9.]*')"
else
    fail "swift not found" "install Xcode (or the Command Line Tools)"
fi

[ "$ok" = 1 ] && echo "toolchain ready" || { echo "toolchain incomplete"; exit 1; }
