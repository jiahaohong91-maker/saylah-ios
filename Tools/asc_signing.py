#!/usr/bin/env python3
"""Prepares App Store signing on a build machine, using only the App Store
Connect API key.

It creates a fresh distribution certificate (its private key never leaves the
build machine) and App Store provisioning profiles for the app and the
keyboard, and installs them into a temporary keychain. The certificate and
profiles made by the previous run are removed first, so they never pile up.

Reads ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_P8, BUNDLE_ID and KEYCHAIN_PASSWORD
from the environment. Prints nothing secret.
"""
import base64
import json
import os
import plistlib
import re
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

import jwt  # PyJWT, with the "cryptography" package for ES256

API = "https://api.appstoreconnect.apple.com/v1"
MARK = "SayLah CI "  # every profile this script makes starts with this name


def stop(message):
    print(f"\nSTOPPED: {message}")
    sys.exit(1)


class Connect:
    def __init__(self):
        self.key_id = os.environ["ASC_KEY_ID"].strip()
        self.issuer = os.environ["ASC_ISSUER_ID"].strip()
        self.key = os.environ["ASC_KEY_P8"]
        if "BEGIN PRIVATE KEY" not in self.key:
            stop("The ASC_KEY_P8 secret must hold the whole .p8 file, including the BEGIN and END lines.")

    def token(self):
        now = int(time.time())
        return jwt.encode({"iss": self.issuer, "iat": now, "exp": now + 600, "aud": "appstoreconnect-v1"},
                          self.key, algorithm="ES256", headers={"kid": self.key_id})

    def call(self, method, path, body=None, ok_missing=False):
        url = path if path.startswith("http") else API + path
        data = json.dumps(body).encode() if body is not None else None
        req = urllib.request.Request(url, data=data, method=method)
        req.add_header("Authorization", "Bearer " + self.token())
        if data:
            req.add_header("Content-Type", "application/json")
        try:
            with urllib.request.urlopen(req, timeout=60) as r:
                raw = r.read()
                return json.loads(raw) if raw else {}
        except urllib.error.HTTPError as e:
            if ok_missing and e.code == 404:
                return None
            detail = e.read().decode(errors="replace")
            try:
                errors = json.loads(detail).get("errors", [])
                detail = "; ".join(f"{x.get('title', '')}: {x.get('detail', '')}" for x in errors) or detail
            except ValueError:
                pass
            if e.code == 401:
                stop("Apple rejected the API key (401). Check the ASC_KEY_ID, ASC_ISSUER_ID and ASC_KEY_P8 secrets.")
            if e.code == 403:
                stop(f"The API key is not allowed to do this (403). It needs the Admin role. Apple said: {detail}")
            raise RuntimeError(f"{method} {path.split('?')[0]} failed ({e.code}): {detail}")

    def all(self, path):
        out = []
        url = path
        while url:
            page = self.call("GET", url)
            out.extend(page.get("data", []))
            url = page.get("links", {}).get("next")
        return out


def run(*args, **kwargs):
    return subprocess.run(list(args), check=True, capture_output=True, text=True, **kwargs)


def identifier_hints(asc, bundle, role):
    """Says what looks wrong without printing any identifier: this log can be public."""
    def plain(text):
        return re.sub(r"[^a-z0-9]", "", text.lower())

    hints = []
    if bundle == "com.yourname.saylah":
        hints.append("APP_BUNDLE_ID is the example from the instructions. It must be the identifier you registered.")
    if bundle.lower().startswith("group."):
        hints.append("APP_BUNDLE_ID starts with 'group.'. It must be the app's identifier, not the App Group's.")
    if bundle.lower().endswith(".keyboard"):
        hints.append("APP_BUNDLE_ID ends with '.keyboard'. It must be the app's identifier, without that ending.")
    if re.search(r"[^A-Za-z0-9.\-]", bundle):
        hints.append("APP_BUNDLE_ID holds a character that identifiers cannot have (a space, quote, underscore or line break).")
    try:
        registered = [i["attributes"]["identifier"] for i in asc.all("/bundleIds?limit=200")]
    except Exception as e:  # the hints are a courtesy; never hide the real message
        return hints + [f"(could not list the account's identifiers: {e})"]
    hints.append(f"The key can see {len(registered)} identifier(s) in this Apple account; "
                 f"APP_BUNDLE_ID is {len(bundle)} characters long with {bundle.count('.') + 1} dot-separated parts.")
    if not registered:
        hints.append("None at all: the identifiers may have been registered under a different Apple team from the one this key belongs to.")
        return hints
    wanted = bundle if role == "app" else bundle + ".keyboard"
    if any(r.lower() == wanted.lower() for r in registered):
        hints.append("One registered identifier matches except for capital letters. Copy it exactly as registered.")
    elif any(plain(r) == plain(wanted) for r in registered):
        hints.append("One registered identifier matches except for punctuation (a dot, hyphen or space). Copy it exactly as registered.")
    pairs = [r for r in registered if r + ".keyboard" in registered]
    hints.append(f"Registered app-and-keyboard pairs (X and X.keyboard): {len(pairs)}.")
    if pairs:
        import difflib
        best = max(pairs, key=lambda r: difflib.SequenceMatcher(None, r.lower(), bundle.lower()).ratio())
        same = 0
        for a, b in zip(best, bundle):
            if a != b:
                break
            same += 1
        hints.append(f"The closest registered pair is {len(best)} characters long with {best.count('.') + 1} parts; "
                     f"it and APP_BUNDLE_ID agree for the first {same} characters.")
    else:
        keyboards = [r for r in registered if r.lower().endswith(".keyboard")]
        hints.append(f"Identifiers ending in '.keyboard': {len(keyboards)}. "
                     "The keyboard's identifier must be the app's identifier with '.keyboard' on the end.")
    if any("*" in r for r in registered):
        hints.append("At least one identifier is a wildcard (it has a *). SayLah needs two explicit identifiers.")
    return hints


def main():
    out_dir = sys.argv[1]
    os.makedirs(out_dir, exist_ok=True)
    bundle = os.environ["BUNDLE_ID"].strip()
    keychain_password = os.environ["KEYCHAIN_PASSWORD"]
    run_label = os.environ.get("GITHUB_RUN_NUMBER", str(int(time.time())))
    asc = Connect()

    # 1. The two identifiers must exist (README step 3).
    wanted = {"app": bundle, "keyboard": bundle + ".keyboard"}
    found = {}
    for item in asc.all("/bundleIds?limit=200&filter[identifier]=" + urllib.parse.quote(bundle)):
        for role, identifier in wanted.items():
            if item["attributes"]["identifier"] == identifier:
                found[role] = item["id"]
    for role, identifier in wanted.items():
        if role not in found:
            hints = identifier_hints(asc, bundle, role)
            stop(f"The identifier {identifier} does not exist in your Apple developer account yet. "
                 "Create it at developer.apple.com > Certificates, Identifiers & Profiles > Identifiers (README step 3)."
                 + "".join("\n  - " + h for h in hints))
    print("identifiers found:", ", ".join(wanted.values()))

    # 2. Remove what the previous run left behind.
    removed_profiles = removed_certs = 0
    old_certs = []  # the app's and the keyboard's profiles share one certificate
    for profile in asc.all("/profiles?limit=200"):
        if not profile["attributes"]["name"].startswith(MARK):
            continue
        certs = asc.call("GET", f"/profiles/{profile['id']}/certificates", ok_missing=True) or {}
        asc.call("DELETE", f"/profiles/{profile['id']}", ok_missing=True)
        removed_profiles += 1
        for c in certs.get("data", []):
            if c["id"] not in old_certs:
                old_certs.append(c["id"])
    for cert in old_certs:
        try:
            if asc.call("DELETE", f"/certificates/{cert}", ok_missing=True) is not None:
                removed_certs += 1
        except RuntimeError as e:
            if "(409)" not in str(e):  # 409: already revoked, which is what we wanted
                raise
    print(f"removed from earlier runs: {removed_profiles} profiles, {removed_certs} certificates")

    # 3. A new certificate. The private key is made here and stays here.
    key_path = os.path.join(out_dir, "key.pem")
    csr_path = os.path.join(out_dir, "request.csr")
    run("/usr/bin/openssl", "req", "-new", "-newkey", "rsa:2048", "-nodes", "-keyout", key_path, "-out", csr_path,
        "-subj", "/CN=SayLah CI/C=SG")
    with open(csr_path) as f:
        csr = f.read()
    try:
        made = asc.call("POST", "/certificates", {"data": {"type": "certificates", "attributes": {
            "certificateType": "DISTRIBUTION", "csrContent": csr}}})
    except RuntimeError as e:
        stop(f"Apple would not create a distribution certificate. If your account already has the maximum number, "
             f"revoke one at developer.apple.com > Certificates. Apple said: {e}")
    cert_id = made["data"]["id"]
    # Earlier runs' certificates are found through their profiles. If this run stops
    # before its profiles exist, nothing would ever find its certificate again, so
    # it is removed here instead of being left to count against Apple's limit.
    try:
        cert_path = os.path.join(out_dir, "cert.cer")
        with open(cert_path, "wb") as f:
            f.write(base64.b64decode(made["data"]["attributes"]["certificateContent"]))
        # The certificate carries the account holder's name. This log is public, so
        # the name is never printed, and it is masked in case a later step echoes it.
        holder = (made["data"]["attributes"].get("name") or "").strip()
        for secret in {holder, holder.split(":", 1)[-1].strip()}:
            if len(secret) > 3:
                print(f"::add-mask::{secret}")
        print("distribution certificate created")

        # 4. A temporary keychain holding the certificate and its key.
        keychain = os.path.join(out_dir, "signing.keychain-db")
        pem_path = os.path.join(out_dir, "cert.pem")
        p12_path = os.path.join(out_dir, "cert.p12")
        run("/usr/bin/openssl", "x509", "-inform", "DER", "-in", cert_path, "-out", pem_path)
        run("/usr/bin/openssl", "pkcs12", "-export", "-inkey", key_path, "-in", pem_path, "-out", p12_path,
            "-passout", "pass:" + keychain_password)
        run("security", "create-keychain", "-p", keychain_password, keychain)
        run("security", "set-keychain-settings", "-lut", "21600", keychain)
        run("security", "unlock-keychain", "-p", keychain_password, keychain)
        run("security", "import", p12_path, "-P", keychain_password, "-A", "-t", "cert", "-f", "pkcs12", "-k", keychain)
        run("security", "set-key-partition-list", "-S", "apple-tool:,apple:", "-k", keychain_password, keychain)
        existing = run("security", "list-keychains", "-d", "user").stdout.replace('"', "").split()
        run("security", "list-keychains", "-d", "user", "-s", keychain, *existing)
        identities = run("security", "find-identity", "-v", "-p", "codesigning", keychain).stdout
        if "Apple Distribution" not in identities:
            stop("The new certificate could not be used for signing on this machine:\n" + identities)
        for leftover in (key_path, p12_path, csr_path):
            os.remove(leftover)

        # 5. App Store provisioning profiles for the app and the keyboard.
        # The shared folder is normally "group." + the bundle ID. Apple keeps the
        # capital letters it was registered with, so take the spelling from the
        # profiles themselves.
        expected_group = "group." + bundle
        group = None
        names = {}
        homes = [os.path.expanduser("~/Library/MobileDevice/Provisioning Profiles"),
                 os.path.expanduser("~/Library/Developer/Xcode/UserData/Provisioning Profiles")]
        for role, identifier in wanted.items():
            name = f"{MARK}{role} {run_label}"
            made = asc.call("POST", "/profiles", {"data": {"type": "profiles", "attributes": {
                "name": name, "profileType": "IOS_APP_STORE"}, "relationships": {
                "bundleId": {"data": {"type": "bundleIds", "id": found[role]}},
                "certificates": {"data": [{"type": "certificates", "id": cert_id}]}}}})
            content = base64.b64decode(made["data"]["attributes"]["profileContent"])
            uuid = made["data"]["attributes"]["uuid"]
            for home in homes:
                os.makedirs(home, exist_ok=True)
                with open(os.path.join(home, uuid + ".mobileprovision"), "wb") as f:
                    f.write(content)
            local = os.path.join(out_dir, role + ".mobileprovision")
            with open(local, "wb") as f:
                f.write(content)
            decoded = plistlib.loads(subprocess.run(["security", "cms", "-D", "-i", local], check=True, capture_output=True).stdout)
            groups = decoded.get("Entitlements", {}).get("com.apple.security.application-groups", [])
            match = [g for g in groups if g.lower() == expected_group.lower()]
            if not match and len(groups) == 1:
                match = groups  # one group, named differently: use it if both targets share it
            if not match:
                stop(f"The identifier {identifier} is not set up to use a shared folder ({len(groups)} App Groups are attached to it). "
                     f"At developer.apple.com > Identifiers, open {identifier}, tick App Groups, press Configure and choose "
                     f"{expected_group}. Then run this again. (README step 3)")
            if group is None:
                group = match[0]
            elif match[0] != group:
                stop("The app and the keyboard are attached to different App Groups, so they could not share anything. "
                     "At developer.apple.com > Identifiers, attach the same App Group to both identifiers. (README step 3)")
            names[role] = name
            print(f"profile created for {identifier}: {name}")

    except BaseException:
        try:
            asc.call("DELETE", f"/certificates/{cert_id}", ok_missing=True)
            print("the certificate this run made was removed again")
        except Exception:
            pass
        raise

    env_file = os.environ.get("GITHUB_ENV")
    if env_file:
        with open(env_file, "a") as f:
            f.write(f"APP_PROFILE={names['app']}\nKEYBOARD_PROFILE={names['keyboard']}\nSIGNING_KEYCHAIN={keychain}\n")
            f.write(f"APP_GROUP={group}\n")
        print(f"::add-mask::{group}")  # keep the identifier out of the public log
    print("shared folder: as registered" + ("" if group == expected_group else " (spelled differently from 'group.' + the bundle ID, which is fine)"))
    print("signing is ready")


if __name__ == "__main__":
    main()
