#!/usr/bin/env python3
"""Fail when a change would publish private ledger data.

This repository is public, and agents merge into it on their own, so this is a
last line of defence against real financial data landing in it. Real ledgers
live in a separate private repository (see AGENTS.md); only the sample ledgers
under examples/ belong here.

Checks:
  ledger-file   a .bean or .beancount file outside examples/
  bill-file     a bill export (.csv, .xls, .xlsx, .ofx, .qif) outside examples/
  card-number   a 16 to 19 digit number that passes the Luhn check, as a bank
                card number would, on an added line
  home-path     a personal home directory (/Users/<name>/, /home/<name>/) on an
                added line; it names the machine and often the private ledger

A line that must keep such a number or path carries `privacy-guard: allow`.

Usage:
  privacy-guard.py                     this checkout against origin/main:
                                       commits, uncommitted and untracked files
  privacy-guard.py --base A --head B   the commits A..B (CI)
  privacy-guard.py --all               every tracked file (no home-path check)

Inside GitHub Actions the findings are printed as error annotations.
"""
from __future__ import annotations

import argparse
import os
import re
import subprocess
import sys
from pathlib import Path

LEDGER_SUFFIXES = {".bean", ".beancount"}
BILL_SUFFIXES = {".csv", ".xls", ".xlsx", ".ofx", ".qif"}
ALLOWED_ROOTS = ("examples/",)
ALLOW_MARK = "privacy-guard: allow"
CARD = re.compile(r"(?<![0-9.])[0-9]{16,19}(?![0-9])")
HOME = re.compile(r"/(?:Users|home)/([A-Za-z0-9._-]+)/")
EMAIL = re.compile(r"[A-Za-z0-9._%+-]+@([A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+)")
# Reserved or obviously invented domains, and services whose addresses are not personal.
PLACEHOLDER_DOMAIN = re.compile(r"(^|\.)(example[a-z0-9-]*|test|invalid|localhost)(\.|$)|[A-Z_]")
PUBLIC_DOMAINS = ("github.com", "noreply.github.com", "users.noreply.github.com", "anthropic.com")
GENERIC_HOMES = {"runner", "user", "ubuntu", "you", "me", "name", "username", "USER", "example", "xxx"}


def git(*args: str, cwd: Path) -> str:
    return subprocess.run(["git", *args], cwd=cwd, check=True, capture_output=True, text=True).stdout


def luhn(digits: str) -> bool:
    total = 0
    for index, char in enumerate(reversed(digits)):
        value = int(char)
        if index % 2 == 1:
            value *= 2
            if value > 9:
                value -= 9
        total += value
    return total % 10 == 0


def allowed_path(path: str) -> bool:
    return path.startswith(ALLOWED_ROOTS)


def path_findings(path: str) -> list[tuple[str, int, str]]:
    if allowed_path(path):
        return []
    suffix = Path(path).suffix.lower()
    if suffix in LEDGER_SUFFIXES:
        return [(path, 1, "ledger-file: ledger files belong in the private ledger repository; samples go under examples/")]
    if suffix in BILL_SUFFIXES:
        return [(path, 1, "bill-file: bill exports belong in the private ledger repository; samples go under examples/")]
    return []


def line_findings(path: str, number: int, text: str, check_home: bool) -> list[tuple[str, int, str]]:
    if ALLOW_MARK in text or allowed_path(path):
        return []
    found = []
    for match in CARD.finditer(text):
        if luhn(match.group()):
            found.append((path, number, f"card-number: {match.group()[:4]}… looks like a bank card number"))
    if check_home:
        for match in HOME.finditer(text):
            if match.group(1) not in GENERIC_HOMES:
                found.append((path, number, f"home-path: {match.group()} names a personal machine; use a relative path"))
        for match in EMAIL.finditer(text):
            domain = match.group(1)
            if not PLACEHOLDER_DOMAIN.search(domain) and domain.lower() not in PUBLIC_DOMAINS:
                found.append((path, number, f"email: {match.group()} is a real-looking address; "
                              "use an example.com address or a placeholder such as CARD_STATEMENT_SENDER"))
    return found


def added_lines(diff: str):
    """Yield (path, line number, text) for every added line of a -U0 diff."""
    path = None
    number = 0
    for line in diff.splitlines():
        if line.startswith("+++ "):
            target = line[4:]
            path = target[2:] if target.startswith("b/") else None
        elif line.startswith("@@"):
            match = re.search(r"\+(\d+)", line)
            number = int(match.group(1)) if match else 0
        elif path and line.startswith("+"):
            yield path, number, line[1:]
            number += 1


def read_text(path: Path) -> list[str] | None:
    try:
        data = path.read_bytes()
    except OSError:
        return None
    if b"\0" in data[:8192]:
        return None
    return data.decode("utf-8", errors="replace").splitlines()


def scan_diff(root: Path, base: str, head: str | None) -> list[tuple[str, int, str]]:
    findings = []
    revs = [base, head] if head else [base]
    changed = git("diff", "--name-only", "--diff-filter=AMR", *revs, cwd=root).split()
    untracked = [] if head else git("ls-files", "--others", "--exclude-standard", cwd=root).split()
    for path in changed + untracked:
        findings += path_findings(path)
    diff = git("diff", "-U0", "--no-color", "--no-ext-diff", "--diff-filter=AMR", *revs, cwd=root)
    for path, number, text in added_lines(diff):
        findings += line_findings(path, number, text, check_home=True)
    for path in untracked:
        for number, text in enumerate(read_text(root / path) or [], start=1):
            findings += line_findings(path, number, text, check_home=True)
    return findings


def scan_all(root: Path) -> list[tuple[str, int, str]]:
    findings = []
    for path in git("ls-files", cwd=root).splitlines():
        findings += path_findings(path)
        for number, text in enumerate(read_text(root / path) or [], start=1):
            findings += line_findings(path, number, text, check_home=False)
    return findings


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--base", help="base revision (default: merge base with origin/main)")
    parser.add_argument("--head", help="head revision (default: the working tree)")
    parser.add_argument("--all", action="store_true", help="scan every tracked file")
    parser.add_argument("--root", default=".", help="repository root")
    args = parser.parse_args(argv)
    root = Path(git("rev-parse", "--show-toplevel", cwd=Path(args.root)).strip())

    if args.all:
        findings = scan_all(root)
    else:
        base = args.base or git("merge-base", "origin/main", "HEAD", cwd=root).strip()
        findings = scan_diff(root, base, args.head)

    annotate = os.environ.get("GITHUB_ACTIONS") == "true"
    for path, number, message in findings:
        if annotate:
            print(f"::error file={path},line={number},title=privacy-guard::{message}")
        else:
            print(f"{path}:{number}: {message}")
    if findings:
        print(f"privacy-guard: {len(findings)} finding(s). Move private data to the ledger repository, "
              f"or mark a false positive with `{ALLOW_MARK}`.", file=sys.stderr)
        return 1
    print("privacy-guard: no private ledger data found")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
