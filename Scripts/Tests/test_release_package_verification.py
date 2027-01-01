#!/usr/bin/env python3
"""Isolated offline regression tests for post-packaging release verification."""

from __future__ import annotations

import contextlib
import importlib.util
import io
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

REPOSITORY_ROOT = Path(__file__).resolve().parents[2]
SCRIPTS_DIR = REPOSITORY_ROOT / "Scripts"
sys.path.insert(0, str(SCRIPTS_DIR / "control-plane"))

import chromium_cache  # noqa: E402
import chromium_receipt  # noqa: E402


def _load(name: str, path: Path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


VERIFIER = _load("verify_release_package", SCRIPTS_DIR / "verify-release-package.py")
PACKAGING = _load("package_chromium_host", SCRIPTS_DIR / "control-plane/package-chromium-host.py")
NOTICES = _load("verify_bundled_notices", SCRIPTS_DIR / "verify-bundled-notices.py")
COMPAT = _load("check_chromium_compatibility", SCRIPTS_DIR / "control-plane/check-chromium-compatibility.py")

MACHO = b"\xcf\xfa\xed\xfe"
IDENTITY = "Developer ID Application: Fixture (WUMLCL8SAZ)"
BUILD_NUMBER = "202612201800"


def _write(path: Path, data: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)


def _write_plist(path: Path, value: dict) -> None:
    _write(path, plistlib.dumps(value))


def _read_plist(path: Path) -> dict:
    with path.open("rb") as stream:
        return plistlib.load(stream)


class SyntheticReleaseFixture:
    """Packages a realistic synthetic release Ode.app via package-chromium-host.py."""

    def __init__(self, root: Path, repo: Path = REPOSITORY_ROOT) -> None:
        self.root = root
        self.repo = repo
        self.version = VERIFIER.read_marketing_version(repo)
        _lock, recipe, lock_problems = COMPAT.load_source_lock(repo)
        assert not lock_problems and recipe is not None
        self.chromium_version = recipe["chromium"]
        fingerprints, fp_problems = COMPAT.inspect_repo_fingerprints(repo)
        assert not fp_problems and fingerprints["engine_contract"]
        self.engine_fingerprint = bytes.fromhex(fingerprints["engine_contract"])

        self.browser = root / "cache/extracted/Chromium.app"
        self.ui = root / "Build/CrestChromiumUIProduct.framework"
        self.core = root / "OdeCore.Native.dylib"
        self.output = root / "Out/Ode.app"
        self._build_inputs()

    def _build_inputs(self) -> None:
        contents = self.browser / "Contents"
        _write_plist(contents / "Info.plist", {
            "CFBundleExecutable": "Chromium",
            "CFBundleIdentifier": "org.chromium.Chromium",
            "CFBundleShortVersionString": self.chromium_version,
            "LSMinimumSystemVersion": "12.0",
            "NSAppleScriptEnabled": True,
            "OSAScriptingDefinition": "scripting.sdef",
            "CFBundleURLTypes": [{"CFBundleURLSchemes": ["http"]}],
            "CFBundleDocumentTypes": [{"CFBundleTypeName": "HTML"}],
        })
        _write(contents / "MacOS/Chromium", MACHO)
        _write_plist(contents / "Resources/en.lproj/InfoPlist.strings", {
            "CFBundleGetInfoString": f"Chromium {self.chromium_version}",
            "NSCameraUsageDescription": "Chromium needs the camera.",
            "NSHumanReadableCopyright": "Copyright Chromium",
        })
        framework = contents / "Frameworks/Chromium Framework.framework"
        version_dir = framework / "Versions" / self.chromium_version
        _write(version_dir / "Chromium Framework", MACHO + b"\x00" * 32 + self.engine_fingerprint + b"\x00" * 16)
        _write_plist(version_dir / "Resources/Info.plist", {"CFBundleShortVersionString": self.chromium_version})
        _write(version_dir / "Libraries/libEGL.dylib", MACHO)
        for helper, bundle_id in (
            ("Chromium Helper", "org.chromium.Chromium.helper"),
            ("Chromium Helper (Renderer)", "org.chromium.Chromium.helper.renderer"),
            ("Chromium Helper (GPU)", "org.chromium.Chromium.helper"),
            ("Chromium Helper (Alerts)", "org.chromium.Chromium.framework.AlertNotificationService"),
            ("Chromium Helper (Aperitif Alerts)", "org.chromium.Chromium.framework.AlertNotificationService"),
        ):
            _write_plist(
                version_dir / f"Helpers/{helper}.app/Contents/Info.plist",
                {"CFBundleDevelopmentRegion": "en", "CFBundleIdentifier": bundle_id},
            )
            _write(version_dir / f"Helpers/{helper}.app/Contents/MacOS/{helper}", MACHO)
        (framework / "Versions/Current").symlink_to(self.chromium_version)
        (framework / "Chromium Framework").symlink_to("Versions/Current/Chromium Framework")
        (framework / "Resources").symlink_to("Versions/Current/Resources")

        ui_version = self.ui / "Versions/A"
        _write(ui_version / "CrestChromiumUIProduct", MACHO)
        _write(ui_version / "Headers/CrestChromiumUI-Swift.h", b"// header")
        _write(ui_version / "Modules/CrestChromiumUI.swiftmodule/arm64-apple-macos.swiftmodule", b"mod")
        _write_plist(ui_version / "Resources/Info.plist", {
            "CFBundleExecutable": "CrestChromiumUIProduct",
            "CFBundleShortVersionString": self.version,
            "CFBundleVersion": BUILD_NUMBER,
            "LSMinimumSystemVersion": "26.1",
        })
        _write(ui_version / "Resources/Ode.icns", b"synthetic-icon")
        _write(ui_version / "Resources/Crest-Native-Host", b"Native Ode host composition.\n")
        for rel_name, data in NOTICES.canonical_notices(self.repo).items():
            _write(ui_version / "Resources" / rel_name, data)
        (self.ui / "Versions/Current").symlink_to("A")
        for entry in ("CrestChromiumUIProduct", "Headers", "Modules", "Resources"):
            (self.ui / entry).symlink_to(f"Versions/Current/{entry}")

        _write(self.ui.parent / "Sparkle.framework/Versions/B/Sparkle", MACHO)
        _write(self.ui.parent / "OdeDockTilePlugin.docktileplugin/Contents/MacOS/OdeDockTilePlugin", MACHO)
        _write(self.ui.parent / "ode-browser", MACHO)
        _write(self.core, MACHO)

    def _fake_run(self, command, **kwargs):
        cmd = [str(part) for part in command]
        if cmd[0] == "cp" and cmd[1] in ("-cR", "-cRp"):
            shutil.copytree(cmd[2], cmd[3], symlinks=True)
        elif cmd[0] == "ditto":
            src, dst = Path(cmd[1]), Path(cmd[2])
            if src.is_dir():
                shutil.copytree(src, dst, symlinks=True, dirs_exist_ok=True)
            else:
                shutil.copy2(src, dst)
        return subprocess.CompletedProcess(cmd, 0, b"", b"")

    def _fake_check_output(self, command, **kwargs):
        if command[0] == "plutil":
            return json.dumps(_read_plist(Path(command[-1]))).encode()
        raise AssertionError(f"Unexpected check_output command: {command}")

    def package(
        self,
        *,
        automatic_updates: bool = True,
        local_llm_helper: Path | None = None,
        seed_packs_dir: Path | None = None,
    ) -> Path:
        argv = [
            "package-chromium-host.py",
            "--browser", str(self.browser),
            "--product",
            "--distribution",
            "--engine-selection", "a" * 64,
            "--ui", str(self.ui),
            "--core", str(self.core),
            "--signing-identity", IDENTITY,
            "--output", str(self.output),
        ]
        if automatic_updates:
            argv.append("--automatic-updates")
        if local_llm_helper is not None:
            argv += ["--local-llm-helper", str(local_llm_helper)]
        if seed_packs_dir is not None:
            argv += ["--seed-packs-dir", str(seed_packs_dir)]
        expected = chromium_receipt.manifest(self.browser)
        with mock.patch.object(sys, "argv", argv), \
                mock.patch.object(chromium_cache, "distribution_bundle", return_value=expected), \
                mock.patch.object(PACKAGING.subprocess, "run", side_effect=self._fake_run), \
                mock.patch.object(PACKAGING.subprocess, "check_output", side_effect=self._fake_check_output), \
                mock.patch.dict(os.environ, {"ODE_DEFAULT_UPDATE_CHANNEL": "stable"}), \
                contextlib.redirect_stdout(io.StringIO()):
            PACKAGING.main()
        return self.output


class ReleasePackageVerificationTests(unittest.TestCase):
    """Post-packaging release checks must fail closed on version, notice, layout, helper, or engine drift."""

    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)

    def _fresh_app(self, name: str = "case", *, automatic_updates: bool = True) -> tuple[SyntheticReleaseFixture, Path]:
        fixture = SyntheticReleaseFixture(self.root / name)
        return fixture, fixture.package(automatic_updates=automatic_updates)

    def test_verified_raw_engine_becomes_product_only_on_the_copy(self) -> None:
        fixture = SyntheticReleaseFixture(self.root / "marked")
        source = fixture.browser / "Contents/Resources/Crest-Isolated-Experiment"
        source.write_bytes(b"Explicit experimental profile required.\n")
        original = chromium_receipt.manifest(fixture.browser)
        app = fixture.package()
        report = VERIFIER.verify_release_package(app, REPOSITORY_ROOT, build_number=BUILD_NUMBER)
        self.assertTrue(report["verified"], report["problems"])
        self.assertFalse(os.path.lexists(app / "Contents/Resources" / source.name))
        self.assertEqual(chromium_receipt.manifest(fixture.browser), original)

    def test_packaged_product_passes_verification_via_isolated_cli(self) -> None:
        fixture, app = self._fresh_app("public", automatic_updates=True)
        result = subprocess.run(
            [
                sys.executable, "-I", str(SCRIPTS_DIR / "verify-release-package.py"),
                str(app), "--repo", str(REPOSITORY_ROOT),
                "--build-number", BUILD_NUMBER,
                "--bundle-id", "com.odebrowser.ode",
                "--channel", "stable",
                "--automatic-updates",
            ],
            capture_output=True, text=True, timeout=15,
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(result.stderr, "")
        report = json.loads(result.stdout)
        self.assertTrue(report["verified"])
        self.assertEqual(report["status"], "verified")
        self.assertEqual(report["expected_version"], fixture.version)
        self.assertEqual(report["runtime_capability"], "not_tested")
        self.assertEqual(report["security_freshness"], "not_assessed")
        self.assertEqual(report["problems"], [])
        for section in ("info_plist", "bundled_notices", "host_layout", "engine_helpers", "embedded_engine"):
            self.assertEqual(report["checks"][section]["status"], "matched", section)

        _, private_app = self._fresh_app("private", automatic_updates=False)
        private_report = VERIFIER.verify_release_package(
            private_app, REPOSITORY_ROOT, build_number=BUILD_NUMBER, automatic_updates=False,
        )
        self.assertTrue(private_report["verified"], private_report)
        mismatch_report = VERIFIER.verify_release_package(
            private_app, REPOSITORY_ROOT, build_number=BUILD_NUMBER, automatic_updates=True,
        )
        self.assertFalse(mismatch_report["verified"])
        self.assertTrue(any("SUAutomaticallyUpdate" in problem for problem in mismatch_report["problems"]))

    def test_marketing_version_and_xcconfig_drift_fail_closed(self) -> None:
        _, app = self._fresh_app("version-drift")
        info_path = app / "Contents/Info.plist"
        info = _read_plist(info_path)
        info["CFBundleShortVersionString"] = "0.0.1"
        _write_plist(info_path, info)

        report = VERIFIER.verify_release_package(app, REPOSITORY_ROOT, build_number=BUILD_NUMBER)
        self.assertFalse(report["verified"])
        self.assertTrue(any("CFBundleShortVersionString" in p for p in report["problems"]))
        self.assertTrue(any("Packaged marketing version differs" in p for p in report["problems"]))

        bad_repo = self.root / "bad-xcconfig"
        _write(bad_repo / "Config/Version.xcconfig", b"MARKETING_VERSION = 1.2\n")
        bad_report = VERIFIER.verify_release_package(app, bad_repo, build_number=BUILD_NUMBER)
        self.assertFalse(bad_report["verified"])
        self.assertTrue(any("MARKETING_VERSION" in p for p in bad_report["problems"]))

    def test_missing_or_altered_bundled_legal_notice_fails_closed(self) -> None:
        _, app = self._fresh_app("notices")
        license_path = app / "Contents/Resources/LICENSE"
        original = license_path.read_bytes()

        license_path.write_bytes(original + b"\ntampered")
        altered = VERIFIER.verify_release_package(app, REPOSITORY_ROOT, build_number=BUILD_NUMBER)
        self.assertFalse(altered["verified"])
        self.assertEqual(altered["checks"]["bundled_notices"]["status"], "mismatch")

        license_path.unlink()
        missing = VERIFIER.verify_release_package(app, REPOSITORY_ROOT, build_number=BUILD_NUMBER)
        self.assertFalse(missing["verified"])
        self.assertTrue(any("Missing bundled notice" in p for p in missing["problems"]))

    def test_info_plist_identity_feed_and_applescript_violations_fail_closed(self) -> None:
        cases = (
            ("wrong_bundle_id", {"CFBundleIdentifier": "com.odebrowser.ode.dev"}, "CFBundleIdentifier"),
            ("wrong_build", {"CFBundleVersion": "999"}, "CFBundleVersion"),
            ("wrong_channel", {"OdeDefaultUpdateChannel": "development"}, "OdeDefaultUpdateChannel"),
            ("wrong_feed", {"SUFeedURL": "https://example.invalid/appcast.xml"}, "SUFeedURL"),
            ("unsigned_feed", {"SURequireSignedFeed": False}, "SURequireSignedFeed"),
            ("applescript_leftover", {"NSAppleScriptEnabled": True}, "NSAppleScriptEnabled"),
            ("wrong_storage_version", {"OdeSessionStorageVersion": 999}, "OdeSessionStorageVersion"),
            ("wrong_journal_version", {"OdeSessionJournalVersion": 999}, "OdeSessionJournalVersion"),
        )
        for label, change, expected_fragment in cases:
            with self.subTest(case=label):
                _, app = self._fresh_app(label)
                info_path = app / "Contents/Info.plist"
                info = _read_plist(info_path)
                info.update(change)
                _write_plist(info_path, info)
                report = VERIFIER.verify_release_package(app, REPOSITORY_ROOT, build_number=BUILD_NUMBER)
                self.assertFalse(report["verified"])
                self.assertTrue(any(expected_fragment in p for p in report["problems"]), report["problems"])

    def test_host_layout_markers_review_framework_and_unpruned_artifacts_fail_closed(self) -> None:
        _, app = self._fresh_app("layout-isolated")
        _write(app / "Contents/Resources/Crest-Isolated-Experiment", b"isolated")
        report = VERIFIER.verify_release_package(app, REPOSITORY_ROOT, build_number=BUILD_NUMBER)
        self.assertFalse(report["verified"])
        self.assertTrue(any("Crest-Isolated-Experiment" in p for p in report["problems"]))

        _, app2 = self._fresh_app("layout-review-fw")
        (app2 / "Contents/Frameworks/CrestChromiumUI.framework").mkdir(parents=True)
        _write(app2 / "Contents/Frameworks/CrestChromiumUIProduct.framework/Versions/A/Headers/Leak.h", b"//")
        report2 = VERIFIER.verify_release_package(app2, REPOSITORY_ROOT, build_number=BUILD_NUMBER)
        self.assertFalse(report2["verified"])
        self.assertTrue(any("CrestChromiumUI.framework" in p for p in report2["problems"]))
        self.assertTrue(any("Unpruned UI framework artifact" in p for p in report2["problems"]))

    def test_surviving_alerts_helper_and_malformed_helper_identifiers_fail_closed(self) -> None:
        fixture, app = self._fresh_app("helpers")
        helpers = app / "Contents/Frameworks/Chromium Framework.framework/Versions" / fixture.chromium_version / "Helpers"
        alerts = helpers / "Chromium Helper (Aperitif Alerts).app"
        _write_plist(alerts / "Contents/Info.plist", {"CFBundleIdentifier": "org.chromium.Chromium.framework.AlertNotificationService"})
        report = VERIFIER.verify_release_package(app, REPOSITORY_ROOT, build_number=BUILD_NUMBER)
        self.assertFalse(report["verified"])
        self.assertTrue(any("Forbidden engine alerts helper" in p for p in report["problems"]))
        shutil.rmtree(alerts)

        renderer_plist = helpers / "Chromium Helper (Renderer).app/Contents/Info.plist"
        invalid_ids = (
            "org.chromium.Chromium.helper.renderer",
            "com.odebrowser.ode",
            "com.odebrowser.ode.helperExtra",
            "com.odebrowser.ode.helper.",
            "com.odebrowser.ode.helper..renderer",
            "com.odebrowser.ode.helper.renderer.",
            "com.odebrowser.ode.helper.-renderer",
            "com.odebrowser.ode.helper.renderer-",
            "com.odebrowser.ode.helper.renderer extra",
        )
        for bad_id in invalid_ids:
            with self.subTest(invalid_helper_id=bad_id):
                _write_plist(renderer_plist, {"CFBundleIdentifier": bad_id})
                bad_report = VERIFIER.verify_release_package(app, REPOSITORY_ROOT, build_number=BUILD_NUMBER)
                self.assertFalse(bad_report["verified"], f"False accept for helper ID {bad_id!r}")
                self.assertEqual(bad_report["checks"]["engine_helpers"]["status"], "mismatch")
                self.assertTrue(any("bundle identifier" in p for p in bad_report["problems"]), bad_report["problems"])

        valid_ids = (
            "com.odebrowser.ode.helper",
            "com.odebrowser.ode.helper.renderer",
            "com.odebrowser.ode.helper.gpu",
            "com.odebrowser.ode.helper.plugin",
            "com.odebrowser.ode.helper.aperitif-renderer",
        )
        for good_id in valid_ids:
            with self.subTest(valid_helper_id=good_id):
                _write_plist(renderer_plist, {"CFBundleIdentifier": good_id})
                good_report = VERIFIER.verify_release_package(app, REPOSITORY_ROOT, build_number=BUILD_NUMBER)
                self.assertTrue(good_report["verified"], good_report)
                self.assertEqual(
                    good_report["checks"]["engine_helpers"]["helpers"]["Chromium Helper (Renderer).app"],
                    good_id,
                )

    def test_foreign_wrong_version_and_symlinked_chromium_helpers_fail_closed(self) -> None:
        fixture, app = self._fresh_app("helpers-foreign-only")
        versions = app / "Contents/Frameworks/Chromium Framework.framework/Versions"
        helpers = versions / fixture.chromium_version / "Helpers"
        other_helpers = app / "Contents/Frameworks/Other.framework/Versions/Other/Helpers"
        other_helpers.parent.mkdir(parents=True)

        # Positive control: an unrelated framework's Helpers directory is ignored while Chromium's own helpers are valid.
        _write_plist(other_helpers / "Other Helper.app/Contents/Info.plist", {"CFBundleIdentifier": "com.example.other.helper"})
        with_other = VERIFIER.verify_release_package(app, REPOSITORY_ROOT, build_number=BUILD_NUMBER)
        self.assertTrue(with_other["verified"], with_other)
        self.assertNotIn("Other Helper.app", with_other["checks"]["engine_helpers"]["helpers"])
        shutil.rmtree(other_helpers)

        # Moving Chromium's Helpers to another framework must fail closed (never satisfied by Other.framework).
        shutil.move(str(helpers), str(other_helpers))
        foreign_only = VERIFIER.verify_release_package(app, REPOSITORY_ROOT, build_number=BUILD_NUMBER)
        self.assertFalse(foreign_only["verified"])
        self.assertEqual(foreign_only["checks"]["engine_helpers"]["status"], "missing")
        self.assertTrue(any("Missing Chromium Helpers directory" in p for p in foreign_only["problems"]))

        # Moving Helpers under a wrong version directory in Chromium Framework must fail closed.
        wrong_version_helpers = versions / "156.0.8078.80/Helpers"
        wrong_version_helpers.parent.mkdir(parents=True)
        shutil.move(str(other_helpers), str(wrong_version_helpers))
        wrong_only = VERIFIER.verify_release_package(app, REPOSITORY_ROOT, build_number=BUILD_NUMBER)
        self.assertFalse(wrong_only["verified"])
        self.assertTrue(any("Unexpected Chromium framework version entry" in p for p in wrong_only["problems"]))
        self.assertTrue(any("Missing Chromium Helpers directory" in p for p in wrong_only["problems"]))

        # Restoring valid Helpers while leaving an extra wrong-version directory still fails closed.
        shutil.copytree(wrong_version_helpers, helpers, symlinks=True)
        extra_version = VERIFIER.verify_release_package(app, REPOSITORY_ROOT, build_number=BUILD_NUMBER)
        self.assertFalse(extra_version["verified"])
        self.assertTrue(any("Unexpected Chromium framework version entry: 156.0.8078.80" in p for p in extra_version["problems"]))

        # Removing the stale version directory restores a clean pass (proving sensitivity).
        shutil.rmtree(versions / "156.0.8078.80")
        restored = VERIFIER.verify_release_package(app, REPOSITORY_ROOT, build_number=BUILD_NUMBER)
        self.assertTrue(restored["verified"], restored)

    def test_standalone_helpers_reject_inconsistent_version_layout(self) -> None:
        fixture, app = self._fresh_app("direct-helpers")
        versions = app / "Contents/Frameworks/Chromium Framework.framework/Versions"
        current = versions / "Current"

        def check():
            return VERIFIER.check_engine_helpers(
                app, "com.odebrowser.ode", expected_engine_version=fixture.chromium_version
            )

        self.assertEqual(check()[0]["status"], "matched")
        current.unlink()
        current.symlink_to("wrong")
        summary, problems = check()
        self.assertEqual(summary["status"], "mismatch")
        self.assertTrue(any("Versions/Current points to" in problem for problem in problems))
        current.unlink()
        current.symlink_to(fixture.chromium_version)
        (versions / "stale").mkdir()
        summary, problems = check()
        self.assertEqual(summary["status"], "mismatch")
        self.assertIn("Unexpected Chromium framework version entry: stale", problems)
        report = VERIFIER.verify_release_package(app, REPOSITORY_ROOT, build_number=BUILD_NUMBER)
        self.assertEqual(report["problems"].count("Unexpected Chromium framework version entry: stale"), 1)

    def test_chromium_current_symlink_and_helper_symlink_integrity_fail_closed(self) -> None:
        fixture, app = self._fresh_app("helpers-symlinks")
        versions = app / "Contents/Frameworks/Chromium Framework.framework/Versions"
        current = versions / "Current"
        helpers = versions / fixture.chromium_version / "Helpers"

        # Missing Current symlink fails closed.
        current.unlink()
        missing_current = VERIFIER.verify_release_package(app, REPOSITORY_ROOT, build_number=BUILD_NUMBER)
        self.assertFalse(missing_current["verified"])
        self.assertEqual(sum("Versions/Current must be a symlink" in p for p in missing_current["problems"]), 1)

        # Real directory instead of Current symlink fails closed.
        current.mkdir()
        dir_current = VERIFIER.verify_release_package(app, REPOSITORY_ROOT, build_number=BUILD_NUMBER)
        self.assertFalse(dir_current["verified"])
        self.assertTrue(any("Versions/Current must be a symlink" in p for p in dir_current["problems"]))
        current.rmdir()

        # Wrong-target Current symlink fails closed.
        current.symlink_to("156.0.8078.80")
        wrong_current = VERIFIER.verify_release_package(app, REPOSITORY_ROOT, build_number=BUILD_NUMBER)
        self.assertFalse(wrong_current["verified"])
        self.assertTrue(any("Versions/Current points to" in p for p in wrong_current["problems"]))
        current.unlink()
        current.symlink_to(fixture.chromium_version)

        # Symlinked helper app inside Helpers fails closed.
        gpu = helpers / "Chromium Helper (GPU).app"
        relocated = self.root / "relocated-gpu.app"
        shutil.move(str(gpu), str(relocated))
        gpu.symlink_to(relocated)
        linked_helper = VERIFIER.verify_release_package(app, REPOSITORY_ROOT, build_number=BUILD_NUMBER)
        self.assertFalse(linked_helper["verified"])
        self.assertTrue(any("must be a real directory" in p for p in linked_helper["problems"]))

        # Restoring real helper restores a clean pass.
        gpu.unlink()
        shutil.move(str(relocated), str(gpu))
        clean = VERIFIER.verify_release_package(app, REPOSITORY_ROOT, build_number=BUILD_NUMBER)
        self.assertTrue(clean["verified"], clean)

        # Symlinked Helpers directory fails closed, then restoring real Helpers passes.
        relocated_helpers = self.root / "relocated-helpers"
        shutil.move(str(helpers), str(relocated_helpers))
        helpers.symlink_to(relocated_helpers)
        linked_dir = VERIFIER.verify_release_package(app, REPOSITORY_ROOT, build_number=BUILD_NUMBER)
        self.assertFalse(linked_dir["verified"])
        self.assertTrue(any("Missing Chromium Helpers directory" in p for p in linked_dir["problems"]))
        helpers.unlink()
        shutil.move(str(relocated_helpers), str(helpers))
        restored = VERIFIER.verify_release_package(app, REPOSITORY_ROOT, build_number=BUILD_NUMBER)
        self.assertTrue(restored["verified"], restored)

    def test_helper_parent_directories_must_be_part_of_the_package(self) -> None:
        fixture, app = self._fresh_app("helper-parents")
        frameworks = app / "Contents/Frameworks"
        version = frameworks / "Chromium Framework.framework/Versions" / fixture.chromium_version
        helper_contents = version / "Helpers/Chromium Helper (Renderer).app/Contents"
        for parent in (app / "Contents", frameworks, helper_contents, app / "Contents/Helpers", app / "Contents/PlugIns"):
            with self.subTest(parent=parent.relative_to(app)):
                relocated = self.root / "outside-package"
                parent.rename(relocated)
                parent.symlink_to(relocated, target_is_directory=True)
                try:
                    result = VERIFIER.verify_release_package(app, REPOSITORY_ROOT, build_number=BUILD_NUMBER)
                    self.assertFalse(result["verified"])
                    self.assertTrue(any(str(parent.relative_to(app)) in p for p in result["problems"]))
                finally:
                    parent.unlink()
                    relocated.rename(parent)
                restored = VERIFIER.verify_release_package(app, REPOSITORY_ROOT, build_number=BUILD_NUMBER)
                self.assertTrue(restored["verified"], restored)

    def test_embedded_chromium_framework_version_and_abi_fingerprint_mismatch_fail_closed(self) -> None:
        fixture, app = self._fresh_app("engine-drift")
        fw_ver = app / "Contents/Frameworks/Chromium Framework.framework/Versions" / fixture.chromium_version
        _write_plist(fw_ver / "Resources/Info.plist", {"CFBundleShortVersionString": "156.0.8078.80"})
        report = VERIFIER.verify_release_package(app, REPOSITORY_ROOT, build_number=BUILD_NUMBER)
        self.assertFalse(report["verified"])
        self.assertEqual(report["checks"]["embedded_engine"]["status"], "mismatch")
        self.assertTrue(any("Embedded Chromium framework version" in p for p in report["problems"]))

        _write_plist(fw_ver / "Resources/Info.plist", {"CFBundleShortVersionString": fixture.chromium_version})
        _write(fw_ver / "Chromium Framework", MACHO + b"\x00" * 64)
        report2 = VERIFIER.verify_release_package(app, REPOSITORY_ROOT, build_number=BUILD_NUMBER)
        self.assertFalse(report2["verified"])
        self.assertTrue(any("Engine contract fingerprint not found" in p for p in report2["problems"]))

    def test_symlinked_bundle_and_invalid_build_number_fail_closed(self) -> None:
        _, app = self._fresh_app("symlink")
        link = self.root / "Linked.app"
        link.symlink_to(app)
        report = VERIFIER.verify_release_package(link, REPOSITORY_ROOT, build_number=BUILD_NUMBER)
        self.assertFalse(report["verified"])
        self.assertTrue(any("Expected a real packaged .app directory" in p for p in report["problems"]))

        bad_build = VERIFIER.verify_release_package(app, REPOSITORY_ROOT, build_number="abc")
        self.assertFalse(bad_build["verified"])
        self.assertTrue(any("Invalid expected build number" in p for p in bad_build["problems"]))

    def test_missing_or_linked_info_never_uses_a_fallback_or_reads_the_link(self) -> None:
        _, app = self._fresh_app("linked-info")
        info = app / "Contents/Info.plist"
        fallback = app / "Info.plist"
        info.rename(fallback)
        original_open = Path.open

        def confined_open(path, *args, **kwargs):
            self.assertNotIn(path, (info, fallback), "Refused package metadata must not be opened")
            return original_open(path, *args, **kwargs)

        for linked in (False, True):
            if linked:
                info.symlink_to(fallback)
            with self.subTest(linked=linked), mock.patch.object(Path, "open", confined_open):
                report = VERIFIER.verify_release_package(app, REPOSITORY_ROOT, build_number=BUILD_NUMBER)
                self.assertFalse(report["verified"])
                self.assertNotEqual(report["checks"]["bundled_notices"]["status"], "matched")
                engine = report["checks"]["embedded_engine"]
                self.assertNotEqual(engine["bundle"]["status"], "matched")
                self.assertIn("framework", engine)
                self.assertTrue(engine["engine_contract_fingerprint"])

    def test_linked_info_preserves_independent_engine_diagnostics(self) -> None:
        fixture, app = self._fresh_app("linked-engine-diagnostics")
        info = app / "Contents/Info.plist"
        target = self.root / "original-info"
        info.rename(target)
        info.symlink_to(target)
        lock, recipe, _ = COMPAT.load_source_lock(REPOSITORY_ROOT)
        fingerprints, _ = COMPAT.inspect_repo_fingerprints(REPOSITORY_ROOT)
        with mock.patch.object(VERIFIER, "_load_module", return_value=COMPAT), \
                mock.patch.object(COMPAT, "load_source_lock", return_value=(lock, recipe, ["lock drift"])), \
                mock.patch.object(COMPAT, "inspect_repo_fingerprints", return_value=(fingerprints, ["ABI drift"])):
            summary, problems = VERIFIER.check_embedded_engine(app, REPOSITORY_ROOT)
        self.assertEqual(summary["status"], "mismatch")
        self.assertEqual(summary["pinned_chromium_version"], fixture.chromium_version)
        self.assertEqual(summary["engine_contract_fingerprint"], fingerprints["engine_contract"])
        self.assertEqual(summary["bundle"]["status"], "invalid")
        self.assertEqual(summary["framework"]["status"], "matched")
        self.assertIn("lock drift", problems)
        self.assertIn("ABI drift", problems)
        self.assertTrue(any("Contents/Info.plist" in problem for problem in problems))

    def test_resources_and_notice_symlinks_fail_closed(self) -> None:
        _, app = self._fresh_app("resources-symlinks")
        resources = app / "Contents/Resources"
        outside_resources = self.root / "outside-resources"
        resources.rename(outside_resources)
        resources.symlink_to(outside_resources, target_is_directory=True)
        try:
            linked_res = VERIFIER.verify_release_package(app, REPOSITORY_ROOT, build_number=BUILD_NUMBER)
            self.assertFalse(linked_res["verified"])
            self.assertTrue(any("Contents/Resources" in p for p in linked_res["problems"]))
        finally:
            resources.unlink()
            outside_resources.rename(resources)

        for rel in ("LICENSE", "ThirdParty"):
            with self.subTest(notice=rel):
                target = resources / rel
                outside = self.root / f"outside-{rel}"
                target.rename(outside)
                target.symlink_to(outside, target_is_directory=outside.is_dir())
                try:
                    linked = VERIFIER.verify_release_package(app, REPOSITORY_ROOT, build_number=BUILD_NUMBER)
                    self.assertFalse(linked["verified"])
                    self.assertEqual(linked["checks"]["bundled_notices"]["status"], "mismatch")
                finally:
                    target.unlink()
                    outside.rename(target)
                self.assertTrue(VERIFIER.verify_release_package(app, REPOSITORY_ROOT, build_number=BUILD_NUMBER)["verified"])

    def test_chromium_framework_entry_symlinks_cannot_escape_pinned_version(self) -> None:
        fixture, app = self._fresh_app("framework-symlinks")
        framework = app / "Contents/Frameworks/Chromium Framework.framework"
        version_dir = framework / "Versions" / fixture.chromium_version
        spoof_binary = self.root / "spoof-binary"
        _write(spoof_binary, MACHO + fixture.engine_fingerprint)
        spoof_resources = self.root / "spoof-resources"
        _write_plist(spoof_resources / "Info.plist", {"CFBundleShortVersionString": fixture.chromium_version})

        # Top-level Chromium Framework binary symlink escaping to an outside spoofed file fails closed.
        top_binary = framework / "Chromium Framework"
        real_binary = version_dir / "Chromium Framework"
        original_binary = real_binary.read_bytes()
        _write(real_binary, MACHO + b"\x00" * 32)
        top_binary.unlink()
        top_binary.symlink_to(spoof_binary)
        try:
            original_open = Path.open

            def confined_open(path, *args, **kwargs):
                self.assertNotEqual(path, top_binary, "Refused framework link must not be opened")
                return original_open(path, *args, **kwargs)

            with mock.patch.object(Path, "open", confined_open):
                escaped_bin = VERIFIER.verify_release_package(app, REPOSITORY_ROOT, build_number=BUILD_NUMBER)
            self.assertFalse(escaped_bin["verified"], "Spoofed top-level framework binary symlink must fail closed")
            self.assertEqual(escaped_bin["checks"]["embedded_engine"]["status"], "mismatch")
        finally:
            top_binary.unlink()
            top_binary.symlink_to("Versions/Current/Chromium Framework")
            _write(real_binary, original_binary)
        self.assertTrue(VERIFIER.verify_release_package(app, REPOSITORY_ROOT, build_number=BUILD_NUMBER)["verified"])

        # Top-level Resources symlink escaping to an outside directory fails closed.
        top_resources = framework / "Resources"
        top_resources.unlink()
        top_resources.symlink_to(spoof_resources, target_is_directory=True)
        try:
            escaped_res = VERIFIER.verify_release_package(app, REPOSITORY_ROOT, build_number=BUILD_NUMBER)
            self.assertFalse(escaped_res["verified"], "Spoofed top-level framework Resources symlink must fail closed")
            self.assertEqual(escaped_res["checks"]["embedded_engine"]["status"], "mismatch")
        finally:
            top_resources.unlink()
            top_resources.symlink_to("Versions/Current/Resources")
        self.assertTrue(VERIFIER.verify_release_package(app, REPOSITORY_ROOT, build_number=BUILD_NUMBER)["verified"])

        # Underlying versioned binary replaced with a symlink to outside file fails closed.
        real_binary.unlink()
        real_binary.symlink_to(spoof_binary)
        try:
            linked_real = VERIFIER.verify_release_package(app, REPOSITORY_ROOT, build_number=BUILD_NUMBER)
            self.assertFalse(linked_real["verified"], "Symlinked versioned Chromium Framework binary must fail closed")
        finally:
            real_binary.unlink()
            _write(real_binary, original_binary)
        self.assertTrue(VERIFIER.verify_release_package(app, REPOSITORY_ROOT, build_number=BUILD_NUMBER)["verified"])

    def test_optional_local_llm_helper_and_seed_packs_are_packaged_and_verified(self) -> None:
        fixture = SyntheticReleaseFixture(self.root / "enhanced-ai")
        helper = self.root / "ode-local-llm"
        _write(helper, MACHO)
        helper.chmod(0o755)
        seed_dir = self.root / "SeedPacks"
        _write(seed_dir / "manifest-v1.json", b'{"version":"1.0.0","packID":"enhanced-local-ai"}\n')
        _write(seed_dir / "enhanced-local-ai.tar", b"tar-bytes")

        app = fixture.package(local_llm_helper=helper, seed_packs_dir=seed_dir)
        report = VERIFIER.verify_release_package(app, REPOSITORY_ROOT, build_number=BUILD_NUMBER)
        self.assertTrue(report["verified"], report["problems"])
        self.assertTrue(report["checks"]["host_layout"]["local_llm_helper"])
        self.assertTrue(report["checks"]["host_layout"]["seed_packs"])

        # Replacing ode-local-llm with a symlink fails closed.
        packaged_helper = app / "Contents/Helpers/ode-local-llm"
        packaged_helper.unlink()
        packaged_helper.symlink_to(helper)
        bad_helper = VERIFIER.verify_release_package(app, REPOSITORY_ROOT, build_number=BUILD_NUMBER)
        self.assertFalse(bad_helper["verified"])
        packaged_helper.unlink()
        _write(packaged_helper, MACHO)
        packaged_helper.chmod(0o755)

        # Adding a symlink inside SeedPacks or corrupting manifest-v1.json fails closed.
        symlink_in_seed = app / "Contents/Resources/SeedPacks/escape.tar"
        symlink_in_seed.symlink_to(helper)
        bad_seed_link = VERIFIER.verify_release_package(app, REPOSITORY_ROOT, build_number=BUILD_NUMBER)
        self.assertFalse(bad_seed_link["verified"])
        symlink_in_seed.unlink()

        manifest = app / "Contents/Resources/SeedPacks/manifest-v1.json"
        manifest.write_text("{not-json", encoding="utf-8")
        bad_manifest = VERIFIER.verify_release_package(app, REPOSITORY_ROOT, build_number=BUILD_NUMBER)
        self.assertFalse(bad_manifest["verified"])


if __name__ == "__main__":
    unittest.main()
