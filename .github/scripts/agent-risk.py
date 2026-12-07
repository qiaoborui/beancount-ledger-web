#!/usr/bin/env python3
"""List the changed paths an agent may not merge on its own.

The multica squad merges pull requests automatically once `Gate` and the
`agent-review` status pass (branch protection requires only `Gate`; the
squad's Leader waits for `agent-review`). Changes to what decides those checks, to how the
app is signed and shipped, or to its version stay with the maintainer:
.github/scripts/agent-review.sh posts `agent-review` as pending for them.

  agent-risk.py [PATH ...]     paths as arguments, or one per line on stdin

Prints each risky path with the reason and exits 1 when there is one, 0
otherwise.
"""
from __future__ import annotations

import fnmatch
import sys

# (pattern, reason). fnmatch: `*` also matches `/`.
RULES: list[tuple[str, str]] = [
    (".github/*", "CI, its scripts and baselines"),
    (".swiftlint.yml", "lint configuration"),
    (".swiftlint-baseline.json", "lint baseline"),
    (".gitleaks.toml", "secret scan configuration"),
    ("scripts/verify.sh", "the verify loop"),
    ("scripts/fix.sh", "the verify loop"),
    ("Makefile", "the verify loop"),
    ("scripts/ios-release-*", "release"),
    ("scripts/build-ios-ipa.sh", "release packaging"),
    ("scripts/build-ios-team-signed.sh", "signing"),
    ("scripts/publish-sidestore-release.py", "release publishing"),
    ("scripts/stamp-ios-build-commit.sh", "release stamping"),
    ("App/LedgerMobile/project.yml", "app version, targets and signing"),
    ("*.entitlements", "entitlements"),
    ("*.xcconfig", "build settings"),
    ("docs/agents/*", "the squad's own rules"),
    ("AGENTS.md", "the agents' instructions"),
    ("CLAUDE.md", "the agents' instructions"),
]


def risky(paths: list[str]) -> list[tuple[str, str]]:
    found = []
    for path in paths:
        for pattern, reason in RULES:
            if fnmatch.fnmatchcase(path, pattern):
                found.append((path, reason))
                break
    return found


def main(argv: list[str]) -> int:
    paths = argv or [line.strip() for line in sys.stdin if line.strip()]
    found = risky(paths)
    for path, reason in found:
        print(f"{path}: {reason}")
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
