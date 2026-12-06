#!/usr/bin/env python3
"""avalon-xtx: meet of reasoning_effort (none, low, high, xhigh) echt iets verandert.
Tien moeilijke rekenvragen (juiste antwoorden worden hier met een brute-force berekening vastgesteld), elk op elk niveau,
via het top-level veld reasoning_effort, temperatuur 0. Per niveau: gemiddeld aantal tokens, reasoning-tekens, tijd en
hoeveel antwoorden goed zijn. Draai: python3 avx-reasoning.py
"""
import argparse, json, os, re, statistics, time, urllib.error, urllib.request
from itertools import product


def crt(seed):
    mods = [(7, 11, 13), (5, 9, 11), (8, 9, 7), (11, 13, 6), (7, 15, 8)][seed]
    rem = [(3, 5, 8), (2, 4, 7), (5, 2, 3), (4, 9, 1), (2, 7, 5)][seed]
    n = next(x for x in range(1, 10**6) if all(x % m == r for m, r in zip(mods, rem)))
    t = (f"Zoek het kleinste positieve gehele getal N waarvoor geldt: N gedeeld door {mods[0]} geeft rest {rem[0]}, "
         f"N gedeeld door {mods[1]} geeft rest {rem[1]} en N gedeeld door {mods[2]} geeft rest {rem[2]}.")
    return t, n


def incl(seed):
    N, a, b, c = [(8000, 6, 10, 15), (9000, 4, 14, 21)][seed]
    n = sum(1 for x in range(1, N + 1) if (x % a == 0 or x % b == 0) and x % c != 0)
    return f"Hoeveel gehele getallen van 1 tot en met {N} zijn deelbaar door {a} of door {b}, maar niet door {c}?", n


def paths(seed):
    grids = [["....#.", ".#....", "...#..", "#.....", "..#...", "......"],
             [".#....", "....#.", ".#....", "...#..", "#.....", "......"]][seed]
    R, C = len(grids), len(grids[0])
    dp = [[0] * C for _ in range(R)]
    dp[0][0] = 1
    for i, j in product(range(R), range(C)):
        if grids[i][j] == "#" or (i == 0 and j == 0):
            continue
        dp[i][j] = (dp[i - 1][j] if i else 0) + (dp[i][j - 1] if j else 0)
    t = ("Een raster (rij 1 bovenaan). '.' is vrij, '#' is geblokkeerd:\n" + "\n".join(grids) +
         "\nHoeveel verschillende routes zijn er van linksboven naar rechtsonder als je alleen naar rechts of naar beneden mag "
         "en niet over een '#' mag?")
    return t, dp[-1][-1]


def lastdigits(seed):
    a, b = [(7, 243), (13, 187)][seed]
    return f"Wat zijn de laatste twee cijfers van {a}^{b}? Geef het getal 0 tot 99 als getal (zonder voorloopnul).", pow(a, b, 100)


def divisors(seed):
    n = [2 ** 4 * 3 ** 3 * 5 * 7 ** 2, 2 ** 3 * 3 ** 2 * 5 ** 2 * 11 * 13][seed]
    return f"Hoeveel positieve delers heeft {n}?", sum(1 for d in range(1, n + 1) if n % d == 0)


PROBLEMS = [f(s) for f in (crt, incl, paths, lastdigits, divisors) for s in (0, 1)]
TAIL = " Eindig met precies de regel 'ANTWOORD: <getal>'."
LEVELS = ["none", "low", "high", "xhigh"]


def call(url, key, effort, prompt):
    body = {"messages": [{"role": "user", "content": prompt + TAIL}], "max_tokens": 20000, "temperature": 0,
            "reasoning_effort": effort}
    h = {"Content-Type": "application/json"}
    if key:
        h["Authorization"] = "Bearer " + key
    t = time.monotonic()
    req = urllib.request.Request(url + "/v1/chat/completions", data=json.dumps(body).encode(), headers=h)
    with urllib.request.urlopen(req, timeout=3600) as r:
        d = json.loads(r.read())
    m = d["choices"][0]["message"]
    txt = m.get("content") or ""
    f = re.findall(r"ANTWOORD:\s*\**\s*(-?\d+)", txt, re.I)
    return {"tokens": d["usage"]["completion_tokens"], "rc": len(m.get("reasoning_content") or ""),
            "s": time.monotonic() - t, "ans": f[-1] if f else "?", "cut": d["choices"][0].get("finish_reason") == "length"}


ap = argparse.ArgumentParser()
ap.add_argument("--url", default="http://127.0.0.1:" + os.environ.get("AVX_PORT", "8080"))
ap.add_argument("--key", default=os.environ.get("AVX_API_KEY", ""))
a = ap.parse_args()
res = {lv: [] for lv in LEVELS}
print(f"{'vraag':<7}{'juist':>7}" + "".join(f"{lv:>16}" for lv in LEVELS) + "   (tokens / reasoning-tekens, * = fout)")
for i, (q, right) in enumerate(PROBLEMS, 1):
    row = f"{i:<7}{right:>7}"
    for lv in LEVELS:
        try:
            r = call(a.url, a.key, lv, q)
        except urllib.error.URLError as e:
            row += f"{'fout':>16}"
            continue
        r["ok"] = r["ans"] == str(right)
        res[lv].append(r)
        row += f"{str(r['tokens']) + '/' + str(r['rc']) + ('' if r['ok'] else '*') + ('!' if r['cut'] else ''):>16}"
    print(row, flush=True)
print("\nSAMENVATTING per niveau (10 vragen)")
print(f"{'niveau':<8}{'goed':>6}{'tokens(med)':>13}{'reasoning(med)':>16}{'tijd(gem s)':>13}")
for lv in LEVELS:
    r = res[lv]
    if r:
        print(f"{lv:<8}{sum(x['ok'] for x in r):>3}/{len(r):<2}{statistics.median(x['tokens'] for x in r):>13.0f}"
              f"{statistics.median(x['rc'] for x in r):>16.0f}{statistics.mean(x['s'] for x in r):>13.1f}")
