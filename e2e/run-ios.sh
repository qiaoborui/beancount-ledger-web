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
  # The newest available iPhone simulator on the newest iOS runtime.
  device="$(xcrun simctl list devices available --json | python3 -c '
import json, re, sys
best = None
for runtime, entries in json.load(sys.stdin)["devices"].items():
    match = re.search(r"iOS-(\d+)-(\d+)", runtime)
    if not match:
        continue
    for device in entries:
        if device["name"].startswith("iPhone"):
            best = max(best or ((0, 0), ""), ((int(match[1]), int(match[2])), device["udid"]))
if not best:
    sys.exit("No available iPhone simulator; install an iOS simulator runtime in Xcode.")
print(best[1])
')"
fi
echo "Simulator: $device"
xcrun simctl bootstatus "$device" -b >/dev/null

app="${E2E_IOS_APP:-}"
if [[ -z "$app" ]]; then
  for framework in ledgercore/LedgerCore:build-ledgercore-xcframework.sh \
      beancount-ios/BeancountRuntime:build-beancount-ios.sh \
      linux-ios/LedgerLinux:build-linux-ios.sh; do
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
# that changed them would start every later run elsewhere.
xcrun simctl uninstall "$device" "$bundle_id" 2>/dev/null || true
xcrun simctl install "$device" "$app"

cd "$e2e_dir"
if [[ ! -d node_modules ]]; then
  npm ci --no-audit --no-fund
fi
export E2E_TELEMETRY_DISABLED=1
export E2E_IOS_APP="$app"
export E2E_IOS_DEVICE="$device"
npx e2e run "$@"
