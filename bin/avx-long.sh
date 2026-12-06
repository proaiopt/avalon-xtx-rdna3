#!/usr/bin/env bash
# avalon-xtx: lange-contexttest. Start de server tijdelijk met context 524288 en meet
#   1. prompt- en decodesnelheid bij een echt gevulde context (130K, 260K, 400K)
#   2. of het model bij die lengtes nog goed antwoordt (avx-needle.py: zoek en reken, met 32K als controle)
# Verandert niets blijvend: aan het eind start de service weer met de gewone instellingen.
#
#   avx-long.sh [--max 400] [--seeds 2]
. "$(dirname "$(readlink -f "$0")")/avx-lib.sh"
need_root
MAX=400; SEEDS=2
while [ $# -gt 0 ]; do
  case "$1" in --max) MAX="$2"; shift ;; --seeds) SEEDS="$2"; shift ;; *) die "onbekende optie $1" ;; esac; shift
done
sizes_q="32,$((MAX * 33 / 100)),$((MAX * 65 / 100)),$MAX"
dir="$STATE_DIR/long/$(date +%Y%m%d-%H%M%S)"; install -d "$dir"
TUNE_ENV=/run/avx-tune.env
restore() { rm -f "$TUNE_ENV"; systemctl restart "$SERVICE" >/dev/null 2>&1; }
trap restore EXIT
{ echo "datum: $(date -Is)"; echo "avalon: $(git_a log -1 --format='%h %s')"; echo "context 524288, max ${MAX}K, seeds $SEEDS"; } > "$dir/machine.txt"

say "server starten met context 524288 (duurt een paar minuten)"
echo 'TUNE_ARGS="-c 524288"' > "$TUNE_ENV"; chmod 644 "$TUNE_ENV"
since=$(date '+%Y-%m-%d %H:%M:%S')
systemctl restart "$SERVICE"
wait_loaded "$UPDATE_SMOKE_TIMEOUT" || die "de server laadde niet met context 524288 (zie journalctl -u $SERVICE)"
journalctl -u "$SERVICE" --since "$since" --no-pager -o cat 2>/dev/null | grep -E 'n_ctx_slot|\[mem\] gpu' | grep -v fill-fail | tail -2 | cut -c1-170 | tee "$dir/start.log"

say "1/2 snelheid bij gevulde context (de maten zijn gevraagd; het label toont de echte tokens)"
# gevraagde grootte = echte tokens / 0,894
AVX_API_KEY="$API_KEY" python3 "$AVX_DIR/bin/avx-bench.py" --url "http://127.0.0.1:$PORT" --label long --out "$dir/speed.jsonl" \
  --sizes "$((MAX * 33 / 100 * 1000 * 1000 / 894))","$((MAX * 65 / 100 * 1000 * 1000 / 894))","$((MAX * 1000 * 1000 / 894))" --runs 1 --decode 256 | tee "$dir/speed.log"

say "2/2 kwaliteit bij lange context: sizes ${sizes_q}K"
AVX_API_KEY="$API_KEY" python3 "$AVX_DIR/bin/avx-needle.py" --url "http://127.0.0.1:$PORT" --out "$dir/needle.jsonl" \
  --sizes "$sizes_q" --seeds "$SEEDS" | tee "$dir/needle.log"
journalctl -u "$SERVICE" --since "$since" --no-pager -o cat 2>/dev/null | grep '\[mem\] gpu' | grep -v fill-fail | tail -1 | cut -c1-170 | tee -a "$dir/start.log"
ok "klaar. Alles staat in $dir"
