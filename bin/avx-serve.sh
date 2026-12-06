#!/usr/bin/env bash
# avalon-xtx: start llama-server met de instellingen uit avx.conf (draait onder systemd als SERVICE_USER).
. "$(dirname "$(readlink -f "$0")")/avx-lib.sh"
cd "$MODEL_DIR" || exit 1
# tijdelijke test-instellingen van avx-tune.sh (staan in /run, dus weg na een herstart van de container)
TUNE_ARGS=""
[ -f /run/avx-tune.env ] && . /run/avx-tune.env
export GGML_CUDA_MOE_CACHE_MIN_EXPERT_KB="${GGML_CUDA_MOE_CACHE_MIN_EXPERT_KB:-$MOE_CACHE_MIN_EXPERT_KB}"
export GGML_CUDA_MOE_SHEXP_STREAM="${GGML_CUDA_MOE_SHEXP_STREAM:-$MOE_SHEXP_STREAM}"
args=(-m "$MAIN_GGUF" -c "$CONTEXT" -b "$BATCH" -ub "$UBATCH" -fa on -ctk "$KV_K" -ctv "$KV_V" --jinja --parallel 1
      -md "$MTP_GGUF" --spec-type draft-mtp --spec-draft-n-max "$SPEC_DRAFT_N_MAX" -ubd "$UBATCH_DRAFT" -ctkd q8_0 -ctvd q8_0
      --host "$HOST" --port "$PORT")
[ "$VISION" = yes ] && [ -f "$MMPROJ" ] && args+=(--mmproj "$MMPROJ" --no-mmproj-offload)
[ -n "$API_KEY" ] && args+=(--api-key "$API_KEY")
# shellcheck disable=SC2206
[ -n "$EXTRA_ARGS" ] && args+=($EXTRA_ARGS)
# shellcheck disable=SC2206
[ -n "$TUNE_ARGS" ] && args+=($TUNE_ARGS)
exec "$SERVER_BIN" "${args[@]}"
