#!/usr/bin/env python3
"""avalon-xtx: test hoe de server reasoning_effort verwerkt. Draai: python3 avx-reasoning.py [--runs 2]

Deel 1 (probe): elke waarde via twee wegen (top-level veld en chat_template_kwargs) met een piepklein verzoek.
         Toont per combinatie de HTTP-status en de foutmelding van de server. Zo zie je welke waarden bestaan.
Deel 2 (effect): alleen de combinaties die in deel 1 goed gingen, met een moeilijke vraag (juist antwoord 346)
         en een makkelijke (juist antwoord 4). Toont tokens, reasoning-tekens, tijd en of het antwoord klopt.
"""
import argparse, json, os, re, time, urllib.error, urllib.request

HARD = ("Zoek het kleinste positieve gehele getal N met: N gedeeld door 7 geeft rest 3, N gedeeld door 11 geeft rest 5 "
        "en N gedeeld door 13 geeft rest 8. Eindig met precies de regel 'ANTWOORD: <getal>'.")
EASY = "Hoeveel is 2 + 2? Eindig met precies de regel 'ANTWOORD: <getal>'."
VALUES = ["off", "none", "low", "high", "xhigh", "bogus"]


def call(url, key, effort, via, prompt, max_tokens):
    body = {"messages": [{"role": "user", "content": prompt}], "max_tokens": max_tokens, "temperature": 0}
    if effort is not None:
        if via == "top":
            body["reasoning_effort"] = effort
        else:
            body["chat_template_kwargs"] = {"reasoning_effort": effort}
    h = {"Content-Type": "application/json"}
    if key:
        h["Authorization"] = "Bearer " + key
    t = time.monotonic()
    req = urllib.request.Request(url + "/v1/chat/completions", data=json.dumps(body).encode(), headers=h)
    try:
        with urllib.request.urlopen(req, timeout=1800) as r:
            d = json.loads(r.read())
    except urllib.error.HTTPError as e:
        txt = e.read().decode(errors="replace")
        try:
            txt = json.loads(txt)["error"]["message"]
        except Exception:
            pass
        return {"status": e.code, "error": " ".join(txt.split())[:160]}
    except Exception as e:
        return {"status": 0, "error": str(e)[:160]}
    m = d["choices"][0]["message"]
    return {"status": 200, "tokens": d["usage"]["completion_tokens"], "rc": len(m.get("reasoning_content") or ""),
            "s": time.monotonic() - t, "text": (m.get("content") or ""), "finish": d["choices"][0].get("finish_reason")}


def answer(text):
    m = re.findall(r"ANTWOORD:\s*\**\s*(-?\d+)", text, re.I)
    return m[-1] if m else "?"


ap = argparse.ArgumentParser()
ap.add_argument("--url", default="http://127.0.0.1:" + os.environ.get("AVX_PORT", "8080"))
ap.add_argument("--key", default=os.environ.get("AVX_API_KEY", ""))
ap.add_argument("--runs", type=int, default=2)
a = ap.parse_args()

print("DEEL 1: welke waarden accepteert de server?")
print(f"{'waarde':<8}{'weg':<8}{'status':<8}melding")
ok = []
for v in VALUES:
    for via in ("top", "kwargs"):
        r = call(a.url, a.key, v, via, EASY, 8)
        print(f"{v:<8}{via:<8}{r['status']:<8}{r.get('error', '')}", flush=True)
        if r["status"] == 200 and v != "bogus":
            ok.append((v, via))
r = call(a.url, a.key, None, "top", EASY, 8)
print(f"{'(geen)':<8}{'-':<8}{r['status']:<8}{r.get('error', '')}")

print("\nDEEL 2: effect op moeilijke (juist 346) en makkelijke (juist 4) vraag")
print(f"{'waarde':<8}{'weg':<8}{'vraag':<9}{'tokens':>7}{'reasoning':>10}{'tijd':>7}  antwoord")
combos = [(None, "-")] + ok
for v, via in combos:
    for name, prompt, right in (("moeilijk", HARD, "346"), ("makkelijk", EASY, "4")):
        for _ in range(a.runs):
            r = call(a.url, a.key, v, via, prompt, 16000)
            if r["status"] != 200:
                print(f"{v or '(geen)':<8}{via:<8}{name:<9} fout {r['status']}: {r.get('error', '')}", flush=True)
                continue
            ans = answer(r["text"])
            flag = "ok" if ans == right else "FOUT"
            cut = " (afgekapt)" if r["finish"] == "length" else ""
            print(f"{v or '(geen)':<8}{via:<8}{name:<9}{r['tokens']:>7}{r['rc']:>10}{r['s']:>6.1f}s  {ans} {flag}{cut}", flush=True)
