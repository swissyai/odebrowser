"""Execute the reviewed macOS release script only inside a synthetic, sandboxed toolchain."""
import contextlib
import hashlib
import os
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile
import unittest
from unittest import mock


SOURCE = Path(__file__).resolve().parents[1] / "release-ode.sh"
# Review every new command, redirection and trap against the sandbox before updating this pin.
REVIEWED = "e548437a984702f9a1188ab87d46c403fdd70a2bb6da42f68a471dff325382e6"
SANDBOX = Path("/usr/bin/sandbox-exec")
TOKEN = "0123456789abcdef" * 4
TAG = "chromium-engine-1234567890abcdef"
TEAM = "WUMLCL8SAZ"
BUNDLE = "com.odebrowser.ode"
BUILD = "202601010001"
PROFILE = "Scripts/asc-developer-id-profile.py"


def reviewed_source():
    if SOURCE.is_symlink() or not SOURCE.is_file():
        raise RuntimeError("Expected a regular release script")
    data = SOURCE.read_bytes()
    if hashlib.sha256(data).hexdigest() != REVIEWED:
        raise RuntimeError("Review the changed release script before running the wiring fixture")
    return data


@contextlib.contextmanager
def workspace():
    # Ignore TMPDIR and never recursively delete a path supplied by the environment or the script.
    root = Path(tempfile.mkdtemp(prefix="ode-wiring-", dir="/private/tmp"))
    owned = {root: root.lstat()}

    def create(path, data=None, *, executable=False):
        if path.parent not in owned or path in owned or path.name in ("", ".", ".."):
            raise RuntimeError("Unexpected fixture path")
        if data is None:
            path.mkdir(mode=0o700)
        else:
            with path.open("xb") as stream:
                stream.write(data)
            path.chmod(0o500 if executable else 0o400)
        owned[path] = path.lstat()
        return path

    try:
        yield root, create
    finally:
        for path, original in owned.items():
            if not os.path.samestat(path.lstat(), original):
                raise RuntimeError(f"Refusing cleanup of replaced fixture {path}")
        for path in reversed(owned):
            if not os.path.samestat(path.lstat(), owned[path]):
                raise RuntimeError(f"Refusing cleanup of replaced fixture {path}")
            if path.is_dir():
                path.rmdir()  # Unknown files cause a failure and are left alone.
            else:
                path.unlink()


# No tool search outside the generated stubs. Even a literal executable path is subject to
# the kernel policy. Only two pre-created files can be written, neither can be replaced.
POLICY = """
(version 1)
(allow default)
(deny network*)
(deny process-exec)
(deny file-write*)
(deny file-read* (subpath "/Users") (subpath "/Library") (subpath "/Volumes")
      (subpath "/private/tmp") (subpath "/private/var/folders") (subpath "/private/var/root")
      (subpath "/private/var/tmp") (subpath "/opt") (subpath "/usr/local")
      (literal "/private/etc/zshenv") (subpath (param "REPO")) (subpath (param "USERHOME")))
(deny mach-lookup (global-name "com.apple.securityd") (global-name "com.apple.trustd"))
(allow file-read* (subpath (param "CASE")))
(allow file-write-data (literal "/dev/null") (literal (param "TRACE")) (literal (param "PLIST")))
(allow process-exec (literal "/bin/zsh") STUBS)
"""

# Confirm that a synthetic sibling is unreadable and a writable canary is protected before
# handing off to the identical copy. Never retry outside the sandbox.
PREFLIGHT = """
if ( : < "$1" ) 2>/dev/null || ( : >> canary ) 2>/dev/null; then exit 96; fi
shift
/bin/zsh -fn "$1" || exit 95
exec /bin/zsh -f "$@"
"""


def run_isolated(case, script, tools, env, args):
    if sys.platform != "darwin" or not SANDBOX.is_file() or not os.access(SANDBOX, os.X_OK):
        raise RuntimeError("macOS sandbox-exec is required for release wiring")
    if script.is_symlink() or script.read_bytes() != reviewed_source():
        raise RuntimeError("Refusing a changed release script copy")
    if tools != [case / "bin" / name for name in TOOLS] or any(tool.is_symlink() for tool in tools):
        raise RuntimeError("Expected only the generated release stubs")
    stubs = " ".join(f'(literal "{tool}")' for tool in tools)
    params = {"REPO": SOURCE.parents[1], "USERHOME": Path.home(), "CASE": case,
              "TRACE": case / "trace", "PLIST": case / "work/entitlements.base.plist"}
    definitions = [arg for key, value in params.items() for arg in ("-D", f"{key}={value}")]
    return subprocess.run(
        [str(SANDBOX), *definitions, "-p", POLICY.replace("STUBS", stubs),
         "/bin/zsh", "-fc", PREFLIGHT, "guard", case.parent / "denied", script, *args],
        cwd=case, env=env, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=30, check=False,
    )


def stub(name, calls):
    # Drain the only pipeline before checking order. security logs before closing stdout.
    lines = ["#!/bin/zsh -f", "set -eu", 'trace="$HOME/../trace"']
    if name == "awk":
        lines.append("while IFS= read -r line; do :; done")
    lines += ["i=0", 'while IFS= read -r line; do (( ++i )); done < "$trace"']
    for index, (tool, args, reply, code) in enumerate(calls):
        if tool != name:
            continue
        checks = [f'$i == {index}', f'$# == {len(args)}']
        checks.extend(f'"${{{n}}}" == {shlex.quote(arg)}' for n, arg in enumerate(args, 1))
        if tool == "python3":
            checks.append('$ODE_CONTENT_FILTER_REPOSITORY == swissyai/odebrowser')
            if args[0].endswith("package-chromium-host.py"):
                checks.append('$ODE_DEFAULT_UPDATE_CHANNEL == stable')
        lines += ["if [[ " + " && ".join(checks) + " ]]; then",
                  f'  print -r -- {index}-{name} >> "$trace"',
                  f"  print -r -- {shlex.quote(reply)}", f"  exit {code}", "fi"]
    lines += [f'print -r -- unexpected-{name} >> "$trace"', "exit 97"]
    return ("\n".join(lines) + "\n").encode()


class Plan:
    """Independent expected argv and synthetic responses. No command is delegated to a real tool."""

    def __init__(self, case):
        self.calls = []
        self.case = case
        self.work = case / "work"
        self.app = self.work / "product/Ode.app"
        self.key = case / "home/.appstoreconnect/AuthKey.p8"
        self.derived = case / "home/Library/Developer/Xcode/DerivedData/Ode-Release"
        self.ui = self.derived / "Build/Products/Release/CrestChromiumUIProduct.framework"
        self.cache = case / "home/Library/Caches/Ode-release" / TAG

    def expect(self, command, reply="", code=0):
        # Fixture roots and synthetic arguments contain no whitespace unless explicitly quoted.
        name, *args = shlex.split(command)
        self.calls.append((name, args, reply, code))

    def arrange(self, check_only, token, cache_exit, invalid, private, verifier_exit,
                local_llm_helper=None, enhanced_seed_dir=None):
        self.prerequisites()
        if check_only:
            return
        self.selection(token, cache_exit)
        if not (cache_exit or invalid):
            self.package(token, private, verifier_exit, local_llm_helper=local_llm_helper)
            if not verifier_exit:
                self.finish(
                    token=token, private=private,
                    local_llm_helper=local_llm_helper, enhanced_seed_dir=enhanced_seed_dir)
        self.expect(f"find {self.work} -depth -delete")

    def prerequisites(self):
        self.expect("security find-identity -v -p codesigning")
        self.expect(r"""awk '/Developer ID Application: .*\(WUMLCL8SAZ\)/ { print $2; exit }'""", "fixture-id")
        self.expect("xcrun --find notarytool")
        self.expect("xcrun --find stapler")

    def selection(self, token, code):
        self.expect(f"mktemp -d {self.case}/tmp/ode-release.XXXXXX", str(self.work))
        self.expect("python3 Scripts/control-plane/chromium_engine.py tag", TAG)
        self.expect(f"python3 Scripts/control-plane/chromium_cache.py --entry {self.cache}", token, code)

    def package(self, token, private, verifier_exit, local_llm_helper=None):
        profile = self.work / "profile.provisionprofile"
        base = self.work / "entitlements.base.plist"
        entitlements = self.work / "entitlements.plist"
        self.expect(f"python3 -I {PROFILE} --key-id TEST --issuer ISSUER --key {self.key} "
                    f"--bundle-id {BUNDLE} --team {TEAM} --refresh-profile --output {profile}")
        self.expect(f"sed 's/$(AppIdentifierPrefix)/{TEAM}./' OdeMac/Configuration/Ode-Direct.entitlements")
        self.expect(f"python3 -I {PROFILE} --merge-entitlements {base} --profile {profile} "
                    f"--out-entitlements {entitlements}", "without-cloudkit")
        self.expect(f"plutil -lint {entitlements}")
        self.expect("dotnet publish src/OdeCore.Native -c Release -r osx-arm64 --nologo -v quiet")
        self.expect("xcodebuild build -quiet -project Ode.xcodeproj -scheme CrestChromiumUIProduct "
                    f"-configuration Release -destination generic/platform=macOS -derivedDataPath {self.derived} "
                    f"CURRENT_PROJECT_VERSION={BUILD} CODE_SIGNING_ALLOWED=NO")
        self.expect(f"mkdir -p {self.app.parent}")
        auto = "" if private else "--automatic-updates"
        llm = f"--local-llm-helper {local_llm_helper}" if local_llm_helper else ""
        core = self.case / "OdeCore/src/OdeCore.Native/bin/Release/net10.0/osx-arm64/publish/OdeCore.Native.dylib"
        self.expect(f"python3 Scripts/control-plane/package-chromium-host.py --browser {self.cache}/extracted/Chromium.app "
                    f"--product --distribution {auto} --engine-selection {token} --ui {self.ui} --core {core} "
                    f"--entitlements {entitlements} --provisioning-profile {profile} --without-cloudkit "
                    f"{llm} --signing-identity fixture-id --output {self.app}")
        self.expect(f"codesign --verify --deep --strict {self.app}")
        verify = "--no-automatic-updates" if private else "--automatic-updates"
        self.expect(f"python3 -I Scripts/verify-release-package.py {self.app} --build-number {BUILD} "
                    f"--bundle-id {BUNDLE} --channel stable {verify}", code=verifier_exit)

    def finish(self, *, token=TOKEN, private=False, local_llm_helper=None, enhanced_seed_dir=None):
        updates = self.case / "out/updates"
        dmg = updates / f"Ode-1.2.3-{BUILD}.dmg"
        notary = f"--key {self.key} --key-id TEST --issuer ISSUER --wait"
        for key, value in (("Identifier", BUNDLE), ("Version", BUILD), ("ShortVersionString", "1.2.3")):
            self.expect(f"defaults read {self.app}/Contents/Info CFBundle{key}", value)
        self.expect(f"ditto -c -k --keepParent {self.app} {self.work}/Ode.zip")
        self.expect(f"xcrun notarytool submit {self.work}/Ode.zip {notary}")
        self.expect(f"xcrun stapler staple {self.app}")
        self.expect(f"spctl --assess --type execute {self.app}")
        self.expect(f"mkdir -p {self.work}/image")
        self.expect(f"ditto {self.app} {self.work}/image/Ode.app")
        self.expect(f"ln -s /Applications {self.work}/image/Applications")
        self.expect(f"mkdir -p {updates}")
        self.expect(f"hdiutil create -quiet -volname Ode -srcfolder {self.work}/image -ov -format UDZO {dmg}")
        self.expect(f"codesign --force --timestamp --sign fixture-id {dmg}")
        self.expect(f"xcrun notarytool submit {dmg} {notary}")
        self.expect(f"xcrun stapler staple {dmg}")
        self.expect(f"ditto {self.app} {self.case}/out/Ode.app")
        self.expect("generate_appcast --download-url-prefix https://odebrowser.com/updates/ "
                    f"--maximum-versions 5 --phased-rollout-interval 86400 {updates}")
        self.expect(f"python3 -I Scripts/control-plane/update-feed.py prune {updates}")
        if enhanced_seed_dir:
            self.finish_enhanced(
                token=token, private=private,
                local_llm_helper=local_llm_helper, enhanced_seed_dir=enhanced_seed_dir)
        self.expect(f"basename {dmg}", dmg.name)
        if enhanced_seed_dir:
            enhanced_dmg = self.case / f"out/Ode-1.2.3-{BUILD}-Enhanced-AI.dmg"
            self.expect(f"basename {enhanced_dmg}", enhanced_dmg.name)
        self.expect(f"python3 -I Scripts/control-plane/update-feed.py describe {updates}/appcast.xml")

    def finish_enhanced(self, *, token, private, local_llm_helper, enhanced_seed_dir):
        profile = self.work / "profile.provisionprofile"
        entitlements = self.work / "entitlements.plist"
        enhanced_app = self.work / "enhanced-product/Ode.app"
        enhanced_dmg = self.case / f"out/Ode-1.2.3-{BUILD}-Enhanced-AI.dmg"
        notary = f"--key {self.key} --key-id TEST --issuer ISSUER --wait"
        auto = "" if private else "--automatic-updates"
        llm = f"--local-llm-helper {local_llm_helper}" if local_llm_helper else ""
        verify = "--no-automatic-updates" if private else "--automatic-updates"
        core = self.case / "OdeCore/src/OdeCore.Native/bin/Release/net10.0/osx-arm64/publish/OdeCore.Native.dylib"
        self.expect(f"mkdir -p {enhanced_app.parent}")
        self.expect(f"python3 Scripts/control-plane/package-chromium-host.py --browser {self.cache}/extracted/Chromium.app "
                    f"--product --distribution {auto} --engine-selection {token} --ui {self.ui} --core {core} "
                    f"--entitlements {entitlements} --provisioning-profile {profile} --without-cloudkit "
                    f"{llm} --seed-packs-dir {enhanced_seed_dir} --signing-identity fixture-id --output {enhanced_app}")
        self.expect(f"codesign --verify --deep --strict {enhanced_app}")
        self.expect(f"python3 -I Scripts/verify-release-package.py {enhanced_app} --build-number {BUILD} "
                    f"--bundle-id {BUNDLE} --channel stable {verify}")
        self.expect(f"ditto -c -k --keepParent {enhanced_app} {self.work}/Ode-Enhanced-AI.zip")
        self.expect(f"xcrun notarytool submit {self.work}/Ode-Enhanced-AI.zip {notary}")
        self.expect(f"xcrun stapler staple {enhanced_app}")
        self.expect(f"spctl --assess --type execute {enhanced_app}")
        self.expect(f"mkdir -p {self.work}/enhanced-image")
        self.expect(f"ditto {enhanced_app} {self.work}/enhanced-image/Ode.app")
        self.expect(f"ln -s /Applications {self.work}/enhanced-image/Applications")
        self.expect(
            f"hdiutil create -quiet -volname Ode -srcfolder {self.work}/enhanced-image -ov -format UDZO {enhanced_dmg}")
        self.expect(f"codesign --force --timestamp --sign fixture-id {enhanced_dmg}")
        self.expect(f"xcrun notarytool submit {enhanced_dmg} {notary}")
        self.expect(f"xcrun stapler staple {enhanced_dmg}")


TOOLS = ("security awk xcrun gh dotnet xcodebuild hdiutil ditto mktemp python3 sed plutil "
         "mkdir codesign defaults spctl ln basename generate_appcast find").split()


def prepare(create, plan):
    case = plan.case
    for directory in ("Scripts", "OdeCore", "home", "tmp", "work", "bin", "home/.appstoreconnect"):
        create(case / directory)
    for part in reversed([plan.ui, *plan.ui.parents]):
        if part.is_relative_to(case / "home/Library"):
            create(part)
    create(plan.key, b"synthetic\n")
    create(case / "canary", b"").chmod(0o600)
    for target in ("trace", "work/entitlements.base.plist"):
        create(case / target, b"").chmod(0o600)
    script = create(case / "Scripts/release-ode.sh", reviewed_source())
    tools = [create(case / "bin" / name, stub(name, plan.calls), executable=True) for name in TOOLS]
    return script, tools


class ReleaseSourceTests(unittest.TestCase):
    def test_script_has_been_reviewed_for_isolated_execution(self):
        reviewed_source()


@unittest.skipUnless(sys.platform == "darwin", "Refusing release execution outside the macOS sandbox")
class ReleaseWiringTests(unittest.TestCase):
    def exercise(self, *, check=False, override=None, private=False, token=TOKEN,
                 cache_exit=0, invalid=False, verifier_exit=0, wrong_call=False):
        with workspace() as (root, create):
            create(root / "denied", b"synthetic\n")
            case = create(root / "case")
            plan = Plan(case)
            plan.arrange(check or override is not None, token, cache_exit, invalid, private, verifier_exit)
            if wrong_call:
                plan.calls[0] = ("security", ["unexpected"], "", 0)

            script, tools = prepare(create, plan)
            env = {"HOME": str(case / "home"), "PATH": str(case / "bin"), "TMPDIR": str(case / "tmp"),
                   "ODE_SPARKLE_BIN": str(case / "bin"), "ODE_BUILD_NUMBER": BUILD,
                   "ODE_ASC_KEY_ID": "TEST", "ODE_ASC_ISSUER_ID": "ISSUER"}
            if private:
                env["ODE_PRIVATE_RELEASE"] = "1"
            if override:
                name, value = override
                self.assertIn(name, ("ODE_CHROMIUM_APP", "CREST_CHROMIUM_APP"))
                env[name] = value
            args = ["--check"] if check else []
            result = run_isolated(case, script, tools, env, [*args, case / "out"])
            trace = (case / "trace").read_text().splitlines()
            if wrong_call:
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("unexpected-security", trace)
                return
            expected = [f"{i}-{call[0]}" for i, call in enumerate(plan.calls)]
            self.assertEqual(trace, expected, result.stderr)
            status = 1 if override or invalid else cache_exit or verifier_exit
            self.assertEqual(result.returncode, status, result.stderr)
            self.assertEqual(script.read_bytes(), reviewed_source())
            self.assertFalse((case / "out").exists())
            self.assertFalse(plan.cache.exists())
            return result

    def test_local_check_stops_before_selection(self):
        self.assertIn("Local release prerequisites", self.exercise(check=True).stdout)

    def test_legacy_overrides_are_refused_even_when_empty(self):
        for name in ("ODE_CHROMIUM_APP", "CREST_CHROMIUM_APP"):
            for value in ("", "untrusted"):
                for check in (False, True):
                    with self.subTest(name=name, value=value, check=check):
                        result = self.exercise(override=(name, value), check=check)
                        self.assertIn("Remove legacy Chromium overrides", result.stderr)

    def test_failed_selection_stops_before_provisioning_even_with_valid_stdout(self):
        self.exercise(cache_exit=17)

    def test_malformed_selection_stops_before_provisioning(self):
        for token in ("", TOKEN[:-1], TOKEN + "f", TOKEN.upper(), "g" * 64, TOKEN + "\nextra"):
            with self.subTest(token=token):
                result = self.exercise(token=token, invalid=True)
                self.assertIn("Invalid Chromium cache selection token", result.stderr)

    def test_selected_engine_is_packaged_and_verified_before_notarization(self):
        for private in (False, True):
            with self.subTest(private=private):
                self.exercise(private=private, token="b" * 64 if private else TOKEN)

    def test_dual_dmg_enhanced_local_ai_keeps_appcast_standard(self):
        with workspace() as (root, create):
            create(root / "denied", b"synthetic\n")
            case = create(root / "case")
            helper = create(case / "ode-local-llm", b"\xcf\xfa\xed\xfe", executable=True)
            seed_dir = create(case / "SeedPacks")
            create(seed_dir / "manifest-v1.json", b'{"version":"1.0.0"}\n')
            plan = Plan(case)
            plan.arrange(
                False, TOKEN, 0, False, False, 0,
                local_llm_helper=helper, enhanced_seed_dir=seed_dir)
            script, tools = prepare(create, plan)
            env = {
                "HOME": str(case / "home"), "PATH": str(case / "bin"), "TMPDIR": str(case / "tmp"),
                "ODE_SPARKLE_BIN": str(case / "bin"), "ODE_BUILD_NUMBER": BUILD,
                "ODE_ASC_KEY_ID": "TEST", "ODE_ASC_ISSUER_ID": "ISSUER",
                "ODE_LOCAL_LLM_HELPER": str(helper), "ODE_ENHANCED_SEED_DIR": str(seed_dir),
            }
            result = run_isolated(case, script, tools, env, [case / "out"])
            trace = (case / "trace").read_text().splitlines()
            expected = [f"{i}-{call[0]}" for i, call in enumerate(plan.calls)]
            self.assertEqual(trace, expected, result.stderr)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("Enhanced-AI.dmg", result.stdout)

    def test_verification_failure_prevents_notarization(self):
        for private in (False, True):
            with self.subTest(private=private):
                self.exercise(private=private, verifier_exit=42)

    def test_unexpected_argument_is_refused_by_the_stub(self):
        self.exercise(check=True, wrong_call=True)

    def test_sandbox_start_failure_cannot_count_as_invalid_selection(self):
        refusal = subprocess.CompletedProcess([], 1, "", "sandbox refused")
        with mock.patch.object(subprocess, "run", return_value=refusal) as run:
            with self.assertRaisesRegex(AssertionError, "sandbox refused"):
                self.exercise(token="", invalid=True)
            run.assert_called_once()

    def test_missing_sandbox_or_changed_copy_never_launches(self):
        with workspace() as (root, create), mock.patch.object(subprocess, "run") as run:
            script = create(root / "copy", b"changed")
            with mock.patch.object(Path, "is_file", return_value=False):
                with self.assertRaisesRegex(RuntimeError, "sandbox-exec"):
                    run_isolated(root, script, [], {}, [])
            with self.assertRaisesRegex(RuntimeError, "changed release script copy"):
                run_isolated(root, script, [], {}, [])
            run.assert_not_called()
