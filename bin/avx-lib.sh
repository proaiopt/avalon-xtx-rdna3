#!/usr/bin/env bash
# avalon-xtx: gedeelde functies. Wordt ge-"source"d door de andere avx-* scripts.
set -o pipefail

AVX_SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
AVX_NAME=avalon-xtx; CMD_PREFIX=avx; AVALON_DIR_DEFAULT=/opt/ai/avalon; CONFLICTS=
UPSTREAM_URL_DEFAULT=https://github.com/freriadoc/Avalon.git; UPSTREAM_REF_DEFAULT=main
# shellcheck disable=SC1091
[ -f "$AVX_SELF_DIR/variant.env" ] && . "$AVX_SELF_DIR/variant.env"
AVX_CONF="${AVX_CONF:-/etc/$AVX_NAME/avx.conf}"

# --- standaardwaarden (overschreven door avx.conf) ---
AVALON_DIR=$AVALON_DIR_DEFAULT
DATA_DIR=/opt/ai/Avalon-data
AVX_DIR="$AVX_SELF_DIR"
SERVICE_USER=avalon
ROCM_DIR=/opt/rocm-10.2
ROCM_URL=https://stable.repo.amd.com/rocm/core/tarball/therock-dist-linux-gfx110X-all-10.2.0.tar.gz
AMDGPU_TARGETS=gfx1100
UPSTREAM_URL=$UPSTREAM_URL_DEFAULT
UPSTREAM_REF=$UPSTREAM_REF_DEFAULT
KEEP_GOOD_TAGS=10
MODEL_REPO=freriadoc/Qwen4-35B-A3B-Avalon-GGUF
MAIN_GGUF=Qwen4-35B-A3B-Avalon-IQ4K-00001-of-00003.gguf
MTP_REPO=freriadoc/Qwen4-35B-A3B-Avalon-GGUF
MTP_GGUF=MTP/mtp-Qwen4-35B-A3B-shared-Q8_0.gguf
VISION=yes
MMPROJ_REPO=ggml-org/Qwen4-35B-A3B-GGUF
MMPROJ=mmproj-Qwen4-35B-A3B-Q8_0.gguf
MODEL_GIB=39
DISK_GIB=44
HOST=0.0.0.0
PORT=8080
API_KEY=
CONTEXT=524288
BATCH=32768
UBATCH=32768
KV_K=q8_0
KV_V=q4_0
SPEC_DRAFT_N_MAX=2
UBATCH_DRAFT=1024
DRAFT_VOCAB=auto
MOE_CACHE_MIN_EXPERT_KB=256
EXTRA_ARGS=""
BUILD_JOBS=
UPDATE_SMOKE_TIMEOUT=900
UPGRADE_OS_PACKAGES=yes
GIT_PPA=yes

# shellcheck disable=SC1090
[ -f "$AVX_CONF" ] && . "$AVX_CONF"
[ -z "$API_KEY" ] && [ -r "/etc/$AVX_NAME/api-key" ] && API_KEY="$(cat "/etc/$AVX_NAME/api-key")"

MODEL_DIR="$DATA_DIR/${MODEL_REPO#*/}"
SERVER_BIN="$AVALON_DIR/build/bin/llama-server"
VENV="$AVALON_DIR/.venv"
SERVICE=$AVX_NAME.service
LOG_DIR=/var/log/$AVX_NAME
STATE_DIR=/var/lib/$AVX_NAME

c_b=$'\e[1m'; c_g=$'\e[32m'; c_y=$'\e[33m'; c_r=$'\e[31m'; c_0=$'\e[0m'
[ -t 1 ] || { c_b=; c_g=; c_y=; c_r=; c_0=; }
say()  { printf '%s\n' "${c_b}==>${c_0} $*"; }
ok()   { printf '%s\n' "  ${c_g}ok${c_0}  $*"; }
warn() { printf '%s\n' "  ${c_y}!!${c_0}  $*" >&2; }
die()  { printf '%s\n' "  ${c_r}FOUT${c_0} $*" >&2; exit 1; }

need_root() {
  [ "$(id -u)" -eq 0 ] || die "draai dit als root (sudo $0 $*)"
  # deze scripts horen in de container: op de Proxmox-host zouden ze er een gebruiker, mappen en pakketten bij zetten
  if [ -d /etc/pve ] && command -v pveversion >/dev/null 2>&1; then
    die "dit is de Proxmox-host: draai dit in de container (host/install-ct.sh doet de hele installatie vanaf de host)"
  fi
}

as_user() {   # een commando als SERVICE_USER
  if [ "$(id -un)" = "$SERVICE_USER" ]; then "$@"; else runuser -u "$SERVICE_USER" -- "$@"; fi
}

git_a() { as_user git -C "$AVALON_DIR" "$@"; }   # git altijd als SERVICE_USER: geen root-bestanden in de clone

auth_header() { [ -n "$API_KEY" ] && printf 'Authorization: Bearer %s' "$API_KEY" || printf 'X-None: 1'; }

wait_loaded() {   # wacht tot /health 200 geeft (llama-server geeft 503 zolang het model laadt), max $1 s
  local t=${1:-600} i=0
  while [ $i -lt "$t" ]; do
    curl -fsS -m 5 "http://127.0.0.1:$PORT/health" >/dev/null 2>&1 && return 0
    if ! systemctl is-active --quiet "$SERVICE"; then
      systemctl is-failed --quiet "$SERVICE" && return 2
    fi
    sleep 5; i=$((i + 5))
  done
  return 1
}

smoke_test() {    # één korte greedy vraag; 0 als het antwoord "Paris" bevat
  local out
  out=$(curl -fsS -m 300 "http://127.0.0.1:$PORT/v1/chat/completions" -H "$(auth_header)" \
        -H 'Content-Type: application/json' \
        -d '{"messages":[{"role":"user","content":"What is the capital of France? Answer with one word."}],
             "max_tokens":256,"temperature":0,"chat_template_kwargs":{"enable_thinking":false}}' 2>&1) || { warn "smoke: $out"; return 1; }
  printf '%s' "$out" | grep -qi 'paris' && return 0
  warn "smoke: onverwacht antwoord: $(printf '%s' "$out" | head -c 400)"
  return 1
}

rocm_ok() { [ -x "$ROCM_DIR/bin/amdclang++" ] && [ -x "$ROCM_DIR/bin/rocminfo" ]; }

rocm_install() {   # AMD's ROCm-tarball uitpakken in $ROCM_DIR (idempotent)
  rocm_ok && return 0
  local tmp="$ROCM_DIR.part"
  rm -rf "$tmp"; install -d "$tmp"
  say "ROCm downloaden en uitpakken in $ROCM_DIR (groot, eenmalig)"
  curl -fL --retry 5 --retry-delay 5 "$ROCM_URL" | tar -xz -C "$tmp" || { rm -rf "$tmp"; return 1; }
  rm -rf "$ROCM_DIR"; mv "$tmp" "$ROCM_DIR"
  rocm_ok
}

build_jobs() { echo "${BUILD_JOBS:-$(nproc)}"; }

build_server() {   # llama-server bouwen voor $AMDGPU_TARGETS (zoals de README van Avalon)
  local R=$ROCM_DIR
  as_user env PATH="$R/bin:/usr/local/bin:/usr/bin:/bin" ROCM_PATH="$R" \
    cmake -S "$AVALON_DIR" -B "$AVALON_DIR/build" -DGGML_HIP=ON -DAMDGPU_TARGETS="$AMDGPU_TARGETS" \
      -DCMAKE_BUILD_TYPE=Release -DCMAKE_C_COMPILER="$R/bin/amdclang" -DCMAKE_CXX_COMPILER="$R/bin/amdclang++" \
      -DCMAKE_PREFIX_PATH="$R" -DCMAKE_HIP_COMPILER="$R/lib/llvm/bin/clang++" -DCMAKE_HIP_FLAGS="-isystem $R/include" \
      > "$AVALON_DIR/build-configure.log" 2>&1 || { tail -20 "$AVALON_DIR/build-configure.log"; return 1; }
  as_user env PATH="$R/bin:/usr/local/bin:/usr/bin:/bin" ROCM_PATH="$R" \
    cmake --build "$AVALON_DIR/build" -j"$(build_jobs)" --target llama-server \
      > "$AVALON_DIR/build.log" 2>&1 || { tail -30 "$AVALON_DIR/build.log"; return 1; }
  [ -x "$SERVER_BIN" ]
}

model_present() { [ -f "$MODEL_DIR/$MAIN_GGUF" ] && [ -f "$MODEL_DIR/$MTP_GGUF" ] && { [ "$VISION" != yes ] || [ -f "$MODEL_DIR/$MMPROJ" ]; }; }

model_download() {   # model + MTP-head, hervatbaar, met SHA-256-controle tegen Hugging Face
  install -d -o "$SERVICE_USER" -g "$SERVICE_USER" "$DATA_DIR" "$MODEL_DIR"
  [ -x "$VENV/bin/python" ] || as_user python3 -m venv "$VENV" || return 1
  as_user "$VENV/bin/pip" install -q --upgrade --disable-pip-version-check "huggingface_hub>=0.34" || return 1
  as_user "$VENV/bin/hf" download "$MODEL_REPO" --local-dir "$MODEL_DIR" --exclude '*.jpg' --exclude '*.md' || return 1
  as_user "$VENV/bin/hf" download "$MTP_REPO" "$MTP_GGUF" --local-dir "$MODEL_DIR" || return 1
  if [ "$VISION" = yes ]; then
    as_user "$VENV/bin/hf" download "$MMPROJ_REPO" "$MMPROJ" --local-dir "$MODEL_DIR" || return 1
  fi
  say "SHA-256 van elk bestand controleren"
  as_user "$VENV/bin/python" "$AVX_DIR/bin/avx-verify.py" "$MODEL_REPO" "$MODEL_DIR" || return 1
  as_user "$VENV/bin/python" "$AVX_DIR/bin/avx-verify.py" "$MTP_REPO" "$MODEL_DIR" "$MTP_GGUF" || return 1
  if [ "$VISION" = yes ]; then
    as_user "$VENV/bin/python" "$AVX_DIR/bin/avx-verify.py" "$MMPROJ_REPO" "$MODEL_DIR" "$MMPROJ" || return 1
  fi
}

ensure_model() {   # ontbrekende modelbestanden (bv. een nieuwe MTP-head of projector) binnenhalen; zet MODEL_CHANGED=1 als er iets kwam
  if model_present && [ -s "$MODEL_DIR/.avx-verified" ]; then return 0; fi
  say "model: ontbrekende bestanden downloaden ($MODEL_REPO)"
  model_download || return 1
  chown -R "$SERVICE_USER:$SERVICE_USER" "$DATA_DIR"
  MODEL_CHANGED=1
}

cleanup_superseded() {   # bestanden die een eerdere versie van deze overlay downloadde en die niet meer gebruikt worden
  model_present || return 0
  local f
  for f in mtp-Qwen4-35B-A3B-Q8_0.gguf mmproj-F16.gguf; do
    if [ "$f" = "$MTP_GGUF" ] || [ "$f" = "$MMPROJ" ]; then continue; fi
    [ -f "$MODEL_DIR/$f" ] && rm -f "$MODEL_DIR/$f" && ok "oud bestand verwijderd: $f"
  done
  return 0
}

# --- avx.conf: alleen eigen keuzes ---------------------------------------------------------------------------------
# Alle standaardwaarden staan in dit bestand; avx.conf overschrijft ze. Een nieuwe avx.conf is dus helemaal uitgecommentarieerd,
# en bij een nieuwe CONF_SCHEMA worden de waarden die Avalon/de overlay zelf beheren eenmalig uit een bestaande avx.conf gehaald
# (backup ernaast), zodat een update de nieuwe standaardwaarden altijd meeneemt zonder handwerk.
# Blijven staan (eigen keuzes): CONTEXT, VISION, HOST, PORT, API_KEY, EXTRA_ARGS, paden, ROCM_*, AMDGPU_TARGETS, BUILD_JOBS, ...
CONF_SCHEMA=2
CONF_MANAGED='UPSTREAM_REF|MODEL_REPO|MAIN_GGUF|MTP_REPO|MTP_GGUF|MMPROJ_REPO|MMPROJ|MODEL_GIB|DISK_GIB|BATCH|UBATCH|KV_K|KV_V|SPEC_DRAFT_N_MAX|UBATCH_DRAFT|DRAFT_VOCAB|MOE_CACHE_MIN_EXPERT_KB'

conf_create() {   # nieuwe avx.conf: alles uitgecommentarieerd (= standaardwaarden)
  [ -f "$AVX_CONF" ] && return 0
  install -d "$(dirname "$AVX_CONF")"
  { sed -E 's/^([A-Z_]+=)/# \1/' "$AVX_SELF_DIR/avx.conf.example"; printf '\n# avx-conf-schema: %s\n' "$CONF_SCHEMA"; } > "$AVX_CONF"
  ok "nieuw: $AVX_CONF (alles op de standaardwaarden; haal een # weg om iets te veranderen)"
}

conf_migrate() {   # zet CONF_CHANGED=1 als avx.conf is aangepast (het script moet dan opnieuw starten om de nieuwe waarden te zien)
  CONF_CHANGED=0
  [ -f "$AVX_CONF" ] || return 0
  grep -qx "# avx-conf-schema: $CONF_SCHEMA" "$AVX_CONF" && return 0
  local gone; gone=$(grep -E "^($CONF_MANAGED)=" "$AVX_CONF" || true)
  cp -a "$AVX_CONF" "$AVX_CONF.bak-$(date +%Y%m%d-%H%M%S)"
  sed -i -E "/^($CONF_MANAGED)=/d;/^# avx-conf-schema:/d" "$AVX_CONF"
  printf '# avx-conf-schema: %s\n' "$CONF_SCHEMA" >> "$AVX_CONF"
  say "avx.conf bijgewerkt naar schema $CONF_SCHEMA (backup: $AVX_CONF.bak-*)"
  [ -n "$gone" ] && printf '%s\n' "$gone" | sed 's/^/     standaard i.p.v.: /'
  CONF_CHANGED=1
}

# --- woordenlijst van de MTP-draft: Avalon's eigen keuze 'auto' (uit install.sh van freriadoc/Avalon) -----------------
# Een taalcode of locale -> cjk, cyrillic, arabic, en-fr, latin of niets. Zonder locale (zoals onder systemd) wordt het en-fr.
draft_vocab_script() {   # a locale or language tag (fr_FR.UTF-8, sr_RS@latin, zh-Hans) -> cjk, cyrillic, arabic, en-fr, latin or nothing
    local t=${1,,} m= l r
    case "$t" in ''|c|posix|c.*|posix.*) return ;; esac
    case "$t" in *@*) m=${t#*@}; t=${t%%@*} ;; esac
    t=${t%%.*}; t=${t//_/-}; l=${t%%-*}; r="-${t#"$l"}-"
    [ "$l" = fr ] && { echo en-fr; return; }
    case "$r" in *-hans-*|*-hant-*|*-hani-*|*-jpan-*|*-kore-*|*-hang-*|*-hira-*|*-kana-*|*-bopo-*) echo cjk; return ;; esac
    case " zh ja ko yue cmn wuu hak nan gan lzh " in *" $l "*) echo cjk; return ;; esac
    case "$r@$m" in
        *-cyrl-*|*@cyrillic) echo cyrillic; return ;;
        *-arab-*|*@arabic) echo arabic; return ;;
        *-latn-*|*@latin) [ "$l" = en ] || echo latin; return ;;
    esac
    case " ru uk be bg mk sr kk ky tg mn tt ba cv ce os sah ab av kv udm " in *" $l "*) echo cyrillic; return ;; esac
    case " ar fa ur ps sd ckb ug prs " in *" $l "*) echo arabic; return ;; esac
    case " de fr es pt it nl pl cs sk sl hr bs ro hu sv da nb nn no fi et lv lt tr vi id ms ca gl eu af sq is ga cy mt fil tl sw lb fo gd br oc rm eo la uz az tk hsb dsb ast an co fy sc se smn nds wa ln zu xh st tn yo ig ha so mg haw mi sm to " in
        *" $l "*) echo latin ;;
    esac
}
draft_vocab_auto() {   # any Chinese, Japanese or Korean locale keeps cjk; else the first other script's list; else en-fr
    local lg=${LANGUAGE:-} t s first=
    for t in ${lg//:/ } ${LC_ALL:-} ${LC_MESSAGES:-} ${LANG:-} ${LC_CTYPE:-} ${LC_TIME:-} ${LC_NUMERIC:-} ${LC_MONETARY:-}; do
        s=$(draft_vocab_script "$t")
        [ "$s" = cjk ] && { echo cjk; return; }
        [ -z "$first" ] && first=$s
    done
    echo "${first:-en-fr}"
}

# --- systemd-units en commando's: bij elke installatie/update opnieuw uit de overlay gezet -----------------------------
install_units() {
  local unit=/etc/systemd/system/$SERVICE c
  sed -e "s#^User=.*#User=$SERVICE_USER#; s#^Group=.*#Group=$SERVICE_USER#; s#^WorkingDirectory=.*#WorkingDirectory=$MODEL_DIR#" \
      -e "s#/opt/ai/avalon-xtx-rdna3/bin/#$AVX_DIR/bin/#; s#^Environment=AVX_CONF=.*#Environment=AVX_CONF=$AVX_CONF#" \
      -e "s#^Description=.*#Description=Avalon + Qwen4-35B-A3B op RX 7900 XTX ($AVX_NAME)#" \
      "$AVX_DIR/systemd/avalon-xtx.service" > "$unit"
  for c in $CONFLICTS; do sed -i "/^\[Unit\]/a Conflicts=$c.service" "$unit"; done
  sed -e "s#/opt/ai/avalon-xtx-rdna3/bin/#$AVX_DIR/bin/#" "$AVX_DIR/systemd/avalon-xtx-update.service" > "/etc/systemd/system/$AVX_NAME-update.service"
  cp "$AVX_DIR/systemd/avalon-xtx-update.timer" "/etc/systemd/system/$AVX_NAME-update.timer"
  chmod 0644 "$unit" "/etc/systemd/system/$AVX_NAME-update."*
  systemctl daemon-reload
}

install_cmds() {   # /usr/local/bin/avx-*: kleine wrappers die 'bash <script>' draaien, dus ook zonder uitvoerbit na een upload via GitHub
  local f n c cmds=()
  for f in "$AVX_DIR"/bin/avx-*.sh; do
    n=$(basename "$f" .sh); case "$n" in avx-lib|avx-serve) continue ;; esac
    c="/usr/local/bin/$CMD_PREFIX-${n#avx-}"
    rm -f "$c"   # eerst weg: een oude symlink zou anders het script zelf overschrijven
    printf '#!/bin/sh\nexec bash %s "$@"\n' "$f" > "$c"; chmod 0755 "$c"; cmds+=("$CMD_PREFIX-${n#avx-}")
  done
  ok "commando's in /usr/local/bin: ${cmds[*]}"
}
