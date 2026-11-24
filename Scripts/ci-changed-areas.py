#!/usr/bin/env python3
"""Say which CI build areas a change can affect, so CI skips unaffected jobs.

Prints `mac=true|false`, `ios=true|false`, `core=true|false`, and
`website=true|false` lines for `$GITHUB_OUTPUT`. A change that touches only
documentation builds neither app, and one confined to one app's own folders
leaves the other alone. `.NET` core checks run only on core, contract, generated,
control-plane, or workflow changes; website checks run only on `HelpCenter/`,
`Website/`, or workflow changes. A manual run and a change whose files cannot be
listed build every area.
"""

from __future__ import annotations

from dataclasses import dataclass
import os
import subprocess
import sys


@dataclass(frozen=True)
class Area:
    """Paths of the repository that only some builds read."""

    name: str
    folders: tuple[str, ...] = ()
    files: tuple[str, ...] = ()
    root_suffixes: tuple[str, ...] = ()
    excluded: tuple[str, ...] = ()

    def holds(self, path: str) -> bool:
        if path in self.excluded:
            return False
        if path in self.files or path.startswith(self.folders):
            return True
        return "/" not in path and path.endswith(self.root_suffixes)


# What no app build reads. Both apps bundle the release-note catalog, so it
# is not documentation here.
DOCUMENTATION = Area(
    name="documentation",
    folders=("Website/", "HelpCenter/", "Marketing/", "Documentation/", ".github/ISSUE_TEMPLATE/"),
    root_suffixes=(".md", "LICENSE", "NOTICE"),
    excluded=("Documentation/ReleaseNotes.json",),
)
# What both apps read but no change to it can break one app alone. CI
# regenerates the project from project.yml before it builds.
SHARED_METADATA = Area(
    name="shared metadata",
    folders=("Ode.xcodeproj/",),
    files=("Config/Version.xcconfig", "Documentation/ReleaseNotes.json"),
)
MAC_ONLY = Area(
    name="macOS only",
    folders=("OdeMac/", "CrestEngines/", "OdeDockTilePlugin/", "OdeTests/", "OdeAgents/", "OdeAgentHelper/"))
IOS_ONLY = Area(name="iOS only", folders=("OdeMobile/", "OdeMobileTests/"))
CORE_TRIGGERS = Area(
    name="core",
    folders=("OdeCore/", "CrestCore/", "CrestContracts/", "OdeShared/Generated/", "Scripts/control-plane/"),
    files=(".github/workflows/ci.yml", "Scripts/ci-changed-areas.py"),
)
WEBSITE_TRIGGERS = Area(
    name="website",
    folders=("HelpCenter/", "Website/"),
    files=(".github/workflows/ci.yml", "Scripts/ci-changed-areas.py"),
)


def classify_changes(paths: list[str] | None) -> dict[str, bool]:
    """Return CI area booleans (`mac`, `ios`, `core`, `website`) for `paths`."""
    if paths is None:
        return {"mac": True, "ios": True, "core": True, "website": True}
    built = [path for path in paths if not DOCUMENTATION.holds(path)]
    deciding = [path for path in built if not SHARED_METADATA.holds(path)]
    if built and not deciding:
        mac = ios = True
    else:
        mac = any(not IOS_ONLY.holds(path) for path in deciding)
        ios = any(not MAC_ONLY.holds(path) for path in deciding)
    core = any(CORE_TRIGGERS.holds(path) for path in paths)
    website = any(WEBSITE_TRIGGERS.holds(path) for path in paths)
    return {"mac": mac, "ios": ios, "core": core, "website": website}


def git(*arguments: str) -> list[str] | None:
    """The lines git prints, or None when it fails."""
    result = subprocess.run(["git", *arguments], capture_output=True, text=True)
    return result.stdout.splitlines() if result.returncode == 0 else None


def changed_paths() -> list[str] | None:
    """The files the change touches, or None when every build should run."""
    event = os.environ.get("EVENT_NAME", "")
    if event == "pull_request":
        # The checkout is GitHub's merge commit; its first parent is the base.
        return git("diff", "--name-only", "HEAD^1", "HEAD")
    if event == "push":
        # The checkout holds the commit before a one-commit push; an earlier
        # one is fetched.
        before = os.environ.get("BEFORE_SHA", "")
        if not before.strip("0"):
            return None
        if git("cat-file", "-e", f"{before}^{{commit}}") is None \
                and git("fetch", "--quiet", "--depth=1", "origin", before) is None:
            return None
        return git("diff", "--name-only", before, "HEAD")
    return None


def main() -> int:
    paths = changed_paths()
    areas = classify_changes(paths)
    if paths is None:
        print("Building every area: no file list for this run.", file=sys.stderr)
    else:
        built_count = sum(1 for path in paths if not DOCUMENTATION.holds(path))
        print(f"{len(paths)} changed files, {built_count} outside documentation.", file=sys.stderr)
    for key in ("mac", "ios", "core", "website"):
        print(f"{key}={str(areas[key]).lower()}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
