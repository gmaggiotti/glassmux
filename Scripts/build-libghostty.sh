#!/usr/bin/env bash
# Builds libghostty for the Linux app from a pinned Ghostty commit.
#
# libghostty-spm (the macOS package) has no Linux build, so we build the
# library ourselves. The pins below must match the Ghostty commit that
# project.yml's libghostty-spm version wraps (see ARCHITECTURE.md): bump
# both platforms in the same change.
#
# Ghostty's embedded API doesn't support Linux, so we carry a small patch
# (patches/ghostty/*.patch, applied in order). See ARCHITECTURE.md.
#
# Output: vendor/libghostty-linux/{lib/libghostty.so,include/ghostty.h,share/}.
# Re-running is cheap: it skips work whose output is already there.
set -euo pipefail

GHOSTTY_COMMIT=56de3f0f6786a3ff4f971d075a28f73409212983
ZIG_VERSION=0.17.1
declare -A ZIG_SHA256=(
  [x86_64]=3581863e3cbcfd0fce0efc682ce7e9e93da96668a977791d356a26d2a7e9b17a
  [aarch64]=a1546d5646eb184437918d6635ca6b762a0e889eac09cef720ee7a1ed3fe7795
)
# Zig compiling Ghostty is memory hungry: a Debug build peaks around 3 GB
# with 2 jobs, but ReleaseFast runs one LLVM step of over 10 GB, enough to
# get a busy desktop OOM-killed. Override with JOBS=n and OPTIMIZE=mode.
JOBS=${JOBS:-2}
OPTIMIZE=${OPTIMIZE:-Debug}
# Not Zig's default, the building machine's own CPU: CI caches the library
# and reuses it on runners with older CPUs, where it died with an illegal
# instruction. CPU=native is faster to run, on this machine only.
CPU=${CPU:-baseline}

root=$(cd "$(dirname "$0")/.." && pwd)
vendor=$root/vendor
out=$vendor/libghostty-linux
stamp=$out/.stamp
patches=("$root"/patches/ghostty/*.patch)
want="$GHOSTTY_COMMIT $OPTIMIZE $CPU $(cat "${patches[@]}" | sha256sum | cut -c1-16)"

if [[ -f $stamp && $(cat "$stamp") == "$want" ]]; then
  echo "libghostty $GHOSTTY_COMMIT ($OPTIMIZE) is already built in $out"
  exit 0
fi

arch=$(uname -m)
if [[ -z ${ZIG_SHA256[$arch]:-} ]]; then
  echo "error: no pinned Zig for architecture $arch" >&2
  exit 1
fi

# Zig, pinned and checksummed.
zig_dir=$vendor/zig-$arch-linux-$ZIG_VERSION
if [[ ! -x $zig_dir/zig ]]; then
  mkdir -p "$vendor"
  tarball=$vendor/zig-$ZIG_VERSION.tar.xz
  echo "Downloading Zig $ZIG_VERSION..."
  curl -fsSL -o "$tarball" \
    "https://ziglang.org/download/$ZIG_VERSION/zig-$arch-linux-$ZIG_VERSION.tar.xz"
  echo "${ZIG_SHA256[$arch]}  $tarball" | sha256sum -c --quiet
  tar -xJf "$tarball" -C "$vendor"
  rm "$tarball"
fi
zig=$zig_dir/zig

# Ghostty source at the pinned commit (shallow).
src=$vendor/ghostty-src
if [[ ! -d $src/.git ]]; then
  git init -q "$src"
  git -C "$src" remote add origin https://github.com/ghostty-org/ghostty.git
fi
if [[ $(git -C "$src" rev-parse -q --verify HEAD 2>/dev/null) != "$GHOSTTY_COMMIT" ]]; then
  echo "Fetching Ghostty $GHOSTTY_COMMIT..."
  git -C "$src" fetch -q --depth 1 origin "$GHOSTTY_COMMIT"
  git -C "$src" checkout -q --detach FETCH_HEAD
fi

[[ ${FETCH_ONLY:-} == 1 ]] && exit 0

# vendor/ghostty-src is a scratch checkout: reset it so patches apply to
# pristine source every time.
git -C "$src" reset -q --hard "$GHOSTTY_COMMIT"
git -C "$src" clean -qfd
for patch in "${patches[@]}"; do
  echo "Applying $(basename "$patch")..."
  git -C "$src" apply "$patch"
done

echo "Building libghostty ($OPTIMIZE, $JOBS jobs)..."
(cd "$src" && "$zig" build -Dapp-runtime=none -Doptimize="$OPTIMIZE" -Dcpu="$CPU" \
  -j"$JOBS" --summary failures)

rm -rf "$out"
mkdir -p "$out/lib" "$out/include"
cp "$src/zig-out/lib/ghostty-internal.so" "$out/lib/libghostty.so"
cp "$src/zig-out/include/ghostty.h" "$out/include/ghostty.h"
# Resources libghostty looks for at runtime: share/ghostty (themes, shell
# integration) and share/terminfo, which Ghostty expects as its sibling.
mkdir -p "$out/share"
cp -R "$src/zig-out/share/ghostty" "$src/zig-out/share/terminfo" "$out/share/"
echo "$want" > "$stamp"
echo "Built $out/lib/libghostty.so"
