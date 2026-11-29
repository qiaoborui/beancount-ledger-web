import importlib.util
import pathlib
import unittest

spec = importlib.util.spec_from_file_location(
    "agent_risk", pathlib.Path(__file__).with_name("agent-risk.py"))
agent_risk = importlib.util.module_from_spec(spec)
spec.loader.exec_module(agent_risk)


class AgentRiskTests(unittest.TestCase):
    def test_app_code_is_not_risky(self):
        self.assertEqual(agent_risk.risky([
            "App/LedgerMobile/Sources/OverviewView.swift",
            "App/LedgerMobile/Tests/LocalLedgerEngineTests.swift",
            "server/internal/ledger/ledger.go",
            "scripts/build-linux-ios.sh",
        ]), [])

    def test_ci_release_version_and_lint_are_risky(self):
        paths = [
            ".github/workflows/ci.yml",
            ".github/scripts/plan-components.sh",
            ".github/ios-warnings-baseline.json",
            ".swiftlint.yml",
            ".swiftlint-baseline.json",
            "App/LedgerMobile/project.yml",
            "scripts/ios-release-version.sh",
            "scripts/publish-sidestore-release.py",
            "docs/agents/README.md",
            "AGENTS.md",
        ]
        self.assertEqual([p for p, _ in agent_risk.risky(paths)], paths)

    def test_exit_code(self):
        self.assertEqual(agent_risk.main(["App/LedgerMobile/Sources/A.swift"]), 0)
        self.assertEqual(agent_risk.main([".github/workflows/ci.yml"]), 1)


if __name__ == "__main__":
    unittest.main()
