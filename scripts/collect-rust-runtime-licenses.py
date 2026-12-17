#!/usr/bin/env python3
"""Collect the licence texts of every crate linked into the iOS runtime.

The embedded Beancount runtime (App/LedgerMobile/Runtime/rustledger-runtime)
is a static library linked into the app executable, so the app has to carry
the notices of every crate in it. This walks Cargo's resolved graph for the
iOS target, following normal dependencies only (build scripts and dev
dependencies are not linked), and writes:

  <output>/CRATES.md            one row per crate: name, version, licence, source
  <output>/<name>-<version>/    the crate's own LICENSE/COPYING/NOTICE files
  <output>/THIRD_PARTY.md       App/LedgerMobile/Runtime/THIRD_PARTY.md

A crate that ships no licence file must have a vendored text under
App/LedgerMobile/Runtime/licenses (rustledger publishes its crates without its
GPL-3.0 LICENSE); otherwise this fails, so a new dependency cannot slip in
without its notice.

Usage: collect-rust-runtime-licenses.py <Cargo.toml> <output directory>
"""
import json
import re
import shutil
import subprocess
import sys
from pathlib import Path

RUNTIME = Path(__file__).resolve().parent.parent / "App/LedgerMobile/Runtime"
TARGET = "aarch64-apple-ios"
LICENSE_FILE = re.compile(r"^(licen[sc]e|copying|notice|unlicense)", re.IGNORECASE)
# Crates published without a licence file, and the text that covers them.
VENDORED = {"rustledger-": RUNTIME / "licenses/rustledger-LICENSE"}


def linked_packages(manifest: Path) -> list[dict]:
    metadata = json.loads(subprocess.run(
        ["cargo", "metadata", "--format-version", "1", "--locked",
         "--filter-platform", TARGET, "--manifest-path", str(manifest)],
        check=True, capture_output=True, text=True).stdout)
    packages = {package["id"]: package for package in metadata["packages"]}
    nodes = {node["id"]: node for node in metadata["resolve"]["nodes"]}
    seen, pending = set(), [metadata["resolve"]["root"]]
    while pending:
        for dependency in nodes[pending.pop()]["deps"]:
            normal = any(kind["kind"] is None for kind in dependency["dep_kinds"])
            if normal and dependency["pkg"] not in seen:
                seen.add(dependency["pkg"])
                pending.append(dependency["pkg"])
    return sorted((packages[i] for i in seen), key=lambda p: (p["name"], p["version"]))


def vendored_text(name: str) -> Path | None:
    for prefix, path in VENDORED.items():
        if name.startswith(prefix):
            return path
    return None


def main() -> int:
    if len(sys.argv) != 3:
        print(__doc__.strip().splitlines()[-1], file=sys.stderr)
        return 2
    manifest, output = Path(sys.argv[1]), Path(sys.argv[2])
    if output.exists():
        shutil.rmtree(output)
    output.mkdir(parents=True)
    rows, missing = [], []
    for package in linked_packages(manifest):
        name, version = package["name"], package["version"]
        source = Path(package["manifest_path"]).parent
        files = sorted(p for p in source.iterdir() if p.is_file() and LICENSE_FILE.match(p.name))
        if not files and (fallback := vendored_text(name)) is not None:
            files = [fallback]
        if not files:
            missing.append(f"{name} {version}")
            continue
        destination = output / f"{name}-{version}"
        destination.mkdir()
        for path in files:
            shutil.copyfile(path, destination / path.name)
        rows.append(f"| {name} | {version} | {package.get('license') or 'see files'} | "
                    f"{package.get('repository') or ''} |")
    if missing:
        print("No licence text for: " + ", ".join(missing), file=sys.stderr)
        print(f"Vendor one under {RUNTIME / 'licenses'} and map it in VENDORED.", file=sys.stderr)
        return 1
    (output / "CRATES.md").write_text(
        "# Crates linked into the embedded Beancount runtime\n\n"
        "Each crate's licence files are in the folder named after it.\n\n"
        "| Crate | Version | Licence | Source |\n|---|---|---|---|\n" + "\n".join(rows) + "\n")
    shutil.copyfile(RUNTIME / "THIRD_PARTY.md", output / "THIRD_PARTY.md")
    print(f"Collected licences of {len(rows)} crates into {output}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
