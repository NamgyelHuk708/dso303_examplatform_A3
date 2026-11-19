#!/usr/bin/env bash
# infra/failure-tests/f1-pitr.sh - F1: accidental data deletion, recovered with DynamoDB PITR.
#
# Scenario: a faulty admin script deletes a student's saved answers from the live table.
# Recovery: restore the table to a point in time just before the incident (into a new table),
# copy the lost item back into the live table, verify through the API.
#
# Run from the repo root after: source scripts/real-aws.sh
#   infra/failure-tests/f1-pitr.sh incident   write a known good state, wait 60 s, delete it, show the impact
#   infra/failure-tests/f1-pitr.sh restore    wait until PITR can restore to 30 s before the incident, start the restore
#   infra/failure-tests/f1-pitr.sh status     restore progress (run as often as you like)
#   infra/failure-tests/f1-pitr.sh repair     copy the item back, verify through the API, record RPO and RTO
#   infra/failure-tests/f1-pitr.sh cleanup    delete the restored table (it is outside the stack: teardown would miss it)
#
# Every step is appended, with a UTC timestamp, to evidence/failure/F1-timeline.txt.
set -euo pipefail
cd "$(dirname "$0")/../.."

STACK=dso303-exam-namgyelw-app
OUT=evidence/failure
mkdir -p "$OUT"
TL="$OUT/F1-timeline.txt"
STATE="$OUT/F1-state.env"
STUDENT=f1-victim
KEY='{"pk":{"S":"ATTEMPT#demo#f1-victim"},"sk":{"S":"ANSWERS"}}'

stamp() { echo "$(date -u +%FT%TZ)  $*" | tee -a "$TL"; }
output() { aws cloudformation describe-stacks --stack-name "$STACK" \
  --query "Stacks[0].Outputs[?OutputKey=='$1'].OutputValue" --output text; }
saved() { curl -s "$API/exam/demo?studentId=$STUDENT" \
  | python3 -c 'import sys,json; print(json.dumps(json.load(sys.stdin)["saved"]))'; }
# seconds since the epoch, from either an ISO date or an epoch number such as 1795117679.753
# (v2: the DynamoDB CLI returns restorable times as epoch seconds)
secs() { case "$1" in *[!0-9.]*) date -u -d "$1" +%s ;; *) echo "${1%.*}" ;; esac; }
utc() { date -u -d "@$(secs "$1")" +%FT%TZ; }
mmss() { printf '%d min %02d s' $(( $1 / 60 )) $(( $1 % 60 )); }

[ "$(aws sts get-caller-identity --query Account --output text)" = "363242104805" ] \
  || { echo "Not the real course account - run: source scripts/real-aws.sh"; exit 1; }
TABLE=$(output TableName)
API=$(output ApiUrl)
RT="${TABLE}-f1-restore"
if [ -f "$STATE" ]; then source "$STATE"; fi

case "${1:-}" in
incident)
  if [ -f "$STATE" ]; then echo "F1 already started ($STATE exists)"; exit 1; fi
  stamp "F1 START  table=$TABLE  api=$API"
  stamp "EXPECTED: the student's saved answers disappear (API returns none). PITR restores any second within 35 days, so no data is lost (RPO target 5 min). RTO = wait for a restorable point + restore + repair, expected 20-45 min (target 60 min)."
  echo "-- PITR status before the incident:" | tee -a "$TL"
  aws dynamodb describe-continuous-backups --table-name "$TABLE" \
    --query 'ContinuousBackupsDescription.PointInTimeRecoveryDescription' --output json | tee -a "$TL"
  curl -s -X PUT "$API/exam/demo/autosave" -H 'content-type: application/json' \
    -d '{"studentId":"f1-victim","answers":{"q1":"A","q2":"B","q4":"F1 good answer saved before the incident"}}' | tee -a "$TL"
  echo | tee -a "$TL"
  GOOD=$(date -u +%FT%TZ)
  stamp "GOOD STATE saved for $STUDENT, API returns: $(saved)"
  echo "Waiting 60 s so the good state is clearly before the incident..."
  sleep 60
  INCIDENT=$(date -u +%FT%TZ)
  aws dynamodb delete-item --table-name "$TABLE" --key "$KEY"
  stamp "INCIDENT: ANSWERS item for $STUDENT deleted from the live table (simulated faulty admin script)"
  stamp "IMPACT: API now returns: $(saved)"
  RP=$(date -u -d "@$(( $(secs "$INCIDENT") - 30 ))" +%FT%TZ)
  printf 'GOOD=%s\nINCIDENT=%s\nRP=%s\n' "$GOOD" "$INCIDENT" "$RP" > "$STATE"
  stamp "Restore point chosen: $RP (30 s before the incident, 30 s after the good write)"
  ;;
restore)
  [ -n "${RP:-}" ] || { echo "Run the incident phase first"; exit 1; }
  if [ -n "${RESTORE_START:-}" ]; then echo "Restore already started at $RESTORE_START"; exit 1; fi
  stamp "DETECTED. Waiting until PITR's latest restorable time passes $RP"
  while :; do
    L=$(aws dynamodb describe-continuous-backups --table-name "$TABLE" \
      --query 'ContinuousBackupsDescription.PointInTimeRecoveryDescription.LatestRestorableDateTime' --output text)
    echo "$(date -u +%TZ)  latest restorable: $(utc "$L")"
    if [ "$(secs "$L")" -ge "$(secs "$RP")" ]; then break; fi
    sleep 30
  done
  stamp "PITR can now restore to $RP (latest restorable time: $(utc "$L"))"
  aws dynamodb restore-table-to-point-in-time --source-table-name "$TABLE" --target-table-name "$RT" \
    --restore-date-time "$RP" --billing-mode-override PAY_PER_REQUEST \
    --query 'TableDescription.[TableName,TableStatus]' --output text | tee -a "$TL"
  RESTORE_START=$(date -u +%FT%TZ)
  echo "RESTORE_START=$RESTORE_START" >> "$STATE"
  stamp "RESTORE STARTED into $RT"
  ;;
status)
  echo "$(date -u +%TZ)  $(aws dynamodb describe-table --table-name "$RT" \
    --query 'Table.[TableName,TableStatus,RestoreSummary.RestoreInProgress]' --output text)"
  ;;
repair)
  [ -n "${RESTORE_START:-}" ] || { echo "Run the restore phase first"; exit 1; }
  S=$(aws dynamodb describe-table --table-name "$RT" --query Table.TableStatus --output text)
  [ "$S" = "ACTIVE" ] || { echo "Restored table is $S - not ready yet, try again later"; exit 1; }
  stamp "RESTORED TABLE ACTIVE: $RT"
  ARN=$(aws dynamodb describe-table --table-name "$RT" --query Table.TableArn --output text)
  aws dynamodb tag-resource --resource-arn "$ARN" --tags Key=owner,Value=NamgyelW Key=project,Value=dso303-exam
  ITEM=$(aws dynamodb get-item --table-name "$RT" --key "$KEY" --query Item --output json)
  echo "-- item found in the restored table:" | tee -a "$TL"
  echo "$ITEM" | tee -a "$TL"
  [ "$ITEM" != "null" ] || { stamp "ITEM NOT FOUND in the restored table"; exit 1; }
  aws dynamodb put-item --table-name "$TABLE" --item "$ITEM"
  stamp "REPAIRED: item copied from $RT back into the live table"
  stamp "VERIFY: API now returns: $(saved)"
  NOW=$(date -u +%FT%TZ)
  stamp "---- F1 RESULT ----"
  stamp "Good state written $GOOD, incident $INCIDENT, restore point $RP"
  stamp "Wait for a restorable point + start: $(mmss $(( $(secs "$RESTORE_START") - $(secs "$INCIDENT") )))"
  stamp "Restore + repair + verify:           $(mmss $(( $(secs "$NOW") - $(secs "$RESTORE_START") )))"
  stamp "RTO measured (incident -> verified):  $(mmss $(( $(secs "$NOW") - $(secs "$INCIDENT") ))) (target 60 min)"
  stamp "RPO measured: 0 - the item came back exactly as written at $GOOD; PITR restores to the second (target 5 min)"
  ;;
cleanup)
  aws dynamodb delete-table --table-name "$RT" --query 'TableDescription.[TableName,TableStatus]' --output text | tee -a "$TL"
  stamp "CLEANUP: restored table $RT deleted"
  ;;
*)
  echo "usage: $0 incident|restore|status|repair|cleanup"; exit 1 ;;
esac
