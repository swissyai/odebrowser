#!/usr/bin/env python3
"""An offline core build uses a content filter that is already present and
otherwise stops with what it needs, never downloading."""

from __future__ import annotations

import importlib.util
import os
import pathlib
import tempfile
import unittest
from unittest import mock


REPOSITORY_ROOT = pathlib.Path(__file__).resolve().parents[2]
SCRIPT = REPOSITORY_ROOT / "Scripts" / "control-plane" / "fetch-content-filter.py"
DEFAULT_CACHE = REPOSITORY_ROOT / "OdeCore" / "artifacts" / "content-filter"


def load_script():
    spec = importlib.util.spec_from_file_location("fetch_content_filter", SCRIPT)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def refuse_network(*_args, **_kwargs):
    raise AssertionError("an offline build reached the network")


class FetchContentFilterOfflineTests(unittest.TestCase):
    def setUp(self) -> None:
        self.script = load_script()
        self.lock = self.script.content_filter.read_lock()

    def test_an_offline_build_without_the_library_says_what_it_needs(self) -> None:
        with tempfile.TemporaryDirectory() as cache, \
                mock.patch.dict(os.environ, {"ODE_CONTENT_FILTER_OFFLINE": "1"}), \
                mock.patch.object(self.script.urllib.request, "urlopen", refuse_network):
            with self.assertRaises(SystemExit) as stopped:
                self.script.published_library("osx-arm64", pathlib.Path(cache), "owner/repository")
        message = str(stopped.exception)
        for needed in (self.lock["archive"], self.lock["sha256"], "ODE_CONTENT_FILTER_CACHE",
                       "ODE_CONTENT_FILTER_FROM_SOURCE"):
            self.assertIn(needed, message)

    @unittest.skipUnless(DEFAULT_CACHE.exists(), "no content filter has been fetched here")
    def test_an_offline_build_uses_the_library_already_present(self) -> None:
        folder = DEFAULT_CACHE / self.lock["key"][:16]
        if not all(self.script.verified(folder / name, digest) for name, digest in self.lock["files"].items()):
            self.skipTest("the content filter here is not the locked one")
        with mock.patch.dict(os.environ, {"ODE_CONTENT_FILTER_OFFLINE": "1"}), \
                mock.patch.object(self.script.urllib.request, "urlopen", refuse_network):
            library = self.script.published_library("osx-arm64", DEFAULT_CACHE, "owner/repository")
        self.assertTrue(library.is_file())


if __name__ == "__main__":
    unittest.main()
