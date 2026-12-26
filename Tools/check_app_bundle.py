#!/usr/bin/env python3
"""Checks a built SayLah.app for the things Apple's upload checks and iOS need.

usage: check_app_bundle.py path/to/SayLah.app
"""
import os
import plistlib
import subprocess
import sys

problems = []


def check(ok, what):
    print(("ok    " if ok else "WRONG ") + what)
    if not ok:
        problems.append(what)


def plist(path):
    with open(path, "rb") as f:
        return plistlib.load(f)


def archs(path):
    try:
        return subprocess.run(["lipo", "-archs", path], capture_output=True, text=True).stdout.split()
    except OSError:
        return []


def main():
    app = sys.argv[1].rstrip("/")
    check(os.path.isdir(app), f"app exists at {app}")
    if problems:
        sys.exit(1)
    info = plist(os.path.join(app, "Info.plist"))
    app_id = info.get("CFBundleIdentifier", "")
    print(f"      app id {app_id}, version {info.get('CFBundleShortVersionString')} ({info.get('CFBundleVersion')}), needs iOS {info.get('MinimumOSVersion')}")
    check(bool(app_id) and "$(" not in app_id, "app has a bundle ID")
    check(bool(info.get("NSMicrophoneUsageDescription")), "microphone permission message is set")
    check("audio" in info.get("UIBackgroundModes", []), "background audio is declared")
    schemes = [s for t in info.get("CFBundleURLTypes", []) for s in t.get("CFBundleURLSchemes", [])]
    check(info.get("SLURLScheme") in schemes, f"private link is registered ({schemes})")
    expected_group = os.environ.get("APP_GROUP") or "group." + app_id
    check(info.get("SLAppGroup") == expected_group, f"shared folder name is the expected one ({info.get('SLAppGroup')})")
    check(str(info.get("SLPrivacyPolicyURL", "")).startswith("https://"), f"privacy policy address is a web address ({info.get('SLPrivacyPolicyURL')})")
    check(info.get("ITSAppUsesNonExemptEncryption") is False, "export compliance answer is set")
    check("CFBundleIcons" in info or "CFBundleIconName" in info, "app icon is set")
    check(os.path.exists(os.path.join(app, "Assets.car")), "asset catalogue is included")
    check(os.path.exists(os.path.join(app, "PrivacyInfo.xcprivacy")), "app privacy manifest is included")
    check(os.path.isdir(os.path.join(app, "Metadata.appintents")), "the Siri and Shortcuts action is registered")
    check("arm64" in archs(os.path.join(app, info.get("CFBundleExecutable", "SayLah"))), "app is built for iPhone (arm64)")
    # An app that also declares iPad must support every orientation, or Apple refuses the upload.
    check(info.get("UIDeviceFamily") == [1], f"app is declared for iPhone only ({info.get('UIDeviceFamily')})")

    ext = os.path.join(app, "PlugIns", "SayLahKeyboard.appex")
    check(os.path.isdir(ext), "keyboard is embedded in the app")
    if os.path.isdir(ext):
        kinfo = plist(os.path.join(ext, "Info.plist"))
        kid = kinfo.get("CFBundleIdentifier", "")
        nse = kinfo.get("NSExtension", {})
        print(f"      keyboard id {kid}, class {nse.get('NSExtensionPrincipalClass')}")
        check(kid.startswith(app_id + "."), "keyboard ID starts with the app ID")
        check(nse.get("NSExtensionPointIdentifier") == "com.apple.keyboard-service", "it is registered as a keyboard")
        check(nse.get("NSExtensionPrincipalClass") == "SayLahKeyboard.KeyboardViewController", "keyboard start-up class is named correctly")
        check(nse.get("NSExtensionAttributes", {}).get("RequestsOpenAccess") is True, "keyboard asks for Full Access")
        check(kinfo.get("CFBundleShortVersionString") == info.get("CFBundleShortVersionString") and kinfo.get("CFBundleVersion") == info.get("CFBundleVersion"),
              "keyboard and app have the same version numbers")
        check(kinfo.get("SLAppGroup") == info.get("SLAppGroup"), "keyboard and app use the same shared folder")
        check(bool(kinfo.get("NSMicrophoneUsageDescription")), "keyboard has a microphone message, for recording inside the keyboard")
        db = os.path.join(ext, "pinyin.sqlite")
        check(os.path.exists(db) and os.path.getsize(db) > 1_000_000, "Chinese dictionary is included with the keyboard")
        check(os.path.exists(os.path.join(ext, "PrivacyInfo.xcprivacy")), "keyboard privacy manifest is included")
        check("arm64" in archs(os.path.join(ext, kinfo.get("CFBundleExecutable", "SayLahKeyboard"))), "keyboard is built for iPhone (arm64)")
        check(kinfo.get("UIDeviceFamily") == [1], f"keyboard is declared for iPhone only ({kinfo.get('UIDeviceFamily')})")

    binary = os.path.join(app, info.get("CFBundleExecutable", "SayLah"))
    try:
        text = subprocess.run(["strings", "-a", binary], capture_output=True, text=True).stdout
        check("SAYLAH_FAKE" not in text and "FakeGeminiTransport" not in text, "test stand-ins are not in the release app")
    except OSError:
        pass

    size = 0
    for root, _, files in os.walk(app):
        size += sum(os.path.getsize(os.path.join(root, f)) for f in files)
    print(f"      app size before Apple's processing: {size / 1_048_576:.1f} MB")
    if problems:
        print(f"\n{len(problems)} problem(s)")
        sys.exit(1)
    print("\nrelease app looks right")


if __name__ == "__main__":
    main()
