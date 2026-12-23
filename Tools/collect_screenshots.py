#!/usr/bin/env python3
"""Turns the pictures kept by the tests into small, clearly named JPEG files.

usage: collect_screenshots.py <folder exported by xcresulttool> <output folder>
"""
import json
import os
import re
import subprocess
import sys


def entries(node):
    if isinstance(node, dict):
        if "exportedFileName" in node:
            yield node
        for value in node.values():
            yield from entries(value)
    elif isinstance(node, list):
        for value in node:
            yield from entries(value)


def main():
    raw, out = sys.argv[1], sys.argv[2]
    os.makedirs(out, exist_ok=True)
    names = {}
    manifest = os.path.join(raw, "manifest.json")
    if os.path.exists(manifest):
        with open(manifest) as f:
            for e in entries(json.load(f)):
                names[e["exportedFileName"]] = e.get("suggestedHumanReadableName") or e["exportedFileName"]
    used = set()
    count = 0
    for file in sorted(os.listdir(raw)):
        if not file.lower().endswith((".png", ".jpg", ".jpeg", ".heic")):
            continue
        label = os.path.splitext(names.get(file, file))[0]
        # "10-home_0_6B1F...-..." -> "10-home"
        label = re.sub(r"_\d+_[0-9A-Fa-f-]{36}$", "", label)
        label = re.sub(r"[^A-Za-z0-9._-]+", "-", label).strip("-") or "picture"
        name, n = label, 2
        while name in used:
            name = f"{label}-{n}"
            n += 1
        used.add(name)
        target = os.path.join(out, name + ".jpg")
        subprocess.run(["sips", "-s", "format", "jpeg", "-s", "formatOptions", "70", "-Z", "1300",
                        os.path.join(raw, file), "--out", target], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        if os.path.exists(target):
            count += 1
        if count >= 80:
            break
    print(f"{count} pictures written to {out}")


if __name__ == "__main__":
    main()
