#!/bin/bash
# Runs the embedded Rust Beancount runtime in the iOS Simulator and checks its
# native validate/export entrypoints.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD="$ROOT/server/.build/beancount-ios"
APP="$BUILD/BeancountSmoke.app"
mkdir -p "$APP"
cp "$ROOT/App/LedgerMobile/Runtime/Smoke/Info.plist" "$APP/Info.plist"
xcrun --sdk iphonesimulator clang -target arm64-apple-ios17.0-simulator \
    -isysroot "$(xcrun --sdk iphonesimulator --show-sdk-path)" -fobjc-arc \
    -I"$ROOT/App/LedgerMobile/Runtime" \
    "$ROOT/App/LedgerMobile/Runtime/Smoke/main.m" \
    "$BUILD/iphonesimulator-arm64/libBeancountRuntime.a" -framework Foundation \
    -o "$APP/BeancountSmoke"
codesign --force --sign - "$APP"
xcrun simctl install booted "$APP"
xcrun simctl launch --console booted com.qiaoborui.ledger.runtime-smoke
CONTAINER="$(xcrun simctl get_app_container booted com.qiaoborui.ledger.runtime-smoke data)"
python3 -c 'import json,sys; r=json.load(open(sys.argv[1])); assert len(r)==5 and all(x["passed"] for x in r), r; print("Embedded iOS simulator: all 5 canonical smoke cases passed")' "$CONTAINER/Documents/runtime-smoke.json"
