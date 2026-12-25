#!/usr/bin/env python3
"""Lists the libraries that are built into the app, with their licences.

    scripts/acknowledgements.py <output.json>

Reads the crates of the core from cargo and the licence files from the copies cargo already has.
"""
import json
import pathlib
import re
import subprocess
import sys

TARGET = "aarch64-apple-darwin"


def cargo(*arguments):
    return subprocess.run(["cargo", *arguments], check=True, capture_output=True, text=True).stdout


def licence_text(folder):
    names = re.compile(r"^(licen[cs]e|copying|copyright|notice|unlicense)", re.IGNORECASE)
    files = sorted(f for f in folder.iterdir() if f.is_file() and names.match(f.name))
    # Under "MIT OR Apache-2.0" the MIT text is enough; the long one is the same everywhere.
    if any("mit" in f.name.lower() for f in files):
        files = [f for f in files if "apache" not in f.name.lower()]
    return "\n\n".join(f.read_text(errors="replace").strip() for f in files)


def main():
    metadata = json.loads(cargo("metadata", "--format-version", "1", "--locked", "--filter-platform", TARGET))
    packages = {(p["name"], p["version"]): p for p in metadata["packages"]}
    # Only what ends up in the app: no build scripts, no test helpers.
    tree = cargo("tree", "-p", "tableglass-core", "-e", "normal,no-proc-macro", "--target", TARGET, "--prefix", "none", "--format", "{p}", "--locked")
    used = {(m[1], m[2]) for m in re.finditer(r"^(\S+) v(\S+)", tree, re.MULTILINE)}
    found, texts = [], []
    for name, version in sorted(used):
        if name == "tableglass-core":
            continue
        package = packages[(name, version)]
        text = licence_text(pathlib.Path(package["manifest_path"]).parent)
        if text not in texts:
            texts.append(text)
        found.append({
            "name": name,
            "version": version,
            "licence": package["license"] or "see the text",
            "url": package["repository"] or package["homepage"] or "",
            "text": texts.index(text),
        })
    pathlib.Path(sys.argv[1]).write_text(json.dumps({"libraries": found, "texts": texts}, ensure_ascii=False))


main()
