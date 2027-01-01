#!/usr/bin/env python3
"""Regression coverage for capability-aware Developer ID profile handling."""

from __future__ import annotations

import contextlib
import importlib.util
import io
import pathlib
import plistlib
import sys
import tempfile
import unittest
from unittest import mock

REPOSITORY_ROOT = pathlib.Path(__file__).resolve().parents[2]
ASC_SPEC = importlib.util.spec_from_file_location(
    "asc_developer_id_profile",
    REPOSITORY_ROOT / "Scripts" / "asc-developer-id-profile.py",
)
ASC = importlib.util.module_from_spec(ASC_SPEC)
ASC_SPEC.loader.exec_module(ASC)


class AscProfileCapabilitiesTests(unittest.TestCase):
    def test_profile_supports_cloudkit_checks_container_services_push_and_environment(self) -> None:
        valid = {
            "com.apple.developer.icloud-container-identifiers": ["iCloud.com.odebrowser.ode"],
            "com.apple.developer.icloud-services": ["CloudKit"],
            "com.apple.developer.aps-environment": "production",
            "com.apple.developer.icloud-container-environment": ["Production", "Development"],
        }
        self.assertTrue(ASC.profile_supports_cloudkit(valid))
        self.assertTrue(ASC.profile_supports_cloudkit({
            **valid,
            "com.apple.developer.icloud-services": "*",
            "com.apple.developer.icloud-container-environment": "Development",
            "com.apple.developer.aps-environment": "development",
        }))
        self.assertFalse(ASC.profile_supports_cloudkit({
            **valid,
            "com.apple.developer.icloud-container-identifiers": ["iCloud.com.example.other"],
        }))
        self.assertFalse(ASC.profile_supports_cloudkit({
            **valid,
            "com.apple.developer.icloud-services": ["CloudDocuments"],
        }))
        self.assertFalse(ASC.profile_supports_cloudkit({
            **valid,
            "com.apple.developer.aps-environment": None,
        }))
        self.assertFalse(ASC.profile_supports_cloudkit({}))

    def test_merge_granted_direct_entitlements_preserves_base_and_adds_passkeys(self) -> None:
        base = {
            "com.apple.security.device.camera": True,
            "keychain-access-groups": ["WUMLCL8SAZ.com.odebrowser.ode"],
        }
        merged_plain, has_cloudkit_plain = ASC.merge_granted_direct_entitlements(base, {})
        self.assertFalse(has_cloudkit_plain)
        self.assertEqual(merged_plain, base)
        self.assertNotIn(ASC.PASSKEY_ENTITLEMENT, merged_plain)

        granted = {
            "com.apple.developer.icloud-container-identifiers": ["iCloud.com.odebrowser.ode"],
            "com.apple.developer.icloud-services": ["CloudKit"],
            "com.apple.developer.aps-environment": "production",
            "com.apple.developer.icloud-container-environment": ["Production"],
            ASC.PASSKEY_ENTITLEMENT: True,
        }
        merged_full, has_cloudkit_full = ASC.merge_granted_direct_entitlements(base, granted)
        self.assertTrue(has_cloudkit_full)
        self.assertTrue(ASC.profile_supports_passkeys(granted))
        self.assertTrue(merged_full[ASC.PASSKEY_ENTITLEMENT])
        self.assertEqual(merged_full["com.apple.security.device.camera"], True)

    def test_profile_needs_refresh_when_capabilities_exceed_profile(self) -> None:
        self.assertFalse(ASC.profile_needs_refresh({}, set()))
        self.assertTrue(ASC.profile_needs_refresh({}, {"ICLOUD", "PUSH_NOTIFICATIONS"}))
        full = {
            "com.apple.developer.icloud-container-identifiers": ["iCloud.com.odebrowser.ode"],
            "com.apple.developer.icloud-services": ["CloudKit"],
            "com.apple.developer.aps-environment": "production",
            "com.apple.developer.icloud-container-environment": ["Production"],
        }
        self.assertFalse(ASC.profile_needs_refresh(full, {"ICLOUD", "PUSH_NOTIFICATIONS"}))
        self.assertTrue(ASC.profile_needs_refresh(full, {"ICLOUD", "PUSH_NOTIFICATIONS", "WEB_BROWSER_PUBLIC_KEY_CREDENTIAL"}))
        self.assertFalse(ASC.profile_needs_refresh({**full, ASC.PASSKEY_ENTITLEMENT: True},
                                                   {"ICLOUD", "PUSH_NOTIFICATIONS", "WEB_BROWSER_PUBLIC_KEY_CREDENTIAL"}))

    def test_ensure_cloudkit_uses_xcode6_option_and_resolve_deletes_invalid_profile(self) -> None:
        calls: list[tuple[str, str, object]] = []

        class StubClient:
            def call(self, method, path, body=None):
                calls.append((method, path, body))
                if method == "GET" and path.endswith("/bundleIdCapabilities"):
                    return {"data": []}
                if method == "GET" and path.startswith("/profiles?"):
                    return {"data": [{
                        "id": "INVALID1",
                        "attributes": {"name": ASC.PROFILE_NAME, "profileState": "INVALID"},
                        "relationships": {"bundleId": {"data": {"id": "BUNDLE1"}}},
                    }]}
                if method == "POST" and path == "/profiles":
                    return {"data": {"id": "NEW1", "attributes": {"profileContent": "c3R1Yg=="}}}
                return {"data": {}}

        client = StubClient()
        added = ASC.ensure_cloudkit_capabilities(client, "BUNDLE1")
        self.assertEqual(added, ["ICLOUD", "PUSH_NOTIFICATIONS"])
        icloud_post = next(body for method, path, body in calls
                           if method == "POST" and path == "/bundleIdCapabilities"
                           and body["data"]["attributes"]["capabilityType"] == "ICLOUD")
        self.assertEqual(icloud_post["data"]["attributes"]["settings"],
                         [{"key": "ICLOUD_VERSION", "options": [{"key": "XCODE_6", "enabled": True}]}])

        with tempfile.TemporaryDirectory() as tmp:
            created = ASC.resolve_profile(
                client, {"id": "BUNDLE1"}, {"id": "CERT1"},
                str(pathlib.Path(tmp) / "out.provisionprofile"), set(), refresh=False,
            )
        self.assertEqual(created["id"], "NEW1")
        self.assertIn(("DELETE", "/profiles/INVALID1", None), calls)

    def test_merge_entitlements_cli_mode_writes_plist_and_reports_cloudkit_state(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            base_path = root / "base.plist"
            profile_path = root / "profile.provisionprofile"
            out_path = root / "out.plist"
            with base_path.open("wb") as stream:
                plistlib.dump({"keychain-access-groups": ["WUMLCL8SAZ.com.odebrowser.ode"]}, stream)
            profile_path.write_bytes(b"stub")

            for mode, granted in (
                ("without-cloudkit", {}),
                ("with-cloudkit", {
                    "com.apple.developer.icloud-container-identifiers": ["iCloud.com.odebrowser.ode"],
                    "com.apple.developer.icloud-services": ["CloudKit"],
                    "com.apple.developer.aps-environment": "production",
                    "com.apple.developer.icloud-container-environment": ["Production"],
                    ASC.PASSKEY_ENTITLEMENT: True,
                }),
            ):
                payload = plistlib.dumps({"Entitlements": granted})
                stdout = io.StringIO()
                argv = [
                    "asc-developer-id-profile.py",
                    "--merge-entitlements",
                    str(base_path),
                    "--profile",
                    str(profile_path),
                    "--out-entitlements",
                    str(out_path),
                ]
                with mock.patch.object(sys, "argv", argv), \
                        mock.patch.object(ASC.subprocess, "check_output", return_value=payload), \
                        contextlib.redirect_stdout(stdout):
                    ASC.main()
                self.assertEqual(stdout.getvalue().strip(), mode)
                with out_path.open("rb") as stream:
                    written = plistlib.load(stream)
                self.assertEqual(written["keychain-access-groups"], ["WUMLCL8SAZ.com.odebrowser.ode"])
                self.assertEqual(ASC.PASSKEY_ENTITLEMENT in written, mode == "with-cloudkit")


if __name__ == "__main__":
    unittest.main()
