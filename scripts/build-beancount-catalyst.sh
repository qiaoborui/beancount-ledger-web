#!/bin/bash
# Build the embedded Python and Beancount runtime for Mac Catalyst.
#
# BeeWare ships no Mac Catalyst Python. Its macOS build links only libSystem
# and CoreFoundation (OpenSSL, zstd and the rest are its own dylibs), all of
# which a Catalyst process has, so its Mach-O files are re-marked as Mac
# Catalyst binaries with vtool. Same Python release as the iOS build
# (scripts/build-beancount-ios.sh), whose sources and generated parser this
# reuses: run that first.
#
# Output, linked by project.yml on Mac Catalyst only:
#   server/.build/beancount-catalyst/Python.xcframework
#   server/.build/beancount-catalyst/BeancountRuntime.xcframework
#   server/.build/beancount-catalyst/stdlib (packaged by build-beancount-ios-resources.sh)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
IOS="$ROOT/server/.build/beancount-ios"
BUILD="$ROOT/server/.build/beancount-catalyst"
if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode-beta.app/Contents/Developer ]; then
    export DEVELOPER_DIR=/Applications/Xcode-beta.app/Contents/Developer
fi
MIN_VERSION=17.0
BEAN="$IOS/upstream/beancount-3.2.3"
REGEX="$IOS/upstream/regex-2025.11.3"
if [ ! -f "$IOS/generated/beancount/parser/grammar.c" ]; then
    echo "Run bash scripts/build-beancount-ios.sh first" >&2
    exit 1
fi
mkdir -p "$BUILD/downloads"

name=Python-3.14-macOS-support.b11.tar.gz
hash=6b4c4e74128573c2330e579512e538fcc57b02df0748a0eae1b3e8922a71aac3
if [ ! -f "$BUILD/downloads/$name" ]; then
    partial="$(mktemp "$BUILD/downloads/$name.XXXXXX")"
    if ! curl --fail --silent --show-error --location --retry 3 --retry-all-errors --connect-timeout 20 --max-time 600 \
        "https://github.com/beeware/Python-Apple-support/releases/download/3.14-b11/$name" -o "$partial"; then
        rm -f "$partial"
        exit 1
    fi
    mv "$partial" "$BUILD/downloads/$name"
fi
echo "$hash  $BUILD/downloads/$name" | shasum -a 256 --check --quiet

rm -rf "$BUILD/upstream" "$BUILD/framework" "$BUILD/stdlib" "$BUILD/Python.xcframework" "$BUILD/BeancountRuntime.xcframework"
mkdir -p "$BUILD/upstream" "$BUILD/framework"
tar -xzf "$BUILD/downloads/$name" -C "$BUILD/upstream"

# 1. Python.framework as a Mac Catalyst framework.
SOURCE="$BUILD/upstream/Python.xcframework/macos-arm64_x86_64/Python.framework"
FRAMEWORK="$BUILD/framework/Python.framework"
cp -R "$SOURCE" "$FRAMEWORK"
rm -rf "$FRAMEWORK/Versions/3.14/_CodeSignature"
# The stdlib is packaged into the app's Resources/python by
# build-beancount-ios-resources.sh; the framework keeps the dylibs only.
mv "$FRAMEWORK/Versions/3.14/lib/python3.14" "$BUILD/stdlib"
# Build-time only, and its symlinks point outside the app, which fails the
# app's signature check.
rm -rf "$BUILD"/stdlib/config-3.14-*
rm -rf "$FRAMEWORK/Versions/3.14/lib/pkgconfig"
SDK_VERSION="$(xcrun --sdk iphoneos --show-sdk-version)"
retag() {
    local file="$1"
    xcrun vtool 2>/dev/null -set-build-version maccatalyst "$MIN_VERSION" "$SDK_VERSION" -replace -output "$file.tmp" "$file"
    mv "$file.tmp" "$file"
    # Retagging breaks the signature, and the kernel kills a process that
    # maps an invalidly signed binary. The app's build signs it again.
    codesign --force --sign - "$file" 2>/dev/null
}
while IFS= read -r -d '' file; do
    if [ ! -L "$file" ] && file -b "$file" | grep -q 'Mach-O'; then
        retag "$file"
    fi
done < <(find "$FRAMEWORK" "$BUILD/stdlib/lib-dynload" -type f -print0)
codesign --force --sign - "$FRAMEWORK" 2>/dev/null
xcodebuild -create-xcframework -framework "$FRAMEWORK" -output "$BUILD/Python.xcframework" >/dev/null

# 2. The Beancount parser and regex extension, as for iOS but for macabi.
HEADERS="$FRAMEWORK/Headers"
PARSER_HASH="$(PYTHONPATH="$BEAN/beancount/parser" python3 -c 'from hashsrc import hash_parser_source_files; print(hash_parser_source_files())')"
SYSROOT="$(xcrun --sdk macosx --show-sdk-path)"
libraries=()
for arch in arm64 x86_64; do
    out="$BUILD/$arch"
    rm -rf "$out" && mkdir -p "$out/objects"
    flags=(-target "$arch-apple-ios$MIN_VERSION-macabi" -isysroot "$SYSROOT" -O2 -fPIC
        -I"$HEADERS" -I"$BEAN" -I"$IOS/generated" -I"$REGEX/src"
        -DPARSER_SOURCE_HASH="$PARSER_HASH" -DBEANCOUNT_VERSION=3.2.3)
    objects=()
    for source in "$BEAN/beancount/parser/decimal.c" "$BEAN/beancount/parser/parser.c" \
        "$BEAN/beancount/parser/tokens.c" "$IOS/generated/beancount/parser/lexer.c" \
        "$IOS/generated/beancount/parser/grammar.c" "$REGEX/src/_regex.c" "$REGEX/src/_regex_unicode.c" \
        "$ROOT/App/LedgerMobile/Runtime/BeancountRuntime.c"; do
        object="$out/objects/$(basename "$source" .c).o"
        xcrun clang "${flags[@]}" -c "$source" -o "$object"
        objects+=("$object")
    done
    xcrun libtool -static -o "$out/libBeancountRuntime.a" "${objects[@]}"
    libraries+=("$out/libBeancountRuntime.a")
done
mkdir -p "$BUILD/universal/Headers"
xcrun lipo -create "${libraries[@]}" -output "$BUILD/universal/libBeancountRuntime.a"
cp "$ROOT/App/LedgerMobile/Runtime/BeancountRuntime.h" "$ROOT/App/LedgerMobile/Runtime/module.modulemap" \
    "$BUILD/universal/Headers/"
xcodebuild -create-xcframework \
    -library "$BUILD/universal/libBeancountRuntime.a" -headers "$BUILD/universal/Headers" \
    -output "$BUILD/BeancountRuntime.xcframework" >/dev/null
echo "Built $BUILD/Python.xcframework and $BUILD/BeancountRuntime.xcframework"
