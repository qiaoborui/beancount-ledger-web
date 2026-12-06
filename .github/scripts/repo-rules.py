#!/usr/bin/env python3
"""Check the repository rules that used to live only as prose in AGENTS.md.

Each check replaces an instruction an agent had to read and remember:

  doc-paths     a repository path an agent instruction file cites exists
  doc-budget    AGENTS.md stays within its byte budget
  handoffs      docs/handoffs notes carry a task ID, a status and an update time
  ios-english   every string in Localizable.xcstrings has an English value
  ios-strings   every Chinese UI literal in the app's Swift code is in the
                catalog, so `scripts/sync-ios-strings.sh` was run (literals the
                compiler never extracts are listed in the baseline, which only
                shrinks)
  env-examples  an environment variable the server newly reads in config.go is in
                .env.example and .env.selfhost.example (needs --base)
  app-version   MARKETING_VERSION and CURRENT_PROJECT_VERSION in project.yml
                are unchanged: a release tag declares the version (needs --base)

  repo-rules.py [--base REV] [--only CHECK ...]

Prints one line per violation and exits 1 when there is one.
"""
from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]

# Files an agent loads as instructions. Paths they cite must exist.
INSTRUCTION_FILES = ["AGENTS.md", "docs/agents/README.md", ".agents/skills/ios-release/SKILL.md"]
AGENTS_MD_BUDGET = 1000  # bytes; the 2026-12-06 ablation found no longer text earned its context

HANDOFF_DIR = "docs/handoffs"
HANDOFF_STATUS = re.compile(r"(status|状态)\W{0,6}[^\n]{0,20}?\b(active|blocked|completed)", re.I)
HANDOFF_UPDATED = re.compile(r"(updated|更新于|最后更新)[^\n]*\d{4}-\d{2}-\d{2}", re.I)

XCSTRINGS = "App/LedgerMobile/Resources/Localizable.xcstrings"
SWIFT_SOURCES = "App/LedgerMobile/Sources"
STRINGS_BASELINE = ".github/ios-strings-baseline.json"
UI_LITERAL = re.compile(
    r'\b(?:Text|Button|Label|Toggle|Section|Menu|navigationTitle|LocalizedStringKey|String\(localized:)'
    r'\s*\(?\s*"((?:[^"\\]|\\.)*)"')
CJK = re.compile(r"[一-鿿]")

SERVER_CONFIG = "server/internal/app/config.go"
ENV_EXAMPLES = (".env.example", ".env.selfhost.example")
ENV_READ = re.compile(r'\b(?:env[A-Za-z]*|os\.Getenv|os\.LookupEnv)\("([A-Z][A-Z0-9_]+)"')

PROJECT_YML = "App/LedgerMobile/project.yml"
VERSION_KEYS = ("MARKETING_VERSION", "CURRENT_PROJECT_VERSION")


def git(*args: str) -> str:
    return subprocess.run(["git", *args], cwd=ROOT, check=True, capture_output=True, text=True).stdout


def tracked() -> tuple[set[str], set[str]]:
    files = set(filter(None, git("ls-files", "--cached", "--others", "--exclude-standard").split("\n")))
    dirs = set()
    for path in files:
        while "/" in path:
            path = path.rsplit("/", 1)[0]
            dirs.add(path)
    return files, dirs


def cited_paths(text: str, roots: set[str]) -> list[str]:
    """Backticked tokens that start at a top-level entry of this repository."""
    found = []
    for token in re.findall(r"`([^`\s]+)`", text):
        token = token.rstrip("/.,:")
        if any(ch in token for ch in "<>*{}$…") or token.startswith(("http", "/", "~")):
            continue
        if token.split("/", 1)[0] in roots and ("/" in token or "." in token):
            found.append(token)
    return found


def check_doc_paths() -> list[str]:
    files, dirs = tracked()
    roots = {p.split("/", 1)[0] for p in files}
    problems = []
    for doc in INSTRUCTION_FILES:
        path = ROOT / doc
        if not path.exists():
            continue
        for token in cited_paths(path.read_text(encoding="utf-8"), roots):
            if token not in files and token not in dirs:
                problems.append(f"{doc}: cites `{token}`, which does not exist")
    return problems


def check_doc_budget() -> list[str]:
    size = len((ROOT / "AGENTS.md").read_bytes())
    if size > AGENTS_MD_BUDGET:
        return [f"AGENTS.md: {size} bytes, over the {AGENTS_MD_BUDGET}-byte budget; "
                "turn the new rule into a check instead of prose"]
    return []


def check_handoff(name: str, text: str) -> list[str]:
    head = "\n".join(text.splitlines()[:20])
    problems = []
    if Path(name).stem not in text:
        problems.append(f"{name}: does not name its task ID `{Path(name).stem}`")
    if not HANDOFF_STATUS.search(head):
        problems.append(f"{name}: no status (active, blocked or completed) in the first 20 lines")
    if not HANDOFF_UPDATED.search(head):
        problems.append(f"{name}: no last-updated date in the first 20 lines")
    return problems


def check_handoffs() -> list[str]:
    problems = []
    for path in sorted((ROOT / HANDOFF_DIR).glob("*.md")):
        if path.name.lower() == "readme.md":
            continue
        problems += check_handoff(f"{HANDOFF_DIR}/{path.name}", path.read_text(encoding="utf-8"))
    return problems


def catalog() -> dict:
    return json.loads((ROOT / XCSTRINGS).read_text(encoding="utf-8"))["strings"]


def check_ios_english() -> list[str]:
    return [f"{XCSTRINGS}: {key!r} has no English" for key, value in catalog().items()
            if key.strip() and "en" not in value.get("localizations", {})
            and value.get("shouldTranslate", True) is not False]


def ui_literals(text: str) -> list[str]:
    found = []
    for match in UI_LITERAL.finditer(text):
        literal = match.group(1)
        if CJK.search(literal) and "\\(" not in literal:
            found.append(literal.replace("\\n", "\n").replace('\\"', '"'))
    return found


def check_ios_strings() -> list[str]:
    keys = set(catalog())
    baseline = set(json.loads((ROOT / STRINGS_BASELINE).read_text(encoding="utf-8")))
    problems = []
    for path in sorted((ROOT / SWIFT_SOURCES).rglob("*.swift")):
        for literal in ui_literals(path.read_text(encoding="utf-8")):
            if literal not in keys and literal not in baseline:
                problems.append(f"{path.relative_to(ROOT)}: {literal!r} is not in {XCSTRINGS}; "
                                "run `bash scripts/sync-ios-strings.sh` and add its English")
    return problems


def env_vars(text: str) -> set[str]:
    return set(ENV_READ.findall(text))


def check_env_examples(base: str | None) -> list[str]:
    path = ROOT / SERVER_CONFIG
    if not base or not path.exists():
        return []
    try:
        before = env_vars(git("show", f"{base}:{SERVER_CONFIG}"))
    except subprocess.CalledProcessError:
        before = set()
    problems = []
    for name in sorted(env_vars(path.read_text(encoding="utf-8")) - before):
        for example in ENV_EXAMPLES:
            target = ROOT / example
            if target.exists() and name not in target.read_text(encoding="utf-8"):
                problems.append(f"{example}: the server now reads {name} ({SERVER_CONFIG}); "
                                "document it here with a safe example value")
    return problems


def version_values(text: str) -> dict[str, str]:
    return {key: m.group(1) for key in VERSION_KEYS
            if (m := re.search(rf"^\s*{key}:\s*\"?([^\"\n]*)\"?", text, re.M))}


def check_app_version(base: str | None) -> list[str]:
    if not base:
        return []
    try:
        before = version_values(git("show", f"{base}:{PROJECT_YML}"))
    except subprocess.CalledProcessError:
        return []
    after = version_values((ROOT / PROJECT_YML).read_text(encoding="utf-8"))
    return [f"{PROJECT_YML}: {key} changed {before.get(key)!r} -> {after.get(key)!r}; "
            "a release tag declares the version, see .agents/skills/ios-release/SKILL.md"
            for key in VERSION_KEYS if before.get(key) != after.get(key)]


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--base", help="base revision for app-version")
    parser.add_argument("--only", nargs="*", help="run only these checks")
    args = parser.parse_args(argv)
    checks = {
        "doc-paths": check_doc_paths,
        "doc-budget": check_doc_budget,
        "handoffs": check_handoffs,
        "ios-english": check_ios_english,
        "ios-strings": check_ios_strings,
        "env-examples": lambda: check_env_examples(args.base),
        "app-version": lambda: check_app_version(args.base),
    }
    problems = []
    for name, check in checks.items():
        if not args.only or name in args.only:
            problems += check()
    for problem in problems:
        print(problem)
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
