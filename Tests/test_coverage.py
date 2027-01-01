import io
import os
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "scripts"))
from check_coverage import check


@patch("sys.stdout", new=io.StringIO())
@patch.dict(os.environ, {"GITHUB_STEP_SUMMARY": ""})
class CoverageChecks(unittest.TestCase):
    def setUp(self):
        self.total = {"count": 100, "covered": 75}
        self.manager = {"count": 100, "covered": 90}
        self.files = [{"filename": "Infrastructure/VolumeManager.swift",
                       "summary": {"lines": self.manager}}]
        self.report = {"data": [{"totals": {"lines": self.total}, "files": self.files}]}

    def test_minimums(self):
        check(self.report)

    def test_overall_regression(self):
        self.total["covered"] = 74
        with self.assertRaisesRegex(ValueError, "Regression executable"):
            check(self.report)

    def test_volume_regression(self):
        self.manager["covered"] = 89
        with self.assertRaisesRegex(ValueError, "VolumeManager"):
            check(self.report)

    def test_missing_volume_file(self):
        self.files.clear()
        with self.assertRaises(ValueError):
            check(self.report)
