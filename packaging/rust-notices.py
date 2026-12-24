#!/usr/bin/env python3
"""Writes the notices of the Rust crates in xide-phone into THIRD_PARTY_NOTICES.md.

Run with `python3 -I` after phone/Cargo.lock changes, and after
generate-notices.py, which writes the rest of the file. It needs cargo with the
crates downloaded (`cargo fetch`). The section is the last one in the file.
"""
import json
import os
import re
import subprocess

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PHONE = os.path.join(ROOT, "phone")
NOTICES = os.path.join(ROOT, "THIRD_PARTY_NOTICES.md")
HEADING = "## Rust crates in xide-phone (XIDE)"
TARGET = "x86_64-unknown-linux-gnu"
# Listed with their texts in generate-notices.py.
LISTED = {"xide-phone", "idevice"}


def text_of(path):
    with open(path, encoding="utf-8", errors="replace") as f:
        return f.read().strip()


def without_file(name):
    """The licence of a crate that ships no licence file, from its Cargo.toml's licence and author."""
    if name in ("plist-macro", "ns-keyed-archive"):  # MIT, by idevice's author
        return text_of(os.path.join(PHONE, "LICENSE-idevice.txt"))
    if name == "openh264":  # BSD-2-Clause, as the library it wraps
        cisco = text_of(os.path.join(PHONE, "LICENSE-openh264.txt"))
        return "Copyright (c) Ralf Biedert" + cisco[cisco.index("\nAll rights reserved."):]
    raise SystemExit(name + " has no licence file: add its text to without_file")


def licences(folder, name):
    """The texts to reproduce: MIT where a crate offers it, else what it has, and any third-party notice."""
    files = sorted(f for f in os.listdir(folder) if re.match(r"(?i)(licen[cs]e|copying)", f))
    mit = [f for f in files if re.search(r"(?i)mit", f)]
    own = mit or [f for f in files if re.match(r"(?i)licen[cs]e(\.md|\.txt)?$", f)]
    if name == "openh264-sys2":
        own, folder = ["LICENSE"], os.path.join(folder, "upstream")
    if not own:
        return [without_file(name)]
    return [text_of(os.path.join(folder, f)) for f in own + [f for f in files if "THIRD-PARTY" in f]]


def cargo(*args):
    return subprocess.run(["cargo", *args, "--locked", "--offline"], cwd=PHONE, check=True, capture_output=True, text=True).stdout


def main():
    # What is linked: no build tools, no macros that only run in the compiler.
    tree = cargo("tree", "-e", "normal,no-proc-macro", "--prefix", "none", "--target", TARGET, "-f", "{p}")
    linked = {tuple(line.split()[:2]) for line in tree.splitlines() if line}
    packages = json.loads(cargo("metadata", "--format-version", "1", "--filter-platform", TARGET))["packages"]
    packages = sorted((p for p in packages if (p["name"], "v" + p["version"]) in linked and p["name"] not in LISTED),
                      key=lambda p: (p["name"], p["version"]))
    rows, texts = [], {}
    for p in packages:
        label = p["name"] + " " + p["version"]
        url = p["repository"] or "https://crates.io/crates/" + p["name"]
        rows.append("| [%s](%s) | %s | %s |" % (p["name"], url, p["version"], p["license"].replace("/", " OR ")))
        for text in licences(os.path.dirname(p["manifest_path"]), p["name"]):
            texts.setdefault(" ".join(text.split()), (text, []))[1].append(label)
    docs = os.path.join(subprocess.run(["rustc", "--print", "sysroot"], check=True, capture_output=True, text=True).stdout.strip(),
                        "share/doc/rust/licenses")
    mit = text_of(os.path.join(docs, "MIT.txt")).replace("Copyright (c) <year> <copyright holders>", "Copyright (c) The Rust Project Developers")
    texts["std"] = (mit, ["Rust standard library"])
    texts["unicode"] = (text_of(os.path.join(docs, "Unicode-3.0.txt")), ["Unicode data in the Rust standard library"])

    out = [HEADING, "",
           "Compiled into `xide-phone`, which XIDE's Linux package contains. Where a crate offers a choice of licences, XIDE",
           "uses it under the MIT License. idevice and OpenH264 are in the first table too. Written by",
           "`packaging/rust-notices.py` from `phone/Cargo.lock`.", "",
           "| Crate | Version | Licence |", "|---|---|---|",
           "| [Rust standard library](https://github.com/rust-lang/rust) | the compiler's | MIT OR Apache-2.0; Unicode data: Unicode-3.0 |", *rows, ""]
    for text, users in texts.values():
        out += ["### " + ", ".join(users), "", "```text", text, "```", ""]
    with open(NOTICES, encoding="utf-8") as f:
        kept = f.read().split("\n" + HEADING)[0].rstrip()
    with open(NOTICES, "w", encoding="utf-8") as f:
        f.write(kept + "\n\n" + "\n".join(out))
    print("%d crates, %d licence texts" % (len(packages), len(texts)))


if __name__ == "__main__":
    main()
