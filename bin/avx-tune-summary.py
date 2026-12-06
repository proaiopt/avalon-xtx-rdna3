#!/usr/bin/env python3
"""avalon-xtx: vat de resultaten van avx-tune.sh samen (mediaan per arm en grootte, verschil met 'base')."""
import json
import statistics
import sys
from collections import defaultdict


def main():
    if len(sys.argv) != 2:
        print("gebruik: avx-tune-summary.py results.jsonl", file=sys.stderr)
        return 2
    data = defaultdict(lambda: {"d": [], "p": []})
    base_by_label = defaultdict(list)   # (size, label) -> decode_tps van base
    order, sizes = [], set()
    for line in open(sys.argv[1]):
        r = json.loads(line)
        if r.get("cache_n") or not r.get("decode_tps"):
            continue
        arm = r["label"].split("#")[0]
        if arm not in order:
            order.append(arm)
        sizes.add(r["size"])
        data[(arm, r["size"])]["d"].append(r["decode_tps"])
        if arm == "base":
            base_by_label[(r["size"], r["label"])].append(r["decode_tps"])
        if r.get("prompt_tps"):
            data[(arm, r["size"])]["p"].append(r["prompt_tps"])
    if "base" not in order:
        print("geen 'base'-meting gevonden", file=sys.stderr)
        return 1
    for what, key, unit in (("DECODE", "d", "tok/s"), ("PROMPT", "p", "tok/s")):
        print(f"\n{what} (mediaan, {unit}; tussen haakjes het verschil met base; n = aantal runs)")
        head = f"{'arm':<10}" + "".join(f"{s // 1024:>3}K{'':<20}" for s in sorted(sizes))
        print(head)
        for arm in order:
            cells = []
            for s in sorted(sizes):
                v = data[(arm, s)][key]
                b = data[("base", s)][key]
                if not v or not b:
                    cells.append(f"{'-':<23}")
                    continue
                m, mb = statistics.median(v), statistics.median(b)
                delta = "" if arm == "base" else f" ({(m / mb - 1) * 100:+.1f}%)"
                cells.append(f"{m:>7.1f}{delta:<10} n={len(v):<3}")
            print(f"{arm:<10}" + "".join(c + " " for c in cells))
    print("\nRuis: base is aan het begin en aan het eind gemeten (decode, mediaan):")
    for sz in sorted(sizes):
        labels = sorted({lb for (z, lb) in base_by_label if z == sz}, key=lambda x: int(x.split("#")[1]))
        if len(labels) >= 2:
            a = statistics.median(base_by_label[(sz, labels[0])])
            b = statistics.median(base_by_label[(sz, labels[-1])])
            print(f"  {sz // 1024}K: begin {a:.1f}, eind {b:.1f} ({(b / a - 1) * 100:+.1f}%)")
    print("Een verschil van een variant dat kleiner is dan dit schuiven telt niet als winst.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
