#!/usr/bin/env python3
"""Read-only post-packaging verification of a release Ode.app against this checkout.

Checks packaged marketing version, canonical bundled legal notices, product
identity and Sparkle update metadata, host composition payloads, engine helper
identifiers, and embedded Chromium framework version and ABI contract bytes.
Never uses the network, modifies files, signs code, or launches an app.

Passing this check establishes offline packaging consistency only. Signatures,
notarization, Gatekeeper acceptance, managed Apple entitlements, runtime
behavior, and upstream security freshness remain separate release gates.
"""

from __future__ import annotations

import argparse
import importlib.util
import json
import os
from pathlib import Path
import plistlib
import re
import sys
from xml.parsers.expat import ExpatError

if __name__ == "__main__":
    sys.dont_write_bytecode = True

REPOSITORY_ROOT = Path(__file__).resolve().parent.parent
SCRIPTS_DIR = Path(__file__).resolve().parent
SEMVER_RE = re.compile(r"^(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)$")
BUILD_NUMBER_RE = re.compile(r"^[0-9]+$")
MIN_OS_RE = re.compile(r"^[0-9]+(?:\.[0-9]+){0,2}$")
HELPER_SUFFIX_RE = re.compile(r"^[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?)*$")
FORBIDDEN_ALERTS_HELPERS = frozenset({
    "Chromium Helper (Alerts).app",
    "Chromium Helper (Aperitif Alerts).app",
})
CHROMIUM_FRAMEWORK_NAME = "Chromium Framework.framework"
REVIEW_UI_FRAMEWORK = "CrestChromiumUI.framework"
DEFAULT_UI_FRAMEWORK = "CrestChromiumUIProduct.framework"


def _load_module(name: str, path: Path):
    spec = importlib.util.spec_from_file_location(name, path)
    if spec is None or spec.loader is None:
        raise RuntimeError(f"Cannot load helper module: {path}")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def read_marketing_version(repo: Path) -> str:
    """Read the sole strict X.Y.Z MARKETING_VERSION from Config/Version.xcconfig."""
    version_path = repo / "Config/Version.xcconfig"
    if not version_path.is_file():
        raise ValueError("Missing version file: Config/Version.xcconfig")
    lines = [
        line.strip()
        for line in version_path.read_text(encoding="utf-8").splitlines()
        if line.strip() and not line.lstrip().startswith("//")
    ]
    if len(lines) != 1:
        raise ValueError("Config/Version.xcconfig must define MARKETING_VERSION exactly once")
    match = re.fullmatch(r"MARKETING_VERSION\s*=\s*(\S+)", lines[0])
    if match is None or not SEMVER_RE.fullmatch(match.group(1)):
        raise ValueError("MARKETING_VERSION must be strict X.Y.Z SemVer")
    return match.group(1)


def read_product_name(repo: Path) -> str:
    """Read the canonical product name from OdeShared/Application/ProductIdentity.swift."""
    source = (repo / "OdeShared/Application/ProductIdentity.swift").read_text(encoding="utf-8")
    match = re.search(r'static let name = "([^"]+)"', source)
    if match is None:
        raise ValueError("ProductIdentity.swift must declare name")
    return match.group(1)


def _read_plist(path: Path, label: str) -> dict:
    try:
        with path.open("rb") as stream:
            value = plistlib.load(stream)
    except (OSError, plistlib.InvalidFileException, ValueError, ExpatError) as error:
        raise ValueError(f"Cannot read {label}: {error}") from error
    if not isinstance(value, dict):
        raise ValueError(f"Invalid {label}: expected dictionary")
    return value


def _check_sparkle_and_product_keys(info: dict, ode_info: dict, automatic_updates: bool) -> list[str]:
    problems: list[str] = []
    for key in ("SUFeedURL", "SUPublicEDKey", "OdeCloudKitContainerIdentifier"):
        expected = ode_info.get(key)
        if not isinstance(expected, str) or not expected or "$(" in expected:
            problems.append(f"Ode-Info.plist missing literal {key}")
        elif info.get(key) != expected:
            problems.append(f"Packaged {key} differs from Ode-Info.plist")
    for key in ("SURequireSignedFeed", "SUVerifyUpdateBeforeExtraction"):
        if info.get(key) is not True:
            problems.append(f"Packaged {key} must be true")
    for key in ("SUEnableAutomaticChecks", "SUAutomaticallyUpdate"):
        if info.get(key) is not automatic_updates:
            problems.append(f"Packaged {key} must be {automatic_updates}")
    for key in (
        "CFBundleURLTypes",
        "CFBundleDocumentTypes",
        "OdeSessionStorageVersion",
        "OdeSessionJournalVersion",
    ):
        if info.get(key) != ode_info.get(key):
            problems.append(f"Packaged {key} differs from Ode-Info.plist")
    return problems


def check_info_plist(
    app: Path,
    repo: Path,
    *,
    expected_version: str,
    build_number: str,
    bundle_id: str,
    channel: str,
    automatic_updates: bool,
) -> tuple[dict, list[str]]:
    """Verify release identity, version, update feed, and host Info.plist invariants."""
    info_path = app / "Contents/Info.plist"
    if info_path.is_symlink() or not info_path.is_file():
        return {"status": "missing"}, ["Missing packaged Contents/Info.plist"]
    try:
        info = _read_plist(info_path, "packaged Info.plist")
        ode_info = _read_plist(repo / "OdeMac/Configuration/Ode-Info.plist", "Ode-Info.plist")
        product_name = read_product_name(repo)
    except (OSError, ValueError) as error:
        return {"status": "invalid"}, [str(error)]

    problems: list[str] = []
    exact = (
        ("CFBundleIdentifier", bundle_id),
        ("CFBundleVersion", build_number),
        ("CFBundleShortVersionString", expected_version),
        ("CFBundleDisplayName", product_name),
        ("CFBundleName", product_name),
        ("OdeDefaultUpdateChannel", channel),
    )
    for key, expected in exact:
        if info.get(key) != expected:
            problems.append(f"Packaged {key} is {info.get(key)!r}, expected {expected!r}")
    min_os = info.get("LSMinimumSystemVersion")
    if not isinstance(min_os, str) or not MIN_OS_RE.fullmatch(min_os):
        problems.append(f"Invalid packaged LSMinimumSystemVersion: {min_os!r}")
    for forbidden in ("NSAppleScriptEnabled", "OSAScriptingDefinition"):
        if forbidden in info:
            problems.append(f"Packaged Info.plist must omit {forbidden}")
    problems += _check_sparkle_and_product_keys(info, ode_info, automatic_updates)
    summary = {
        "status": "matched" if not problems else "mismatch",
        "bundle_identifier": info.get("CFBundleIdentifier"),
        "version": info.get("CFBundleShortVersionString"),
        "build_number": info.get("CFBundleVersion"),
        "minimum_system_version": min_os,
        "update_channel": info.get("OdeDefaultUpdateChannel"),
        "automatic_updates": info.get("SUAutomaticallyUpdate") is True and info.get("SUEnableAutomaticChecks") is True,
    }
    return summary, problems


def _check_composition_markers(resources: Path) -> list[str]:
    problems: list[str] = []
    for marker in ("Crest-Native-Host", "Crest-App-Owned-Host"):
        path = resources / marker
        if path.is_symlink() or not path.is_file():
            problems.append(f"Missing product composition marker: Contents/Resources/{marker}")
    isolated = resources / "Crest-Isolated-Experiment"
    if isolated.exists() or isolated.is_symlink():
        problems.append("Release package must not carry Crest-Isolated-Experiment marker")
    return problems


def _check_required_host_payloads(contents: Path, ui_framework_name: str) -> list[str]:
    problems: list[str] = []
    for rel in ("Frameworks/OdeCore.Native.dylib", "Helpers/ode-browser"):
        path = contents / rel
        if path.is_symlink() or not path.is_file():
            problems.append(f"Missing required host binary: Contents/{rel}")
    for rel in (
        f"Frameworks/{ui_framework_name}",
        "Frameworks/Sparkle.framework",
        "PlugIns/OdeDockTilePlugin.docktileplugin",
    ):
        path = contents / rel
        if path.is_symlink() or not path.is_dir():
            problems.append(f"Missing required host bundle: Contents/{rel}")
    return problems


def _check_optional_local_llm_helper(contents: Path) -> tuple[bool, list[str]]:
    helper = contents / "Helpers/ode-local-llm"
    if not helper.exists() and not helper.is_symlink():
        return False, []
    if helper.is_symlink() or not helper.is_file():
        return True, ["Optional local LLM helper must be a real regular file: Contents/Helpers/ode-local-llm"]
    if not os.access(helper, os.X_OK):
        return True, ["Optional local LLM helper must be executable: Contents/Helpers/ode-local-llm"]
    return True, []


def _check_optional_seed_packs(contents: Path) -> tuple[bool, list[str]]:
    seed_dir = contents / "Resources/SeedPacks"
    if not seed_dir.exists() and not seed_dir.is_symlink():
        return False, []
    if seed_dir.is_symlink() or not seed_dir.is_dir():
        return True, ["Optional SeedPacks entry must be a real directory: Contents/Resources/SeedPacks"]
    problems: list[str] = []
    for entry in sorted(seed_dir.rglob("*")):
        if entry.is_symlink():
            rel = entry.relative_to(contents).as_posix()
            problems.append(f"SeedPacks must not contain symlinks: Contents/{rel}")
    manifest = seed_dir / "manifest-v1.json"
    if manifest.is_symlink() or not manifest.is_file():
        problems.append("Missing regular SeedPacks manifest: Contents/Resources/SeedPacks/manifest-v1.json")
        return True, problems
    try:
        parsed = json.loads(manifest.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as error:
        problems.append(f"Invalid SeedPacks manifest-v1.json: {error}")
    else:
        if not isinstance(parsed, dict):
            problems.append("Invalid SeedPacks manifest-v1.json: expected JSON object")
    return True, problems


def check_host_layout(app: Path, ui_framework_name: str) -> tuple[dict, list[str]]:
    """Verify product markers, required host payloads, and pruned UI framework."""
    if "/" in ui_framework_name or ui_framework_name in ("", ".", ".."):
        return {"status": "invalid", "ui_framework": ui_framework_name}, [
            f"Invalid UI framework name: {ui_framework_name!r}"
        ]
    contents = app / "Contents"
    frameworks = contents / "Frameworks"
    problems = _check_composition_markers(contents / "Resources")
    problems += _check_required_host_payloads(contents, ui_framework_name)
    has_local_llm, llm_problems = _check_optional_local_llm_helper(contents)
    has_seed_packs, seed_problems = _check_optional_seed_packs(contents)
    problems += llm_problems + seed_problems

    if ui_framework_name != REVIEW_UI_FRAMEWORK:
        review_ui = frameworks / REVIEW_UI_FRAMEWORK
        if review_ui.exists() or review_ui.is_symlink():
            problems.append(f"Release package must not contain isolated {REVIEW_UI_FRAMEWORK}")

    ui_framework = frameworks / ui_framework_name
    if ui_framework.is_dir() and not ui_framework.is_symlink():
        problems += _unpruned_framework_artifacts(ui_framework)

    return {
        "status": "matched" if not problems else "mismatch",
        "ui_framework": ui_framework_name,
        "local_llm_helper": has_local_llm,
        "seed_packs": has_seed_packs,
    }, problems


def _unpruned_framework_artifacts(ui_framework: Path) -> list[str]:
    problems: list[str] = []
    roots = [ui_framework]
    versions = ui_framework / "Versions"
    if versions.is_dir() and not versions.is_symlink():
        roots += [path for path in sorted(versions.iterdir()) if path.is_dir() and not path.is_symlink()]
    for root in roots:
        for name in ("Headers", "Modules"):
            candidate = root / name
            if candidate.exists() or candidate.is_symlink():
                rel = candidate.relative_to(ui_framework)
                problems.append(f"Unpruned UI framework artifact: {ui_framework.name}/{rel}")
    return problems


def is_valid_helper_identifier(identifier: object, bundle_id: str) -> bool:
    """True only for `<bundle_id>.helper` or `<bundle_id>.helper.<valid-dot-segments>`."""
    if not isinstance(identifier, str):
        return False
    base = f"{bundle_id}.helper"
    if identifier == base:
        return True
    prefix = f"{base}."
    if not identifier.startswith(prefix):
        return False
    return HELPER_SUFFIX_RE.fullmatch(identifier.removeprefix(prefix)) is not None


def _check_chromium_versions_dir(versions_dir: Path, expected_engine_version: str) -> list[str]:
    problems: list[str] = []
    expected_dir = versions_dir / expected_engine_version
    current_link = versions_dir / "Current"
    if not current_link.is_symlink():
        problems.append("Chromium Framework.framework/Versions/Current must be a symlink")
    elif str(current_link.readlink()) != expected_engine_version:
        problems.append(
            f"Chromium Framework.framework/Versions/Current points to {str(current_link.readlink())!r}, "
            f"expected {expected_engine_version!r}"
        )
    elif expected_dir.is_dir() and not expected_dir.is_symlink():
        if current_link.resolve() != expected_dir.resolve():
            problems.append("Chromium Framework.framework/Versions/Current does not resolve to expected version")

    for entry in sorted(versions_dir.iterdir()):
        if entry.name not in (expected_engine_version, "Current"):
            problems.append(f"Unexpected Chromium framework version entry: {entry.name}")
    return problems


def _resolve_chromium_helpers_dir(app: Path, expected_engine_version: str | None) -> tuple[Path | None, list[str]]:
    if not expected_engine_version:
        return None, ["Cannot verify Chromium helpers without a pinned Chromium version"]
    framework = app / "Contents/Frameworks" / CHROMIUM_FRAMEWORK_NAME
    versions_dir = framework / "Versions"
    if framework.is_symlink() or not framework.is_dir() or versions_dir.is_symlink() or not versions_dir.is_dir():
        return None, [f"Missing {CHROMIUM_FRAMEWORK_NAME}/Versions directory"]

    problems = _check_chromium_versions_dir(versions_dir, expected_engine_version)
    expected_dir = versions_dir / expected_engine_version
    if expected_dir.is_symlink() or not expected_dir.is_dir():
        return None, problems + [f"Missing Chromium framework version directory: Versions/{expected_engine_version}"]

    helpers_dir = expected_dir / "Helpers"
    if helpers_dir.is_symlink() or not helpers_dir.is_dir():
        return None, problems + [f"Missing Chromium Helpers directory: Versions/{expected_engine_version}/Helpers"]
    return helpers_dir, problems


def _inspect_helper_bundle(helper: Path, bundle_id: str) -> tuple[str | None, list[str]]:
    if helper.name in FORBIDDEN_ALERTS_HELPERS:
        return None, [f"Forbidden engine alerts helper remains packaged: {helper.name}"]
    if helper.is_symlink() or not helper.is_dir():
        return None, [f"Chromium helper bundle must be a real directory: {helper.name}"]
    contents = helper / "Contents"
    if contents.is_symlink() or not contents.is_dir():
        return None, [f"Expected a real helper Contents directory: {contents}"]
    info_path = contents / "Info.plist"
    if info_path.is_symlink() or not info_path.is_file():
        return None, [f"Missing {helper.name} Contents/Info.plist"]
    try:
        info = _read_plist(info_path, f"{helper.name} Info.plist")
    except ValueError as error:
        return None, [str(error)]
    identifier = info.get("CFBundleIdentifier")
    recorded = identifier if isinstance(identifier, str) else None
    if not is_valid_helper_identifier(identifier, bundle_id):
        return recorded, [f"Helper {helper.name} has invalid or non-product bundle identifier: {identifier!r}"]
    return recorded, []


def check_engine_helpers(
    app: Path,
    bundle_id: str,
    *,
    expected_engine_version: str | None,
) -> tuple[dict, list[str]]:
    """Verify Alerts helpers are removed and Chromium helpers exist under the pinned version with valid Ode IDs."""
    helpers_dir, problems = _resolve_chromium_helpers_dir(app, expected_engine_version)
    if helpers_dir is None:
        return {"status": "missing", "version": expected_engine_version, "helpers": {}}, problems

    helpers = sorted(path for path in helpers_dir.iterdir() if path.suffix == ".app")
    if not helpers:
        problems.append(f"No Chromium helper apps found under Versions/{expected_engine_version}/Helpers")
        return {"status": "missing", "version": expected_engine_version, "helpers": {}}, problems

    checked: dict[str, str | None] = {}
    for helper in helpers:
        identifier, helper_problems = _inspect_helper_bundle(helper, bundle_id)
        checked[helper.name] = identifier
        problems += helper_problems

    return {
        "status": "matched" if not problems else "mismatch",
        "version": expected_engine_version,
        "helpers": checked,
    }, problems


def _notice_symlink_problems(resources: Path, names: list[str]) -> list[str]:
    problems: list[str] = []
    checked_dirs: set[Path] = set()
    for name in sorted(names):
        target = resources / name
        current = target.parent
        while current != resources and current not in checked_dirs:
            checked_dirs.add(current)
            if current.is_symlink():
                rel = current.relative_to(resources).as_posix()
                problems.append(f"Bundled notice directory must not be a symlink: Contents/Resources/{rel}")
            current = current.parent
        if target.is_symlink():
            problems.append(f"Bundled notice must not be a symlink: Contents/Resources/{name}")
    return problems


def check_bundled_notices(app: Path, version: str, repo: Path) -> tuple[dict, list[str]]:
    """Verify exact canonical legal notice bytes via Scripts/verify-bundled-notices.py."""
    # The shared reader also accepts a flat app layout. Never fall back to it for Ode.
    info = app / "Contents/Info.plist"
    if info.is_symlink() or not info.is_file():
        return {"status": "not_checked"}, ["Cannot verify notices without a regular Contents/Info.plist"]
    notices = _load_module("verify_bundled_notices", SCRIPTS_DIR / "verify-bundled-notices.py")
    try:
        canonical = notices.canonical_notices(repo)
        symlink_problems = _notice_symlink_problems(app / "Contents/Resources", list(canonical))
        if symlink_problems:
            return {"status": "mismatch"}, symlink_problems
        result = notices.verify(app, version, repo)
    except (OSError, ValueError, KeyError) as error:
        return {"status": "mismatch"}, [str(error)]
    return {"status": "matched", **result}, []


def _check_framework_entry_link(
    framework: Path,
    entry: str,
    expected_version: str,
    expected_target: Path,
) -> list[str]:
    link = framework / entry
    allowed_targets = (f"Versions/Current/{entry}", f"Versions/{expected_version}/{entry}")
    if not link.is_symlink():
        return [f"{CHROMIUM_FRAMEWORK_NAME}/{entry} must be a symlink into Versions/{expected_version}"]
    if str(link.readlink()) not in allowed_targets:
        return [f"{CHROMIUM_FRAMEWORK_NAME}/{entry} points to {str(link.readlink())!r}, expected Versions/Current/{entry!r}"]
    try:
        resolved = link.resolve(strict=True)
    except OSError as error:
        return [f"{CHROMIUM_FRAMEWORK_NAME}/{entry} does not resolve: {error}"]
    if resolved != expected_target.resolve():
        return [f"{CHROMIUM_FRAMEWORK_NAME}/{entry} does not resolve to Versions/{expected_version}/{entry}"]
    return []


def _check_chromium_framework_containment(app: Path, expected_version: str | None) -> list[str]:
    if not expected_version:
        return []
    framework = app / "Contents/Frameworks" / CHROMIUM_FRAMEWORK_NAME
    version_dir = framework / "Versions" / expected_version
    real_dirs = (framework, framework / "Versions", version_dir, version_dir / "Resources")
    for directory in real_dirs:
        if directory.is_symlink() or not directory.is_dir():
            return [f"Expected a real Chromium framework directory: {directory.relative_to(app)}"]
    real_files = (version_dir / "Chromium Framework", version_dir / "Resources/Info.plist")
    for file_path in real_files:
        if file_path.is_symlink() or not file_path.is_file():
            return [f"Expected a real Chromium framework file: {file_path.relative_to(app)}"]
    problems = _check_chromium_versions_dir(framework / "Versions", expected_version)
    if problems:
        return problems
    problems = _check_framework_entry_link(
        framework, "Chromium Framework", expected_version, version_dir / "Chromium Framework"
    )
    problems += _check_framework_entry_link(
        framework, "Resources", expected_version, version_dir / "Resources"
    )
    return problems


def check_embedded_engine(app: Path, repo: Path) -> tuple[dict, list[str]]:
    """Verify packaged engine version and ABI contract fingerprint against checkout."""
    compat = _load_module("check_chromium_compatibility", SCRIPTS_DIR / "control-plane/check-chromium-compatibility.py")
    _lock, recipe, lock_problems = compat.load_source_lock(repo)
    fingerprints, fp_problems = compat.inspect_repo_fingerprints(repo)
    pinned_version = recipe["chromium"] if recipe else None

    info = app / "Contents/Info.plist"
    if info.is_symlink() or not info.is_file():
        bundle_check, bundle_problems = {"status": "invalid"}, ["Expected a regular packaged Contents/Info.plist"]
    else:
        bundle_check, bundle_problems = compat.check_engine_bundle(app, pinned_version)
        if bundle_check.get("version_key") != "OdeChromiumEngineVersion":
            bundle_problems.append("Packaged Info.plist is missing OdeChromiumEngineVersion")
    containment_problems = _check_chromium_framework_containment(app, pinned_version)
    framework_check, framework_problems = {"status": "not_checked"}, []
    if pinned_version and not containment_problems:
        framework_check, framework_problems = compat.check_framework(
            app, pinned_version, fingerprints.get("engine_contract")
        )

    problems = lock_problems + fp_problems + bundle_problems + containment_problems + framework_problems
    summary = {
        "status": "matched" if not problems else "mismatch",
        "pinned_chromium_version": pinned_version,
        "engine_contract_fingerprint": fingerprints.get("engine_contract"),
        "bundle": bundle_check,
        "framework": framework_check,
    }
    return summary, problems


def verify_release_package(
    app: Path,
    repo: Path = REPOSITORY_ROOT,
    *,
    build_number: str,
    bundle_id: str = "com.odebrowser.ode",
    channel: str = "stable",
    automatic_updates: bool = True,
    ui_framework_name: str = DEFAULT_UI_FRAMEWORK,
) -> dict:
    """Verify all offline release invariants for a packaged Ode.app."""
    problems: list[str] = []
    if not BUILD_NUMBER_RE.fullmatch(build_number):
        problems.append(f"Invalid expected build number: {build_number!r}")
    if app.is_symlink() or not app.is_dir() or app.suffix != ".app":
        return _blocked_report(app, repo, problems + [f"Expected a real packaged .app directory: {app}"])
    for name in ("Contents", "Contents/Frameworks", "Contents/Resources", "Contents/Helpers", "Contents/PlugIns"):
        directory = app / name
        if directory.is_symlink() or not directory.is_dir():
            return _blocked_report(app, repo, problems + [f"Expected a real package directory: {directory}"])

    try:
        expected_version = read_marketing_version(repo)
    except (OSError, ValueError) as error:
        return _blocked_report(app, repo, problems + [str(error)])

    info_check, info_problems = check_info_plist(
        app, repo, expected_version=expected_version, build_number=build_number,
        bundle_id=bundle_id, channel=channel, automatic_updates=automatic_updates,
    )
    notices_check, notices_problems = check_bundled_notices(app, expected_version, repo)
    layout_check, layout_problems = check_host_layout(app, ui_framework_name)
    engine_check, engine_problems = check_embedded_engine(app, repo)
    helpers_check, helpers_problems = check_engine_helpers(
        app, bundle_id, expected_engine_version=engine_check.get("pinned_chromium_version"),
    )

    # Both standalone checks validate Versions before inspecting their own payloads.
    problems += info_problems + notices_problems + layout_problems + helpers_problems
    problems.extend(problem for problem in engine_problems if problem not in helpers_problems)
    verified = not problems
    return {
        "schema_version": 1,
        "verified": verified,
        "status": "verified" if verified else "blocked",
        "scope": "Offline packaged-bundle consistency only; signatures, notarization, managed grants, runtime, and security freshness are separate gates.",
        "runtime_capability": "not_tested",
        "security_freshness": "not_assessed",
        "app": str(app),
        "repo": str(repo),
        "expected_version": expected_version,
        "checks": {
            "info_plist": info_check,
            "bundled_notices": notices_check,
            "host_layout": layout_check,
            "engine_helpers": helpers_check,
            "embedded_engine": engine_check,
        },
        "problems": problems,
    }


def _blocked_report(app: Path, repo: Path, problems: list[str]) -> dict:
    return {
        "schema_version": 1,
        "verified": False,
        "status": "blocked",
        "scope": "Offline packaged-bundle consistency only; signatures, notarization, managed grants, runtime, and security freshness are separate gates.",
        "runtime_capability": "not_tested",
        "security_freshness": "not_assessed",
        "app": str(app),
        "repo": str(repo),
        "checks": {},
        "problems": problems,
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("app", type=Path, help="Packaged Ode.app bundle to verify")
    parser.add_argument("--repo", type=Path, default=REPOSITORY_ROOT, help="Ode repository checkout root")
    parser.add_argument("--build-number", required=True, help="Expected CFBundleVersion build number")
    parser.add_argument("--bundle-id", default="com.odebrowser.ode", help="Expected CFBundleIdentifier")
    parser.add_argument("--channel", default="stable", help="Expected OdeDefaultUpdateChannel")
    parser.add_argument("--ui-framework-name", default=DEFAULT_UI_FRAMEWORK, help="Expected product UI framework name")
    updates = parser.add_mutually_exclusive_group()
    updates.add_argument("--automatic-updates", dest="automatic_updates", action="store_true", default=True)
    updates.add_argument("--no-automatic-updates", dest="automatic_updates", action="store_false")
    args = parser.parse_args(argv)

    report = verify_release_package(
        args.app,
        args.repo.resolve(),
        build_number=args.build_number,
        bundle_id=args.bundle_id,
        channel=args.channel,
        automatic_updates=args.automatic_updates,
        ui_framework_name=args.ui_framework_name,
    )
    print(json.dumps(report, indent=2))
    return 0 if report["verified"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
