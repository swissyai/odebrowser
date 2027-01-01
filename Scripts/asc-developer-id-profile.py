#!/usr/bin/env python3
"""Fetch, creating it when needed, the Developer ID provisioning profile that
lets Ode use its keychain group, through the App Store Connect API.

Registers the bundle identifier if the team has not, finds the team's
Developer ID Application certificate that matches the identity in the login
keychain, and creates or reuses a Developer ID ("MAC_APP_DIRECT") profile
named PROFILE_NAME for them. Writes the profile to OUTPUT and prints its
name. Authentication is a JWT signed with the API key by openssl; no
third-party modules are needed.

Usage: Scripts/asc-developer-id-profile.py --key-id ID --issuer ISSUER --key PATH \
          --bundle-id com.odebrowser.ode --team WUMLCL8SAZ --output PATH
"""

import argparse
import base64
import json
import plistlib
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

API = "https://api.appstoreconnect.apple.com/v1"
PROFILE_NAME = "Ode Developer ID"
CERTIFICATE_TYPES = ("DEVELOPER_ID_APPLICATION_G2", "DEVELOPER_ID_APPLICATION")
DEFAULT_CLOUDKIT_CONTAINER = "iCloud.com.odebrowser.ode"
PASSKEY_ENTITLEMENT = "com.apple.developer.web-browser.public-key-credential"
PASSKEY_CAPABILITY_TYPES = frozenset({
    "WEB_BROWSER_PUBLIC_KEY_CREDENTIAL",
    "PUBLIC_KEY_CREDENTIAL",
})


def profile_supports_cloudkit(entitlements, container=DEFAULT_CLOUDKIT_CONTAINER):
    """Return True when decoded profile entitlements back CloudKit and push."""
    if not isinstance(entitlements, dict):
        return False
    containers = entitlements.get("com.apple.developer.icloud-container-identifiers", [])
    if isinstance(containers, str):
        containers = [containers]
    if container not in containers:
        return False
    services = entitlements.get("com.apple.developer.icloud-services", [])
    if services != "*" and "CloudKit" not in services:
        return False
    push = entitlements.get("com.apple.developer.aps-environment")
    if push not in ("development", "production"):
        return False
    environments = entitlements.get("com.apple.developer.icloud-container-environment", [])
    if isinstance(environments, str):
        environments = [environments]
    return any(env in ("Production", "Development") for env in environments)


def profile_supports_passkeys(entitlements):
    """Return True when the profile grants the managed browser passkey entitlement."""
    return isinstance(entitlements, dict) and entitlements.get(PASSKEY_ENTITLEMENT) is True


def merge_granted_direct_entitlements(base_entitlements, profile_entitlements, container=DEFAULT_CLOUDKIT_CONTAINER):
    """Merge optional profile-backed entitlements (such as Passkeys) into `base_entitlements`.

    Returns ``(merged_entitlements, has_cloudkit)``; ``package-chromium-host.py`` adds the
    CloudKit and push entitlements itself when ``--without-cloudkit`` is omitted.
    """
    merged = dict(base_entitlements)
    if profile_supports_passkeys(profile_entitlements):
        merged[PASSKEY_ENTITLEMENT] = True
    return merged, profile_supports_cloudkit(profile_entitlements, container=container)


def decode_profile_entitlements(profile_path):
    """Extract and parse the Entitlements dict from a CMS provisioning profile."""
    raw = subprocess.check_output(["security", "cms", "-D", "-i", str(profile_path)])
    return plistlib.loads(raw).get("Entitlements", {})


def bundle_capability_types(client, bundle_resource_id):
    """Return the enabled capability types for an App Store Connect bundle resource."""
    data = client.call("GET", f"/bundleIds/{bundle_resource_id}/bundleIdCapabilities").get("data", [])
    return {entry.get("attributes", {}).get("capabilityType") for entry in data}


def ensure_cloudkit_capabilities(client, bundle_resource_id):
    """Enable iCloud CloudKit and Push Notifications on the bundle ID when missing."""
    existing = bundle_capability_types(client, bundle_resource_id)
    added = []
    if "ICLOUD" not in existing:
        client.call("POST", "/bundleIdCapabilities", {"data": {
            "type": "bundleIdCapabilities",
            "attributes": {
                "capabilityType": "ICLOUD",
                "settings": [{"key": "ICLOUD_VERSION", "options": [{"key": "XCODE_6", "enabled": True}]}],
            },
            "relationships": {"bundleId": {"data": {"type": "bundleIds", "id": bundle_resource_id}}},
        }})
        added.append("ICLOUD")
    if "PUSH_NOTIFICATIONS" not in existing:
        client.call("POST", "/bundleIdCapabilities", {"data": {
            "type": "bundleIdCapabilities",
            "attributes": {"capabilityType": "PUSH_NOTIFICATIONS"},
            "relationships": {"bundleId": {"data": {"type": "bundleIds", "id": bundle_resource_id}}},
        }})
        added.append("PUSH_NOTIFICATIONS")
    return added


def profile_needs_refresh(profile_entitlements, capabilities):
    """Return True when enabled capabilities expect CloudKit or Passkeys not yet in the profile."""
    expects_cloudkit = "ICLOUD" in capabilities and "PUSH_NOTIFICATIONS" in capabilities
    expects_passkeys = bool(PASSKEY_CAPABILITY_TYPES.intersection(capabilities))
    return (
        (expects_cloudkit and not profile_supports_cloudkit(profile_entitlements))
        or (expects_passkeys and not profile_supports_passkeys(profile_entitlements))
    )


def run_merge_entitlements(args):
    """Handle `--merge-entitlements`: merge profile-backed grants into a release plist."""
    with open(args.merge_entitlements, "rb") as stream:
        base_entitlements = plistlib.load(stream)
    granted = decode_profile_entitlements(args.profile)
    merged, has_cloudkit = merge_granted_direct_entitlements(base_entitlements, granted)
    with open(args.out_entitlements, "wb") as stream:
        plistlib.dump(merged, stream, sort_keys=True)
    print("with-cloudkit" if has_cloudkit else "without-cloudkit")


def b64url(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def der_to_raw(signature):
    """An ECDSA DER signature as the 64-byte r||s a JWT carries."""
    assert signature[0] == 0x30
    index = 2 if signature[1] < 0x80 else 2 + (signature[1] & 0x7F)
    parts = []
    for _ in range(2):
        assert signature[index] == 0x02
        length = signature[index + 1]
        value = signature[index + 2:index + 2 + length].lstrip(b"\x00")
        parts.append(value.rjust(32, b"\x00"))
        index += 2 + length
    return parts[0] + parts[1]


def token(key_id, issuer, key_path):
    header = {"alg": "ES256", "kid": key_id, "typ": "JWT"}
    now = int(time.time())
    claims = {"iss": issuer, "iat": now, "exp": now + 900, "aud": "appstoreconnect-v1"}
    signing_input = f"{b64url(json.dumps(header).encode())}.{b64url(json.dumps(claims).encode())}"
    signature = subprocess.run(["openssl", "dgst", "-sha256", "-sign", key_path],
                               input=signing_input.encode(), capture_output=True, check=True).stdout
    return f"{signing_input}.{b64url(der_to_raw(signature))}"


class Client:
    def __init__(self, bearer):
        self.bearer = bearer

    def call(self, method, path, body=None):
        request = urllib.request.Request(API + path, method=method,
                                         data=json.dumps(body).encode() if body is not None else None)
        request.add_header("Authorization", f"Bearer {self.bearer}")
        request.add_header("Content-Type", "application/json")
        try:
            with urllib.request.urlopen(request, timeout=60) as response:
                return json.loads(response.read() or b"{}")
        except urllib.error.HTTPError as error:
            detail = error.read().decode(errors="replace")
            raise SystemExit(f"App Store Connect {method} {path} answered {error.code}: {detail[:600]}")


def local_certificate_serial(team):
    pem = subprocess.run(["security", "find-certificate", "-a", "-c", "Developer ID Application", "-p"],
                         capture_output=True, text=True, check=True).stdout
    serials = []
    for block in pem.split("-----END CERTIFICATE-----"):
        if "BEGIN CERTIFICATE" not in block:
            continue
        text = block + "-----END CERTIFICATE-----\n"
        subject = subprocess.run(["openssl", "x509", "-noout", "-subject", "-serial"], input=text,
                                 capture_output=True, text=True).stdout
        if f"({team})" in subject or f"OU={team}" in subject.replace(" ", ""):
            serials.append(subject.split("serial=")[-1].strip().upper())
    return serials


def parse_args():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--merge-entitlements", help="Base entitlements plist for release merge mode")
    parser.add_argument("--profile", help="Provisioning profile to inspect in merge mode")
    parser.add_argument("--out-entitlements", help="Output entitlements plist path in merge mode")
    parser.add_argument("--key-id")
    parser.add_argument("--issuer")
    parser.add_argument("--key")
    parser.add_argument("--bundle-id")
    parser.add_argument("--team")
    parser.add_argument("--output")
    parser.add_argument("--ensure-cloudkit", action="store_true",
                        help="Enable ICLOUD (CloudKit) and PUSH_NOTIFICATIONS on the bundle ID if missing")
    parser.add_argument("--refresh-profile", action="store_true",
                        help="Regenerate the Developer ID profile when its entitlements lag enabled capabilities")
    args = parser.parse_args()
    if args.merge_entitlements:
        if not (args.profile and args.out_entitlements):
            parser.error("--merge-entitlements requires --profile and --out-entitlements")
        return args
    required = ("key_id", "issuer", "key", "bundle_id", "team", "output")
    missing = [f"--{name.replace('_', '-')}" for name in required if not getattr(args, name)]
    if missing:
        parser.error(f"Missing required arguments: {', '.join(missing)}")
    return args


def find_matching_certificate(client, team):
    serials = {local.lstrip("0") for local in local_certificate_serial(team)}
    for kind in CERTIFICATE_TYPES:
        query = urllib.parse.urlencode({"filter[certificateType]": kind, "limit": 200})
        for entry in client.call("GET", f"/certificates?{query}")["data"]:
            serial = entry["attributes"].get("serialNumber", "").upper().lstrip("0")
            if serial and serial in serials:
                return entry
    raise SystemExit("No Developer ID Application certificate on the team matches the one in the keychain.")


def resolve_profile(client, bundle, certificate, output_path, capabilities, refresh):
    """Return an active Developer ID profile, replacing invalid or stale copies."""
    query = urllib.parse.urlencode({"filter[name]": PROFILE_NAME, "filter[profileType]": "MAC_APP_DIRECT",
                                    "include": "bundleId", "limit": 50})
    matching = [entry for entry in client.call("GET", f"/profiles?{query}")["data"]
                if entry["attributes"].get("name") == PROFILE_NAME
                and entry["relationships"]["bundleId"]["data"]["id"] == bundle["id"]]
    profile = next((entry for entry in matching if entry["attributes"].get("profileState") == "ACTIVE"), None)
    if profile and refresh:
        with open(output_path, "wb") as stream:
            stream.write(base64.b64decode(profile["attributes"]["profileContent"]))
        if profile_needs_refresh(decode_profile_entitlements(output_path), capabilities):
            client.call("DELETE", f"/profiles/{profile['id']}")
            profile = None
            print(f"deleted stale {PROFILE_NAME} profile", file=sys.stderr)
    if not profile:
        for stale in matching:
            if stale["attributes"].get("profileState") != "ACTIVE":
                client.call("DELETE", f"/profiles/{stale['id']}")
                print(f"deleted invalid {PROFILE_NAME} profile", file=sys.stderr)
        profile = client.call("POST", "/profiles", {"data": {
            "type": "profiles",
            "attributes": {"name": PROFILE_NAME, "profileType": "MAC_APP_DIRECT"},
            "relationships": {
                "bundleId": {"data": {"type": "bundleIds", "id": bundle["id"]}},
                "certificates": {"data": [{"type": "certificates", "id": certificate["id"]}]},
            }}})["data"]
        print(f"created the {PROFILE_NAME} profile", file=sys.stderr)
    return profile


def main():
    args = parse_args()
    if args.merge_entitlements:
        run_merge_entitlements(args)
        return
    client = Client(token(args.key_id, args.issuer, args.key))

    query = urllib.parse.urlencode({"filter[identifier]": args.bundle_id, "limit": 200})
    found = [entry for entry in client.call("GET", f"/bundleIds?{query}")["data"]
             if entry["attributes"]["identifier"] == args.bundle_id]
    if found:
        bundle = found[0]
    else:
        bundle = client.call("POST", "/bundleIds", {"data": {"type": "bundleIds", "attributes": {
            "identifier": args.bundle_id, "name": "Ode", "platform": "MAC_OS"}}})["data"]
        print(f"registered {args.bundle_id}", file=sys.stderr)

    if args.ensure_cloudkit:
        added = ensure_cloudkit_capabilities(client, bundle["id"])
        if added:
            print(f"enabled capabilities: {', '.join(added)}", file=sys.stderr)

    certificate = find_matching_certificate(client, args.team)
    capabilities = bundle_capability_types(client, bundle["id"]) if args.refresh_profile else set()
    profile = resolve_profile(client, bundle, certificate, args.output, capabilities, args.refresh_profile)
    with open(args.output, "wb") as stream:
        stream.write(base64.b64decode(profile["attributes"]["profileContent"]))
    print(PROFILE_NAME)


if __name__ == "__main__":
    main()
