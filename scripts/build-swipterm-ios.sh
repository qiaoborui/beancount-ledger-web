#!/usr/bin/env bash
# Build the App's built-in Linux engine, SwiptermKit, so that it shares one Go
# runtime with LedgerCore.
#
# SwiptermKit's published LibSwipterm.xcframework is a static gomobile archive:
# its C virtual machine plus a Go package (libswipterm, the guest's user-space
# network stack) with a Go runtime of its own. LedgerCore is a gomobile archive
# too, and two Go runtimes linked into one binary crash at launch (their cgo
# entry points collide). So this script
#
#   1. fetches SwiptermKit's source and its two published binary frameworks at
#      the pinned release, checking the binaries' SHA-256;
#   2. keeps only the C objects of LibSwipterm (the virtual machine, its
#      decompressors and the guest initramfs) as libvmm.a;
#   3. builds LedgerCore with libswipterm bound into it
#      (SWIPTERMKIT_ROOT, scripts/build-ledgercore-xcframework.sh), so the
#      network stack runs on LedgerCore's Go runtime and links against libvmm;
#   4. assembles a C-only LibSwipterm.xcframework carrying the Objective-C
#      headers of that bind, and points the source checkout's Package.swift at
#      it, for project.yml to use as a local package.
#
# LibSwiptermKernel (the Linux kernel, built for the App and run natively) has
# no Go in it and is used as published. Device and arm64 simulator only.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD="$ROOT/server/.build/swipterm-ios"
if [[ -z "${DEVELOPER_DIR:-}" && -d "/Applications/Xcode-beta.app/Contents/Developer" ]]; then
  export DEVELOPER_DIR="/Applications/Xcode-beta.app/Contents/Developer"
fi

SWIPTERMKIT_TAG=0.2.2026120804
SWIPTERMKIT_BINARY_TAG=binary.b5c4478e10b3
LIBSWIPTERM_SHA256=696058db22d4052f45a321d1fd4cdb937f4539b414ef519f2e9b09d4167a61e8
LIBSWIPTERM_KERNEL_SHA256=b257c5e38fc9f3b4650fcdaede7ef918ab527837d01e2dd4d1153e166cec104b
SOURCE="$BUILD/SwiptermKit"
BINARIES="https://github.com/swipt-automation/SwiptermKit/releases/download/$SWIPTERMKIT_BINARY_TAG"

mkdir -p "$BUILD/downloads"
if [[ ! -d "$SOURCE/.git" ]] || [[ "$(git -C "$SOURCE" describe --tags --exact-match 2>/dev/null)" != "$SWIPTERMKIT_TAG" ]]; then
  rm -rf "$SOURCE"
  git clone --quiet --depth 1 --branch "$SWIPTERMKIT_TAG" https://github.com/swipt-automation/SwiptermKit.git "$SOURCE"
fi

fetch() {
  local name="$1" hash="$2"
  if [[ ! -f "$BUILD/downloads/$name" ]]; then
    curl --fail --location --retry 3 --silent --show-error "$BINARIES/$name" -o "$BUILD/downloads/$name.partial"
    mv "$BUILD/downloads/$name.partial" "$BUILD/downloads/$name"
  fi
  echo "$hash  $BUILD/downloads/$name" | shasum -a 256 --check --quiet
}
fetch LibSwipterm.xcframework.zip "$LIBSWIPTERM_SHA256"
fetch LibSwiptermKernel.xcframework.zip "$LIBSWIPTERM_KERNEL_SHA256"

FRAMEWORKS="$SOURCE/Frameworks"
rm -rf "$BUILD/published" "$FRAMEWORKS"
mkdir -p "$BUILD/published" "$FRAMEWORKS"
unzip -q "$BUILD/downloads/LibSwipterm.xcframework.zip" -d "$BUILD/published"
unzip -q "$BUILD/downloads/LibSwiptermKernel.xcframework.zip" -d "$FRAMEWORKS"

# 2. The C objects of each slice, as libvmm.a where libswipterm's cgo looks.
for pair in ios-arm64:iphoneos ios-arm64-simulator:iphonesimulator; do
  slice="${pair%%:*}" sdk="${pair##*:}"
  archive="$BUILD/published/LibSwipterm.xcframework/$slice/LibSwipterm.framework/LibSwipterm"
  work="$BUILD/objects/$slice"
  rm -rf "$work" && mkdir -p "$work"
  (cd "$work" && ar x "$archive")
  members=$(ar t "$archive" | grep -E '\.(c|S)\.o$|^initramfs\.o$')
  mkdir -p "$SOURCE/build/$sdk"
  rm -f "$SOURCE/build/$sdk/libvmm.a"
  (cd "$work" && xcrun libtool -static -no_warning_for_no_symbols -o "$SOURCE/build/$sdk/libvmm.a" $members)
done

# 3. LedgerCore with libswipterm on its Go runtime.
SWIPTERMKIT_ROOT="$SOURCE" bash "$ROOT/scripts/build-ledgercore-xcframework.sh"
LEDGERCORE="$ROOT/server/.build/ledgercore/LedgerCore.xcframework"

# 4. LibSwipterm: the C objects and the bind's headers for libswipterm.
for pair in ios-arm64:iphoneos ios-arm64-simulator:iphonesimulator; do
  slice="${pair%%:*}" sdk="${pair##*:}"
  framework="$BUILD/slices/$slice/LibSwipterm.framework"
  rm -rf "$framework" && mkdir -p "$framework/Headers" "$framework/Modules"
  cp "$SOURCE/build/$sdk/libvmm.a" "$framework/LibSwipterm"
  headers="$LEDGERCORE/$slice/LedgerCore.framework/Headers"
  [[ -f "$headers/Libswipterm.objc.h" ]] || { echo "LedgerCore's $slice slice has no libswipterm headers" >&2; exit 1; }
  cp "$headers"/{Libswipterm.objc.h,Universe.objc.h,ref.h} "$framework/Headers/"
  cp "$BUILD/published/LibSwipterm.xcframework/$slice/LibSwipterm.framework/Info.plist" "$framework/"
  cat > "$framework/Headers/LibSwipterm.h" <<'EOF'
#ifndef __LibSwipterm_FRAMEWORK_H__
#define __LibSwipterm_FRAMEWORK_H__
#include "Libswipterm.objc.h"
#include "Universe.objc.h"
#endif
EOF
  cat > "$framework/Modules/module.modulemap" <<'EOF'
framework module "LibSwipterm" {
    header "ref.h"
    header "Libswipterm.objc.h"
    header "Universe.objc.h"
    header "LibSwipterm.h"
    export *
}
EOF
done
xcodebuild -create-xcframework \
  -framework "$BUILD/slices/ios-arm64/LibSwipterm.framework" \
  -framework "$BUILD/slices/ios-arm64-simulator/LibSwipterm.framework" \
  -output "$FRAMEWORKS/LibSwipterm.xcframework" >/dev/null

# The checkout's package, on the frameworks built here.
python3 - "$SOURCE/Package.swift" <<'EOF'
import re, sys
path = sys.argv[1]
text = open(path).read()
for name in ("LibSwipterm", "LibSwiptermKernel"):
    text, count = re.subn(
        r'\.binaryTarget\(\s*name: "%s",.*?\)' % name,
        '.binaryTarget(name: "%s", path: "Frameworks/%s.xcframework")' % (name, name),
        text, flags=re.S)
    assert count == 1, name
open(path, "w").write(text)
EOF
# Its licence goes into the App's licence folder (build-linux-ios.sh makes it).
mkdir -p "$ROOT/server/.build/linux-ios/licenses"
cp "$SOURCE/LICENSE" "$ROOT/server/.build/linux-ios/licenses/SwiptermKit-LICENSE"
printf '%s\n' "$SOURCE"
