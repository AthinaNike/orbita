#!/usr/bin/env python3
"""Controlla Localizable.xcstrings: JSON valido, segnaposto en/it coincidenti, conteggio chiavi tradotte."""
import json, re, sys
P = "Packages/OsaurusCore/Resources/Localizable.xcstrings"
PH = re.compile(r"%(?:\d+\$)?(?:l{0,2}|h{0,2}|z|q)?[@dDuUxXoOfeEgGcCsSpaAi]|%%")
def ph_ok(src, val):
    """Segnaposto coincidenti (ignorando %1$). Ammesso omettere i suffissi plurali inglesi
    in coda, come "model%2$@" ("" o "s"): argomenti finali non usati da String(format:)."""
    norm = lambda t: sorted(re.sub(r"%\d+\$", "%", m) for m in PH.findall(t))
    if norm(src) == norm(val): return True
    suf = re.findall(r"[A-Za-z]%(\d+)\$@", src)
    if not suf: return False
    pos = sorted(int(n) for n in re.findall(r"%(\d+)\$", src))
    drop = {int(n) for n in suf if int(n) > len(pos) - len(suf)}
    kept = re.sub(r"[A-Za-z]%(\d+)\$@", lambda m: "" if int(m.group(1)) in drop else m.group(0), src)
    return norm(kept) == norm(val) and not any(f"%{n}$" in val for n in drop)

d = json.load(open(P))
s = d["strings"]
tot = len(s); done = 0; bad = []
for k, v in s.items():
    loc = v.get("localizations", {})
    it = loc.get("it")
    if not it: continue
    done += 1
    if "variations" in it:  # plurali: ogni forma "other" deve avere i segnaposto della forma inglese
        en_pl = loc.get("en", {}).get("variations", {}).get("plural", {})
        src = en_pl.get("other", {}).get("stringUnit", {}).get("value", k)
        val = it["variations"].get("plural", {}).get("other", {}).get("stringUnit", {}).get("value", "")
        if not ph_ok(src, val): bad.append(k)
        continue
    src = loc.get("en", {}).get("stringUnit", {}).get("value", k)
    if not ph_ok(src, it["stringUnit"]["value"]): bad.append(k)
print(f"chiavi tradotte in italiano: {done} / {tot}")
print(f"segnaposto non coincidenti: {len(bad)}")
for k in bad[:20]: print("  ", repr(k))
sys.exit(1 if bad else 0)
