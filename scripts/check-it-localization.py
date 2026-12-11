#!/usr/bin/env python3
"""Controlla Localizable.xcstrings: JSON valido, segnaposto en/it coincidenti, conteggio chiavi tradotte."""
import json, re, sys
P = "Packages/OsaurusCore/Resources/Localizable.xcstrings"
PH = re.compile(r"%(?:\d+\$)?(?:l{0,2}|h{0,2}|z|q)?[@dDuUxXoOfeEgGcCsSpaAi]|%%")
d = json.load(open(P))
s = d["strings"]
tot = len(s); done = 0; bad = []
for k, v in s.items():
    it = v.get("localizations", {}).get("it", {}).get("stringUnit")
    if not it: continue
    done += 1
    if sorted(PH.findall(k)) != sorted(PH.findall(it["value"])): bad.append(k)
print(f"chiavi tradotte in italiano: {done} / {tot}")
print(f"segnaposto non coincidenti: {len(bad)}")
for k in bad[:20]: print("  ", repr(k))
sys.exit(1 if bad else 0)
