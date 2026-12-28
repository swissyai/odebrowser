"""Synthetic distribution packaging binding checks. No real cache, host or signing runs."""
import importlib.util
import os
from pathlib import Path
import shutil
import subprocess
import sys
import unittest
import urllib.request
from unittest.mock import patch

CONTROL = Path(__file__).resolve().parents[1] / "control-plane"
if str(CONTROL) not in sys.path:
    sys.path.insert(0, str(CONTROL))

import chromium_cache as cache
import test_chromium_cache as cache_tests


def load_packager():
    spec = importlib.util.spec_from_file_location("package_chromium_host", CONTROL / "package-chromium-host.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


packaging = load_packager()
PUBLICATION_REPOSITORY = "swissyai/odebrowser"


class ChromiumPackageBindingTests(unittest.TestCase):
    def setUp(self):
        fixture = cache_tests.CacheTests()
        self.addCleanup(fixture.doCleanups)
        fixture.setUp()
        self.cache = fixture
        self.f = fixture.f
        self.token = cache.select(self.f.repo, PUBLICATION_REPOSITORY, fixture.entry)
        self.out = self.f.root / "packages"
        self._seq = 0
        self.events = []
        self.copy_action = None
        self.provider_run = self.f.command
        self.enterContext(patch.object(cache, "download", side_effect=AssertionError("unexpected download")))
        self.enterContext(patch.object(cache, "extract", side_effect=AssertionError("unexpected extract")))
        self.enterContext(patch.object(subprocess, "run", side_effect=self.run_command))
        self.enterContext(patch.object(subprocess, "check_output", side_effect=AssertionError("unexpected check_output")))
        self.enterContext(patch.object(subprocess, "Popen", side_effect=AssertionError("unexpected Popen")))
        self.enterContext(patch.object(urllib.request, "urlopen", side_effect=AssertionError("unexpected urlopen")))
        self.enterContext(patch.object(packaging, "copy_host", side_effect=self.fake_copy_host))
        self.enterContext(patch.object(packaging, "write_markers", side_effect=self.fake_write_markers))

    def run_command(self, argv, **kwargs):
        cmd = list(map(str, argv))
        if cmd[0] == "cp":
            self.assertEqual(cmd[1], "-cRp" if Path(cmd[-2]) == self.cache.app else "-cR")
            self.assertIn(len(cmd), (4, 5))
            if len(cmd) == 5:
                self.assertEqual(cmd[2], "--")
            self.assertIs(kwargs.get("check"), True)
            self.events.append("copy")
            source, destination = Path(cmd[-2]), Path(cmd[-1])
            if self.copy_action is not None:
                self.copy_action(source, destination)
            else:
                shutil.copytree(source, destination, symlinks=True)
            return subprocess.CompletedProcess(cmd, 0)
        if cmd[:2] == ["gh", "api"]:
            self.assertTrue(cmd[-1].startswith(f"repos/{PUBLICATION_REPOSITORY}/"), cmd)
            self.events.append("provider")
            return self.provider_run(argv, **kwargs)
        raise AssertionError(f"Unexpected external command: {cmd!r}")

    def fake_copy_host(self, package):
        self.events.append("copy_host")
        package.resources.mkdir(parents=True, exist_ok=True)
        icon = package.resources / "Ode.icns"
        icon.write_bytes(b"synthetic icon")
        return icon

    def fake_write_markers(self, package, fd, initial):
        self.events.append("write_markers")
        package.resources.mkdir(parents=True, exist_ok=True)
        (package.resources / "Crest-Native-Host").write_text("synthetic\n")

    def next_output(self):
        self._seq += 1
        return self.out / f"Ode-{self._seq}.app"

    def parse_args(self, *, browser=None, output=None, distribution=True,
                   engine_selection=..., baseline=False, product=True):
        if engine_selection is ...:
            engine_selection = self.token
        argv = [
            "--browser", str(self.cache.app if browser is None else browser),
            "--signing-identity", "Developer ID Application: Fixture",
            "--output", str(self.next_output() if output is None else output),
        ]
        if distribution:
            argv.append("--distribution")
        if engine_selection is not None:
            argv += ["--engine-selection", engine_selection]
        if product:
            argv.append("--product")
        if baseline:
            argv.append("--baseline")
        return packaging.argument_parser().parse_args(argv)

    def make_package(self, **options):
        return packaging.Package(
            args=self.parse_args(**options),
            repo=self.f.repo,
            product_name="Ode",
            identity="com.odebrowser.ode",
            product_entitlements=None,
            cloud_entitlements=None,
            granted={},
        )

    def populate_entry(self, entry, repository=PUBLICATION_REPOSITORY):
        with patch.object(cache, "download", side_effect=self.cache.download), \
                patch.object(cache, "extract", side_effect=self.cache.extract), \
                patch.object(subprocess, "run", side_effect=self.provider_run):
            return cache.select(self.f.repo, repository, entry)

    def assert_refused(self, package, *, expect_copy=False, copy_action=None):
        self.events.clear()
        self.copy_action = copy_action if expect_copy else (lambda src, dst: self.fail("cp -cR reached"))
        try:
            with patch.object(packaging, "copy_host", side_effect=AssertionError("copy_host reached")) as copy_host, \
                    patch.object(packaging, "write_markers", side_effect=AssertionError("write_markers reached")) as markers:
                with self.assertRaises(packaging.Refusal):
                    packaging.assemble(package)
                copy_host.assert_not_called()
                markers.assert_not_called()
        finally:
            self.copy_action = None
        self.assertEqual("copy" in self.events, expect_copy)
        if not expect_copy:
            self.assertFalse(package.output.exists())

    def test_default_release_selection_uses_ode_even_in_another_repository(self):
        argv = ["chromium_cache.py", "--entry", str(self.cache.entry)]
        with patch.dict(os.environ, {"GITHUB_REPOSITORY": "example/other"}), \
                patch.object(sys, "argv", argv), \
                patch.object(cache, "__file__", str(self.f.repo / "Scripts/control-plane/chromium_cache.py")), \
                patch("builtins.print") as output:
            cache.main()
        output.assert_called_once_with(self.token)
        self.assertEqual(self.f.asset, f"Ode-Chromium-Engine-{self.f.key[:16]}-arm64.zip")

    def test_distribution_requires_engine_selection_and_binds_valid_copy(self):
        with patch.object(packaging, "product_identity", return_value=("Ode", "com.odebrowser.ode", "com.odebrowser.ode.dev")):
            for missing in (None, ""):
                with self.subTest(planned_missing=missing):
                    args = self.parse_args(baseline=True, product=False, engine_selection=missing)
                    with self.assertRaises(packaging.Refusal):
                        packaging.planned_package(args, self.f.repo)
            planned = packaging.planned_package(self.parse_args(baseline=True, product=False), self.f.repo)
            self.assertEqual(planned.args.engine_selection, self.token)

        for missing in (None, "", "   "):
            with self.subTest(assemble_missing=missing):
                self.assert_refused(self.make_package(engine_selection=missing))

        package = self.make_package()
        self.events.clear()
        icon = packaging.assemble(package)
        self.assertEqual(icon, package.resources / "Ode.icns")
        self.assertEqual(self.events[-3:], ["copy", "copy_host", "write_markers"])
        self.assertIn("provider", self.events[:-3])
        self.assertEqual((package.output / "Contents/data").read_bytes(), b"one")

        baseline = self.make_package(baseline=True, product=False)
        self.events.clear()
        self.assertIsNone(packaging.assemble(baseline))
        self.assertEqual(self.events[-2:], ["copy", "write_markers"])
        self.assertIn("provider", self.events[:-2])

        local = self.make_package(distribution=False, engine_selection=None, browser=self.f.bundle)
        self.events.clear()
        self.assertEqual(packaging.assemble(local), local.resources / "Ode.icns")
        self.assertEqual(self.events, ["copy", "copy_host", "write_markers"])

    def test_tampered_copied_output_blocks_before_host_and_markers(self):
        def tamper(kind):
            def action(source, destination):
                shutil.copytree(source, destination, symlinks=True)
                if kind == "modified":
                    (destination / "Contents/data").write_bytes(b"two")
                elif kind == "extra":
                    (destination / "Contents/injected").write_bytes(b"extra")
                elif kind == "missing":
                    (destination / "Contents/data").unlink()
                elif kind == "invalid_link":
                    (destination / "Contents/escape").symlink_to("../../outside")
            return action

        for kind in ("modified", "extra", "missing", "invalid_link"):
            for baseline in (False, True):
                with self.subTest(kind=kind, baseline=baseline):
                    package = self.make_package(baseline=baseline, product=not baseline)
                    self.assert_refused(package, expect_copy=True, copy_action=tamper(kind))

    def test_copied_bundle_failure_stops_transformation_and_signing(self):
        def replace_parent(source, destination):
            destination.parent.rename(self.f.root / "previous-output")
            destination.parent.mkdir()
            shutil.copytree(source, destination, symlinks=True)

        def change_mode(source, destination):
            shutil.copytree(source, destination, symlinks=True)
            data = destination / "Contents/data"
            data.chmod(data.stat().st_mode ^ 0o100)

        for action in (change_mode, replace_parent):
            package = self.make_package()
            with self.subTest(action=action.__name__), \
                    patch.object(packaging, "planned_package", return_value=package), \
                    patch.object(packaging, "sign") as sign:
                self.events.clear()
                self.copy_action = action
                with self.assertRaises(packaging.Refusal):
                    packaging.make_package(package.args, self.f.repo)
                self.assertEqual(self.events[-1], "copy")
                sign.assert_not_called()
                self.assertFalse((package.resources / "Crest-Native-Host").exists())

    def test_output_parent_link_to_original_directory_is_refused(self):
        def link_parent(source, destination):
            shutil.copytree(source, destination, symlinks=True)
            moved = self.f.root / "moved-output"
            destination.parent.rename(moved)
            destination.parent.symlink_to(moved, target_is_directory=True)

        self.assert_refused(self.make_package(), expect_copy=True, copy_action=link_parent)
        self.assertTrue(self.out.is_symlink())
        self.assert_refused(self.make_package())

    def test_output_changed_as_manifest_returns_stops_before_host(self):
        import chromium_receipt

        package = self.make_package()
        manifest = chromium_receipt.manifest

        def change(path, **kwargs):
            result = manifest(path, **kwargs)
            if path == package.output:
                (path / "Contents/data").write_bytes(b"two")
            return result

        with patch.object(chromium_receipt, "manifest", side_effect=change):
            self.assert_refused(package, expect_copy=True)

    def test_interrupted_copy_propagates_without_running_next_operations(self):
        def interrupt_copy(source, destination):
            (destination / "Contents").mkdir(parents=True)
            (destination / "Contents/data").write_bytes(b"partial")
            raise KeyboardInterrupt

        package = self.make_package()
        self.events.clear()
        self.copy_action = interrupt_copy
        try:
            with patch.object(packaging, "copy_host", side_effect=AssertionError("copy_host reached")) as copy_host, \
                    patch.object(packaging, "write_markers", side_effect=AssertionError("write_markers reached")) as markers:
                with self.assertRaises(KeyboardInterrupt):
                    packaging.assemble(package)
                copy_host.assert_not_called()
                markers.assert_not_called()
        finally:
            self.copy_action = None
        self.assertIn("copy", self.events)

        lookup_package = self.make_package()
        self.events.clear()
        self.copy_action = lambda src, dst: self.fail("cp -cR reached")

        def interrupt_lookup(event):
            if event == "lookup":
                raise KeyboardInterrupt

        self.f.hook = interrupt_lookup
        try:
            with patch.object(packaging, "copy_host", side_effect=AssertionError("copy_host reached")) as copy_host, \
                    patch.object(packaging, "write_markers", side_effect=AssertionError("write_markers reached")) as markers:
                with self.assertRaises(KeyboardInterrupt):
                    packaging.assemble(lookup_package)
                copy_host.assert_not_called()
                markers.assert_not_called()
        finally:
            self.f.hook = lambda event: None
            self.copy_action = None
        self.assertNotIn("copy", self.events)
        self.assertFalse(lookup_package.output.exists())

    def test_stale_or_foreign_selection_token_stops_before_copy(self):
        for bad_token in ("0" * 64, "not-a-token"):
            with self.subTest(token=bad_token):
                self.assert_refused(self.make_package(engine_selection=bad_token))

        foreign_entry = self.f.root / "foreign-cache" / self.f.tag
        foreign_token = self.populate_entry(foreign_entry, repository="example/engine")
        self.assert_refused(self.make_package(
            browser=foreign_entry / "extracted/Chromium.app", engine_selection=foreign_token))

        self.f.remote["id"] += 1
        try:
            self.assert_refused(self.make_package())
        finally:
            self.f.remote["id"] -= 1

        replacement = self.f.root / "replacement-app"
        shutil.copytree(self.f.bundle, replacement, symlinks=True)
        archived = self.f.root / "archived-app"
        self.cache.app.rename(archived)
        replacement.rename(self.cache.app)
        self.assert_refused(self.make_package())

        fresh_token = cache.select(self.f.repo, PUBLICATION_REPOSITORY, self.cache.entry)
        self.assertNotEqual(fresh_token, self.token)
        package = self.make_package(engine_selection=fresh_token)
        self.events.clear()
        self.assertEqual(packaging.assemble(package), package.resources / "Ode.icns")
        self.assertEqual(self.events[-3:], ["copy", "copy_host", "write_markers"])

    def test_wrong_browser_paths_and_legacy_overrides_stop_before_copy(self):
        direct_link = self.f.root / "linked-Chromium.app"
        direct_link.symlink_to(self.cache.app)
        parent_link = self.f.root / "linked-cache"
        parent_link.symlink_to(self.cache.entry.parent)
        sibling_entry = self.f.root / "sibling-cache" / self.f.tag
        self.populate_entry(sibling_entry)
        wrong_tag = self.f.root / "cache/chromium-engine-0000000000000000/extracted/Chromium.app"
        shutil.copytree(self.f.bundle, wrong_tag, symlinks=True)

        candidates = (
            ("local_build", self.f.bundle),
            ("wrong_app_in_selected_entry", self.cache.app.with_name("Other.app")),
            ("cache_entry_root", self.cache.entry),
            ("extracted_parent", self.cache.entry / "extracted"),
            ("direct_symlink", direct_link),
            ("symlinked_cache_parent", parent_link / self.f.tag / "extracted/Chromium.app"),
            ("sibling_cache_entry", sibling_entry / "extracted/Chromium.app"),
            ("wrong_tag_entry", wrong_tag),
        )
        for label, browser in candidates:
            with self.subTest(case=label):
                self.assert_refused(self.make_package(browser=browser))

        for name in ("ODE_CHROMIUM_APP", "CREST_CHROMIUM_APP"):
            with self.subTest(override=name), patch.dict(os.environ, {name: str(self.f.bundle)}):
                self.assert_refused(self.make_package())

    def test_cache_and_occupied_destinations_are_never_copy_targets(self):
        alias = self.f.root / "cache-alias"
        alias.symlink_to(self.cache.entry)
        for parent in (self.cache.entry, alias):
            with self.subTest(parent=parent):
                self.assert_refused(self.make_package(output=parent / "new" / "Ode.app"))
                self.assertFalse((self.cache.entry / "new").exists())
        # Model a case-insensitive filesystem that preserves the caller's spelling
        # through resolve() but reports the selected directory's physical identity.
        alternate = self.f.root / "CASE-PRESERVED"
        alternate.mkdir()
        actual_stat = Path.stat
        def stat_as_entry(path, *args, **kwargs):
            return actual_stat(self.cache.entry if path == alternate else path, *args, **kwargs)
        with patch.object(Path, "stat", stat_as_entry):
            self.assert_refused(self.make_package(output=alternate / "new" / "Ode.app"))
        self.assertFalse((alternate / "new").exists())
        target = self.f.root / "not-created"
        output = self.f.root / "existing.app"
        output.symlink_to(target)
        self.assert_refused(self.make_package(output=output))
        self.assertEqual(output.readlink(), target)
        self.assertFalse(target.exists())
        self.assertEqual(cache.select(self.f.repo, PUBLICATION_REPOSITORY, self.cache.entry, self.token), self.token)

    def test_source_change_before_and_during_copy_blocks_packaging(self):
        data = self.cache.app / "Contents/data"
        original = data.read_bytes()

        data.write_bytes(b"two")
        try:
            self.assert_refused(self.make_package())
        finally:
            data.write_bytes(original)

        lookups = 0

        def drift_during_lookup(event):
            nonlocal lookups
            if event == "lookup":
                lookups += 1
                if lookups == 2:
                    data.write_bytes(b"two")

        self.f.hook = drift_during_lookup
        try:
            self.assert_refused(self.make_package())
        finally:
            self.f.hook = lambda event: None
            data.write_bytes(original)
        self.assertGreaterEqual(lookups, 2)

        def mutate_source_before_copy(source, destination):
            (source / "Contents/data").write_bytes(b"two")
            shutil.copytree(source, destination, symlinks=True)

        try:
            self.assert_refused(self.make_package(), expect_copy=True, copy_action=mutate_source_before_copy)
        finally:
            data.write_bytes(original)

        engine_input = self.f.repo / "Scripts/control-plane/configure-chromium.py"
        prior_input = engine_input.read_text()
        engine_input.write_text("modified")
        try:
            self.assert_refused(self.make_package())
        finally:
            engine_input.write_text(prior_input)

        package = self.make_package()
        self.events.clear()
        self.assertEqual(packaging.assemble(package), package.resources / "Ode.icns")
        self.assertEqual(self.events[-3:], ["copy", "copy_host", "write_markers"])
