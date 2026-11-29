#!/usr/bin/env bash
# Apply the automatic fixes to the files this checkout changes, before
# `make verify`: the commits since the merge base with origin/main (or
# VERIFY_BASE) plus uncommitted and untracked files.
#
# Today that is gofmt for the LedgerCore Go code. Swift formatting joins it with
# the Swift lint setup.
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
echo "fix: done"
