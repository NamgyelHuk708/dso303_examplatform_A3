#!/usr/bin/env bash
# infra/failure-tests/f4-bad-deploy.sh - F4: a bad release breaks autosave; detect it and roll back.
#
# Scenario: a release with a bug in the autosave code is deployed. Exam loading still works, but
# every autosave fails - a partial outage. The script injects one line into a copy of src/api.py
# (raise RuntimeError at the top of autosave), deploys it with sam deploy, waits until a 5-second
# probe sees autosave failing (detection), leaves it broken 60 s so the errors are visible in
# CloudWatch, then rolls back by redeploying the committed api.py.
#
# Run from the repo root after: source scripts/real-aws.sh
#   infra/failure-tests/f4-bad-deploy.sh
#
# Safety: src/api.py is always restored on exit; if the broken release is live when the script
# stops, the trap redeploys the good code. Refuses to start if src/api.py has uncommitted changes.
# Writes evidence/failure/F4-timeline.txt, F4-probe.csv, F4-deploy-bad.txt, F4-deploy-rollback.txt.
set -euo pipefail
cd "$(dirname "$0")/../.."

STACK=dso303-exam-namgyelw-app
OUT=evidence/failure
mkdir -p "$OUT"
TL="$OUT/F4-timeline.txt"
PROBE="$OUT/F4-probe.csv"
BROKEN_FOR="${BROKEN_FOR:-60}"

stamp() { echo "$(date -u +%FT%TZ)  $*" | tee -a "$TL"; }
output() { aws cloudformation describe-stacks --stack-name "$STACK" \
  --query "Stacks[0].Outputs[?OutputKey=='$1'].OutputValue" --output text; }

[ "$(aws sts get-caller-identity --query Account --output text)" = "363242104805" ] \
  || { echo "Not the real course account - run: source scripts/real-aws.sh"; exit 1; }
[ -e "$TL" ] && { echo "$TL already exists - F4 has been run; move it away to run again"; exit 1; }
git diff --quiet -- src/api.py || { echo "src/api.py has uncommitted changes - commit or stash them first"; exit 1; }

API=$(output ApiUrl)
BACKUP=$(mktemp)
cp src/api.py "$BACKUP"
PID=""
BROKEN_LIVE=0

cleanup() {
  [ -n "$PID" ] && kill "$PID" 2>/dev/null || true
  cp "$BACKUP" src/api.py
  if [ "$BROKEN_LIVE" = 1 ]; then
    echo "$(date -u +%FT%TZ)  SAFETY: script stopped with the broken release live - redeploying the good code" | tee -a "$TL"
    sam deploy --no-confirm-changeset >> "$OUT/F4-deploy-safety.txt" 2>&1 \
      && echo "$(date -u +%FT%TZ)  SAFETY: good code redeployed" | tee -a "$TL" \
      || echo "$(date -u +%FT%TZ)  SAFETY: redeploy FAILED - run 'sam deploy' by hand now" | tee -a "$TL"
  fi
  rm -f "$BACKUP"
}
trap cleanup EXIT

probe_loop() {
  while :; do
    t=$(date -u +%FT%TZ)
    a=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 -X PUT "$API/exam/demo/autosave" \
      -H 'content-type: application/json' -d "{\"studentId\":\"f4-probe\",\"answers\":{\"q4\":\"probe $t\"}}") || true
    g=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$API/exam/demo?studentId=f4-probe") || true
    echo "$t,${a:-000},${g:-000}" >> "$PROBE"
    sleep 5
  done
}
last_autosave() { tail -1 "$PROBE" | cut -d, -f2; }
last_time() { tail -1 "$PROBE" | cut -d, -f1; }

stamp "F4 START  api=$API"
stamp "EXPECTED: after the bad release, autosave returns 500 while exam loading still returns 200 (partial outage). Answers stay in students' open pages and save after the rollback, so no data is lost. RTO = detection + one redeploy, about 2-3 min (target 60 min). Recommended fix: SAM gradual deployment (canary + alarm, automatic rollback)."
echo "utc,autosave_status,get_status" > "$PROBE"
probe_loop &
PID=$!
stamp "PROBE started: autosave + exam load every 5 s as f4-probe -> $PROBE"
sleep 30

python3 - <<'PY'
from pathlib import Path
p = Path("src/api.py")
src = p.read_text()
marker = "def autosave(exam_id, data):\n"
assert src.count(marker) == 1, "autosave() not found exactly once"
p.write_text(src.replace(marker, marker + '    raise RuntimeError("F4 injected bug: autosave broken by a bad release")\n'))
PY
python3 -m py_compile src/api.py
stamp "BAD RELEASE built: one line injected into autosave() (file still compiles, so validation would not catch it)"

DEPLOY_BAD=$(date -u +%FT%TZ)
stamp "BAD RELEASE: sam deploy started"
BROKEN_LIVE=1
sam deploy --no-confirm-changeset > "$OUT/F4-deploy-bad.txt" 2>&1
stamp "BAD RELEASE: sam deploy finished (output in F4-deploy-bad.txt)"
cp "$BACKUP" src/api.py
stamp "Working copy of src/api.py restored to the committed version (the bad code is only live in AWS)"

DEADLINE=$(( $(date -u +%s) + 300 ))
until [ "$(last_autosave)" != "200" ]; do
  if [ "$(date -u +%s)" -gt "$DEADLINE" ]; then stamp "TIMEOUT: autosave never failed - investigate"; exit 1; fi
  sleep 2
done
stamp "DETECTED: probe at $(last_time) saw autosave return $(last_autosave) (in production: a CloudWatch alarm on 5xx)"
stamp "Leaving the bad release live for $BROKEN_FOR s so the errors show in CloudWatch"
sleep "$BROKEN_FOR"

ROLLBACK=$(date -u +%FT%TZ)
stamp "ROLLBACK: redeploying the committed api.py"
sam deploy --no-confirm-changeset > "$OUT/F4-deploy-rollback.txt" 2>&1
BROKEN_LIVE=0
stamp "ROLLBACK: sam deploy finished (output in F4-deploy-rollback.txt)"

DEADLINE=$(( $(date -u +%s) + 300 ))
until [ "$(last_autosave)" = "200" ]; do
  if [ "$(date -u +%s)" -gt "$DEADLINE" ]; then stamp "TIMEOUT: autosave did not recover - investigate"; exit 1; fi
  sleep 2
done
stamp "RECOVERED: probe at $(last_time) saw autosave return 200"
sleep 30
kill "$PID" 2>/dev/null || true
wait "$PID" 2>/dev/null || true
PID=""
stamp "PROBE stopped"
git diff --quiet -- src/api.py && stamp "src/api.py matches the committed version"

stamp "---- F4 RESULT ----"
python3 - "$PROBE" "$DEPLOY_BAD" "$ROLLBACK" <<'PY' | tee -a "$TL"
import csv, sys
from datetime import datetime

def t(s):
    return datetime.strptime(s, "%Y-%m-%dT%H:%M:%SZ")

rows = list(csv.DictReader(open(sys.argv[1])))
deploy_bad, rollback = t(sys.argv[2]), t(sys.argv[3])
bad_a = [r for r in rows if r["autosave_status"] != "200"]
bad_g = [r for r in rows if r["get_status"] != "200"]
print(f"Probes: {len(rows)}. Autosave failed: {len(bad_a)} (codes {', '.join(sorted({r['autosave_status'] for r in bad_a})) or 'none'}). "
      f"Exam load failed: {len(bad_g)}.")
if bad_a:
    first, last = t(bad_a[0]["utc"]), t(bad_a[-1]["utc"])
    ok = [r for r in rows if r["autosave_status"] == "200" and t(r["utc"]) > last]
    print(f"Bad deploy started {deploy_bad:%H:%M:%S}; first failed autosave {first:%H:%M:%S} "
          f"({(first - deploy_bad).total_seconds():.0f} s into the deploy)")
    print(f"Rollback started {rollback:%H:%M:%S}; last failed autosave {last:%H:%M:%S}")
    if ok:
        rec = t(ok[0]["utc"])
        print(f"First good autosave {rec:%H:%M:%S}: rollback took {(rec - rollback).total_seconds():.0f} s")
        print(f"Autosave outage seen by clients: {(rec - first).total_seconds():.0f} s (+/- 5 s); "
              f"detection to recovery: {(rec - first).total_seconds():.0f} s, of which {(rec - rollback).total_seconds():.0f} s was the redeploy")
PY
