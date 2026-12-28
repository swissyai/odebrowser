"""Offline Chromium compatibility and ABI preflight checks must fail closed on
key, header fingerprint, pinned version mismatches, and missing evidence."""
from __future__ import annotations

import copy
import importlib.util
import json
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest

SCRIPTS = Path(__file__).resolve().parents[1]
CONTROL_PLANE = SCRIPTS / "control-plane"
sys.path.insert(0, str(CONTROL_PLANE))
import chromium_engine  # noqa: E402

SCRIPT_PATH = CONTROL_PLANE / "check-chromium-compatibility.py"
SPEC = importlib.util.spec_from_file_location("check_chromium_compatibility", SCRIPT_PATH)
COMPAT = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(COMPAT)


def _format_bytes(hex64: str) -> str:
    return ", ".join(f"0x{hex64[i:i + 2]}" for i in range(0, 64, 2))


class SyntheticFixture:
    """Self-contained synthetic repo and offline engine evidence in a temp dir."""

    def __init__(self, root: Path) -> None:
        self.root = root
        self.repo = root / "repo"
        self.evidence = root / "evidence"
        self.app_fp = "11" * 32
        self.engine_fp = "22" * 32
        self.pinned_version = "157.0.8103.80"
        self.lock = {
            "schemaVersion": 2,
            "status": "source-preparation",
            "chromium": {
                "version": self.pinned_version,
                "sourceArchiveSha256": "a" * 64,
            },
            "performanceInputs": {
                "macSDKVersion": "26.5",
                "pgoSHA256": "b" * 64,
            },
        }
        self._build_repo()
        self.engine_key = chromium_engine.engine_key(self.repo)
        self.provenance_data = {
            "schemaVersion": 1,
            "engineKey": self.engine_key,
            "chromium": self.pinned_version,
            "sourceArchiveSHA256": "a" * 64,
            "configuration": "performance",
            "sdkVersion": "26.5",
            "pgoSHA256": "b" * 64,
            "archiveSHA256": "c" * 64,
            "sourceCommit": "d" * 40,
        }
        self._build_evidence()

    def write(self, rel: str, text: str) -> Path:
        target = self.repo / rel
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(text, encoding="utf-8")
        return target

    def _build_repo(self) -> None:
        self.write("CrestEngines/Chromium/source.lock.json", json.dumps(self.lock, indent=2))
        self.write("CrestEngines/Chromium/host-inputs.json", "{}\n")
        self.write("CrestEngines/Chromium/Patches/series", "")
        self.write(
            "CrestEngines/Chromium/Overlay/chrome/browser/ui/crest/crest_chrome_host.mm",
            "bool IsEnabled() { return true; }\n",
        )
        self.write("CrestEngines/Chromium/Apple/CrestChromiumHost.h", "// host header\n")
        self.write("CrestContracts/include/crest_core.h", "// core\n")
        self.write("CrestContracts/include/crest_app.h", "// app\n")
        self.write("CrestContracts/include/crest_engine.h", "// engine\n")
        self.write(
            "CrestContracts/include/crest_engine_contract.h",
            f"inline constexpr std::array<uint8_t, 32> kFingerprint = {{\n    {_format_bytes(self.engine_fp)}}};\n",
        )
        self.write(
            "CrestContracts/include/crest_contracts.h",
            f"#define CREST_CONTRACTS_FINGERPRINT {{ {_format_bytes(self.app_fp)} }}\n"
            f"#define CREST_ENGINE_CONTRACT_FINGERPRINT {{ {_format_bytes(self.engine_fp)} }}\n",
        )
        self.write("CrestCore/native/ContentFilter/include/crest_content_filter.h", "// filter\n")
        for script in (
            "chromium_lock.py",
            "chromium_fork.py",
            "chromium_receipt.py",
            "prepare-chromium.py",
            "apply-chromium-host.py",
            "configure-chromium.py",
            "build-chromium-baseline.py",
        ):
            self.write(f"Scripts/control-plane/{script}", f"# {script}\n")
        self.write(
            "OdeCore/src/OdeCore.Native/Generated/ContractCodec.g.cs",
            f"public static ReadOnlySpan<byte> Fingerprint => [\n    {_format_bytes(self.app_fp)}\n];\n"
            f"public static ReadOnlySpan<byte> EngineFingerprint => [\n    {_format_bytes(self.engine_fp)}\n];\n",
        )
        self.write(
            "OdeShared/Infrastructure/Core/Generated/CoreCodec.generated.swift",
            f"static let fingerprint: [UInt8] = [\n    {_format_bytes(self.app_fp)}\n]\n"
            f"static let engineFingerprint: [UInt8] = [\n    {_format_bytes(self.engine_fp)}\n]\n",
        )

    def _build_evidence(self) -> None:
        self.evidence.mkdir(parents=True, exist_ok=True)
        self.provenance_path = self.evidence / "engine.zip.json"
        self.provenance_path.write_text(json.dumps(self.provenance_data, indent=2), encoding="utf-8")

        self.engine_header_path = self.evidence / "crest_engine_contract.h"
        self.engine_header_path.write_bytes(
            (self.repo / "CrestContracts/include/crest_engine_contract.h").read_bytes()
        )

        self.engine_source = self.evidence / "chromium-src"
        crest_dir = self.engine_source / "chrome/browser/ui/crest"
        crest_dir.mkdir(parents=True, exist_ok=True)
        for rel in COMPAT.ENGINE_BOUNDARY_HEADERS:
            src = self.repo / rel
            (crest_dir / src.name).write_bytes(src.read_bytes())

        self.engine_app = self.evidence / "Chromium.app"
        plist_path = self.engine_app / "Contents/Info.plist"
        plist_path.parent.mkdir(parents=True, exist_ok=True)
        plist_path.write_bytes(plistlib.dumps({"CFBundleShortVersionString": self.pinned_version}))

        self.framework = self.engine_app / "Contents/Frameworks/Chromium Framework.framework"
        (self.framework / "Resources").mkdir(parents=True)
        (self.framework / "Resources/Info.plist").write_bytes(plist_path.read_bytes())
        (self.framework / "Chromium Framework").write_bytes(b"fixture" + bytes.fromhex(self.engine_fp))

    def run_cli(self, *extra_args: str) -> tuple[int, dict]:
        result = subprocess.run(
            [sys.executable, str(SCRIPT_PATH), "--repo", str(self.repo), *extra_args],
            capture_output=True, text=True, timeout=15,
        )
        if result.stderr:
            raise AssertionError(f"Unexpected stderr: {result.stderr}")
        return result.returncode, json.loads(result.stdout)


class ChromiumCompatibilityTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.fixture = SyntheticFixture(Path(self.temp.name))

    def _full_args(self, use_source: bool = False) -> list[str]:
        header_flag = ("--engine-source", str(self.fixture.engine_source)) if use_source else (
            "--engine-header", str(self.fixture.engine_header_path)
        )
        return [
            "--provenance", str(self.fixture.provenance_path),
            *header_flag,
            "--engine-app", str(self.fixture.engine_app),
        ]

    def test_architecture_lock_binds_arm64_only_and_rejects_ambiguous_json(self):
        fixture = self.fixture
        lock = fixture.lock
        digest = lock["performanceInputs"].pop("pgoSHA256")
        lock["architectures"] = {"arm64": {
            "output": "out/CrestBaseline",
            "pgoProfileFile": "chrome/build/mac-arm.pgo.txt",
            "pgoProfile": "chrome-mac-arm-8103-1794339562-" + "a" * 40 + "-" + "b" * 40 + ".profdata",
            "pgoSHA256": digest,
        }}
        path = fixture.repo / "CrestEngines/Chromium/source.lock.json"
        text = json.dumps(lock)
        for content, expected in ((text, 0), (text.replace('"architectures":', '"architectures": null, "architectures":'), 1)):
            with self.subTest(expected=expected):
                path.write_text(content)
                fixture.provenance_data["engineKey"] = chromium_engine.engine_key(fixture.repo)
                fixture.provenance_path.write_text(json.dumps(fixture.provenance_data))
                code, report = fixture.run_cli(*self._full_args())
                self.assertEqual(code, expected, report)
                if expected:
                    self.assertIn("duplicate", str(report["problems"]).lower())

    def test_provenance_cannot_override_or_duplicate_the_arm64_profile(self):
        data = self.fixture.provenance_data
        for text in (json.dumps(dict(data, architecture="x64")),
                     json.dumps(data).replace('"pgoSHA256":', '"pgoSHA256": null, "pgoSHA256":')):
            self.fixture.provenance_path.write_text(text)
            code, report = self.fixture.run_cli(*self._full_args())
            self.assertEqual(code, 1, report)
            self.assertFalse(report["compatible"])

    def test_provenance_rejects_conflicting_profile_fields(self):
        fixture = self.fixture
        recipe = COMPAT.parse_lock_recipe(fixture.lock)
        for field, value in (("pgoProfile", "chrome-mac-8103-123-" + "a" * 40 + "-" + "b" * 40 + ".profdata"),
                             ("pgoProfileFile", "chrome/build/mac.pgo.txt"), ("output", "out/CrestBaseline-x64"),
                             ("performanceInputs", {"pgoSHA256": "f" * 64}),
                             ("buildArguments", {"target_cpu": "x64"}),
                             ("developmentBuildArguments", {"chrome_pgo_phase": 2})):
            with self.subTest(field=field):
                fixture.provenance_path.write_text(json.dumps(fixture.provenance_data | {field: value}))
                check, problems = COMPAT.check_provenance(fixture.provenance_path, fixture.engine_key, recipe)
                self.assertEqual(check["status"], "mismatch")
                self.assertTrue(problems)

    def test_exact_matching_offline_evidence_passes(self) -> None:
        for use_source in (False, True):
            with self.subTest(use_source=use_source):
                code, report = self.fixture.run_cli(*self._full_args(use_source=use_source))
                self.assertEqual(code, 0, report)
                self.assertIs(report["compatible"], True)
                self.assertEqual(report["status"], "compatible")
                self.assertEqual(report["problems"], [])
                self.assertEqual(report["repo"]["engine_key"], self.fixture.engine_key)
                self.assertEqual(report["repo"]["pinned_chromium_version"], self.fixture.pinned_version)

    def test_exact_engine_key_mismatches_fail_closed(self) -> None:
        # Same 16-char short tag prefix, different suffix must still fail closed.
        same_prefix_wrong_suffix = self.fixture.engine_key[:16] + ("0" if self.fixture.engine_key[16] != "0" else "1") + self.fixture.engine_key[17:]
        for bad_key in ("f" * 64, same_prefix_wrong_suffix, self.fixture.engine_key[:16], None, 42):
            with self.subTest(bad_key=bad_key):
                prov = copy.deepcopy(self.fixture.provenance_data)
                if bad_key is None:
                    prov.pop("engineKey")
                else:
                    prov["engineKey"] = bad_key
                self.fixture.provenance_path.write_text(json.dumps(prov), encoding="utf-8")
                code, report = self.fixture.run_cli(*self._full_args())
                self.assertEqual(code, 1)
                self.assertIs(report["compatible"], False)
                self.assertEqual(report["checks"]["engine_key_provenance"]["status"], "mismatch")

    def test_whitespace_edit_in_engine_input_causes_key_mismatch(self) -> None:
        overlay = self.fixture.repo / "CrestEngines/Chromium/Overlay/chrome/browser/ui/crest/crest_chrome_host.mm"
        overlay.write_text(overlay.read_text(encoding="utf-8") + "\n   ", encoding="utf-8")
        code, report = self.fixture.run_cli(*self._full_args())
        self.assertEqual(code, 1)
        self.assertIs(report["compatible"], False)
        self.assertNotEqual(report["repo"]["engine_key"], self.fixture.engine_key)
        self.assertTrue(any("Engine key mismatch:" in p for p in report["problems"]), report)

    def test_header_fingerprint_mismatches_fail_closed(self) -> None:
        other_fp = "33" * 32
        # 1. Target engine header kFingerprint differs from repo.
        self.fixture.engine_header_path.write_text(
            f"inline constexpr std::array<uint8_t, 32> kFingerprint = {{\n    {_format_bytes(other_fp)}}};\n",
            encoding="utf-8",
        )
        code, report = self.fixture.run_cli(*self._full_args())
        self.assertEqual(code, 1)
        self.assertIs(report["compatible"], False)
        self.assertTrue(any("Engine header fingerprint mismatch:" in p for p in report["problems"]), report)

        # 2. Same kFingerprint bytes, but altered header content must also fail closed.
        self.fixture.engine_header_path.write_text(
            (self.fixture.repo / "CrestContracts/include/crest_engine_contract.h").read_text(encoding="utf-8") + "// drift\n",
            encoding="utf-8",
        )
        code, report = self.fixture.run_cli(*self._full_args())
        self.assertEqual(code, 1)
        self.assertTrue(any("Engine contract header bytes differ" in p for p in report["problems"]), report)

        # Restore target engine header; mutate repo-internal Swift codec engine fingerprint.
        self.fixture.engine_header_path.write_bytes(
            (self.fixture.repo / "CrestContracts/include/crest_engine_contract.h").read_bytes()
        )
        swift_codec = self.fixture.repo / "OdeShared/Infrastructure/Core/Generated/CoreCodec.generated.swift"
        swift_codec.write_text(
            f"static let fingerprint: [UInt8] = [\n    {_format_bytes(self.fixture.app_fp)}\n]\n"
            f"static let engineFingerprint: [UInt8] = [\n    {_format_bytes(other_fp)}\n]\n",
            encoding="utf-8",
        )
        code, report = self.fixture.run_cli(*self._full_args())
        self.assertEqual(code, 1)
        self.assertTrue(any("Engine contract fingerprint mismatch" in p for p in report["problems"]), report)

        # Mutate repo-internal C# codec app fingerprint.
        swift_codec.write_text(
            f"static let fingerprint: [UInt8] = [\n    {_format_bytes(self.fixture.app_fp)}\n]\n"
            f"static let engineFingerprint: [UInt8] = [\n    {_format_bytes(self.fixture.engine_fp)}\n]\n",
            encoding="utf-8",
        )
        cs_codec = self.fixture.repo / "OdeCore/src/OdeCore.Native/Generated/ContractCodec.g.cs"
        cs_codec.write_text(
            f"public static ReadOnlySpan<byte> Fingerprint => [\n    {_format_bytes(other_fp)}\n];\n"
            f"public static ReadOnlySpan<byte> EngineFingerprint => [\n    {_format_bytes(self.fixture.engine_fp)}\n];\n",
            encoding="utf-8",
        )
        code, report = self.fixture.run_cli(*self._full_args())
        self.assertEqual(code, 1)
        self.assertTrue(any("App contract fingerprint mismatch" in p for p in report["problems"]), report)

    def test_engine_source_boundary_header_drift_fails_closed(self) -> None:
        target = self.fixture.engine_source / "chrome/browser/ui/crest/CrestChromiumHost.h"
        target.write_text("// stale host header\n", encoding="utf-8")
        code, report = self.fixture.run_cli(*self._full_args(use_source=True))
        self.assertEqual(code, 1)
        self.assertTrue(any("CrestChromiumHost.h" in p for p in report["problems"]), report)

    def test_pinned_version_mismatches_fail_closed(self) -> None:
        # 1. Provenance version differs from source.lock.json.
        prov = copy.deepcopy(self.fixture.provenance_data)
        prov["chromium"] = "156.0.8078.80"
        self.fixture.provenance_path.write_text(json.dumps(prov), encoding="utf-8")
        code, report = self.fixture.run_cli(*self._full_args())
        self.assertEqual(code, 1)
        self.assertTrue(any("Pinned Chromium version mismatch in provenance:" in p for p in report["problems"]), report)
        self.fixture.provenance_path.write_text(json.dumps(self.fixture.provenance_data), encoding="utf-8")

        # 2. Bundle CFBundleShortVersionString differs from pinned version.
        plist_path = self.fixture.engine_app / "Contents/Info.plist"
        plist_path.write_bytes(plistlib.dumps({"CFBundleShortVersionString": "156.0.8078.80"}))
        code, report = self.fixture.run_cli(*self._full_args())
        self.assertEqual(code, 1)
        self.assertTrue(any("Pinned Chromium version mismatch in bundle:" in p for p in report["problems"]), report)

        # 3. Packaged app uses OdeChromiumEngineVersion when present.
        plist_path.write_bytes(plistlib.dumps({
            "CFBundleShortVersionString": "0.9.42",
            "OdeChromiumEngineVersion": self.fixture.pinned_version,
        }))
        code, report = self.fixture.run_cli(*self._full_args())
        self.assertEqual(code, 0, report)

        plist_path.write_bytes(plistlib.dumps({
            "CFBundleShortVersionString": "0.9.42",
            "OdeChromiumEngineVersion": "156.0.8078.80",
        }))
        code, report = self.fixture.run_cli(*self._full_args())
        self.assertEqual(code, 1)
        self.assertTrue(any("Pinned Chromium version mismatch in bundle:" in p for p in report["problems"]), report)

    def test_outer_plist_cannot_stand_in_for_the_embedded_engine(self) -> None:
        binary = self.fixture.framework / "Chromium Framework"
        binary.unlink()
        code, report = self.fixture.run_cli(*self._full_args())
        self.assertEqual(code, 1, report)
        binary.write_bytes(bytes.fromhex(self.fixture.app_fp))
        code, report = self.fixture.run_cli(*self._full_args())
        self.assertEqual(code, 1, report)
        binary.write_bytes(bytes.fromhex(self.fixture.engine_fp))
        (self.fixture.framework / "Resources/Info.plist").write_bytes(
            plistlib.dumps({"CFBundleShortVersionString": "156.0.0.1"})
        )
        code, report = self.fixture.run_cli(*self._full_args())
        self.assertEqual(code, 1, report)

    def test_missing_evidence_fails_closed(self) -> None:
        # No evidence flags at all.
        code, report = self.fixture.run_cli()
        self.assertEqual(code, 1)
        self.assertIs(report["compatible"], False)
        self.assertEqual(report["checks"]["engine_key_provenance"]["status"], "missing")
        self.assertEqual(report["checks"]["engine_header_fingerprint"]["status"], "missing")
        self.assertEqual(report["checks"]["engine_bundle_version"]["status"], "missing")

        # Omitting any one required piece of evidence fails closed.
        full = {
            "provenance": ("--provenance", str(self.fixture.provenance_path)),
            "header": ("--engine-header", str(self.fixture.engine_header_path)),
            "app": ("--engine-app", str(self.fixture.engine_app)),
        }
        for omitted in full:
            with self.subTest(omitted=omitted):
                args = [item for name, pair in full.items() if name != omitted for item in pair]
                code, report = self.fixture.run_cli(*args)
                self.assertEqual(code, 1)
                self.assertIs(report["compatible"], False)

        # Nonexistent paths fail closed.
        missing_path = str(self.fixture.evidence / "does-not-exist")
        for flag in ("--provenance", "--engine-header", "--engine-app"):
            with self.subTest(missing_flag=flag):
                args = list(self._full_args())
                idx = args.index(flag)
                args[idx + 1] = missing_path
                code, report = self.fixture.run_cli(*args)
                self.assertEqual(code, 1)
                self.assertIs(report["compatible"], False)

        # Missing repo lock fails closed and prevents target checks from reporting matched.
        (self.fixture.repo / "CrestEngines/Chromium/source.lock.json").unlink()
        code, report = self.fixture.run_cli(*self._full_args())
        self.assertEqual(code, 1)
        self.assertIs(report["compatible"], False)
        self.assertEqual(report["checks"]["engine_bundle_version"]["status"], "unverified")

    def test_compare_git_ref_detects_working_tree_key_discrepancy(self) -> None:
        repo = self.fixture.repo
        subprocess.run(["git", "-C", str(repo), "init", "-q"], check=True)
        subprocess.run(["git", "-C", str(repo), "config", "user.email", "test@example.invalid"], check=True)
        subprocess.run(["git", "-C", str(repo), "config", "user.name", "Test"], check=True)
        subprocess.run(["git", "-C", str(repo), "add", "."], check=True)
        subprocess.run(["git", "-C", str(repo), "commit", "--no-gpg-sign", "-q", "-m", "init"], check=True)

        # Clean tree matches HEAD.
        code, report = self.fixture.run_cli(*self._full_args(), "--compare-git-ref", "HEAD")
        self.assertEqual(code, 0, report)
        self.assertEqual(report["checks"]["git_ref_engine_key"]["status"], "matched")
        self.assertEqual(report["checks"]["git_ref_engine_key"]["differing_inputs"], [])

        # Whitespace edit in overlay creates exact HEAD vs working-tree discrepancy.
        overlay = repo / "CrestEngines/Chromium/Overlay/chrome/browser/ui/crest/crest_chrome_host.mm"
        overlay.write_text(overlay.read_text(encoding="utf-8") + "\n", encoding="utf-8")
        new_key = chromium_engine.engine_key(repo)
        prov = copy.deepcopy(self.fixture.provenance_data)
        prov["engineKey"] = new_key
        self.fixture.provenance_path.write_text(json.dumps(prov), encoding="utf-8")

        code, report = self.fixture.run_cli(*self._full_args(), "--compare-git-ref", "HEAD")
        self.assertEqual(code, 1)
        self.assertIs(report["compatible"], False)
        ref_check = report["checks"]["git_ref_engine_key"]
        self.assertEqual(ref_check["status"], "mismatch")
        self.assertEqual(ref_check["ref_engine_key"], self.fixture.engine_key)
        self.assertEqual(ref_check["working_tree_engine_key"], new_key)
        self.assertEqual(
            [item["path"] for item in ref_check["differing_inputs"]],
            ["CrestEngines/Chromium/Overlay/chrome/browser/ui/crest/crest_chrome_host.mm"],
        )

    def test_compare_git_ref_handles_added_and_missing_single_file_inputs(self) -> None:
        repo = self.fixture.repo
        added_input = repo / "Scripts/control-plane/chromium_lock.py"
        original_lock_py = added_input.read_text(encoding="utf-8")
        added_input.unlink()
        subprocess.run(["git", "-C", str(repo), "init", "-q"], check=True)
        subprocess.run(["git", "-C", str(repo), "config", "user.email", "test@example.invalid"], check=True)
        subprocess.run(["git", "-C", str(repo), "config", "user.name", "Test"], check=True)
        subprocess.run(["git", "-C", str(repo), "add", "."], check=True)
        subprocess.run(["git", "-C", str(repo), "commit", "--no-gpg-sign", "-q", "-m", "before-lock-helper"], check=True)

        # Working tree adds a single-file engine input not present in HEAD: must report mismatch, not git error.
        added_input.write_text(original_lock_py, encoding="utf-8")
        code, report = self.fixture.run_cli(*self._full_args(), "--compare-git-ref", "HEAD")
        self.assertEqual(code, 1)
        ref_check = report["checks"]["git_ref_engine_key"]
        self.assertEqual(ref_check["status"], "mismatch", report)
        self.assertIn(
            {"path": "Scripts/control-plane/chromium_lock.py", "reason": "only_in_working_tree"},
            ref_check["differing_inputs"],
        )

        # Commit the file, then delete a single-file input in working tree: must report missing_in_working_tree.
        subprocess.run(["git", "-C", str(repo), "add", str(added_input)], check=True)
        subprocess.run(["git", "-C", str(repo), "commit", "--no-gpg-sign", "-q", "-m", "with-lock-helper"], check=True)
        added_input.unlink()
        code2, report2 = self.fixture.run_cli(*self._full_args(), "--compare-git-ref", "HEAD")
        self.assertEqual(code2, 1)
        ref_check2 = report2["checks"]["git_ref_engine_key"]
        self.assertEqual(ref_check2["status"], "unverified", report2)
        self.assertIn(
            {"path": "Scripts/control-plane/chromium_lock.py", "reason": "missing_in_working_tree"},
            ref_check2["differing_inputs"],
        )


if __name__ == "__main__":
    unittest.main()
