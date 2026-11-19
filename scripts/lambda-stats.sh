#!/usr/bin/env bash
# scripts/lambda-stats.sh - CloudWatch figures for one load-test run, read from the CLI.
#
# Usage:  scripts/lambda-stats.sh <RUN_ID>
#   Reads the run's UTC start/end from evidence/loadtest/RUNS.md, pads the window
#   (2 min before, 3 min after, because metrics lag), and prints per-minute values for:
#     Lambda ApiFunction: Invocations, Throttles, Errors (Sum); ConcurrentExecutions (Max);
#                         Duration ms (Average, p50, p99)
#     HTTP API:           Count, 4xx, 5xx (Sum); Latency, IntegrationLatency ms (p99)
#   plus one whole-window line for Lambda Duration.
# Save it with:  scripts/lambda-stats.sh L0 | tee evidence/loadtest/L0-cloudwatch-stats.txt
set -euo pipefail
cd "$(dirname "$0")/.."

RUN="${1:?usage: scripts/lambda-stats.sh <RUN_ID>}"
ROW=$(grep "^| $RUN |" evidence/loadtest/RUNS.md | tail -1) || { echo "run $RUN not in RUNS.md"; exit 1; }
START=$(echo "$ROW" | awk -F'|' '{gsub(/ /,"",$6); print $6}')
END=$(echo "$ROW" | awk -F'|' '{gsub(/ /,"",$7); print $7}')

s=$(date -u -d "$START" +%s); e=$(date -u -d "$END" +%s)
WS=$(date -u -d "@$((s - 120))" +%FT%TZ)
WE=$(date -u -d "@$((e + 180))" +%FT%TZ)
WHOLE=$(( ((e - s) / 60 + 1) * 60 ))

STACK=dso303-exam-namgyelw-app
FN=$(aws cloudformation describe-stack-resource --stack-name "$STACK" --logical-resource-id ApiFunction \
  --query StackResourceDetail.PhysicalResourceId --output text)
API_URL=$(aws cloudformation describe-stacks --stack-name "$STACK" \
  --query "Stacks[0].Outputs[?OutputKey=='ApiUrl'].OutputValue" --output text)
API_ID=$(echo "$API_URL" | sed -E 's#https://([^.]+)\..*#\1#')

lam() {  # metric, statistic
  aws cloudwatch get-metric-statistics --namespace AWS/Lambda --metric-name "$1" \
    --dimensions Name=FunctionName,Value="$FN" --start-time "$WS" --end-time "$WE" \
    --period 60 --statistics "$2" --query "sort_by(Datapoints,&Timestamp)[].[Timestamp,$2]" --output text
}
api() {  # metric, statistic (Sum) or extended statistic (p99)
  if [ "$2" = Sum ]; then
    aws cloudwatch get-metric-statistics --namespace AWS/ApiGateway --metric-name "$1" \
      --dimensions Name=ApiId,Value="$API_ID" --start-time "$WS" --end-time "$WE" \
      --period 60 --statistics Sum --query 'sort_by(Datapoints,&Timestamp)[].[Timestamp,Sum]' --output text
  else
    aws cloudwatch get-metric-statistics --namespace AWS/ApiGateway --metric-name "$1" \
      --dimensions Name=ApiId,Value="$API_ID" --start-time "$WS" --end-time "$WE" \
      --period 60 --extended-statistics "$2" \
      --query "sort_by(Datapoints,&Timestamp)[].[Timestamp,ExtendedStatistics.$2]" --output text
  fi
}

echo "run=$RUN  run window $START .. $END  (graph window $WS .. $WE, UTC, period 60 s)"
echo "function=$FN  api=$API_ID  region=${AWS_REGION:-unset}"
echo "reserved concurrency now: $(aws lambda get-function-concurrency --function-name "$FN" --query ReservedConcurrentExecutions --output text)"
echo
echo "== Lambda Invocations (Sum)";            lam Invocations Sum
echo "== Lambda Throttles (Sum)";              lam Throttles Sum
echo "== Lambda Errors (Sum)";                 lam Errors Sum
echo "== Lambda ConcurrentExecutions (Max)";   lam ConcurrentExecutions Maximum
echo "== Lambda Duration ms (Average, p50, p99 per minute)"
aws cloudwatch get-metric-statistics --namespace AWS/Lambda --metric-name Duration \
  --dimensions Name=FunctionName,Value="$FN" --start-time "$WS" --end-time "$WE" \
  --period 60 --statistics Average --extended-statistics p50 p99 \
  --query 'sort_by(Datapoints,&Timestamp)[].[Timestamp,Average,ExtendedStatistics.p50,ExtendedStatistics.p99]' --output text
echo "== Lambda Duration ms, whole run (Average, p50, p99)"
aws cloudwatch get-metric-statistics --namespace AWS/Lambda --metric-name Duration \
  --dimensions Name=FunctionName,Value="$FN" --start-time "$START" --end-time "$(date -u -d "@$((s + WHOLE))" +%FT%TZ)" \
  --period "$WHOLE" --statistics Average SampleCount --extended-statistics p50 p99 \
  --query 'Datapoints[].[SampleCount,Average,ExtendedStatistics.p50,ExtendedStatistics.p99]' --output text
echo
echo "== API Count (Sum)";                     api Count Sum
echo "== API 4xx (Sum)";                       api 4xx Sum
echo "== API 5xx (Sum)";                       api 5xx Sum
echo "== API Latency ms (p99)";                api Latency p99
echo "== API IntegrationLatency ms (p99)";     api IntegrationLatency p99
