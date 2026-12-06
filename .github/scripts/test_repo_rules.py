"""Tests for repo-rules.py (stdlib only)."""
import importlib.util
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent / "repo-rules.py"
spec = importlib.util.spec_from_file_location("repo_rules", SCRIPT)
rules = importlib.util.module_from_spec(spec)
spec.loader.exec_module(rules)


class CitedPathTests(unittest.TestCase):
    def test_only_repository_paths_are_checked(self):
        text = ("See `scripts/verify.sh`, `server/`, `App/LedgerMobile/project.yml`, "
                "`origin/main`, `transactions/YYYY/MM.bean`, `v<version>`, `docs/*.md`, "
                "`https://example.com/x`, `make verify`.")
        roots = {"scripts", "server", "App", "docs"}
        self.assertEqual(rules.cited_paths(text, roots),
                         ["scripts/verify.sh", "App/LedgerMobile/project.yml"])


class HandoffTests(unittest.TestCase):
    def test_complete_note_passes_in_either_language(self):
        english = "# x\n\n- Task: `20260101-x`\n- Status: completed\n- Last updated: 2026-01-01 10:00 +08:00\n"
        chinese = "# x\n\n- 任务 `20260101-x`；状态 `active`；更新于 2026-01-01T10:00:00+08:00。\n"
        self.assertEqual(rules.check_handoff("20260101-x.md", english), [])
        self.assertEqual(rules.check_handoff("20260101-x.md", chinese), [])

    def test_missing_fields_are_reported(self):
        problems = rules.check_handoff("20260101-x.md", "# notes\n\nsome progress\n")
        self.assertEqual(len(problems), 3)

    def test_unknown_status_is_reported(self):
        note = "`20260101-x`\nStatus: wip\nUpdated: 2026-01-01\n"
        self.assertEqual(len(rules.check_handoff("20260101-x.md", note)), 1)


class IOSStringTests(unittest.TestCase):
    def test_extracts_chinese_ui_literals_without_interpolation(self):
        swift = '''
        Text("保存")
        Button("取消") { }
        .navigationTitle("账户")
        Text("Hello")
        Text("共 \\(count) 笔")
        let s = String(localized: "换行\\n文本")
        '''
        self.assertEqual(rules.ui_literals(swift), ["保存", "取消", "账户", "换行\n文本"])


class EnvExampleTests(unittest.TestCase):
    def test_reads_every_env_helper(self):
        text = 'a := env("A_ONE", "x")\nb := envInt("B_TWO", 3)\nc := os.Getenv("C_THREE")\nd := "NOT_ENV"\n'
        self.assertEqual(rules.env_vars(text), {"A_ONE", "B_TWO", "C_THREE"})


class AppVersionTests(unittest.TestCase):
    def test_reads_both_keys(self):
        text = 'settings:\n  base:\n    CURRENT_PROJECT_VERSION: "61"\n    MARKETING_VERSION: "1.4.2"\n'
        self.assertEqual(rules.version_values(text),
                         {"MARKETING_VERSION": "1.4.2", "CURRENT_PROJECT_VERSION": "61"})


class RepositoryTests(unittest.TestCase):
    """The checked-in tree passes the checks that need no base revision."""

    def test_current_tree(self):
        for check in (rules.check_doc_paths, rules.check_doc_budget, rules.check_handoffs,
                      rules.check_ios_english, rules.check_ios_strings):
            with self.subTest(check=check.__name__):
                self.assertEqual(check(), [])


if __name__ == "__main__":
    unittest.main()
