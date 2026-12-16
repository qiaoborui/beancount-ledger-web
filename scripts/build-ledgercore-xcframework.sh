#!/usr/bin/env bash
set -euo pipefail

readonly GOMOBILE_VERSION="v0.0.0-20260908204917-8b95e45f8d3e"
readonly XTEXT_VERSION="v0.42.0"
# The on-device Agent links only the providers a phone can use: no Bedrock,
# Vertex, Mistral conversations, Codex or Node extension runtimes.
readonly PIG_STRIP_TAGS="pig_strip_bedrock_converse_stream,pig_strip_google_vertex,pig_strip_mistral_conversations,pig_strip_node_extensions,pig_strip_openai_codex_responses"
readonly IOS_MIN_VERSION="17.0"

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "${script_dir}/.." && pwd)"
server_root="${repo_root}/server"
build_root="${server_root}/.build/ledgercore"
tool_bin="${server_root}/.build/gomobile/${GOMOBILE_VERSION}/bin"
output="${build_root}/LedgerCore.xcframework"

if [[ -z "${DEVELOPER_DIR:-}" && -d "/Applications/Xcode-beta.app/Contents/Developer" ]]; then
  export DEVELOPER_DIR="/Applications/Xcode-beta.app/Contents/Developer"
fi

mkdir -p "${tool_bin}" "${build_root}"
if [[ ! -x "${tool_bin}/gomobile" || ! -x "${tool_bin}/gobind" ]]; then
  GOBIN="${tool_bin}" go install "golang.org/x/mobile/cmd/gomobile@${GOMOBILE_VERSION}"
  GOBIN="${tool_bin}" go install "golang.org/x/mobile/cmd/gobind@${GOMOBILE_VERSION}"
fi

export PATH="${tool_bin}:${PATH}"
staging_dir="$(mktemp -d "${build_root}/staging.XXXXXX")"
trap 'rm -rf "${staging_dir}"' EXIT
source_root="${staging_dir}/source"

mkdir -p "${source_root}/internal"
cp -R "${server_root}/mobilecore" "${source_root}/mobilecore"
cp -R "${server_root}/mobilegit" "${source_root}/mobilegit"
cp -R "${server_root}/mobileagent" "${source_root}/mobileagent"
cp -R "${server_root}/agentmemory" "${source_root}/agentmemory"
cp -R "${server_root}/internal/." "${source_root}/internal/"
cp "${server_root}/go.mod" "${server_root}/go.sum" "${source_root}/"

cd "${source_root}"
go mod edit -go=1.26.0
# scripts/build-swipterm-ios.sh: bind SwiptermKit's network stack into this
# framework, so the App has one Go runtime. Its cgo links libvmm.a, which that
# script extracts for the device and the arm64 simulator only.
bind_targets="ios,iossimulator"
bind_packages=(./mobilecore ./mobilegit ./mobileagent)
if [[ -n "${SWIPTERMKIT_ROOT:-}" ]]; then
  go mod edit -go="$(go mod edit -json "${SWIPTERMKIT_ROOT}/go.mod" | python3 -c 'import json,sys; print(json.load(sys.stdin)["Go"])')"
  # The zero pseudo-version: the replace below supplies the code.
  swiptermkit_require="github.com/swipt-automation/SwiptermKit@v0.0.0-00010101000000-000000000000" # privacy-guard: allow (Go module version, not an address)
  go mod edit \
    -require="$swiptermkit_require" \
    -replace=github.com/swipt-automation/SwiptermKit="${SWIPTERMKIT_ROOT}"
  bind_targets="ios/arm64,iossimulator/arm64"
  bind_packages+=(github.com/swipt-automation/SwiptermKit/libswipterm)
  # gobind type-checks the packages for GOOS=ios with cgo on but without a C
  # compiler for it, and the network stack's VM binding is cgo only. Any iOS
  # clang does for type-checking; gomobile sets its own for the real build.
  export CGO_ENABLED=1
  export CC="$(xcrun --sdk iphoneos --find clang) -isysroot $(xcrun --sdk iphoneos --show-sdk-path) -arch arm64 -miphoneos-version-min=${IOS_MIN_VERSION}"
fi
go mod edit \
  -require="golang.org/x/mobile@${GOMOBILE_VERSION}" \
  -require="golang.org/x/text@${XTEXT_VERSION}" \
  -tool=golang.org/x/mobile/cmd/gobind
go mod download golang.org/x/mobile golang.org/x/text
go get -tool "golang.org/x/mobile/cmd/gobind@${GOMOBILE_VERSION}"
if [[ -n "${SWIPTERMKIT_ROOT:-}" ]]; then
  # Something must import it, or tidy drops the requirement.
  mkdir -p internal/swiptermlink
  printf 'package swiptermlink\n\nimport _ "github.com/swipt-automation/SwiptermKit/libswipterm"\n' > internal/swiptermlink/link.go
  go mod tidy
fi

"${tool_bin}/gomobile" bind \
  -target="${bind_targets}" \
  -iosversion="${IOS_MIN_VERSION}" \
  -tags="${PIG_STRIP_TAGS}" \
  -ldflags="-s -w" \
  -trimpath \
  -o "${staging_dir}/LedgerCore.xcframework" \
  "${bind_packages[@]}"

# LEDGERCORE_MACCATALYST=1 adds a Mac Catalyst slice. It is bound separately
# because SwiptermKit's VM (libvmm.a) exists for iOS only: the Catalyst slice
# carries LedgerCore without the built-in Linux engine, and the App compiles
# LedgerLinuxEngine out there (it has no SwiptermKit on Catalyst).
if [[ "${LEDGERCORE_MACCATALYST:-}" == "1" ]]; then
  catalyst_root="${staging_dir}/catalyst"
  mkdir -p "${catalyst_root}"
  cp -R "${server_root}/mobilecore" "${server_root}/mobilegit" "${server_root}/mobileagent" \
    "${server_root}/agentmemory" "${catalyst_root}/"
  mkdir -p "${catalyst_root}/internal"
  cp -R "${server_root}/internal/." "${catalyst_root}/internal/"
  cp "${server_root}/go.mod" "${server_root}/go.sum" "${catalyst_root}/"
  (
    cd "${catalyst_root}"
    unset CC CGO_ENABLED
    go mod edit -go=1.26.0
    go mod edit \
      -require="golang.org/x/mobile@${GOMOBILE_VERSION}" \
      -require="golang.org/x/text@${XTEXT_VERSION}" \
      -tool=golang.org/x/mobile/cmd/gobind
    go get -tool "golang.org/x/mobile/cmd/gobind@${GOMOBILE_VERSION}"
    "${tool_bin}/gomobile" bind \
      -target=maccatalyst \
      -iosversion="${IOS_MIN_VERSION}" \
      -tags="${PIG_STRIP_TAGS}" \
      -ldflags="-s -w" \
      -trimpath \
      -o "${staging_dir}/catalyst-out/LedgerCore.xcframework" \
      ./mobilecore ./mobilegit ./mobileagent
  )
  slices=()
  for framework in "${staging_dir}"/LedgerCore.xcframework/*/LedgerCore.framework \
    "${staging_dir}"/catalyst-out/LedgerCore.xcframework/*/LedgerCore.framework; do
    slices+=(-framework "${framework}")
  done
  xcodebuild -create-xcframework "${slices[@]}" -output "${staging_dir}/Merged.xcframework" >/dev/null
  rm -rf "${staging_dir}/LedgerCore.xcframework"
  mv "${staging_dir}/Merged.xcframework" "${staging_dir}/LedgerCore.xcframework"
fi

rm -rf "${output}"
mv "${staging_dir}/LedgerCore.xcframework" "${output}"
printf '%s\n' "${output}"
