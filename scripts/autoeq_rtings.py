#!/usr/bin/env python3
"""Собирает каталог коррекций Rtings из репозитория AutoEq (MIT, Jaakko Pasanen) в один JSON-ресурс.

Запуск:  python3 -I scripts/autoeq_rtings.py <AutoEq>/results/Rtings <AutoEq-commit> <out.json>
Вход — только ParametricEQ.txt; другие файлы не читаются и не исполняются.
Цель измерения у AutoEq одна (Harman); стенд — B&K 5128 или HMS II.3 (название папки).
"""
import json
import os
import re
import sys

TYPES = {"over-ear": "over-ear", "in-ear": "in-ear", "earbud": "earbuds"}
KINDS = {"PK", "LSC", "HSC"}
MULTI_BRANDS = ["Bang & Olufsen", "Bowers & Wilkins", "Turtle Beach", "Under Armour", "Tin HiFi",
                "Cooler Master", "Cambridge Audio", "Ultimate Ears", "Sound Intone", "Status Audio",
                "Altec Lansing", "Master & Dynamic", "House of Marley", "Sol Republic"]
LINE = re.compile(r"^Filter\s+\d+:\s+ON\s+(\w+)\s+Fc\s+([\d.]+)\s+Hz\s+Gain\s+(-?[\d.]+)\s+dB\s+Q\s+([\d.]+)\s*$")
PREAMP = re.compile(r"^Preamp:\s*(-?[\d.]+)\s*dB\s*$")


def split_brand(full):
    for b in MULTI_BRANDS:
        if full.startswith(b + " "):
            return b, full[len(b) + 1:]
    head, _, tail = full.partition(" ")
    return (head, tail) if tail else (full, full)


def split_variant(name):
    m = re.search(r"\s*\(([^()]*)\)\s*$", name)
    if m and re.search(r"ANC|earpads", m.group(1), re.I):
        return name[:m.start()].strip(), m.group(1)
    return name, None


def slug(text):
    return re.sub(r"[^a-z0-9]+", "-", text.lower()).strip("-")


def main(root, commit, out):
    entries, seen = [], set()
    for rig in sorted(os.listdir(root)):
        path = os.path.join(root, rig)
        if not os.path.isdir(path):
            continue
        kind = TYPES[rig.rsplit(" ", 1)[1]]
        rig_name = "5128" if "5128" in rig else "HMS"
        for full in sorted(os.listdir(path)):
            txt = os.path.join(path, full, full + " ParametricEQ.txt")
            if not os.path.isfile(txt):
                continue
            preamp, filters = None, []
            for line in open(txt, encoding="utf-8").read().splitlines():
                if m := PREAMP.match(line.strip()):
                    preamp = float(m.group(1))
                elif m := LINE.match(line.strip()):
                    if m.group(1) not in KINDS:
                        raise SystemExit(f"{full}: неизвестный тип {m.group(1)}")
                    filters.append([m.group(1), float(m.group(2)), float(m.group(3)), float(m.group(4))])
            if preamp is None or not filters:
                raise SystemExit(f"{full}: нет preamp или фильтров")
            brand, rest = split_brand(full)
            name, variant = split_variant(rest)
            ident = f"rtings-{slug(full)}"
            if ident in seen:
                ident += "-" + rig_name.lower()
            seen.add(ident)
            entry = {"id": ident, "brand": brand, "name": name, "type": kind, "rig": rig_name,
                     "preamp": preamp, "filters": filters}
            if variant:
                entry["variant"] = variant
            entries.append(entry)
    entries.sort(key=lambda e: (e["brand"].lower(), e["name"].lower(), e.get("variant", "")))
    doc = {"attribution": "Коррекции: AutoEQ (Jaakko Pasanen, MIT), измерения RTINGS.com",
           "source": "github.com/jaakkopasanen/AutoEq results/Rtings", "commit": commit,
           "license": "MIT", "filters": "[тип PK|LSC|HSC, Fc Гц, усиление дБ, Q]", "entries": entries}
    with open(out, "w", encoding="utf-8") as f:
        json.dump(doc, f, ensure_ascii=False, separators=(",", ":"))
    print(len(entries), "моделей,", os.path.getsize(out), "байт")


if __name__ == "__main__":
    main(*sys.argv[1:4])
