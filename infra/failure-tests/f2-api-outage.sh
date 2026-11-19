#!/usr/bin/env bash
# infra/failure-tests/f2-api-outage.sh - F2: API compute outage (the exam API's Lambda is throttled to zero).
#
# Scenario: the API's compute layer fails completely. Setting the function's reserved concurrency
# to 0 makes Lambda reject every invocation, so every API call fails, exactly like a compute outage.
# A background probe calls autosave every 5 s (as student f2-probe) to time the outage to +/- 5 s,
# while a real student works in the browser.
#
# Run from the repo root after: source scripts/real-aws.sh
#   infra/failure-tests/f2-api-outage.sh            (BEFORE=60 s, OUTAGE=120 s, AFTER=60 s)
#
# Safety: if the script stops for any reason during the outage, the EXIT trap removes the
# zero setting, so the API is never left switched off.
#
# Writes evidence/failure/F2-timeline.txt (events + summary) and evidence/failure/F2-probe.csv.
set -euo pipefail
cd "$(dirname "$0")/../.."

STACK=dso303-exam-namgyelw-app
OUT=evidence/failure
mkdir -p "$OUT"
TL="$OUT/F2-timeline.txt"
PROBE="$OUT/F2-probe.csv"
BEFORE="${BEFORE:-60}"
OUTAGE="${OUTAGE:-120}"
AFTER="${AFTER:-60}"

stamp() { echo "$(date -u +%FT%TZ)  $*" | tee -a "$TL"; }
output() { aws cloudformation describe-stacks --stack-name "$STACK" \
  --query "Stacks[0].Outputs[?OutputKey=='$1'].OutputValue" --output text; }

[ "$(aws sts get-caller-identity --query Account --output text)" = "363242104805" ] \
  || { echo "Not the real course account - run: source scripts/real-aws.sh"; exit 1; }
[ -e "$TL" ] && { echo "$TL already exists - F2 has been run; move it away to run again"; exit 1; }

API=$(output ApiUrl)
FN=$(aws cloudformation describe-stack-resource --stack-name "$STACK" --logical-resource-id ApiFunction \
  --query StackResourceDetail.PhysicalResourceId --output text)

PID=""
OUTAGE_ACTIVE=0
cleanup() {
  [ -n "$PID" ] && kill "$PID" 2>/dev/null || true
  if [ "$OUTAGE_ACTIVE" = 1 ]; then
    aws lambda delete-function-concurrency --function-name "$FN" || true
    echo "$(date -u +%FT%TZ)  SAFETY: script stopped during the outage - zero setting removed" | tee -a "$TL"
  fi
}
trap cleanup EXIT

probe_loop() {
  while :; do
    t=$(date -u +%FT%TZ)
    r=$(curl -s -o /dev/null -w '%{http_code},%{time_total}' --max-time 10 -X PUT "$API/exam/demo/autosave" \
      -H 'content-type: application/json' \
      -d "{\"studentId\":\"f2-probe\",\"answers\":{\"q4\":\"probe $t\"}}") || true
    echo "$t,${r:-000,0}" >> "$PROBE"
    sleep 5
  done
}

stamp "F2 START  function=$FN  api=$API"
stamp "EXPECTED: every API call fails (5xx) during the outage. The exam page shows 'Save failed, retrying in 30 s' and keeps the answers in memory; the first autosave after recovery stores them, so nothing is lost while the tab stays open. A refresh during the outage loses unsaved answers (no local backup). Recovery should take seconds once the setting is removed (RTO target 60 min)."
echo "utc,http_status,seconds" > "$PROBE"
probe_loop &
PID=$!
stamp "PROBE started: autosave every 5 s as f2-probe -> $PROBE"
stamp "Waiting $BEFORE s before the outage (the browser page should show 'All changes saved')"
sleep "$BEFORE"

aws lambda put-function-concurrency --function-name "$FN" --reserved-concurrent-executions 0 >/dev/null
OUTAGE_ACTIVE=1
OUTAGE_START=$(date -u +%FT%TZ)
stamp "OUTAGE START: reserved concurrency of the API function set to 0 (every invocation throttled)"
stamp "Browser: type a new answer now; within 30 s the page should show 'Save failed'"
sleep "$OUTAGE"

aws lambda delete-function-concurrency --function-name "$FN"
OUTAGE_ACTIVE=0
RECOVER=$(date -u +%FT%TZ)
stamp "RECOVERY ACTION: zero setting removed (fix applied)"
stamp "Browser: do not refresh; within 30 s the page should show 'All changes saved'"
sleep "$AFTER"

kill "$PID" 2>/dev/null || true
wait "$PID" 2>/dev/null || true
PID=""
stamp "PROBE stopped"

stamp "---- F2 RESULT ----"
python3 - "$PROBE" "$OUTAGE_START" "$RECOVER" <<'PY' | tee -a "$TL"
import csv, sys
from datetime import datetime

def t(s):
    return datetime.strptime(s, "%Y-%m-%dT%H:%M:%SZ")

rows = list(csv.DictReader(open(sys.argv[1])))
outage_start, recover = t(sys.argv[2]), t(sys.argv[3])
bad = [r for r in rows if r["http_status"] != "200"]
codes = sorted({r["http_status"] for r in bad})
print(f"Probes sent: {len(rows)}, failed: {len(bad)}, failure status codes: {', '.join(codes) or 'none'}")
if bad:
    first_bad, last_bad = t(bad[0]["utc"]), t(bad[-1]["utc"])
    ok_after = [r for r in rows if r["http_status"] == "200" and t(r["utc"]) > last_bad]
    print(f"Outage started {outage_start:%H:%M:%S}; first failed probe {first_bad:%H:%M:%S} "
          f"({(first_bad - outage_start).total_seconds():.0f} s later)")
    print(f"Recovery action {recover:%H:%M:%S}; last failed probe {last_bad:%H:%M:%S}")
    if ok_after:
        first_ok = t(ok_after[0]["utc"])
        print(f"First successful probe after recovery: {first_ok:%H:%M:%S} "
              f"({(first_ok - recover).total_seconds():.0f} s after the recovery action)")
        print(f"Outage seen by clients: {(first_ok - first_bad).total_seconds():.0f} s (+/- 5 s probe interval)")
    else:
        print("No successful probe after recovery yet - investigate")
PY
stamp "RPO for a student: answers typed during the outage are kept by the open page and saved on the next autosave after recovery (verify in the browser screenshots)."
