#!/bin/bash
# Makes dist/Klatka <version>.dmg to pass on, and the source as a separate zip.
# Stops if anything about the person who builds it ended up inside.
set -euo pipefail
cd "$(dirname "$0")/.."; V=$(sed -n 's/^.*VERSION=\([0-9.]*\);.*/\1/p' scripts/build-app.sh)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; mkdir -p dist
scripts/build-app.sh "$T/Klatka" | tail -1
cp "handoff/START HERE.html" handoff/CLAUDE.md "$T/Klatka/"; ln -s /Applications "$T/Klatka/Applications"
mkdir "$T/src"; cp -R Sources Resources scripts handoff docs Package.swift README.md LICENSE THIRD-PARTY.md CONTRIBUTING.md .gitignore "$T/src/"; find "$T" -name .DS_Store -delete
# names of this Mac's user and of their NAS
python3 -I - "$T" "$(id -un)" "$(id -F)" <<'P'
import json, os, re, sys
root, words = sys.argv[1], [sys.argv[2]] + sys.argv[3].split()
for name in ("Klatka", "Kadr"):  # the app was called Kadr before 3.0
    try: c = json.load(open(os.path.expanduser(f"~/Library/Application Support/{name}/nas.json")))
    except OSError: continue
    words += [c.get("host", ""), c.get("host", "").split(".")[0], c.get("user", ""), c.get("root", "")]
# whole words only: a short first name is part of many ordinary ones
find = re.compile("|".join(r"(?<![A-Za-z])" + re.escape(w) + r"(?![A-Za-z])" for w in {w for w in words if len(w) > 3}).encode(), re.I)
# the name on the licence is public, but only there and in web addresses
owner = re.search(r"Copyright \(c\) \d+ (.+)", open(os.path.join(root, "src/LICENSE")).read()).group(1)
public = re.compile("|".join(p + re.escape(owner) for p in (r"io\.github\.", r"github\.com/", r"Copyright \(c\) \d+ ")).encode())
bad = 0; n = 0
for d, _, files in os.walk(root):
    for f in files:
        p = os.path.join(d, f)
        if os.path.islink(p): continue
        n += 1; m = find.search(public.sub(b"", open(p, "rb").read()))
        if m or f in ("nas.json", ".DS_Store") or f.endswith((".klatka", ".kadr", ".sqlite", ".mp3", ".m4a")): bad += 1; print("personal:", p[len(root):], m.group() if m else "")
print(f"{n} files checked, {bad} with something personal"); sys.exit(bad > 0)
P
rm -f "dist/Klatka $V.dmg" "dist/Klatka $V source.zip"
hdiutil create -quiet -volname Klatka -srcfolder "$T/Klatka" -format ULMO -fs HFS+ "dist/Klatka $V.dmg"
(cd "$T" && mv src "Klatka $V source" && zip -qry -X "$OLDPWD/dist/Klatka $V source.zip" "Klatka $V source")
ls -lh dist | tail -n +2
