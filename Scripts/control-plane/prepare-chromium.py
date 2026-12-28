#!/usr/bin/env python3
"""Verify the pinned Chromium source archive and prepare a new source directory."""

import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import sys
import tarfile
import urllib.request
import zipfile

from chromium_lock import build_configuration, read_source_lock, require_archive_lock
import chromium_fork as fork

REPO = Path(__file__).resolve().parents[2]
ENGINE = REPO / "CrestEngines/Chromium"
# A tarball build: what gclient sets for a checkout that is not a Git tree.
DEPS_VARIABLES = {"host_os": "mac", "host_cpu": "arm64", "checkout_mac": True, "checkout_arm64": True,
                  "non_git_source": True}


def run(args, cwd, guard):
    guard.check()
    fds = (guard.workspace.writer(),) if guard.workspace else ()
    subprocess.run([str(arg) for arg in args], cwd=cwd, check=True, pass_fds=fds)


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


class Preparation:
    """Pin the new source, its staging sibling and the separate download root."""
    def __init__(self, args, lock):
        self.raw = args.source.absolute(), args.downloads.absolute()
        self.source, self.cache = (path.resolve() for path in self.raw)
        self.stage = self.source.with_name(self.source.name + ".partial")
        self.workspace = fork.child_workspace(self.raw[0], REPO, args.workspace_lock_fd,
                                              args.operation_fd, "prepare-chromium.py")
        self.anchors = {}
        self.identity = None
        self.installed = False
        self.lock = lock
        if fork._overlap(REPO, self.source) or fork._overlap(REPO, self.stage):
            raise ValueError("Source and staging must be separate from the checkout")
        if self.workspace:
            if self.raw[1] != self.workspace.downloads or self.cache != self.workspace.downloads:
                raise ValueError("Unexpected managed download directory")
            self.workspace.inspect(reserved=True)
        if any(fork._overlap(base, self.cache) for base in (self.source, self.stage, REPO)):
            raise ValueError("Download cache must be separate from source, staging and checkout")
        self.check()
        self.target(self.cache / Path(lock["chromium"]["sourceArchive"]).name)

    def check(self):
        for raw, path in zip(self.raw, (self.source, self.cache)):
            if raw.resolve() != path or raw.is_symlink():
                raise ValueError(f"Changed or linked preparation path: {raw}")
            if not self.workspace:
                fork.reject_managed(raw)
            for parent in path.parents:
                self.pin(parent)
        self.pin(self.cache)
        expected = self.source if self.installed else self.stage
        for path in (self.source, self.stage):
            if fork._owned(path, directory=True) != (self.identity if path == expected else None):
                raise ValueError(f"Occupied or changed preparation path: {path}")
        if self.workspace:
            self.check_workspace(expected)

    def pin(self, path):
        identity = fork._owned(path, directory=True)
        if self.anchors.get(path, identity) != identity:
            raise ValueError(f"Preparation directory changed: {path}")
        if identity:
            self.anchors[path] = identity

    def check_workspace(self, expected):
        tree = self.workspace
        if (tree.lock != self.lock or read_source_lock(ENGINE / "source.lock.json") != self.lock
                or fork.preparation_key(REPO, self.lock) != tree.key):
            raise ValueError("Preparation lock changed")
        tree.writer()
        if set(tree.directory.iterdir()) != ({expected} if self.identity else set()):
            raise ValueError("Unexpected entry during managed preparation")
        tree._check_peers({tree.directory: self.anchors[tree.directory], self.cache: self.anchors.get(self.cache)},
                          overlays=fork._overlay_names(REPO))

    def target(self, path):
        if not path.is_relative_to(self.cache) or ".." in path.parts or path == self.cache:
            raise ValueError(f"Invalid cache destination: {path}")
        for part in reversed(path.relative_to(self.cache).parents):
            self.pin(self.cache / part)
        fork._owned(path)
        if fork._entry(path.with_name(path.name + ".partial")):
            raise ValueError(f"Inspect interrupted download at {path}")

    def start(self):
        self.check()
        self.stage.mkdir(parents=True)
        self.identity = fork._owned(self.stage, directory=True)
        if not self.identity:
            raise ValueError("Missing staging directory")
        self.check()

    def install(self):
        self.check()
        self.stage.rename(self.source)
        self.installed = True
        self.check()


def fetch(url, destination, sha256, guard):
    """Download `url` once into the shared cache and verify it against its pin."""
    guard.check()
    guard.target(destination)
    if destination.is_file() and digest(destination) == sha256:
        return destination
    destination.parent.mkdir(parents=True, exist_ok=True)
    partial = destination.with_name(destination.name + ".partial")
    with urllib.request.urlopen(url, timeout=300) as response:
        guard.check()
        guard.target(destination)
        with partial.open("xb") as output:
            info = os.fstat(output.fileno())
            shutil.copyfileobj(response, output)
    if digest(partial) != sha256:
        raise SystemExit(f"Downloaded file does not match its pinned digest: {url}")
    guard.check()
    guard.target(partial)
    if fork._owned(partial) != (info.st_dev, info.st_ino):
        raise ValueError("Download staging file changed")
    fork._owned(destination)
    partial.replace(destination)
    return destination


def extract(archive, destination, strip=None):
    """Unpack a tar archive beneath `destination`, refusing members that leave it."""
    root = destination.resolve()
    with tarfile.open(archive) as stream:
        members = []
        for member in stream.getmembers():
            name = Path(member.name)
            if strip is not None:
                if name.parts[:1] != (strip,):
                    raise SystemExit(f"Unexpected archive member outside {strip}: {member.name}")
                name = Path(*name.parts[1:])
                if not name.parts:
                    continue
                member.name = str(name)
            if member.issym() or member.islnk():
                target = (root / name).parent / member.linkname
                if root not in target.resolve().parents and target.resolve() != root:
                    raise SystemExit(f"Archive link leaves its directory: {member.name}")
            if name.is_absolute() or ".." in name.parts:
                raise SystemExit(f"Invalid archive member: {member.name}")
            members.append(member)
        stream.extractall(destination, members=members, filter="tar")


def unzip(archive, destination):
    """Unpack a CIPD package, keeping its file modes and links inside `destination`."""
    root = destination.resolve()
    destination.mkdir(parents=True)
    with zipfile.ZipFile(archive) as stream:
        for item in stream.infolist():
            name = Path(item.filename)
            target = root / name
            if name.is_absolute() or ".." in name.parts or root not in target.parents:
                raise SystemExit(f"Invalid package member: {item.filename}")
            mode = item.external_attr >> 16
            if item.is_dir():
                target.mkdir(parents=True, exist_ok=True)
            elif stat.S_ISLNK(mode):
                link = stream.read(item).decode()
                if root not in (target.parent / link).resolve().parents:
                    raise SystemExit(f"Package link leaves its directory: {item.filename}")
                target.parent.mkdir(parents=True, exist_ok=True)
                target.symlink_to(link)
            else:
                target.parent.mkdir(parents=True, exist_ok=True)
                with stream.open(item) as source, target.open("wb") as output:
                    shutil.copyfileobj(source, output)
                target.chmod(stat.S_IMODE(mode) or 0o644)


def deps_dependencies(source):
    """The Google Storage dependencies DEPS pins, evaluated for this host.

    DEPS belongs to the verified source archive, so each object's digest is
    pinned by the archive's own checksum.
    """
    scope = {}
    exec((source / "DEPS").read_text(), {"Var": lambda name: "{" + name + "}", "Str": str}, scope)

    class Variables(dict):
        def __missing__(self, _):
            return False

    def applies(condition):
        return not condition or bool(eval(condition, {"__builtins__": {}}, Variables(DEPS_VARIABLES)))

    dependencies = {}
    for path, dependency in scope["deps"].items():
        if isinstance(dependency, dict) and dependency.get("dep_type") == "gcs" and applies(dependency.get("condition")):
            objects = [item for item in dependency["objects"] if applies(item.get("condition"))]
            dependencies[path] = (dependency["bucket"], objects)
    return dependencies


def _verify_existing_source(source, lock, parser):
    version = source / "chrome/VERSION"
    if not version.is_file():
        parser.error("No prepared source at that path")
    parts = dict(line.split("=", 1) for line in version.read_text().split())
    if ".".join(parts[name] for name in ("MAJOR", "MINOR", "BUILD", "PATCH")) != lock["chromium"]["version"]:
        parser.error("The prepared source is a different Chromium version")
    print("The prepared source and Crest build patches match the lock.")


def _install_gcs_dependencies(staging, lock, downloads, guard, parser):
    # The archive is exported on Linux: it carries Linux copies of a few
    # toolchain dependencies and none of the Mac toolchains.
    guard.check()
    available = deps_dependencies(staging)
    for path in lock["dependencies"]:
        guard.check()
        if path not in available or not available[path][1]:
            parser.error(f"DEPS no longer pins {path} for this host")
        bucket, objects = available[path]
        destination = staging / path.removeprefix("src/")
        if destination.exists():
            shutil.rmtree(destination)
        destination.mkdir(parents=True)
        for item in objects:
            name = item.get("output_file") or Path(item["object_name"]).name
            cached = fetch(f"https://storage.googleapis.com/{bucket}/{item['object_name']}",
                           downloads / bucket / item["sha256sum"] / name, item["sha256sum"], guard)
            guard.check()
            if tarfile.is_tarfile(cached):
                extract(cached, destination)
            else:
                shutil.copyfile(cached, destination / name)


def _install_cipd_tools(staging, lock, downloads, guard):
    # DEPS names these host tools only by CIPD version tag, so the lock pins
    # each package's instance digest: the build's Python, and the esbuild and
    # TypeScript compilers DevTools and the WebUI use.
    for path, package in lock["cipd"].items():
        # A CIPD instance ID is the package digest, URL-safe Base64 with a
        # suffix naming SHA-256, so the download is addressed by its content.
        instance = base64.urlsafe_b64encode(bytes.fromhex(package["sha256"])).decode().rstrip("=") + "C"
        url = f"https://chrome-infra-packages.appspot.com/dl/{package['package']}/+/{instance}"
        download = fetch(url, downloads / "cipd" / package["sha256"] / "package.zip", package["sha256"], guard)
        guard.check()
        destination = staging / path.removeprefix("src/")
        if destination.exists():
            shutil.rmtree(destination)
        unzip(download, destination)


def _bootstrap_gn(source, flags, guard):
    output = source / "out/CrestBaseline"
    output.mkdir(parents=True)
    guard.check()
    (output / "args.gn").write_text("".join(f"{key}={json.dumps(value)}\n" for key, value in flags.items()))
    guard.check()
    run([sys.executable, source / "tools/gn/bootstrap/bootstrap.py", "-o", "out/CrestBaseline/gn",
         "--skip-generate-buildfiles"], source, guard)
    # Build steps such as V8's metagen run gn where DEPS installs it.
    guard.check()
    (source / "buildtools/mac").mkdir(exist_ok=True)
    guard.check()
    shutil.copy2(output / "gn", source / "buildtools/mac/gn")
    guard.check()
    run([output / "gn", "gen", "out/CrestBaseline", "--fail-on-unused-args"], source, guard)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", required=True, type=Path, help="New directory for the expanded source")
    parser.add_argument("--workspace-lock-fd", type=int, help=argparse.SUPPRESS)
    parser.add_argument("--operation-fd", type=int, help=argparse.SUPPRESS)
    parser.add_argument("--downloads", type=Path, help="Shared download cache; required to prepare")
    parser.add_argument("--verify-only", action="store_true", help="Check the Crest patches the lock pins")
    args = parser.parse_args()
    source = args.source.resolve()
    if source == REPO or REPO in source.parents:
        parser.error("The Chromium source must be outside Crest")
    try:
        lock = read_source_lock(ENGINE / "source.lock.json")
        require_archive_lock(lock)
        flags, _ = build_configuration(lock, "development")
    except (OSError, ValueError) as error:
        parser.error(str(error))
    for relative, expected in lock["crestPatches"].items():
        if digest(ENGINE / relative) != expected:
            parser.error(f"Crest patch changed: {relative}")
    if args.verify_only:
        _verify_existing_source(source, lock, parser)
        return
    if source.exists():
        parser.error("Source directory already exists; use --verify-only or a new directory")
    if args.downloads is None:
        parser.error("Preparation requires --downloads")
    guard = Preparation(args, lock)
    source, downloads = guard.source, guard.cache
    chromium = lock["chromium"]
    archive = fetch(chromium["sourceArchive"], downloads / Path(chromium["sourceArchive"]).name,
                    chromium["sourceArchiveSha256"], guard)
    staging = guard.stage
    guard.start()
    extract(archive, staging, strip=f"chromium-{chromium['version']}")
    _install_gcs_dependencies(staging, lock, downloads, guard, parser)
    _install_cipd_tools(staging, lock, downloads, guard)
    for relative in lock["crestPatches"]:
        guard.check()
        run(["patch", "-p1", "--forward", "--fuzz=0", "--input", ENGINE / relative], staging, guard)
    # Generated build files name their source directory, so the tree takes
    # its final path before GN runs.
    guard.install()
    _bootstrap_gn(source, flags, guard)
    print("Source prepared. Run build-chromium-baseline.py against it.")


if __name__ == "__main__":
    main()
