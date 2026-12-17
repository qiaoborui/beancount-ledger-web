"""Guards for the path-to-area table in plan-components.sh (stdlib only)."""
import json
import shutil
from pathlib import Path
import subprocess
import unittest

ROOT = Path(__file__).resolve().parents[2]
PLANNER = ROOT / ".github/scripts/plan-components.sh"
AREAS = {"repo", "ledgercore", "swift_lint", "ios", "ios_app", "ios_widgets", "ios_e2e", "ios_runtime", "release"}
SELECT = ROOT / ".github/scripts/e2e-select.sh"


def plan(*args, paths=()):
    result = subprocess.run(
        ["bash", str(PLANNER), *args],
        input="".join(f"{path}\n" for path in paths),
        capture_output=True, text=True, check=True,
    )
    return json.loads(result.stdout)


def enabled(*paths):
    """Areas a change turns on, minus `repo`, which every change turns on."""
    return {area for area, on in plan(paths=paths).items() if on and area != "repo"}


class PlanComponentsTests(unittest.TestCase):
    def test_reports_every_area(self):
        self.assertEqual(set(plan(paths=[]).keys()), AREAS)

    def test_all_turns_everything_on(self):
        self.assertEqual({area for area, on in plan("--all").items() if on}, AREAS)

    def test_each_path_runs_only_its_area(self):
        cases = {
            # CI serves the iOS app only.
            "web/src/components/ledger/App.tsx": set(),
            "web/package.json": set(),
            "agent/src/bub_ledger/plugin.py": set(),
            ".agents/skills/telegram-ledger-agent/SKILL.md": set(),
            "docker/docker-compose.selfhost.yml": set(),
            "scripts/selfhost/beancount-ledger-deploy-submit": set(),
            ".env.selfhost.example": set(),
            ".github/scripts/test-deploy-selfhost-submit.sh": set(),
            "server/internal/app/ledger.go": {"ledgercore", "ios_app"},
            "server/mobilecore/core.go": {"ledgercore", "ios_app"},
            "server/go.mod": {"ledgercore", "ios_app"},
            "server/internal/app/ledger_test.go": {"ledgercore"},
            "server/cmd/ledger-web/main.go": set(),
            "server/internal/httpservice/server.go": set(),
            "server/internal/logging/logging.go": set(),
            "server/internal/automation/runner.go": set(),
            "examples/minimal-ledger/main.bean": {"ledgercore"},
            ".github/scripts/ledgercore-packages.sh": {"ledgercore"},
            ".github/scripts/privacy-guard.py": set(),
            ".github/scripts/agent-risk.py": set(),
            ".github/scripts/agent-review.sh": set(),
            ".gitleaks.toml": set(),
            ".swiftlint.yml": {"swift_lint"},
            ".swiftlint-baseline.json": {"swift_lint"},
            ".github/scripts/swift-lint.sh": {"swift_lint"},
            ".github/scripts/ios-warnings.py": {"swift_lint", "ios_app", "ios_widgets"},
            ".github/ios-warnings-baseline.json": {"swift_lint", "ios_app", "ios_widgets"},
            "App/LedgerMobile/Resources/Localizable.xcstrings": {"ios_app"},
            "App/LedgerMobile/Sources/RootView.swift": {"ios_app", "swift_lint"},
            "App/LedgerMobile/Sources/LedgerSession.swift": {"ios", "ios_app", "swift_lint"},
            "App/LedgerMobile/Tests/LedgerSessionTests.swift": {"ios", "ios_app", "swift_lint"},
            "App/LedgerMobile/UITests/LocalLedgerUITests.swift": {"ios_app", "swift_lint"},
            "App/LedgerMobile/ShareExtension/ShareViewController.swift": {"ios_app", "swift_lint"},
            "App/LedgerMobile/WidgetExtension/QuickRecordWidget.swift": {"ios_widgets", "swift_lint"},
            "App/LedgerMobile/WidgetTests/LedgerWidgetVisualTests.swift": {"ios_widgets", "swift_lint"},
            "App/LedgerMobile/project.yml": {"ios_app", "ios_widgets"},
            "App/LedgerMobile/Package.swift": {"ios"},
            "App/LedgerMobile/Runtime/rustledger-runtime/src/lib.rs": {"ios_runtime", "ledgercore", "ios_app"},
            ".github/scripts/install-rust.sh": {"ios_runtime", "ios_app"},
            "scripts/collect-rust-runtime-licenses.py": {"ios_app"},
            "scripts/build-ledgercore-xcframework.sh": {"ios_app"},
            "scripts/build-linux-ios.sh": {"ios_app"},
            "App/LedgerMobile/Linux/LedgerLinux.c": {"ios_app"},
            ".github/scripts/ios-app-check.sh": {"ios_app", "ios_widgets", "ios_e2e"},
            ".github/scripts/e2e-select.sh": {"ios_e2e"},
            # The e2e tests; the job picks which of them a pull request runs.
            "e2e/tests/overview.e2e.ts": {"ios_e2e"},
            "e2e/tests/support.ts": {"ios_e2e"},
            "e2e/package.json": {"ios_e2e"},
            "e2e/README.md": set(),
            ".github/scripts/select-xcode.sh": {"ios", "ios_app", "ios_widgets"},
            "scripts/build-ios-ipa.sh": {"release"},
            "scripts/ios-release-version.sh": {"release"},
            "scripts/publish-sidestore-release.py": {"release"},
            "scripts/build-ios-team-signed.sh": {"release"},
            ".github/workflows/ios-release.yml": {"release"},
        }
        for path, expected in cases.items():
            with self.subTest(path=path):
                self.assertEqual(enabled(path), expected)

    def test_shared_widget_sources_come_from_project_yml(self):
        # MoneyText.swift is listed by the widget target; RootView.swift is not.
        self.assertEqual(enabled("App/LedgerMobile/Sources/MoneyText.swift"),
                         {"ios", "ios_app", "ios_widgets", "swift_lint"})
        self.assertEqual(enabled("App/LedgerMobile/Resources/Fonts/IBMPlexSans-Regular.ttf"),
                         {"ios_app", "ios_widgets"})
        project = (ROOT / "App/LedgerMobile/project.yml").read_text()
        self.assertIn("- path: Sources/MoneyText.swift", project)
        self.assertNotIn("- path: Sources/RootView.swift", project)

    def test_package_sources_come_from_package_swift(self):
        # The package lists LedgerSession.swift; RootView.swift is excluded.
        package = (ROOT / "App/LedgerMobile/Package.swift").read_text()
        self.assertIn('"LedgerSession.swift"', package)
        self.assertIn('"RootView.swift"', package.split("sources:")[0])

    def test_backend_only_go_packages_stay_out_of_ledgercore(self):
        # The planner skips the app for these server paths. Fail if LedgerCore
        # (gomobile binds server/mobile*) ever starts importing one of them.
        backend_only = ("/cmd/", "/internal/httpservice", "/internal/logging", "/internal/automation")
        if shutil.which("go") is None:
            self.skipTest("go is not installed")
        server = ROOT / "server"
        result = subprocess.run(
            ["go", "list", "-deps", "-f", "{{.Dir}}", "./mobilecore", "./mobilegit", "./mobileagent"],
            cwd=server, capture_output=True, text=True,
        )
        if result.returncode != 0:
            self.skipTest("go list failed: " + result.stderr.strip()[:200])
        for directory in result.stdout.split():
            relative = "/" + Path(directory).relative_to(server).as_posix() if directory.startswith(str(server)) else ""
            with self.subTest(package=relative):
                self.assertFalse(any(part in relative + "/" for part in backend_only), relative)

    def test_documentation_runs_nothing(self):
        self.assertEqual(enabled("README.md", "docs/self-hosted-compose.md", "AGENTS.md"), set())
        self.assertEqual(enabled("App/LedgerMobile/FEATURE_PARITY.md", "App/LedgerMobile/README.md",
                                 "App/LedgerMobile/Runtime/THIRD_PARTY.md",
                                 "App/LedgerMobile/Screenshots/home.png"), set())

    def test_every_change_runs_the_repo_checks(self):
        self.assertFalse(plan(paths=[])["repo"])
        for path in ("README.md", "web/src/main.tsx", "App/LedgerMobile/Sources/RootView.swift"):
            with self.subTest(path=path):
                self.assertTrue(plan(paths=[path])["repo"])

    def test_pipeline_changes_run_everything(self):
        for path in (".github/workflows/ci.yml", ".github/scripts/plan-components.sh",
                     ".github/scripts/test_plan_components.py"):
            with self.subTest(path=path):
                self.assertEqual({area for area, on in plan(paths=[path]).items() if on}, AREAS)

    def test_areas_accumulate_across_paths(self):
        self.assertEqual(enabled("examples/minimal-ledger/main.bean", "App/LedgerMobile/Package.swift"),
                         {"ledgercore", "ios"})


def select(*paths):
    result = subprocess.run(
        ["bash", str(SELECT)],
        input="".join(f"{path}\n" for path in paths),
        capture_output=True, text=True, check=True,
    )
    return result.stdout.split()


class E2ESelectTests(unittest.TestCase):
    """A pull request runs the e2e test files it changed, or all of them."""

    def test_changed_test_files_run_alone(self):
        self.assertEqual(select("e2e/tests/reports.e2e.ts", "e2e/tests/overview.e2e.ts",
                                "App/LedgerMobile/Sources/RootView.swift"),
                         ["tests/overview.e2e.ts", "tests/reports.e2e.ts"])

    def test_shared_files_run_everything(self):
        for path in ("e2e/tests/support.ts", "e2e/tests/local.ts", "e2e/e2e.config.ts",
                     "e2e/run-ios.sh", "e2e/package-lock.json"):
            with self.subTest(path=path):
                self.assertEqual(select("e2e/tests/reports.e2e.ts", path), ["all"])

    def test_nothing_to_run(self):
        self.assertEqual(select(), [])
        self.assertEqual(select("e2e/README.md", "App/LedgerMobile/Sources/RootView.swift"), [])
        # A deleted test file has nothing left to run.
        self.assertEqual(select("e2e/tests/removed.e2e.ts"), [])

    def test_smoke_set_is_tagged(self):
        # The pre-release smoke set is the e2e tests tagged smoke.
        tagged = [path.name for path in (ROOT / "e2e/tests").glob("*.e2e.ts")
                  if "tags: ['smoke']" in path.read_text()]
        self.assertEqual(sorted(tagged), ["accounts-more.e2e.ts", "local-ledger.e2e.ts", "overview.e2e.ts"])


if __name__ == "__main__":
    unittest.main()
