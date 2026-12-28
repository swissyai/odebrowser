"""Temporary engine stand-ins. No provider, extractor or consumer is launched."""
import contextlib
import io
import os
from pathlib import Path
import shutil
import subprocess
import sys
import unittest
from unittest.mock import patch

import test_publish_chromium_engine as publication
import chromium_cache as cache


class CacheTests(unittest.TestCase):
    def setUp(self):
        fixture = publication.PublishChromiumEngineTests()
        self.addCleanup(fixture.doCleanups)
        fixture.setUp()
        fixture.publish()
        self.f = fixture
        self.entry = fixture.root / "cache" / fixture.tag
        self.app = self.entry / "extracted/Chromium.app"
        self.archive = self.entry / fixture.asset
        self.events = []
        self._real_download = cache.download
        self._real_extract = cache.extract
        self.enterContext(patch.dict(os.environ, {}, clear=True))
        self.enterContext(patch.object(cache, "download", side_effect=self.download))
        self.enterContext(patch.object(cache, "extract", side_effect=self.extract))

    def download(self, repository, item, archive):
        self.events.append("download")
        self.assertEqual(item["name"], self.f.asset)
        archive.write_bytes(self.f.uploads[self.f.asset])

    def extract(self, archive, target):
        self.events.append("extract")
        shutil.copytree(self.f.bundle, target / "Chromium.app", symlinks=True)

    def select(self, previous=None):
        result = cache.select(self.f.repo, "example/engine", self.entry, previous)
        self.events.append("consume")
        return result

    def reject(self, previous=None, events=()):
        self.events.clear()
        with self.assertRaises((ValueError, OSError)):
            self.select(previous)
        self.assertEqual(self.events, list(events))

    def test_fresh_reuse_and_bound_selection(self):
        token = self.select()
        self.assertEqual(self.events, ["download", "extract", "consume"])
        self.events.clear()
        self.assertEqual(self.select(), token)
        self.assertEqual(self.select(token), token)
        self.assertEqual(self.events, ["consume", "consume"])
        self.reject("0" * 64)
        self.reject("")

    def test_fresh_missing_parents_and_linked_ancestor(self):
        target = self.f.root / "outside"
        target.mkdir()
        alias = self.f.root / "alias"
        alias.symlink_to(target)
        self.entry = alias / "missing" / self.f.tag
        self.reject()
        self.assertEqual(list(target.iterdir()), [])
        self.entry = self.f.root / "new-parent" / "missing" / self.f.tag
        token = self.select()
        self.assertEqual(self.entry.stat().st_mode & 0o777, 0o700)
        self.assertEqual(self.select(token), token)

    def test_parent_link_inserted_during_lookup_cannot_receive_new_entry(self):
        target = self.f.root / "outside"
        target.mkdir()

        def redirect(event):
            if event == "lookup" and not self.entry.parent.exists():
                self.entry.parent.symlink_to(target)

        self.f.hook = redirect
        self.reject()
        self.assertEqual(list(target.iterdir()), [])

    def test_download_destination_changed_leaves_existing_files_alone(self):
        def interfere(*args):
            self.download(*args)
            (self.entry / "other").write_bytes(b"keep")

        cache.download.side_effect = interfere
        with self.assertRaisesRegex(ValueError, "Download destination changed"):
            self.invoke()
        self.assertEqual(self.events, ["download"])
        self.assertEqual((self.entry / "other").read_bytes(), b"keep")
        self.assertFalse((self.entry / "verified.json").exists())

    def test_archive_replaced_after_verification_blocks_extraction(self):
        verify = cache.verify_archive

        def replace(path, item):
            stamp = verify(path, item)
            path.rename(self.f.root / "saved")
            shutil.copyfile(self.f.root / "saved", path)
            return stamp

        with patch.object(cache, "verify_archive", side_effect=replace), \
                self.assertRaisesRegex(ValueError, "Extraction inputs changed"):
            self.invoke()
        self.assertEqual(self.events, ["download"])
        self.assertFalse((self.entry / "verified.json").exists())

    def test_archive_changed_during_extraction_blocks_marker(self):
        def interfere(archive, target):
            self.extract(archive, target)
            archive.write_bytes(b"changed")

        cache.extract.side_effect = interfere
        with self.assertRaisesRegex(ValueError, "Extraction source changed"):
            self.invoke()
        self.assertFalse((self.entry / "verified.json").exists())

    def test_replaced_extraction_directory_with_equal_bytes_is_refused(self):
        def replace(archive, target):
            self.extract(archive, target)
            saved = self.f.root / "saved"
            target.rename(saved)
            shutil.copytree(saved, target, symlinks=True)

        cache.extract.side_effect = replace
        self.reject(events=["download", "extract"])
        self.assertFalse((self.entry / "verified.json").exists())

    def test_racing_marker_is_never_overwritten(self):
        marker = self.entry / "verified.json"

        def collide(event):
            if event == "lookup" and self.app.exists():
                marker.write_bytes(b"another writer")

        self.f.hook = collide
        with self.assertRaisesRegex(ValueError, "Cache changed during selection"):
            self.invoke()
        self.assertEqual(marker.read_bytes(), b"another writer")
        self.f.hook = lambda event: None
        self.reject()

    def test_marker_collision_at_exclusive_open_preserves_other_writer(self):
        marker = self.entry / "verified.json"
        write = cache._write_marker

        def collide(*args):
            marker.write_bytes(b"keep")
            write(*args)

        with patch.object(cache, "_write_marker", side_effect=collide), self.assertRaises(FileExistsError):
            self.invoke()
        self.assertEqual(marker.read_bytes(), b"keep")

    def test_marker_read_refuses_redirected_entry_before_opening_file(self):
        token = self.select()
        verify = cache._verify_marker
        real_open = os.open
        saved = self.f.root / "moved-entry"

        def redirect(*args):
            self.entry.rename(saved)
            self.entry.symlink_to(saved, target_is_directory=True)
            verify(*args)

        def guard(path, *args, **kwargs):
            self.assertNotEqual(Path(path).name, "verified.json", "Opened a redirected marker")
            return real_open(path, *args, **kwargs)

        with patch.object(cache, "_verify_marker", side_effect=redirect), patch.object(os, "open", side_effect=guard):
            self.reject(token)
        self.assertTrue((saved / "verified.json").is_file())

    def test_late_bundle_change_during_marker_check_blocks_token(self):
        verify = cache._verify_marker

        def interfere(*args):
            verify(*args)
            (self.app / "Contents/data").write_bytes(b"two")

        with patch.object(cache, "_verify_marker", side_effect=interfere):
            self.reject(events=["download", "extract"])
        self.reject()

    def test_extra_entry_during_final_lookup_blocks_token(self):
        def interfere(event):
            if event == "lookup" and self.app.exists():
                (self.entry / "unexpected").touch()

        self.f.hook = interfere
        with self.assertRaisesRegex(ValueError, "Cache changed during selection"):
            self.invoke()
        self.assertTrue((self.entry / "unexpected").exists())
        self.assertFalse((self.entry / "verified.json").exists())

    def test_failed_marker_creation_preserves_an_unfinished_entry(self):
        real_open = os.open

        def fail_marker(path, flags, *args, **kwargs):
            if path == "verified.json" and flags & os.O_CREAT:
                raise PermissionError("marker creation denied")
            return real_open(path, flags, *args, **kwargs)

        with patch.object(os, "open", side_effect=fail_marker), self.assertRaises(PermissionError):
            self.invoke()
        self.assertTrue(self.app.is_dir())
        self.assertFalse((self.entry / "verified.json").exists())
        self.reject()

    def test_reuse_rechecks_marker_after_publication_lookup(self):
        token = self.select()
        marker = self.entry / "verified.json"
        lookups = 0

        def change(event):
            nonlocal lookups
            if event == "lookup":
                lookups += 1
                if lookups == 3:
                    marker.write_bytes(b"stale")

        self.f.hook = change
        with self.assertRaisesRegex(ValueError, "Cache changed during selection"):
            self.invoke("--previous", token)
        self.assertEqual(marker.read_bytes(), b"stale")

    def test_corrupt_download_stops_before_extraction(self):
        def bad(repo, item, path):
            self.download(repo, item, path)
            path.write_bytes(b"x" * path.stat().st_size)
        cache.download.side_effect = bad
        self.reject(events=["download"])
        self.reject()
        self.assertFalse((self.entry / "verified.json").exists())

    def test_interrupted_extraction_is_preserved(self):
        def stop(*args):
            self.extract(*args)
            raise KeyboardInterrupt
        cache.extract.side_effect = stop
        with self.assertRaises(KeyboardInterrupt):
            self.select()
        self.reject()
        self.assertTrue(self.app.is_dir())
        self.assertFalse((self.entry / "verified.json").exists())

    def test_substituted_extraction_never_completes(self):
        def bad(*args):
            self.extract(*args)
            (self.app / "Contents/data").write_bytes(b"two")
        cache.extract.side_effect = bad
        self.reject(events=["download", "extract"])
        self.assertFalse((self.entry / "verified.json").exists())

    def test_changed_bytes_stale_marker_and_extra_files(self):
        token = self.select()
        for path in (self.archive, self.app / "Contents/data", self.entry / "verified.json"):
            with self.subTest(path=path):
                old = path.read_bytes()
                path.write_bytes(b"x" * len(old))
                self.reject(token)
                self.assertEqual(path.read_bytes(), b"x" * len(old))
                path.write_bytes(old)
                self.assertEqual(self.select(token), token)
        (self.entry / "interrupted").touch()
        self.reject()

    def test_overrides_and_legacy_layout_never_authorize(self):
        for name in ("ODE_CHROMIUM_APP", "CREST_CHROMIUM_APP"):
            with patch.dict(os.environ, {name: str(self.f.bundle)}):
                self.reject()
        self.assertFalse(self.entry.exists())
        self.entry.mkdir(parents=True)
        (self.entry / "Chromium.app").symlink_to(self.f.bundle)
        self.reject()

    def test_changed_publication_blocks_even_a_valid_copy(self):
        token = self.select()
        self.f.remote["id"] += 1
        self.reject(token)
        self.reject()
        self.f.remote["id"] -= 1
        self.assertEqual(self.select(token), token)
        self.f.remote["assets"][0]["digest"] = "sha256:" + "9" * 64
        self.reject()

    def test_linked_cache_root_and_missing_bound_cache(self):
        self.reject("a" * 64)
        self.assertFalse(self.entry.exists())
        self.entry.parent.symlink_to(self.f.root)
        self.reject()

    def test_provider_drift_after_hash_blocks_selection(self):
        token = self.select()
        count = 0
        def change(event):
            nonlocal count
            if event == "lookup":
                count += 1
                if count == 3:
                    self.f.remote["id"] += 10
        self.f.hook = change
        self.reject(token)
        self.assertEqual(count, 3)

    def test_resource_change_during_final_lookup(self):
        token = self.select()
        count = 0
        def change(event):
            nonlocal count
            if event == "lookup":
                count += 1
                if count == 3:
                    (self.app / "Contents/data").write_bytes(b"two")
        self.f.hook = change
        self.reject(token)
        self.assertEqual(count, 3)

    def test_valid_looking_linked_bundle_is_not_selected(self):
        def substitute(archive, target):
            self.events.append("extract")
            (target / "Chromium.app").symlink_to(self.f.bundle)
        cache.extract.side_effect = substitute
        self.reject(events=["download", "extract"])
        self.assertFalse((self.entry / "verified.json").exists())

    def invoke(self, *options, env=None, repository="example/engine"):
        argv = ["chromium_cache", "--repository", repository, "--entry", str(self.entry), *options]
        stdout = io.StringIO()
        with patch.object(cache, "__file__", str(self.f.repo / "Scripts/control-plane/chromium_cache.py")), \
                patch.object(sys, "argv", argv), \
                patch.dict(os.environ, env or {}, clear=True), \
                contextlib.redirect_stdout(stdout):
            try:
                cache.main()
            except BaseException:
                self.assertEqual(stdout.getvalue(), "")
                raise
        return stdout.getvalue()

    def test_main_selection_revalidation_and_rejection_before_token(self):
        output = self.invoke()
        token = output.strip()
        self.assertEqual(len(token), 64)
        self.assertEqual(output, token + "\n")
        self.assertEqual(self.events, ["download", "extract"])

        self.events.clear()
        self.assertEqual(self.invoke("--previous", token), token + "\n")
        self.assertEqual(self.events, [])

        with self.assertRaises(ValueError):
            self.invoke("--previous", "0" * 64)
        with self.assertRaises(ValueError):
            self.invoke("--previous", token, repository="example/other")
        with self.assertRaises(ValueError):
            self.invoke("--previous", token, env={"ODE_CHROMIUM_APP": str(self.f.bundle)})
        self.assertEqual(self.events, [])

        data = self.app / "Contents/data"
        original = data.read_bytes()
        data.write_bytes(b"two")
        with self.assertRaises(ValueError):
            self.invoke("--previous", token)
        with self.assertRaises(ValueError):
            self.invoke()
        data.write_bytes(original)
        self.assertEqual(self.invoke("--previous", token), token + "\n")

        replacement = self.f.root / "replacement"
        shutil.copytree(self.f.bundle, replacement, symlinks=True)
        archived = self.f.root / "previous-app"
        self.app.rename(archived)
        replacement.rename(self.app)
        with self.assertRaisesRegex(ValueError, "Selected engine changed"):
            self.invoke("--previous", token)
        reselected = self.invoke().strip()
        self.assertNotEqual(reselected, token)
        self.assertEqual(self.invoke("--previous", reselected), reselected + "\n")

    def test_download_and_extract_helpers_use_exact_asset_id_and_arguments(self):
        archive_asset = next(item for item in self.f.remote["assets"] if item["name"] == self.f.asset)
        archive_asset["id"] = 4242
        _, item, _, _ = cache.publication(self.f.repo, "example/engine", self.f.key)
        self.assertIs(type(item["id"]), int)
        self.assertEqual(item["id"], 4242)
        work = self.f.root / "direct"
        work.mkdir()
        archive = work / self.f.asset
        target = work / "extracted"
        target.mkdir()
        seen = []

        def fake_run(cmd, **kwargs):
            seen.append((cmd, kwargs))
            if cmd[0] == "gh":
                stream = kwargs["stdout"]
                self.assertEqual(stream.mode, "xb")
                self.assertEqual(Path(stream.name), archive)
                self.assertTrue(os.path.samestat(os.fstat(stream.fileno()), archive.lstat()))
                self.assertFalse(stream.closed)
                stream.write(self.f.uploads[self.f.asset])
            return subprocess.CompletedProcess(cmd, 0)

        with patch.object(cache, "download", self._real_download), \
                patch.object(cache, "extract", self._real_extract), \
                patch.object(subprocess, "run", side_effect=fake_run) as run:
            cache.download("example/engine", item, archive)
            self.assertEqual(archive.read_bytes(), self.f.uploads[self.f.asset])
            self.assertEqual(len(seen), 1)
            self.assertEqual(seen[0][0], [
                "gh", "api", "-H", "Accept: application/octet-stream",
                "repos/example/engine/releases/assets/4242",
            ])
            self.assertEqual(set(seen[0][1]), {"stdout", "check"})
            self.assertIs(seen[0][1]["check"], True)
            self.assertTrue(seen[0][1]["stdout"].closed)

            run.reset_mock()
            with self.assertRaises(FileExistsError):
                cache.download("example/engine", item, archive)
            run.assert_not_called()
            self.assertEqual(archive.read_bytes(), self.f.uploads[self.f.asset])

            link = work / "linked.zip"
            link.symlink_to(work / "missing.zip")
            with self.assertRaises(FileExistsError):
                cache.download("example/engine", item, link)
            run.assert_not_called()
            self.assertFalse((work / "missing.zip").exists())

            seen.clear()
            cache.extract(archive, target)
            self.assertEqual(seen, [(["ditto", "-x", "-k", archive, target], {"check": True})])
