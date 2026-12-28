#!/usr/bin/env python3
"""Manage Ode's Chromium fork in a persistent workspace."""
from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import platform
import shutil

from chromium_fork import (ENGINE, REPO, CheckoutUpdate, Workspace, check_host_targets, exclusive_workspace,
                           read_json, release_version, run, select_update, sha256,
                           upstream_releases, validate_update, write_json)
import chromium_engine


def adoption_inputs(workspace, supplied, *, reserved=False):
    source, identity = workspace.adoption_source(supplied, reserved=reserved)
    host = workspace.repo / ENGINE
    inputs = read_json(host / "host-inputs.json")
    overlay = {p.relative_to(host / "Overlay").as_posix(): sha256(p)
               for p in (host / "Overlay").rglob("*") if p.is_file()}
    check_host_targets(source, inputs, overlay)
    return source, identity, inputs, overlay


def adopt(workspace, source, *, expected=None):
    """Move an existing prepared source and build on the same volume into the workspace."""
    supplied = source
    checked = adoption_inputs(workspace, supplied)
    source, identity, inputs, overlay = checked

    def recheck(*, reserved=False):
        if adoption_inputs(workspace, supplied, reserved=reserved) != checked:
            raise ValueError(f"Adoption source changed: {supplied}")

    if expected is not None and expected != checked:
        raise ValueError(f"Adoption source changed while locking: {supplied}")
    processes = run("ps", "-axo", "comm=,args=", capture=True)
    for line in processes.splitlines():
        command = line.split()[0] if line.split() else ""
        if Path(command).name in ("ninja", "autoninja", "clang", "clang++", "rustc"):
            raise ValueError("Wait for active Chromium/compiler processes to finish before adopting the build")
    recheck()
    workspace.script("prepare-chromium.py", "--source", source, "--verify-only")
    recheck()
    validation = workspace.script("apply-chromium-host.py", "--source", source, capture=True)
    if "(after)" not in validation:
        raise ValueError("Adoption requires the current Ode host to be installed")
    recheck()
    for name, digest in overlay.items():
        if sha256(source / name) != digest:
            raise ValueError(f"Source overlay differs from Ode: {name}")
    installed = {"patch": chromium_engine.host_patch(workspace.repo), "inputs": inputs, "overlay": overlay}
    recheck()
    workspace.directory.mkdir(parents=True)
    recheck(reserved=True)
    # rename on the same volume preserves all output files without a second copy.
    source.rename(workspace.source)
    workspace.check_moved(identity, source)
    try:
        source.symlink_to(workspace.source, target_is_directory=True)
    except OSError:
        workspace.check_moved(identity, source)
        try:
            source.lstat()
        except FileNotFoundError:
            workspace.source.rename(source)
        raise
    adoption = {"previousPath": str(source), "source": str(workspace.source)}
    for path, data in ((workspace.directory / "host.json", installed),
                       (workspace.root / "adoption.json", adoption),
                       (workspace.directory / "prepared.json", {"preparationKey": workspace.key})):
        workspace.check_moved(identity, source)
        if source.readlink() != workspace.source:
            raise ValueError(f"Compatibility link changed at {source}")
        write_json(path, data)
    print(f"Moved build to {workspace.source}; retained compatibility link at {source}")


def _build_parser():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--workspace", type=Path,
                        default=Path(os.environ.get("CREST_CHROMIUM_WORKSPACE") or Path.home() / "Dev/CrestChromium"))
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("status")
    check = commands.add_parser("check-upstream")
    check.add_argument("--allow-major", action="store_true")
    adoption = commands.add_parser("adopt")
    adoption.add_argument("--source", type=Path, required=True)
    for name in ("build", "update"):
        build = commands.add_parser(name)
        build.add_argument("--sdk", type=Path, required=True)
        build.add_argument("--ninja", type=Path, default=Path(shutil.which("ninja") or "ninja"))
        build.add_argument("--jobs", type=int, default=4)
        build.add_argument("--min-free-gib", type=int, default=15)
        if name == "update":
            build.add_argument("--version", required=True, help="A Chrome release on the fork's channel")
            build.add_argument("--allow-major", action="store_true")
    return parser


def _prepare_update_request(parser, args, workspace):
    validate_update(workspace.lock, args.version)
    current = workspace.lock["chromium"]["version"]
    if not args.allow_major and release_version(args.version)[0] != release_version(current)[0]:
        parser.error("Select a release on the current milestone, or explicitly pass --allow-major")
    return CheckoutUpdate(workspace)


def _execute_build_or_update(parser, args, workspace, policy, update):
    workspace.inspect()
    if args.command == "update":
        update.validate()
        if run("git", "--no-optional-locks", "-C", REPO, "status", "--porcelain", capture=True).strip():
            parser.error("Start an upstream update from a clean Ode checkout")
        if args.version not in upstream_releases(policy):
            parser.error(f"{args.version} is not a {policy['upstream']['channel']} release")
        workspace = update.prepare(args.version)
    receipt = workspace.build(args.sdk, args.ninja.resolve(), args.jobs, args.min_free_gib)
    key = receipt["engineKey"]
    print(json.dumps(receipt, indent=2))
    if output := os.environ.get("GITHUB_OUTPUT"):
        with Path(output).open("a") as stream:
            stream.write(f"source={workspace.source}\nengine_tag={chromium_engine.release_tag(key)}\n")


def main():
    parser = _build_parser()
    args = parser.parse_args()
    workspace = Workspace(args.workspace, REPO)
    policy = read_json(REPO / ENGINE / "fork.json")
    if args.command == "status":
        key = chromium_engine.engine_key(REPO)
        print(json.dumps({"workspace": str(workspace.root), "source": str(workspace.source),
                          "prepared": bool(workspace.inspect()),
                          "chromium": workspace.lock["chromium"]["version"],
                          "engineKey": key, "engineTag": chromium_engine.release_tag(key),
                          "policy": policy}, indent=2))
        return
    if args.command == "check-upstream":
        result = select_update(workspace.lock["chromium"]["version"], upstream_releases(policy), args.allow_major)
        print(json.dumps(result, indent=2))
        return
    if platform.system() != "Darwin" or platform.machine() != "arm64":
        parser.error("Engine preparation and builds require an Apple Silicon Mac")
    update = _prepare_update_request(parser, args, workspace) if args.command == "update" else None
    expected = adoption_inputs(workspace, args.source) if args.command == "adopt" else None
    if args.command != "adopt":
        workspace.inspect()
    with exclusive_workspace(workspace.root) as held:
        workspace.bind_lock(held)
        if args.command == "adopt":
            adopt(workspace, args.source, expected=expected)
            return
        _execute_build_or_update(parser, args, workspace, policy, update)


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError) as error:
        raise SystemExit(str(error)) from error
