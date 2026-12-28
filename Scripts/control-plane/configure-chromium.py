#!/usr/bin/env python3
"""Select a reproducible configuration in an existing, idle Chromium output."""

import argparse
import chromium_fork as fork
import json
from pathlib import Path
import re
import subprocess

from chromium_lock import build_configuration, read_source_lock, validate_performance_files


REPO = Path(__file__).resolve().parents[2]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", required=True, type=Path)
    parser.add_argument("--workspace-lock-fd", type=int, help=argparse.SUPPRESS)
    parser.add_argument("--operation-fd", type=int, help=argparse.SUPPRESS)
    parser.add_argument("--build-generation", help=argparse.SUPPRESS)
    parser.add_argument("--configuration", required=True, choices=["development", "performance"])
    parser.add_argument("--sdk", type=Path, help="Compatible macOS SDK; required for performance builds")
    parser.add_argument("--pgo-profile", type=Path, help="Pinned mac-arm profile; required for performance builds")
    args = parser.parse_args()
    check = fork.mutation_guard(args, REPO, "configure-chromium.py")
    source = args.source.resolve()
    if source == REPO or REPO in source.parents:
        parser.error("Chromium sources and products must be outside Crest")
    output = source / "out/CrestBaseline"
    arguments = output / "args.gn"
    gn = output / "gn"
    if not arguments.is_file() or not gn.is_file():
        parser.error("Prepare the pinned source before configuring it")
    try:
        lock = read_source_lock(REPO / "CrestEngines/Chromium/source.lock.json")
        settings, expected = build_configuration(lock, args.configuration)
    except (OSError, ValueError) as error:
        parser.error(str(error))
    if args.configuration == "performance":
        if args.sdk is None or args.pgo_profile is None:
            parser.error("Performance builds require --sdk and --pgo-profile")
        sdk = args.sdk.resolve()
        profile = args.pgo_profile.resolve()
        try:
            validate_performance_files(source, sdk, profile, expected)
        except (OSError, ValueError) as error:
            parser.error(str(error))
        # Chromium declares SDK inputs as generated outputs, so its SDK alias
        # must live beneath root_build_dir, just like sdk_info.py's aliases.
        # V8's metagen queries GN from a copy of the build directory that
        # carries only `xcode_links`, so the alias lives there too.
        sdk_link = output / "xcode_links/crest" / sdk.name
        if sdk_link.exists() or sdk_link.is_symlink():
            if not sdk_link.is_symlink() or sdk_link.resolve() != sdk:
                parser.error(f"SDK alias already belongs to another path: {sdk_link}")
        else:
            check()
            sdk_link.parent.mkdir(parents=True, exist_ok=True)
            check()
            sdk_link.symlink_to(sdk, target_is_directory=True)
        settings.update(mac_sdk_path=f"//{sdk_link.relative_to(source).as_posix()}",
                        pgo_data_path=str(profile))
    elif args.sdk or args.pgo_profile:
        parser.error("--sdk and --pgo-profile apply only to performance builds")

    # Replace only the lock's scalar arguments, including prior duplicates.
    # Keep independent flags a contributor added for a local build.
    owned = set(lock["buildArguments"]) | set(lock["developmentBuildArguments"]) | set(lock["performanceBuildArguments"])
    owned.update(["target_cpu", "mac_sdk_path", "pgo_data_path"])
    previous = arguments.read_bytes()
    retained = []
    for line in previous.decode("utf-8").splitlines():
        assignment = re.match(r"\s*([a-zA-Z_][a-zA-Z_0-9]*)\s*=", line)
        if assignment is None or assignment[1] not in owned:
            retained.append(line)
    configured = "\n".join(retained).rstrip() + "\n\n"
    configured += "\n".join(f"{key}={json.dumps(value)}" for key, value in settings.items()) + "\n"
    check()
    arguments.write_text(configured)
    command = [str(gn), "gen", "out/CrestBaseline", "--fail-on-unused-args"]
    try:
        check()
        subprocess.run(command, cwd=source, check=True, pass_fds=fork.writer_fds(args.workspace_lock_fd))
    except (OSError, subprocess.CalledProcessError) as error:
        check()
        arguments.write_bytes(previous)
        # Only a process that started could have changed generated files.
        if isinstance(error, subprocess.CalledProcessError):
            check()
            subprocess.run(command, cwd=source, check=True, pass_fds=fork.writer_fds(args.workspace_lock_fd))
        raise
    print(f"Configured {args.configuration}; rebuild chrome in the same output directory.")


if __name__ == "__main__":
    main()
