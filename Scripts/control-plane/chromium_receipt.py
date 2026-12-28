"""Local, per-preparation build evidence. No publisher or release trust decisions."""
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import sys
import unicodedata

import chromium_engine
from chromium_lock import parse_evidence_json, publication_recipe

GENERATION = "build-generation.json"
RECEIPT = "build-receipt.json"
NAMES = (GENERATION, RECEIPT)


def encode(value):
    return (json.dumps(value, sort_keys=True, separators=(",", ":"), allow_nan=False) + "\n").encode()


def _stamp(info):
    return (info.st_dev, info.st_ino, info.st_mode, info.st_nlink, info.st_size, info.st_mtime_ns, info.st_ctime_ns)


def _file(path, info):
    if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
        raise ValueError(f"Expected an unshared regular file: {path}")
    with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW), "rb") as stream:
        if _stamp(os.fstat(stream.fileno())) != _stamp(info):
            raise ValueError(f"File changed while opening: {path}")
        return hashlib.file_digest(stream, "sha256").hexdigest()


def _destination(link, entries):
    pending = list(link.parts)
    here = Path(".")
    hops = 0
    while pending:
        part = pending.pop(0)
        if part in ("", "."):
            continue
        if part == "..":
            if here == Path("."):
                raise ValueError(f"Link leaves bundle: {link}")
            here = here.parent
            continue
        child = here / part
        record = entries.get(child)
        if not record:
            raise ValueError(f"Missing link target: {child}")
        if record[0] == "link":
            target = Path(record[2])
            hops += 1
            if target.is_absolute() or hops > 40:
                raise ValueError(f"Invalid link chain: {link}")
            # Preserve trailing slash and '/.': the preceding component must be a directory.
            pending[:0] = record[2].split("/")
        else:
            if pending and record[0] != "dir":
                raise ValueError(f"Invalid link path: {link}")
            here = child
    return here


def _check_links(entries):
    children = {p: [] for p, row in entries.items() if row[0] == "dir"}
    for path, row in entries.items():
        if path.parts:
            target = _destination(path, entries) if row[0] == "link" else path
            if target in children:
                children[path.parent].append(target)
    done, active = set(), set()

    def visit(path):
        if path in active:
            raise ValueError(f"Directory cycle: {path}")
        if path not in done:
            active.add(path)
            for child in children[path]:
                visit(child)
            active.remove(path)
            done.add(path)

    visit(Path("."))


def has_attributes(path):
    if hasattr(os, "listxattr"):
        return bool(os.listxattr(path, follow_symlinks=False))
    if sys.platform != "darwin":
        raise ValueError("Cannot verify extended attributes")
    # CPython exposes os.listxattr on Linux. Darwin uses a fourth options argument.
    import ctypes
    listing = ctypes.CDLL(None, use_errno=True).listxattr
    listing.argtypes = [ctypes.c_char_p, ctypes.c_void_p, ctypes.c_size_t, ctypes.c_int]
    listing.restype = ctypes.c_ssize_t
    buffer = ctypes.create_string_buffer(4096)
    size = listing(os.fsencode(path), buffer, len(buffer), 1)  # XATTR_NOFOLLOW
    if size < 0:
        raise OSError(ctypes.get_errno(), "Cannot inspect extended attributes", path)
    # Local process provenance is assigned even to newly created empty directories.
    return buffer.raw[:size] not in (b"", b"com.apple.provenance\0")


def _unchanged(stamps):
    for path, stamp in stamps.items():
        if _stamp(path.lstat()) != stamp:
            raise ValueError(f"Bundle changed during hashing: {path}")


def manifest(root, *, observed=None):
    """Hash a canonical stream including the root, empty directories and literal links."""
    entries, stamps = {}, {}
    device = root.lstat().st_dev

    def collect(path):
        relative = path.relative_to(root)
        info = path.lstat()
        stamps[path] = _stamp(info)
        if info.st_dev != device or has_attributes(path):
            raise ValueError(f"Unsupported mount or extended attributes: {path}")
        mode = stat.S_IMODE(info.st_mode)
        if stat.S_ISDIR(info.st_mode):
            entries[relative] = ("dir", mode)
            names = sorted(os.listdir(path))
            if len({unicodedata.normalize("NFD", n).casefold() for n in names}) != len(names):
                raise ValueError(f"Ambiguous bundle names in {path}")
            for name in names:
                name.encode("utf-8")
                collect(path / name)
        elif stat.S_ISLNK(info.st_mode) and relative.parts and info.st_nlink == 1:
            entries[relative] = ("link", mode, os.readlink(path))
        else:
            if not relative.parts:
                raise ValueError("Bundle must be a directory")
            entries[relative] = ("file", mode, info.st_size, _file(path, info))

    collect(root)
    _check_links(entries)
    digest = hashlib.sha256(b"ode-bundle-v1\n")
    total = 0
    for path, row in entries.items():
        digest.update(encode([path.as_posix(), *row]))
        if row[0] == "file":
            total += row[2]
    _unchanged(stamps)
    if observed is not None:
        observed.update(stamps)
    return {"sha256": digest.hexdigest(), "entries": len(entries), "bytes": total}


def _hex(value, size):
    return isinstance(value, str) and re.fullmatch(f"[0-9a-f]{{{size}}}", value)


def _validate_receipt_bundle(row):
    bundle = row.get("bundle")
    if (row.get("architecture") != "arm64" or not _hex(row.get("argsSHA256"), 64)
            or not _hex(row.get("commit"), 40) or not isinstance(bundle, dict)
            or bundle.keys() != {"sha256", "entries", "bytes"} or not _hex(bundle["sha256"], 64)
            or any(type(bundle[k]) is not int or bundle[k] <= 0 for k in ("entries", "bytes"))):
        raise ValueError("Invalid build receipt")


def _validate_receipt_recipe(tree, row):
    recipe = row.get("recipe")
    expected = publication_recipe(tree.lock)
    if (not isinstance(recipe, dict) or recipe.keys() != expected.keys()
            or not _hex(recipe.get("pgoSHA256"), 64) or not isinstance(recipe.get("sdkVersion"), str)
            or not re.fullmatch(r"[0-9]+(?:\.[0-9]+)*", recipe["sdkVersion"])
            or encode({**recipe, "pgoSHA256": expected["pgoSHA256"], "sdkVersion": expected["sdkVersion"]})
            != encode(expected)):
        raise ValueError("Invalid build recipe")


def _parse(tree, name, data):
    row = parse_evidence_json(data, name)
    if (not isinstance(row, dict) or type(row.get("schemaVersion")) is not int or row["schemaVersion"] != 1
            or row.get("preparationKey") != tree.key or row.get("source") != str(tree.source)
            or not _hex(row.get("generation"), 32) or not _hex(row.get("engineKey"), 64)):
        raise ValueError(f"Invalid build evidence: {name}")
    fields = {"schemaVersion", "generation", "engineKey", "preparationKey", "source"}
    if name == RECEIPT:
        fields.update(("recipe", "architecture", "argsSHA256", "bundle", "commit"))
        _validate_receipt_bundle(row)
        _validate_receipt_recipe(tree, row)
    if row.keys() != fields:
        raise ValueError(f"Unexpected build evidence fields: {name}")
    return row


def records(tree, state):
    result = {name: _parse(tree, name, data) for name, (_, data) in state.items() if data is not None}
    if RECEIPT in result and GENERATION not in result:
        raise ValueError("Receipt without build generation")
    return result


def _output(tree, *, observed=None):
    output = tree.source / "out/CrestBaseline"
    app = output / "Chromium.app"
    binary = app / "Contents/MacOS/Chromium"
    if not (binary.is_file() and binary.stat().st_mode & 0o111 and (app / "Contents/Info.plist").is_file()):
        raise ValueError("Incomplete Chromium bundle")
    arguments = output / "args.gn"
    if observed is not None:
        observed[arguments] = _stamp(arguments.lstat())
    return {"argsSHA256": hashlib.sha256(arguments.read_bytes()).hexdigest(),
            "bundle": manifest(app, observed=observed)}


def verify(tree):
    state = tree.evidence()
    rows = records(tree, state)
    active, receipt = rows.get(GENERATION), rows.get(RECEIPT)
    if not active or not receipt or any(receipt[k] != v for k, v in active.items()):
        raise ValueError("Missing or stale generation")
    if (active["engineKey"] != chromium_engine.engine_key(tree.repo)
            or encode(receipt["recipe"]) != encode(publication_recipe(tree.lock))):
        raise ValueError("Build inputs changed")
    observed = {}
    output = _output(tree, observed=observed)
    _unchanged(observed)
    if (any(receipt[k] != v for k, v in output.items())
            or active["engineKey"] != chromium_engine.engine_key(tree.repo) or state != tree.evidence()):
        raise ValueError("Build output or evidence changed")
    tree.writer()
    return receipt


class Attempt:
    """Install the generation before mutation. Only a matching completed receipt can authorize output."""
    def __init__(self, tree, generation=None):
        self.tree = tree
        self.state = tree.evidence()
        prior = records(tree, self.state)
        if generation is None:
            if tree.child_fd is not None:
                raise ValueError("Child operation cannot advance generation")
            self.ticket = os.urandom(32)
            generation = hashlib.sha256(self.ticket).hexdigest()[:32]
            if any(row["generation"] == generation for row in prior.values()):
                raise ValueError("Repeated build generation")
            self.active = {"schemaVersion": 1, "generation": generation, "preparationKey": tree.key,
                           "source": str(tree.source), "engineKey": chromium_engine.engine_key(tree.repo)}
            _parse(tree, GENERATION, encode(self.active))
            self.write(GENERATION, self.active)
        else:
            if not tree.ticket or hashlib.sha256(tree.ticket).hexdigest()[:32] != generation:
                raise ValueError("Missing live operation for generation")
            self.active = prior.get(GENERATION)
            if not self.active or self.active["generation"] != generation:
                raise ValueError("Missing or wrong build generation")
        if prior.get(RECEIPT, {}).get("generation") == generation:
            raise ValueError("Build generation already completed")
        self.check()

    def check(self):
        if self.tree.child_fd is None and self.ticket is None:
            raise ValueError("Expired build operation")
        if self.state[RECEIPT][1] and records(self.tree, self.state)[RECEIPT]["generation"] == self.active["generation"]:
            raise ValueError("Build generation already completed")
        if self.active["engineKey"] != chromium_engine.engine_key(self.tree.repo) or self.state != self.tree.evidence():
            raise ValueError("Build generation or inputs changed")
        self.tree.writer()

    def write(self, name, row, observed=None):
        if self.tree.child_fd is not None or self.ticket is None:
            raise ValueError("Expired or unauthorized evidence writer")
        def before_replace():
            if observed:
                _unchanged(observed)
            if self.active["engineKey"] != chromium_engine.engine_key(self.tree.repo):
                raise ValueError("Engine inputs changed during evidence write")

        data = encode(row)
        identity = self.tree.write_evidence(name, data, self.state, before_replace)
        self.state[name] = (identity, data)
        if self.state != self.tree.evidence():
            raise ValueError("Installed build evidence changed")

    def finish(self, commit, smoke, sdk, matches):
        self.check()
        if not matches(self.tree.source, self.tree.lock, sdk):
            raise ValueError("Build configuration changed")
        output = _output(self.tree)
        self.check()
        smoke()
        self.check()
        revision = commit()
        self.check()
        observed = {}
        if not matches(self.tree.source, self.tree.lock, sdk) or _output(self.tree, observed=observed) != output:
            raise ValueError("Build output changed during smoke check")
        row = dict(self.active, architecture="arm64", recipe=publication_recipe(self.tree.lock),
                   commit=revision, **output)
        _parse(self.tree, RECEIPT, encode(row))
        self.check()
        self.write(RECEIPT, row, observed)
        return row
