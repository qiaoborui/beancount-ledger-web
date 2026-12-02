#!/usr/bin/env bash
# Pick the e2e tests a pull request runs, from its changed paths (one per line
# on stdin). Prints one of:
#   all              a file every test shares changed (tests/support.ts,
#                    tests/local.ts, e2e.config.ts, run-ios.sh, the packages)
#   tests/<x>.e2e.ts one line per test file the pull request added or changed
#   nothing          no e2e test changed (Markdown alone, a deleted file)
# Paths are relative to e2e/, as `e2e run` takes them. Changes outside e2e/
# select nothing: a pull request runs the tests it touches, and nightly and
# manual runs of ci.yml run them all.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
selected=()
while IFS= read -r file; do
  case "$file" in
    e2e/*.md)
      ;;
    e2e/tests/*.e2e.ts)
      # A deleted test file has nothing left to run.
      if [[ -f "$repo_root/$file" ]]; then
        selected+=("${file#e2e/}")
      fi
      ;;
    e2e/*)
      echo all
      exit 0
      ;;
  esac
done
if [[ ${#selected[@]} -gt 0 ]]; then
  printf '%s\n' "${selected[@]}" | sort -u
fi
