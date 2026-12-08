#!/usr/bin/env bash
# Print "<version> <build>" for the release tag on the commit being packaged.
#
# The release tag is the only place a version is declared: project.yml is not
# edited per release, and nothing is written back after packaging. The build
# number is derived from the version as MAJOR*10000 + MINOR*100 + PATCH, so a
# newer release always carries a higher build (SideStore and AltStore only offer
# a higher one as an update) and re-running the same tag yields the same number.
#
# With --newest it prints only the newest release version in the current
# generation, without needing a tag on HEAD: development builds use it so the
# version inside the app matches the published line instead of project.yml.
#
# Usage: bash scripts/ios-release-version.sh [--newest] [REPOSITORY_ROOT]
set -euo pipefail

newest_only=0
if [[ "${1:-}" == "--newest" ]]; then
  newest_only=1
  shift
fi
repo_root="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"

# Only exact vX.Y.Z tags without leading zeros count, so the tag reads the same
# as the version inside the app. Tags are compared as version numbers, never by
# commit date, so re-tagging an older commit cannot move the release backwards.
release_tags() {
  grep -E '^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$' | sed 's/^v//' | sort -t. -k1,1n -k2,2n -k3,3n
}

# A generation marker restarts the numbering: only tags on the marker's commit
# or a descendant count. Without the file every tag is one generation, as
# before. scripts/ios-release-generation explains when and why it is used.
generation_marker="$repo_root/scripts/ios-release-generation"
generation_commit=""
if [[ -f "$generation_marker" ]]; then
  generation_commit="$(git -C "$repo_root" log -1 --format=%H -- scripts/ios-release-generation)"
fi
in_generation() {
  [[ -z "$generation_commit" ]] && return 0
  local tag_commit
  tag_commit="$(git -C "$repo_root" rev-list -n 1 "v$1")"
  git -C "$repo_root" merge-base --is-ancestor "$generation_commit" "$tag_commit"
}

if (( newest_only )); then
  newest="$(git -C "$repo_root" tag --list | release_tags | while read -r candidate; do
    if in_generation "$candidate"; then echo "$candidate"; fi
  done | tail -n 1 || true)"
  if [[ -z "$newest" ]]; then
    echo "No release tag in this generation." >&2
    exit 1
  fi
  echo "$newest"
  exit 0
fi

version="$(git -C "$repo_root" tag --points-at HEAD | release_tags | while read -r candidate; do
  if in_generation "$candidate"; then echo "$candidate"; fi
done | tail -n 1 || true)"
if [[ -z "$version" ]]; then
  echo "HEAD has no release tag. Tag the commit to ship with 'git tag -a v<MAJOR>.<MINOR>.<PATCH>' and package from that tag." >&2
  exit 1
fi
newest="$(git -C "$repo_root" tag --list | release_tags | while read -r candidate; do
  if in_generation "$candidate"; then echo "$candidate"; fi
done | tail -n 1)"
if [[ "$version" != "$newest" ]]; then
  echo "v$version is not the newest release tag in this generation (v$newest); only the newest release can be packaged." >&2
  exit 1
fi

IFS=. read -r major minor patch <<<"$version"
if (( minor > 99 || patch > 99 )); then
  echo "v$version: MINOR and PATCH must stay below 100 for the derived build number to keep increasing." >&2
  exit 1
fi
echo "$version $(( major * 10000 + minor * 100 + patch ))"
