#!/usr/bin/env python3
"""Writes licenses/rust-crates/: the Rust crates compiled into the Windows app, with their licence texts.

Run after changing Windows/src-tauri/Cargo.lock (docs/RELEASING.md). Needs cargo with the crates downloaded
(cargo fetch --locked --target x86_64-pc-windows-msvc, in Windows/src-tauri).
"""
import hashlib, json, pathlib, re, subprocess

ROOT = pathlib.Path(__file__).resolve().parent.parent
OUT = ROOT / "licenses" / "rust-crates"
meta = json.loads(subprocess.run(
    ["cargo", "metadata", "--locked", "--offline", "--format-version=1", "--filter-platform=x86_64-pc-windows-msvc"],
    cwd=ROOT / "Windows" / "src-tauri", check=True, capture_output=True).stdout)

# Everything reachable through normal dependencies: build-time-only and test-only crates are not in the app.
nodes = {n["id"]: n for n in meta["resolve"]["nodes"]}
root = meta["resolve"]["root"]
seen, todo = {root}, [root]
while todo:
    for dep in nodes[todo.pop()]["deps"]:
        if dep["pkg"] not in seen and any(k["kind"] is None for k in dep["dep_kinds"]):
            seen.add(dep["pkg"]); todo.append(dep["pkg"])
crates = sorted((p for p in meta["packages"] if p["id"] in seen - {root}), key=lambda p: (p["name"], p["version"]))

texts, users, without = {}, {}, []
for p in crates:
    folder = pathlib.Path(p["manifest_path"]).parent
    files = sorted(f for f in folder.iterdir() if f.is_file() and re.match(r"(licen[cs]e|copying|copyright|notice|unlicense)", f.name, re.I))
    for f in files:
        text = f.read_text(errors="replace").replace("\r\n", "\n").strip()
        key = hashlib.sha256(re.sub(r"\s+", " ", text).encode()).hexdigest()
        texts.setdefault(key, text)
        users.setdefault(key, []).append(f"{p['name']} {p['version']}")
    if not files:
        without.append(p)

OUT.mkdir(parents=True, exist_ok=True)
with open(OUT / "CRATES.txt", "w") as o:
    o.write(f"The {len(crates)} Rust crates in the Windows app: name, version, licence, source.\n"
            "Written by scripts/rust-licenses.py. The licence texts are in LICENSES.txt.\n\n")
    for p in crates:
        o.write(f"{p['name']} {p['version']} | {p['license'] or 'see source'} | {p['repository'] or 'https://crates.io/crates/' + p['name']}\n")
    o.write("\nThese packages come without a licence file. The licence named above applies; the standard texts are in LICENSES.txt:\n")
    for p in without:
        o.write(f"{p['name']} {p['version']}, by {', '.join(re.sub(r' *<[^>]*>', '', a) for a in p['authors']) or 'its contributors'}\n")
with open(OUT / "LICENSES.txt", "w") as o:
    for key in sorted(texts, key=lambda k: users[k][0]):
        o.write("=" * 100 + "\n" + ", ".join(sorted(set(users[key]))) + "\n" + "=" * 100 + "\n\n" + texts[key] + "\n\n")
print(f"{len(crates)} crates, {len(texts)} different texts, {len(without)} crates without a licence file")
