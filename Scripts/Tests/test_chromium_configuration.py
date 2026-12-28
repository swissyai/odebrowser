"""Synthetic ARM64 configuration checks. Never run GN, Ninja or a downloader."""
import contextlib
import copy
import hashlib
import importlib.util
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

CONTROL = Path(__file__).resolve().parents[1] / "control-plane"
sys.path.insert(0, str(CONTROL))
import chromium_engine
import chromium_fork as fork
import chromium_lock


def script(name):
    spec = importlib.util.spec_from_file_location(name, CONTROL / (name + ".py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


configure = script("configure-chromium")
publisher = script("publish-chromium-engine")
prepare = script("prepare-chromium")
fork_cli = script("chromium-fork")


class ChromiumConfigurationTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name).resolve()
        self.repo, self.src = root / "repo", root / "src"
        self.path = self.repo / fork.ENGINE / "source.lock.json"
        self.path.parent.mkdir(parents=True)
        self.out = self.src / "out/CrestBaseline"
        self.out.mkdir(parents=True)
        (self.out / "gn").touch()
        self.args = self.out / "args.gn"
        self.stale = 'target_cpu = "x64"\nkeep_this = true\ntarget_cpu="x64"\n'
        self.args.write_text(self.stale)
        self.sdk = root / "Mac.sdk"
        self.sdk.mkdir()
        (self.sdk / "SDKSettings.json").write_text('{"Version": "26.5"}')
        suffix = "8103-1794339562-" + "a" * 40 + "-" + "b" * 40 + ".profdata"
        self.profile = root / ("chrome-mac-arm-" + suffix)
        self.profile.write_bytes(b"synthetic arm")
        self.pointer = self.src / "chrome/build/mac-arm.pgo.txt"
        self.pointer.parent.mkdir(parents=True)
        self.pointer.write_text(self.profile.name + "\n")
        builtin = self.src / "v8/tools/builtins-pgo/profiles/x64.profile"
        builtin.parent.mkdir(parents=True)
        builtin.touch()
        self.digest = hashlib.sha256(self.profile.read_bytes()).hexdigest()
        self.lock = {
            "schemaVersion": 2, "status": "source-preparation",
            "chromium": {"version": "157.0.8103.80", "sourceArchiveSha256": "e" * 64,
                         "sourceArchive": "https://fixture.invalid/chromium.tar.xz"},
            "crestPatches": {}, "dependencies": [], "cipd": {},
            "buildArguments": {"is_debug": False}, "developmentBuildArguments": {"chrome_pgo_phase": 0},
            "performanceBuildArguments": {"chrome_pgo_phase": 2}, "performanceInputs": {"macSDKVersion": "26.5"},
            "architectures": {
                "x64": {"output": "out/CrestBaseline-x64", "pgoProfileFile": "chrome/build/mac.pgo.txt",
                        "pgoProfile": "chrome-mac-" + suffix, "pgoSHA256": "f" * 64},
                "arm64": {"output": "out/CrestBaseline", "pgoProfileFile": "chrome/build/mac-arm.pgo.txt",
                          "pgoProfile": self.profile.name, "pgoSHA256": self.digest},
            },
        }

    def flat(self, schema=2):
        lock = copy.deepcopy(self.lock)
        del lock["architectures"]
        lock["performanceInputs"].update(pgoProfile=self.profile.name, pgoSHA256=self.digest)
        lock["performanceBuildArguments"]["target_cpu"] = "arm64"
        lock["developmentBuildArguments"]["target_cpu"] = "arm64"
        if schema == 1:
            lock.update(schemaVersion=1, ungoogledMac={"commit": "7" * 40})
            del lock["chromium"]["sourceArchiveSha256"]
            del lock["chromium"]["sourceArchive"]
        return lock

    def invoke(self, lock, mode="performance", reject=False):
        self.path.write_text(lock if isinstance(lock, str) else json.dumps(lock))
        argv = ["configure", "--source", str(self.src), "--configuration", mode]
        if mode == "performance":
            argv += ["--sdk", str(self.sdk), "--pgo-profile", str(self.profile)]
        before = self.args.read_bytes()
        with patch.object(configure, "REPO", self.repo), patch.object(sys, "argv", argv), \
                patch.object(configure.subprocess, "run") as gn, contextlib.redirect_stderr(io.StringIO()), \
                contextlib.redirect_stdout(io.StringIO()):
            if reject:
                with self.assertRaises(SystemExit):
                    configure.main()
                gn.assert_not_called()
                self.assertEqual(self.args.read_bytes(), before)
                self.assertFalse((self.out / "xcode_links").exists())
            else:
                configure.main()
                gn.assert_called_once()

    def test_flat_and_per_arch_locks_replace_stale_targets_in_both_modes(self):
        for lock in (self.flat(1), self.flat(), self.lock):
            for mode in ("performance", "development"):
                with self.subTest(mode=mode, layout=list(lock)):
                    self.args.write_text(self.stale)
                    self.invoke(lock, mode)
                    text = self.args.read_text()
                    self.assertIn("keep_this = true", text)
                    self.assertEqual(text.count("target_cpu"), 1)
                    self.assertIn('target_cpu="arm64"', text)
                    self.assertEqual(str(self.profile) in text, mode == "performance")

    def test_reuse_requires_arm64_and_exact_profile(self):
        self.args.write_text("")
        self.invoke(self.lock)
        self.assertTrue(fork.performance_configuration_matches(self.src, self.lock, self.sdk))
        correct = self.args.read_text()
        for invalid in (correct.replace('"arm64"', '"x64"'), correct.replace('target_cpu="arm64"', ''),
                        'target_cpu="x64"\n' + correct, correct.replace("false", "0")):
            self.args.write_text(invalid)
            self.assertFalse(fork.performance_configuration_matches(self.src, self.lock, self.sdk))
        self.args.write_text(correct)
        self.profile.write_bytes(b"wrong profile")
        self.assertFalse(fork.performance_configuration_matches(self.src, self.lock, self.sdk))

    def test_rejects_before_mutating_arguments_or_sdk_alias(self):
        flat = self.flat()
        for bad in (dict(flat, architectures={}), dict(self.lock, architectures=None),
                    dict(self.lock, architectures={"x64": self.lock["architectures"]["x64"]}),
                    dict(self.lock, architectures=dict(self.lock["architectures"], other={})),
                    dict(self.lock, developmentBuildArguments={"target_cpu": "x64"}),
                    dict(self.lock, performanceBuildArguments={"target_cpu": None}),
                    dict(self.lock, buildArguments={"pgo_data_path": "/wrong"}),
                    dict(flat, performanceInputs={"macSDKVersion": "26.5", "pgoSHA256": self.digest}),
                    json.dumps(flat).replace('"schemaVersion":', '"schemaVersion": 1, "schemaVersion":')):
            for mode in ("development", "performance"):
                with self.subTest(mode=mode, lock=str(bad)[:90]):
                    self.invoke(bad, mode, reject=True)

    def test_both_pgo_phases_are_required_exact_integers_before_configuration_or_reuse(self):
        for section, wrong in (("developmentBuildArguments", 2), ("performanceBuildArguments", 0)):
            for value in (wrong, 1, False, True, "2", 0.0, 2.0, None, "missing"):
                with self.subTest(section=section, phase=value):
                    flags = {} if value == "missing" else {"chrome_pgo_phase": value}
                    bad = self.lock | {section: flags}
                    with self.assertRaisesRegex(ValueError, "chrome_pgo_phase"):
                        chromium_lock.publication_recipe(bad)
                    self.invoke(bad, "development", reject=True)
                    self.invoke(bad, "performance", reject=True)
        self.invoke(dict(self.flat(), buildArguments={"chrome_pgo_phase": 2}), reject=True)
        self.args.write_text("")
        self.invoke(self.lock)
        self.args.write_text(self.args.read_text().replace("chrome_pgo_phase=2", "chrome_pgo_phase=0"))
        bad = dict(self.lock, performanceBuildArguments={"chrome_pgo_phase": 0})
        self.assertFalse(fork.performance_configuration_matches(self.src, bad, self.sdk))

    def test_branch_pointer_digest_and_sdk_are_bound(self):
        for name in ("chrome-mac-arm-x.profdata", self.profile.name.replace("8103", "8154")):
            flat = self.flat()
            flat["performanceInputs"]["pgoProfile"] = name
            with self.assertRaises(ValueError):
                chromium_lock.publication_recipe(flat)
        self.pointer.write_text("other.profdata")
        self.invoke(self.lock, reject=True)
        self.pointer.write_text(self.profile.name)
        self.profile.write_bytes(b"stale")
        self.invoke(self.lock, reject=True)
        self.profile.write_bytes(b"synthetic arm")
        (self.sdk / "SDKSettings.json").write_text('{"Version":"26.4"}')
        self.invoke(self.lock, reject=True)

    def test_missing_pointer_or_ambiguous_sdk_cannot_create_an_alias(self):
        self.pointer.unlink()
        self.invoke(self.lock, reject=True)
        self.pointer.write_text(self.profile.name)
        settings = self.sdk / "SDKSettings.json"
        for text in ('{"Version":"26.4","Version":"26.5"}', '[]', '{}'):
            settings.write_text(text)
            self.invoke(self.lock, reject=True)

    def test_preflight_digest_alone_cannot_authorize_a_build(self):
        lock = self.flat(1)
        del lock["performanceInputs"]["pgoProfile"]
        self.assertEqual(chromium_lock.publication_recipe(lock)["pgoSHA256"], self.digest)
        self.invoke(lock, reject=True)

    def test_legacy_commit_is_readable_but_cannot_authorize_archive_preparation_or_refresh(self):
        legacy = self.flat(1)
        for lock in (legacy, legacy | {"chromium": self.lock["chromium"]}):
            self.assertEqual(chromium_lock.publication_recipe(lock)["upstreamCommit"], "7" * 40)
            self.path.write_text(json.dumps(lock))
            argv = ["prepare", "--source", str(self.src / "fresh"), "--downloads", str(self.src / "cache")]
            with self.subTest(step="prepare", archive="sourceArchive" in lock["chromium"]):
                with patch.object(prepare, "ENGINE", self.path.parent), patch.object(sys, "argv", argv), \
                        patch.object(prepare, "fetch", side_effect=AssertionError("unexpected fetch")), \
                        contextlib.redirect_stderr(io.StringIO()) as errors, self.assertRaises(SystemExit):
                    prepare.main()
                self.assertIn("schema 2", errors.getvalue())
            with self.subTest(step="refresh"), patch.object(fork.urllib.request, "urlopen", \
                    side_effect=AssertionError("unexpected lookup")), self.assertRaisesRegex(ValueError, "schema 2"):
                fork.candidate_lock(self.repo, self.src, "157.0.8103.81")
            with self.subTest(step="workspace"), self.assertRaisesRegex(ValueError, "schema 2"):
                fork.Workspace(self.src, self.repo)

    def test_schema_two_verifies_both_layouts_and_allows_flat_refresh(self):
        (self.src / "chrome/VERSION").write_text("MAJOR=157\nMINOR=0\nBUILD=8103\nPATCH=80\n")
        for lock in (self.lock, self.flat()):
            self.path.write_text(json.dumps(lock))
            with patch.object(prepare, "ENGINE", self.path.parent), patch.object(prepare, "fetch") as fetch, \
                    patch.object(sys, "argv", ["prepare", "--source", str(self.src), "--verify-only"]), \
                    contextlib.redirect_stdout(io.StringIO()) as output:
                prepare.main()
            self.assertIn("match the lock", output.getvalue())
            fetch.assert_not_called()
        with patch.object(fork.urllib.request, "urlopen", side_effect=RuntimeError("stop at manifest")) as lookup, \
                self.assertRaisesRegex(RuntimeError, "stop at manifest"):
            fork.candidate_lock(self.repo, self.src, "157.0.8103.81")
        lookup.assert_called_once()
        self.assertTrue(lookup.call_args.args[0].endswith("157.0.8103.81-lite.tar.xz.hashes"))

    def test_preparation_and_workspace_reject_mixed_locks_before_side_effects(self):
        mixed = dict(self.flat(), architectures=self.lock["architectures"])
        self.path.write_text(json.dumps(mixed))
        with patch.object(prepare, "ENGINE", self.path.parent), patch.object(prepare, "fetch") as fetch, \
                patch.object(sys, "argv", ["prepare", "--source", str(self.src), "--verify-only"]), \
                contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            prepare.main()
        fetch.assert_not_called()
        workspace = object.__new__(fork.Workspace)
        workspace.lock = mixed
        with patch.object(workspace, "prepare") as start, patch.object(workspace, "apply_host") as apply, \
                patch.object(fork, "download_profile") as download, self.assertRaises(ValueError):
            workspace.build(self.sdk, "unused", 1, 1)
        start.assert_not_called()
        apply.assert_not_called()
        download.assert_not_called()

    def test_workspace_selects_arm64_before_profile_lookup_and_does_not_mix_lock_layouts(self):
        workspace = object.__new__(fork.Workspace)
        workspace.lock, workspace.source, workspace.root = self.lock, self.src, self.repo
        with patch.object(workspace, "prepare"), patch.object(workspace, "apply_host"), \
                patch.object(fork.receipts, "Attempt"), patch.object(workspace, "require_prepared"), \
                patch.object(fork, "download_profile", side_effect=RuntimeError("stop at lookup")) as lookup, \
                self.assertRaisesRegex(RuntimeError, "stop at lookup"):
            workspace.build(self.sdk, "unused", 1, 1)
        self.assertEqual(lookup.call_args.args[1]["pgoProfile"], self.profile.name)
        self.assertEqual(lookup.call_args.args[1]["pgoSHA256"], self.digest)
        self.path.write_text(json.dumps(self.lock))
        with patch.object(fork.urllib.request, "urlopen") as network, self.assertRaisesRegex(ValueError, "flat locks"):
            fork.candidate_lock(self.repo, self.src, "159.0.8154.113")
        network.assert_not_called()

    def test_live_checkout_stage_rejects_reverse_alias_before_replacement(self):
        version = "157.0.8103.81"
        lock = self.flat()
        fork.validate_update(lock, version)
        candidate = dict(lock, chromium=dict(lock["chromium"], version=version))
        inputs = {"host.cc": {"before": "d" * 64, "after": "e" * 64}}
        cases = ((name, payload, owner) for owner in ("current", "peer")
                 for name, payload in (("source.lock.json", candidate), ("host-inputs.json", inputs)))
        for name, payload, owner in cases:
            with self.subTest(destination=name, owner=owner):
                root = self.repo.parent / owner / name
                repo = root / "repo"
                scripts = repo / "Scripts/control-plane"
                scripts.mkdir(parents=True)
                (scripts / "prepare-chromium.py").touch()
                (scripts / "chromium_lock.py").touch()
                checkout = repo / fork.ENGINE
                checkout.mkdir(parents=True)
                (checkout / "source.lock.json").write_text(json.dumps(lock))
                (checkout / "host-inputs.json").write_text("{}")
                destination = checkout / name
                tree = fork.Workspace(root / "workspace", repo)
                key = tree.key if owner == "current" else "a" * 64
                peer = tree.directory.parent / key[:20]
                out = peer / "src" / fork.BUILD_DIRECTORY
                link = peer / "src/overlay.cc" if owner == "current" else out / "build.ninja"
                out.mkdir(parents=True)
                (peer / "prepared.json").write_text(json.dumps({"preparationKey": key}))
                (peer / "host.json").write_text(json.dumps({"overlay": {"overlay.cc": "digest"}}))
                (out / "gn").touch()
                (out / "args.gn").touch()
                update = fork.CheckoutUpdate(tree)
                validate = update.validate
                data = json.dumps(payload).encode()
                stage = destination.with_suffix(".json.tmp")
                protected = (checkout / "source.lock.json", checkout / "host-inputs.json", peer / "prepared.json")

                def snapshot(paths):
                    return [(p.stat().st_dev, p.stat().st_ino, p.read_bytes()) for p in paths]

                original = snapshot(protected)
                staged_identity = []

                def link_after_write(staged=None):
                    validate(staged)  # Positive control, including the real staged bytes and inode.
                    if staged:
                        self.assertEqual(staged[0], stage)
                        self.assertEqual(stage.read_bytes(), data)
                        staged_identity.extend(snapshot([stage]))
                        link.symlink_to(stage)
                        validate(staged)

                with patch.object(update, "validate", link_after_write), \
                        patch.object(Path, "replace", side_effect=AssertionError("replacement reached")) as replace, \
                        patch.object(Path, "unlink", side_effect=AssertionError("cleanup reached")) as unlink:
                    with self.assertRaisesRegex(ValueError, "Managed alias") as failure:
                        update.replace(destination, data)
                    self.assertIn(str(stage), str(failure.exception))
                    replace.assert_not_called()
                    unlink.assert_not_called()
                self.assertEqual(snapshot(protected), original)
                self.assertEqual(snapshot([stage]), staged_identity)
                self.assertEqual(link.readlink(), stage)

    def test_unsupported_updates_stop_before_lookup_workspace_or_metadata_changes(self):
        scripts = self.repo / "Scripts/control-plane"
        scripts.mkdir(parents=True)
        for name in ("prepare-chromium.py", "chromium_lock.py"):
            (scripts / name).touch()
        self.path.with_name("host-inputs.json").write_text("{}")
        self.path.with_name("fork.json").write_text('{"upstream":{"channel":"stable"}}')
        root = self.src / "workspace"
        for lock, version, message in (
                (self.lock, "157.0.8103.81", "flat locks"),
                (self.flat(1), "157.0.8103.81", "schema 2"),
                (dict(self.flat(), dependencies=None), "157.0.8103.81", "dependencies"),
                (dict(self.flat(), chromium={"sourceArchive": ""}), "157.0.8103.81", "sourceArchive"),
                (dict(self.flat(), performanceBuildArguments={}), "157.0.8103.81", "chrome_pgo_phase"),
                (self.flat(), "157.0.8103.80", "advance"),
                (self.flat(), "159.0.8154.113", "allow-major")):
            self.path.write_text(json.dumps(lock))
            argv = ["fork", "--workspace", str(root), "update", "--sdk", str(self.sdk), "--version", version]
            with self.subTest(reason=message), patch.object(fork_cli, "REPO", self.repo), \
                    patch.object(sys, "argv", argv), patch.object(fork_cli.platform, "system", return_value="Darwin"), \
                    patch.object(fork_cli.platform, "machine", return_value="arm64"), \
                    patch.object(fork_cli, "upstream_releases", side_effect=AssertionError("unexpected lookup")), \
                    contextlib.redirect_stderr(io.StringIO()) as errors:
                with self.assertRaises((ValueError, SystemExit)) as stopped:
                    fork_cli.main()
                self.assertIn(message, str(stopped.exception) + errors.getvalue())
                self.assertFalse(root.exists())

        self.path.write_text(json.dumps(self.lock))
        with patch.object(Path, "write_bytes") as rewrite, patch.object(fork.urllib.request, "urlopen") as lookup, \
                self.assertRaisesRegex(ValueError, "flat locks"):
            fork.prepare_update(self.repo, root, "157.0.8103.81")
        lookup.assert_not_called()
        rewrite.assert_not_called()

    def test_failed_gn_launch_restores_exact_arguments_without_retry(self):
        self.path.write_text(json.dumps(self.lock))
        previous = b'# local settings\r\ntarget_cpu="x64"\r\nkeep_this=true'
        for failure in (PermissionError("denied"), FileNotFoundError("GN disappeared")):
            self.args.write_bytes(previous)
            argv = ["configure", "--source", str(self.src), "--configuration", "development"]
            with self.subTest(failure=type(failure)), patch.object(configure, "REPO", self.repo), \
                    patch.object(sys, "argv", argv), patch.object(configure.subprocess, "run", side_effect=failure) as gn:
                with self.assertRaises(type(failure)) as stopped:
                    configure.main()
                self.assertIs(stopped.exception, failure)
                gn.assert_called_once()
                self.assertEqual(self.args.read_bytes(), previous)

    def test_gn_failure_restores_previous_arguments(self):
        self.path.write_text(json.dumps(self.lock))
        failure = configure.subprocess.CalledProcessError(1, "mock gn")
        argv = ["configure", "--source", str(self.src), "--configuration", "development"]
        with patch.object(configure, "REPO", self.repo), patch.object(sys, "argv", argv), \
                patch.object(configure.subprocess, "run", side_effect=[failure, None]) as gn, \
                self.assertRaises(configure.subprocess.CalledProcessError):
            configure.main()
        self.assertEqual(gn.call_count, 2)
        self.assertEqual(self.args.read_text(), self.stale)

    def test_provenance_selects_arm64(self):
        engine = publisher.Engine("0" * 64, self.lock)
        record = publisher.provenance(engine, "1" * 64, "2" * 40, {"commit": "2" * 40})
        self.assertEqual(record["pgoSHA256"], self.digest)
        self.assertEqual(record["sourceArchiveSHA256"], "e" * 64)

    def test_new_build_inputs_change_the_key(self):
        for name in chromium_engine.INPUTS:
            file = self.repo / name
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_text("fixture")
        key = chromium_engine.engine_key(self.repo)
        for script_name in ("chromium_lock.py", "chromium_fork.py", "chromium_receipt.py",
                            "configure-chromium.py", "prepare-chromium.py"):
            file = self.repo / "Scripts/control-plane" / script_name
            file.write_text("modified")
            self.assertNotEqual(chromium_engine.engine_key(self.repo), key)
            file.write_text("fixture")
