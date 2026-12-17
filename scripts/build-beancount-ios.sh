#!/bin/bash
# Build the embedded pure-Rust Beancount runtime (rustledger) as an
# XCFramework exporting the C ABI in BeancountRuntime.h.
#
# LEDGERCORE_MACCATALYST=1 adds an arm64 Mac Catalyst slice
# (aarch64-apple-ios-macabi), as it does for LedgerCore and the built-in Linux
# (scripts/build-swipterm-ios.sh); Mac Catalyst builds are arm64 only.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD="$ROOT/server/.build/beancount-ios"
CRATE="$ROOT/App/LedgerMobile/Runtime/rustledger-runtime"
RUNTIME="$ROOT/App/LedgerMobile/Runtime"
export CARGO_TARGET_DIR="$BUILD/rust-target"
export IPHONEOS_DEPLOYMENT_TARGET="${IPHONEOS_DEPLOYMENT_TARGET:-17.0}"
targets=(aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-ios)
if [[ "${LEDGERCORE_MACCATALYST:-}" == "1" ]]; then
    targets+=(aarch64-apple-ios-macabi)
fi

if ! command -v cargo >/dev/null 2>&1; then
    # The self-hosted Mac runner has no system cargo: select the pinned
    # toolchain from its own cache, as the CI test jobs do. The release and
    # dev builds go through this script, so they get it too.
    eval "$(bash "$ROOT/.github/scripts/install-rust.sh")"
fi
if ! command -v cargo >/dev/null 2>&1; then
    echo "Rust toolchain (cargo) is required to build the embedded runtime." >&2
    exit 1
fi
if command -v rustup >/dev/null 2>&1; then
    installed="$(rustup target list --installed)"
    for target in "${targets[@]}"; do
        if ! grep -qx "$target" <<<"$installed"; then
            rustup target add "$target"
        fi
    done
fi

for target in "${targets[@]}"; do
    echo "Building ledger-runtime for $target"
    cargo build --manifest-path "$CRATE/Cargo.toml" --release --lib --locked --target "$target"
done

mkdir -p "$BUILD/iphoneos-arm64" "$BUILD/iphonesimulator-arm64" \
    "$BUILD/iphonesimulator-x86_64" "$BUILD/iphonesimulator-universal" "$BUILD/headers"
cp "$CARGO_TARGET_DIR/aarch64-apple-ios/release/libledger_runtime.a" \
    "$BUILD/iphoneos-arm64/libBeancountRuntime.a"
cp "$CARGO_TARGET_DIR/aarch64-apple-ios-sim/release/libledger_runtime.a" \
    "$BUILD/iphonesimulator-arm64/libBeancountRuntime.a"
cp "$CARGO_TARGET_DIR/x86_64-apple-ios/release/libledger_runtime.a" \
    "$BUILD/iphonesimulator-x86_64/libBeancountRuntime.a"
xcrun lipo -create \
    "$BUILD/iphonesimulator-arm64/libBeancountRuntime.a" \
    "$BUILD/iphonesimulator-x86_64/libBeancountRuntime.a" \
    -output "$BUILD/iphonesimulator-universal/libBeancountRuntime.a"
cp "$RUNTIME/BeancountRuntime.h" "$RUNTIME/module.modulemap" "$BUILD/headers/"
# xcodebuild requires a fresh destination. Only this reproducible generated
# artifact is replaced; Cargo's build cache is retained.
if [ -d "$BUILD/BeancountRuntime.xcframework" ]; then
    rm -r "$BUILD/BeancountRuntime.xcframework"
fi
slices=(
    -library "$BUILD/iphoneos-arm64/libBeancountRuntime.a" -headers "$BUILD/headers"
    -library "$BUILD/iphonesimulator-universal/libBeancountRuntime.a" -headers "$BUILD/headers"
)
if [[ "${LEDGERCORE_MACCATALYST:-}" == "1" ]]; then
    mkdir -p "$BUILD/maccatalyst-arm64"
    cp "$CARGO_TARGET_DIR/aarch64-apple-ios-macabi/release/libledger_runtime.a" \
        "$BUILD/maccatalyst-arm64/libBeancountRuntime.a"
    slices+=(-library "$BUILD/maccatalyst-arm64/libBeancountRuntime.a" -headers "$BUILD/headers")
fi
xcodebuild -create-xcframework "${slices[@]}" -output "$BUILD/BeancountRuntime.xcframework"
# The app bundles every linked crate's licence text (project.yml copies this
# folder; build-ios-ipa.sh checks it is in the package).
python3 "$ROOT/scripts/collect-rust-runtime-licenses.py" "$CRATE/Cargo.toml" "$BUILD/BeancountRuntime-licenses"
echo "Built $BUILD/BeancountRuntime.xcframework"
