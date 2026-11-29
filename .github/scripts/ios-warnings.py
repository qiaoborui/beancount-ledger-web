#!/usr/bin/env python3
"""Keep the iOS app's compiler warnings from growing.

Reads the warnings from an `xcodebuild` log. CI builds incrementally, so a log
holds the warnings of the files that were recompiled; a file a pull request
changes is always among them. So the check looks only at the changed files:
each may have at most as many warnings as .github/ios-warnings-baseline.json
records for it (a file it does not list may have none). The baseline comes from
a clean build and only ever shrinks.

Usage:
  ios-warnings.py check LOG --base SHA [--baseline FILE]
      fail if a file changed since SHA has more warnings than its baseline
  ios-warnings.py record LOG --out FILE
      write the per-file warning counts of a clean build's log

Inside GitHub Actions the new warnings are printed as annotations.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
from collections import defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
DEFAULT_BASELINE = ROOT / ".github/ios-warnings-baseline.json"
WARNING = re.compile(r"^(/[^:\n]+\.swift):(\d+):(\d+): warning: (.*)$")


def warnings_by_file(log: Path) -> dict[str, list[tuple[int, int, str]]]:
    root = str(ROOT).rstrip("/") + "/"
    found: dict[str, set[tuple[int, int, str]]] = defaultdict(set)
    for line in log.read_text(errors="replace").splitlines():
        match = WARNING.match(line)
        if not match:
            continue
        path, row, column, message = match.groups()
        path = os.path.normpath(path)
        if not path.startswith(root):
            continue
        found[path[len(root):]].add((int(row), int(column), message))
    return {path: sorted(items) for path, items in found.items()}


def changed_files(base: str) -> set[str]:
    output = subprocess.run(["git", "diff", "--name-only", "--diff-filter=AMR", base, "HEAD"],
                            cwd=ROOT, check=True, capture_output=True, text=True).stdout
    return {line for line in output.splitlines() if line.endswith(".swift")}


def check(log: Path, base: str, baseline_path: Path) -> int:
    baseline = json.loads(baseline_path.read_text()) if baseline_path.exists() else {}
    warnings = warnings_by_file(log)
    annotate = os.environ.get("GITHUB_ACTIONS") == "true"
    failed = []
    for path in sorted(changed_files(base)):
        items = warnings.get(path, [])
        allowed = int(baseline.get(path, 0))
        if len(items) <= allowed:
            continue
        failed.append(path)
        print(f"{path}: {len(items)} warning(s), baseline allows {allowed}")
        for row, column, message in items:
            text = message.replace("%", "%25").replace("\r", "%0D")
            if annotate:
                print(f"::error file={path},line={row},col={column},title=new compiler warning::{text}")
            else:
                print(f"  {path}:{row}:{column}: {message}")
    if failed:
        print(f"ios-warnings: {len(failed)} changed file(s) gained compiler warnings. Fix the warnings in "
              f"those files; the baseline only shrinks.", file=sys.stderr)
        return 1
    print("ios-warnings: no new compiler warnings in the changed files")
    return 0


def record(log: Path, out: Path) -> int:
    counts = {path: len(items) for path, items in sorted(warnings_by_file(log).items())}
    out.write_text(json.dumps(counts, indent=2, ensure_ascii=False) + "\n")
    print(f"ios-warnings: {sum(counts.values())} warning(s) in {len(counts)} file(s) written to {out}")
    return 0


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = parser.add_subparsers(dest="command", required=True)
    check_parser = sub.add_parser("check")
    check_parser.add_argument("log", type=Path)
    check_parser.add_argument("--base", required=True)
    check_parser.add_argument("--baseline", type=Path, default=DEFAULT_BASELINE)
    record_parser = sub.add_parser("record")
    record_parser.add_argument("log", type=Path)
    record_parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args(argv)
    if args.command == "check":
        return check(args.log, args.base, args.baseline)
    return record(args.log, args.out)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
