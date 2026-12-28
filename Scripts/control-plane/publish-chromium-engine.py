#!/usr/bin/env python3
"""Publish only a verified, completed managed Chromium build."""
import argparse
import dataclasses
import json
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import chromium_artifact as artifact
import chromium_receipt as receipts
import chromium_engine  # noqa: E402
from chromium_lock import parse_evidence_json, publication_recipe  # noqa: E402
from chromium_fork import BUILD_DIRECTORY, performance_configuration_matches, sha256  # noqa: E402


def run(*command, **kwargs):
    return subprocess.run(list(map(str, command)), check=True, text=True, **kwargs)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", required=True, type=Path, help="The pinned external Chromium checkout")
    parser.add_argument("--output", default=BUILD_DIRECTORY, choices=[BUILD_DIRECTORY], help="Verified ARM64 output")
    parser.add_argument("--ninja", required=True, type=Path)
    parser.add_argument("--repository", default=chromium_engine.REPOSITORY)
    parser.add_argument("--dry-run", action="store_true", help="Verify and package without uploading")
    parser.add_argument("--update-receipt", help=argparse.SUPPRESS)
    args = parser.parse_args()

    try:
        publish(args)
    except (OSError, ValueError, RuntimeError) as error:
        raise SystemExit(str(error)) from error


# The headers the engine compiles in, as the checkout holds them.
CONTRACT_HEADERS = ("CrestEngines/Chromium/Apple/CrestChromiumHost.h",
                    "CrestCore/native/ContentFilter/include/crest_content_filter.h",
                    *(f"CrestContracts/include/{name}" for name in
                      ("crest_core.h", "crest_app.h", "crest_engine.h", "crest_engine_contract.h")))


@dataclasses.dataclass(frozen=True)
class Engine:
    """The engine being published: its full key and the source lock it was built from."""

    key: str
    lock: dict

    @property
    def tag(self):
        return chromium_engine.release_tag(self.key)

    @property
    def asset(self):
        return chromium_engine.asset_name(self.key)


def require_branch_host(repo, source):
    """The tree must hold this branch's reviewed patch output and overlay."""
    validation = run(sys.executable, repo / "Scripts/control-plane/apply-chromium-host.py",
                     "--source", source, capture_output=True).stdout
    if "(after)" not in validation:
        raise SystemExit("Apply the host to the checkout before publishing: " + validation.strip())
    overlay = repo / "CrestEngines/Chromium/Overlay"
    for path in overlay.rglob("*"):
        if path.is_file() and (source / path.relative_to(overlay)).read_bytes() != path.read_bytes():
            raise SystemExit(f"The checkout's overlay differs from the branch: {path.relative_to(overlay)}")
    for header in (repo / name for name in CONTRACT_HEADERS):
        if (source / "chrome/browser/ui/crest" / header.name).read_bytes() != header.read_bytes():
            raise SystemExit(f"The checkout's contract header differs from the branch: {header.name}")


def require_current_build(args, source):
    """And its build must have nothing left to do."""
    plan = run(args.ninja, "-C", source / args.output, "-n", "chrome", capture_output=True).stdout
    if "no work to do" not in plan:
        raise SystemExit("The engine build is not current; run a managed build first")


def provenance(engine, digest, commit, receipt):
    return {**publication_recipe(engine.lock), "engineKey": engine.key, "archiveSHA256": digest,
            **({"updateBaseCommit": receipt["commit"]} if receipt["commit"] != commit else {}),
            "sourceCommit": commit, "build": artifact.public_build(receipt)}


def provider(repository, suffix="", method=None, fields=None):
    options = ["--method", method, "--input", "-"] if method else []
    data = json.dumps(fields) if method else None
    result = run("gh", "api", *options, f"repos/{repository}/releases{suffix}", input=data, capture_output=True)
    value = parse_evidence_json(result.stdout, "provider release")
    if not isinstance(value, dict):
        raise ValueError("Invalid release response")
    return value


def upload(repository, number, path, size, digest):
    if (path.stat().st_size, sha256(path)) != (size, digest):
        raise ValueError("Publication file changed before upload")
    url = f"https://uploads.github.com/repos/{repository}/releases/{number}/assets?name={path.name}"
    result = run("gh", "api", "--method", "POST", "-H", "Content-Type: application/octet-stream",
                 "--input", path, url, capture_output=True)
    item = parse_evidence_json(result.stdout, "uploaded asset")
    if (not isinstance(item, dict) or item.get("state") != "uploaded" or item.get("name") != path.name
            or type(item.get("id")) is not int or item["id"] <= 0 or type(item.get("size")) is not int
            or item["size"] != size or item.get("digest") != "sha256:" + digest):
        raise ValueError("Upload response does not identify the verified bytes")
    return item["id"]


def _positive_int(value):
    return type(value) is int and value > 0


def _verify_new_draft(draft, tag, body):
    number = draft.get("id")
    checks = (
        _positive_int(number),
        draft.get("draft") is True,
        draft.get("assets") == [],
        draft.get("published_at") is None,
        draft.get("tag_name") == tag,
        draft.get("body") == body,
    )
    if not all(checks):
        raise ValueError("Unexpected or occupied draft")
    return number


def _verify_draft_assets(assets, ids, expected):
    prior = set()
    for item in assets:
        name = item.get("name") if isinstance(item, dict) else None
        if not isinstance(name, str) or name not in ids or name in prior:
            raise ValueError("Draft assets changed before upload")
        size, digest = expected[name]
        checks = (
            item.get("state") == "uploaded",
            type(item.get("id")) is int and item["id"] == ids[name],
            type(item.get("size")) is int and item["size"] == size,
            item.get("digest") == "sha256:" + digest,
        )
        if not all(checks):
            raise ValueError("Draft assets changed before upload")
        prior.add(name)


def _verify_draft_before_upload(current, number, tag, body, ids, expected):
    assets = current.get("assets")
    checks = (
        current.get("draft") is True,
        current.get("published_at") is None,
        type(current.get("id")) is int and current["id"] == number,
        current.get("tag_name") == tag,
        current.get("body") == body,
        isinstance(assets, list) and len(assets) == len(ids),
    )
    if not all(checks):
        raise ValueError("Draft changed before upload")
    _verify_draft_assets(assets, ids, expected)


def _confirm_release(release, number, body, engine, row, sidecars, ids, expected, *, pending):
    if release.get("id") != number or release.get("body") != body:
        raise ValueError("Draft identity changed")
    artifact.release_ready(release, engine.key, lock=engine.lock, preparation=row["preparationKey"],
                           sidecars=sidecars, expected=row, draft=pending)
    for item in release["assets"]:
        size, digest = expected[item["name"]]
        if item["id"] != ids[item["name"]] or item["size"] != size or item["digest"] != "sha256:" + digest:
            raise ValueError("Uploaded asset differs from verified publication files")


def promote(args, engine, row, record, paths, recheck):
    archive, checksum, metadata = paths
    body = artifact.notes(record)
    expected = {p.name: (p.stat().st_size, sha256(p)) for p in paths}
    sidecars = receipts.encode(record), f"{record['archiveSHA256']}  {archive.name}\n".encode()
    if (expected[archive.name][1] != record["archiveSHA256"]
            or (metadata.read_bytes(), checksum.read_bytes()) != sidecars):
        raise ValueError("Publication files changed before draft creation")
    artifact.require_empty_tag(args.repository, engine.tag)
    recheck()
    draft = provider(args.repository, method="POST", fields={
        "tag_name": engine.tag, "draft": True, "prerelease": True, "make_latest": "false",
        "name": f"Ode Chromium engine {engine.key[:16]}", "body": body})
    number = _verify_new_draft(draft, engine.tag, body)
    recheck()
    ids = {}
    for path in paths:
        current = provider(args.repository, f"/{number}")
        _verify_draft_before_upload(current, number, engine.tag, body, ids, expected)
        ids[path.name] = upload(args.repository, number, path, *expected[path.name])
    _confirm_release(provider(args.repository, f"/{number}"), number, body, engine, row, sidecars, ids, expected, pending=True)
    recheck()
    _confirm_release(provider(args.repository, f"/{number}"), number, body, engine, row, sidecars, ids, expected, pending=True)
    published = provider(args.repository, f"/{number}", "PATCH", {"draft": False, "make_latest": "false"})
    _confirm_release(published, number, body, engine, row, sidecars, ids, expected, pending=False)


def publish(args):
    repo = Path(__file__).resolve().parents[2]
    if args.output != BUILD_DIRECTORY:
        raise ValueError("Unsupported Chromium output")
    with artifact.managed_source(repo, args.source) as (tree, row):
        source = tree.source
        engine = Engine(row["engineKey"], tree.lock)
        if not performance_configuration_matches(source, tree.lock):
            raise SystemExit("Published engines require the pinned performance configuration, SDK and PGO profile")
        commit = tree.current_commit()
        if args.update_receipt is None:
            if row["commit"] != commit:
                raise ValueError("Build commit differs from the publishing checkout")
        else:
            parents = run("git", "-C", repo, "rev-list", "--parents", "-n", "1", commit, capture_output=True)
            if (args.update_receipt != f"{commit}:{artifact.sha(receipts.encode(row))}"
                    or parents.stdout.split() != [commit, row["commit"]]):
                raise ValueError("Upstream update differs from its pre-commit build")
            changed = run("git", "-C", repo, "diff", "--no-renames", "--name-only", row["commit"], commit,
                          capture_output=True)
            artifact.require_update_paths(changed.stdout)
        if run("git", "-C", repo, "status", "--porcelain", "--untracked-files=all", "--",
               *chromium_engine.INPUTS, capture_output=True).stdout.strip():
            raise ValueError("Uncommitted engine inputs differ from the publication commit")

        def recheck():
            if (tree.current_commit() != commit or not performance_configuration_matches(source, tree.lock)
                    or receipts.verify(tree) != row):
                raise ValueError("Publication inputs changed")
            tree.writer()

        run(sys.executable, repo / "Scripts/control-plane/prepare-chromium.py", "--source", source, "--verify-only")
        require_branch_host(repo, source)
        require_current_build(args, source)
        recheck()
        already = artifact.discover(args.repository, repo, engine.key, expected=row, commit=commit)
        recheck()
        if already:
            print(f"{engine.tag} is already published.")
            return
        with tempfile.TemporaryDirectory(prefix="crest-engine-") as temporary:
            archive = Path(temporary) / engine.asset
            run("ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", source / args.output / "Chromium.app", archive)
            digest = sha256(archive)
            recheck()
            extracted = Path(temporary) / "extracted"
            extracted.mkdir()
            run("ditto", "-x", "-k", archive, extracted)
            if (list(extracted.iterdir()) != [extracted / "Chromium.app"]
                    or receipts.manifest(extracted / "Chromium.app") != row["bundle"]
                    or sha256(archive) != digest):
                raise ValueError("Archive does not reproduce the verified Chromium bundle")
            recheck()
            record = provenance(engine, digest, commit, row)
            artifact.validate_record(record, engine.key, tree.lock, tree.key, row)
            print(f"Packaged {engine.asset} ({archive.stat().st_size // (1 << 20)} MiB, sha256 {digest}).")
            if args.dry_run:
                return
            checksum = Path(temporary) / f"{engine.asset}.sha256"
            checksum.write_text(f"{digest}  {engine.asset}\n")
            metadata = Path(temporary) / f"{engine.asset}.json"
            metadata.write_bytes(receipts.encode(record))
            promote(args, engine, row, record, (archive, checksum, metadata), recheck)
            print(f"Published {engine.tag}.")


if __name__ == "__main__":
    main()
