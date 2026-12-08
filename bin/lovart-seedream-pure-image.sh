#!/usr/bin/env bash
# Lovart 画布 Seedream 5.5 纯请求出图外壳（免费号）。
# 默认 --dry-run：ensure→token→prep（询价门闩+组 body），绝不 create。
# 真跑须同时 --no-dry-run --allow-create-once（仍只调 create-once 一次）。
#
# Exit: 透传子脚本；2=usage；6=拒绝（dry 却要求 create）
set -euo pipefail
BIN="$(cd "$(dirname "$0")" && pwd)"

PROMPT=""
PROMPT_FILE=""
IMAGES=""
STAGING=""
OUT_DIR=""
PROJECT_ID=""
PROJECT_JSON=""
PROJECT_NAME="Seedream画布出图"
PROFILE=""
TOKEN_FILE=""
ASPECT="9:16"
RESOLUTION="1.5K"
INTENT=""
OUT_IMAGE=""
WASM="${LOVART_WASM:-/tmp/lovart-wasm/sign.wasm}"
MARGIN="1"
DRY=1
ALLOW_CREATE=0
SKIP_ENSURE=0
SKIP_TOKEN=0
SKIP_PRICING=0
REUSE_URLS=""

usage() {
  cat <<'U'
lovart-seedream-pure-image.sh — Seedream 5.5 canvas pure-request (default --dry-run)
  --prompt TEXT | --prompt-file PATH
  --images a.png,b.png     optional refs (0–10); hang as input_args.image URL[]
  --staging DIR            work dir (default creates out/ under it)
  --out-dir DIR            prep outputs (create-body.json / GATE.json)
  --project-id ID | --project-json PATH
  --project-name NAME
  --profile N              Chrome profile for token extract (free account)
  --token-file PATH
  --aspect 9:16 --resolution 1.5K
  --intent NAME            required for create (ledger fingerprint)
  --out-image PATH.png     after create, poll-download target
  --wasm PATH --margin N   gate: balance >= price + margin (default 1)
  --dry-run                default ON
  --no-dry-run             real upload+pricing; still no create unless --allow-create-once
  --allow-create-once      BILLABLE; requires --no-dry-run
  --skip-ensure --skip-token --skip-pricing --reuse-urls PATH
U
}

while [ $# -gt 0 ]; do
  case "$1" in
    --prompt) PROMPT="${2:-}"; shift 2 ;;
    --prompt-file) PROMPT_FILE="${2:-}"; shift 2 ;;
    --images) IMAGES="${2:-}"; shift 2 ;;
    --staging) STAGING="${2:-}"; shift 2 ;;
    --out-dir) OUT_DIR="${2:-}"; shift 2 ;;
    --project-id) PROJECT_ID="${2:-}"; shift 2 ;;
    --project-json) PROJECT_JSON="${2:-}"; shift 2 ;;
    --project-name) PROJECT_NAME="${2:-}"; shift 2 ;;
    --profile) PROFILE="${2:-}"; shift 2 ;;
    --token-file) TOKEN_FILE="${2:-}"; shift 2 ;;
    --aspect|--ratio) ASPECT="${2:-}"; shift 2 ;;
    --resolution) RESOLUTION="${2:-}"; shift 2 ;;
    --intent) INTENT="${2:-}"; shift 2 ;;
    --out-image) OUT_IMAGE="${2:-}"; shift 2 ;;
    --wasm) WASM="${2:-}"; shift 2 ;;
    --margin) MARGIN="${2:-}"; shift 2 ;;
    --reuse-urls) REUSE_URLS="${2:-}"; shift 2 ;;
    --dry-run) DRY=1; shift ;;
    --no-dry-run) DRY=0; shift ;;
    --allow-create-once) ALLOW_CREATE=1; shift ;;
    --skip-ensure) SKIP_ENSURE=1; shift ;;
    --skip-token) SKIP_TOKEN=1; shift ;;
    --skip-pricing) SKIP_PRICING=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown $1" >&2; usage; exit 2 ;;
  esac
done

if [ -z "$PROMPT" ] && [ -z "$PROMPT_FILE" ]; then usage; exit 2; fi
if [ "$ALLOW_CREATE" -eq 1 ] && [ "$DRY" -eq 1 ]; then
  echo "REFUSE: --allow-create-once requires --no-dry-run" >&2
  exit 6
fi
if [ "$ALLOW_CREATE" -eq 1 ] && [ -z "$INTENT" ]; then
  echo "REFUSE: --allow-create-once requires --intent" >&2
  exit 6
fi

STAGING="${STAGING:-/workspace/lovart-upload-staging/seedream-pure-$(date +%Y%m%d-%H%M%S)}"
OUT_DIR="${OUT_DIR:-$STAGING/out}"
mkdir -p "$STAGING" "$OUT_DIR"
if [ -n "$PROMPT" ] && [ -z "$PROMPT_FILE" ]; then
  PROMPT_FILE="$STAGING/prompt.txt"
  printf '%s' "$PROMPT" > "$PROMPT_FILE"
fi
PROJECT_JSON="${PROJECT_JSON:-$STAGING/project.json}"
TOKEN_FILE="${TOKEN_FILE:-$STAGING/usertoken.txt}"
INTENT="${INTENT:-seedream-$(date +%Y%m%d-%H%M%S)}"

echo "[seedream-pure] dry=$DRY allow_create=$ALLOW_CREATE staging=$STAGING aspect=$ASPECT res=$RESOLUTION" >&2

if [ "$SKIP_ENSURE" -eq 0 ]; then
  if [ -x /home/box/bin/lovart-anti-cookie-ensure.sh ]; then
    /home/box/bin/lovart-anti-cookie-ensure.sh || true
  elif [ -x "$BIN/lovart-anti-cookie-ensure.sh" ]; then
    "$BIN/lovart-anti-cookie-ensure.sh" || true
  fi
fi

if [ "$SKIP_TOKEN" -eq 0 ]; then
  if [ ! -s "$TOKEN_FILE" ]; then
    if [ -z "$PROFILE" ]; then
      echo "need --profile N or existing --token-file" >&2
      exit 2
    fi
    node "$BIN/lovart-wan-extract-token.cjs" --profile "$PROFILE" --cdp http://127.0.0.1:9224 --out "$TOKEN_FILE"
  fi
fi

PREP_ARGS=(
  "$BIN/lovart-seedream-prep.cjs"
  --token-file "$TOKEN_FILE"
  --wasm "$WASM"
  --project-json "$PROJECT_JSON"
  --project-name "$PROJECT_NAME"
  --prompt-file "$PROMPT_FILE"
  --aspect "$ASPECT"
  --resolution "$RESOLUTION"
  --out-dir "$OUT_DIR"
  --margin "$MARGIN"
)
[ -n "$PROJECT_ID" ] && PREP_ARGS+=(--project-id "$PROJECT_ID")
[ -n "$IMAGES" ] && PREP_ARGS+=(--images "$IMAGES")
[ -n "$REUSE_URLS" ] && PREP_ARGS+=(--reuse-urls "$REUSE_URLS")
if [ "$DRY" -eq 1 ] && [ "$SKIP_PRICING" -eq 1 ]; then
  PREP_ARGS+=(--skip-pricing --dry-run-placeholders)
elif [ "$DRY" -eq 1 ] && [ -z "$IMAGES" ]; then
  : # still run real pricing when token present
fi
if [ "$SKIP_PRICING" -eq 1 ]; then PREP_ARGS+=(--skip-pricing); fi

echo "[seedream-pure] prep…" >&2
PREP_JSON=$(node "${PREP_ARGS[@]}")
echo "$PREP_JSON" | tee "$OUT_DIR/prep-result.json"
BODY=$(echo "$PREP_JSON" | node -e 'let s="";process.stdin.on("data",d=>s+=d);process.stdin.on("end",()=>{const j=JSON.parse(s);console.log(j.body_path||"")})')
PID=$(echo "$PREP_JSON" | node -e 'let s="";process.stdin.on("data",d=>s+=d);process.stdin.on("end",()=>{const j=JSON.parse(s);console.log(j.project_id||"")})')
BAL=$(echo "$PREP_JSON" | node -e 'let s="";process.stdin.on("data",d=>s+=d);process.stdin.on("end",()=>{const j=JSON.parse(s);console.log(j.balanceBefore??"")})')
PRICE=$(echo "$PREP_JSON" | node -e 'let s="";process.stdin.on("data",d=>s+=d);process.stdin.on("end",()=>{const j=JSON.parse(s);console.log(j.price??"")})')

if [ "$DRY" -eq 1 ] || [ "$ALLOW_CREATE" -eq 0 ]; then
  echo "[seedream-pure] DRY stop — body=$BODY GATE=$OUT_DIR/GATE.json (no create)" >&2
  exit 0
fi

CREATE_OUT="$OUT_DIR/create-result.json"
echo "[seedream-pure] create-once intent=$INTENT…" >&2
SUBMIT_ARGS=(
  "$BIN/lovart-seedream-submit-once.cjs"
  --token-file "$TOKEN_FILE"
  --wasm "$WASM"
  --project "$PID"
  --intent "$INTENT"
  --body "$BODY"
  --out "$CREATE_OUT"
)
[ -n "$BAL" ] && SUBMIT_ARGS+=(--balance-before "$BAL")
[ -n "$PRICE" ] && SUBMIT_ARGS+=(--max-price "$PRICE")
node "${SUBMIT_ARGS[@]}"
TASK=$(node -e 'const j=require(process.argv[1]); const id=(j.data&&j.data.generator_task_id)||j.generator_task_id||""; if(!id){console.error("no generator_task_id", JSON.stringify(j).slice(0,300)); process.exit(5);} console.log(id);' "$CREATE_OUT")
echo "[seedream-pure] task=$TASK" >&2

OUT_IMAGE="${OUT_IMAGE:-$OUT_DIR/seedream-out.png}"
node "$BIN/lovart-seedream-poll-download.cjs" \
  --task "$TASK" \
  --out "$OUT_IMAGE" \
  --token-file "$TOKEN_FILE" \
  --wasm "$WASM" \
  --result "$OUT_DIR/download.json" \
  --final-json "$OUT_DIR/task-final.json"

echo "[seedream-pure] DONE image=$OUT_IMAGE" >&2
