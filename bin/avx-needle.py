#!/usr/bin/env python3
"""avalon-xtx: kwaliteitstest bij lange context (naald in een hooiberg) op een draaiende Avalon-server.

Twee soorten, greedy, reasoning uit, elke prompt uniek (geen cache):
  zoek   : een toegangscode in een commentaarregel op 10/50/90% diepte; vraag om de code (moet letterlijk kloppen)
  reken  : twee losse feiten (prijs op 20%, aantal op 80%); vraag om prijs x aantal (moet kloppen)
De lengtes zijn echte prompt-tokens (K). 32K is de controle: slaagt die niet, dan zegt een mislukking bij 400K niets.

  avx-needle.py --out needle.jsonl [--sizes 32,130,260,400] [--depths 10,50,90] [--seeds 2]
"""
import argparse
import json
import os
import random
import re
import sys
import time
import urllib.error
import urllib.request
import uuid

RATIO = 0.894   # echte tokens per gevraagde 'grootte' van de hooiberg (gemeten met avx-bench: 8192 -> 7.3K, 32768 -> 29.3K)


def post(url, body, key, timeout=3600):
    h = {"Content-Type": "application/json"}
    if key:
        h["Authorization"] = "Bearer " + key
    req = urllib.request.Request(url, data=json.dumps(body).encode(), headers=h)
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return json.loads(r.read())


def functions(n_tokens, seed):
    """Lijst synthetische functies (zelfde generator als avx-bench.py), samen ~1,8 tekens per gevraagd token."""
    rnd = random.Random(seed)
    out, chars, i = [], 0, 0
    while chars < n_tokens * 1.8:
        a, b, c = rnd.randint(1, 999), rnd.randint(1, 99), rnd.choice(["min", "max", "abs", "floor"])
        s = (f"export function rule{i}(x, y) {{\n  const k = Math.{c}(x * {a} - y);\n"
             f"  if (k % {b} === 0) return k / {b};\n  return rule{max(0, i - 1)}(k, x) + {a};\n}}\n")
        out.append(s)
        chars += len(s)
        i += 1
    return out


def build(kind, tokens, depth, seed):
    rnd = random.Random(seed * 7919 + tokens)
    fns = functions(int(tokens / RATIO), seed * 31 + tokens)
    letters = "bcdfghjklmnpqrstvwxz"
    if kind == "zoek":
        name = "".join(rnd.choice(letters) for _ in range(6))
        code = f"{''.join(rnd.choice(letters) for _ in range(5))}-{rnd.randint(1000, 9999)}"
        fns.insert(int(len(fns) * depth / 100), f"// NOTE: the maintenance access code for terminal {name} is {code}.\n")
        q = "In the source above there is a comment with the maintenance access code for a terminal. What is that code? Reply with the code only."
        return fns, q, code
    part = "".join(rnd.choice(letters) for _ in range(5)).upper()
    price, qty = rnd.randint(21, 99), rnd.randint(12, 49)
    fns.insert(int(len(fns) * 0.8), f"// NOTE: quantity ordered of part {part} is {qty}.\n")
    fns.insert(int(len(fns) * 0.2), f"// NOTE: unit price of part {part} is {price} euro.\n")
    q = f"In the source above, comments give the unit price and the quantity ordered of part {part}. What is the total cost in euro (unit price times quantity)? Reply with the number only."
    return fns, q, str(price * qty)


def check(kind, answer, expected):
    if kind == "zoek":
        return expected in answer
    nums = re.findall(r"\d[\d.,]*", answer.replace(" ", ""))
    return any(n.replace(",", "").replace(".", "") == expected for n in nums)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--url", default="http://127.0.0.1:" + os.environ.get("AVX_PORT", "8080"))
    ap.add_argument("--key", default=os.environ.get("AVX_API_KEY", ""))
    ap.add_argument("--out", required=True)
    ap.add_argument("--sizes", default="32,130,260,400")
    ap.add_argument("--depths", default="10,50,90")
    ap.add_argument("--seeds", type=int, default=2)
    a = ap.parse_args()
    base = a.url.rstrip("/")
    sizes = [int(s) for s in a.sizes.split(",")]
    depths = [int(d) for d in a.depths.split(",")]
    jobs = []
    for k in sizes:
        for s in range(a.seeds):
            for d in depths:
                jobs.append(("zoek", k, d, s))
            jobs.append(("reken", k, 50, s))
    results = []
    with open(a.out, "a") as f:
        for n, (kind, k, depth, seed) in enumerate(jobs, 1):
            fns, q, expected = build(kind, k * 1000, depth, seed + 1)
            content = f"Run id: {uuid.uuid4()}\n\n" + "".join(fns) + "\n" + q
            body = {"messages": [{"role": "user", "content": content}], "max_tokens": 48, "temperature": 0, "top_k": 1,
                    "top_p": 1, "min_p": 0, "seed": 42, "cache_prompt": False,
                    "chat_template_kwargs": {"enable_thinking": False}}
            t0 = time.monotonic()
            row = {"kind": kind, "k": k, "depth": depth if kind == "zoek" else "20/80", "seed": seed, "expected": expected}
            try:
                r = post(base + "/v1/chat/completions", body, a.key)
                ans = (r["choices"][0]["message"].get("content") or "").strip()
                t = r.get("timings") or {}
                row.update(prompt_n=t.get("prompt_n"), prompt_tps=round(t.get("prompt_per_second") or 0), answer=ans[:80],
                           ok=check(kind, ans, expected), finish=r["choices"][0].get("finish_reason"))
            except (urllib.error.URLError, OSError, KeyError, ValueError) as e:
                row.update(error=str(e)[:120], ok=False)
            row["wall_s"] = round(time.monotonic() - t0, 1)
            f.write(json.dumps(row) + "\n")
            f.flush()
            results.append(row)
            mark = "OK  " if row["ok"] else "FOUT"
            print(f"[{n}/{len(jobs)}] {mark} {kind:<5} {(row.get('prompt_n') or 0) / 1000:6.1f}K diep {str(row['depth']):>5}% "
                  f"verwacht {expected:<10} kreeg {row.get('answer', row.get('error', ''))[:40]!r} ({row['wall_s']} s)", flush=True)
    print("\nuitkomst (goed / totaal):")
    print(f"{'soort':<7}" + "".join(f"{k:>8}K" for k in sizes))
    for kind in ("zoek", "reken"):
        cells = []
        for k in sizes:
            sel = [r for r in results if r["kind"] == kind and r["k"] == k]
            cells.append(f"{sum(1 for r in sel if r['ok'])}/{len(sel)}")
        print(f"{kind:<7}" + "".join(f"{c:>9}" for c in cells))
    return 0


if __name__ == "__main__":
    sys.exit(main())
