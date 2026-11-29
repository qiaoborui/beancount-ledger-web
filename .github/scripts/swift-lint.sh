#!/usr/bin/env bash
# Run SwiftLint on the iOS app with .swiftlint.yml and its baseline.
#
# Fails on any violation the baseline does not record. Inside GitHub Actions
# the violations are printed as annotations, so they show on the pull request.
#
# Usage (from any directory):
#   bash .github/scripts/swift-lint.sh                   check
#   bash .github/scripts/swift-lint.sh --fix             apply SwiftLint's autocorrections
#   bash .github/scripts/swift-lint.sh --write-baseline  re-record the baseline (maintainer only)
# SWIFTLINT=<path> uses that binary instead of the pinned one.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$repo_root"
swiftlint="${SWIFTLINT:-$(bash .github/scripts/install-swiftlint.sh)}"
baseline=.swiftlint-baseline.json

# The Linux build loads sourcekitd from a Swift toolchain.
if [[ "$(uname -s)" == Linux && -z "${LINUX_SOURCEKIT_LIB_PATH:-}" ]]; then
  if ! command -v swift >/dev/null 2>&1; then
    echo "swift-lint: SwiftLint on Linux needs a Swift toolchain (swift on PATH)" >&2
    exit 2
  fi
  LINUX_SOURCEKIT_LIB_PATH="$(cd "$(dirname "$(readlink -f "$(command -v swift)")")/../lib" && pwd)"
  export LINUX_SOURCEKIT_LIB_PATH
fi

reporter=xcode
[[ "${GITHUB_ACTIONS:-}" == true ]] && reporter=github-actions-logging

case "${1:-}" in
  --write-baseline)
    "$swiftlint" lint --quiet --config .swiftlint.yml --write-baseline "$baseline" --reporter "$reporter" || true
    echo "swift-lint: wrote $baseline ($(python3 -c "import json, sys; print(len(json.load(open(sys.argv[1]))))" "$baseline") violations)"
    ;;
  --fix)
    "$swiftlint" lint --fix --quiet --config .swiftlint.yml
    ;;
  "")
    baseline_args=()
    [[ -f "$baseline" ]] && baseline_args=(--baseline "$baseline")
    if "$swiftlint" lint --strict --quiet --config .swiftlint.yml "${baseline_args[@]}" --reporter "$reporter"; then
      echo "swift-lint: no new violations"
    else
      echo "swift-lint: new SwiftLint violations (see above). Fix them; do not add them to the baseline." >&2
      exit 1
    fi
    ;;
  *)
    echo "usage: swift-lint.sh [--fix | --write-baseline]" >&2
    exit 2 ;;
esac
