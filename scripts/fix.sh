#!/usr/bin/env bash
# Apply the automatic fixes to the files this checkout changes, before
# `make verify`: the commits since the merge base with origin/main (or
# VERIFY_BASE) plus uncommitted and untracked files.
#
# gofmt for the LedgerCore Go code, and SwiftLint's autocorrections (the
# correctable rules in .swiftlint.yml) when SwiftLint can run here: on a Mac
# with Xcode, or on Linux with a Swift toolchain. No Swift formatter runs: the
# code has no agreed format yet, and reformatting whole files would bury the
# real change.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"
base="$(git merge-base "${VERIFY_BASE:-origin/main}" HEAD)"

changed=()
while IFS= read -r file; do
  [[ -f "$file" ]] && changed+=("$file")
done < <( { git diff --name-only "$base"; git ls-files --others --exclude-standard; } | sort -u)

go_files=()
for file in "${changed[@]+"${changed[@]}"}"; do
  [[ "$file" == server/*.go ]] && go_files+=("$file")
done
if [[ ${#go_files[@]} -gt 0 ]]; then
  gofmt -w "${go_files[@]}"
  echo "fix: gofmt on ${#go_files[@]} Go file(s)"
fi
swift_changed=false
for file in "${changed[@]+"${changed[@]}"}"; do
  [[ "$file" == App/LedgerMobile/*.swift ]] && swift_changed=true
done
if $swift_changed; then
  if { [[ "$(uname)" == Darwin ]] && xcrun --find xcodebuild >/dev/null 2>&1; } ||
     { [[ "$(uname)" == Linux ]] && command -v swift >/dev/null 2>&1; }; then
    bash .github/scripts/swift-lint.sh --fix
    echo "fix: SwiftLint autocorrections applied"
  else
    echo "fix: SwiftLint skipped (needs Xcode, or a Swift toolchain on Linux)"
  fi
fi
echo "fix: done"
