#!/usr/bin/env bash
# Run the CI checks of the areas this checkout changes, before pushing.
#
# The same scripts CI runs, picked the same way: .github/scripts/plan-components.sh
# maps the changed files (commits since the merge base with origin/main, plus
# uncommitted and untracked files) to areas. Checks that need Xcode run only on
# a Mac; elsewhere they are reported as skipped and left to CI.
#
# Usage (or `make verify [AREA=all]`):
#   bash scripts/verify.sh          the areas this change touches
#   bash scripts/verify.sh --all    every area
# Environment: VERIFY_IOS_APP=1 also builds the app and widget schemes with
# Xcode (slow; CI does it on the Mac runner), VERIFY_BASE=<ref> compares with
# another base than origin/main.
#
# Prints one PASS / FAIL / SKIP line per check and exits non-zero if any failed.
set -uo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"
base_ref="${VERIFY_BASE:-origin/main}"

if [[ "${1:-}" == "--all" ]]; then
  plan_json="$(bash .github/scripts/plan-components.sh --all)"
else
  base="$(git merge-base "$base_ref" HEAD)" || { echo "verify: cannot find the merge base with $base_ref" >&2; exit 2; }
  plan_json="$( { git diff --name-only "$base"; git ls-files --others --exclude-standard; } | sort -u |
    bash .github/scripts/plan-components.sh)"
fi

on() { [[ "$plan_json" == *"\"$1\":true"* ]]; }

results=()
failed=0
run() {
  local name="$1"; shift
  echo "==> $name"
  if "$@"; then
    results+=("PASS  $name")
  else
    results+=("FAIL  $name")
    failed=1
  fi
}
skip() { results+=("SKIP  $1 ($2)"); }

has_xcode=false
if [[ "$(uname)" == Darwin ]] && xcrun --find xcodebuild >/dev/null 2>&1; then
  has_xcode=true
fi

if on repo; then
  run "privacy guard tests" python3 .github/scripts/test_privacy_guard.py
  run "repository rules tests" python3 .github/scripts/test_repo_rules.py
  if [[ "${1:-}" == "--all" ]]; then
    run "repository rules" python3 .github/scripts/repo-rules.py
  else
    run "repository rules" python3 .github/scripts/repo-rules.py --base "$base"
  fi
  if [[ "${1:-}" == "--all" ]]; then
    run "privacy guard" python3 .github/scripts/privacy-guard.py --all
  else
    run "privacy guard" python3 .github/scripts/privacy-guard.py --base "$base"
  fi
  if command -v gitleaks >/dev/null 2>&1; then
    run "secret scan" gitleaks dir --no-banner --redact --config .gitleaks.toml .
  else
    skip "secret scan" "gitleaks not installed; CI runs it"
  fi
fi

if on ledgercore; then
  ledgercore_tests() { (cd server && go test $(bash ../.github/scripts/ledgercore-packages.sh)); }
  run "LedgerCore Go tests" ledgercore_tests
fi

if on swift_lint; then
  run "compiler warning gate tests" python3 .github/scripts/test_ios_warnings.py
  if [[ "$(uname)" == Darwin ]] && $has_xcode || { [[ "$(uname)" == Linux ]] && command -v docker >/dev/null 2>&1; }; then
    run "SwiftLint" bash .github/scripts/swift-lint.sh
  else
    skip "SwiftLint" "needs Xcode, or Docker on Linux; CI runs it"
  fi
fi

if on ios_runtime; then
  run "Beancount runtime validator" bash -c 'cd App/LedgerMobile/Runtime && python3 -m unittest test_ledger_validator'
fi

if on release; then
  run "release tooling" bash -c 'python3 scripts/test_ios_private_ipa.py && python3 scripts/test_sidestore_publish.py'
fi

if on ios; then
  if $has_xcode; then
    run "iOS core (swift test)" bash -c 'source .github/scripts/select-xcode.sh >/dev/null && cd App/LedgerMobile && swift test'
  else
    skip "iOS core (swift test)" "needs Xcode; CI runs it on the Mac runner"
  fi
fi

for mode in app widgets; do
  area="ios_$mode"
  if on "$area"; then
    if $has_xcode && [[ "${VERIFY_IOS_APP:-0}" == 1 ]]; then
      run "iOS $mode (Xcode)" bash .github/scripts/ios-app-check.sh "$mode"
    else
      skip "iOS $mode (Xcode)" "CI runs it on the Mac runner; VERIFY_IOS_APP=1 runs it here on a Mac"
    fi
  fi
done

if on ios_e2e; then
  if [[ -d e2e/node_modules ]]; then
    run "e2e typecheck" bash -c 'cd e2e && npm run -s typecheck'
  else
    skip "e2e typecheck" "run npm ci in e2e/ first"
  fi
  skip "iOS e2e" "CI runs the changed tests on the Mac runner; bash e2e/run-ios.sh runs them here"
fi

echo
echo "verify summary"
if [[ ${#results[@]} -eq 0 ]]; then
  echo "  nothing to check for these changes"
fi
for line in "${results[@]}"; do
  echo "  $line"
done
exit "$failed"
