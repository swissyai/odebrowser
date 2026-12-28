"""Publication and discovery share one strict, path-free output binding."""
import argparse
from datetime import datetime
from contextlib import contextmanager
import hashlib
import os
from pathlib import Path
import re
import subprocess

import chromium_engine
import chromium_receipt as receipts
from chromium_fork import ENGINE, Workspace, _owned, exclusive_workspace, preparation_key
from chromium_lock import parse_evidence_json, publication_recipe, read_source_lock, require_archive_lock


@contextmanager
def managed_source(repo, source):
    """Never infer a standalone fallback from an absent ownership marker."""
    path = source.absolute()
    if path != path.resolve(strict=True) or len(path.parents) < 3 or path.parent.parent.name != "sources":
        raise ValueError("Expected a canonical managed Chromium source")
    tree = Workspace(path.parents[2], repo)
    if path != tree.source or not _owned(tree.directory / "prepared.json"):
        raise ValueError("Wrong preparation or missing ownership marker")
    identity = _owned(tree.root / ".crest-build.lock")
    if not identity:
        raise ValueError("Missing build workspace lock")
    with exclusive_workspace(tree.root) as held:
        if held != identity:
            raise ValueError("Workspace lock changed")
        tree.bind_lock(held)
        yield tree, receipts.verify(tree)


def public_build(row):
    # Do not disclose the local workspace path in public release metadata.
    return {k: v for k, v in row.items() if k not in ("source", "recipe")}


UPDATE_INPUTS = {str(ENGINE / "source.lock.json"), str(ENGINE / "host-inputs.json")}
UPDATE_PATHS = UPDATE_INPUTS | {"Config/Version.xcconfig", "Documentation/ReleaseNotes.json"}


def require_update_paths(names):
    changed = set(names.splitlines())
    if not changed <= UPDATE_PATHS or str(ENGINE / "source.lock.json") not in changed:
        raise ValueError("Unexpected upstream update file set")


def sha(data):
    return hashlib.sha256(data).hexdigest()


def notes(record):
    return (f"Engine key `{record['engineKey']}`\n"
            f"Chromium {record['chromium']} for Ode, source commit {record['sourceCommit']}.\n"
            f"Verified build metadata SHA-256 {sha(receipts.encode(record))}")


def _hex(value, size):
    return isinstance(value, str) and re.fullmatch(f"[0-9a-f]{{{size}}}", value)


def _positive_int(value):
    return type(value) is int and value > 0


def _validate_record_header(record, key, recipe):
    fields = recipe.keys() | {"engineKey", "archiveSHA256", "sourceCommit", "build"}
    if isinstance(record, dict) and "updateBaseCommit" in record:
        fields.add("updateBaseCommit")
    valid = (
        isinstance(record, dict)
        and record.keys() == fields
        and _hex(key, 64)
        and record["engineKey"] == key
        and _hex(record["sourceCommit"], 40)
        and _hex(record["archiveSHA256"], 64)
        and receipts.encode({k: record[k] for k in recipe}) == receipts.encode(recipe)
    )
    if not valid:
        raise ValueError("Missing or conflicting engine provenance")


def _validate_build_identity(build, key, preparation):
    required_keys = {"schemaVersion", "engineKey", "preparationKey", "generation", "architecture", "argsSHA256", "bundle", "commit"}
    if not isinstance(build, dict) or build.keys() != required_keys:
        raise ValueError("Invalid managed build identity")
    checks = (
        type(build["schemaVersion"]) is int and build["schemaVersion"] == 1,
        build["engineKey"] == key,
        bool(_hex(preparation, 64)) and build["preparationKey"] == preparation,
        build["architecture"] == "arm64",
        bool(_hex(build["commit"], 40)),
        bool(_hex(build["generation"], 32)),
        bool(_hex(build["argsSHA256"], 64)),
    )
    if not all(checks):
        raise ValueError("Invalid managed build identity")


def _validate_bundle_manifest(bundle):
    valid = (
        isinstance(bundle, dict)
        and bundle.keys() == {"sha256", "entries", "bytes"}
        and bool(_hex(bundle["sha256"], 64))
        and all(_positive_int(bundle[k]) for k in ("entries", "bytes"))
    )
    if not valid:
        raise ValueError("Invalid bundle manifest")


def validate_record(record, key, lock, preparation, expected=None):
    require_archive_lock(lock)
    recipe = publication_recipe(lock)
    _validate_record_header(record, key, recipe)
    build = record["build"]
    _validate_build_identity(build, key, preparation)
    if build["commit"] == record["sourceCommit"]:
        if "updateBaseCommit" in record:
            raise ValueError("Unexpected update base")
    elif record.get("updateBaseCommit") != build["commit"]:
        raise ValueError("Unbound build commit")
    _validate_bundle_manifest(build["bundle"])
    if expected is not None and receipts.encode(build) != receipts.encode(public_build(expected)):
        raise ValueError("Published build differs from the verified local receipt")


def _validate_release_envelope(release, key, draft):
    published_at = release.get("published_at") if isinstance(release, dict) else None
    timestamp_ok = (
        published_at is None
        if draft
        else bool(re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ", str(published_at)))
    )
    checks = (
        isinstance(release, dict),
        isinstance(release, dict) and release.get("draft") is draft,
        isinstance(release, dict) and release.get("tag_name") == chromium_engine.release_tag(key),
        isinstance(release, dict) and _positive_int(release.get("id")),
        isinstance(release, dict) and isinstance(release.get("body"), str),
        timestamp_ok,
    )
    if not all(checks):
        raise ValueError("Wrong, interrupted or unpublished engine release")
    if not draft:
        datetime.fromisoformat(published_at.replace("Z", "+00:00"))


def _validate_release_asset(item, asset, seen):
    name = item.get("name")
    size = item.get("size")
    digest = item.get("digest")
    checks = (
        name in (asset, asset + ".json", asset + ".sha256"),
        name not in seen,
        item.get("state") == "uploaded",
        _positive_int(size),
        name == asset or (_positive_int(size) and size <= 65536),
        _positive_int(item.get("id")),
        isinstance(digest, str) and bool(re.fullmatch(r"sha256:[0-9a-f]{64}", digest)),
    )
    if not all(checks):
        raise ValueError("Invalid, duplicate or incomplete engine asset")
    return name


def inventory(release, key, *, draft=False):
    asset = chromium_engine.asset_name(key)
    _validate_release_envelope(release, key, draft)
    assets = release.get("assets")
    if not isinstance(assets, list) or len(assets) != 3 or not all(isinstance(item, dict) for item in assets):
        raise ValueError("Expected exactly three engine release assets")
    result = {}
    for item in assets:
        name = _validate_release_asset(item, asset, result)
        result[name] = item
    if len({item["id"] for item in assets}) != 3:
        raise ValueError("Duplicate engine asset ID")
    return result


def check_bytes(item, data):
    if len(data) != item["size"] or item["digest"] != "sha256:" + sha(data):
        raise ValueError("Provider size or digest differs for " + item["name"])


def release_ready(release, key, *, lock=None, preparation=None, sidecars=None, expected=None, draft=False):
    if release is None and not draft:
        return False
    items = inventory(release, key, draft=draft)
    if sidecars is None:
        raise ValueError("Missing engine sidecars")
    asset = chromium_engine.asset_name(key)
    raw, checksum = sidecars
    check_bytes(items[asset + ".json"], raw)
    check_bytes(items[asset + ".sha256"], checksum)
    record = parse_evidence_json(raw.decode("utf-8"), "engine provenance")
    validate_record(record, key, lock, preparation, expected)
    digest = record["archiveSHA256"]
    if (release["body"] != notes(record) or items[asset]["digest"] != "sha256:" + digest
            or checksum != f"{digest}  {asset}\n".encode()):
        raise ValueError("Release, checksum and build provenance disagree")
    return True


def require_empty_tag(repository, tag):
    # A public tag lookup alone can miss an interrupted draft.
    result = subprocess.run(["gh", "api", "--paginate", "--slurp", f"repos/{repository}/releases?per_page=100"],
                            check=True, capture_output=True, text=True)
    pages = parse_evidence_json(result.stdout, "release inventory")
    if not isinstance(pages, list) or not pages or not all(isinstance(page, list) for page in pages):
        raise ValueError("Cannot confirm release inventory")
    for page in pages:
        for item in page:
            if not isinstance(item, dict) or not isinstance(item.get("tag_name"), str) or item["tag_name"] == tag:
                raise ValueError("Conflicting or interrupted release. Inspect before continuing.")


def published_release(repository, key):
    if not re.fullmatch(r"[A-Za-z0-9_-][A-Za-z0-9_.-]*/[A-Za-z0-9_-][A-Za-z0-9_.-]*", repository):
        raise ValueError("Expected repository owner/name")
    result = subprocess.run(["gh", "api", f"repos/{repository}/releases/tags/{chromium_engine.release_tag(key)}"],
                            capture_output=True, text=True)
    if result.returncode:
        if "(HTTP 404)" in result.stderr:
            require_empty_tag(repository, chromium_engine.release_tag(key))
            return None
        raise RuntimeError(f"Cannot inspect the engine release: {result.stderr.strip()}")
    release = parse_evidence_json(result.stdout, "provider release")
    if not isinstance(release, dict):
        raise ValueError("Invalid provider release metadata")
    return release


def fetch_sidecars(repository, release, key):
    items = inventory(release, key)
    def fetch(suffix):
        item = items[chromium_engine.asset_name(key) + suffix]
        fetched = subprocess.run(["gh", "api", "-H", "Accept: application/octet-stream",
                                  f"repos/{repository}/releases/assets/{item['id']}"],
                                 check=True, capture_output=True, timeout=30)
        check_bytes(item, fetched.stdout)
        return fetched.stdout
    return fetch(".json"), fetch(".sha256")


def same_release(release, current, key):
    # Sidecar reads can advance download counts. Compare only stable identities.
    before, after = inventory(release, key), inventory(current, key)
    if (any(release[field] != current[field] for field in ("id", "body", "published_at"))
            or any(before[name][field] != after[name][field] for name in before
                   for field in ("id", "digest", "size"))):
        raise ValueError("Release changed during discovery")


def discover(repository, repo, key, expected=None, commit=None):
    lock = read_source_lock(repo / ENGINE / "source.lock.json")
    require_archive_lock(lock)
    preparation = preparation_key(repo, lock)
    release = published_release(repository, key)
    if release is None:
        return False
    sidecars = fetch_sidecars(repository, release, key)
    release_ready(release, key, lock=lock, preparation=preparation, sidecars=sidecars, expected=expected)
    if commit is not None and parse_evidence_json(sidecars[0], "provenance")["sourceCommit"] != commit:
        raise ValueError("Published checkout differs from this build")
    current = published_release(repository, key)
    same_release(release, current, key)
    if chromium_engine.engine_key(repo) != key:
        raise ValueError("Release or checkout changed during discovery")
    return True


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repository", default=chromium_engine.REPOSITORY)
    parser.add_argument("--require", action="store_true")
    args = parser.parse_args()
    repo = Path(__file__).resolve().parents[2]
    key = chromium_engine.engine_key(repo)
    ready = discover(args.repository, repo, key)
    tag = chromium_engine.release_tag(key)
    if args.require and not ready:
        raise SystemExit("The required engine has not been published")
    print(f"{tag}: {'published' if ready else 'build required'}")
    if output := os.environ.get("GITHUB_OUTPUT"):
        with Path(output).open("a") as stream:
            stream.write(f"ready={str(ready).lower()}\nengine_tag={tag}\n")


if __name__ == "__main__":
    main()
