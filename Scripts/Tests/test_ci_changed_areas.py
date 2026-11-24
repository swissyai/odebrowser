#!/usr/bin/env python3
"""Unit tests for CI changed-area path classification."""

from __future__ import annotations

import importlib.util
from pathlib import Path
import sys
import unittest


REPOSITORY_ROOT = Path(__file__).resolve().parents[2]
SCRIPT_PATH = REPOSITORY_ROOT / "Scripts" / "ci-changed-areas.py"


def load_module():
    spec = importlib.util.spec_from_file_location("ci_changed_areas", SCRIPT_PATH)
    if spec is None or spec.loader is None:
        raise RuntimeError("Unable to load Scripts/ci-changed-areas.py")
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


class CiChangedAreasTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.areas = load_module()

    def test_missing_paths_builds_everything(self) -> None:
        self.assertEqual(
            self.areas.classify_changes(None),
            {"mac": True, "ios": True, "core": True, "website": True},
        )

    def test_help_center_only_triggers_website_only(self) -> None:
        self.assertEqual(
            self.areas.classify_changes(["HelpCenter/docs/engines.md"]),
            {"mac": False, "ios": False, "core": False, "website": True},
        )

    def test_documentation_only_skips_apps_core_and_website(self) -> None:
        self.assertEqual(
            self.areas.classify_changes(["Documentation/Design.md", "README.md"]),
            {"mac": False, "ios": False, "core": False, "website": False},
        )

    def test_mac_only_change_leaves_ios_core_and_website_off(self) -> None:
        self.assertEqual(
            self.areas.classify_changes(["OdeMac/App/AppDelegate.swift"]),
            {"mac": True, "ios": False, "core": False, "website": False},
        )

    def test_ios_only_change_leaves_mac_core_and_website_off(self) -> None:
        self.assertEqual(
            self.areas.classify_changes(["OdeMobile/App/MobileApp.swift"]),
            {"mac": False, "ios": True, "core": False, "website": False},
        )

    def test_ode_core_change_triggers_apps_and_core_not_website(self) -> None:
        self.assertEqual(
            self.areas.classify_changes(["OdeCore/src/OdeCore/Library.cs"]),
            {"mac": True, "ios": True, "core": True, "website": False},
        )

    def test_generated_contracts_change_triggers_apps_and_core(self) -> None:
        self.assertEqual(
            self.areas.classify_changes(["OdeShared/Generated/Contracts.swift"]),
            {"mac": True, "ios": True, "core": True, "website": False},
        )

    def test_shared_version_only_builds_both_apps_without_core_or_website(self) -> None:
        self.assertEqual(
            self.areas.classify_changes(["Config/Version.xcconfig"]),
            {"mac": True, "ios": True, "core": False, "website": False},
        )

    def test_ci_workflow_change_triggers_all_areas(self) -> None:
        self.assertEqual(
            self.areas.classify_changes([".github/workflows/ci.yml"]),
            {"mac": True, "ios": True, "core": True, "website": True},
        )


if __name__ == "__main__":
    unittest.main()
