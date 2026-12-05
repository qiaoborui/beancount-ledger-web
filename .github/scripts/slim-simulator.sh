#!/usr/bin/env bash
# Slim a simulator with simslim (https://github.com/MobAI-App/simslim) before
# the iOS jobs and e2e tests use it: background services the app never needs
# (Siri, Spotlight, iCloud, widgets, photos analysis…) are switched off, which
# cuts a simulator's memory by several GB and leaves the Mac's CPU to the build
# and the tests.
#
# Usage: bash .github/scripts/slim-simulator.sh <udid>
#
# The profile is e2e/simulator-profile.json. It keeps the `store` category:
# the XCUITest scheme runs purchases against Supporting/Ledger.storekit, and the
# e2e purchase page asks StoreKit for products.
#
# Slimming is persistent on iOS 18.5+, so only the first run on a simulator
# reboots it; later runs only verify. Erasing or recreating the simulator
# returns it to stock and the next run slims it again. `simslim off <udid>`
# restores it by hand.
#
# simslim itself: on CI every runner builds the pinned version below with
# `go install` (Go is already there for LedgerCore) into its ledger-ci-cache,
# once, so a new runner needs no setup and all runners run the same version.
# Locally the one on PATH is used (`brew install mobai-app/tap/simslim`).
#
# Never fails the caller: without simslim (and no Go to build it) or with
# SIMSLIM=0 it does nothing, and a failed slim leaves a stock simulator.
set -uo pipefail

device="${1:?usage: slim-simulator.sh <udid>}"
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
profile="$repo_root/e2e/simulator-profile.json"
export PATH="/opt/homebrew/bin:$PATH"

if [[ "${SIMSLIM:-1}" == 0 ]]; then
  exit 0
fi
simslim_version=v0.14.0
if [[ "${GITHUB_ACTIONS:-}" == true ]]; then
  cache_root="${LEDGER_CI_CACHE:-${RUNNER_WORKSPACE:+$RUNNER_WORKSPACE/ledger-ci-cache}}"
  bin_dir="${cache_root:-${RUNNER_TEMP:-/tmp}}/tools/simslim-$simslim_version"
  if [[ ! -x "$bin_dir/simslim" ]] && command -v go >/dev/null; then
    echo "slim-simulator: building simslim $simslim_version into $bin_dir"
    GOBIN="$bin_dir" GOFLAGS=-mod=mod go install \
      "github.com/mobai-app/simslim/cmd/simslim@$simslim_version" \
      || echo "slim-simulator: could not build simslim" >&2
  fi
  export PATH="$bin_dir:$PATH"
fi
if ! command -v simslim >/dev/null; then
  echo "slim-simulator: simslim is not installed; using a stock simulator (brew install mobai-app/tap/simslim)"
  exit 0
fi

# verify reads a booted simulator's launchd overrides.
xcrun simctl bootstatus "$device" -b >/dev/null || exit 0
if simslim verify "$device" --profile "$profile" >/dev/null 2>&1; then
  echo "slim-simulator: $device is already slim"
  exit 0
fi
echo "slim-simulator: slimming $device (reboots it once)"
if ! SIMSLIM_BOOT_TIMEOUT="${SIMSLIM_BOOT_TIMEOUT:-15m}" simslim on "$device" --profile "$profile"; then
  echo "slim-simulator: simslim failed; continuing with the simulator as it is" >&2
fi
xcrun simctl bootstatus "$device" -b >/dev/null || true
exit 0
