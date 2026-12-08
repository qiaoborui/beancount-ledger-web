#!/usr/bin/env bash
# Bring App/LedgerMobile/Resources/Localizable.xcstrings in line with the
# strings the app's Swift code uses, the way Xcode does when it builds in the
# IDE (xcodebuild on the command line does not). Builds the app for a
# simulator, merges the compiler's .stringsdata into the catalog without
# marking anything stale, and lists the strings that still have no English.
#
# Usage: bash scripts/sync-ios-strings.sh
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
project="$root/App/LedgerMobile"
derived="$(mktemp -d "${TMPDIR:-/tmp}/ledger-strings.XXXXXX")"
trap 'rm -rf "$derived"' EXIT
cd "$project"
xcodegen generate --spec project.yml --quiet
# The built-in Linux engine ships for arm64 simulators only.
xcodebuild build -project LedgerMobile.xcodeproj -scheme LedgerMobile \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath "$derived" \
  ARCHS=arm64 CODE_SIGNING_ALLOWED=NO -quiet
args=()
while IFS= read -r file; do args+=(--stringsdata "$file"); done < <(
  find "$derived" -path '*/LedgerMobile.build/*' -name '*.stringsdata' | grep -v -E 'Widgets|Share|Tests')
xcrun xcstringstool sync Resources/Localizable.xcstrings --skip-marking-strings-stale "${args[@]}"
python3 - <<'PY'
import json
strings = json.load(open("Resources/Localizable.xcstrings", encoding="utf-8"))["strings"]
missing = [k for k, v in strings.items()
           if "en" not in v.get("localizations", {}) and v.get("shouldTranslate", True) is not False]
print(f"{len(strings)} strings, {len(missing)} without English")
for key in missing:
    print("  " + key.replace("\n", "\\n"))
PY
