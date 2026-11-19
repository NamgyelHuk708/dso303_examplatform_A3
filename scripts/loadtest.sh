#!/usr/bin/env bash
# scripts/loadtest.sh - run one k6 load test against the deployed app stack and record it.
#
# Usage:  scripts/loadtest.sh <RUN_ID> probe
#         scripts/loadtest.sh <RUN_ID> step [STEPS]      (STEPS default 25,50,100,150,200 req/s)
#
# Writes to evidence/loadtest/:
#   <RUN_ID>-k6-output.txt     header (API, function, reserved concurrency, UTC start/end) + k6 summary
#   <RUN_ID>-k6-summary.json   full k6 summary data
#   RUNS.md                    one row per run: the UTC window used for every CloudWatch graph
set -euo pipefail
cd "$(dirname "$0")/.."

RUN="${1:?usage: scripts/loadtest.sh <RUN_ID> probe|step [STEPS]}"
PROFILE="${2:?usage: scripts/loadtest.sh <RUN_ID> probe|step [STEPS]}"
STEPS="${3:-25,50,100,150,200}"

[[ "$RUN" =~ ^[A-Za-z0-9-]{1,12}$ ]] || { echo "RUN_ID: letters, digits and hyphens, at most 12"; exit 1; }
[[ "$PROFILE" == probe || "$PROFILE" == step ]] || { echo "PROFILE must be probe or step"; exit 1; }
[ "$(aws sts get-caller-identity --query Account --output text)" = "363242104805" ] \
  || { echo "Not the real course account - run: source scripts/real-aws.sh"; exit 1; }

STACK=dso303-exam-namgyelw-app
API=$(aws cloudformation describe-stacks --stack-name "$STACK" \
  --query "Stacks[0].Outputs[?OutputKey=='ApiUrl'].OutputValue" --output text)
FN=$(aws cloudformation describe-stack-resource --stack-name "$STACK" --logical-resource-id ApiFunction \
  --query StackResourceDetail.PhysicalResourceId --output text)
RC=$(aws lambda get-function-concurrency --function-name "$FN" \
  --query ReservedConcurrentExecutions --output text)

OUT=evidence/loadtest
mkdir -p "$OUT"
LOG="$OUT/$RUN-k6-output.txt"
[ -e "$LOG" ] && { echo "$LOG already exists - use a new RUN_ID"; exit 1; }
[ -f "$OUT/RUNS.md" ] || printf '| Run | Profile | Steps (req/s) | Reserved concurrency | Start (UTC) | End (UTC) |\n|---|---|---|---|---|---|\n' > "$OUT/RUNS.md"

START=$(date -u +%FT%TZ)
{
  echo "run=$RUN profile=$PROFILE steps=$STEPS"
  echo "region=${AWS_REGION:-unset} api=$API"
  echo "function=$FN reserved_concurrency=$RC"
  echo "start_utc=$START"
} | tee "$LOG"

k6 run -e API_URL="$API" -e RUN_ID="$RUN" -e PROFILE="$PROFILE" -e STEPS="$STEPS" \
  -e SUMMARY_JSON="$OUT/$RUN-k6-summary.json" loadtest/exam-load.js 2>&1 | tee -a "$LOG"

END=$(date -u +%FT%TZ)
echo "end_utc=$END" | tee -a "$LOG"
printf '| %s | %s | %s | %s | %s | %s |\n' "$RUN" "$PROFILE" \
  "$([ "$PROFILE" = probe ] && echo 20 || echo "$STEPS")" "$RC" "$START" "$END" >> "$OUT/RUNS.md"
echo "Recorded in $OUT/RUNS.md"
