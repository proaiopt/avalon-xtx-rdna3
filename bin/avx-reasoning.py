#!/usr/bin/env python3
"""avalon-xtx: toont of de server op reasoning_effort reageert (off, low, high, xhigh, en zonder instelling).
Per niveau: aantal gegenereerde tokens (reasoning + antwoord), lengte van de reasoning in tekens, tijd en het antwoord.
  avx-reasoning.py [--runs 2]
"""
import argparse, json, os, time, urllib.request

Q = ("Een winkel verkoopt pennen in dozen van 12 en van 20 stuks. Ik heb precies 148 pennen nodig, zonder rest. "
     "Hoeveel dozen van elk soort kan ik kopen? Geef alle oplossingen. Eindig met de regel 'ANTWOORD: ...'.")

def ask(url, key, effort):
    kw = {} if effort is None else {"reasoning_effort": effort}
    body = {"messages": [{"role": "user", "content": Q}], "max_tokens": 12000, "temperature": 0, "chat_template_kwargs": kw}
    h = {"Content-Type": "application/json"}
    if key:
        h["Authorization"] = "Bearer " + key
    t = time.monotonic()
    req = urllib.request.Request(url + "/v1/chat/completions", data=json.dumps(body).encode(), headers=h)
    with urllib.request.urlopen(req, timeout=1800) as r:
        d = json.loads(r.read())
    m = d["choices"][0]["message"]
    ans = (m.get("content") or "").strip().splitlines()
    last = next((l for l in reversed(ans) if "ANTWOORD" in l.upper()), ans[-1] if ans else "")
    return d["usage"]["completion_tokens"], len(m.get("reasoning_content") or ""), time.monotonic() - t, last[:70]

ap = argparse.ArgumentParser()
ap.add_argument("--url", default="http://127.0.0.1:" + os.environ.get("AVX_PORT", "8080"))
ap.add_argument("--key", default=os.environ.get("AVX_API_KEY", ""))
ap.add_argument("--runs", type=int, default=2)
a = ap.parse_args()
print(f"{'effort':<9}{'tokens':>8}{'reasoning(tekens)':>19}{'tijd(s)':>9}  antwoord")
for e in ("off", "low", "high", "xhigh", None):
    for _ in range(a.runs):
        try:
            n, rc, s, last = ask(a.url, a.key, e)
            print(f"{e or '(geen)':<9}{n:>8}{rc:>19}{s:>9.1f}  {last}", flush=True)
        except Exception as ex:
            print(f"{e or '(geen)':<9} fout: {str(ex)[:80]}", flush=True)
