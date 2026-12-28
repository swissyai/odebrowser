"""Protect upstream selection, persistent build ownership, and publication gates."""
import contextlib
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import sys
import subprocess
import tempfile
import unittest
from unittest import mock

SCRIPTS = Path(__file__).resolve().parents[1] / "control-plane"
sys.path.insert(0, str(SCRIPTS))
import chromium_fork as fork
from chromium_fork import (BUILD_DIRECTORY, REPO, Workspace, exclusive_workspace,
                           ninja_is_building, preparation_key, prepare_update, refresh_host_inputs, restore_host_base,
                           select_update, sha256, validate_workspace)
from chromium_artifact import release_ready
from chromium_engine import asset_name, host_patch

spec = importlib.util.spec_from_file_location("publish_chromium_update", SCRIPTS / "publish-chromium-update.py")
publication = importlib.util.module_from_spec(spec)
spec.loader.exec_module(publication)

spec = importlib.util.spec_from_file_location("managed_cli", SCRIPTS / "chromium-fork.py")
cli = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cli)


class UpstreamSelectionTests(unittest.TestCase):
    def test_patch_releases_stay_eligible_after_the_next_milestone_ships(self):
        releases = ["157.0.8103.26", "156.0.8078.80", "156.0.8078.47", "unrecognized"]
        result = select_update("156.0.8078.47", releases)
        self.assertEqual(result["candidate"], "156.0.8078.80")
        self.assertEqual(result["latest"], "157.0.8103.26")
        self.assertTrue(result["majorReviewRequired"])
        self.assertEqual(select_update("156.0.8078.47", releases, True)["candidate"], "157.0.8103.26")

    def test_updates_advance_but_downgrades_and_equal_versions_do_not(self):
        releases = ["156.0.8078.80", "156.0.8078.79"]
        self.assertEqual(select_update("156.0.8078.79", releases)["candidate"], "156.0.8078.80")
        self.assertIsNone(select_update("156.0.8078.80", releases)["candidate"])


@contextlib.contextmanager
def simulated_replacements(root):
    """Model atomic replacement with distinct fixture inodes. Never rename or delete a file."""
    paths, writes = {}, []
    original_open, original_stat = Path.open, Path.stat

    def replace(source, destination):
        assert source.is_relative_to(root) and source == destination.with_suffix(".json.tmp")
        paths[destination] = paths.get(source, source)
        writes.append(destination)
        paths[source] = root / f"unused-stage-{len(writes)}"

    def redirected_open(path, *args, **kwargs):
        return original_open(paths.get(path, path), *args, **kwargs)

    def redirected_stat(path, *args, **kwargs):
        return original_stat(paths.get(path, path), *args, **kwargs)

    with mock.patch.object(Path, "replace", replace), mock.patch.object(Path, "open", redirected_open), \
            mock.patch.object(Path, "lstat", lambda p: os.lstat(paths.get(p, p))), \
            mock.patch.object(Path, "stat", redirected_stat), \
            mock.patch.object(Path, "rename", side_effect=AssertionError("rename")), \
            mock.patch.object(Path, "unlink", side_effect=AssertionError("unlink")), \
            mock.patch.object(Path, "write_bytes", side_effect=AssertionError("unconditional rollback")):
        yield writes


class OwnershipTests(unittest.TestCase):
    def fixture(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.base = Path(temporary.name).resolve()
        self.repo = self.base / "repo"
        self.host = self.repo / fork.ENGINE
        self.host.mkdir(parents=True)
        scripts = self.repo / "Scripts/control-plane"
        scripts.mkdir(parents=True)
        (scripts / "prepare-chromium.py").touch()
        (scripts / "chromium_lock.py").touch()
        self.lock = {"schemaVersion": 2, "chromium": {"sourceArchive": "fixture.tar.xz", "version": "1"},
                     "dependencies": [], "cipd": {}, "crestPatches": {}}
        (self.host / "source.lock.json").write_text(json.dumps(self.lock))
        (self.host / "host-inputs.json").write_text("{}")
        (self.host / "fork.json").write_text("{}")
        self.tree = Workspace(self.base / "workspace", self.repo)
        self.peer = self.tree.directory.parent / ("a" * 20)
        self.external = self.base / "external/src"
        return self.tree

    def seed(self, source):
        output = source / BUILD_DIRECTORY
        output.mkdir(parents=True)
        (output / "gn").write_text("fixture")
        (output / "args.gn").write_text("previous")
        return output

    def prepared(self):
        output = self.seed(self.tree.source)
        (self.tree.directory / "prepared.json").write_text(json.dumps({"preparationKey": self.tree.key}))
        return output

    def snapshot(self):
        def identity(p):
            info = p.lstat()
            return (info.st_dev, info.st_ino, info.st_mode, info.st_nlink,
                    os.readlink(p) if p.is_symlink() else p.read_bytes() if p.is_file() else None)
        return {p: identity(p) for p in self.base.rglob("*")}

    def reject(self, operation, *, allow_checks=False, message=None):
        before = self.snapshot()
        with contextlib.ExitStack() as stack:
            forbidden = ["pathlib.Path." + name for name in
                         ("mkdir", "rename", "replace", "unlink", "rmdir", "symlink_to", "write_text", "write_bytes")]
            forbidden += ["shutil.rmtree", "shutil.move", "subprocess.run", "subprocess.Popen",
                          "chromium_fork.write_json", "chromium_fork.urllib.request.urlopen"]
            if not allow_checks:
                forbidden += ["chromium_fork.run", "chromium_fork.Workspace.script"]
                stack.enter_context(mock.patch.object(cli, "run", side_effect=AssertionError("ps")))
            guards = [stack.enter_context(mock.patch(target, side_effect=AssertionError(target))) for target in forbidden]
            guards.append(stack.enter_context(mock.patch.object(cli, "write_json", side_effect=AssertionError("write"))))
            with self.assertRaisesRegex((ValueError, OSError), message or "."):
                operation()
            for guard in guards:
                guard.assert_not_called()
        self.assertEqual(before, self.snapshot())

    def _setup_alias_case(self, tree, name, reverse):
        owner, alias = (tree.directory, self.peer) if reverse else (self.peer, tree.directory)
        self.seed(owner / "src")
        owner_key = tree.key if reverse else "a" * 64
        (owner / "prepared.json").write_text(json.dumps({"preparationKey": owner_key}))
        target_name = "src" if name == "src.partial" else ("host.json" if name.endswith(".tmp") else name)
        target = owner / target_name
        if not target.exists():
            (target.mkdir if name.endswith(("Chromium.app", "partial")) else target.touch)()
        link = alias / name
        link.parent.mkdir(parents=True, exist_ok=True)
        if name and name != "prepared.json":
            alias_key = "a" * 64 if reverse else tree.key
            (alias / "prepared.json").write_text(json.dumps({"preparationKey": alias_key}))
        if name and name not in ("src", "src/out", "src/out/CrestBaseline"):
            output = alias / "src" / BUILD_DIRECTORY
            output.mkdir(parents=True, exist_ok=True)
            for leaf in ("gn", "args.gn"):
                if output / leaf != link:
                    (output / leaf).touch()
        link.symlink_to(target)

    def test_source_and_output_aliases_in_both_directions(self):
        names = ("", "src", "src/out", "src/out/CrestBaseline", "src/out/CrestBaseline/args.gn",
                 "src/out/CrestBaseline/Chromium.app", "src/out/CrestBaseline/gn", "src/out/CrestBaseline/build.ninja",
                 "src/out/CrestBaseline/.ninja_log", "host.json", "prepared.json", "prepared.json.tmp", "src.partial")
        for name in names:
            for reverse in (False, True):
                with self.subTest(name=name, reverse=reverse):
                    tree = self.fixture()
                    self._setup_alias_case(tree, name, reverse)
                    self.reject(tree.prepare, message="Managed alias" if reverse else "unaliased|incomplete preparation")

    def _adoption_source_path(self, tree, kind):
        by_kind = {
            "peer": self.peer / "src",
            "compatibility": self.peer / "src",
            "parent alias": self.peer / "src",
            "self": tree.source,
            "other root": self.base / "other/sources" / ("b" * 20) / "src",
            "inside root": tree.root / "unmarked/src",
            "contains root": self.base,
            "checkout": self.repo / "src",
        }
        return by_kind.get(kind, self.external)

    def _mutate_adoption_source(self, source, kind):
        if kind in ("compatibility", "parent alias"):
            self.external.parent.mkdir()
            if kind == "compatibility":
                self.external.symlink_to(source)
                return self.external
            (self.base / "redirect").symlink_to(self.peer)
            return self.base / "redirect/src"
        if kind.endswith(".json"):
            (source.parent / kind).touch()
        elif kind == "reverse":
            self.peer.mkdir(parents=True)
            (self.peer / "src").symlink_to(source)
        elif kind == "managed output":
            (source / BUILD_DIRECTORY / "build.ninja").symlink_to(self.peer / "file")
        elif kind == "overlay":
            victim = self.seed(self.peer / "src") / "args.gn"
            (self.host / "Overlay").mkdir()
            (self.host / "Overlay/same.cc").write_bytes(victim.read_bytes())
            (source / "same.cc").symlink_to(victim)
        return source

    def test_unmanaged_only_including_compatibility_links_and_foreign_markers(self):
        kinds = ("peer", "self", "other root", "compatibility", "parent alias", "prepared.json", "host.json",
                 "inside root", "contains root", "checkout", "dangling", "reverse", "managed output", "overlay")
        for kind in kinds:
            with self.subTest(kind=kind):
                tree = self.fixture()
                source = self._adoption_source_path(tree, kind)
                if kind == "dangling":
                    source.parent.mkdir()
                    source.symlink_to(self.peer)
                else:
                    self.seed(source)
                source = self._mutate_adoption_source(source, kind)
                self.reject(lambda: cli.adopt(tree, source))

    def _setup_unprepared_marker_case(self, tree, kind):
        marker = tree.directory / "prepared.json"
        if kind == "missing args":
            (tree.source / BUILD_DIRECTORY).mkdir(parents=True)
            (tree.source / BUILD_DIRECTORY / "gn").touch()
            marker.write_text(json.dumps({"preparationKey": tree.key}))
            return
        self.seed(tree.source)
        if kind == "prefix":
            marker.write_text(json.dumps({"preparationKey": tree.key[:20] + "0" * 44}))
        elif kind == "duplicate":
            marker.write_text('{"preparationKey":"wrong","preparationKey":"' + tree.key + '"}')
        elif kind == "invalid":
            marker.write_text("[1]")
        elif kind == "marker link":
            other = self.base / "marker"
            other.write_text(json.dumps({"preparationKey": tree.key}))
            marker.symlink_to(other)

    def _setup_prepared_corruption_case(self, tree, kind):
        output = self.prepared()
        if kind == "partial":
            (tree.directory / "src.partial").mkdir()
        elif kind == "hard link":
            (self.base / "other").hardlink_to(output / "args.gn")
        elif kind == "cycle":
            self.peer.symlink_to(self.peer)
        elif kind == "sdk parent":
            (output / "xcode_links").symlink_to(self.base)
        elif kind == "pending write":
            (tree.directory / "prepared.json.tmp").touch()
        else:
            root = tree.directory if kind == "host.json.tmp" else tree.root
            (root / kind).symlink_to(self.base / "missing")

    def test_marker_and_metadata_fail_closed_without_repair(self):
        unprepared_kinds = ("absent", "prefix", "duplicate", "invalid", "marker link", "missing args")
        kinds = ("absent", "prefix", "duplicate", "invalid", "empty directory", "partial", "cycle",
                 "marker link", "hard link", "sdk parent", "sources link", "pending write", "missing args",
                 ".crest-build.lock", "last-build.json", "adoption.json.tmp", "host.json.tmp")
        for kind in kinds:
            with self.subTest(kind=kind):
                tree = self.fixture()
                if kind == "sources link":
                    tree.root.mkdir()
                    tree.directory.parent.symlink_to(self.base / "elsewhere")
                elif kind == "empty directory":
                    tree.directory.mkdir(parents=True)
                elif kind in unprepared_kinds:
                    self._setup_unprepared_marker_case(tree, kind)
                else:
                    self._setup_prepared_corruption_case(tree, kind)
                self.reject(tree.prepare)

    def test_low_space_and_candidate_conflict_precede_writes(self):
        tree = self.fixture()
        with mock.patch.object(fork.shutil, "disk_usage") as usage:
            usage.return_value.free = 49 * 1024**3
            self.reject(tree.prepare, message="50 GiB")
        candidate = dict(self.lock, chromium={"sourceArchive": "candidate.tar.xz"})
        target = tree.directory.parent / preparation_key(self.repo, candidate)[:20]
        target.mkdir(parents=True)
        self.seed(self.external)
        (target / "src").symlink_to(self.external)
        (target / "prepared.json").write_text(json.dumps({"preparationKey": preparation_key(self.repo, candidate)}))
        (tree.root / ".crest-build.lock").touch()
        with mock.patch.object(fork, "validate_update"), mock.patch.object(fork, "candidate_lock", return_value=candidate) as lookup:
            self.reject(lambda: prepare_update(self.repo, tree.root, "1.2.3.4"), message="unaliased")
            lookup.assert_called_once()

    def test_recheck_after_lock_verification_and_configuration_decision(self):
        for stage in ("locked", "verified", "configure", "regenerate", "build", "receipt"):
            with self.subTest(stage=stage), contextlib.ExitStack() as stack:
                tree = self.fixture()
                output = self.prepared()
                (tree.root / ".crest-build.lock").touch()
                redirect = self.base / "redirect"
                redirect.symlink_to(self.peer)
                original = fork._entry
                changed = False

                def entry(path):
                    return redirect.lstat() if changed and path == output / "args.gn" else original(path)

                def trigger(*args, **kwargs):
                    nonlocal changed
                    changed = True
                    return stage != "configure"

                @contextlib.contextmanager
                def lock(root):
                    if stage == "locked":
                        trigger()
                    with exclusive_workspace(root) as held:
                        yield held

                def patch(*args, **kw):
                    return stack.enter_context(mock.patch.object(*args, **kw))

                patch(fork, "_entry", side_effect=entry)
                patch(cli, "REPO", self.repo)
                patch(cli.platform, "system", return_value="Darwin")
                patch(cli.platform, "machine", return_value="arm64")
                patch(cli, "exclusive_workspace", lock)
                patch(sys, "argv", ["fork", "--workspace", str(tree.root), "build", "--sdk", str(self.base),
                                    "--ninja", str(self.base / "ninja")])
                patch(fork, "build_configuration", return_value=({}, {"pgoProfile": "p.profdata"}))
                patch(fork, "download_profile", return_value=self.base / "profile")
                patch(Workspace, "apply_host", side_effect=AssertionError("unexpected host") if stage in
                      ("locked", "verified") else None)
                script = patch(Workspace, "script", side_effect=trigger if stage == "verified" else None)
                run = patch(fork, "run")
                patch(fork, "performance_configuration_matches", side_effect=[True, True, True] if stage == "receipt"
                      else (lambda *a: True if stage == "build" and not run.called else trigger()))
                patch(fork.receipts.Attempt, "__init__", lambda attempt, owner: setattr(attempt, "tree", owner))
                patch(fork.receipts.Attempt, "check", lambda attempt: attempt.tree.require_prepared())
                patch(fork.receipts, "_output", return_value={})
                patch(fork, "smoke_engine", side_effect=trigger)
                patch(cli.chromium_engine, "engine_key", return_value="key")
                patch(Workspace, "current_commit", side_effect=AssertionError("commit lookup"))
                self.reject(cli.main, allow_checks=True, message="unaliased")
                self.assertEqual(script.call_count, 0 if stage == "locked" else 2 if stage == "receipt" else 1)
                self.assertEqual(run.call_count, int(stage in ("build", "receipt")))

    def test_valid_same_key_reuse_preserves_sdk_link_and_unrelated_peer(self):
        tree = self.fixture()
        output = self.prepared()
        sdk = self.base / "MacOSX.sdk"
        sdk.mkdir()
        alias = output / "xcode_links/crest" / sdk.name
        alias.parent.mkdir(parents=True)
        alias.symlink_to(sdk)
        self.seed(self.peer / "src")
        (self.base / "compatibility").symlink_to(tree.source)
        before = self.snapshot()
        with mock.patch.object(tree, "script") as script, mock.patch.object(fork, "run") as run, \
                mock.patch.object(fork.receipts, "Attempt") as attempt, \
                mock.patch.object(fork, "build_configuration", return_value=({}, {"pgoProfile": "p.profdata"})), \
                mock.patch.object(fork, "download_profile"), mock.patch.object(fork, "smoke_engine") as smoke, \
                mock.patch.object(fork.chromium_engine, "host_patch", return_value=""), \
                mock.patch.object(fork, "write_json") as record, \
                mock.patch.object(fork, "performance_configuration_matches", side_effect=[False, True]):
            run.return_value = ""
            attempt.return_value.finish.side_effect = lambda commit, smoke, sdk, matches: smoke()
            tree.build(sdk, "ninja", 1, 15)
            self.assertEqual([call.args[0] for call in script.call_args_list],
                             ["prepare-chromium.py", "apply-chromium-host.py", "configure-chromium.py",
                              "build-chromium-baseline.py"])
            self.assertIn("--verify-only", script.call_args_list[0].args)
            smoke.assert_called_once()
            record.assert_called_once()
        self.assertEqual(before, self.snapshot())


    def test_adoption_verifies_before_move_and_publishes_marker_last(self):
        for stage in ("success", "interrupt", "occupied old path", "redirected link"):
            with self.subTest(stage=stage), contextlib.ExitStack() as stack:
                tree = self.fixture()
                source = self.external
                self.seed(source)
                before = self.snapshot()
                events = []
                original = fork._entry

                # Project the source's real fixture inodes at the destination after
                # a simulated rename. Neither a move nor a compatibility link runs.
                def entry(path):
                    if "rename" in events and path.is_relative_to(tree.source):
                        return original(source / path.relative_to(tree.source))
                    return original(path)

                def record(path, data):
                    events.append(path.name)
                    if stage == "interrupt" and path.name == "adoption.json":
                        raise KeyboardInterrupt()
                    if path.name == "prepared.json":
                        self.assertEqual(data, {"preparationKey": tree.key})

                def patch(obj, attr, **kwargs):
                    return stack.enter_context(mock.patch.object(obj, attr, **kwargs))

                def compatibility_link(*args, **kwargs):
                    events.append("link")
                    if stage == "occupied old path":
                        raise FileExistsError("occupied")

                patch(fork, "_entry", side_effect=entry)
                patch(cli, "run", return_value="")
                patch(cli.chromium_engine, "host_patch", return_value="")
                patch(tree, "script", side_effect=lambda name, *a, **kw: events.append(name) or "(after)")
                rename = patch(Path, "rename", autospec=True, side_effect=lambda *a: events.append("rename"))
                link = patch(Path, "symlink_to", autospec=True, side_effect=compatibility_link)
                patch(Path, "readlink", return_value=self.peer if stage == "redirected link" else tree.source)
                patch(cli, "write_json", side_effect=record)
                patch(Path, "unlink", side_effect=AssertionError("unlink"))
                patch(fork.shutil, "rmtree", side_effect=AssertionError("prune"))
                patch(cli, "print")
                if stage == "success":
                    cli.adopt(tree, source)
                else:
                    error = {"interrupt": KeyboardInterrupt, "occupied old path": FileExistsError,
                             "redirected link": ValueError}[stage]
                    with self.assertRaises(error):
                        cli.adopt(tree, source)
                rename.assert_called_once_with(source, tree.source)
                link.assert_called_once_with(source, tree.source, target_is_directory=True)
                expected = ["prepare-chromium.py", "apply-chromium-host.py", "rename", "link"]
                if stage in ("success", "interrupt"):
                    expected.extend(["host.json", "adoption.json"])
                if stage == "success":
                    expected.append("prepared.json")
                self.assertEqual(events, expected)
                after = self.snapshot()
                self.assertEqual(before, {p: after[p] for p in before})
                if stage != "success":
                    self.reject(Workspace(tree.root, self.repo).prepare, message="Missing ownership marker")

    def test_adoption_rejects_changed_source_and_different_volume(self):
        for stage in ("different volume", "after verification", "while locking", "failed host"):
            with self.subTest(stage=stage):
                tree = self.fixture()
                self.seed(self.external)
                self.seed(self.base / "replacement")
                expected = cli.adoption_inputs(tree, self.external)
                changed = stage == "while locking"
                original = fork._entry

                def entry(path):
                    if path == self.external and changed:
                        return original(self.base / "replacement")
                    if stage == "different volume" and path == self.external:
                        info = list(original(path))
                        info[2] += 1
                        return os.stat_result(info)
                    return original(path)

                def verify(*args, **kwargs):
                    nonlocal changed
                    changed = stage == "after verification"
                    return "(pending)" if stage == "failed host" else "(after)"

                with mock.patch.object(fork, "_entry", side_effect=entry), mock.patch.object(cli, "run", return_value=""), \
                        mock.patch.object(tree, "script", side_effect=verify) as script:
                    self.reject(lambda: cli.adopt(tree, self.external, expected=expected), allow_checks=True,
                                message="same volume|source changed|current Ode host")
                    self.assertEqual(script.call_count, {"after verification": 1, "failed host": 2}.get(stage, 0))

    def test_reject_stale_key_and_indirect_peer_writes(self):
        for kind in ("stale", "relative", "absolute", "intermediate", "leaf", "download", "profile",
                     "reverse profiles", "reverse downloads"):
            with self.subTest(kind=kind):
                tree = self.fixture()
                self.prepared()
                victim = self.seed(self.peer / "src") / "args.gn"
                if kind == "stale":
                    (self.repo / "Scripts/control-plane/chromium_lock.py").write_text("changed")
                    self.reject(tree.prepare, message="inputs changed")
                elif kind == "download":
                    tree.downloads.mkdir()
                    (tree.downloads / "fixture.tar.xz.partial").symlink_to(victim)
                    self.reject(tree.prepare, message="unaliased")
                elif kind == "profile":
                    (tree.root / "profiles").symlink_to(victim.parent)
                    self.reject(tree.prepare, message="unaliased")
                elif kind.startswith("reverse "):
                    partial = tree.root / kind.split()[1] / "fixture.partial"
                    partial.parent.mkdir()
                    partial.write_bytes(b"prior bytes")
                    (victim.parent / "build.ninja").symlink_to(partial)
                    self.reject(tree.prepare, message="Managed alias")
                else:
                    name = os.path.relpath(victim, tree.source) if kind == "relative" else str(victim)
                    if kind == "intermediate":
                        (tree.source / "redirect").symlink_to(victim.parent)
                        name = "redirect/args.gn"
                    elif kind == "leaf":
                        (tree.source / "alias").symlink_to(victim)
                        name = "alias"
                    (tree.directory / "host.json").write_text(json.dumps(
                        {"patch": "", "inputs": {}, "overlay": {name: sha256(victim)}}))
                    with mock.patch.object(fork, "run", return_value=""), \
                            mock.patch.object(fork.chromium_engine, "host_patch", return_value=""):
                        self.reject(tree.apply_host, allow_checks=True, message="Invalid host|unaliased")


    def test_replacement_of_real_anchors_and_alias_before_lock(self):
        tree = self.fixture()
        self.prepared()
        tree.inspect()
        replacement = self.base / "replacement"
        replacement.mkdir()
        original = fork._entry
        for anchor in (tree.root, tree.directory.parent, tree.directory, tree.source, tree.source / BUILD_DIRECTORY):
            with self.subTest(anchor=anchor), mock.patch.object(
                    fork, "_entry", side_effect=lambda path: replacement.lstat() if path == anchor else original(path)):
                self.reject(tree.prepare, message="changed")
        self.peer.mkdir()
        (self.peer / "src").symlink_to(tree.source)
        with mock.patch.object(cli, "REPO", self.repo), mock.patch.object(cli.platform, "system", return_value="Darwin"), \
                mock.patch.object(cli.platform, "machine", return_value="arm64"), \
                mock.patch.object(cli, "exclusive_workspace", side_effect=AssertionError("lock created")), \
                mock.patch.object(sys, "argv", ["fork", "--workspace", str(tree.root), "build", "--sdk", str(self.base),
                                                "--ninja", str(self.base / "ninja")]):
            self.reject(cli.main, message="Managed alias")


    def test_update_rejects_aliases_of_both_checkout_files_before_lookup(self):
        for name in ("source.lock.json", "host-inputs.json"):
            for kind in ("peer", "active", "forward", "staging", "pending", "hard link",
                         "reverse stage", "recorded overlay", "current overlay"):
                with self.subTest(name=name, kind=kind):
                    tree = self.fixture()
                    target = self.host / name
                    output = self.prepared() if kind == "active" else self.seed(self.peer / "src")
                    if kind in ("peer", "active"):
                        (output / "build.ninja").symlink_to(target)
                    elif kind == "reverse stage":
                        (output / "build.ninja").symlink_to(target.with_suffix(".json.tmp"))
                    elif kind.endswith("overlay"):
                        (self.peer / "src/host.cc").symlink_to(target)
                        if kind == "recorded overlay":
                            (self.peer / "host.json").write_text(json.dumps({"overlay": {"host.cc": "digest"}}))
                        else:
                            (self.host / "Overlay").mkdir()
                            (self.host / "Overlay/host.cc").touch()
                    elif kind == "staging":
                        (target.with_suffix(".json.tmp")).symlink_to(output / "gn")
                    elif kind == "pending":
                        target.with_suffix(".json.tmp").touch()
                    elif kind == "hard link":
                        (output / "build.ninja").hardlink_to(target)
                    else:
                        # A real symlink fixture stands in for a swapped target.
                        link = self.base / "link"
                        link.symlink_to(output / "gn")
                        entry = fork._entry
                    with contextlib.ExitStack() as stack:
                        if kind == "forward":
                            stack.enter_context(mock.patch.object(
                                fork, "_entry", side_effect=lambda p: link.lstat() if p == target else entry(p)))
                        validate = stack.enter_context(mock.patch.object(fork, "validate_update",
                                                                        side_effect=AssertionError("version gate")))
                        lookup = stack.enter_context(mock.patch.object(fork, "candidate_lock",
                                                                      side_effect=AssertionError("lookup")))
                        self.reject(lambda: prepare_update(self.repo, tree.root, "1.2.3.4"))
                        validate.assert_not_called()
                        lookup.assert_not_called()

    def test_update_keeps_original_anchors_across_upstream_lookup(self):
        for anchor in ("workspace", ".crest-build.lock", "metadata", "checkout", "new lock"):
            with self.subTest(anchor=anchor), contextlib.ExitStack() as stack:
                tree = self.fixture()
                self.prepared()
                lock = tree.root / ".crest-build.lock"
                lock.touch()
                watched = {"workspace": tree.root, ".crest-build.lock": lock, "new lock": lock,
                           "metadata": self.host / "host-inputs.json", "checkout": self.host}[anchor]
                other = self.base / "swapped"
                (other.mkdir if watched.is_dir() else other.touch)()
                original = fork._entry
                changed = False

                def lookup(*args):
                    nonlocal changed
                    changed = True
                    return ["1.2.3.4"]

                def patch(obj, name, **kw):
                    return stack.enter_context(mock.patch.object(obj, name, **kw))

                @contextlib.contextmanager
                def acquire(root):
                    nonlocal changed
                    changed = anchor == "new lock"
                    yield lock.stat().st_dev, lock.stat().st_ino

                def observe(path):
                    if path != watched:
                        return original(path)
                    if changed:
                        return other.lstat()
                    return None if anchor == "new lock" else original(path)

                patch(fork, "_entry", side_effect=observe)
                patch(cli, "REPO", new=self.repo)
                patch(cli.platform, "system", return_value="Darwin")
                patch(cli.platform, "machine", return_value="arm64")
                patch(sys, "argv", new=["fork", "--workspace", str(tree.root), "update", "--sdk", str(self.base),
                                         "--ninja", "unused", "--version", "1.2.3.4", "--allow-major"])
                patch(cli, "validate_update")
                patch(cli, "run", return_value="")
                patch(cli, "exclusive_workspace", new=acquire)
                releases = patch(cli, "upstream_releases", side_effect=lookup)
                candidate = patch(fork, "candidate_lock", side_effect=AssertionError("lost original identity"))
                self.reject(cli.main, allow_checks=True, message="changed")
                self.assertTrue(changed)
                self.assertEqual(releases.call_count, int(anchor != "new lock"))
                candidate.assert_not_called()

    def test_retired_overlay_cannot_claim_active_outputs(self):
        tree = self.fixture()
        output = self.prepared()
        for name in ("args.gn", "gn"):
            record = {"inputs": {}, "patch": "", "overlay": {f"{BUILD_DIRECTORY}/{name}": sha256(output / name)}}
            (tree.directory / "host.json").write_text(json.dumps(record))
            with mock.patch.object(fork, "run", return_value=""), \
                    mock.patch.object(fork.chromium_engine, "host_patch", return_value=""):
                self.reject(tree.apply_host, allow_checks=True, message="Invalid host destination")

    def test_retiring_overlay_checks_sibling_current_and_recorded_paths_before_mutation(self):
        for kind in ("same", "recorded", "current", "parent", "late", "escape", "malformed", "unrelated"):
            with self.subTest(kind=kind):
                tree = self.fixture()
                self.prepared()
                self.seed(self.peer / "src")
                retired = "chrome/old.cc"
                tree.attempt = mock.Mock()  # Exercise overlay ownership inside an authorized attempt.
                victim = tree.source / retired
                victim.parent.mkdir()
                victim.write_text("prior contents")
                (tree.directory / "host.json").write_text(json.dumps(
                    {"inputs": {}, "patch": "old", "overlay": {retired: sha256(victim)}}))
                other = "browser/different.cc"
                name = retired if kind == "same" else other
                peer = self.peer / "src" / name
                if kind == "parent":
                    peer.parent.symlink_to(victim.parent)
                else:
                    peer.parent.mkdir()
                    if kind != "unrelated":
                        peer.symlink_to(victim)
                if kind == "current":
                    overlay = self.host / "Overlay" / other
                    overlay.parent.mkdir(parents=True)
                    overlay.write_bytes(victim.read_bytes())
                elif kind != "same":
                    names = {"../outside": "bad"} if kind == "escape" else {other: sha256(victim)}
                    (self.peer / "host.json").write_text(json.dumps(
                        {"overlay": [] if kind == "malformed" else names}))
                entry = fork._entry

                with mock.patch.object(fork, "run", return_value=""), \
                        mock.patch.object(fork.chromium_engine, "host_patch", return_value="new"), \
                        mock.patch.object(fork, "restore_host_base") as restore, \
                        mock.patch.object(fork, "_entry", side_effect=lambda p: None
                                          if kind == "late" and p == peer and not restore.called else entry(p)):
                    if kind == "unrelated":
                        with mock.patch.object(Path, "unlink", autospec=True) as unlink, \
                                mock.patch.object(tree, "script"), mock.patch.object(fork, "write_json"):
                            tree.apply_host()
                            unlink.assert_called_once_with(victim)
                            self.assertTrue(victim.is_file())
                    else:
                        self.reject(tree.apply_host, allow_checks=True, message="alias|overlay|host")
                        self.assertEqual(restore.call_count, int(kind == "late"))


    def test_update_refuses_changed_targets_during_preparation_and_rollback(self):
        for phase in ("resolve", "stage lock", "stage host", "before host", "rollback host", "rollback lock",
                      "workspace", "lock", "candidate", "reverse", "temporary", "interrupt", "failed staging"):
            with self.subTest(phase=phase):
                tree = self.fixture()
                self.prepared()
                lock = tree.root / ".crest-build.lock"
                lock.touch()
                source, host = self.host / "source.lock.json", self.host / "host-inputs.json"
                original = source.read_bytes(), host.read_bytes()
                other = self.base / "replacement"
                other.mkdir()
                candidate = dict(self.lock, chromium={"sourceArchive": "candidate.tar.xz"})
                dest = tree.directory.parent / preparation_key(self.repo, candidate)[:20]
                self.seed(dest / "src")
                (dest / "prepared.json").write_text(json.dumps({"preparationKey": preparation_key(self.repo, candidate)}))
                redirect = self.base / "redirect"
                redirect.symlink_to(tree.source / BUILD_DIRECTORY / "args.gn")
                reverse = tree.source / BUILD_DIRECTORY / "build.ninja"
                reverse.symlink_to(host)
                changed = False
                entry = fork._entry

                def observed(path):
                    nonlocal changed
                    if path == reverse and not (phase == "reverse" and changed):
                        return None
                    info = entry(path)
                    pending = host if phase == "stage host" else source
                    if phase.startswith("stage") and path == pending.with_suffix(".json.tmp") and info:
                        return redirect.lstat()
                    if phase == "failed staging" and path == host.with_suffix(".json.tmp") and info and not changed:
                        changed = True
                        raise OSError("interrupted host stage")
                    if changed:
                        anchor = {"workspace": tree.root, "lock": lock, "candidate": dest}.get(phase)
                        if path == anchor:
                            return other.lstat()
                        targets = {"resolve": source, "before host": host, "rollback host": host,
                                   "rollback lock": source, "temporary": source.with_suffix(".json.tmp")}
                        if path == targets.get(phase):
                            return redirect.lstat()
                    return info

                def resolve(*args, **kwargs):
                    nonlocal changed
                    changed = phase == "resolve"
                    return candidate

                def refresh(*args, publish):
                    nonlocal changed
                    changed = phase == "before host"
                    publish(host, {"new": True})
                    changed = True
                    if phase == "interrupt":
                        raise KeyboardInterrupt()
                    raise OSError("failed refresh")

                with simulated_replacements(self.base) as writes, \
                        mock.patch.object(fork, "_entry", side_effect=observed), \
                        mock.patch.object(fork, "validate_update"), \
                        mock.patch.object(fork, "candidate_lock", side_effect=resolve), \
                        mock.patch.object(Workspace, "script") as script, \
                        mock.patch.object(fork, "refresh_host_inputs", side_effect=refresh):
                    with self.assertRaises(KeyboardInterrupt if phase == "interrupt" else ValueError) as stopped:
                        prepare_update(self.repo, tree.root, "1.2.3.4")
                    if phase == "failed staging":
                        self.assertIn("interrupted host stage", str(stopped.exception))
                        self.assertIn("Rollback stopped", str(stopped.exception))
                        self.assertIn("interrupted metadata write", str(stopped.exception))
                        self.assertEqual(host.read_bytes(), original[1])
                        self.assertEqual(json.loads(source.read_bytes()), candidate)
                    expected = [] if phase in ("resolve", "stage lock") else [source]
                    if phase not in ("resolve", "stage lock", "before host", "stage host", "failed staging"):
                        expected.append(host)
                    if phase == "interrupt":
                        expected.extend([host, source])
                        self.assertEqual((source.read_bytes(), host.read_bytes()), original)
                    self.assertEqual(writes, expected)
                    self.assertEqual(script.call_count, int(bool(expected)))


    def test_adoption_and_reuse_check_incoming_links_from_recorded_peer_overlays(self):
        for operation in ("adopt", "reuse"):
            with self.subTest(operation=operation):
                tree = self.fixture()
                output = self.seed(self.external) if operation == "adopt" else self.prepared()
                self.seed(self.peer / "src")
                (self.peer / "host.json").write_text(json.dumps({"overlay": {"other.cc": "digest"}}))
                (self.peer / "src/other.cc").symlink_to(output / "gn")
                action = (lambda: cli.adopt(tree, self.external)) if operation == "adopt" else tree.prepare
                self.reject(action, message="Managed alias")

    def test_direct_update_cannot_enter_a_workspace_held_by_another_writer(self):
        tree = self.fixture()
        self.prepared()
        with exclusive_workspace(tree.root), mock.patch.object(fork, "validate_update"), \
                mock.patch.object(fork, "candidate_lock", side_effect=AssertionError("second writer")) as lookup:
            with self.assertRaisesRegex(ValueError, "Another Chromium operation"):
                prepare_update(self.repo, tree.root, "1.2.3.4")
            lookup.assert_not_called()


class WorkspaceTests(unittest.TestCase):
    def test_switching_host_revisions_accepts_an_exact_legacy_install_but_preserves_local_edits(self):
        with tempfile.TemporaryDirectory() as temporary:
            source = Path(temporary)
            path = source / "sample.cc"
            hashes = {}
            for state in ("base", "old", "desired"):
                path.write_text(f"{state}\n")
                hashes[state] = sha256(path)
            previous = {"patch": "--- a/sample.cc\n+++ b/sample.cc\n@@ -1 +1 @@\n-base\n+old\n",
                        "inputs": {"sample.cc": {"before": hashes["base"], "after": hashes["old"]}}}
            desired = {"sample.cc": {"before": hashes["base"], "after": hashes["desired"]}}
            restore_host_base(source, previous, desired)
            self.assertEqual(path.read_text(), "desired\n")
            path.write_text("old\n")
            restore_host_base(source, previous, desired)
            self.assertEqual(path.read_text(), "base\n")
            path.write_text("unreviewed local edit\n")
            with self.assertRaisesRegex(ValueError, "Locally modified"):
                restore_host_base(source, previous, desired)
            self.assertEqual(path.read_text(), "unreviewed local edit\n")

    def test_a_workspace_is_named_by_the_preparation_inputs_of_the_pinned_lock(self):
        lock = json.loads((REPO / "CrestEngines/Chromium/source.lock.json").read_text())
        with tempfile.TemporaryDirectory() as temporary:
            workspace = Workspace(Path(temporary) / "OdeChromium")
            self.assertEqual(workspace.directory, workspace.root / "sources" / workspace.key[:20])
        self.assertEqual(workspace.key, preparation_key(REPO, lock))
        patches = {name: "0" * 64 for name in lock["crestPatches"]}
        self.assertNotEqual(preparation_key(REPO, dict(lock, crestPatches=patches)), workspace.key)
        self.assertEqual(preparation_key(REPO, dict(lock, buildArguments={})), workspace.key)

    def test_independent_operations_cannot_share_a_locked_workspace(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            with exclusive_workspace(root):
                with self.assertRaisesRegex(ValueError, "Another Chromium operation"):
                    with exclusive_workspace(root):
                        self.fail("Second writer obtained the lock")
            with exclusive_workspace(root):
                pass

    def test_workspace_cannot_alias_or_contain_the_product_checkout(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            repo = root / "Ode"
            repo.mkdir()
            alias = root / "alias"
            alias.symlink_to(repo, target_is_directory=True)
            for workspace in (root, repo, repo / "build", alias / "build"):
                with self.subTest(workspace=workspace), self.assertRaises(ValueError):
                    validate_workspace(workspace, repo)
            self.assertEqual(validate_workspace(root / "OdeChromium", repo), (root / "OdeChromium").resolve())

    def test_the_workspace_runner_may_check_crest_out_in_its_own_work_directory(self):
        with tempfile.TemporaryDirectory() as temporary:
            workspace = Path(temporary) / "OdeChromium"
            checkout = workspace / "runner-work" / "Ode" / "Ode"
            checkout.mkdir(parents=True)
            self.assertEqual(validate_workspace(workspace, checkout), workspace.resolve())
            elsewhere = workspace / "sources" / "Ode"
            elsewhere.mkdir(parents=True)
            with self.assertRaises(ValueError):
                validate_workspace(workspace, elsewhere)

    def test_host_changes_wait_for_a_ninja_build_of_the_engine_directory(self):
        self.assertEqual(BUILD_DIRECTORY, "out/CrestBaseline")
        building = f"ninja              ninja -C {BUILD_DIRECTORY} -j8 chrome\n"
        self.assertTrue(ninja_is_building(building))
        self.assertTrue(ninja_is_building(f"/opt/bin/ninja /opt/bin/ninja -C /work/src/{BUILD_DIRECTORY} chrome\n"))
        for idle in ("", "\n", "ninja ninja -C out/Default chrome\n", f"python3 python3 build.py {BUILD_DIRECTORY}\n",
                     "ninja ninja -C out/OdeBaseline chrome\n"):
            with self.subTest(processes=idle):
                self.assertFalse(ninja_is_building(idle))
        with tempfile.TemporaryDirectory() as temporary:
            repo = Path(temporary) / "Ode"
            (repo / "CrestEngines/Chromium").mkdir(parents=True)
            (repo / "Scripts/control-plane").mkdir(parents=True)
            (repo / "Scripts/control-plane/prepare-chromium.py").write_text("")
            (repo / "Scripts/control-plane/chromium_lock.py").write_text("")
            (repo / "CrestEngines/Chromium/source.lock.json").write_text(
                json.dumps({"schemaVersion": 2, "chromium": {"sourceArchive": "fixture.tar.xz"},
                            "dependencies": [], "cipd": {}, "crestPatches": {}}))
            workspace = Workspace(Path(temporary) / "OdeChromium", repo)
            with mock.patch("chromium_fork.run", return_value=building):
                with self.assertRaisesRegex(ValueError, "Wait for the active Chromium build"):
                    workspace.apply_host()

    def _setup_update_preservation_fixture(self, root):
        repo, host = self.host(root, {})
        scripts = repo / "Scripts/control-plane"
        scripts.mkdir(parents=True)
        (scripts / "prepare-chromium.py").touch()
        reader = scripts / "chromium_lock.py"
        reader.write_text("previous reader")
        lock = {"schemaVersion": 2, "chromium": {"sourceArchive": "pinned.tar.xz"},
                "dependencies": [], "cipd": {}, "crestPatches": {}}
        lock_path, inputs = host / "source.lock.json", host / "host-inputs.json"
        lock_path.write_text(json.dumps(lock))
        inputs.write_text("{}")
        workspace = root / "workspace"
        previous = Workspace(workspace, repo)
        reader.write_text("new reader")
        pinned = Workspace(workspace, repo)
        self.assertNotEqual(previous.key, pinned.key)
        engines = {}
        for tree in (previous, pinned):
            engine = tree.source / BUILD_DIRECTORY / "Chromium.app/Contents/MacOS/Chromium"
            engine.parent.mkdir(parents=True)
            engines[engine] = tree.key.encode()
            engine.write_bytes(engines[engine])
            for name in ("gn", "args.gn"):
                (tree.source / BUILD_DIRECTORY / name).touch()
            (tree.directory / "prepared.json").write_text(json.dumps({"preparationKey": tree.key}))
        alias = root / "adopted"
        alias.symlink_to(previous.source, target_is_directory=True)
        manual = workspace / "sources/manual-build"
        manual.mkdir()
        link = workspace / "sources" / ("b" * 20)
        link.symlink_to(manual, target_is_directory=True)
        partial = workspace / "sources" / ("a" * 20) / "src.partial"
        partial.mkdir(parents=True)
        candidate = dict(lock, chromium={"sourceArchive": "new.tar.xz"})
        return {
            "repo": repo, "workspace": workspace, "lock_path": lock_path, "inputs": inputs,
            "original": (lock_path.read_bytes(), inputs.read_bytes()), "previous": previous, "pinned": pinned,
            "engines": engines, "alias": alias, "manual": manual, "link": link, "partial": partial,
            "candidate": candidate,
        }

    def _run_update_preservation_stage(self, stage, state, writes, script, refresh):
        repo, workspace = state["repo"], state["workspace"]
        lock_path, inputs = state["lock_path"], state["inputs"]
        if stage == "success":
            replacement = prepare_update(repo, workspace, "157.0.8103.81")
            self.assertNotIn(replacement.key, (state["previous"].key, state["pinned"].key))
            self.assertEqual(replacement.lock, state["candidate"])
            self.assertEqual(json.loads((replacement.directory / "prepared.json").read_bytes()),
                             {"preparationKey": replacement.key})
            self.assertEqual(json.loads(lock_path.read_bytes()), state["candidate"])
            refresh.assert_called_once()
            return
        if stage == "low space":
            with self.assertRaisesRegex(ValueError, "50 GiB"):
                prepare_update(repo, workspace, "157.0.8103.81")
            script.assert_not_called()
            refresh.assert_not_called()
        elif stage == "interrupted preparation":
            script.side_effect = KeyboardInterrupt()
            with self.assertRaises(KeyboardInterrupt):
                prepare_update(repo, workspace, "157.0.8103.81")
            refresh.assert_not_called()
        else:
            def fail_refresh(*args, publish):
                publish(inputs, {"partial": True})
                raise OSError("refresh failed")

            refresh.side_effect = fail_refresh
            with self.assertRaisesRegex(OSError, "refresh failed"):
                prepare_update(repo, workspace, "157.0.8103.81")
        self.assertEqual((lock_path.read_bytes(), inputs.read_bytes()), state["original"])
        metadata = [path for path in writes if path in (lock_path, inputs)]
        self.assertEqual(metadata, [lock_path, inputs, inputs, lock_path]
                         if stage == "failed refresh" else [lock_path, lock_path])

    def test_updates_keep_previous_engines_across_preparation_key_changes(self):
        for stage in ("success", "low space", "interrupted preparation", "failed refresh"):
            with self.subTest(stage=stage), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary).resolve()
                state = self._setup_update_preservation_fixture(root)
                with simulated_replacements(root) as writes, \
                        mock.patch("chromium_fork.candidate_lock", return_value=state["candidate"]), \
                        mock.patch.object(fork, "validate_update"), \
                        mock.patch("chromium_fork.shutil") as filesystem, \
                        mock.patch.object(Workspace, "script") as script, \
                        mock.patch("chromium_fork.refresh_host_inputs") as refresh:
                    filesystem.rmtree.side_effect = AssertionError("unexpected prune")
                    filesystem.disk_usage.return_value.free = (49 if stage == "low space" else 60) * 1024**3

                    def simulate_preparation(_, option, source, *args):
                        output = source / BUILD_DIRECTORY
                        output.mkdir(parents=True)
                        (output / "gn").touch()
                        (output / "args.gn").touch()

                    script.side_effect = simulate_preparation
                    self._run_update_preservation_stage(stage, state, writes, script, refresh)
                self.assertEqual(state["alias"].resolve(strict=True), state["previous"].source)
                self.assertEqual(state["link"].resolve(strict=True), state["manual"])
                self.assertTrue(state["partial"].is_dir())
                for tree in (state["previous"], state["pinned"]):
                    marker = json.loads((tree.directory / "prepared.json").read_text())
                    self.assertEqual(marker["preparationKey"], tree.key)
                for engine, content in state["engines"].items():
                    self.assertEqual(engine.read_bytes(), content)

    def host(self, root, patches):
        repo = root / "repo"
        host = repo / "CrestEngines/Chromium"
        (host / "Patches").mkdir(parents=True)
        for name, text in patches.items():
            (host / "Patches" / name).write_text(text)
        (host / "Patches/series").write_text("# order\n" + "".join(f"{name}\n" for name in patches))
        return repo, host

    def test_host_refresh_requires_every_patch_hunk_and_preserves_source(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            source = root / "src"
            patch = "--- a/sample.cc\n+++ b/sample.cc\n@@ -1,3 +1,3 @@\n context\n-old\n+new\n tail\n"
            repo, host = self.host(root, {"native-host.patch": patch})
            source.mkdir()
            original = "context\nold\ntail\n"
            (source / "sample.cc").write_text(original)
            refresh_host_inputs(repo, source)
            pinned = (host / "host-inputs.json").read_text()
            hashes = json.loads(pinned)["sample.cc"]
            self.assertNotEqual(hashes["before"], hashes["after"])
            self.assertEqual((source / "sample.cc").read_text(), original)
            installed = root / "host.json"
            installed.write_text(json.dumps({"patch": patch, "inputs": json.loads(pinned)}))
            (source / "sample.cc").write_text("context\nnew\ntail\n")
            refresh_host_inputs(repo, source, installed)
            self.assertEqual((host / "host-inputs.json").read_text(), pinned)
            self.assertEqual((source / "sample.cc").read_text(), "context\nnew\ntail\n")
            (source / "sample.cc").write_text("changed context\nold\ntail\n")
            with self.assertRaises(subprocess.CalledProcessError):
                refresh_host_inputs(repo, source)
            self.assertEqual((host / "host-inputs.json").read_text(), pinned)

    def test_a_file_two_patches_change_takes_them_in_order_and_restores_in_reverse(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            source = root / "src"
            first = "--- a/sample.cc\n+++ b/sample.cc\n@@ -1,3 +1,3 @@\n a\n-b\n+B\n c\n"
            second = "--- a/sample.cc\n+++ b/sample.cc\n@@ -1,4 +1,4 @@\n a\n B\n-c\n+C\n d\n"
            repo, host = self.host(root, {"native-host.patch": first, "privacy.patch": second})
            source.mkdir()
            (source / "sample.cc").write_text("a\nb\nc\nd\n")
            refresh_host_inputs(repo, source)
            hashes = json.loads((host / "host-inputs.json").read_text())["sample.cc"]
            combined = host_patch(repo)
            subprocess.run(["patch", "--batch", "--fuzz=0", "-p1", "-s"], input=combined, text=True, cwd=source, check=True)
            self.assertEqual((source / "sample.cc").read_text(), "a\nB\nC\nd\n")
            self.assertEqual(hashlib.sha256((source / "sample.cc").read_bytes()).hexdigest(), hashes["after"])
            restore_host_base(source, {"patch": combined, "inputs": {"sample.cc": hashes}}, {})
            self.assertEqual((source / "sample.cc").read_text(), "a\nb\nc\nd\n")
            (host / "Patches/privacy.patch").write_text(second + second)
            with self.assertRaises(ValueError):
                host_patch(repo)


class PromotionTests(unittest.TestCase):
    def test_automatic_publication_requires_opt_in_and_development_on_main(self):
        policy = {"automaticChannel": "development", "integrationBranch": "main", "automaticMajorUpdates": False}
        arguments = dict(enabled="true", default_branch="main", major_update=False)
        self.assertTrue(publication.automatic_release_allowed(policy, **arguments))
        for name, value in (("enabled", "false"), ("enabled", None),
                            ("default_branch", "chromium-control-plane"), ("major_update", True)):
            with self.subTest(gate=name):
                self.assertFalse(publication.automatic_release_allowed(policy, **(arguments | {name: value})))
        for channel in ("stable", "experimental", "nightly"):
            with self.subTest(channel=channel):
                self.assertFalse(publication.automatic_release_allowed(policy | {"automaticChannel": channel}, **arguments))

    def test_engine_must_be_complete_and_match_the_full_key(self):
        key = "a" * 64
        asset = asset_name(key)
        release = {"draft": False, "id": 1, "tag_name": fork.chromium_engine.release_tag(key),
                   "published_at": "2026-01-01T00:00:00Z", "body": f"Engine key `{key}`", "assets": [
            {"name": name, "size": 100, "state": "uploaded"} for name in (asset, f"{asset}.sha256")]}
        with self.assertRaisesRegex(ValueError, "exactly three"):
            release_ready(release, key)  # A body and two filenames are historical evidence only.
        self.assertFalse(release_ready(None, key))
        with self.assertRaises(ValueError):
            release_ready(release | {"draft": True}, key)
        # Full-key, state, size and body mutations have a passing three-asset
        # control in test_publish_chromium_engine.py.


class ReleaseNoteTests(unittest.TestCase):
    def test_update_note_is_appended_last_without_rewriting_existing_entries(self):
        catalog = ('{\n  "schemaVersion": 2,\n  "entries": {\n    "earlier": {\n      "category": "fixed",\n'
                   '      "message": "Downloads follow the site you\u2019re on. Settings \\u203a About."\n    }\n  }\n}\n')
        note = {"category": "fixed", "message": "Chromium is updated to 156.0.8078.80 with upstream fixes."}
        appended = publication.append_release_note(catalog, "chromium-upstream-154", note)
        self.assertTrue(appended.startswith(catalog[:-len("\n    }\n  }\n}\n")] + "\n    },\n"))
        self.assertEqual(list(json.loads(appended)["entries"].items())[-1], ("chromium-upstream-154", note))
        with self.assertRaises(ValueError):
            publication.append_release_note(appended, "chromium-upstream-154", note)


if __name__ == "__main__":
    unittest.main()
