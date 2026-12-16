#!/bin/bash
# Prints 24 hex characters that change whenever the embedded Python runtime
# does: the interpreter and stdlib, Beancount and its packages, the
# ledger_validator bridge, and the packaging script. See
# build-beancount-ios-resources.sh, which ships it in the app.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD="$ROOT/server/.build/beancount-ios"
{
    (cd "$BUILD" && find packages BeancountRuntime.xcframework upstream/Python.xcframework -type f \
        -not -path '*/__pycache__/*' -not -name '.DS_Store' -print0 | LC_ALL=C sort -z | xargs -0 shasum -a 256)
    (cd "$ROOT" && shasum -a 256 App/LedgerMobile/Runtime/ledger_validator.py \
        scripts/build-beancount-ios-resources.sh scripts/python-runtime-fingerprint.sh)
} | shasum -a 256 | cut -c1-24
