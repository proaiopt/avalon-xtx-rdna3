#!/usr/bin/env bash
# avalon-xtx: meet of een instelling de snelheid verbetert. Verandert niets blijvend: de instellingen staan tijdelijk
# in /run/avx-tune.env en worden aan het eind weggehaald.
#
#   avx-tune.sh [--sizes 8k,32k] [--runs 3] [variant ...]
#
# Zonder varianten: adapt0 nmax3 shexp graphopt. Groep "rest": grouped mtpwin rowsasync mall shexpown
# Beschikbaar: adapt0 nmax3 shexp graphopt grouped mtpwin rowsasync mall shexpown bs ctx128k ctx256k ubd256 ubd4096
# Volgorde: base, v1, v2, ..., daarna in omgekeerde volgorde nogmaals (het schuiven van de machine valt zo weg).
# Elke arm herstart de service (verse engine). Kost per arm ongeveer het laden van het model plus de meting.
. "$(dirname "$(readlink -f "$0")")/avx-lib.sh"
need_root

declare -A V_ENV=( [adapt0]="LLAMA_MTP_ADAPT=0" [shexp]="GGML_CUDA_MOE_SHEXP_STREAM=1" [graphopt]="GGML_CUDA_GRAPH_OPT=1"
  [grouped]="GGML_CUDA_MOE_GROUPED=32" [mtpwin]="LLAMA_MTP_WINDOW=4096" [rowsasync]="LLAMA_MTP_ROWS_ASYNC=1"
  [mall]="GGML_CUDA_MOE_MALL_PREFETCH=1" [shexpown]="GGML_CUDA_MOE_SHEXP_OWN=1" )
declare -A V_ARGS=( [nmax3]="--spec-draft-n-max 3" [bs]="-bs" [ctx128k]="-c 131072" [ctx256k]="-c 262144" [ubd256]="-ubd 256" [ubd4096]="-ubd 4096" )
declare -A V_WHY=(
  [adapt0]="MTP-draft altijd vol (n-max) in plaats van token voor token kiezen"
  [nmax3]="draft tot 3 tokens (de maker raadt 2 aan voor Qwen4; adaptief binnen het maximum)"
  [shexp]="shared expert op een tweede stream (overlay-standaard: uit)"
  [graphopt]="nodes van de graaf over meerdere streams verdelen (Avalon: standaard uit)"
  [bs]="argmax op de GPU (Avalon: op de RX 7900 XT standaard uit, neutraal gemeten)"
  [grouped]="prompt: MoE-blok per groep van 32 (Avalon: experiment, standaard uit; zet CUDA-graph uit voor prompts)"
  [mtpwin]="prompt: MTP-draft krijgt alleen de laatste 4096 rijen (maker mat op 32k +1 tot 2% prompt, 1,2% trager genereren)"
  [rowsasync]="prompt: MTP-rijen via een staging-kopie, target wacht niet (Avalon: standaard uit)"
  [mall]="decode: weights vooraf in de infinity cache (MALL) lezen terwijl de merge wacht, 40 MiB (alleen HIP, standaard uit)"
  [shexpown]="decode: shared expert door de expert-kernels (maker: +0,6% per stap op RX 7900 XT, standaard uit)"
  [ctx128k]="context 131072 in plaats van 262144: meer VRAM voor expert-cache"
  [ctx256k]="context 262144 in plaats van de standaard 524288 (de maker test alleen 256k)"
  [ubd256]="draft-ubatch 256 (README van de maker) in plaats van 1024"
  [ubd4096]="draft-ubatch 4096 in plaats van 1024"
)

SIZES=8k,32k; RUNS=3; variants=()
while [ $# -gt 0 ]; do
  case "$1" in --sizes) SIZES="$2"; shift ;; --runs) RUNS="$2"; shift ;; -*) die "onbekende optie $1" ;; rest) variants+=(grouped mtpwin rowsasync mall shexpown) ;; *) variants+=("$1") ;; esac; shift
done
[ ${#variants[@]} -gt 0 ] || variants=(adapt0 nmax3 shexp graphopt)
for v in "${variants[@]}"; do [ -n "${V_ENV[$v]:-}${V_ARGS[$v]:-}" ] || die "onbekende variant '$v' (kies uit: adapt0 nmax3 shexp graphopt grouped mtpwin rowsasync mall shexpown bs ctx128k ctx256k ubd256 ubd4096, of rest)"; done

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
  # een arm die vastloopt mag de rest niet tegenhouden: na 25 minuten wordt hij afgebroken
  AVX_API_KEY="$API_KEY" timeout 1500 python3 "$AVX_DIR/bin/avx-bench.py" --url "http://127.0.0.1:$PORT" --label "$arm#$n" \
    --out "$out" --sizes "$SIZES" --runs "$RUNS" | tee -a "$dir/bench.log"
  rc=${PIPESTATUS[0]}
  [ "$rc" -eq 124 ] && warn "arm $arm: meting na 25 minuten afgebroken (waarschijnlijk een hang)"
  # geheugen na de meting: kv-grootte en hoeveel experts in de VRAM-cache zitten (laatste [mem]-regel van de engine)
  { echo "arm $arm#$n: $(journalctl -u "$SERVICE" --since "$since" --no-pager -o cat 2>/dev/null | grep '\[mem\] gpu' | grep -v fill-fail | tail -1 | cut -c1-170)"; } | tee -a "$dir/cache.log"
done

say "Samenvatting (ook in $dir/summary.txt)"
python3 "$AVX_DIR/bin/avx-tune-summary.py" "$out" | tee "$dir/summary.txt"
