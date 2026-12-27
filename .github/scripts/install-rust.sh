#!/usr/bin/env bash
# Install the pinned Rust toolchain the embedded Beancount runtime
# (App/LedgerMobile/Runtime/rustledger-runtime) builds with, and print the
# environment that selects it, for `eval`:
#
#   eval "$(bash .github/scripts/install-rust.sh)"
#
# It lives in its own RUSTUP_HOME and CARGO_HOME under DIR, so a self-hosted
# runner gets it without touching the runner user's own ~/.cargo, and a
# runner that already has it only checks the toolchain. On macOS it also adds
# the iOS targets scripts/build-beancount-ios.sh builds.
#
# Usage: bash .github/scripts/install-rust.sh [DIR]   (default ~/.cache/ledger-rust)
set -euo pipefail

toolchain=1.97.1
rustup_version=1.29.3
case "$(uname -s)-$(uname -m)" in
  Darwin-arm64)
    triple=aarch64-apple-darwin
    sha256=63752a1919a3a4793173ec70f8f212621a7ce38ba6a246095984482f4de20f9f
    targets=(aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-ios) ;;
  Linux-x86_64)
    triple=x86_64-unknown-linux-gnu
    sha256=b1c8cb14e30889e7e2999e6b69e62d9e9b9ffc0f4df8180564d306d9680e6c55
    targets=() ;;
  Linux-aarch64)
    triple=aarch64-unknown-linux-gnu
    sha256=9f608c142e0e38a78957d0661ba1dfaf0b6fb37184cfaa4b9a0aa57af6184282
    targets=() ;;
  *)
    echo "install-rust: unsupported system $(uname -s) $(uname -m)" >&2
    exit 1 ;;
esac

dir="${1:-${XDG_CACHE_HOME:-$HOME/.cache}/ledger-rust}"
export RUSTUP_HOME="$dir/rustup" CARGO_HOME="$dir/cargo"
rustup="$CARGO_HOME/bin/rustup"
if [[ ! -x "$rustup" ]]; then
  mkdir -p "$dir"
  init="$dir/rustup-init"
  curl -fsSL -o "$init" \
    "https://static.rust-lang.org/rustup/archive/${rustup_version}/${triple}/rustup-init"
  if ! echo "$sha256  $init" | shasum -a 256 -c - >/dev/null; then
    rm -f "$init"
    echo "install-rust: rustup-init checksum mismatch" >&2
    exit 1
  fi
  chmod +x "$init"
  "$init" -y --no-modify-path --profile minimal --default-toolchain none >&2
  rm -f "$init"
fi
# Both are no-ops once installed, so a warm runner only pays for the check.
"$rustup" toolchain install "$toolchain" --profile minimal >&2
if (( ${#targets[@]} )); then
  "$rustup" target add --toolchain "$toolchain" "${targets[@]}" >&2
fi

printf 'export RUSTUP_HOME=%q CARGO_HOME=%q RUSTUP_TOOLCHAIN=%q PATH=%q:"$PATH"\n' \
  "$RUSTUP_HOME" "$CARGO_HOME" "$toolchain" "$CARGO_HOME/bin"
