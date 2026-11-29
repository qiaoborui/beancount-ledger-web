"""Tests for ios-warnings.py (stdlib only)."""
import importlib.util
import json
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent / "ios-warnings.py"
spec = importlib.util.spec_from_file_location("ios_warnings", SCRIPT)
warnings = importlib.util.module_from_spec(spec)
spec.loader.exec_module(warnings)
ROOT = warnings.ROOT


class IOSWarningsTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self.tmp.name)
        self.log = self.dir / "build.log"
        self.baseline = self.dir / "baseline.json"
        self.changed = set()
        self._changed_files = warnings.changed_files
        warnings.changed_files = lambda base: self.changed

    def tearDown(self):
        warnings.changed_files = self._changed_files
        self.tmp.cleanup()

    def write_log(self, *lines):
        self.log.write_text("\n".join(lines) + "\n")

    def warning(self, path, row, message="variable 'x' was never used"):
        return f"{ROOT}/{path}:{row}:5: warning: {message}"

    def test_reads_repo_warnings_once(self):
        a = "App/LedgerMobile/Sources/A.swift"
        self.write_log(self.warning(a, 3), self.warning(a, 3), self.warning(a, 9),
                       "/Applications/Xcode.app/Foo.swift:1:1: warning: outside", "note: unrelated")
        self.assertEqual({path: len(items) for path, items in warnings.warnings_by_file(self.log).items()}, {a: 2})

    def test_changed_file_may_not_exceed_baseline(self):
        a = "App/LedgerMobile/Sources/A.swift"
        self.write_log(self.warning(a, 3), self.warning(a, 9))
        self.changed = {a}
        self.baseline.write_text(json.dumps({a: 2}))
        self.assertEqual(warnings.check(self.log, "base", self.baseline), 0)
        self.baseline.write_text(json.dumps({a: 1}))
        self.assertEqual(warnings.check(self.log, "base", self.baseline), 1)

    def test_unlisted_changed_file_must_be_clean(self):
        b = "App/LedgerMobile/Sources/B.swift"
        self.write_log(self.warning(b, 1))
        self.changed = {b}
        self.baseline.write_text("{}")
        self.assertEqual(warnings.check(self.log, "base", self.baseline), 1)

    def test_unchanged_files_are_not_checked(self):
        self.write_log(self.warning("App/LedgerMobile/Sources/C.swift", 1))
        self.changed = set()
        self.assertEqual(warnings.check(self.log, "base", self.baseline), 0)

    def test_record(self):
        a = "App/LedgerMobile/Sources/A.swift"
        self.write_log(self.warning(a, 3), self.warning(a, 4))
        out = self.dir / "out.json"
        warnings.record(self.log, out)
        self.assertEqual(json.loads(out.read_text()), {a: 2})


if __name__ == "__main__":
    unittest.main()
