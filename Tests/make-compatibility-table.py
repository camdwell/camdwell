#!/usr/bin/env python3
"""Builds the table in Tests/COMPATIBILITY.md from .build/fake-camera-results/*.tsv (written by BrandTests).
Run the tests first (./run-fake-camera-tests.sh), then: python3 Tests/make-compatibility-table.py > /tmp/table.md
Only the table and the per-profile notes are printed; the prose of COMPATIBILITY.md is written by hand."""
import glob, os, sys
here = os.path.dirname(os.path.abspath(__file__))
res = os.path.join(here, "..", ".build", "fake-camera-results")
order = ["hikvision", "hikvision-ptz", "hikvision-nvr", "dahua", "dahua-ptz", "amcrest", "lorex", "reolink", "reolink-4k", "tapo", "uniview",
         "axis", "eufy", "unifi", "foscam", "annke", "ezviz", "imou", "aqara", "hanwha", "bosch", "vivotek", "wyze"]
cols = ["login", "liveMain", "subStream", "sound", "turnAndZoom", "wrongPassword"]
heads = ["login", "live video (main)", "sub stream", "sound", "turn and zoom", "wrong password"]
rows = {}
for f in glob.glob(os.path.join(res, "*.tsv")):
    d = {}
    for line in open(f, encoding="utf-8"):
        k, _, v = line.rstrip("\n").partition("\t")
        d[k] = v
    rows[os.path.basename(f)[:-4]] = d
ids = [i for i in order if i in rows] + sorted(i for i in rows if i not in order)
print("| profile | " + " | ".join(heads) + " | evidence |")
print("|---|" + "---|" * (len(heads) + 1))
for i in ids:
    d = rows[i]
    cells = [d.get(c, "").split("\t")[0] or "?" for c in cols]
    print(f"| {d['name']} | " + " | ".join(cells) + f" | {d['confidence']} |")
print()
print("Details (what each line of the table was made of):")
print()
for i in ids:
    d = rows[i]
    print(f"- **{d['name']}** (`{i}`): ports {d.get('ports','')}" + (f"; OEM of {d['oem']}" if d.get("oem") else ""))
    for c in cols:
        v = d.get(c, "")
        r, _, note = v.partition("\t")
        print(f"  - {c}: {r}, {note}")
    if "guess" in d:
        r, _, note = d["guess"].partition("\t")
        print(f"  - without ONVIF (stream-address guesses only): {r}, {note}")
