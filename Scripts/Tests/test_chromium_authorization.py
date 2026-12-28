"""Offline ownership and evidence checks with temporary Chromium stand-ins only."""
import contextlib
import io
import json
import os
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

import test_chromium_configuration as configuration

fork = configuration.fork
prepare = configuration.prepare


def snapshot(root):
    def entry(p):
        st = p.lstat()
        return (st.st_dev, st.st_ino, st.st_mode, st.st_nlink,
                p.readlink() if p.is_symlink() else p.read_bytes() if p.is_file() else None)
    return {p: entry(p) for p in root.rglob("*")}


class Fixture(unittest.TestCase):
    def setUp(self):
        cfg = configuration.ChromiumConfigurationTests()
        self.addCleanup(cfg.doCleanups)
        cfg.setUp()
        self.cfg = cfg
        self.repo, self.root = cfg.repo, cfg.repo.parent
        cfg.path.write_text(json.dumps(cfg.flat()))
        for name in fork.chromium_engine.INPUTS:
            path = self.repo / name
            if path == cfg.path:
                continue
            if name.endswith(("/Overlay", "/Patches")):
                path = path / ("example.cc" if name.endswith("/Overlay") else "series")
            path.parent.mkdir(exist_ok=True, parents=True)
            path.write_text("{}" if path.name == "host-inputs.json" else "")
        self.tree = fork.Workspace(self.root / "work", self.repo)
        self.source = self.tree.source
        self.cache = self.root / "cache"
        self.fresh = self.root / "new"
        self.output = self.source / fork.BUILD_DIRECTORY
        self.bundle = self.output / "Chromium.app"

    def prepared(self):
        self.output.mkdir(parents=True)
        for name in ("gn", "args.gn", "build.ninja"):
            (self.output / name).write_text("synthetic")
        (self.tree.directory / "prepared.json").write_text(json.dumps({"preparationKey": self.tree.key}))
        (self.source / "chrome").mkdir()
        (self.source / "chrome/VERSION").write_text("MAJOR=157\nMINOR=0\nBUILD=8103\nPATCH=80\n")
        self.tree.require_prepared()


class PreparationTests(Fixture):
    def invoke(self, source, downloads, *extra):
        argv = ["prepare", "--source", str(source), "--downloads", str(downloads), *extra]
        with patch.object(prepare, "REPO", self.repo), patch.object(prepare, "ENGINE", self.cfg.path.parent), \
                patch.object(sys, "argv", argv), contextlib.redirect_stdout(io.StringIO()), \
                contextlib.redirect_stderr(io.StringIO()):
            prepare.main()

    def rejected(self, source, downloads, *extra):
        before = snapshot(self.root)
        with contextlib.ExitStack() as stack:
            guards = [stack.enter_context(patch.object(owner, method, side_effect=AssertionError(method)))
                      for owner, method in ((prepare, "fetch"), (prepare, "extract"), (prepare, "run"),
                                            (Path, "mkdir"), (Path, "rename"), (Path, "unlink"), (Path, "replace"))]
            with self.assertRaises((ValueError, SystemExit, OSError)):
                self.invoke(source, downloads, *extra)
            for guard in guards:
                guard.assert_not_called()
        self.assertEqual(snapshot(self.root), before)

    def test_paths_are_checked_before_fetch(self):
        self.rejected(self.source, self.cache)
        self.prepared()
        self.bundle.mkdir()
        (self.tree.root / ".crest-build.lock").touch()
        self.rejected(self.fresh, self.tree.root)
        legacy = self.root / "legacy"
        legacy.mkdir()
        (legacy / "prepared.json").write_text("{}")
        self.rejected(self.fresh, legacy)
        alias = self.root / "compat"
        alias.symlink_to(self.source)
        for base in (self.bundle, alias / fork.BUILD_DIRECTORY / "Chromium.app"):
            with self.subTest(base=base):
                self.rejected(base / "new", self.cache)
                self.rejected(self.fresh, base / "cache")
        for name in ("src", "src.partial", "downloads", "archive", "partial"):
            with self.subTest(name=name):
                root = self.root / "links" / name
                source, downloads = root / "src", root / "cache"
                links = {"src": source, "src.partial": root / "src.partial", "downloads": downloads,
                         "archive": downloads / "chromium.tar.xz", "partial": downloads / "chromium.tar.xz.partial"}
                link = links[name]
                link.parent.mkdir(parents=True)
                link.symlink_to(self.bundle / "missing")
                self.rejected(source, downloads)

    def test_unmanaged_and_verify_only(self):
        self.prepared()
        before = snapshot(self.root)
        with patch.object(prepare, "fetch", side_effect=RuntimeError("fetch boundary")) as fetch:
            self.invoke(self.source, self.cache, "--verify-only")
            fetch.assert_not_called()
            with self.assertRaisesRegex(RuntimeError, "fetch boundary"):
                self.invoke(self.fresh, self.cache)
            fetch.assert_called_once()
        self.assertEqual(snapshot(self.root), before)

    def test_only_locked_exact_reservation_may_prepare(self):
        self.tree.directory.mkdir(parents=True)
        with fork.exclusive_workspace(self.tree.root) as identity:
            self.tree.bind_lock(identity)
            def launch(command, **kwargs):
                fd, reader = kwargs["pass_fds"]
                self.assertEqual(int(command[command.index("--workspace-lock-fd") + 1]), fd)
                self.assertEqual(int(command[command.index("--operation-fd") + 1]), reader)
                option = ("--workspace-lock-fd", str(fd), "--operation-fd", str(reader))
                action(*option)
                return fork.subprocess.CompletedProcess(command, 0)
            def positive(*option):
                with patch.object(prepare, "fetch", side_effect=RuntimeError("managed fetch")) as fetch:
                    with self.assertRaisesRegex(RuntimeError, "managed fetch"):
                        self.invoke(self.source, self.tree.downloads, *option)
                    fetch.assert_called_once()
            with patch.object(fork.subprocess, "run", side_effect=launch) as run:
                for action in (lambda *o: self.rejected(self.source, self.cache, *o),
                               lambda *o: self.rejected(self.source / "other", self.tree.downloads, *o),
                               positive, lambda *o: self.rejected(self.source, self.tree.downloads, *o)):
                    if run.call_count == 3:
                        (self.tree.directory / "build-receipt.json").write_text("{}")
                    self.tree.script("prepare-chromium.py", "--source", self.source, "--downloads", self.tree.downloads)
                self.assertEqual(run.call_count, 4)
        with (self.tree.root / ".crest-build.lock").open("rb") as stream:
            with self.assertRaisesRegex(ValueError, "held workspace lock"):
                fork.child_workspace(self.source, self.repo, stream.fileno())

    def test_install_rechecks_after_extraction(self):
        self.prepared()
        def changed(*args, **kwargs):
            self.fresh.symlink_to(self.source)
            return {}
        with patch.object(prepare, "fetch"), patch.object(prepare, "extract"), \
                patch.object(prepare, "deps_dependencies", side_effect=changed), \
                patch.object(Path, "rename", side_effect=AssertionError("rename")), \
                patch.object(prepare, "run", side_effect=AssertionError("bootstrap")), \
                self.assertRaisesRegex(ValueError, "Changed or linked"):
            self.invoke(self.fresh, self.cache)
        self.assertEqual(self.fresh.readlink(), self.source)

    def test_reserved_stage_rechecks_peers_before_install(self):
        self.tree.directory.mkdir(parents=True)
        peer = self.tree.directory.parent / ("b" * 20)
        peer.mkdir()
        def after_extract(archive, stage, **kwargs):
            (peer / "src").symlink_to(stage)
        with fork.exclusive_workspace(self.tree.root), patch.object(prepare, "fetch"), \
                fork._handoff("prepare-chromium.py", b"") as reader, \
                patch.object(prepare, "extract", side_effect=after_extract), \
                patch.object(prepare, "deps_dependencies", side_effect=AssertionError("DEPS")), \
                patch.object(Path, "rename", side_effect=AssertionError("rename")), \
                patch.object(prepare, "run", side_effect=AssertionError("bootstrap")), \
                self.assertRaisesRegex(ValueError, "Managed alias"):
            self.invoke(self.source, self.tree.downloads, "--workspace-lock-fd", str(self.tree.writer()),
                        "--operation-fd", str(reader))
        self.assertFalse(self.source.exists())
        self.assertTrue((self.tree.directory / "src.partial").is_dir())

    def test_late_staging_alias_stops_before_extraction(self):
        self.prepared()
        stage = self.root / "new.partial"
        def after_lookup(*args, **kwargs):
            stage.symlink_to(self.source / "missing")
            return self.root / "unused"
        with patch.object(prepare, "fetch", side_effect=after_lookup), \
                patch.object(Path, "mkdir", side_effect=AssertionError("mkdir")), \
                patch.object(prepare, "extract", side_effect=AssertionError("extract")), \
                self.assertRaises((ValueError, SystemExit, OSError)):
            self.invoke(self.fresh, self.cache)
        self.assertEqual(stage.readlink(), self.source / "missing")


class ManifestTests(Fixture):
    def test_manifest_binds_the_whole_tree_and_is_location_independent(self):
        from chromium_receipt import manifest
        trees = [self.root / name for name in ("one", "two")]
        for i, tree in enumerate(trees):
            for name in (("empty", "Versions/A") if i else ("Versions/A", "empty")):
                (tree / name).mkdir(parents=True)
            (tree / "Versions/A/data").write_bytes(b"abc")
            (tree / "Versions/Current").symlink_to("A")
            (tree / "resource").symlink_to("Versions/Current/data")
        original = manifest(trees[0])
        self.assertEqual(original, manifest(trees[1]))
        self.assertEqual(original["entries"], 7)
        self.assertEqual(original["bytes"], 3)
        file = trees[1] / "Versions/A/data"
        file.write_bytes(b"xyz")
        changed = manifest(trees[1])
        self.assertNotEqual(changed, original)
        file.chmod(0o755)
        self.assertNotEqual(manifest(trees[1]), changed)
        (trees[0] / "extra").mkdir()
        self.assertNotEqual(manifest(trees[0]), original)

    def test_rejects_ambiguous_or_nonportable_trees(self):
        from chromium_receipt import manifest
        for name, target in (("slash", "data/"), ("dot", "data/.")):
            with self.subTest(target=target):
                base = self.root / name
                base.mkdir()
                (base / "data").touch()
                os.symlink(target, base / "link")
                with self.assertRaisesRegex(ValueError, "Invalid link"):
                    manifest(base)
        for kind in ("absolute", "outside", "dangling", "cycle", "ancestor", "hard", "fifo", "case", "attributes"):
            with self.subTest(kind=kind), contextlib.ExitStack() as stack:
                root = self.root / kind
                root.mkdir()
                item = root / "entry"
                if kind == "hard":
                    item.hardlink_to(self.cfg.args)
                elif kind == "fifo":
                    os.mkfifo(item)
                elif kind == "case":
                    item.touch()
                    stack.enter_context(patch.object(os, "listdir", return_value=["entry", "ENTRY"]))
                elif kind == "attributes":
                    stack.enter_context(patch("chromium_receipt.has_attributes", return_value=True))
                else:
                    item.symlink_to({"absolute": str(self.cfg.args), "outside": "../src",
                                     "dangling": "no", "cycle": "entry", "ancestor": "."}[kind])
                with self.assertRaises(ValueError):
                    manifest(root)


class ReceiptTests(Fixture):
    def setUp(self):
        super().setUp()
        self.prepared()
        import test_chromium_fork
        self.using = test_chromium_fork.simulated_replacements
        self.resources = self.bundle / "Contents/Resources"
        self.resources.mkdir(parents=True)
        self.file = self.resources / "data"
        self.file.write_bytes(b"one")
        binary = self.bundle / "Contents/MacOS/Chromium"
        binary.parent.mkdir()
        binary.write_text("fixture")
        binary.chmod(0o755)
        (self.bundle / "Contents/Info.plist").write_text("synthetic")
        self.generation = self.tree.directory / "build-generation.json"
        self.receipt = self.tree.directory / "build-receipt.json"
        self.legacy = self.tree.root / "last-build.json"
        self.legacy.write_text('{"older":"untouched"}')
        self.lock = self.enterContext(fork.exclusive_workspace(self.tree.root))
        self.tree.bind_lock(self.lock)

    def build(self, smoke=None, script=None, matches=True, commit=lambda: "c" * 40):
        def launch(name, *args, **kwargs):
            if name != "prepare-chromium.py":
                self.assertTrue(self.generation.read_bytes())
            if script:
                script(name)
        with patch.object(self.tree, "script", side_effect=launch), \
                patch.object(self.tree, "current_commit", side_effect=commit), \
                patch.object(fork, "run", return_value=""), patch.object(fork, "download_profile"), \
                patch.object(fork, "performance_configuration_matches", return_value=matches), \
                patch.object(fork, "smoke_engine", side_effect=smoke):
            return self.tree.build(self.cfg.sdk, "unused", 2, 1)

    def test_success_rebuild_and_interruption(self):
        import chromium_receipt as receipts
        before = snapshot(self.root)[self.legacy]
        with self.using(self.root) as writes:
            first = self.build()
            self.assertEqual(receipts.verify(self.tree), first)
            def interrupt(name):
                if name == "apply-chromium-host.py":
                    with self.assertRaisesRegex(ValueError, "generation"):
                        receipts.verify(self.tree)
                    raise KeyboardInterrupt()
            with self.assertRaises(KeyboardInterrupt):
                self.build(script=interrupt)
            self.assertEqual(json.loads(self.receipt.read_bytes()), first)
            with self.assertRaisesRegex(ValueError, "generation"):
                receipts.verify(self.tree)
            last = self.build()
            self.assertNotEqual(first["generation"], last["generation"])
            self.assertEqual(receipts.verify(self.tree), last)
            self.assertEqual([p for p in writes if p in (self.receipt, self.generation)],
                             [self.generation, self.receipt, self.generation, self.generation, self.receipt])
        self.assertEqual(snapshot(self.root)[self.legacy], before)

    def test_standalone_writers_reject_managed_sources_and_compatibility_links(self):
        link = self.root / "compatibility"
        link.symlink_to(self.source)
        for module, options in ((configuration.configure, ["--configuration", "development"]),
                                (configuration.script("apply-chromium-host"), ["--apply"]),
                                (configuration.script("build-chromium-baseline"), [])):
            for path in (self.source, link):
                with self.subTest(writer=module.__name__, path=path), contextlib.ExitStack() as stack:
                    before = snapshot(self.root)
                    stack.enter_context(patch.object(sys, "argv", ["tool", "--source", str(path), *options]))
                    stack.enter_context(patch.object(module, "REPO", self.repo, create=True))
                    for target in ("subprocess.run", "subprocess.check_output", "subprocess.Popen",
                                   "pathlib.Path.write_text", "pathlib.Path.mkdir", "shutil.copyfile"):
                        stack.enter_context(patch(target, side_effect=AssertionError(target)))
                    with self.assertRaisesRegex(ValueError, "managed Chromium"):
                        module.main()
                    self.assertEqual(snapshot(self.root), before)

    def test_failed_smoke_or_output_drift_never_completes(self):
        for kind in ("interrupt", "low space", "resource", "arguments", "input", "ninja", "commit"):
            with self.subTest(kind=kind):
                self.failure_case(kind)

    def failure_case(self, kind):
        # Each attempt has an isolated filesystem view with no simulated writes leaking to the next.
        other = ReceiptTests()
        other.setUp()
        try:
            other.run_failure(kind)
        finally:
            other.doCleanups()

    def run_failure(self, kind):
        import chromium_receipt as receipts
        ran = []
        def smoke(*unused):
            ran.append("smoke")
            if kind == "interrupt":
                raise KeyboardInterrupt()
            if kind == "low space":
                raise OSError("disk full")
            if kind == "resource":
                self.file.write_text("two")
            if kind == "arguments":
                (self.output / "args.gn").write_text("changed")
            if kind == "input":
                (self.repo / "Scripts/control-plane/chromium_receipt.py").write_text("changed")
        def script(name):
            ran.append(name)
            if kind == "ninja" and name == "build-chromium-baseline.py":
                raise OSError("ninja failed")
        def commit():
            if kind == "commit":
                self.file.write_text("two")
            return "c" * 40
        old = snapshot(self.root)[self.legacy]
        with self.using(self.root) as writes:
            first = self.build()
            prior = self.receipt.read_bytes()
            with self.assertRaises((KeyboardInterrupt, OSError, ValueError)):
                self.build(smoke, script, commit=commit)
            self.assertEqual(self.receipt.read_bytes(), prior)
            self.assertEqual(writes.count(self.receipt), 1)
            self.assertNotEqual(json.loads(self.generation.read_bytes())["generation"], first["generation"])
            with self.assertRaisesRegex(ValueError, "generation"):
                receipts.verify(self.tree)
            self.assertEqual("smoke" in ran, kind != "ninja")
        self.assertEqual(snapshot(self.root)[self.legacy], old)

    def test_strict_receipt_and_recomputed_output(self):
        import chromium_receipt as receipts
        with self.using(self.root):
            row = self.build()
            bad = [b"{", b"{}", self.legacy.read_bytes(), b'{"bundle":0,' + receipts.encode(row)[1:]]
            for key, value in (("schemaVersion", True), ("generation", "0" * 32), ("preparationKey", "0" * 64),
                               ("commit", "short"), ("external", 1), ("engineKey", "0" * 64),
                               ("architecture", "x64"), ("argsSHA256", "0" * 64),
                               ("recipe", dict(row["recipe"], schemaVersion=True)),
                               ("recipe", dict(row["recipe"], pgoSHA256="d" * 64)),
                               ("bundle", dict(row["bundle"], bytes=True)),
                               ("bundle", dict(row["bundle"], sha256="d" * 64))):
                bad.append(receipts.encode({**row, key: value}))
            for index, data in enumerate(bad):
                with self.subTest(index=index):
                    self.receipt.write_text(data.decode())
                    before = self.tree.evidence(), snapshot(self.bundle)
                    with self.assertRaises(ValueError):
                        receipts.verify(self.tree)
                    self.assertEqual((self.tree.evidence(), snapshot(self.bundle)), before)
            self.receipt.write_text(receipts.encode(row).decode())
            self.assertEqual(receipts.verify(self.tree), row)
            self.file.write_text("two")
            with self.assertRaisesRegex(ValueError, "output"):
                receipts.verify(self.tree)

    def test_invalid_or_linked_evidence_stops_before_host(self):
        for name in ("build-receipt.json", "build-generation.json"):
            for kind in ("malformed", "linked", "pending", "reverse"):
                with self.subTest(name=name, kind=kind):
                    other = ReceiptTests()
                    other.setUp()
                    try:
                        path = other.tree.directory / name
                        if kind == "malformed":
                            path.write_text("{}")
                        elif kind == "pending":
                            path.with_suffix(".json.tmp").touch()
                        elif kind == "linked":
                            path.symlink_to(other.legacy)
                        else:
                            peer = other.tree.directory.parent / ("a" * 20)
                            peer.mkdir()
                            (peer / "src").symlink_to(path)
                        before = snapshot(other.root)
                        with patch.object(other.tree, "apply_host", side_effect=AssertionError("host")), \
                                patch.object(Path, "replace", side_effect=AssertionError("replace")), \
                                other.assertRaises((ValueError, OSError)):
                            other.build()
                        self.assertEqual(snapshot(other.root), before)
                    finally:
                        other.doCleanups()

    def test_only_current_incomplete_generation_can_start_a_managed_child(self):
        import chromium_receipt as receipts
        real_run = fork.run
        with self.using(self.root):
            def on_script(name):
                if name != "build-chromium-baseline.py":
                    return
                def launch(command, **kwargs):
                    fd, reader = kwargs["pass_fds"]
                    self.assertEqual(int(command[command.index("--workspace-lock-fd") + 1]), fd)
                    self.assertEqual(int(command[command.index("--operation-fd") + 1]), reader)
                    args = configuration.configure.argparse.Namespace(
                        source=self.source, workspace_lock_fd=os.dup(fd), operation_fd=os.dup(reader),
                        build_generation=command[command.index("--build-generation") + 1])
                    self.addCleanup(os.close, args.workspace_lock_fd)
                    self.addCleanup(os.close, args.operation_fd)
                    self.child_check = fork.mutation_guard(args, self.repo, name)
                    self.child_check()
                    self.ticket = self.tree.attempt.ticket
                    return fork.subprocess.CompletedProcess(command, 0)
                with patch.object(fork, "run", real_run), patch.object(fork.subprocess, "run", side_effect=launch) as run:
                    fork.Workspace.script(self.tree, name, "--source", self.source)
                    run.assert_called_once()
                with self.assertRaisesRegex(ValueError, "Expired operation"):
                    self.child_check()
                with fork._handoff(name, self.ticket) as reader:
                    child = fork.child_workspace(self.source, self.repo, self.tree.writer(), reader, name)
                    with self.assertRaisesRegex(ValueError, "generation"):
                        receipts.Attempt(child, "f" * 32)
            row = self.build(script=on_script)
            name = "build-chromium-baseline.py"
            with fork._handoff(name, self.ticket) as reader:
                child = fork.child_workspace(self.source, self.repo, self.tree.writer(), reader, name)
                with self.assertRaisesRegex(ValueError, "completed"):
                    receipts.Attempt(child, row["generation"])
            self.assertEqual(receipts.verify(self.tree), row)

    def test_live_evidence_stage_claimed_by_current_overlay_stops_before_replace(self):
        overlay = self.source / "example.cc"
        stage = self.generation.with_suffix(".json.tmp")
        original = snapshot(self.root)
        linked = {}
        def late_link(fd):
            self.assertEqual(os.fstat(fd).st_ino, stage.stat().st_ino)
            overlay.symlink_to(stage)
            linked.update(snapshot(self.root))
        with patch.object(os, "fsync", side_effect=late_link), \
                patch.object(self.tree, "apply_host", side_effect=AssertionError("host")), \
                patch.object(Path, "replace", side_effect=AssertionError("replace")), \
                self.assertRaisesRegex(ValueError, "Managed alias"):
            self.build()
        after = snapshot(self.root)
        self.assertEqual(set(after) - set(original), {overlay, stage})
        self.assertEqual(after, linked)
        for p in original:
            self.assertEqual(after[p][:3] + after[p][4:], original[p][:3] + original[p][4:])

    def test_repeated_generation_cannot_reauthorize_old_output(self):
        with self.using(self.root) as writes, patch.object(os, "urandom", return_value=b"x" * 32):
            self.build()
            before = self.tree.evidence()
            with patch.object(self.tree, "apply_host", side_effect=AssertionError("host")), \
                    self.assertRaisesRegex(ValueError, "Repeated"):
                self.build()
            self.assertEqual(before, self.tree.evidence())
            self.assertEqual(writes.count(self.generation), 1)

    def test_generation_change_stops_next_mutation(self):
        with self.using(self.root) as writes:
            def change(name):
                if name == "apply-chromium-host.py":
                    self.generation.write_text("{}")
                if name == "build-chromium-baseline.py":
                    self.fail("Ninja reached")
            with self.assertRaisesRegex(ValueError, "generation"):
                self.build(script=change)
            self.assertEqual(writes, [self.generation])

    def test_wrong_lock_stops_before_invalidation(self):
        before = snapshot(self.root)
        with self.legacy.open("rb") as other, \
                patch.dict(fork._held_locks, {self.tree.root: other.fileno()}), \
                patch.object(self.tree, "apply_host", side_effect=AssertionError("host")), \
                self.assertRaisesRegex(ValueError, "lock changed"):
            self.build()
        self.assertEqual(snapshot(self.root), before)

    def test_late_resource_change_blocks_receipt_replacement(self):
        import chromium_receipt as receipts
        def during_stage(fd):
            if self.receipt.with_suffix(".json.tmp").is_file():
                self.file.write_text("two")
        with self.using(self.root) as writes, patch.object(os, "fsync", side_effect=during_stage):
            with self.assertRaisesRegex(ValueError, "Bundle changed"):
                self.build()
            self.assertNotIn(self.receipt, writes)
            with self.assertRaisesRegex(ValueError, "interrupted"):
                receipts.verify(self.tree)

    def test_valid_other_preparation_and_legacy_records_survive(self):
        import chromium_receipt as receipts
        previous = self.tree
        script = self.repo / "Scripts/control-plane/prepare-chromium.py"
        with self.using(self.root):
            row = self.build()
            self.assertEqual(receipts.verify(previous), row)
            prior = previous.evidence()
            script.write_text("new preparation revision")
            self.tree = fork.Workspace(previous.root, self.repo)
            self.tree.bind_lock(self.lock)
            self.assertNotEqual(self.tree.key, previous.key)
            self.source = self.tree.source
            self.output = self.source / fork.BUILD_DIRECTORY
            self.generation = self.tree.directory / "build-generation.json"
            self.receipt = self.tree.directory / "build-receipt.json"
            self.prepared()
            binary = self.output / "Chromium.app/Contents/MacOS/Chromium"
            binary.parent.mkdir(parents=True)
            binary.write_text("second")
            binary.chmod(0o755)
            (binary.parent.parent / "Info.plist").write_text("second")
            self.build()
            self.assertNotEqual(receipts.verify(self.tree)["generation"], row["generation"])
            script.write_text("")
            self.assertEqual(previous.evidence(), prior)
            self.assertEqual(receipts.verify(previous), row)

    def test_missing_evidence_is_never_inferred_from_legacy_or_bundle(self):
        import chromium_receipt as receipts
        before = snapshot(self.root)
        with self.assertRaisesRegex(ValueError, "generation"):
            receipts.verify(self.tree)
        self.assertEqual(snapshot(self.root), before)

    def test_lost_authorization_before_gn_or_ninja(self):
        for decision in (True, False):
            with self.subTest(regenerate=decision):
                other = ReceiptTests()
                other.setUp()
                try:
                    def change(*args):
                        other.generation.write_text("lost")
                        return decision
                    with other.using(other.root) as writes, patch.object(other.tree, "apply_host"), \
                            patch.object(fork, "run", side_effect=AssertionError("GN")), \
                            patch.object(fork, "download_profile"), \
                            patch.object(other.tree, "script", side_effect=lambda name, *a: self.assertEqual(
                                name, "prepare-chromium.py")), \
                            patch.object(fork, "performance_configuration_matches", side_effect=change), \
                            self.assertRaisesRegex(ValueError, "generation"):
                        other.tree.build(self.cfg.sdk, "unused", 1, 1)
                    self.assertEqual(writes, [other.generation])
                finally:
                    other.doCleanups()

    def test_reverse_claims_from_copied_headers_and_patch_inputs(self):
        for kind in ("header", "current", "recorded"):
            with self.subTest(kind=kind):
                other = ReceiptTests()
                other.setUp()
                try:
                    destination = "chrome/browser/ui/crest/crest_engine_contract.h" if kind == "header" else "patch.cc"
                    if kind == "current":
                        (other.cfg.path.parent / "host-inputs.json").write_text('{"patch.cc":{}}')
                    elif kind == "recorded":
                        (other.tree.directory / "host.json").write_text('{"inputs":{"patch.cc":{}}}')
                    link = other.source / destination
                    link.parent.mkdir(parents=True, exist_ok=True)
                    other.generation.write_text("{}")
                    link.symlink_to(other.generation)
                    before = snapshot(other.root)
                    with patch.object(Path, "replace", side_effect=AssertionError("replace")), \
                            self.assertRaisesRegex(ValueError, "Managed alias"):
                        other.tree.evidence()
                    self.assertEqual(snapshot(other.root), before)
                finally:
                    other.doCleanups()

    def test_verification_rechecks_the_complete_observation(self):
        import chromium_receipt as receipts
        with self.using(self.root):
            row = self.build()
            original = receipts.manifest
            for path in (self.output / "args.gn", self.file, self.generation,
                         self.repo / "Scripts/control-plane/configure-chromium.py"):
                with self.subTest(path=path):
                    self.assertEqual(receipts.verify(self.tree), row)
                    old = path.read_text()
                    def drift(*args, **kwargs):
                        digest = original(*args, **kwargs)
                        path.write_text("X" + old[1:])
                        return digest
                    try:
                        with patch.object(receipts, "manifest", side_effect=drift) as hashed, \
                                self.assertRaisesRegex(ValueError, "changed"):
                            receipts.verify(self.tree)
                    finally:
                        path.write_text(old)
                    hashed.assert_called_once()
            self.assertEqual(receipts.verify(self.tree), row)

    def test_evidence_destination_changes_during_final_validation(self):
        import chromium_receipt as receipts
        for name in receipts.NAMES:
            other = ReceiptTests()
            other.setUp()
            try:
                with self.subTest(name=name), other.using(other.root):
                    other.build()
                    before = other.tree.evidence()
                    path = other.tree.directory / name
                    staged = path.with_suffix(".json.tmp")
                    changed = before[name][1].decode().rstrip() + "  \n"
                    def late_change():
                        self.assertEqual(staged.read_bytes(), before[name][1])
                        path.write_text(changed)
                    with patch.object(Path, "replace", side_effect=AssertionError("replace")) as replace, \
                            self.assertRaisesRegex(ValueError, "evidence changed"):
                        other.tree.write_evidence(name, before[name][1], before, late_change)
                    replace.assert_not_called()
                    self.assertEqual(path.read_text(), changed)
                    self.assertEqual(staged.read_bytes(), before[name][1])
            finally:
                other.doCleanups()

    def test_identity_change_during_final_stamp_walk_is_rejected(self):
        receipts = fork.receipts
        with self.using(self.root):
            first = self.build()
            original = receipts._unchanged
            for path in (self.generation, self.repo / "Scripts/control-plane/configure-chromium.py"):
                old = path.read_text()
                def drift(stamps):
                    original(stamps)
                    if self.output / "args.gn" in stamps:
                        path.write_text(old + " ")
                try:
                    with self.subTest(path=path), patch.object(receipts, "_unchanged", side_effect=drift), \
                            self.assertRaisesRegex(ValueError, "changed"):
                        receipts.verify(self.tree)
                finally:
                    path.write_text(old)
                self.assertEqual(receipts.verify(self.tree), first)

    def test_same_byte_destination_swap_during_key_check_blocks_generation(self):
        receipts = fork.receipts
        with self.using(self.root) as writes:
            self.build()
            before = self.tree.evidence()
            stage = self.generation.with_suffix(".json.tmp")
            shadow = self.root / "replacement"
            shadow.write_text(self.generation.read_text())
            self.assertNotEqual(fork._owned(shadow), fork._owned(self.generation))
            original, key = Path.lstat, fork.chromium_engine.engine_key
            changed = False
            def check(repo):
                nonlocal changed
                result = key(repo)
                if fork._owned(stage):
                    changed = True
                return result
            def identity(path):
                return original(shadow if changed and path == self.generation else path)
            with patch.object(Path, "lstat", identity), patch.object(fork.chromium_engine, "engine_key", check), \
                    patch.object(Path, "replace", side_effect=AssertionError("replace")), \
                    self.assertRaisesRegex(ValueError, "evidence changed"):
                receipts.Attempt(self.tree)
            self.assertTrue(changed)
            self.assertTrue(fork._owned(stage))
            self.assertEqual(writes, [self.generation, self.tree.directory / "host.json", self.receipt])
            for name, (identity, data) in before.items():
                path = self.tree.directory / name
                self.assertEqual((fork._owned(path), path.read_bytes()), (identity, data))

    def test_identity_swap_inside_evidence_peer_scan_is_rejected(self):
        with self.using(self.root):
            self.build()
            shadow = self.root / "shadow"
            shadow.write_text(self.receipt.read_text())
            original, scan = Path.lstat, self.tree._check_peers
            swapped = False
            def drift(*args, **kwargs):
                nonlocal swapped
                scan(*args, **kwargs)
                if kwargs.get("include_current"):
                    swapped = True
            def identity(path):
                return original(shadow if swapped and path == self.receipt else path)
            with patch.object(Path, "lstat", identity), patch.object(self.tree, "_check_peers", drift), \
                    self.assertRaisesRegex(ValueError, "evidence changed"):
                self.tree.evidence()
            self.assertTrue(swapped)

    def test_managed_gn_restore_keeps_only_the_workspace_lock(self):
        args = self.output / "args.gn"
        previous = args.read_bytes()
        name = "configure-chromium.py"
        write = Path.write_bytes
        def restore(path, data):
            self.assertEqual((path, data), (args, previous))
            return write(path, data)
        with self.using(self.root):
            attempt = fork.receipts.Attempt(self.tree)
            fd = self.tree.writer()
            with fork._handoff(name, attempt.ticket) as reader:
                command = [name, "--source", str(self.source), "--configuration", "development",
                           "--workspace-lock-fd", str(fd), "--operation-fd", str(reader),
                           "--build-generation", attempt.active["generation"]]
                failure = fork.subprocess.CalledProcessError(1, "mock GN")
                with patch.object(sys, "argv", command), patch.object(configuration.configure, "REPO", self.repo), \
                        patch.object(Path, "write_bytes", restore), \
                        patch.object(fork.subprocess, "run", side_effect=[failure, None]) as run, \
                        self.assertRaises(fork.subprocess.CalledProcessError):
                    configuration.configure.main()
                self.assertEqual([c.kwargs["pass_fds"] for c in run.call_args_list], [(fd,), (fd,)])
                self.assertEqual(args.read_bytes(), previous)

    def test_reverse_patch_rechecks_generation_after_reading_inputs(self):
        target = self.source / "prior.cc"
        target.write_text("after")
        record = {"inputs": {"prior.cc": {"before": "0" * 64, "after": fork.sha256(target)}},
                  "patch": "--- a/prior.cc\n+++ b/prior.cc\n"}
        (self.tree.directory / "host.json").write_text(json.dumps(record))
        with self.using(self.root):
            self.tree.attempt = fork.receipts.Attempt(self.tree)
            with patch.object(fork, "run", return_value=""), \
                    patch.object(fork.subprocess, "run", side_effect=RuntimeError("patch boundary")) as reverse:
                with self.assertRaisesRegex(RuntimeError, "patch boundary"):
                    self.tree.apply_host()
                self.assertEqual(reverse.call_args.kwargs["pass_fds"], (self.tree.writer(),))
                reverse.reset_mock()
                reverse.side_effect = AssertionError("unexpected reverse patch")
                def change(text):
                    self.generation.write_text("{}")
                    return text
                with patch.object(fork.chromium_engine, "reversed_patch", side_effect=change), \
                        self.assertRaisesRegex(ValueError, "generation"):
                    self.tree.apply_host()
                reverse.assert_not_called()
                self.assertEqual(target.read_text(), "after")

    def test_retained_attempt_expires_even_before_workspace_unlock(self):
        saved = []
        def interrupt(name):
            if name == "build-chromium-baseline.py":
                saved.append(self.tree.attempt)
                raise KeyboardInterrupt
        with self.using(self.root) as writes:
            with self.assertRaises(KeyboardInterrupt):
                self.build(script=interrupt)
            with self.assertRaisesRegex(ValueError, "Expired"):
                saved[0].check()
            self.assertEqual(writes, [self.generation, self.tree.directory / "host.json"])

    def test_arguments_changed_by_ninja_stop_before_smoke(self):
        args = self.output / "args.gn"
        def drift(name):
            if name == "build-chromium-baseline.py":
                args.write_text(args.read_text() + "\n# changed\n")
        with self.using(self.root) as writes, self.assertRaisesRegex(ValueError, "during compilation"):
            self.build(script=drift, smoke=lambda *args: self.fail("smoke"))
        self.assertEqual(writes.count(self.generation), 1)
        self.assertNotIn(self.receipt, writes)

    def test_unlocked_and_competing_descriptions_stop_a_live_attempt(self):
        import fcntl
        with self.using(self.root):
            self.tree.attempt = fork.receipts.Attempt(self.tree)
            self.tree.require_write()
            fd = self.tree.writer()
            fcntl.flock(fd, fcntl.LOCK_UN)
            with (self.tree.root / ".crest-build.lock").open("rb") as rival:
                fcntl.flock(rival, fcntl.LOCK_EX | fcntl.LOCK_NB)
                with self.assertRaisesRegex(ValueError, "lock"):
                    self.tree.require_write()

    def test_unlocked_descriptor_is_never_reacquired(self):
        import fcntl
        with self.using(self.root):
            self.tree.attempt = fork.receipts.Attempt(self.tree)
            self.tree.require_write()
            fcntl.flock(self.tree.writer(), fcntl.LOCK_UN)
            with self.assertRaisesRegex(ValueError, "lock"):
                self.tree.require_write()
            with (self.tree.root / ".crest-build.lock").open("rb") as rival:
                fcntl.flock(rival, fcntl.LOCK_EX | fcntl.LOCK_NB)


class DownloadTests(Fixture):
    def test_existing_partials_stop_before_lookup_or_cleanup(self):
        version = "157.0.8103.81"
        inputs = self.cfg.flat()["performanceInputs"]
        for folder, name, invoke in (
            ("profiles", inputs["pgoProfile"], lambda: fork.download_profile(self.tree.root, inputs)),
            ("downloads", fork.ARCHIVE.format(version=version).split("/")[-1],
             lambda: fork.candidate_lock(self.repo, self.tree.root, version)),
        ):
            partial = self.tree.root / folder / (name + ".partial")
            partial.parent.mkdir(parents=True)
            partial.write_bytes(b"unfinished")
            before = snapshot(self.root)
            with self.subTest(folder=folder), \
                    patch.object(fork.urllib.request, "urlopen", side_effect=AssertionError("lookup")), \
                    patch.object(Path, "mkdir", side_effect=AssertionError("mkdir")), \
                    patch.object(Path, "unlink", side_effect=AssertionError("unlink")), \
                    patch.object(Path, "replace", side_effect=AssertionError("replace")), \
                    self.assertRaisesRegex(ValueError, "interrupted"):
                invoke()
            self.assertEqual(snapshot(self.root), before)

    def test_exclusive_download_and_interruption(self):
        import hashlib
        destination = self.root / "profile"
        partial = self.root / "profile.partial"
        data = b"synthetic"
        checksum = hashlib.sha256(data).hexdigest()
        def race(*args, **kwargs):
            partial.write_bytes(b"interrupted")
            return io.BytesIO(data)
        with patch.object(Path, "unlink", side_effect=AssertionError("unlink")), \
                patch.object(Path, "replace", side_effect=AssertionError("replace")), \
                patch.object(fork.urllib.request, "urlopen", side_effect=race), \
                self.assertRaises(FileExistsError):
            fork.download("fixture", destination, checksum, lambda: None)
        self.assertEqual(partial.read_bytes(), b"interrupted")
        for mode in ("ok", "stop", "bad"):
            target = self.root / mode
            stage = self.root / (mode + ".partial")
            def check():
                if mode == "stop" and stage.exists():
                    raise KeyboardInterrupt
            with patch.object(Path, "unlink", side_effect=AssertionError("unlink")), \
                    patch.object(Path, "replace", autospec=True) as replace, \
                    patch.object(fork.urllib.request, "urlopen", return_value=io.BytesIO(data)):
                if mode == "ok":
                    fork.download("fixture", target, checksum, check)
                    replace.assert_called_once_with(stage, target)
                else:
                    with self.assertRaises(KeyboardInterrupt if mode == "stop" else ValueError):
                        fork.download("fixture", target, "0" * 64 if mode == "bad" else checksum, check)
                    replace.assert_not_called()
                self.assertEqual(stage.read_bytes(), data)


class LifetimeTests(Fixture):
    def test_retained_descriptor_excludes_a_new_owner_and_old_attempt_expires(self):
        import test_chromium_fork
        self.prepared()
        with test_chromium_fork.simulated_replacements(self.root):
            with fork.exclusive_workspace(self.tree.root):
                attempt = fork.receipts.Attempt(self.tree)
                attempt.check()
                fd = os.dup(self.tree.writer())
            try:
                with self.assertRaisesRegex(ValueError, "Another Chromium"):
                    with fork.exclusive_workspace(self.tree.root):
                        self.fail("inherited descriptor lost its lock")
            finally:
                os.close(fd)
            with fork.exclusive_workspace(self.tree.root):
                fresh = fork.Workspace(self.tree.root, self.repo)
                with self.assertRaisesRegex(ValueError, "operation"):
                    attempt.check()
                with self.assertRaisesRegex(ValueError, "operation"):
                    fork.receipts.Attempt(fresh, attempt.active["generation"])
                self.assertNotEqual(fork.receipts.Attempt(fresh).active, attempt.active)

    def test_managed_preparation_cannot_outlive_launch(self):
        self.tree.directory.mkdir(parents=True)
        name = "prepare-chromium.py"
        with fork.exclusive_workspace(self.tree.root), patch.object(prepare, "REPO", self.repo), \
                patch.object(prepare, "ENGINE", self.cfg.path.parent):
            with fork._handoff(name, b"") as reader:
                args = prepare.argparse.Namespace(source=self.source, downloads=self.tree.downloads,
                                                  workspace_lock_fd=self.tree.writer(), operation_fd=os.dup(reader))
                self.addCleanup(os.close, args.operation_fd)
                guard = prepare.Preparation(args, self.tree.lock)
                with patch.object(prepare.subprocess, "run") as start:
                    prepare.run(["synthetic"], self.source, guard)
                    self.assertEqual(start.call_args.kwargs["pass_fds"], (args.workspace_lock_fd,))
            before = snapshot(self.root)
            with patch.object(Path, "mkdir", side_effect=AssertionError("mkdir")), \
                    self.assertRaisesRegex(ValueError, "Expired operation"):
                guard.start()
            self.assertEqual(snapshot(self.root), before)

    def test_fresh_lock_cannot_join_a_stored_generation(self):
        import test_chromium_fork
        self.prepared()
        name = "configure-chromium.py"
        with test_chromium_fork.simulated_replacements(self.root) as writes:
            with fork.exclusive_workspace(self.tree.root):
                saved = fork.receipts.Attempt(self.tree).active["generation"]
            with fork.exclusive_workspace(self.tree.root):
                fresh = fork.Workspace(self.tree.root, self.repo)
                before = fresh.evidence()
                args = prepare.argparse.Namespace(source=self.source, workspace_lock_fd=fresh.writer(),
                                                  operation_fd=None, build_generation=saved)
                with self.assertRaisesRegex(ValueError, "operation"):
                    fork.mutation_guard(args, self.repo, name)
                with fork._handoff(name, os.urandom(32)) as reader:
                    args.operation_fd = reader
                    with self.assertRaisesRegex(ValueError, "operation for generation"):
                        fork.mutation_guard(args, self.repo, name)
                with fork._handoff("apply-chromium-host.py", os.urandom(32)) as reader:
                    args.operation_fd = reader
                    with self.assertRaisesRegex(ValueError, "Wrong operation"):
                        fork.mutation_guard(args, self.repo, name)
                self.assertEqual(fresh.evidence(), before)
                self.assertEqual(writes, [self.tree.directory / fork.receipts.GENERATION])

    def wrapper_fixture(self):
        self.prepared()
        (self.output / "args.gn").write_text("# synthetic\n")
        (self.source / "chrome/build").mkdir()
        (self.source / "chrome/build/mac-arm.pgo.txt").write_text(self.cfg.profile.name + "\n")
        builtin = self.source / "v8/tools/builtins-pgo/profiles/x64.profile"
        builtin.parent.mkdir(parents=True)
        builtin.touch()
        profiles = self.tree.root / "profiles"
        profiles.mkdir()
        (profiles / self.cfg.profile.name).write_bytes(self.cfg.profile.read_bytes())
        binary = self.bundle / "Contents/MacOS/Chromium"
        binary.parent.mkdir(parents=True)
        binary.write_text("synthetic")
        binary.chmod(0o755)
        (binary.parent.parent / "Info.plist").write_text("fixture")
        (self.source / "example.cc").touch()
        headers = self.source / "chrome/browser/ui/crest"
        headers.mkdir(parents=True)
        host = configuration.script("apply-chromium-host")
        for header in ("CrestChromiumHost.h", "crest_content_filter.h", *host.ENGINE_CONTRACT):
            (headers / header).touch()
        return host

    def test_real_wrapper_arguments_and_direct_tool_lock_forwarding(self):
        import test_chromium_fork
        from unittest.mock import Mock
        host = self.wrapper_fixture()
        baseline = configuration.script("build-chromium-baseline")
        targets = {"prepare-chromium.py": prepare, "apply-chromium-host.py": host,
                   "configure-chromium.py": configuration.configure, "build-chromium-baseline.py": baseline}
        events = []
        def check_tool(name, kwargs):
            self.assertEqual(len(kwargs["pass_fds"]), 1)
            fd, = kwargs["pass_fds"]
            expected = (int(sys.argv[sys.argv.index("--workspace-lock-fd") + 1])
                        if "--workspace-lock-fd" in sys.argv else self.tree.writer())
            self.assertEqual(fd, expected)
            events.append(name)
        def intercept(command, **kwargs):
            result = fork.subprocess.CompletedProcess(command, 0, "")
            if command[0] == "ps":
                return result
            if command[0] == str(self.output / "gn"):
                check_tool("GN", kwargs)
                return result
            self.assertEqual(command[0], sys.executable)
            argv = command[1:]
            name = Path(argv[0]).name
            module = targets[name]
            with contextlib.ExitStack() as stack:
                if "--verify-only" in argv:
                    self.assertFalse(kwargs["pass_fds"])
                else:
                    self.assertEqual(len(kwargs["pass_fds"]), 2)
                    for flag, fd in zip(("--workspace-lock-fd", "--operation-fd"), kwargs["pass_fds"]):
                        i = argv.index(flag) + 1
                        self.assertEqual(int(argv[i]), fd)
                        duplicate = os.dup(fd)
                        stack.callback(os.close, duplicate)
                        argv[i] = str(duplicate)
                stack.enter_context(patch.object(sys, "argv", argv))
                stack.enter_context(patch.object(module, "REPO", self.repo, create=True))
                stack.enter_context(patch.object(module, "__file__", str(self.repo / "Scripts/control-plane" / name)))
                stack.enter_context(patch.object(module, "ENGINE", self.cfg.path.parent, create=True))
                stack.enter_context(contextlib.redirect_stdout(io.StringIO()))
                events.append(name)
                self.assertIn(module.main(), (0, None))
            return result
        def ninja(command, **kwargs):
            self.assertEqual(command[-1], "chrome")
            check_tool("Ninja", kwargs)
            return Mock(poll=Mock(return_value=0), returncode=0)
        with test_chromium_fork.simulated_replacements(self.root), fork.exclusive_workspace(self.tree.root), \
                patch.object(self.tree, "current_commit", return_value="c" * 40), \
                patch.object(fork, "smoke_engine") as smoke, patch.object(fork.subprocess, "run", side_effect=intercept), \
                patch.object(fork.subprocess, "Popen", side_effect=ninja), patch.object(baseline.signal, "signal"), \
                patch.object(fork.subprocess, "check_output", return_value=""), \
                patch.object(fork.shutil, "disk_usage", return_value=Mock(free=100 * 1024**3)), \
                patch.object(fork.shutil, "copy", side_effect=AssertionError("copy")), \
                patch.object(fork.urllib.request, "urlopen", side_effect=AssertionError("urlopen")):
            for configure in (True, False):
                row = self.tree.build(self.cfg.sdk, "unused", 1, 1)
                self.assertEqual(fork.receipts.verify(self.tree), row)
                self.assertTrue(fork.performance_configuration_matches(self.source, self.tree.lock, self.cfg.sdk))
                self.assertEqual(events, ["prepare-chromium.py", "apply-chromium-host.py"]
                                 + (["configure-chromium.py"] if configure else [])
                                 + ["GN", "build-chromium-baseline.py", "Ninja"])
                events.clear()
            self.assertEqual(smoke.call_count, 2)
