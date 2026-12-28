"""Shared ARM64 Chromium lock validation for build configuration and artifact checks."""
from __future__ import annotations

import hashlib
import json
from pathlib import Path
import re


def parse_evidence_json(text: str | bytes, label: str):
    def unique_fields(pairs):
        fields = {}
        for key, value in pairs:
            if key in fields:
                raise ValueError(f"Invalid {label} JSON: duplicate field {key}")
            fields[key] = value
        return fields

    try:
        return json.loads(text, object_pairs_hook=unique_fields)
    except (json.JSONDecodeError, UnicodeDecodeError) as error:
        raise ValueError(f"Invalid {label} JSON: {error}") from error


def read_source_lock(path: Path):
    return parse_evidence_json(path.read_bytes(), "source lock")


def provenance_architecture_problems(data: dict) -> list[str]:
    if "architectures" in data or not targets_arm64(data):
        return ["Provenance architecture conflicts with the arm64 artifact"]
    # Provenance schema 1 binds PGO by digest only. Even a legacy receipt
    # without a profile filename must never admit a second source of identity.
    unsupported = data.keys() & {"pgoProfile", "pgoProfileFile", "output", "performanceInputs",
                                 "pgo_data_path", "chrome_pgo_phase", "buildArguments",
                                 "developmentBuildArguments", "performanceBuildArguments"}
    if unsupported:
        return ["Unsupported PGO provenance fields: " + ", ".join(sorted(unsupported))]
    return []


def targets_arm64(data: dict) -> bool:
    return all(data[key] == "arm64" for key in ("architecture", "arch", "target_cpu") if key in data)


# The product asset is always arm64. Never select by dictionary order or host CPU.
PROFILES = {
    "arm64": ("out/CrestBaseline", "chrome/build/mac-arm.pgo.txt", "chrome-mac-arm"),
    "x64": ("out/CrestBaseline-x64", "chrome/build/mac.pgo.txt", "chrome-mac"),
}


def validate_profile_name(name, prefix, version, field):
    # Chromium identifies the branch in the filename, not the patch release.
    # The prepared source pointer and file digest must still match independently.
    branch = version.split(".")[2]
    pattern = f"{prefix}-{branch}-" + r"[0-9]+-[0-9a-f]{40}-[0-9a-f]{40}\.profdata"
    if not isinstance(name, str) or not re.fullmatch(pattern, name):
        raise ValueError(f"Invalid source lock field: {field}.pgoProfile")


def _require_sha256(value, field: str) -> str:
    if not isinstance(value, str) or not re.fullmatch(r"[0-9a-f]{64}", value):
        raise ValueError(f"Invalid source lock field: {field}")
    return value


def _validate_legacy_profile_digest(lock: dict, inputs: dict) -> str:
    # Legacy schema 1 and 2 receipts only require the flat digest.
    if "architectures" in inputs or "pgoProfileFile" in inputs:
        raise ValueError("Unexpected architecture fields in legacy performanceInputs")
    if "pgoProfile" in inputs:
        validate_profile_name(inputs["pgoProfile"], PROFILES["arm64"][2],
                              lock["chromium"]["version"], "performanceInputs")
    return _require_sha256(inputs.get("pgoSHA256"), "performanceInputs.pgoSHA256")


def _validate_architecture_entry(arch: str, entry, version: str) -> str:
    field = f"architectures.{arch}"
    if not isinstance(entry, dict) or set(entry) != {"output", "pgoProfileFile", "pgoProfile", "pgoSHA256"}:
        raise ValueError(f"Invalid source lock field: {field}")
    output, pointer, prefix = PROFILES[arch]
    if entry["output"] != output or entry["pgoProfileFile"] != pointer:
        raise ValueError(f"Unexpected output or PGO pointer for {field}")
    validate_profile_name(entry["pgoProfile"], prefix, version, field)
    return _require_sha256(entry["pgoSHA256"], f"{field}.pgoSHA256")


def arm64_profile_digest(lock: dict) -> str:
    inputs = lock["performanceInputs"]
    if not targets_arm64(lock) or not targets_arm64(inputs):
        raise ValueError("Source lock architecture conflicts with the arm64 artifact")
    for section in ("buildArguments", "developmentBuildArguments", "performanceBuildArguments"):
        args = lock.get(section, {})
        if not isinstance(args, dict) or not targets_arm64(args):
            raise ValueError(f"Invalid source lock field: {section}.target_cpu")

    if "architectures" not in lock:
        return _validate_legacy_profile_digest(lock, inputs)

    entries = lock["architectures"]
    if (lock["schemaVersion"] != 2 or not isinstance(entries, dict)
            or "arm64" not in entries or not entries.keys() <= PROFILES.keys()):
        raise ValueError("Invalid source lock field: architectures")
    if set(inputs) != {"macSDKVersion"}:
        raise ValueError("Ambiguous performanceInputs with per-architecture PGO profiles")

    digests = {arch: _validate_architecture_entry(arch, entry, lock["chromium"]["version"])
               for arch, entry in entries.items()}
    selected = digests["arm64"]
    if "x64" in digests and selected == digests["x64"]:
        raise ValueError("Indistinguishable arm64 and x64 PGO digests")
    return selected


def validate_pgo_phases(lock):
    # Historical evidence can omit the GN presets entirely. When supplied,
    # each mode owns its phase, without an ambiguous common override.
    phases = {"developmentBuildArguments": 0, "performanceBuildArguments": 2}
    if "chrome_pgo_phase" in lock.get("buildArguments", {}):
        raise ValueError("chrome_pgo_phase must be set separately for each build mode")
    if phases.keys().isdisjoint(lock):
        return
    for section, expected in phases.items():
        phase = lock.get(section, {}).get("chrome_pgo_phase")
        if type(phase) is not int or phase != expected:
            raise ValueError(f"Expected integer {expected} for {section}.chrome_pgo_phase")


def publication_recipe(lock):
    """Validate the source identity before comparing publisher provenance schema 1."""
    if not isinstance(lock, dict):
        raise ValueError("Invalid source lock: expected object")
    schema = lock.get("schemaVersion")
    if type(schema) is not int:
        raise ValueError("Invalid source lock field: schemaVersion (expected integer)")
    if schema not in (1, 2):
        raise ValueError("Unsupported source lock schemaVersion: " + str(schema))

    def required(path, pattern=None):
        value = lock
        for part in path.split("."):
            if not isinstance(value, dict):
                raise ValueError("Invalid source lock field: " + path)
            value = value.get(part)
        if (not isinstance(value, str) or not value.strip()
                or (pattern is not None and not re.fullmatch(pattern, value))):
            raise ValueError("Invalid source lock field: " + path)
        return value

    required("status")
    expected = {"schemaVersion": 1, "configuration": "performance",
                "chromium": required("chromium.version", r"[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+"),
                "sdkVersion": required("performanceInputs.macSDKVersion", r"[0-9]+(?:\.[0-9]+)*"),
                "pgoSHA256": arm64_profile_digest(lock)}
    validate_pgo_phases(lock)
    # Both publishers emit provenance schema 1. The lock schema selects the
    # source binding; missing fields must never fall back to the other recipe.
    if schema == 1:
        expected["upstreamCommit"] = required("ungoogledMac.commit", r"[0-9a-f]{40}")
    else:
        expected["sourceArchiveSHA256"] = required("chromium.sourceArchiveSha256", r"[0-9a-f]{64}")
    return expected


def require_archive_lock(lock):
    """A historical upstream commit cannot identify a prepared source archive."""
    if not isinstance(lock, dict) or type(lock.get("schemaVersion")) is not int or lock["schemaVersion"] != 2:
        raise ValueError("Chromium archive preparation and refresh require a schema 2 source lock")
    chromium = lock.get("chromium")
    archive = chromium.get("sourceArchive") if isinstance(chromium, dict) else None
    if not isinstance(archive, str) or not archive.strip():
        raise ValueError("Missing or invalid chromium.sourceArchive")
    for field, kind in (("dependencies", list), ("cipd", dict), ("crestPatches", dict)):
        if not isinstance(lock.get(field), kind):
            raise ValueError(f"Invalid archive preparation field: {field}")


def build_configuration(lock, mode):
    """Resolve only Ode's ARM64 output, regardless of the host or JSON order."""
    recipe = publication_recipe(lock)
    if mode not in ("development", "performance"):
        raise ValueError("Unsupported Chromium configuration")
    for section in ("buildArguments", "developmentBuildArguments", "performanceBuildArguments"):
        flags = lock.get(section)
        if not isinstance(flags, dict) or flags.keys() & {"pgo_data_path", "mac_sdk_path"}:
            raise ValueError(f"Missing or conflicting source lock field: {section}")
        for key, value in flags.items():
            if not re.fullmatch(r"[A-Za-z_][A-Za-z_0-9]*", key) or type(value) not in (str, int, bool):
                raise ValueError(f"Invalid GN setting in {section}")
    settings = {**lock["buildArguments"], **lock[mode + "BuildArguments"], "target_cpu": "arm64"}
    entry = lock["architectures"]["arm64"] if "architectures" in lock else lock["performanceInputs"]
    if "pgoProfile" not in entry:
        raise ValueError("A build requires the pinned ARM64 PGO profile filename")
    return settings, {"pgoProfile": entry["pgoProfile"], "pgoSHA256": recipe["pgoSHA256"],
                      "macSDKVersion": recipe["sdkVersion"]}


def validate_performance_files(source: Path, sdk: Path, profile: Path, expected: dict) -> None:
    """Check the same prepared inputs before GN generation and configuration reuse."""
    settings = parse_evidence_json((sdk / "SDKSettings.json").read_bytes(), "SDK settings")
    if not isinstance(settings, dict) or settings.get("Version") != expected["macSDKVersion"]:
        raise ValueError(f"Use the compatible macOS {expected['macSDKVersion']} SDK")
    name = (source / PROFILES["arm64"][1]).read_text().strip()
    if name != expected["pgoProfile"] or profile.name != name:
        raise ValueError("PGO profile does not match the pinned Chromium source")
    if not profile.is_file():
        raise ValueError("PGO profile is missing")
    with profile.open("rb") as stream:
        if hashlib.file_digest(stream, "sha256").hexdigest() != expected["pgoSHA256"]:
            raise ValueError("PGO profile checksum does not match the lock")
    # V8 uses this separately from Chromium's mac-arm PGO data.
    if not (source / "v8/tools/builtins-pgo/profiles/x64.profile").is_file():
        raise ValueError("V8 builtin optimization profile is missing")
