"""Tests for privacy-guard.py (stdlib only)."""
import importlib.util
import subprocess
import tempfile
import unittest
from pathlib import Path

GUARD = Path(__file__).resolve().parent / "privacy-guard.py"
spec = importlib.util.spec_from_file_location("privacy_guard", GUARD)
guard = importlib.util.module_from_spec(spec)
spec.loader.exec_module(guard)


def git(cwd, *args):
    subprocess.run(["git", *args], cwd=cwd, check=True, capture_output=True)


class PrivacyGuardTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        git(self.root, "init", "-q", "-b", "main")
        git(self.root, "config", "user.email", "ci@example.com")
        git(self.root, "config", "user.name", "ci")
        (self.root / "README.md").write_text("hello\n")
        git(self.root, "add", ".")
        git(self.root, "commit", "-q", "-m", "base")
        self.base = subprocess.run(["git", "rev-parse", "HEAD"], cwd=self.root, check=True,
                                   capture_output=True, text=True).stdout.strip()

    def tearDown(self):
        self.tmp.cleanup()

    def write(self, path, text):
        target = self.root / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(text)

    def findings(self, commit=True):
        if commit:
            git(self.root, "add", ".")
            git(self.root, "commit", "-q", "-m", "change")
            head = "HEAD"
        else:
            head = None
        return [message.split(":")[0] for _, _, message in guard.scan_diff(self.root, self.base, head)]

    def test_ledger_and_bill_files_only_under_examples(self):
        self.write("examples/sample/main.bean", "2026-01-01 open Assets:Cash\n")
        self.write("examples/sample/bill.csv", "a,b\n")
        self.assertEqual(self.findings(), [])
        self.write("ledger/main.bean", "2026-01-01 open Assets:Cash\n")
        self.write("imports/alipay.csv", "a,b\n")
        self.assertEqual(sorted(self.findings()), ["bill-file", "ledger-file"])

    def test_card_numbers_pass_the_luhn_check(self):
        self.write("a.go", 'x := "4514000000000001"\n')  # privacy-guard: allow (fixture)
        self.assertEqual(self.findings(), ["card-number"])

    def test_other_long_numbers_and_decimals_pass(self):
        self.write("a.go", 'x := "4514000000000002"\ny := 0.9607843137254902\n')
        self.assertEqual(self.findings(), [])

    def test_allow_mark(self):
        self.write("a.go", 'x := "4514000000000001" // privacy-guard: allow\n')
        self.assertEqual(self.findings(), [])

    def test_home_paths(self):
        self.write("notes.md", "see /Users/someone/Developer/ledger/main.bean\nCI: /home/runner/work/x\n")  # privacy-guard: allow (fixture)
        self.assertEqual(self.findings(), ["home-path"])

    def test_real_looking_emails(self):
        self.write("docs/gmail.md",
                   "from: statements@bank-mail.cn\n"  # privacy-guard: allow (fixture)
                   "ok: bill@example.com, a@card.example, me@host.invalid, x@y.test\n"
                   "placeholder: CARD_STATEMENT_SENDER, PASSWORD@db-REGION.pooler.io, git@github.com\n"
                   "kept: service@public-bank.cn  # privacy-guard: allow\n")
        self.assertEqual(self.findings(), ["email"])

    def test_untracked_files_count_locally(self):
        self.write("private.beancount", "x\n")
        self.assertEqual(self.findings(commit=False), ["ledger-file"])

    def test_luhn(self):
        self.assertTrue(guard.luhn("4111111111111111"))  # privacy-guard: allow (fixture)
        self.assertFalse(guard.luhn("4111111111111112"))


if __name__ == "__main__":
    unittest.main()
