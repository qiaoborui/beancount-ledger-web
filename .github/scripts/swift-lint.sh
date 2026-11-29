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
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$repo_root"
image=ghcr.io/realm/swiftlint:0.59.1
baseline=.swiftlint-baseline.json

# macOS runs the pinned portable build with Xcode's sourcekitd. Linux runs the
# official image of the same version: the bare Linux binary needs a matching
# Swift toolchain and libxml2, which hosts rarely have. SWIFTLINT=<path> forces
# a local binary instead.
if [[ -n "${SWIFTLINT:-}" ]]; then
  swiftlint=("$SWIFTLINT")
elif [[ "$(uname -s)" == Darwin ]]; then
  swiftlint=("$(bash .github/scripts/install-swiftlint.sh)")
else
  if ! command -v docker >/dev/null 2>&1; then
    echo "swift-lint: on Linux this needs Docker (or SWIFTLINT=<path> with a Swift toolchain)" >&2
    exit 2
  fi
  swiftlint=(docker run --rm -v "$repo_root:/work" -w /work -e GITHUB_ACTIONS "$image" swiftlint)
fi

reporter=xcode
[[ "${GITHUB_ACTIONS:-}" == true ]] && reporter=github-actions-logging

case "${1:-}" in
  --write-baseline)
    # Exits non-zero when it finds violations, which is the point here.
    "${swiftlint[@]}" lint --quiet --config .swiftlint.yml --write-baseline "$baseline" --reporter "$reporter" || true
    if [[ ! -f "$baseline" ]]; then
      echo "swift-lint: SwiftLint did not write $baseline" >&2
      exit 1
    fi
    echo "swift-lint: wrote $baseline ($(python3 -c "import json, sys; print(len(json.load(open(sys.argv[1]))))" "$baseline") violations)"
    ;;
  --fix)
    "${swiftlint[@]}" lint --fix --quiet --config .swiftlint.yml
    ;;
  "")
    baseline_args=()
    [[ -f "$baseline" ]] && baseline_args=(--baseline "$baseline")
    if "${swiftlint[@]}" lint --strict --quiet --config .swiftlint.yml ${baseline_args[@]+"${baseline_args[@]}"} --reporter "$reporter"; then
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
