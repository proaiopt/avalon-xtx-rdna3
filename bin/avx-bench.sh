#!/usr/bin/env bash
# avalon-xtx: meet prompt- en decode-snelheid van de draaiende server (verse prompts, geen cache).
#
#   avx-bench.sh [--sizes 8k,32k,64k] [--runs 3] [--rounds 2]
#
# Elke ronde herstart de service (verse engine). Resultaten: /var/lib/avalon-xtx-rdna3/bench/<datum>/.
. "$(dirname "$(readlink -f "$0")")/avx-lib.sh"
need_root
SIZES=8k,32k,64k; RUNS=3; ROUNDS=2
while [ $# -gt 0 ]; do
  case "$1" in --sizes) SIZES="$2"; shift ;; --runs) RUNS="$2"; shift ;; --rounds) ROUNDS="$2"; shift ;; *) die "onbekende optie $1" ;; esac; shift
done
dir="$STATE_DIR/bench/$(date +%Y%m%d-%H%M%S)"; install -d "$dir"
out="$dir/results.jsonl"
{ echo "datum: $(date -Is)"; echo "avalon: $(git_a log -1 --format='%h %s')"; echo "rocm: $(cat "$ROCM_DIR/.info/version" 2>/dev/null)"
  echo "model: $MODEL_REPO / $MAIN_GGUF, context $CONTEXT"; grep -m1 'model name' /proc/cpuinfo; echo "RAM: $(awk '/MemTotal/{print int($2/1048576)" GiB"}' /proc/meminfo)"; } > "$dir/machine.txt"

for round in $(seq 1 "$ROUNDS"); do
  say "ronde $round"
  systemctl restart "$SERVICE"
  wait_loaded "$UPDATE_SMOKE_TIMEOUT" || die "de server laadde niet"
  AVX_API_KEY="$API_KEY" python3 "$AVX_DIR/bin/avx-bench.py" --url "http://127.0.0.1:$PORT" --label "round$round" \
    --out "$out" --sizes "$SIZES" --runs "$RUNS" | tee -a "$dir/bench.log"
done

say "samenvatting (medianen over alle rondes, alleen runs zonder cache-hergebruik)"
python3 - "$out" <<'PY' | tee "$dir/summary.txt"
import json, statistics, sys
rows = [json.loads(l) for l in open(sys.argv[1]) if l.strip()]
rows = [r for r in rows if not r.get("cache_n") and r.get("prompt_tps")]
sizes = sorted({r["size"] for r in rows})
print(f"{'lengte':>8}{'prompt tok/s':>14}{'decode tok/s':>14}")
for s in sizes:
    sel = [r for r in rows if r["size"] == s]
    k = statistics.median(r["prompt_n"] for r in sel) / 1000
    print(f"{k:>7.1f}K{statistics.median(r['prompt_tps'] for r in sel):>14.0f}{statistics.median(r['decode_tps'] for r in sel):>14.1f}")
print("\n(K = echte prompt-tokens; verschillen onder ~3% zijn ruis.)")
PY
ok "resultaten: $dir"
