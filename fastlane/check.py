#!/usr/bin/env python3
"""Checks the App Store texts in fastlane/metadata against Apple's limits. Run: python3 fastlane/check.py"""
import re, sys
from pathlib import Path

LIMITS = {"name": 30, "subtitle": 30, "keywords": 100, "promotional_text": 170, "description": 4000, "release_notes": 4000}
root, bad = Path(__file__).parent / "metadata", []
for loc in sorted(p for p in root.iterdir() if (p / "name.txt").exists()):
    t = {k: (loc / f"{k}.txt").read_text().strip() for k in LIMITS}
    print(f"{loc.name:8}", " ".join(f"{k}={len(v)}/{LIMITS[k]}" for k, v in t.items()))
    bad += [f"{loc.name}: {k} is too long" for k, v in t.items() if len(v) > LIMITS[k]]
    bad += [f"{loc.name}: {k} is empty" for k, v in t.items() if not v]
    keys = t["keywords"].lower().split(",")
    used = set(re.findall(r"\w+", (t["name"] + " " + t["subtitle"]).lower()))
    bad += [f"{loc.name}: keyword '{k}' is there twice or is in the name or subtitle" for k in set(keys) if keys.count(k) > 1 or k in used]
    bad += [f"{loc.name}: space around a comma in keywords"] if re.search(r",\s|\s,", t["keywords"]) else []
    bad += [f"{loc.name}: internal note or email in {k}" for k, v in t.items() if re.search(r"[Ii]nternal:|\bNV\b|\bTODO\b|\S@\S", v)]
notes = root / "review_information" / "notes.txt"
if len(notes.read_bytes()) > 4000: bad.append("review notes are over 4000 bytes")
print("\n".join(bad) or "OK")
sys.exit(bool(bad))
