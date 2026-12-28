"""Synthetic publication and discovery. All command and provider boundaries are mocked."""
import contextlib
import copy
import hashlib
import io
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
from unittest.mock import patch

import test_chromium_authorization as authorization
import test_chromium_configuration as configuration
import chromium_artifact as artifact
import chromium_engine
import chromium_receipt as receipts
from chromium_lock import publication_recipe

publisher = configuration.publisher
COMMIT = "c" * 40


def digest(data):
    return hashlib.sha256(data).hexdigest()


class PublishChromiumEngineTests(authorization.Fixture):
    def setUp(self):
        super().setUp()
        authorization.LifetimeTests.wrapper_fixture(self)
        (self.tree.root / ".crest-build.lock").touch()
        self.key = chromium_engine.engine_key(self.repo)
        self.asset = chromium_engine.asset_name(self.key)
        self.tag = chromium_engine.release_tag(self.key)
        self.args = self.output / "args.gn"
        self.generation = self.tree.directory / receipts.GENERATION
        self.receipt = self.tree.directory / receipts.RECEIPT
        self.resource = self.bundle / "Contents/data"
        self.resource.write_bytes(b"one")
        self.active = dict(schemaVersion=1, preparationKey=self.tree.key, generation="a" * 32,
                           engineKey=self.key, source=str(self.source))
        self.row = dict(self.active, architecture="arm64", recipe=publication_recipe(self.tree.lock),
                        argsSHA256=digest(self.args.read_bytes()), bundle=receipts.manifest(self.bundle), commit=COMMIT)
        self.generation.write_bytes(receipts.encode(self.active))
        self.receipt.write_bytes(receipts.encode(self.row))
        self.commands = []
        self.uploads = {}
        self.remote = None
        self.head = COMMIT
        self.validation = "(after)"
        self.plan = "ninja: no work to do."
        self.hook = lambda event: None
        self.enterContext(patch.object(publisher, "__file__", str(self.repo / "Scripts/control-plane/publish-chromium-engine.py")))
        self.enterContext(patch.object(subprocess, "run", side_effect=self.command))
        self.enterContext(patch.object(publisher, "performance_configuration_matches", return_value=True))

    def event(self, name):
        self.commands.append(name)
        self.hook(name)

    def _command_result(self, cmd, stdout="", code=0, stderr=""):
        return subprocess.CompletedProcess(cmd, code, stdout, stderr)

    def _git_command(self, cmd):
        self.event("commit")
        self.assertEqual(cmd[1:3], ["-C", str(self.repo)])
        if "rev-list" in cmd:
            return self._command_result(cmd, self.head + " " + self.parents)
        if "diff" in cmd:
            return self._command_result(cmd, self.changed)
        if "status" in cmd:
            return self._command_result(cmd, getattr(self, "dirty", ""))
        self.assertEqual(cmd[-2:], ["rev-parse", "HEAD"])
        return self._command_result(cmd, self.head + "\n")

    def _upload_asset_command(self, cmd):
        self.assertIn("/releases/8/assets?name=", cmd[-1])
        path = Path(cmd[cmd.index("--input") + 1])
        self.assertTrue(cmd[-1].endswith("name=" + path.name))
        self.uploads[path.name] = path.read_bytes()
        self.remote["assets"] = self.assets()
        response = json.dumps(self.remote["assets"][-1])
        self.event("upload" if len(self.uploads) == 3 else "upload part")
        return self._command_result(cmd, response)

    def _gh_api_command(self, cmd, kwargs):
        self.assertEqual(cmd[:2], ["gh", "api"])
        if "POST" in cmd:
            self.assertIsNone(self.remote)
            fields = json.loads(kwargs["input"])
            self.assertTrue(fields["draft"])
            self.uploads = {}
            self.remote = dict(fields, id=8, assets=[], published_at=None)
            self.event("create")
        elif "PATCH" in cmd:
            self.assertEqual(cmd[-1].split("/")[-1], "8")
            self.event("publish")
            self.remote.update(draft=False, published_at="2026-01-02T12:00:00Z")
        elif "/assets/" in cmd[-1]:
            number = int(cmd[-1].split("/")[-1])
            name = next(item["name"] for item in self.remote["assets"] if item["id"] == number)
            self.assertNotEqual(name, self.asset)
            self.event("read " + name.split(".")[-1])
            return self._command_result(cmd, self.uploads[name])
        else:
            self.event("lookup")
            if self.remote is None or (self.remote.get("draft") and "/tags/" in cmd[-1]):
                return self._command_result(cmd, "", 1, "gh: Not Found (HTTP 404)")
        return self._command_result(cmd, json.dumps(self.remote))

    def command(self, argv, **kwargs):
        cmd = list(map(str, argv))
        if cmd[0] == "git":
            return self._git_command(cmd)
        if cmd[0] == sys.executable:
            self.event(Path(cmd[1]).name)
            self.assertEqual(cmd[2:4], ["--source", str(self.source)])
            return self._command_result(cmd, self.validation)
        if cmd[0] == "fixture-ninja":
            self.assertEqual(cmd[1:], ["-C", str(self.output), "-n", "chrome"])
            self.event("plan")
            return self._command_result(cmd, self.plan)
        if cmd[:2] == ["ditto", "-c"]:
            self.assertEqual(cmd[-2], str(self.bundle))
            Path(cmd[-1]).write_bytes(b"synthetic archive")
            self.event("archive")
            return self._command_result(cmd)
        if cmd[:2] == ["ditto", "-x"]:
            shutil.copytree(self.bundle, Path(cmd[-1]) / "Chromium.app", symlinks=True)
            self.roundtrip = Path(cmd[-1]) / "Chromium.app"
            self.event("roundtrip")
            return self._command_result(cmd)
        if "--paginate" in cmd:
            self.assertIn("--slurp", cmd)
            self.event("inventory")
            return self._command_result(cmd, json.dumps([[self.remote] if self.remote else []]))
        if cmd[-1].startswith("https://uploads.github.com/"):
            return self._upload_asset_command(cmd)
        return self._gh_api_command(cmd, kwargs)

    def assets(self):
        return [dict(name=name, id=i, state="uploaded", size=len(data), digest="sha256:" + digest(data))
                for i, (name, data) in enumerate(self.uploads.items(), 1)]

    def publish(self, *options):
        argv = ["publish", "--source", str(self.source), "--ninja", "fixture-ninja", *options]
        with patch.object(sys, "argv", argv), contextlib.redirect_stdout(io.StringIO()) as output:
            publisher.main()
        return output.getvalue()

    def refuse(self, forbidden, *options):
        self.commands.clear()
        with self.assertRaises((ValueError, OSError, SystemExit)):
            self.publish(*options)
        self.assertNotIn(forbidden, self.commands)
        self.assertNotIn("publish", self.commands)

    def test_historical_or_missing_evidence_stops_before_commands(self):
        legacy = self.tree.root / "last-build.json"
        legacy.write_text(json.dumps(dict(source=str(self.source), engineKey=self.key, configuration="performance",
                                         chromium=self.tree.lock["chromium"]["version"], argsSHA256=self.row["argsSHA256"])))
        for missing in (self.generation, self.receipt, self.tree.directory / "prepared.json",
                        self.tree.root / ".crest-build.lock"):
            with self.subTest(missing=missing):
                original = Path.lstat
                def absent(path):
                    if path == missing:
                        raise FileNotFoundError(path)
                    return original(path)
                before = authorization.snapshot(self.root)
                with patch.object(Path, "lstat", absent):
                    self.refuse("prepare-chromium.py")
                    self.assertEqual(self.commands, [])
                self.assertEqual(before, authorization.snapshot(self.root))
        self.source = self.root / "unmanaged"
        self.source.mkdir()
        self.refuse("prepare-chromium.py")
        self.assertEqual(self.commands, [])

    def test_local_evidence_and_outputs_block_before_next_operation(self):
        for file, data in ((self.generation, b"{}"), (self.receipt, b"{"),
                           (self.receipt, b'{"schemaVersion":1,' + receipts.encode(self.row)[1:]),
                           (self.receipt, receipts.encode(dict(self.row, schemaVersion=True))),
                           (self.receipt, receipts.encode(dict(self.row, engineKey=self.key[:16] + "0" * 48))),
                           (self.receipt, receipts.encode(dict(self.row, preparationKey="f" * 64))),
                           (self.receipt, receipts.encode(dict(self.row, source="elsewhere"))),
                           (self.receipt, receipts.encode(dict(self.row, generation="d" * 32))),
                           (self.receipt, receipts.encode(dict(self.row, architecture="x64"))),
                           (self.generation, receipts.encode(dict(self.active, generation="f" * 32))),
                           (self.args, b"changed"), (self.resource, b"two")):
            with self.subTest(file=file, data=data[:25]):
                prior = file.read_bytes()
                file.write_bytes(data)
                before = authorization.snapshot(self.root)
                self.refuse("prepare-chromium.py")
                self.assertEqual(self.commands, [])
                self.assertEqual(authorization.snapshot(self.root), before)
                file.write_bytes(prior)
        for field, bad in (("preparationKey", "f" * 64), ("engineKey", self.key[:16] + "e" * 48),
                           ("source", "different")):
            with self.subTest(both_records=field):
                self.receipt.write_bytes(receipts.encode(self.row | {field: bad}))
                self.generation.write_bytes(receipts.encode(self.active | {field: bad}))
                self.refuse("prepare-chromium.py")
                self.assertEqual(self.commands, [])
        self.receipt.write_bytes(receipts.encode(self.row))
        self.generation.write_bytes(receipts.encode(self.active))
        self.receipt.with_suffix(".json.tmp").touch()
        self.refuse("prepare-chromium.py")
        self.assertEqual(self.commands, [])

    def test_host_plan_configuration_and_output_guards(self):
        with contextlib.redirect_stderr(io.StringIO()):
            self.refuse("plan", "--output", "out/CrestBaseline-x64")
        with patch.object(publisher, "performance_configuration_matches", return_value=False):
            self.refuse("prepare-chromium.py")
        self.validation = "(before)"
        self.refuse("plan")
        self.validation = "(after)"
        for path in (self.source / "example.cc", self.source / "chrome/browser/ui/crest/crest_engine.h"):
            path.write_text("changed")
            self.refuse("plan")
            path.write_text("")
        self.plan = "pending work"
        self.refuse("lookup")
        self.plan = "no work to do"
        self.head = "b" * 40
        self.refuse("lookup")

    def test_dry_run_and_fresh_publication_then_exact_idempotence(self):
        self.assertIn("Packaged", self.publish("--dry-run"))
        self.assertNotIn("create", self.commands)
        self.assertEqual([x for x in self.commands if x != "commit"],
                         ["prepare-chromium.py", "apply-chromium-host.py", "plan", "lookup", "inventory",
                          "archive", "roundtrip"])
        self.commands.clear()
        self.publish()
        self.assertEqual([x for x in self.commands if x in ("create", "upload", "publish")],
                         ["create", "upload", "publish"])
        self.assertEqual(self.uploads[self.asset], b"synthetic archive")
        self.assertEqual(self.uploads[self.asset + ".sha256"], f"{digest(self.uploads[self.asset])}  {self.asset}\n".encode())
        record = json.loads(self.uploads[self.asset + ".json"])
        self.assertNotIn(str(self.root), json.dumps(record))
        self.assertEqual(record["build"], {k: v for k, v in self.row.items() if k not in ("recipe", "source")})
        self.assertEqual(record["sourceCommit"], COMMIT)
        self.commands.clear()
        self.assertIn("already published", self.publish())
        self.assertNotIn("archive", self.commands)
        self.assertNotIn("upload", self.commands)
        self.remote["draft"] = True
        self.refuse("archive")

    def test_late_output_changes_stop_each_next_operation(self):
        for at, blocked in (("plan", "lookup"), ("lookup", "archive"), ("archive", "roundtrip"),
                            ("roundtrip", "create"), ("create", "upload"), ("upload", "publish")):
            with self.subTest(at=at):
                self.remote = None
                self.resource.write_bytes(b"one")
                def change(event):
                    if at == event:
                        self.resource.write_bytes(b"two")
                self.hook = change
                self.refuse(blocked)
                self.assertIn(at, self.commands)
                self.assertEqual(self.resource.read_bytes(), b"two")

    def test_valid_new_generation_mid_operation_cannot_replace_the_original(self):
        def change(event):
            if event == "lookup":
                self.generation.write_bytes(receipts.encode(dict(self.active, generation="b" * 32)))
                self.receipt.write_bytes(receipts.encode(dict(self.row, generation="b" * 32)))
        self.hook = change
        self.refuse("archive")
        self.assertIn("lookup", self.commands)
        with artifact.managed_source(self.repo, self.source) as (_, row):
            self.assertEqual(row["generation"], "b" * 32)

    def test_archive_roundtrip_is_a_distinct_gate(self):
        def drift(event):
            if event == "roundtrip":
                (self.roundtrip / "Contents/data").write_bytes(b"two")
        self.hook = drift
        self.refuse("create")
        self.assertIn("roundtrip", self.commands)
        self.assertEqual(self.resource.read_bytes(), b"one")

    def test_interruption_and_provider_mismatch_never_promote_a_draft(self):
        for kind in ("interrupted", "digest", "size", "body", "id", "duplicate", "draft", "state"):
            with self.subTest(kind=kind):
                self.remote = None
                def change(event):
                    if event != "upload":
                        return
                    if kind == "interrupted":
                        raise KeyboardInterrupt
                    if kind in ("id", "body", "draft"):
                        self.remote[kind] = {"body": "other", "id": 42, "draft": False}[kind]
                    elif kind == "duplicate":
                        self.remote["assets"][2] = self.remote["assets"][1]
                    else:
                        self.remote["assets"][0][kind] = {"digest": "sha256:" + "0"*64,
                                                         "state": "new", "size": 42}[kind]
                self.hook = change
                if kind == "interrupted":
                    with self.assertRaises(KeyboardInterrupt):
                        self.publish()
                    self.assertNotIn("publish", self.commands)
                    self.assertTrue(self.remote["draft"])
                    self.refuse("create")
                    self.assertNotIn("upload", self.commands)
                else:
                    self.refuse("publish")
                    self.assertIn("upload", self.commands)

    def discovery(self):
        with patch.object(artifact, "__file__", str(self.repo / "Scripts/control-plane/chromium_artifact.py")), \
                patch.object(sys, "argv", ["discover", "--require"]), contextlib.redirect_stdout(io.StringIO()), \
                patch.dict(os.environ, GITHUB_OUTPUT=str(self.root / "output")):
            artifact.main()

    def blocked(self, forbidden=None):
        self.commands.clear()
        output = self.root / "output"
        before = output.read_bytes() if output.exists() else None
        with self.assertRaises((ValueError, SystemExit)):
            self.discovery()
        if forbidden:
            self.assertNotIn(forbidden, self.commands)
        self.assertEqual(output.read_bytes() if output.exists() else None, before)

    def test_discovery_rejects_interrupted_and_ambiguous_provider_metadata(self):
        self.blocked("read json")
        self.publish()
        self.discovery()
        self.assertIn("ready=true", (self.root / "output").read_text())
        good = copy.deepcopy(self.remote)
        for field, value in (("draft", True), ("draft", 0), ("published_at", None), ("id", True),
                             ("tag_name", "another"), ("assets", good["assets"][:2]),
                             ("assets", [good["assets"][0]] * 3)):
            with self.subTest(field=field):
                self.remote = good | {field: value}
                self.blocked("read json")
        for field, value in (("id", True), ("state", "new"), ("size", 0), ("size", True),
                             ("digest", None), ("size", 65537), ("id", 1)):
            with self.subTest(field=field):
                self.remote = copy.deepcopy(good)
                self.remote["assets"][2][field] = value
                self.blocked("read json")
        self.remote = copy.deepcopy(good)
        self.remote["assets"][2]["digest"] = "sha256:" + "9" * 64
        self.blocked("read sha256")
        self.remote = copy.deepcopy(good)
        self.remote["assets"][0]["digest"] = "sha256:" + "8" * 64
        self.blocked()
        self.remote = copy.deepcopy(good)
        def drift(event):
            if event == "read sha256":
                self.remote["id"] += 1
        self.hook = drift
        self.blocked()
        self.assertEqual(self.commands.count("lookup"), 2)

    def test_discovery_checks_content_even_with_matching_provider_digests(self):
        self.publish()
        name = self.asset + ".json"
        original = self.uploads[name]
        good = json.loads(original)
        cases = [("record", "build", None), ("record", "engineKey", self.key[:16] + "f" * 48),
                 ("record", "pgoSHA256", "9" * 64), ("record", "archiveSHA256", "7"*64),
                 ("record", "sourceCommit", "8"*40), ("record", "unexpected", False),
                 ("build", "preparationKey", "3" * 64), ("build", "engineKey", "7" * 64),
                 ("build", "schemaVersion", True), ("build", "generation", "A" * 32),
                 ("build", "commit", "d" * 40), ("build", "argsSHA256", 0), ("build", "architecture", "x64"),
                 ("bundle", "sha256", "G" * 64), ("bundle", "entries", True), ("bundle", "bytes", 0)]
        for section, field, value in cases:
            with self.subTest(section=section, field=field):
                row = copy.deepcopy(good)
                target = {"record": row, "build": row["build"], "bundle": row["build"]["bundle"]}[section]
                if value is None:
                    del target[field]
                else:
                    target[field] = value
                self.uploads[name] = receipts.encode(row)
                self.remote.update(assets=self.assets(), body=artifact.notes(row))
                self.blocked()
        self.remote["body"] = artifact.notes(good)
        for raw in (b"{", b'{"build":{},' + original[1:], receipts.encode(good | {
                "build": good["build"] | {"generation": "b" * 32}})):
            self.uploads[name] = raw
            self.remote["assets"] = self.assets()
            self.blocked()
        self.uploads[name] = original
        self.uploads[self.asset + ".sha256"] = b"0" * 64 + b"  wrong.zip\n"
        self.remote["assets"] = self.assets()
        self.blocked()

    def test_already_published_requires_same_verified_output(self):
        self.publish()
        name = self.asset + ".json"
        record = json.loads(self.uploads[name])
        record["build"]["bundle"]["sha256"] = "1" * 64
        self.uploads[name] = receipts.encode(record)
        self.remote.update(assets=self.assets(), body=artifact.notes(record))
        self.refuse("archive")
        self.assertIn("read sha256", self.commands)
        self.assertNotIn("create", self.commands)

    def test_update_rejects_stale_evidence_before_checkout_operations(self):
        update = configuration.script("publish-chromium-update")
        argv = ["update", "--base-sha", COMMIT, "--source", str(self.source), "--ninja", "unused",
                "--repository", "example/engines"]
        self.resource.write_bytes(b"two")
        with patch.object(update, "REPO", self.repo), patch.object(sys, "argv", argv), \
                patch.object(update, "run", side_effect=AssertionError("checkout mutation")), \
                self.assertRaisesRegex(ValueError, "output"):
            update.main()

    def test_hidden_draft_and_late_provider_changes_stop_promotion(self):
        self.remote = {"tag_name": self.tag, "id": 77, "draft": True, "assets": []}
        self.refuse("archive")
        self.assertIn("inventory", self.commands)
        self.remote = None
        def drift(event):
            if event == "lookup" and "upload" in self.commands and self.commands.count("lookup") == 6:
                self.remote["assets"][1]["id"] += 100
        self.hook = drift
        self.refuse("publish")
        self.assertIn("upload", self.commands)
        self.assertGreaterEqual(self.commands.count("lookup"), 6)

    def test_update_staged_change_stops_before_branch_creation(self):
        update = configuration.script("publish-chromium-update")
        argv = ["update", "--base-sha", COMMIT, "--source", str(self.source), "--ninja", "unused",
                "--repository", "example/engines"]
        (self.cfg.path.parent / "fork.json").write_text('{"integrationBranch":"main"}')
        def command(*args, **kwargs):
            if "--cached" in args:
                return "unrelated.txt\n"
            self.fail("unexpected checkout operation")
        with patch.object(update, "REPO", self.repo), patch.object(sys, "argv", argv), \
                patch.object(update, "run", side_effect=command), contextlib.redirect_stderr(io.StringIO()), \
                self.assertRaises(SystemExit):
            update.main()

    def test_update_commit_must_be_the_exact_transition(self):
        self.head = "b" * 40
        self.parents = COMMIT
        self.changed = "CrestEngines/Chromium/source.lock.json\nConfig/Version.xcconfig\n"
        self.dirty = ""
        token = self.head + ":" + digest(receipts.encode(self.row))
        for field, value in (("parents", COMMIT + " " + "1" * 40), ("parents", "d" * 40),
                             ("changed", self.changed + "other\n"), ("changed", "Config/Version.xcconfig\n"),
                             ("dirty", " M CrestEngines/Chromium/source.lock.json")):
            with self.subTest(field=field), patch.object(self, field, value):
                self.refuse("prepare-chromium.py", "--update-receipt", token)
        self.refuse("prepare-chromium.py", "--update-receipt", "f" * 64)
        self.publish("--update-receipt", token)
        record = json.loads(self.uploads[self.asset + ".json"])
        self.assertEqual(record["sourceCommit"], self.head)
        self.assertEqual(record["updateBaseCommit"], COMMIT)
        self.assertEqual(record["build"]["commit"], COMMIT)
        self.discovery()

    def test_preflight_commands_bind_original_bytes_before_archive_access(self):
        from test_release_preflight import preflight
        self.publish()
        files = [self.root / name for name in ("release", "record", "checksum")]
        argv = ["preflight", "--repo", str(self.repo)]
        (self.root / "never").write_bytes(self.uploads[self.asset])
        def inspect(options):
            with patch.object(sys, "argv", argv + options), patch.object(preflight.shutil, "which", return_value=None), \
                    patch.object(preflight, "inspect_entitlements", return_value={}), \
                    patch.object(preflight, "archive_integrity", side_effect=AssertionError("archive read")), \
                    contextlib.redirect_stdout(io.StringIO()) as output:
                status = preflight.main()
                report = json.loads(output.getvalue())
                self.assertIs(report["release_ready"], False)
                return status, report["publication"]["status"]
        recorded = ["--release-metadata", str(files[0]), "--provenance", str(files[1]), "--checksum", str(files[2])]
        files[0].write_text(json.dumps(self.remote))
        files[1].write_bytes(self.uploads[self.asset + ".json"])
        files[2].write_bytes(self.uploads[self.asset + ".sha256"])
        for options in (recorded, ["--online"]):
            self.assertEqual(inspect(options), (0, "metadata_matched"))
        legacy = json.loads(files[1].read_bytes())
        changed = copy.deepcopy(legacy)
        changed["build"]["preparationKey"] = "e" * 64
        self.uploads[self.asset + ".json"] = receipts.encode(changed)
        self.remote.update(body=artifact.notes(changed), assets=self.assets())
        files[0].write_text(json.dumps(self.remote))
        files[1].write_bytes(self.uploads[self.asset + ".json"])
        self.assertEqual(inspect(recorded + ["--archive", str(self.root / "never")]), (1, "blocked"))
        del legacy["build"]
        self.uploads[self.asset + ".json"] = receipts.encode(legacy)
        self.remote.update(body=artifact.notes(legacy), assets=self.assets())
        files[0].write_text(json.dumps(self.remote))
        files[1].write_bytes(self.uploads[self.asset + ".json"])
        for options in (recorded, ["--online"]):
            self.assertEqual(inspect(options + ["--archive", str(self.root / "never")]), (1, "blocked"))

    def test_update_hands_off_exact_head_and_never_pushes_moved_head(self):
        update = configuration.script("publish-chromium-update")
        argv = ["update", "--base-sha", COMMIT, "--source", str(self.source), "--ninja", "unused",
                "--repository", "example/engines"]
        (self.cfg.path.parent / "fork.json").write_text('{"integrationBranch":"main"}')
        notes = self.repo / "Documentation/ReleaseNotes.json"
        notes.parent.mkdir()
        head = "d" * 40
        def command(*args, **kwargs):
            self.assertEqual(kwargs["cwd"], self.repo)
            if args[:2] == ("git", "rev-parse"):
                return next(commits)
            if args[:2] == ("git", "diff"):
                if "--cached" in args and "--no-renames" not in args:
                    return ""
                return "CrestEngines/Chromium/source.lock.json\n"
            if args[0] == sys.executable:
                self.assertEqual(args[-2:], ("--update-receipt", f"{head}:{digest(receipts.encode(self.row))}"))
                events.append("handoff")
            if args[:2] == ("git", "push"):
                self.assertTrue(args[-1].startswith(head + ":refs/heads/"))
                events.append("push")
                raise RuntimeError("push sentinel")
            return ""
        for moved in (False, True):
            commits = iter([COMMIT, head, "e" * 40 if moved else head])
            notes.write_text("{}")
            events = []
            with patch.object(update, "REPO", self.repo), patch.object(sys, "argv", argv), \
                    patch.object(update, "command", side_effect=command), contextlib.redirect_stderr(io.StringIO()), \
                    patch.object(update, "append_release_note", return_value="{}"), \
                    self.assertRaises(SystemExit if moved else RuntimeError):
                update.main()
            self.assertEqual(events, ["handoff"] if moved else ["handoff", "push"])

    def test_partial_upload_and_failed_ack_block_remaining_writes(self):
        def change(event):
            if event == "upload part":
                self.remote["assets"][0]["digest"] = "sha256:" + "f" * 64
        self.hook = change
        self.refuse("upload")
        self.assertEqual(self.commands.count("upload part"), 1)
        self.assertEqual(list(self.uploads), [self.asset])
        self.remote = None
        self.hook = lambda event: None
        original = self.command
        def bad_ack(cmd, **kwargs):
            result = original(cmd, **kwargs)
            if str(cmd[-1]).startswith("https://uploads.github.com/"):
                result.stdout = json.dumps(json.loads(result.stdout) | {"size": True})
            return result
        with patch.object(subprocess, "run", side_effect=bad_ack):
            self.refuse("upload")
            self.assertEqual(self.commands.count("upload part"), 1)
