#!/usr/bin/env bash
# avalon-xtx: meet of een instelling de snelheid verbetert. Verandert niets blijvend: de instellingen staan tijdelijk
# in /run/avx-tune.env en worden aan het eind weggehaald.
#
#   avx-tune.sh [--sizes 8k,32k] [--runs 3] [variant ...]
#
# Zonder varianten: adapt0 nmax3 noshexp graphopt. Beschikbaar: adapt0 nmax3 noshexp graphopt bs ctx128k ctx512k
# Volgorde: base, v1, v2, ..., daarna in omgekeerde volgorde nogmaals (het schuiven van de machine valt zo weg).
# Elke arm herstart de service (verse engine). Kost per arm ongeveer het laden van het model plus de meting.
. "$(dirname "$(readlink -f "$0")")/avx-lib.sh"
need_root

declare -A V_ENV=( [adapt0]="LLAMA_MTP_ADAPT=0" [noshexp]="GGML_CUDA_MOE_SHEXP_STREAM=0" [graphopt]="GGML_CUDA_GRAPH_OPT=1" )
declare -A V_ARGS=( [nmax3]="--spec-draft-n-max 3" [bs]="-bs" [ctx128k]="-c 131072" [ctx512k]="-c 524288" )
declare -A V_WHY=(
  [adapt0]="MTP-draft altijd vol (n-max) in plaats van token voor token kiezen"
  [nmax3]="draft tot 3 tokens (de maker raadt 2 aan voor Qwen4; adaptief binnen het maximum)"
  [noshexp]="shared expert zonder tweede stream (overlay-standaard: aan)"
  [graphopt]="nodes van de graaf over meerdere streams verdelen (Avalon: standaard uit)"
  [bs]="argmax op de GPU (Avalon: op de RX 7900 XT standaard uit, neutraal gemeten)"
  [ctx128k]="context 131072 in plaats van 262144: meer VRAM voor expert-cache"
  [ctx512k]="context 524288 in plaats van 262144 (Qwen4 kan 1.048.576; Avalon test alleen 256k)"
)

SIZES=8k,32k; RUNS=3; variants=()
while [ $# -gt 0 ]; do
  case "$1" in --sizes) SIZES="$2"; shift ;; --runs) RUNS="$2"; shift ;; -*) die "onbekende optie $1" ;; *) variants+=("$1") ;; esac; shift
done
[ ${#variants[@]} -gt 0 ] || variants=(adapt0 nmax3 noshexp graphopt)
for v in "${variants[@]}"; do [ -n "${V_ENV[$v]:-}${V_ARGS[$v]:-}" ] || die "onbekende variant '$v' (kies uit: adapt0 nmax3 noshexp graphopt bs ctx128k ctx512k)"; done

dir="$STATE_DIR/tune/$(date +%Y%m%d-%H%M%S)"; install -d "$dir"
out="$dir/results.jsonl"
TUNE_ENV=/run/avx-tune.env
restore() { rm -f "$TUNE_ENV"; systemctl restart "$SERVICE" >/dev/null 2>&1; }
trap restore EXIT
{ echo "datum: $(date -Is)"; echo "avalon: $(git_a log -1 --format='%h %s')"; echo "sizes $SIZES, runs $RUNS, varianten: ${variants[*]}"; } > "$dir/machine.txt"

say "Varianten"
for v in "${variants[@]}"; do echo "  $v: ${V_ENV[$v]:-}${V_ARGS[$v]:-}  -- ${V_WHY[$v]}"; done

arms=(base "${variants[@]}")
for ((i = ${#variants[@]}; i >= 0; i--)); do arms+=("${arms[$i]}"); done   # omgekeerd: ..., v2, v1, base
n=0
for arm in "${arms[@]}"; do
  n=$((n + 1))
  say "arm $n/${#arms[@]}: $arm"
  : > "$TUNE_ENV"
  if [ "$arm" != base ]; then
    [ -n "${V_ENV[$arm]:-}" ] && echo "export ${V_ENV[$arm]}" >> "$TUNE_ENV"
    [ -n "${V_ARGS[$arm]:-}" ] && echo "TUNE_ARGS=\"${V_ARGS[$arm]}\"" >> "$TUNE_ENV"
  fi
  chmod 644 "$TUNE_ENV"
  since=$(date '+%Y-%m-%d %H:%M:%S')
  systemctl restart "$SERVICE"
  if ! wait_loaded "$UPDATE_SMOKE_TIMEOUT"; then warn "arm $arm: de server laadde niet, overgeslagen (zie journalctl -u $SERVICE)"; continue; fi
  AVX_API_KEY="$API_KEY" python3 "$AVX_DIR/bin/avx-bench.py" --url "http://127.0.0.1:$PORT" --label "$arm#$n" \
    --out "$out" --sizes "$SIZES" --runs "$RUNS" | tee -a "$dir/bench.log"
  # geheugen na de meting: kv-grootte en hoeveel experts in de VRAM-cache zitten (laatste [mem]-regel van de engine)
  { echo "arm $arm#$n: $(journalctl -u "$SERVICE" --since "$since" --no-pager -o cat 2>/dev/null | grep '\[mem\] gpu' | grep -v fill-fail | tail -1 | cut -c1-170)"; } | tee -a "$dir/cache.log"
done

say "Samenvatting (ook in $dir/summary.txt)"
python3 "$AVX_DIR/bin/avx-tune-summary.py" "$out" | tee "$dir/summary.txt"
