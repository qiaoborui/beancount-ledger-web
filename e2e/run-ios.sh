#!/usr/bin/env bash
# Build the iOS app for a simulator and run the e2e tests on it.
#
# Usage (from any directory):
#   bash e2e/run-ios.sh                          every test
#   bash e2e/run-ios.sh tests/overview.e2e.ts    one file (paths relative to e2e/)
#   bash e2e/run-ios.sh tests/overview.e2e.ts:42 one test, by its line
# Arguments after the script are passed to `e2e run`.
#
# Environment:
#   E2E_IOS_APP     a built LedgerMobile.app to test; skips the build
#   E2E_IOS_DEVICE  the simulator's UDID; default the newest iPhone simulator
#   E2E_IOS_CACHE   Xcode's build state, kept between runs; default one
#                   directory per checkout under ~/Library/Caches/ledger-e2e
#   SIMSLIM=0       leave the simulator stock instead of slimming it
#   E2E_IOS_REBOOT=0  keep a booted simulator running instead of restarting it
#
# The app links the LedgerCore, Beancount runtime and Linux frameworks from
# server/.build; build them first with the scripts the error message names.
# Each run installs the app afresh, so tests start from the safe preview
# ledger's defaults.
set -euo pipefail

e2e_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(dirname "$e2e_dir")"
project_dir="$repo_root/App/LedgerMobile"
bundle_id=com.qiaoborui.ledger

if [[ "$(uname)" != Darwin ]]; then
  echo "e2e: the iOS tests need a Mac with Xcode" >&2
  exit 2
fi
export PATH="/opt/homebrew/bin:$PATH"

device="${E2E_IOS_DEVICE:-}"
if [[ -z "$device" ]]; then
  # An iPhone 18 Pro on the newest iOS runtime that has one. The tests and the
  # unit tests run on one model, here and on CI, so a layout that depends on the
  # screen size behaves the same everywhere; another model is an explicit choice.
  device="$(xcrun simctl list devices available --json | IOS_SIMULATOR_MODEL="${IOS_SIMULATOR_MODEL:-iPhone 18 Pro}" python3 -c '
import json, os, re, sys
model = os.environ["IOS_SIMULATOR_MODEL"]
best, names = None, set()
for runtime, entries in json.load(sys.stdin)["devices"].items():
    match = re.search(r"iOS-(\d+)-(\d+)", runtime)
    if not match:
        continue
    version = (int(match[1]), int(match[2]))
    for device in entries:
        names.add(device["name"])
        if device["name"] == model:
            best = max(best or (version, ""), (version, device["udid"]))
if not best:
    sys.exit("No available %s simulator (have: %s); add one in Xcode or set IOS_SIMULATOR_MODEL." % (model, ", ".join(sorted(names)) or "none"))
print(best[1])
')"
fi
echo "Simulator: $device"
# Switch off the background services the app never needs (no-op without simslim).
# Start from a fresh boot. A system alert (a permission prompt) that a run left
# open stays on screen across installs and covers the app in every later test
# until the simulator restarts.
# Shutting down returns before the simulator is down, and booting it in
# between fails, so wait for it; a boot that still fails (CoreSimulator
# restarting under it) gets one more try.
if [[ "${E2E_IOS_REBOOT:-1}" != 0 ]] && xcrun simctl list devices | grep -q "$device) (Booted)"; then
  xcrun simctl shutdown "$device" || true
  for _ in $(seq 120); do
    xcrun simctl list devices | grep -q "$device) (Shutdown)" && break
    sleep 1
  done
fi
xcrun simctl bootstatus "$device" -b >/dev/null || { sleep 10; xcrun simctl bootstatus "$device" -b >/dev/null; }
bash "$repo_root/.github/scripts/slim-simulator.sh" "$device"
xcrun simctl bootstatus "$device" -b >/dev/null
# The engine types as a hardware keyboard, and iOS then minimizes the software
# one: the field keeps its focus and its 完成 bar, but the keys move off screen,
# and whether the keyboard is shown cannot be told. Keep it on screen.
xcrun simctl spawn "$device" defaults write com.apple.keyboard.preferences AutomaticMinimizationEnabled -bool false

app="${E2E_IOS_APP:-}"
if [[ -z "$app" ]]; then
  for framework in ledgercore/LedgerCore:build-ledgercore-xcframework.sh \
      beancount-ios/BeancountRuntime:build-beancount-ios.sh \
      linux-ios/LedgerLinux:build-linux-ios.sh \
      swipterm-ios/SwiptermKit/Frameworks/CLibSwipterm:build-swipterm-ios.sh; do
    if [[ ! -d "$repo_root/server/.build/${framework%%:*}.xcframework" ]]; then
      echo "e2e: server/.build/${framework%%:*}.xcframework is missing; run scripts/${framework#*:} first" >&2
      exit 2
    fi
  done
  cache="${E2E_IOS_CACHE:-$HOME/Library/Caches/ledger-e2e/$(basename "$repo_root")-$(echo "$repo_root" | shasum | cut -c 1-8)}"
  echo "Building the app (Xcode state in $cache)"
  (cd "$project_dir" && xcodegen generate --spec project.yml --quiet)
  # -quiet prints a harmless "command failed with exit code 0" line; the exit
  # status is what counts.
  xcodebuild build -quiet \
    -project "$project_dir/LedgerMobile.xcodeproj" \
    -scheme LedgerMobile \
    -destination "platform=iOS Simulator,id=$device" \
    -derivedDataPath "$cache" \
    CODE_SIGNING_ALLOWED=NO
  app="$cache/Build/Products/Debug-iphonesimulator/LedgerMobile.app"
fi

# A clean install: the app keeps its preferences between launches, and a run
# that changed them would start every later run elsewhere. Another build of the
# app (com.qiaoborui.ledger.mobile, which the XCUITest and older builds install)
# also claims ledger:// links and would take the ones the tests open.
for other in "$bundle_id" com.qiaoborui.ledger.mobile; do
  xcrun simctl uninstall "$device" "$other" 2>/dev/null || true
done
xcrun simctl install "$device" "$app"

cd "$e2e_dir"
if [[ ! -d node_modules ]]; then
  npm ci --no-audit --no-fund
fi
export E2E_TELEMETRY_DISABLED=1
export E2E_IOS_APP="$app"
export E2E_IOS_DEVICE="$device"
npx e2e run "$@"
