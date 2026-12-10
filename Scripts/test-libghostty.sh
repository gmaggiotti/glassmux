#!/usr/bin/env bash
# Checks our Linux libghostty patch headlessly: frames arrive, and the CPU
# fallback works. Needs vendor/libghostty-linux (make bootstrap).
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
lib=$root/vendor/libghostty-linux
if [[ ! -f $lib/lib/libghostty.so ]]; then
  echo "✗ $lib not built"
  echo "  → make bootstrap"
  exit 1
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
# Any C compiler: Swift's Linux toolchain brings clang, but not always `cc`.
compiler=${CC:-$(command -v cc || command -v clang || command -v gcc || true)}
if [[ -z $compiler ]]; then
  echo "✗ no C compiler (cc, clang or gcc)"
  echo "  → sudo apt install gcc"
  exit 1
fi
"$compiler" -std=c11 -Wall -Wextra -Werror -I"$lib/include" "$root/Scripts/libghostty-smoke.c" \
  -L"$lib/lib" -Wl,-rpath,"$lib/lib" -lghostty -o "$tmp/smoke"
# Run in an empty home so the shell it starts can't touch the user's files.
HOME=$tmp XDG_CONFIG_HOME=$tmp/config "$tmp/smoke"
echo "✓ libghostty smoke test passed"
