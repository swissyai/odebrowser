"""Ode's maintained Chromium patch fork and persistent build workspace."""
from __future__ import annotations

import contextlib
import fcntl
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import selectors
import shutil
import signal
import stat
import subprocess
import sys
import tarfile
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request

import chromium_engine
import chromium_receipt as receipts
from chromium_lock import (build_configuration, parse_evidence_json, read_source_lock, require_archive_lock,
                           validate_performance_files, validate_profile_name)

REPO = Path(__file__).resolve().parents[2]
ENGINE = Path("CrestEngines/Chromium")
# The directory inside the prepared source that GN generates and Ninja builds.
BUILD_DIRECTORY = "out/CrestBaseline"
# The directory the workspace's Actions runner works in.
RUNNER_WORK = "runner-work"
VERSION = re.compile(r"[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+")
# The source lock fields prepare-chromium.py reads to prepare a source.
PREPARATION_FIELDS = ("chromium", "dependencies", "cipd", "crestPatches")
ARCHIVE = "https://commondatastorage.googleapis.com/chromium-browser-official/chromium-{version}-lite.tar.xz"
CIPD = "https://chrome-infra-packages.appspot.com/prpc/cipd.Repository/ResolveVersion"
# What gclient sets for a source-archive checkout on this host, as
# prepare-chromium.py evaluates it. A DEPS below src is read as part of
# Chromium, not as its own standalone checkout.
DEPS_HOST = {"host_os": "mac", "host_cpu": "arm64", "checkout_mac": True, "checkout_arm64": True,
             "non_git_source": True}
DEPS_EMBEDDED = {"build_with_chromium": True, "dawn_standalone": False}
CIPD_PLATFORM = {"platform": "mac-arm64", "os": "mac", "arch": "arm64"}


def run(*args, cwd=None, capture=False, pass_fds=()):
    return subprocess.run([str(arg) for arg in args], cwd=cwd, check=True,
                          text=True, capture_output=capture, pass_fds=pass_fds).stdout


def sha256(path):
    digest = hashlib.sha256()
    with Path(path).open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def read_json(path):
    return json.loads(Path(path).read_text())


def write_json(path, value):
    path = Path(path)
    _owned(path)
    temporary = path.with_suffix(path.suffix + ".tmp")
    with temporary.open("x") as stream:
        stream.write(json.dumps(value, indent=2) + "\n")
    temporary.replace(path)


def release_version(version):
    if not VERSION.fullmatch(version):
        raise ValueError(f"Not a Chromium version: {version}")
    return tuple(map(int, version.split(".")))


def select_update(current, releases, allow_major=False):
    """The newest release to update to: a fix on the pinned milestone, or a new milestone when allowed."""
    current_version = release_version(current)
    candidates = [version for version in releases
                  if VERSION.fullmatch(version) and release_version(version) > current_version]
    eligible = [version for version in candidates
                if allow_major or release_version(version)[0] == current_version[0]]
    return {
        "current": current,
        "candidate": max(eligible, key=release_version) if eligible else None,
        "latest": max(candidates, key=release_version) if candidates else current,
        "majorReviewRequired": any(release_version(version)[0] > current_version[0] for version in candidates),
    }


def upstream_releases(policy):
    """Chrome's releases on the policy's channel and platform, newest first, from chromiumdash."""
    upstream = policy["upstream"]
    query = urllib.parse.urlencode({"channel": upstream["channel"], "platform": upstream["platform"], "num": 50})
    with urllib.request.urlopen(f"{upstream['releases']}?{query}", timeout=60) as response:
        return [release["version"] for release in json.load(response)]


def preparation_key(repo, lock):
    inputs = {field: lock[field] for field in PREPARATION_FIELDS}
    inputs["prepareScript"] = sha256(repo / "Scripts/control-plane/prepare-chromium.py")
    inputs["lockReader"] = sha256(repo / "Scripts/control-plane/chromium_lock.py")
    return hashlib.sha256(json.dumps(inputs, sort_keys=True).encode()).hexdigest()


def ninja_is_building(processes):
    """Whether `processes`, as `ps -axo comm=,args=` lists them, include a Ninja build of the engine directory."""
    return any("ninja" in line.split()[0] and BUILD_DIRECTORY in line
               for line in processes.splitlines() if line.split())


def validate_workspace(root, repo):
    root, repo = root.expanduser().resolve(), repo.resolve()
    # The Actions runner the workspace hosts checks Ode out under its own
    # work directory, which holds no Chromium source or build output.
    checked_out_by_runner = root / RUNNER_WORK in repo.parents
    if root == repo or repo in root.parents or (root in repo.parents and not checked_out_by_runner):
        raise ValueError("The build workspace must be separate from the Ode checkout")
    if root == Path.home() or root == Path("/"):
        raise ValueError("Choose a dedicated Chromium workspace directory")
    return root


def _entry(path):
    try:
        return path.lstat()
    except FileNotFoundError:
        return None


def _owned(path, *, directory=False):
    info = _entry(path)
    if info is None:
        return None
    if not (stat.S_ISDIR(info.st_mode) if directory else stat.S_ISREG(info.st_mode) and info.st_nlink == 1):
        raise ValueError(f"Expected an unaliased {'directory' if directory else 'file'} at {path}")
    return info.st_dev, info.st_ino


def _overlap(left, right):
    # A differently cased spelling may refer to the same directory on macOS.
    left, right = Path(str(left).casefold()), Path(str(right).casefold())
    return left == right or left in right.parents or right in left.parents


def _existing_parent(path):
    while _entry(path) is None:
        path = path.parent
    return path


def _resolve_existing(path):
    try:
        return path.resolve(strict=True)
    except RuntimeError as error:  # Symlink loops before Python 3.13.
        raise ValueError(f"Cannot resolve {path}: {error}") from error


def _host_relative(name):
    relative = Path(name)
    if (not relative.parts or relative.is_absolute() or ".." in relative.parts
            or str(relative) != name or relative.parts[0].casefold() == "out"):
        raise ValueError(f"Invalid host destination: {name}")
    return relative


def _host_target(source, name):
    relative = _host_relative(name)
    target = source / relative
    for parent in reversed(relative.parents):
        _owned(source / parent, directory=True)
    _owned(target)
    return target


def _overlay_names(repo):
    overlay = repo / ENGINE / "Overlay"
    return {p.relative_to(overlay).as_posix() for p in overlay.rglob("*") if p.is_file()}


def _peer_paths(peer, known):
    # Check the managed entries themselves before reading the host record.
    yield peer
    yield peer / "src.partial"
    yield from _metadata(peer, ("prepared.json", "host.json", *receipts.NAMES))
    for path, _ in _source_paths(peer / "src"):
        yield path
    # Only named destinations and their ancestors, never a Chromium tree walk.
    record = peer / "host.json"
    recorded = set()
    if _owned(record):
        evidence = parse_evidence_json(record.read_bytes(), str(record))
        if not isinstance(evidence, dict) or not isinstance(evidence.get("overlay", {}), dict):
            raise ValueError(f"Invalid host overlay record: {record}")
        if not isinstance(evidence.get("inputs", {}), dict):
            raise ValueError(f"Invalid host input record: {record}")
        recorded.update(evidence.get("overlay", {}))
        recorded.update(evidence.get("inputs", {}))
    paths = set()
    for name in known | recorded:
        relative = _host_relative(name)
        paths.update(peer / "src" / part for part in (relative, *relative.parents))
    yield from paths


def _host_names(inputs, overlay):
    # apply-chromium-host.py also copies these headers outside Overlay.
    destinations = set(overlay) | set(inputs)
    destinations.update("chrome/browser/ui/crest/" + name for name in
                        ("CrestChromiumHost.h", "crest_content_filter.h", "crest_core.h",
                         "crest_app.h", "crest_engine.h", "crest_engine_contract.h"))
    return destinations


def check_host_targets(source, inputs, overlay):
    for name in _host_names(inputs, overlay):
        _host_target(source, name)


def _cache_target(path):
    _owned(path.parent, directory=True)
    _owned(path)
    if _owned(path.with_name(path.name + ".partial")):
        raise ValueError(f"Inspect interrupted download at {path}")


def _metadata(directory, names):
    for name in names:
        yield directory / name
        yield directory / (name + ".tmp")


def _source_paths(source):
    output = source / BUILD_DIRECTORY
    for path in (source, source / "out", output, output / "xcode_links", output / "xcode_links/crest",
                 output / "Chromium.app", output / "Chromium.app/Contents", output / "Chromium.app/Contents/MacOS"):
        yield path, True
    for name in ("gn", "args.gn", "build.ninja", ".ninja_log", ".ninja_deps", "Chromium.app/Contents/Info.plist",
                 "Chromium.app/Contents/MacOS/Chromium"):
        yield output / name, False


def _source_identity(source, protected):
    entries = {path: _owned(path, directory=directory) for path, directory in _source_paths(source)}
    protected.update(entries)
    output = source / BUILD_DIRECTORY
    required = (source, source / "out", output, output / "gn", output / "args.gn")
    if not all(entries[path] for path in required):
        raise ValueError(f"Incomplete prepared output at {output}")
    return entries[source], entries[source / "out"], entries[output]


def _managed_path(path):
    return any(parent.parent.name.casefold() == "sources" and re.fullmatch("[0-9a-f]{20}", parent.name, re.I)
               for parent in (path, *path.parents))


def reject_managed(path):
    """Standalone writers must stay outside every recognizable workspace."""
    for candidate in (path.absolute(), path.resolve()):
        if _managed_path(candidate) or any(
                _entry(parent / name) for parent in (candidate, *candidate.parents)
                for name in (".crest-build.lock", "prepared.json", "prepared.json.tmp", "host.json",
                             *receipts.NAMES, *(n + ".tmp" for n in receipts.NAMES))):
            raise ValueError(f"Use the managed Chromium command for {path}")


_held_locks = {}
_operations = {}


def writer_fds(fd):
    """Direct mutating tools retain the lock, never the wrapper's operation pipe."""
    return () if fd is None else (fd,)


@contextlib.contextmanager
def _handoff(name, ticket):
    # Only the launching parent keeps the write end, for exactly one run().
    reader, writer = os.pipe()
    try:
        payload = name.encode() + b"\0" + ticket
        if os.write(writer, payload) != len(payload):
            raise ValueError("Incomplete operation handoff")
        yield reader
    finally:
        os.close(writer)
        os.close(reader)


def child_workspace(source, repo, fd, operation_fd=None, name=None):
    """Accept only the exact preparation and a descriptor holding its workspace lock."""
    if fd is None:
        if operation_fd is not None:
            raise ValueError("Unexpected operation descriptor")
        reject_managed(source)
        return None
    tree = Workspace(source.resolve().parents[2], repo)
    if source.absolute() != tree.source or source.resolve() != tree.source:
        raise ValueError("Unexpected managed source")
    held = os.fstat(fd)
    tree.bind_lock((held.st_dev, held.st_ino))
    os.set_inheritable(fd, False)
    tree.child_fd = fd
    tree.operation = object()
    tree.writer()
    if operation_fd is None or not stat.S_ISFIFO(os.fstat(operation_fd).st_mode):
        raise ValueError("Missing live operation pipe")
    os.set_inheritable(operation_fd, False)
    os.set_blocking(operation_fd, False)
    tree.pipe = operation_fd, os.fstat(operation_fd)
    command, separator, ticket = os.read(operation_fd, 256).partition(b"\0")
    if (not separator or command.decode() != name
            or len(ticket) != (0 if name == "prepare-chromium.py" else 32)):
        raise ValueError("Wrong operation handoff")
    tree.ticket = ticket
    tree.writer()
    return tree


@contextlib.contextmanager
def exclusive_workspace(root):
    present = _owned(root, directory=True)
    _owned(root / ".crest-build.lock")
    if not present:
        root.mkdir(parents=True, exist_ok=True)
    lock = root / ".crest-build.lock"
    with open(lock, "a+", opener=lambda path, flags: os.open(path, flags | os.O_NOFOLLOW)) as stream:
        try:
            fcntl.flock(stream, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise ValueError(f"Another Chromium operation owns {root}") from None
        try:
            held = os.fstat(stream.fileno())
            if not os.path.samestat(held, lock.lstat()):
                raise ValueError(f"Workspace lock changed: {lock}")
            _held_locks[root] = stream.fileno()
            _operations[root] = object()
            yield held.st_dev, held.st_ino
        finally:
            # LOCK_UN would also release inherited copies held by an active tool.
            _operations.pop(root, None)
            _held_locks.pop(root, None)


def mutation_guard(args, repo, name):
    """Direct tools can mutate unmanaged trees. Managed tools must join a live build."""
    tree = child_workspace(args.source, repo, args.workspace_lock_fd, args.operation_fd, name)
    if tree:
        if not args.build_generation:
            raise ValueError("Missing build generation")
        tree.attempt = receipts.Attempt(tree, args.build_generation)
        return tree.require_write
    if args.build_generation:
        raise ValueError("Unexpected build generation")
    source = args.source.resolve(strict=True)
    anchors = {}

    def recheck():
        reject_managed(args.source)
        if args.source.resolve(strict=True) != source:
            raise ValueError("Standalone source changed")
        for path, directory in _source_paths(source):
            current = _owned(path, directory=directory)
            if directory and current != anchors.setdefault(path, current) and anchors[path] is not None:
                raise ValueError(f"Standalone directory changed: {path}")
            if directory and current:
                anchors[path] = current

    recheck()
    return recheck


def restore_host_base(source, previous, desired, *, writer=None):
    # A legacy build may already have installed the desired reviewed patch
    # without updating our marker. Accept that exact state, but no local edits.
    target_states = {name: set(hashes.values()) for name, hashes in desired.items()}
    target_states.update({name: {hashes["before"]} for name, hashes in previous["inputs"].items()
                          if name not in desired})
    if all((source / name).is_file() and sha256(source / name) in hashes
           for name, hashes in target_states.items()):
        return
    for name, hashes in previous["inputs"].items():
        if not (source / name).is_file() or sha256(source / name) != hashes["after"]:
            raise ValueError(f"Locally modified host source: {name}")
    subprocess.run(["patch", "--batch", "--fuzz=0", "-R", "-p1"],
                   input=chromium_engine.reversed_patch(previous["patch"]), cwd=source, text=True, check=True,
                   pass_fds=(writer(),) if writer else ())


class Workspace:
    def __init__(self, root, repo=REPO, *, lock=None, update=None):
        # Resolve system aliases such as /tmp, but never silently create the
        # target of a dangling workspace link or enter a managed source via it.
        raw = root.expanduser().absolute()
        _resolve_existing(_existing_parent(raw))
        if _managed_path(raw):
            raise ValueError(f"Invalid managed workspace root: {raw}")
        self.root = validate_workspace(root, repo)
        self.repo = repo
        self.lock = read_source_lock(repo / ENGINE / "source.lock.json") if lock is None else lock
        require_archive_lock(self.lock)
        self.key = preparation_key(repo, self.lock)
        self.directory = self.root / "sources" / self.key[:20]
        self.source = self.directory / "src"
        self.downloads = self.root / "downloads"
        self._identity = None
        self._anchors = update.current._anchors if update else {}
        self._update = update
        self.attempt = None
        self.child_fd = None
        self.operation = None
        self.pipe = None
        self.ticket = None
        self.expired = False

    def bind_lock(self, identity):
        path = self.root / ".crest-build.lock"
        if self._anchors.setdefault(path, identity) != identity or _owned(path) != identity:
            raise ValueError(f"Workspace lock changed: {path}")

    def _is_peer_candidate(self, peer, include_current):
        if peer == self.directory and not include_current:
            return False
        if re.fullmatch("[0-9a-f]{20}", peer.name, re.I):
            return True
        info = peer.lstat()
        return stat.S_ISDIR(info.st_mode) and any(
            _entry(peer / name) for name in ("prepared.json", "host.json", *receipts.NAMES))

    def _verify_peer_entry(self, peer, path, protected):
        if peer == self.directory and path in protected:
            return
        info = _entry(path)
        if info is None:
            return
        if stat.S_ISLNK(info.st_mode):
            target = _resolve_existing(path)
            if any(_overlap(target, base) for base in protected):
                raise ValueError(f"Managed alias {path} overlaps a protected path at {target}")
            info = target.stat()
        if (info.st_dev, info.st_ino) in protected.values():
            raise ValueError(f"Shared managed entry at {path}")

    def _check_peers(self, protected, *, include_current=False, overlays):
        # Inspect only managed boundaries. In particular, do not walk Chromium
        # or treat the SDK aliases beneath xcode_links/crest as owned files.
        sources = self.directory.parent
        if not _owned(sources, directory=True):
            return
        path = self.repo / ENGINE / "host-inputs.json"
        inputs = parse_evidence_json(path.read_bytes(), str(path)) if _owned(path) else {}
        if not isinstance(inputs, dict):
            raise ValueError(f"Invalid host inputs: {path}")
        known = _host_names(inputs, overlays)
        for peer in sources.iterdir():
            if not self._is_peer_candidate(peer, include_current):
                continue
            for entry_path in _peer_paths(peer, known):
                self._verify_peer_entry(peer, entry_path, protected)

    def _recheck_anchors(self):
        # Recheck both preparations' previously seen anchors, even on rollback
        # when the candidate may have stopped before publishing a marker.
        anchors = (self.root, self.directory.parent, self.directory, self.root / ".crest-build.lock")
        for path in dict.fromkeys((*anchors, *self._anchors)):
            current = _owned(path, directory=path != self.root / ".crest-build.lock")
            if path in self._anchors and self._anchors[path] != current:
                raise ValueError(f"Workspace entry changed during operation: {path}")
            if current is not None:
                self._anchors[path] = current

    def _collect_protected(self, *, unpublished, staged):
        protected = {path: self._anchors.get(path) for path in (self.directory, self.root / ".crest-build.lock")}
        for cache in (self.downloads, self.root / "profiles", self.root / "scratch"):
            protected[cache] = _owned(cache, directory=True)
        _cache_target(self.downloads / Path(self.lock["chromium"]["sourceArchive"]).name)
        for path in [*_metadata(self.root, ("adoption.json", "last-build.json")),
                     *_metadata(self.directory, ("host.json", "prepared.json", *receipts.NAMES))]:
            protected[path] = _owned(path)
            if staged and staged[0] == path:
                if protected[path] != staged[1] or path.read_bytes() != staged[2]:
                    raise ValueError("Staged build evidence changed")
            elif path.suffix == ".tmp" and protected[path]:
                raise ValueError(f"Inspect interrupted metadata write at {path}")
        if unpublished and any(protected[self.directory / name] for name in receipts.NAMES):
            raise ValueError("Unexpected build evidence in fresh destination")
        if _entry(self.directory / "src.partial") is not None:
            raise ValueError(f"Inspect incomplete preparation at {self.directory}")
        return protected

    def _inspect_destination(self, protected, *, reserved, unpublished):
        marker = self.directory / "prepared.json"
        if (reserved or unpublished) and not protected[self.directory]:
            raise ValueError(f"Lost destination at {self.directory}")
        if not protected[self.directory]:
            return None
        if reserved or unpublished:
            if protected[marker] or (reserved and any(self.directory.iterdir())):
                raise ValueError(f"Occupied destination at {self.directory}")
        else:
            if not protected[marker]:
                raise ValueError(f"Missing ownership marker at {self.directory}")
            evidence = parse_evidence_json(marker.read_bytes(), str(marker))
            if not isinstance(evidence, dict) or evidence.get("preparationKey") != self.key:
                raise ValueError(f"Conflicting preparation key at {marker}")
        if reserved:
            return None
        identity = _source_identity(self.source, protected)
        for path in (self.source, self.source / "out", self.source / BUILD_DIRECTORY):
            self._anchors.setdefault(path, protected[path])
        return identity

    def inspect(self, *, adopting=None, reserved=False, unpublished=False, candidate=False, overlays=None, staged=None):
        """Check both owners of a possible alias, even when our own path is real.

        Only the writer which just reserved a fresh directory may inspect it
        before publishing prepared.json. Never infer ownership from a prefix.
        """
        if self._update is not None:
            self._update.validate()
        lock = self.lock if candidate else read_source_lock(self.repo / ENGINE / "source.lock.json")
        if preparation_key(self.repo, lock) != self.key:
            raise ValueError("Preparation inputs changed during this operation")
        if _managed_path(self.root) or self.root.resolve(strict=False) != self.root:
            raise ValueError(f"Invalid managed workspace root: {self.root}")
        self._recheck_anchors()
        protected = self._collect_protected(unpublished=unpublished, staged=staged)
        incoming = None
        if adopting is not None:
            if protected[self.directory] and not reserved:
                raise ValueError(f"Adoption destination already exists: {self.directory}")
            incoming = _source_identity(adopting, protected)
        identity = self._inspect_destination(protected, reserved=reserved, unpublished=unpublished)
        self._check_peers(protected, overlays=_overlay_names(self.repo) if overlays is None else overlays)
        if self._identity is not None and self._identity != identity:
            raise ValueError(f"Prepared directories changed at {self.directory}")
        self._identity = identity
        if self.operation is not None or self.root in _operations:
            self.writer()
        return incoming if adopting is not None else identity

    def adoption_source(self, supplied, *, reserved=False):
        raw = supplied.expanduser().absolute()
        if not _owned(raw, directory=True):
            raise ValueError(f"Missing adoption source: {raw}")
        source = _resolve_existing(raw)
        for path in (raw, source):
            if _managed_path(path) or any(_overlap(path, base) for base in (self.root, self.repo.resolve())):
                raise ValueError(f"Adopt only an unmanaged source separate from the workspace and checkout: {path}")
            reject_managed(path)
            for marker in _metadata(path.parent, ("prepared.json", "host.json", *receipts.NAMES)):
                if _entry(marker) is not None:
                    raise ValueError(f"Possible managed owner at {marker}")
        identity = self.inspect(adopting=source, reserved=reserved)
        parent = _existing_parent(self.directory)
        if parent.stat().st_dev != identity[0][0]:
            raise ValueError("Adoption requires a source on the same volume")
        return source, identity

    def writer(self):
        if self.expired:
            raise ValueError("Expired workspace lock operation")
        try:
            return self._writer()
        except (OSError, ValueError):
            self.expired = True
            raise

    def _writer(self):
        fd = self.child_fd if self.child_fd is not None else _held_locks.get(self.root)
        if self.child_fd is None:
            current = _operations.get(self.root)
            if current is None or (self.operation is not None and self.operation is not current):
                raise ValueError("Missing or expired workspace lock operation")
            self.operation = current
        held = os.fstat(fd)
        self.bind_lock((held.st_dev, held.st_ino))
        # An independent shared probe must be excluded. Only then confirm this
        # open description is the exclusive holder, not an unrelated rival.
        with (self.root / ".crest-build.lock").open("rb") as probe:
            if not os.path.samestat(held, os.fstat(probe.fileno())):
                raise ValueError("Workspace lock changed")
            try:
                fcntl.flock(probe, fcntl.LOCK_SH | fcntl.LOCK_NB)
            except BlockingIOError:
                try:
                    fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                except BlockingIOError:
                    raise ValueError("Another writer owns the lock") from None
            else:
                raise ValueError("Managed writer requires a held workspace lock")
        if self.pipe is not None:
            reader, original = self.pipe
            if not os.path.samestat(original, os.fstat(reader)) or os.get_blocking(reader):
                raise ValueError("Changed operation descriptor")
            try:
                os.read(reader, 1)
            except BlockingIOError:
                pass  # Empty, with the original parent still holding the writer.
            else:
                raise ValueError("Expired operation handoff")
        return fd

    def evidence(self, staged=None):
        self.writer()
        if not self.inspect(staged=staged):
            raise ValueError("Missing prepared workspace")
        if receipts.encode(read_source_lock(self.repo / ENGINE / "source.lock.json")) != receipts.encode(self.lock):
            raise ValueError("Source lock changed during build")
        protected = {p: _owned(p) for p in _metadata(self.directory, receipts.NAMES)}
        self._check_peers(protected, include_current=True, overlays=_overlay_names(self.repo))
        state = {name: (protected[p], p.read_bytes() if protected[p] else None)
                 for name in receipts.NAMES for p in (self.directory / name,)}
        if any(_owned(path) != identity for path, identity in protected.items()):
            raise ValueError("Build evidence changed during ownership checks")
        self.writer()
        return state

    def write_evidence(self, name, data, expected, before_replace):
        if name not in receipts.NAMES or self.evidence() != expected:
            raise ValueError("Build evidence changed before write")
        destination = self.directory / name
        temporary = destination.with_suffix(".json.tmp")
        with temporary.open("xb") as stream:
            info = os.fstat(stream.fileno())
            identity = (info.st_dev, info.st_ino)
            stream.write(data)
            stream.flush()
            os.fsync(stream.fileno())
        if self.evidence((temporary, identity, data)) != expected:
            raise ValueError("Build evidence changed before replacement")
        before_replace()
        if self.evidence((temporary, identity, data)) != expected:
            raise ValueError("Build evidence changed during final validation")
        if _owned(temporary) != identity or temporary.read_bytes() != data:
            raise ValueError("Staged build evidence changed")
        self.writer()
        temporary.replace(destination)
        return identity

    def require_write(self, *, overlays=None):
        self.require_prepared(overlays=overlays)
        if self.attempt is None:
            raise ValueError("No active build generation")
        self.attempt.check()

    def script(self, name, *args, capture=False):
        preparing = name == "prepare-chromium.py" and "--verify-only" not in args
        script = self.repo / "Scripts/control-plane" / name
        if preparing or "--apply" in args or name in ("configure-chromium.py", "build-chromium-baseline.py"):
            fd = self.writer()
            ticket = b""
            if not preparing:
                self.require_write()
                ticket = self.attempt.ticket
                args = (*args, "--build-generation", self.attempt.active["generation"])
            with _handoff(name, ticket) as reader:
                return run(sys.executable, script, *args, "--workspace-lock-fd", fd, "--operation-fd", reader,
                           capture=capture, pass_fds=(fd, reader))
        return run(sys.executable, script, *args, capture=capture)

    def check_moved(self, identity, previous):
        self.inspect(unpublished=True)
        if self._identity != identity or _resolve_existing(previous.parent) != previous.parent:
            raise ValueError(f"Adopted source changed at {self.source}")

    def prepare(self):
        marker = self.directory / "prepared.json"
        if self.inspect():
            self.script("prepare-chromium.py", "--source", self.source, "--verify-only")
            self.inspect()
        else:
            parent = _existing_parent(self.directory.parent)
            if shutil.disk_usage(parent).free < 50 * 1024**3:
                raise ValueError("A fresh Chromium source preparation needs at least 50 GiB free; existing builds are retained")
            self.inspect()
            self.directory.mkdir(parents=True)
            self.inspect(reserved=True)
            self.script("prepare-chromium.py", "--source", self.source, "--downloads", self.downloads)
            self.inspect(unpublished=True)
            write_json(marker, {"preparationKey": self.key})

    def require_prepared(self, *, overlays=None):
        if not self.inspect(overlays=overlays):
            raise ValueError(f"Missing prepared workspace at {self.directory}")

    def apply_host(self):
        self.inspect()
        if ninja_is_building(run("ps", "-axo", "comm=,args=", capture=True)):
            raise ValueError("Wait for the active Chromium build before changing the host")
        self.require_prepared()
        installed = self.directory / "host.json"
        patch = chromium_engine.host_patch(self.repo)
        inputs = read_json(self.repo / ENGINE / "host-inputs.json")
        current_files = _overlay_names(self.repo)
        check_host_targets(self.source, inputs, current_files)
        known = current_files.copy()
        if installed.exists():
            previous = parse_evidence_json(installed.read_bytes(), str(installed))
            if not isinstance(previous, dict) or not isinstance(previous.get("overlay", {}), dict):
                raise ValueError(f"Invalid host overlay record: {installed}")
            known.update(previous.get("overlay", {}))
            previous_paths = {name for name, _ in chromium_engine.patch_sections(previous["patch"])}
            for name in previous_paths | set(previous["inputs"]) | set(previous.get("overlay", {})):
                _host_target(self.source, name)
            self.require_write(overlays=known)
            if previous["patch"] != patch:
                def reverse_writer():
                    self.require_write(overlays=known)
                    return self.writer()
                restore_host_base(self.source, previous, inputs, writer=reverse_writer)
            for name, checksum in previous.get("overlay", {}).items():
                if name not in current_files:
                    destination = _host_target(self.source, name)
                    if sha256(destination) != checksum:
                        raise ValueError(f"Locally modified removed overlay: {name}")
                    self.require_write(overlays=known)
                    _host_target(self.source, name).unlink()
        check_host_targets(self.source, inputs, current_files)
        self.require_write(overlays=known)
        self.script("apply-chromium-host.py", "--source", self.source, "--apply")
        overlay = {p.relative_to(self.repo / ENGINE / "Overlay").as_posix(): sha256(p)
                   for p in (self.repo / ENGINE / "Overlay").rglob("*") if p.is_file()}
        self.require_write()
        write_json(installed, {"patch": patch, "inputs": inputs, "overlay": overlay})

    def build(self, sdk, ninja, jobs, reserve):
        _, inputs = build_configuration(self.lock, "performance")
        _cache_target(self.root / "profiles" / inputs["pgoProfile"])
        self.prepare()
        self.attempt = receipts.Attempt(self)
        try:
            self.compile(sdk, ninja, jobs, reserve, inputs)
            self.require_write()
            return self.attempt.finish(self.current_commit,
                                       lambda: smoke_engine(self.source, self.root, self.lock["chromium"]["version"]),
                                       sdk, performance_configuration_matches)
        finally:
            self.attempt.ticket = None
            self.attempt = None

    def current_commit(self):
        return run("git", "-C", self.repo, "rev-parse", "HEAD", capture=True).strip()

    def compile(self, sdk, ninja, jobs, reserve, inputs):
        self.apply_host()
        self.require_write()
        profile = download_profile(self.root, inputs, revalidate=self.require_write)
        self.require_write()
        if performance_configuration_matches(self.source, self.lock, sdk):
            # Preserve equivalent absolute paths in an adopted build. Rewriting its
            # PGO path alone invalidates every compile command in Ninja.
            self.require_write()
            run(self.source / BUILD_DIRECTORY / "gn", "gen", BUILD_DIRECTORY, "--fail-on-unused-args",
                cwd=self.source, pass_fds=(self.writer(),))
        else:
            self.require_write()
            self.script("configure-chromium.py", "--source", self.source, "--configuration", "performance",
                        "--sdk", sdk, "--pgo-profile", profile)
        self.require_write()
        if not performance_configuration_matches(self.source, self.lock, sdk):
            raise ValueError("GN arguments contain unpinned overrides; review args.gn before building a published engine")
        arguments = self.source / BUILD_DIRECTORY / "args.gn"
        configured = sha256(arguments)
        self.require_write()
        self.script("build-chromium-baseline.py", "--source", self.source, "--ninja", ninja,
                    "--jobs", jobs, "--min-free-gib", reserve)
        self.require_write()
        if sha256(arguments) != configured:
            raise ValueError("GN arguments changed during compilation")


def smoke_engine(source, workspace, version):
    browser = source / BUILD_DIRECTORY / "Chromium.app/Contents/MacOS/Chromium"
    with (browser.parent.parent / "Info.plist").open("rb") as stream:
        actual = plistlib.load(stream)["CFBundleShortVersionString"]
    if version != actual:
        raise ValueError(f"Built engine reports an unexpected version: {actual}")
    scratch = workspace / "scratch"
    scratch.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="smoke-", dir=scratch) as profile:
        page = "data:text/html,<script>document.title='crest-'+(6*7)</script>"
        process = subprocess.Popen([str(browser), "--headless", "--disable-gpu", "--disable-background-networking",
            "--disable-features=MacAppCodeSignClone",
            "--no-first-run", "--no-default-browser-check", "--timeout=10000",
            f"--user-data-dir={profile}", "--dump-dom", page], stdout=subprocess.PIPE,
            stderr=subprocess.PIPE, start_new_session=True)
        output, errors = bytearray(), bytearray()
        try:
            deadline = time.monotonic() + 30
            with selectors.DefaultSelector() as selector:
                selector.register(process.stdout, selectors.EVENT_READ, output)
                selector.register(process.stderr, selectors.EVENT_READ, errors)
                while b"<title>crest-42</title>" not in output and time.monotonic() < deadline:
                    events = selector.select(timeout=min(1, max(0, deadline - time.monotonic())))
                    for key, _ in events:
                        data = os.read(key.fileobj.fileno(), 65536)
                        if data:
                            key.data.extend(data)
                        else:
                            selector.unregister(key.fileobj)
                    if not selector.get_map():
                        break
            if b"<title>crest-42</title>" not in output:
                raise ValueError(f"Engine JavaScript smoke check failed: {errors[-2000:].decode(errors='replace')}")
        finally:
            # macOS helpers can keep output pipes open after dump-dom completes.
            # This checks rendering, then explicitly closes only its own process group.
            try:
                os.killpg(process.pid, signal.SIGTERM)
            except ProcessLookupError:
                pass
            if process.poll() is None:
                try:
                    process.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    os.killpg(process.pid, signal.SIGKILL)
                    process.wait()


def performance_configuration_matches(source, lock, sdk=None):
    def assignments(text):
        values = {}
        for line in text.splitlines():
            if not line.strip() or line.lstrip().startswith("#"):
                continue
            match = re.fullmatch(r"\s*(\w+)\s*=\s*(.+?)\s*", line)
            if not match or match[1] in values:
                raise ValueError("Unsupported or duplicate GN argument")
            values[match[1]] = json.loads(match[2])
        return values

    try:
        expected_flags, expected = build_configuration(lock, "performance")
        values = assignments((source / BUILD_DIRECTORY / "args.gn").read_text())
        selected_sdk = values.pop("mac_sdk_path", None)
        profile_name = values.pop("pgo_data_path", None)
        if values != expected_flags or any(type(v) is not type(expected_flags[k]) for k, v in values.items()):
            return False
        if not isinstance(selected_sdk, str) or not selected_sdk.startswith("//"):
            return False
        sdk_path = (source / selected_sdk[2:]).resolve()
        if sdk is not None and sdk_path != sdk.resolve():
            return False
        if not isinstance(profile_name, str) or not Path(profile_name).is_absolute():
            return False
        validate_performance_files(source, sdk_path, Path(profile_name), expected)
        return True
    except (ValueError, OSError):
        return False


def download(url, destination, checksum, revalidate):
    _cache_target(destination)
    previous = _owned(destination)
    revalidate()
    destination.parent.mkdir(parents=True, exist_ok=True)
    parent = _owned(destination.parent, directory=True)
    partial = destination.with_suffix(destination.suffix + ".partial")

    def check():
        revalidate()
        if (_owned(destination.parent, directory=True) != parent or not parent
                or _owned(destination) != previous):
            raise ValueError("Download destination changed")

    with urllib.request.urlopen(url, timeout=120) as response:
        check()
        with partial.open("xb") as output:
            info = os.fstat(output.fileno())
            shutil.copyfileobj(response, output)
    if _owned(partial) != (info.st_dev, info.st_ino) or (checksum is not None and sha256(partial) != checksum):
        raise ValueError("Interrupted or invalid download")
    check()
    if _owned(partial) != (info.st_dev, info.st_ino):
        raise ValueError("Download staging file changed")
    partial.replace(destination)


def download_profile(root, inputs, *, revalidate=lambda: None):
    name = inputs["pgoProfile"]
    if Path(name).name != name or not re.fullmatch(r"[A-Za-z0-9.-]+\.profdata", name):
        raise ValueError("Invalid PGO profile name")
    profile = root / "profiles" / name
    _cache_target(profile)
    if not profile.exists():
        download(f"https://storage.googleapis.com/chromium-optimization-profiles/pgo_profiles/{name}",
                 profile, inputs.get("pgoSHA256"), revalidate)
    if inputs.get("pgoSHA256") and sha256(profile) != inputs["pgoSHA256"]:
        raise ValueError("PGO checksum differs from source.lock.json")
    return profile


def refresh_host_inputs(repo, source, installed=None, *, publish=write_json):
    """Check the host patches apply without fuzz before pinning new upstream bytes."""
    host = repo / ENGINE
    patch = chromium_engine.host_patch(repo)
    names = list(dict.fromkeys(name for name, _ in chromium_engine.patch_sections(patch)))
    if not names:
        raise ValueError("The host patches change no files")
    hashes = {}
    with tempfile.TemporaryDirectory(prefix="host-refresh-") as temporary:
        root = Path(temporary)
        previous = read_json(installed) if installed and installed.exists() else None
        copied_names = set(names) | (set(previous["inputs"]) if previous else set())
        for name in copied_names:
            relative = Path(name)
            if relative.is_absolute() or ".." in relative.parts:
                raise ValueError("Invalid path in host patch")
            destination = root / relative
            destination.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(source / relative, destination)
        if previous:
            for name, expected in previous["inputs"].items():
                if sha256(root / name) != expected["after"]:
                    raise ValueError(f"Existing update workspace has a modified host: {name}")
            # A retried update may already have its host installed. Reconstruct
            # pristine inputs in the temporary copy, leaving the live build intact.
            subprocess.run(["patch", "--batch", "--fuzz=0", "-R", "-p1"],
                           input=chromium_engine.reversed_patch(previous["patch"]), cwd=root, text=True, check=True)
        for name in names:
            hashes[name] = {"before": sha256(root / name)}
        subprocess.run(["patch", "--batch", "--fuzz=0", "--forward", "-p1"], input=patch, cwd=root, text=True, check=True)
        for name in names:
            hashes[name]["after"] = sha256(root / name)
    publish(host / "host-inputs.json", hashes)


def resolve_cipd(package, version):
    """The SHA-256 instance digest CIPD holds for `package` at `version`."""
    request = urllib.request.Request(CIPD, data=json.dumps({"package": package, "version": version}).encode(),
                                     headers={"Content-Type": "application/json", "Accept": "application/json"})
    with urllib.request.urlopen(request, timeout=60) as response:
        # pRPC prefixes its JSON with an anti-XSSI line.
        instance = json.loads(response.read().decode().split("\n", 1)[1])["instance"]
    if instance["hashAlgo"] != "SHA256":
        raise ValueError(f"CIPD returned an unexpected digest for {package}")
    return instance["hexDigest"]


def deps_cipd(deps_text, directory):
    """{checkout path: [(package, version, version file)]} for the CIPD packages a DEPS file pins on this host.

    `directory` is where the DEPS file sits in the checkout, such as "src/". An
    entry whose condition is false on this host, such as an Android one, is not
    part of this build. A version kept in a file comes back as that file's
    checkout path, with no version, for the caller to read; any other form is
    an error rather than a package left out.
    """
    scope = {}
    exec(deps_text, {"Var": lambda name: "{" + name + "}", "Str": str}, scope)
    variables = {**scope.get("vars", {}), **DEPS_HOST, **(DEPS_EMBEDDED if directory != "src/" else {})}

    class Variables(dict):
        def __missing__(self, _):
            return False

    def applies(condition):
        return not condition or bool(eval(condition, {"__builtins__": {}}, Variables(variables)))

    def expand(text):
        text = re.sub(r"\$\{\{(\w+)\}\}", lambda match: CIPD_PLATFORM[match.group(1)], text)
        return re.sub(r"\{(\w+)\}", lambda match: str(variables[match.group(1)]), text)

    prefix = directory if scope.get("use_relative_paths") else ""
    packages = {}
    for path, dependency in scope["deps"].items():
        if not isinstance(dependency, dict) or dependency.get("dep_type") != "cipd":
            continue
        if not applies(dependency.get("condition")):
            continue
        for item in dependency["packages"]:
            if "version" in item:
                pinned = (expand(item["version"]), None)
            elif "version_file" in item:
                pinned = (None, directory + item["version_file"])
            else:
                raise ValueError(f"DEPS pins {prefix + path} in a form Ode does not read: {sorted(item)}")
            packages.setdefault(prefix + path, []).append((expand(item["package"]), *pinned))
    return packages


def archive_files(archive, version, paths):
    """{checkout path: text} for files under src in the Chromium source archive."""
    wanted = {f"chromium-{version}/{path.removeprefix('src/')}": path for path in paths}
    found = {}
    with tarfile.open(archive) as stream:
        for member in stream:
            if member.name in wanted and member.isfile():
                found[wanted[member.name]] = stream.extractfile(member).read().decode()
                if len(found) == len(wanted):
                    break
    if missing := sorted(set(paths) - set(found)):
        raise ValueError(f"The source archive is missing {', '.join(missing)}")
    return found


def validate_update(lock, version):
    """Reject unsupported inputs before requesting release or archive metadata."""
    require_archive_lock(lock)
    build_configuration(lock, "performance")
    if "architectures" in lock:
        raise ValueError("Automatic refresh only supports flat locks. Review all architecture profiles together.")
    if release_version(version) <= release_version(lock["chromium"]["version"]):
        raise ValueError("Upstream updates must advance the pinned release")


def _fetch_archive_manifest(url, version):
    try:
        with urllib.request.urlopen(url + ".hashes", timeout=120) as response:
            manifest = response.read().decode()
    except urllib.error.HTTPError as error:
        raise ValueError(f"Chromium has not published the {version} source archive yet") from error
    checksums = re.findall(r"^sha256\s+([a-f0-9]{64})\s+(\S+)\s*$", manifest, re.MULTILINE)
    if len(checksums) != 1 or checksums[0][1] != url.rsplit("/", 1)[1]:
        raise ValueError("Source manifest does not identify the requested archive")
    return manifest, checksums[0][0]


def _ensure_cached_archive(url, archive, expected_sha, revalidate):
    if revalidate:
        revalidate()
    if archive.is_file() and sha256(archive) == expected_sha:
        return
    if revalidate:
        revalidate()
    download(url, archive, expected_sha, revalidate or (lambda: None))
    if sha256(archive) != expected_sha:
        raise ValueError("Chromium source archive does not match its published manifest")


def _update_cipd_locks(lock, archive, version, found, deps):
    packages = {}
    for directory in deps:
        for path, entries in deps_cipd(found[directory + "DEPS"], directory).items():
            packages.setdefault(path, []).extend(entries)
    chosen = {}
    for path, pinned in lock["cipd"].items():
        entries = packages.get(path, [])
        matching = [entry for entry in entries if entry[0] == pinned["package"]] or entries
        if len(matching) != 1:
            raise ValueError(f"DEPS pins several packages at {path}" if entries else f"DEPS no longer pins {path}")
        chosen[path] = matching[0]
    version_files = sorted({version_file for _, _, version_file in chosen.values() if version_file})
    versions = archive_files(archive, version, version_files) if version_files else {}
    for path, (package, package_version, version_file) in chosen.items():
        package_version = versions[version_file].strip() if version_file else package_version
        pinned = lock["cipd"][path]
        if (package, package_version) != (pinned["package"], pinned["version"]):
            lock["cipd"][path] = {"package": package, "version": package_version,
                                  "sha256": resolve_cipd(package, package_version)}


def candidate_lock(repo, root, version, *, revalidate=None):
    """The source lock for Chrome `version`, resolved from its own DEPS; the running build is untouched."""
    lock = read_source_lock(repo / ENGINE / "source.lock.json")
    validate_update(lock, version)
    url = ARCHIVE.format(version=version)
    archive = root / "downloads" / url.rsplit("/", 1)[1]
    _cache_target(archive)
    manifest, expected_sha = _fetch_archive_manifest(url, version)
    lock["chromium"] = {"version": version, "sourceArchive": url,
                        "hashManifest": manifest, "sourceArchiveSha256": expected_sha}
    _ensure_cached_archive(url, archive, expected_sha, revalidate)
    # The archive's own DEPS names the CIPD tool versions and the PGO profile.
    deps = ("src/", "src/third_party/dawn/", "src/third_party/devtools-frontend/src/")
    profile_file = "src/chrome/build/mac-arm.pgo.txt"
    found = archive_files(archive, version, [directory + "DEPS" for directory in deps] + [profile_file])
    _update_cipd_locks(lock, archive, version, found, deps)
    profile_name = found[profile_file].strip()
    validate_profile_name(profile_name, "chrome-mac-arm", version, "performanceInputs")
    if revalidate:
        revalidate()
    profile = download_profile(root, {"pgoProfile": profile_name}, revalidate=revalidate or (lambda: None))
    lock["performanceInputs"].update(pgoProfile=profile_name, pgoSHA256=sha256(profile))
    build_configuration(lock, "performance")
    return lock


class CheckoutUpdate:
    """Keep the original workspace and the last checkout bytes we actually installed."""

    def __init__(self, current):
        self.current = current
        host = current.repo / ENGINE
        self.lock_path, self.host_path = host / "source.lock.json", host / "host-inputs.json"
        self.parents = {p: _owned(p, directory=True) for p in (current.repo, host.parent, host)}
        self.original = {path: (_owned(path), path.read_bytes()) for path in (self.lock_path, self.host_path)}
        self.expected = self.original.copy()
        self.validate()
        if read_source_lock(self.lock_path) != current.lock:
            raise ValueError("Checkout source lock changed before update")

    def validate(self, staged=None):
        # The source lock may now be the candidate. Check the original tree
        # against its own inputs, and check the live checkout separately below.
        self.current.inspect(candidate=True)
        for parent, identity in self.parents.items():
            if not identity or _owned(parent, directory=True) != identity:
                raise ValueError(f"Checkout directory changed: {parent}")
        protected = {}
        for path, expected in self.expected.items():
            temporary = path.with_suffix(".json.tmp")
            protected[path] = _owned(path)
            protected[temporary] = _owned(temporary)
            if not protected[path] or (protected[path], path.read_bytes()) != expected:
                raise ValueError(f"Checkout metadata changed: {path}")
            if staged and temporary == staged[0]:
                if protected[temporary] != staged[1] or temporary.read_bytes() != staged[2]:
                    raise ValueError(f"Staged metadata changed: {temporary}")
            elif protected[temporary]:
                raise ValueError(f"Inspect interrupted metadata write at {temporary}")
        self.current._check_peers(protected, include_current=True, overlays=_overlay_names(self.current.repo))

    def replace(self, path, data):
        self.validate()
        temporary = path.with_suffix(".json.tmp")
        with temporary.open("xb") as stream:
            info = os.fstat(stream.fileno())
            identity = (info.st_dev, info.st_ino)
            stream.write(data)
        self.validate((temporary, identity, data))
        temporary.replace(path)
        self.expected[path] = identity, data
        self.validate()

    def prepare(self, version):
        self.validate()
        repo, root = self.current.repo, self.current.root
        candidate = candidate_lock(repo, root, version, revalidate=self.validate)
        self.validate()
        workspace = Workspace(root, repo, lock=candidate, update=self)
        workspace.inspect(candidate=True)

        def publish_host(path, hashes):
            workspace.require_prepared()
            self.replace(path, (json.dumps(hashes, indent=2) + "\n").encode())

        try:
            self.replace(self.lock_path, (json.dumps(candidate, indent=2) + "\n").encode())
            workspace.prepare()
            workspace.require_prepared()
            refresh_host_inputs(repo, workspace.source, workspace.directory / "host.json", publish=publish_host)
            workspace.require_prepared()
            return workspace
        except BaseException as failure:
            # Do not undo someone else's write, or follow a replaced link.
            # An interrupted candidate may legitimately lack prepared.json.
            try:
                for path in (self.host_path, self.lock_path):
                    if self.expected[path] != self.original[path]:
                        self.replace(path, self.original[path][1])
            except (ValueError, OSError) as error:
                raise ValueError(f"Update failed ({failure!r}). Rollback stopped: {error}") from error
            raise


def prepare_update(repo, root, version):
    current = Workspace(root, repo)
    update = CheckoutUpdate(current)
    validate_update(current.lock, version)
    with exclusive_workspace(current.root) as held:
        current.bind_lock(held)
        return update.prepare(version)
