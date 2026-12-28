#!/usr/bin/env python3
"""Validate or install Crest's native host overlay into its pinned external Chromium tree."""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import chromium_engine  # noqa: E402
import chromium_fork as fork  # noqa: E402

REPO = Path(__file__).resolve().parents[2]

# The engine contract's headers in CrestContracts/include that the binding
# compiles against. chromium_engine.py keys the published engine on them.
ENGINE_CONTRACT = ("crest_core.h", "crest_app.h", "crest_engine.h", "crest_engine_contract.h")
# The content filter's C interface, which the binding's request filter calls.
CONTENT_FILTER_HEADER = "CrestCore/native/ContentFilter/include/crest_content_filter.h"


def _validate_host_inputs(source, inputs, parser):
    states = {}
    for name, hashes in inputs.items():
        path = source / name
        if not path.is_file():
            parser.error(f"Missing pinned Chromium input: {name}")
        digest = hashlib.sha256(path.read_bytes()).hexdigest()
        state = next((key for key, value in hashes.items() if value == digest), None)
        if state is None:
            parser.error(f"Changed Chromium input; review against the pinned host patches: {name}")
        states[name] = state
    return states


def _ensure_ninja_quiet(parser):
    # Never alter inputs under an active compiler. The build wrapper uses a
    # dedicated process group, but other Ninja invocations must also be quiet.
    processes = subprocess.check_output(["ps", "-axo", "comm=,args="], text=True)
    for line in processes.splitlines():
        parts = line.split()
        if parts and "ninja" in parts[0] and "CrestBaseline" in line:
            parser.error("Stop the task's Chromium Ninja build before installing the overlay")


def _apply_pending_patches(source, pending, inputs, apply_changes, check, parser):
    # A file several patches change takes them in order, which `patch
    # --dry-run` cannot check, so the result is made in a scratch copy first.
    pending_names = {name for name, _ in pending}
    with tempfile.TemporaryDirectory(prefix="crest-host-") as temporary:
        scratch = Path(temporary)
        for name in pending_names:
            (scratch / name).parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(source / name, scratch / name)
        if pending:
            subprocess.run(["patch", "--batch", "--fuzz=0", "--forward", "-p1", "-s"],
                           input="".join(section for _, section in pending), text=True, cwd=scratch, check=True)
        for name in pending_names:
            if hashlib.sha256((scratch / name).read_bytes()).hexdigest() != inputs[name]["after"]:
                parser.error(f"Host patches do not produce their reviewed output: {name}")
        if not apply_changes:
            state = "after" if not pending else "pending"
            print(f"Host inputs validated ({state}); no source was changed.")
            return False
        _ensure_ninja_quiet(parser)
        for name in pending_names:
            check()
            fork._host_target(source, name)
            shutil.copyfile(scratch / name, source / name)
    return True


def _install_overlay_and_headers(repo, host, source, check):
    # An installed file takes the time it was installed, never its source's:
    # an object built after the source was edited, from the previous install,
    # must still be older than the file that replaces its input, or Ninja
    # links it again.
    for path in (host / "Overlay").rglob("*"):
        if path.is_file():
            check()
            destination = fork._host_target(source, path.relative_to(host / "Overlay").as_posix())
            destination.parent.mkdir(parents=True, exist_ok=True)
            if not destination.is_file() or destination.read_bytes() != path.read_bytes():
                shutil.copy(path, destination)
    # The host header, the engine contract the binding implements (the C ABI
    # it registers through and the generated C++ codec), and the content
    # filter's C interface it checks requests through.
    headers = [host / "Apple/CrestChromiumHost.h", repo / CONTENT_FILTER_HEADER]
    headers += [repo / "CrestContracts/include" / name for name in ENGINE_CONTRACT]
    for header in headers:
        check()
        destination = fork._host_target(source, "chrome/browser/ui/crest/" + header.name)
        if not destination.is_file() or destination.read_bytes() != header.read_bytes():
            shutil.copy(header, destination)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", required=True, type=Path)
    parser.add_argument("--workspace-lock-fd", type=int, help=argparse.SUPPRESS)
    parser.add_argument("--operation-fd", type=int, help=argparse.SUPPRESS)
    parser.add_argument("--build-generation", help=argparse.SUPPRESS)
    parser.add_argument("--apply", action="store_true", help="Install after validation; default is read-only")
    args = parser.parse_args()
    source = args.source.resolve()
    repo = REPO
    check = fork.mutation_guard(args, repo, "apply-chromium-host.py") if args.apply else None
    host = repo / "CrestEngines/Chromium"
    if source == repo or repo in source.parents:
        parser.error("Use the external, pinned Chromium checkout")
    inputs = json.loads((host / "host-inputs.json").read_text())
    if args.apply:
        fork.check_host_targets(source, inputs, fork._overlay_names(repo))
    states = _validate_host_inputs(source, inputs, parser)
    # Each input was matched against its reviewed before/after hash. A new host
    # revision may introduce another input after earlier files were installed.
    sections = chromium_engine.patch_sections(chromium_engine.host_patch(repo))
    if {name for name, _ in sections} != set(inputs):
        parser.error("host-inputs.json does not cover exactly the files the host patches change")
    pending = [(name, section) for name, section in sections if states[name] == "before"]
    if not _apply_pending_patches(source, pending, inputs, args.apply, check, parser):
        return
    _install_overlay_and_headers(repo, host, source, check)
    print("Installed host sources. Regenerate GN and build before packaging the native UI framework.")


if __name__ == "__main__":
    main()
