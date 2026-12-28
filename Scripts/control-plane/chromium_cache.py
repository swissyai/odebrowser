"""Select only the exact Chromium publication. Never repair an occupied entry."""
import argparse
from contextlib import contextmanager
import hashlib
import os
from pathlib import Path
import stat
import subprocess

import chromium_artifact as artifact
import chromium_engine
from chromium_fork import ENGINE, preparation_key
from chromium_lock import parse_evidence_json, read_source_lock, require_archive_lock
import chromium_receipt as receipts


def download(repository, item, archive):
    endpoint = f"repos/{repository}/releases/assets/{item['id']}"
    with archive.open("xb") as stream:
        subprocess.run(["gh", "api", "-H", "Accept: application/octet-stream", endpoint],
                       stdout=stream, check=True)


def extract(archive, target):
    subprocess.run(["ditto", "-x", "-k", archive, target], check=True)


def directory(path):
    info = path.lstat()
    if not stat.S_ISDIR(info.st_mode) or path.resolve(strict=True) != path:
        raise ValueError("Expected a canonical cache directory")
    return info.st_dev, info.st_ino


def regular(path, *, dir_fd=None):
    info = os.stat(path, dir_fd=dir_fd, follow_symlinks=False)
    if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
        raise ValueError("Expected an unshared regular cache file")
    return info


def verify_archive(path, item):
    info = regular(path)
    if info.st_size != item["size"]:
        raise ValueError("Archive length mismatch")
    with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW), "rb") as stream:
        if not os.path.samestat(info, os.fstat(stream.fileno())):
            raise ValueError("Archive replaced")
        digest = hashlib.file_digest(stream, "sha256").hexdigest()
    if "sha256:" + digest != item["digest"] or receipts._stamp(info) != receipts._stamp(regular(path)):
        raise ValueError("Archive digest or identity changed")
    return receipts._stamp(info)


def publication(repo, repository, key):
    lock = read_source_lock(repo / ENGINE / "source.lock.json")
    require_archive_lock(lock)
    release = artifact.published_release(repository, key)
    items = artifact.inventory(release, key)
    data = artifact.fetch_sidecars(repository, release, key)
    artifact.release_ready(release, key, lock=lock, preparation=preparation_key(repo, lock), sidecars=data)
    record = parse_evidence_json(data[0], "engine provenance")
    binding = receipts.encode({"schemaVersion": 1, "repository": repository, "release": release["id"],
                               "published": release["published_at"], "key": key,
                               "assets": {name: [item["id"], item["size"], item["digest"]]
                                          for name, item in items.items()}})
    return release, items[chromium_engine.asset_name(key)], record["build"]["bundle"], binding


@contextmanager
def _directory_fd(path, *, parents=False, expected=None):
    """Walk from the filesystem root without following even a late parent link."""
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    fd = os.open(path.anchor, flags)
    try:
        for name in path.parts[1:]:
            try:
                child = os.open(name, flags, dir_fd=fd)
            except FileNotFoundError:
                if not parents:
                    raise
                os.mkdir(name, 0o700, dir_fd=fd)
                child = os.open(name, flags, dir_fd=fd)
            os.close(fd)
            fd = child
        if expected is not None:
            info = os.fstat(fd)
            if (info.st_dev, info.st_ino) != expected:
                raise ValueError("Cache entry replaced")
        yield fd
    finally:
        os.close(fd)


def _verify_marker(marker, root, binding, message):
    with _directory_fd(marker.parent, expected=root) as fd:
        info = regular(marker.name, dir_fd=fd)
        if info.st_size != len(binding):
            raise ValueError(message)
        flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
        with os.fdopen(os.open(marker.name, flags, dir_fd=fd), "rb") as stream:
            if not os.path.samestat(info, os.fstat(stream.fileno())) or stream.read(len(binding) + 1) != binding:
                raise ValueError(message)
        if receipts._stamp(regular(marker.name, dir_fd=fd)) != receipts._stamp(info):
            raise ValueError(message)


def _write_marker(marker, root, binding):
    with _directory_fd(marker.parent, expected=root) as fd:
        flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW
        with os.fdopen(os.open(marker.name, flags, 0o600, dir_fd=fd), "wb") as stream:
            stream.write(binding)


def _verify_layout(entry, root, folders, expected, extracted, app):
    changed = (
        directory(entry) != root
        or [directory(extracted), directory(app)] != folders
        or set(entry.iterdir()) != expected
        or set(extracted.iterdir()) != {app}
    )
    if changed:
        raise ValueError("Cache changed during selection")


def selected(entry, item, bundle, binding, fresh, revalidate):
    root = directory(entry)
    archive = entry / item["name"]
    extracted = entry / "extracted"
    app = extracted / "Chromium.app"
    marker = entry / "verified.json"
    if not fresh:
        _verify_marker(marker, root, binding, "Stale or interrupted cache entry")
    expected = {archive, extracted} if fresh else {archive, extracted, marker}
    if set(entry.iterdir()) != expected:
        raise ValueError("Unexpected cache contents")
    folders = [directory(extracted), directory(app)]
    if set(extracted.iterdir()) != {app}:
        raise ValueError("Unexpected extraction contents")
    observed = {archive: verify_archive(archive, item)}
    if receipts.manifest(app, observed=observed) != bundle:
        raise ValueError("Cached output differs from the published bundle")
    revalidate()
    receipts._unchanged(observed)
    if fresh:
        _verify_layout(entry, root, folders, expected, extracted, app)
        _write_marker(marker, root, binding)
    _verify_marker(marker, root, binding, "Cache changed during selection")
    _verify_layout(entry, root, folders, expected | {marker}, extracted, app)
    receipts._unchanged(observed)
    return artifact.sha(binding + receipts.encode([root, *folders]))


def select(repo, repository, entry, previous=None):
    token, _ = _selection(repo, repository, entry, previous)
    return token


def distribution_bundle(repo, browser, previous):
    """Return the published manifest for the exact cache selection being packaged."""
    if not previous or not browser.is_absolute() or browser.parts[-2:] != ("extracted", "Chromium.app"):
        raise ValueError("Expected a previously selected Chromium cache bundle")
    # The package caller cannot choose a different publication authority.
    _, bundle = _selection(repo, chromium_engine.REPOSITORY, browser.parent.parent, previous)
    return bundle


def _populate_fresh_entry(repository, item, entry, revalidate):
    with _directory_fd(entry.parent, parents=True) as fd:
        os.mkdir(entry.name, 0o700, dir_fd=fd)
    root = directory(entry)
    archive = entry / item["name"]
    download(repository, item, archive)
    revalidate()
    if directory(entry) != root or set(entry.iterdir()) != {archive}:
        raise ValueError("Download destination changed")
    stamp = verify_archive(archive, item)
    target = entry / "extracted"
    with _directory_fd(entry, expected=root) as fd:
        os.mkdir(target.name, 0o700, dir_fd=fd)
    destination = directory(target)
    if directory(entry) != root or destination[0] != root[0] or receipts._stamp(regular(archive)) != stamp:
        raise ValueError("Extraction inputs changed")
    extract(archive, target)
    if directory(entry) != root or directory(target) != destination or receipts._stamp(regular(archive)) != stamp:
        raise ValueError("Extraction source changed")


def _selection(repo, repository, entry, previous):
    if any(name in os.environ for name in ("ODE_CHROMIUM_APP", "CREST_CHROMIUM_APP")):
        raise ValueError("Legacy Chromium overrides cannot authorize consumption")
    key = chromium_engine.engine_key(repo)
    if entry.name != chromium_engine.release_tag(key) or entry.resolve(strict=False) != entry:
        raise ValueError("Wrong cache key or linked cache path")
    release, item, bundle, binding = publication(repo, repository, key)

    def revalidate():
        artifact.same_release(release, artifact.published_release(repository, key), key)
        if chromium_engine.engine_key(repo) != key:
            raise ValueError("Engine inputs changed during selection")

    revalidate()
    try:
        entry.lstat()
    except FileNotFoundError:
        if previous is not None:
            raise ValueError("Selected cache disappeared") from None
        _populate_fresh_entry(repository, item, entry, revalidate)
        fresh = True
    else:
        fresh = False
    token = selected(entry, item, bundle, binding, fresh, revalidate)
    if previous is not None and previous != token:
        raise ValueError("Selected engine changed before consumption")
    return token, bundle


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repository", default=chromium_engine.REPOSITORY)
    parser.add_argument("--entry", type=Path, required=True)
    parser.add_argument("--previous")
    args = parser.parse_args()
    print(select(Path(__file__).resolve().parents[2], args.repository, args.entry, args.previous))


if __name__ == "__main__":
    main()
