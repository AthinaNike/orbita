#!/usr/bin/env python3
"""Applica traduzioni italiane (JSON {chiave: testo}) a Localizable.xcstrings preservando formato e ordine.
Uso: apply-it-translations.py traduzioni.json"""
import json, re, sys
P = "Packages/OsaurusCore/Resources/Localizable.xcstrings"
raw = open(P, encoding="utf-8").read()
d = json.loads(raw)
def dump(x):
    o = json.dumps(x, ensure_ascii=False, indent=2, separators=(",", " : "))
    # Xcode scrive i dizionari vuoti come "{", riga vuota, "}"
    return re.sub(r"^( *)(.*) : \{\}(,?)$", lambda m: f"{m.group(1)}{m.group(2)} : {{\n\n{m.group(1)}}}{m.group(3)}", o, flags=re.M)
if dump(d) != raw: sys.exit("formato non ricostruibile in modo identico")
tr = json.load(open(sys.argv[1], encoding="utf-8"))
n = 0
for k, v in tr.items():
    e = d["strings"].get(k)
    if e is None: print("chiave assente:", repr(k)); continue
    e.setdefault("localizations", {})["it"] = {"stringUnit": {"state": "translated", "value": v}}
    n += 1
open(P, "w", encoding="utf-8").write(dump(d))
print("applicate", n)
