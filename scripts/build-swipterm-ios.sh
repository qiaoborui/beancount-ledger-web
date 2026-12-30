#!/usr/bin/env bash
# Build the App's built-in Linux engine, SwiptermKit, so that it shares one Go
# runtime with LedgerCore.
#
# SwiptermKit's published CLibSwipterm.xcframework is a static archive: its C
# virtual machine plus a Go package (libswipterm, the guest's user-space
# network stack) with a Go runtime of its own, bound to Swift by sing-ffi.
# LedgerCore is a gomobile archive, and two Go runtimes linked into one binary
# crash at launch (their cgo entry points collide). So this script
#
#   1. fetches SwiptermKit's source and two of its published binary frameworks
#      at the pinned release, checking the binaries' SHA-256;
#   2. keeps only the C objects of CLibSwipterm (the virtual machine, its
#      decompressors and the guest initramfs) as libvmm.a;
#   3. generates the Go half of sing-ffi's bindings again, as a package
#      LedgerCore can import, and builds LedgerCore with it
#      (SWIPTERMKIT_ROOT, scripts/build-ledgercore-xcframework.sh), so the
#      network stack runs on LedgerCore's Go runtime and links against libvmm;
#   4. assembles a C-only CLibSwipterm.xcframework with the published header of
#      those bindings, and gives the source checkout a Package.swift that has
#      it and only the Linux half of SwiptermKit (its macOS containers need
#      more binaries and another package), for project.yml to use as a local
#      package.
#
# Upstream deletes old releases. When this one is gone, pin a newer tag here:
# its Package.swift has the binary tag and the checksums.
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

SWIPTERMKIT_TAG=0.2.2026122903
SWIPTERMKIT_BINARY_TAG=binary.0abfc417760d
CLIBSWIPTERM_SHA256=53daff41800997edb97a15b02fe5945d2417620e5a39aed3972ad8f4a44ce217
LIBSWIPTERM_KERNEL_SHA256=d586ec3297b25603524664a97446feeef2600dee42870ff975a14af1661115cc
SOURCE="$BUILD/SwiptermKit"
BINARIES="https://github.com/swipt-automation/SwiptermKit/releases/download/$SWIPTERMKIT_BINARY_TAG"
# By release: the archives have the same names in each.
DOWNLOADS="$BUILD/downloads/$SWIPTERMKIT_BINARY_TAG"

mkdir -p "$DOWNLOADS"
if [[ ! -d "$SOURCE/.git" ]] || [[ "$(git -C "$SOURCE" describe --tags --exact-match 2>/dev/null)" != "$SWIPTERMKIT_TAG" ]]; then
  rm -rf "$SOURCE"
  git clone --quiet --depth 1 --branch "$SWIPTERMKIT_TAG" https://github.com/swipt-automation/SwiptermKit.git "$SOURCE"
fi

fetch() {
  local name="$1" hash="$2"
  if [[ ! -f "$DOWNLOADS/$name" ]]; then
    curl --fail --location --retry 3 --silent --show-error "$BINARIES/$name" -o "$DOWNLOADS/$name.partial"
    mv "$DOWNLOADS/$name.partial" "$DOWNLOADS/$name"
  fi
  echo "$hash  $DOWNLOADS/$name" | shasum -a 256 --check --quiet
}
fetch CLibSwipterm.xcframework.zip "$CLIBSWIPTERM_SHA256"
fetch LibSwiptermKernel.xcframework.zip "$LIBSWIPTERM_KERNEL_SHA256"

FRAMEWORKS="$SOURCE/Frameworks"
# Frameworks/Sources, the Swift half of the bindings, is part of the source.
rm -rf "$BUILD/published" "$FRAMEWORKS"/*.xcframework
mkdir -p "$BUILD/published" "$FRAMEWORKS"
unzip -q "$DOWNLOADS/CLibSwipterm.xcframework.zip" -d "$BUILD/published"
unzip -q "$DOWNLOADS/LibSwiptermKernel.xcframework.zip" -d "$FRAMEWORKS"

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
  archive="$BUILD/published/CLibSwipterm.xcframework/$published/libCLibSwipterm.a"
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

# 3. LedgerCore with libswipterm on its Go runtime. sing-ffi writes the Go half
#    of its bindings as a main package, builds it and throws it away; this asks
#    its generator for the source instead, at the version SwiptermKit pins. The
#    iOS USB host, which wants root and a private framework, is left out.
bindings="$BUILD/sing-ffi"
rm -rf "$bindings"
sing_ffi="$(cd "$SOURCE" && go mod download -json github.com/sagernet/sing-ffi | python3 -c 'import json,sys; print(json.load(sys.stdin)["Dir"])')"
cp -R "$sing_ffi" "$bindings"
chmod -R u+w "$bindings"
mkdir -p "$bindings/cmd/emit-go" "$SOURCE/libswipterm/bindings"
cat > "$bindings/cmd/emit-go/main.go" <<'EOF'
package main

import (
	"context"
	"log"
	"os"

	"github.com/sagernet/sing-ffi/internal/bind"
	"github.com/sagernet/sing-ffi/internal/project"
)

func main() {
	jobs, err := project.Load(os.Args[1], project.Options{Platform: "apple", Target: "ios/arm64"})
	if err != nil {
		log.Fatal(err)
	}
	sources, err := bind.Generate(context.Background(), &jobs[0], os.Args[2:]...)
	if err != nil {
		log.Fatal(err)
	}
	if _, err = os.Stdout.Write(sources.Go); err != nil {
		log.Fatal(err)
	}
}
EOF
(cd "$bindings" && go build -o "$BUILD/emit-go" ./cmd/emit-go)
python3 - "$SOURCE/libswipterm" <<'EOF'
import json, sys
project = json.load(open(sys.argv[1] + "/ffi.json"))
project["build"].pop("tags", None)
json.dump(project, open(sys.argv[1] + "/ffi-ledger.json", "w"))
EOF
ios_go=(GOOS=ios GOARCH=arm64 CGO_ENABLED=1 "CC=xcrun --sdk iphoneos clang -target arm64-apple-ios17.0")
# The generator does not say why a dependency is missing, so have them all, and
# compiled, before it looks.
(cd "$SOURCE" && go mod download && env "${ios_go[@]}" go build ./libswipterm)
"$BUILD/emit-go" "$SOURCE/libswipterm/ffi-ledger.json" "${ios_go[@]}" > "$BUILD/bindings.go"
grep -q '^func main() {}$' "$BUILD/bindings.go" || { echo "sing-ffi's Go bindings are not what this script expects" >&2; exit 1; }
sed -e 's/^package main$/package bindings/' -e '/^func main() {}$/d' "$BUILD/bindings.go" > "$SOURCE/libswipterm/bindings/bindings.go"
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
# The Info.plist of a Catalyst slice: the kernel's macOS one, for iOS 17.
catalyst_plist() {
  local plist="$1"
  plutil -remove LSMinimumSystemVersion "$plist" 2>/dev/null || true
  plutil -replace MinimumOSVersion -string "$CATALYST_MIN_VERSION" "$plist"
}

# 4. CLibSwipterm: the C objects and the published header of the bindings. A
#    framework, though upstream publishes a bare library, so that its module map
#    cannot clash with another package's.
for triple in "${vmm_slices[@]}"; do
  IFS=: read -r slice sdk published <<<"$triple"
  framework="$BUILD/slices/$slice/CLibSwipterm.framework"
  header="$BUILD/published/CLibSwipterm.xcframework/$published/Headers/CLibSwipterm.h"
  # Every function the Swift half calls must be in the Go half built above.
  missing="$(comm -23 \
    <(grep -oE 'ffi_LibSwipterm_[A-Za-z0-9_]+' "$header" | sort -u) \
    <(sed -n 's,^//export ,,p' "$SOURCE/libswipterm/bindings/bindings.go" | sort -u))"
  [[ -z "$missing" ]] || { echo "The Go bindings lack: $missing" >&2; exit 1; }
  rm -rf "$framework" && mkdir -p "$framework/Headers" "$framework/Modules"
  cp "$SOURCE/build/$sdk/libvmm.a" "$framework/CLibSwipterm"
  cp "$header" "$framework/Headers/"
  kernel_slice="$FRAMEWORKS/LibSwiptermKernel.xcframework/$published/LibSwiptermKernel.framework"
  if [[ "$sdk" == "macosx" ]]; then
    cp "$kernel_slice/Resources/Info.plist" "$framework/"
    catalyst_plist "$framework/Info.plist"
  else
    cp "$kernel_slice/Info.plist" "$framework/"
  fi
  plutil -replace CFBundleExecutable -string CLibSwipterm "$framework/Info.plist"
  plutil -replace CFBundleName -string CLibSwipterm "$framework/Info.plist"
  plutil -replace CFBundleIdentifier -string io.swipt.CLibSwipterm "$framework/Info.plist"
  cat > "$framework/Modules/module.modulemap" <<'EOF'
framework module CLibSwipterm {
    header "CLibSwipterm.h"
    link "archive"
    link "z"
    export *
}
EOF
  if [[ "$sdk" == "macosx" ]]; then
    catalyst_bundle "$framework" CLibSwipterm
  fi
done
libswipterm_frameworks=()
for triple in "${vmm_slices[@]}"; do
  libswipterm_frameworks+=(-framework "$BUILD/slices/${triple%%:*}/CLibSwipterm.framework")
done
xcodebuild -create-xcframework "${libswipterm_frameworks[@]}" \
  -output "$FRAMEWORKS/CLibSwipterm.xcframework" >/dev/null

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

# The checkout's package: the Linux half of upstream's, on the frameworks built
# here.
cat > "$SOURCE/Package.swift" <<'EOF'
// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SwiptermKit",
    platforms: [.iOS(.v15), .macOS(.v14)],
    products: [
        .library(name: "SwiptermKit", targets: ["SwiptermKit"]),
        .library(name: "SwiptermKernel", targets: ["SwiptermKernel"]),
    ],
    targets: [
        .binaryTarget(name: "CLibSwipterm", path: "Frameworks/CLibSwipterm.xcframework"),
        .binaryTarget(name: "LibSwiptermKernel", path: "Frameworks/LibSwiptermKernel.xcframework"),
        .target(name: "LibSwipterm", dependencies: ["CLibSwipterm"], path: "Frameworks/Sources/LibSwipterm"),
        .target(name: "CSwiptermKit", dependencies: ["CLibSwipterm"], path: "VMM/include/CSwiptermKit", publicHeadersPath: "."),
        .target(name: "SwiptermSupport"),
        .target(name: "SwiptermKit", dependencies: ["CSwiptermKit", "LibSwipterm", "SwiptermSupport"]),
        .target(name: "SwiptermKernel", dependencies: ["SwiptermKit", "LibSwiptermKernel"]),
    ]
)
EOF
# Its licence goes into the App's licence folder (build-linux-ios.sh makes it).
mkdir -p "$ROOT/server/.build/linux-ios/licenses"
cp "$SOURCE/LICENSE" "$ROOT/server/.build/linux-ios/licenses/SwiptermKit-LICENSE"
printf '%s\n' "$SOURCE"
