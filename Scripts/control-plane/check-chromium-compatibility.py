#!/usr/bin/env python3
"""Read-only offline Chromium engine compatibility and ABI preflight check.

Verifies exact engine key, generated ABI/header fingerprints, and pinned
Chromium version against supplied offline evidence, failing closed whenever
required evidence is missing, malformed, or mismatched. Never uses the network,
never mutates the repository, and never launches an app. A match is a
consistency check. It cannot authenticate a binary, prove runtime ABI
compatibility or establish that the pinned release is security-current.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import mmap
from xml.parsers.expat import ExpatError
from pathlib import Path
import plistlib
import re
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
if __name__ == "__main__":
    sys.dont_write_bytecode = True
import chromium_engine  # noqa: E402
from chromium_lock import (  # noqa: E402
    parse_evidence_json, provenance_architecture_problems, publication_recipe as parse_lock_recipe, read_source_lock,
)

HEX_BYTE_RE = re.compile(r"0x([0-9a-fA-F]{2})")
VERSION_RE = re.compile(r"[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+")
HEX64_RE = re.compile(r"[0-9a-f]{64}")
HEX40_RE = re.compile(r"[0-9a-f]{40}")

ENGINE_BOUNDARY_HEADERS = (
    "CrestEngines/Chromium/Apple/CrestChromiumHost.h",
    "CrestCore/native/ContentFilter/include/crest_content_filter.h",
    "CrestContracts/include/crest_core.h",
    "CrestContracts/include/crest_app.h",
    "CrestContracts/include/crest_engine.h",
    "CrestContracts/include/crest_engine_contract.h",
)

FINGERPRINT_SPECS = (
    ("c_app", "CrestContracts/include/crest_contracts.h",
     r"#define\s+CREST_CONTRACTS_FINGERPRINT\s*\{([^}]*)\}"),
    ("c_engine", "CrestContracts/include/crest_contracts.h",
     r"#define\s+CREST_ENGINE_CONTRACT_FINGERPRINT\s*\{([^}]*)\}"),
    ("cpp_engine", "CrestContracts/include/crest_engine_contract.h",
     r"kFingerprint\s*=\s*\{([^}]*)\}"),
    ("csharp_app", "OdeCore/src/OdeCore.Native/Generated/ContractCodec.g.cs",
     r"ReadOnlySpan<byte>\s+Fingerprint\s*=>\s*\[([^\]]*)\]"),
    ("csharp_engine", "OdeCore/src/OdeCore.Native/Generated/ContractCodec.g.cs",
     r"ReadOnlySpan<byte>\s+EngineFingerprint\s*=>\s*\[([^\]]*)\]"),
    ("swift_app", "OdeShared/Infrastructure/Core/Generated/CoreCodec.generated.swift",
     r"static\s+let\s+fingerprint\s*:\s*\[UInt8\]\s*=\s*\[([^\]]*)\]"),
    ("swift_engine", "OdeShared/Infrastructure/Core/Generated/CoreCodec.generated.swift",
     r"static\s+let\s+engineFingerprint\s*:\s*\[UInt8\]\s*=\s*\[([^\]]*)\]"),
)


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def parse_hex_fingerprint(text: str, pattern: str, label: str) -> str:
    match = re.search(pattern, text, re.DOTALL)
    if not match:
        raise ValueError(f"Missing fingerprint declaration: {label}")
    body = match.group(1)
    tokens = [token.strip() for token in body.split(",") if token.strip()]
    if len(tokens) != 32:
        raise ValueError(f"Invalid fingerprint length for {label}: expected 32 bytes, found {len(tokens)}")
    parsed = []
    for token in tokens:
        byte_match = HEX_BYTE_RE.fullmatch(token)
        if not byte_match:
            raise ValueError(f"Invalid fingerprint byte token in {label}: {token}")
        parsed.append(byte_match.group(1).lower())
    return "".join(parsed)


def load_source_lock(repo: Path) -> tuple[dict | None, dict | None, list[str]]:
    lock_path = repo / "CrestEngines/Chromium/source.lock.json"
    if not lock_path.is_file():
        return None, None, ["Missing source lock: CrestEngines/Chromium/source.lock.json"]
    try:
        lock = read_source_lock(lock_path)
    except (OSError, ValueError) as error:
        return None, None, [str(error)]
    try:
        recipe = parse_lock_recipe(lock)
    except ValueError as error:
        return lock if isinstance(lock, dict) else None, None, [str(error)]
    return lock, recipe, []


def inspect_repo_fingerprints(repo: Path) -> tuple[dict, list[str]]:
    values: dict[str, str | None] = {}
    problems: list[str] = []
    cache: dict[str, str | None] = {}
    for key, rel_path, pattern in FINGERPRINT_SPECS:
        if rel_path not in cache:
            full = repo / rel_path
            try:
                cache[rel_path] = full.read_text(encoding="utf-8") if full.is_file() else None
            except (OSError, UnicodeDecodeError):
                cache[rel_path] = None
        text = cache[rel_path]
        if text is None:
            values[key] = None
            problems.append(f"Missing contract fingerprint source: {rel_path}")
            continue
        try:
            values[key] = parse_hex_fingerprint(text, pattern, f"{rel_path}:{key}")
        except ValueError as error:
            values[key] = None
            problems.append(str(error))
    app_set = {values[k] for k in ("c_app", "csharp_app", "swift_app") if values.get(k)}
    engine_set = {values[k] for k in ("c_engine", "cpp_engine", "csharp_engine", "swift_engine") if values.get(k)}
    if len(app_set) > 1:
        problems.append("App contract fingerprint mismatch across C header, C# codec, and Swift codec")
    if len(engine_set) > 1:
        problems.append("Engine contract fingerprint mismatch across C/C++ headers, C# codec, and Swift codec")
    info = {
        "app_contract": next(iter(app_set)) if len(app_set) == 1 else None,
        "engine_contract": next(iter(engine_set)) if len(engine_set) == 1 else None,
        "sources": values,
    }
    return info, problems


def check_provenance(provenance_path: Path | None, expected_key: str | None, expected_recipe: dict | None) -> tuple[dict, list[str]]:
    if provenance_path is None:
        return {"status": "missing"}, ["Missing engine provenance evidence (--provenance)"]
    if not provenance_path.is_file():
        return {"status": "missing", "path": str(provenance_path)}, [f"Engine provenance file not found: {provenance_path}"]
    try:
        data = parse_evidence_json(provenance_path.read_bytes(), "engine provenance")
    except (OSError, ValueError) as error:
        return {"status": "invalid", "path": str(provenance_path)}, [str(error)]
    if not isinstance(data, dict):
        return {"status": "invalid", "path": str(provenance_path)}, ["Invalid engine provenance metadata: expected object"]
    problems = _provenance_field_problems(data, expected_key, expected_recipe)
    if expected_key is None or expected_recipe is None:
        status = "unverified"
    else:
        status = "matched" if not problems else "mismatch"
    return {
        "status": status,
        "path": str(provenance_path),
        "engine_key": data.get("engineKey"),
        "chromium": data.get("chromium"),
        "source_commit": data.get("sourceCommit"),
    }, problems


def _provenance_field_problems(data: dict, expected_key: str | None, expected_recipe: dict | None) -> list[str]:
    problems = provenance_architecture_problems(data)
    actual_key = data.get("engineKey")
    if not isinstance(actual_key, str) or not HEX64_RE.fullmatch(actual_key):
        problems.append("Missing or invalid provenance engineKey")
    elif expected_key is not None and actual_key != expected_key:
        problems.append(f"Engine key mismatch: expected {expected_key}, provenance has {actual_key}")
    archive_sha = data.get("archiveSHA256")
    if not isinstance(archive_sha, str) or not HEX64_RE.fullmatch(archive_sha):
        problems.append("Missing or invalid provenance archiveSHA256")
    commit = data.get("sourceCommit")
    if not isinstance(commit, str) or not HEX40_RE.fullmatch(commit):
        problems.append("Missing or invalid provenance sourceCommit")
    if expected_recipe is None:
        return problems
    for field, expected in expected_recipe.items():
        actual = data.get(field)
        if type(actual) is not type(expected) or actual != expected:
            if field == "chromium":
                problems.append(f"Pinned Chromium version mismatch in provenance: expected {expected}, found {actual!r}")
            else:
                problems.append(f"Provenance mismatch: {field}")
    return problems


def _check_header_content(
    repo: Path,
    header_path: Path,
    raw: bytes,
    text: str,
    expected_fingerprint: str | None,
) -> tuple[str | None, list[str]]:
    problems: list[str] = []
    actual_fp: str | None = None
    try:
        actual_fp = parse_hex_fingerprint(text, r"kFingerprint\s*=\s*\{([^}]*)\}", str(header_path))
    except ValueError as error:
        problems.append(str(error))
    if actual_fp is not None and expected_fingerprint is not None and actual_fp != expected_fingerprint:
        problems.append(f"Engine header fingerprint mismatch: expected {expected_fingerprint}, found {actual_fp}")
    repo_header = repo / "CrestContracts/include/crest_engine_contract.h"
    if not repo_header.is_file():
        problems.append("Missing repository header: CrestContracts/include/crest_engine_contract.h")
    elif sha256_bytes(raw) != sha256_bytes(repo_header.read_bytes()):
        problems.append("Engine contract header bytes differ from repository CrestContracts/include/crest_engine_contract.h")
    return actual_fp, problems


def check_engine_header(
    repo: Path,
    expected_fingerprint: str | None,
    engine_header: Path | None,
    engine_source: Path | None,
) -> tuple[dict, list[str]]:
    if engine_header is None and engine_source is None:
        return {"status": "missing"}, ["Missing engine header evidence (--engine-header or --engine-source)"]
    header_path = engine_header if engine_header is not None else (
        engine_source / "chrome/browser/ui/crest/crest_engine_contract.h"
    )
    if not header_path.is_file():
        return {"status": "missing", "path": str(header_path)}, [f"Engine contract header not found: {header_path}"]
    try:
        raw = header_path.read_bytes()
        text = raw.decode("utf-8")
    except (OSError, UnicodeDecodeError) as error:
        return {"status": "invalid", "path": str(header_path)}, [f"Unreadable engine contract header: {error}"]
    actual_fp, problems = _check_header_content(repo, header_path, raw, text, expected_fingerprint)
    if engine_source is not None:
        problems += _check_source_boundary_headers(repo, engine_source)
    status = "mismatch" if problems else ("unverified" if expected_fingerprint is None else "matched")
    return {
        "status": status,
        "path": str(header_path),
        "fingerprint": actual_fp,
        "sha256": sha256_bytes(raw),
    }, problems


def _check_source_boundary_headers(repo: Path, engine_source: Path) -> list[str]:
    problems: list[str] = []
    for rel in ENGINE_BOUNDARY_HEADERS:
        repo_file = repo / rel
        target = engine_source / "chrome/browser/ui/crest" / repo_file.name
        if not repo_file.is_file():
            problems.append(f"Missing repository boundary header: {rel}")
        elif not target.is_file():
            problems.append(f"Missing engine checkout boundary header: {repo_file.name}")
        elif target.read_bytes() != repo_file.read_bytes():
            problems.append(f"Engine checkout boundary header differs from repository: {repo_file.name}")
    return problems


def check_engine_bundle(engine_app: Path | None, pinned_version: str | None) -> tuple[dict, list[str]]:
    if engine_app is None:
        return {"status": "missing"}, ["Missing engine bundle evidence (--engine-app)"]
    plist_path = engine_app / "Contents/Info.plist"
    if not plist_path.is_file():
        return {"status": "missing", "path": str(plist_path)}, [f"Engine bundle Info.plist not found: {plist_path}"]
    try:
        with plist_path.open("rb") as stream:
            info = plistlib.load(stream)
    except (OSError, plistlib.InvalidFileException, ValueError, ExpatError) as error:
        return {"status": "invalid", "path": str(plist_path)}, [f"Invalid engine bundle Info.plist: {error}"]
    if not isinstance(info, dict):
        return {"status": "invalid", "path": str(plist_path)}, ["Invalid engine bundle Info.plist: expected dictionary"]
    version_key = "OdeChromiumEngineVersion" if "OdeChromiumEngineVersion" in info else "CFBundleShortVersionString"
    actual = info.get(version_key)
    problems: list[str] = []
    if not isinstance(actual, str) or not VERSION_RE.fullmatch(actual):
        problems.append(f"Missing or invalid engine version ({version_key}) in {plist_path}")
    elif pinned_version is not None and actual != pinned_version:
        problems.append(f"Pinned Chromium version mismatch in bundle: expected {pinned_version}, found {actual}")
    if pinned_version is None and not problems:
        status = "unverified"
    else:
        status = "matched" if not problems else "mismatch"
    return {
        "status": status,
        "path": str(plist_path),
        "version_key": version_key,
        "version": actual,
    }, problems


def check_framework(app: Path | None, version: str | None, fingerprint: str | None) -> tuple[dict, list[str]]:
    """Catch mismatched or missing payloads even when the outer plist matches."""
    if app is None:
        return {"status": "missing"}, ["No Chromium framework supplied"]
    path = app / "Contents/Frameworks/Chromium Framework.framework"
    try:
        with (path / "Resources/Info.plist").open("rb") as stream:
            info = plistlib.load(stream)
        actual = info.get("CFBundleShortVersionString") if isinstance(info, dict) else None
        with (path / "Chromium Framework").open("rb") as binary:
            with mmap.mmap(binary.fileno(), 0, access=mmap.ACCESS_READ) as data:
                present = bool(fingerprint and data.find(bytes.fromhex(fingerprint)) >= 0)
    except (OSError, plistlib.InvalidFileException, ValueError, ExpatError) as error:
        return {"status": "invalid"}, [f"Cannot inspect embedded Chromium framework: {error}"]
    problems = []
    if not version or not isinstance(actual, str) or actual != version:
        problems.append("Embedded Chromium framework version does not match the source lock")
    if not present:
        problems.append("Engine contract fingerprint not found in embedded Chromium framework")
    return {
        "status": "mismatch" if problems else "matched",
        "version": actual if isinstance(actual, str) else None,
        "contains_engine_fingerprint": present,
    }, problems


def _git_ref_files(repo: Path, ref: str, name: str) -> tuple[list[str], list[dict]]:
    out = subprocess.check_output(
        ["git", "--no-lazy-fetch", "-C", str(repo), "ls-tree", "-r", "--name-only", ref, "--", name],
        text=True, stderr=subprocess.PIPE,
    )
    ref_files = sorted(line for line in out.splitlines() if line)
    path = repo / name
    if path.is_dir():
        wt_files = sorted(p.relative_to(repo).as_posix() for p in path.rglob("*") if p.is_file())
    elif path.is_file():
        wt_files = [name]
    else:
        wt_files = []
    differing = [{"path": p, "reason": "only_in_working_tree"} for p in sorted(set(wt_files) - set(ref_files))]
    differing += [{"path": p, "reason": "missing_in_working_tree"} for p in sorted(set(ref_files) - set(wt_files))]
    return ref_files, differing


def compare_git_ref_key(repo: Path, ref: str, working_tree_key: str | None) -> tuple[dict, list[str]]:
    digest = hashlib.sha256()
    differing: list[dict] = []
    try:
        commit = subprocess.check_output(
            ["git", "--no-lazy-fetch", "-C", str(repo), "rev-parse", "--verify", "--end-of-options", ref + "^{commit}"],
            text=True, stderr=subprocess.PIPE,
        ).strip()
        for name in chromium_engine.INPUTS:
            ref_files, dir_diffs = _git_ref_files(repo, commit, name)
            differing += dir_diffs
            for rel in ref_files:
                ref_bytes = subprocess.check_output(
                    ["git", "--no-lazy-fetch", "-C", str(repo), "cat-file", "blob", f"{commit}:{rel}"], stderr=subprocess.PIPE
                )
                ref_hash = sha256_bytes(ref_bytes)
                digest.update(rel.encode() + b"\0")
                digest.update(ref_hash.encode() + b"\n")
                wt_file = repo / rel
                if wt_file.is_file():
                    wt_hash = sha256_bytes(wt_file.read_bytes())
                    if wt_hash != ref_hash:
                        differing.append({"path": rel, "reason": "content_differs", "ref_sha256": ref_hash, "working_tree_sha256": wt_hash})
    except (subprocess.SubprocessError, OSError) as error:
        return {"status": "error", "ref": ref}, [f"Cannot inspect git ref {ref}: {error}"]
    ref_key = digest.hexdigest()
    problems = []
    if working_tree_key is None:
        status = "unverified"
    elif ref_key != working_tree_key or differing:
        status = "mismatch"
        problems.append(
            f"Engine key differs from {ref}: {ref_key[:16]} ({ref}) vs {working_tree_key[:16]} (working tree)"
        )
    else:
        status = "matched"
    return {
        "status": status,
        "ref": ref,
        "ref_engine_key": ref_key,
        "ref_engine_tag": chromium_engine.release_tag(ref_key),
        "working_tree_engine_key": working_tree_key,
        "working_tree_engine_tag": chromium_engine.release_tag(working_tree_key) if working_tree_key else None,
        "differing_inputs": differing,
    }, problems


def inspect_compatibility(
    repo: Path,
    provenance: Path | None = None,
    engine_header: Path | None = None,
    engine_source: Path | None = None,
    engine_app: Path | None = None,
    compare_git_ref: str | None = None,
) -> dict:
    problems: list[str] = []
    _lock, recipe, lock_problems = load_source_lock(repo)
    problems += lock_problems
    repo_key: str | None = None
    try:
        repo_key = chromium_engine.engine_key(repo)
    except (SystemExit, OSError) as error:
        problems.append(str(error))
    fingerprints, fp_problems = inspect_repo_fingerprints(repo)
    problems += fp_problems

    prov_check, prov_problems = check_provenance(provenance, repo_key, recipe)
    header_check, header_problems = check_engine_header(
        repo, fingerprints["engine_contract"], engine_header, engine_source
    )
    bundle_check, bundle_problems = check_engine_bundle(
        engine_app, recipe["chromium"] if recipe else None
    )
    framework_check, framework_problems = check_framework(
        engine_app, recipe["chromium"] if recipe else None, fingerprints["engine_contract"]
    )
    problems += prov_problems + header_problems + bundle_problems + framework_problems

    checks = {
        "repo_abi_fingerprints": {"status": "matched" if not fp_problems else "mismatch", **fingerprints},
        "engine_key_provenance": prov_check,
        "engine_header_fingerprint": header_check,
        "engine_bundle_version": bundle_check,
        "embedded_framework": framework_check,
    }
    if compare_git_ref is not None:
        ref_check, ref_problems = compare_git_ref_key(repo, compare_git_ref, repo_key)
        checks["git_ref_engine_key"] = ref_check
        problems += ref_problems

    compatible = not problems
    return {
        "schema_version": 1,
        "compatible": compatible,
        "scope": "Offline consistency only. Authenticity, runtime ABI and security currency require separate verification.",
        "status": "compatible" if compatible else "blocked",
        "repo": {
            "path": str(repo),
            "engine_key": repo_key,
            "engine_tag": chromium_engine.release_tag(repo_key) if repo_key else None,
            "pinned_chromium_version": recipe["chromium"] if recipe else None,
            "app_contract_fingerprint": fingerprints["app_contract"],
            "engine_contract_fingerprint": fingerprints["engine_contract"],
        },
        "checks": checks,
        "problems": problems,
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", type=Path, default=Path(__file__).resolve().parents[2])
    parser.add_argument("--provenance", type=Path, help="Offline engine provenance sidecar (.zip.json)")
    header_group = parser.add_mutually_exclusive_group()
    header_group.add_argument("--engine-header", type=Path, help="Target engine's crest_engine_contract.h")
    header_group.add_argument("--engine-source", type=Path, help="External Chromium checkout holding applied host headers")
    parser.add_argument("--engine-app", type=Path, help="Prebuilt Chromium.app or packaged app bundle")
    parser.add_argument("--compare-git-ref", help="Optional git ref (e.g. HEAD) to compare engine key inputs against")
    args = parser.parse_args(argv)

    report = inspect_compatibility(
        repo=args.repo.resolve(),
        provenance=args.provenance.resolve() if args.provenance else None,
        engine_header=args.engine_header.resolve() if args.engine_header else None,
        engine_source=args.engine_source.resolve() if args.engine_source else None,
        engine_app=args.engine_app.resolve() if args.engine_app else None,
        compare_git_ref=args.compare_git_ref,
    )
    print(json.dumps(report, indent=2))
    return 0 if report["compatible"] else 1


if __name__ == "__main__":
    sys.exit(main())
