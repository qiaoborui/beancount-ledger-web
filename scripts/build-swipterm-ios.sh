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
#
# LEDGERCORE_MACCATALYST=1 adds arm64 Mac Catalyst slices to all three
# frameworks. SwiptermKit publishes macOS slices but no Catalyst ones; the C
# objects of the macOS slices are re-marked as Catalyst objects
# (scripts/retag-maccatalyst-objects.py). Those, not iOS objects compiled for
# Catalyst, because the VM picks its JIT memory scheme by TARGET_OS_OSX: on a
# Mac a MAP_JIT region (com.apple.security.cs.allow-jit under the hardened
# runtime), where the iOS scheme wants a debugger attached on 26 and later.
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

CATALYST="${LEDGERCORE_MACCATALYST:-}"
CATALYST_MIN_VERSION=17.0
retag_catalyst() {
  python3 "$ROOT/scripts/retag-maccatalyst-objects.py" "$CATALYST_MIN_VERSION" \
    "$(xcrun --sdk iphoneos --show-sdk-version)" "$@"
}

# 2. The C objects of each slice, as libvmm.a where libswipterm's cgo looks
#    (build/macosx for Mac Catalyst, which gomobile builds as GOOS=darwin).
#    Each entry is slice:sdk:published slice.
vmm_slices=(ios-arm64:iphoneos:ios-arm64 ios-arm64-simulator:iphonesimulator:ios-arm64-simulator)
if [[ "$CATALYST" == "1" ]]; then
  vmm_slices+=(ios-arm64-maccatalyst:macosx:macos-arm64)
fi
for triple in "${vmm_slices[@]}"; do
  IFS=: read -r slice sdk published <<<"$triple"
  archive="$BUILD/published/LibSwipterm.xcframework/$published/LibSwipterm.framework/LibSwipterm"
  work="$BUILD/objects/$slice"
  rm -rf "$work" && mkdir -p "$work"
  (cd "$work" && ar x "$archive")
  members=$(ar t "$archive" | grep -E '\.(c|S)\.o$|^initramfs\.o$')
  if [[ "$sdk" == "macosx" ]]; then
    (cd "$work" && retag_catalyst $members)
  fi
  mkdir -p "$SOURCE/build/$sdk"
  rm -f "$SOURCE/build/$sdk/libvmm.a"
  (cd "$work" && xcrun libtool -static -no_warning_for_no_symbols -o "$SOURCE/build/$sdk/libvmm.a" $members)
done

# 3. LedgerCore with libswipterm on its Go runtime.
SWIPTERMKIT_ROOT="$SOURCE" bash "$ROOT/scripts/build-ledgercore-xcframework.sh"
LEDGERCORE="$ROOT/server/.build/ledgercore/LedgerCore.xcframework"

# A Mac Catalyst framework is a versioned bundle: its files go in Versions/A,
# with the usual symlinks at the top.
catalyst_bundle() {
  local framework="$1" name="$2" entry
  mkdir -p "$framework/Versions/A/Resources"
  for entry in "$name" Headers Modules; do
    mv "$framework/$entry" "$framework/Versions/A/"
  done
  mv "$framework/Info.plist" "$framework/Versions/A/Resources/"
  ln -s A "$framework/Versions/Current"
  for entry in "$name" Headers Modules Resources; do
    ln -s "Versions/Current/$entry" "$framework/$entry"
  done
}
# The Info.plist of a Catalyst slice: the published macOS one, for iOS 17.
catalyst_plist() {
  local plist="$1"
  plutil -remove LSMinimumSystemVersion "$plist" 2>/dev/null || true
  plutil -replace MinimumOSVersion -string "$CATALYST_MIN_VERSION" "$plist"
}

# 4. LibSwipterm: the C objects and the bind's headers for libswipterm.
for triple in "${vmm_slices[@]}"; do
  IFS=: read -r slice sdk published <<<"$triple"
  framework="$BUILD/slices/$slice/LibSwipterm.framework"
  rm -rf "$framework" && mkdir -p "$framework/Headers" "$framework/Modules"
  cp "$SOURCE/build/$sdk/libvmm.a" "$framework/LibSwipterm"
  headers="$LEDGERCORE/$slice/LedgerCore.framework/Headers"
  [[ -f "$headers/Libswipterm.objc.h" ]] || { echo "LedgerCore's $slice slice has no libswipterm headers" >&2; exit 1; }
  cp "$headers"/{Libswipterm.objc.h,Universe.objc.h,ref.h} "$framework/Headers/"
  if [[ "$sdk" == "macosx" ]]; then
    cp "$BUILD/published/LibSwipterm.xcframework/$published/LibSwipterm.framework/Resources/Info.plist" "$framework/"
    catalyst_plist "$framework/Info.plist"
  else
    cp "$BUILD/published/LibSwipterm.xcframework/$slice/LibSwipterm.framework/Info.plist" "$framework/"
  fi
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
  if [[ "$sdk" == "macosx" ]]; then
    catalyst_bundle "$framework" LibSwipterm
  fi
done
libswipterm_frameworks=()
for triple in "${vmm_slices[@]}"; do
  libswipterm_frameworks+=(-framework "$BUILD/slices/${triple%%:*}/LibSwipterm.framework")
done
xcodebuild -create-xcframework "${libswipterm_frameworks[@]}" \
  -output "$FRAMEWORKS/LibSwipterm.xcframework" >/dev/null

# LibSwiptermKernel for Mac Catalyst: its macOS slice, re-marked.
if [[ "$CATALYST" == "1" ]]; then
  kernel="$FRAMEWORKS/LibSwiptermKernel.xcframework"
  published="$kernel/macos-arm64/LibSwiptermKernel.framework"
  framework="$BUILD/slices/ios-arm64-maccatalyst/LibSwiptermKernel.framework"
  work="$BUILD/objects/kernel-maccatalyst"
  rm -rf "$framework" "$work" && mkdir -p "$framework" "$work"
  (cd "$work" && ar x "$published/LibSwiptermKernel")
  members=$(ar t "$published/LibSwiptermKernel" | grep -v '^__\.SYMDEF')
  (cd "$work" && retag_catalyst $members)
  (cd "$work" && xcrun libtool -static -no_warning_for_no_symbols -o "$framework/LibSwiptermKernel" $members)
  cp -R "$published/Headers/" "$framework/Headers"
  cp -R "$published/Modules/" "$framework/Modules"
  cp "$published/Resources/Info.plist" "$framework/Info.plist"
  catalyst_plist "$framework/Info.plist"
  catalyst_bundle "$framework" LibSwiptermKernel
  kernel_frameworks=()
  for slice in ios-arm64 ios-arm64-simulator macos-arm64; do
    kernel_frameworks+=(-framework "$kernel/$slice/LibSwiptermKernel.framework")
  done
  xcodebuild -create-xcframework "${kernel_frameworks[@]}" -framework "$framework" \
    -output "$BUILD/LibSwiptermKernel.xcframework" >/dev/null
  rm -rf "$kernel"
  mv "$BUILD/LibSwiptermKernel.xcframework" "$kernel"
fi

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
