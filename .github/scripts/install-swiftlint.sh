#!/usr/bin/env bash
# Install the pinned SwiftLint into a directory and print the binary's path.
#
# The version is pinned because the baseline (.swiftlint-baseline.json) records
# what this version reports; bump both together. Linux needs a Swift toolchain
# (for sourcekitd) and libxml2, so swift-lint.sh uses the official Docker image
# there instead; macOS uses the portable build, which needs Xcode.
#
# Usage: bash .github/scripts/install-swiftlint.sh [DIR]   (default ~/.cache/ledger-swiftlint)
set -euo pipefail

version=0.59.1
case "$(uname -s)" in
  Linux)
    asset=swiftlint_linux.zip
    sha256=d39ce53061f0fd800c54741f5e7878399f7d2d73f841f3f93ce2d91352bee0fb ;;
  Darwin)
    asset=portable_swiftlint.zip
    sha256=58f9be8a4677900c945e2c618168223f4dd620a0cc65c9ccc5ea0f70433e89c1 ;;
  *)
    echo "install-swiftlint: unsupported system $(uname -s)" >&2
    exit 1 ;;
esac

dir="${1:-${XDG_CACHE_HOME:-$HOME/.cache}/ledger-swiftlint}/$version"
binary="$dir/swiftlint"
if [[ ! -x "$binary" ]]; then
  mkdir -p "$dir"
  archive="$dir/$asset"
  curl -fsSL -o "$archive" "https://github.com/realm/SwiftLint/releases/download/${version}/${asset}"
  if command -v sha256sum >/dev/null 2>&1; then
    echo "${sha256}  ${archive}" | sha256sum --check --quiet
  else
    echo "${sha256}  ${archive}" | shasum -a 256 --check --quiet
  fi
  python3 -c 'import sys, zipfile; zipfile.ZipFile(sys.argv[1]).extract("swiftlint", sys.argv[2])' "$archive" "$dir"
  chmod +x "$binary"
  rm -f "$archive"
fi
echo "$binary"
