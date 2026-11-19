#!/usr/bin/env bash
# infra/failure-tests/f3-notifier-dlq.sh - F3: the notification path fails; uploads wait in the DLQ, then are redriven.
#
# Scenario: a bad permissions change stops the notifier Lambda from publishing to SNS. An inline IAM
# Deny on sns:Publish is attached to the notifier's role. Three students upload files while it is broken.
# Each notification fails 3 times (90 s visibility timeout) and SQS moves it to the dead-letter queue.
# The script pauses so the DLQ can be screenshotted, then removes the Deny (the fix) and redrives the DLQ.
#
# Run from the repo root after: source scripts/real-aws.sh
#   infra/failure-tests/f3-notifier-dlq.sh
#
# Safety: if the script stops while the Deny is attached, the EXIT trap removes it.
# Writes evidence/failure/F3-timeline.txt.
set -euo pipefail
cd "$(dirname "$0")/../.."

STACK=dso303-exam-namgyelw-app
OUT=evidence/failure
mkdir -p "$OUT"
TL="$OUT/F3-timeline.txt"
POLICY_NAME=f3-deny-sns-publish
STUDENTS="f3-student-1 f3-student-2 f3-student-3"
WORK=$(mktemp -d)

stamp() { echo "$(date -u +%FT%TZ)  $*" | tee -a "$TL"; }
output() { aws cloudformation describe-stacks --stack-name "$STACK" \
  --query "Stacks[0].Outputs[?OutputKey=='$1'].OutputValue" --output text; }
resource() { aws cloudformation describe-stack-resource --stack-name "$STACK" --logical-resource-id "$1" \
  --query StackResourceDetail.PhysicalResourceId --output text; }
count() { aws sqs get-queue-attributes --queue-url "$1" \
  --attribute-names ApproximateNumberOfMessages ApproximateNumberOfMessagesNotVisible \
  --query 'Attributes.[ApproximateNumberOfMessages,ApproximateNumberOfMessagesNotVisible]' --output text; }
mmss() { printf '%d min %02d s' $(( $1 / 60 )) $(( $1 % 60 )); }
secs() { date -u -d "$1" +%s; }

[ "$(aws sts get-caller-identity --query Account --output text)" = "363242104805" ] \
  || { echo "Not the real course account - run: source scripts/real-aws.sh"; exit 1; }
[ -e "$TL" ] && { echo "$TL already exists - F3 has been run; move it away to run again"; exit 1; }

API=$(output ApiUrl)
BUCKET=$(output SubmissionsBucketName)
DLQ_URL=$(output UploadDLQUrl)
LOG_GROUP=$(output NotifierLogGroup)
QUEUE_URL=$(resource UploadQueue)
ROLE=$(resource NotifierFunctionRole)
DLQ_ARN=$(aws sqs get-queue-attributes --queue-url "$DLQ_URL" --attribute-names QueueArn --query Attributes.QueueArn --output text)

FAULT_ACTIVE=0
cleanup() {
  rm -rf "$WORK"
  if [ "$FAULT_ACTIVE" = 1 ]; then
    aws iam delete-role-policy --role-name "$ROLE" --policy-name "$POLICY_NAME" || true
    echo "$(date -u +%FT%TZ)  SAFETY: script stopped while the Deny was attached - Deny removed" | tee -a "$TL"
  fi
}
trap cleanup EXIT

upload() {  # $1 = student id; prints "<key> <http status>"
  local s="$1" f="$WORK/$1.pdf" resp url key code
  printf '%%PDF-1.4\n%% F3 test upload for %s\n' "$s" > "$f"
  resp=$(curl -s -X POST "$API/upload-url" -H 'content-type: application/json' \
    -d "{\"studentId\":\"$s\",\"filename\":\"f3-test.pdf\"}")
  url=$(echo "$resp" | python3 -c 'import sys,json; print(json.load(sys.stdin)["url"])')
  key=$(echo "$resp" | python3 -c 'import sys,json; print(json.load(sys.stdin)["key"])')
  mapfile -t args < <(echo "$resp" | python3 -c '
import sys, json
for k, v in json.load(sys.stdin)["fields"].items():
    print("-F"); print(f"{k}={v}")')
  code=$(curl -s -o /dev/null -w '%{http_code}' "${args[@]}" -F "file=@$f" "$url")
  echo "$key $code"
}

stamp "F3 START  notifier role=$ROLE"
stamp "EXPECTED: uploads still succeed (file in S3, UPLOAD# record in DynamoDB), so students lose nothing (RPO 0). Each email fails 3 times (90 s apart) and the message moves to the DLQ (kept 14 days). After the fix, a DLQ redrive delivers all 3 emails within about a minute. Gap: no alarm watches the DLQ in the demo."
read -r Q_VIS Q_INV <<< "$(count "$QUEUE_URL")"
read -r D_VIS D_INV <<< "$(count "$DLQ_URL")"
stamp "Before: upload queue $Q_VIS visible / $Q_INV in flight; DLQ $D_VIS visible / $D_INV in flight"
[ "$D_VIS" = 0 ] && [ "$D_INV" = 0 ] || { stamp "DLQ is not empty - stop and investigate first"; exit 1; }

aws iam put-role-policy --role-name "$ROLE" --policy-name "$POLICY_NAME" --policy-document \
  '{"Version":"2012-10-17","Statement":[{"Sid":"F3DenySnsPublish","Effect":"Deny","Action":"sns:Publish","Resource":"*"}]}'
FAULT_ACTIVE=1
FAULT_START=$(date -u +%FT%TZ)
stamp "FAULT: inline Deny sns:Publish attached to the notifier role (simulated bad permissions change)"
echo "Waiting 30 s for IAM to propagate the Deny..."
sleep 30

UPLOAD_START=$(date -u +%FT%TZ)
for s in $STUDENTS; do
  stamp "UPLOAD $s: $(upload "$s")   (204 = stored in S3)"
done

stamp "Watching the queues every 20 s until all 3 messages reach the DLQ (expected about 5 min)..."
DEADLINE=$(( $(date -u +%s) + 900 ))
while :; do
  read -r Q_VIS Q_INV <<< "$(count "$QUEUE_URL")"
  read -r D_VIS D_INV <<< "$(count "$DLQ_URL")"
  echo "$(date -u +%TZ)  upload queue: $Q_VIS visible, $Q_INV in flight | DLQ: $D_VIS" | tee -a "$TL"
  if [ "$D_VIS" -ge 3 ]; then break; fi
  if [ "$(date -u +%s)" -gt "$DEADLINE" ]; then stamp "TIMEOUT waiting for the DLQ - investigate"; exit 1; fi
  sleep 20
done
IN_DLQ=$(date -u +%FT%TZ)
stamp "ALL 3 MESSAGES IN THE DLQ ($(mmss $(( $(secs "$IN_DLQ") - $(secs "$UPLOAD_START") ))) after the uploads)"

echo "-- impact check: are the files and the upload records safe?" | tee -a "$TL"
for s in $STUDENTS; do
  n=$(aws s3api list-objects-v2 --bucket "$BUCKET" --prefix "submissions/$s/" --query 'length(Contents)' --output text)
  r=$(aws dynamodb query --table-name "$(output TableName)" --key-condition-expression 'pk = :p' \
    --expression-attribute-values "{\":p\":{\"S\":\"UPLOAD#$s\"}}" --query Count --output text)
  stamp "IMPACT $s: files in S3 = $n, UPLOAD# records in DynamoDB = $r, email = not sent"
done
ERRS=$(aws logs filter-log-events --log-group-name "$LOG_GROUP" --start-time "$(( $(secs "$UPLOAD_START") * 1000 ))" \
  --filter-pattern '"AuthorizationError"' --query 'length(events)' --output json)
stamp "Notifier log: $ERRS log events containing AuthorizationError (SNS publish denied) since the uploads"

echo
echo ">>> Take screenshot F3-01 now: SQS console, the DLQ (...UploadDLQ...) showing 3 messages available."
read -r -p ">>> Press Enter to apply the fix (remove the Deny) and redrive the DLQ... " _

aws iam delete-role-policy --role-name "$ROLE" --policy-name "$POLICY_NAME"
FAULT_ACTIVE=0
FIX=$(date -u +%FT%TZ)
stamp "FIX: Deny removed from the notifier role"
echo "Waiting 30 s for IAM to propagate the fix..."
sleep 30

TASK=$(aws sqs start-message-move-task --source-arn "$DLQ_ARN" --query TaskHandle --output text)
REDRIVE=$(date -u +%FT%TZ)
stamp "REDRIVE started: DLQ -> upload queue (task $TASK)"

DEADLINE=$(( $(date -u +%s) + 300 ))
while :; do
  read -r Q_VIS Q_INV <<< "$(count "$QUEUE_URL")"
  read -r D_VIS D_INV <<< "$(count "$DLQ_URL")"
  N=$(aws logs filter-log-events --log-group-name "$LOG_GROUP" --start-time "$(( $(secs "$REDRIVE") * 1000 ))" \
    --filter-pattern '"notified" "f3-student"' --query 'length(events)' --output json)
  echo "$(date -u +%TZ)  upload queue: $Q_VIS visible, $Q_INV in flight | DLQ: $D_VIS | notified since redrive: $N/3" | tee -a "$TL"
  if [ "$N" -ge 3 ] && [ "$D_VIS" = 0 ]; then break; fi
  if [ "$(date -u +%s)" -gt "$DEADLINE" ]; then stamp "TIMEOUT waiting for the redrive - investigate"; exit 1; fi
  sleep 15
done
DONE=$(date -u +%FT%TZ)
stamp "ALL 3 NOTIFICATIONS SENT after the redrive"
aws logs filter-log-events --log-group-name "$LOG_GROUP" --start-time "$(( $(secs "$REDRIVE") * 1000 ))" \
  --filter-pattern '"notified" "f3-student"' --query 'events[].message' --output text | tee -a "$TL"

stamp "---- F3 RESULT ----"
stamp "Fault $FAULT_START, uploads $UPLOAD_START, all in DLQ $IN_DLQ, fix $FIX, redrive $REDRIVE, all notified $DONE"
stamp "Messages lost: 0 of 3. Files and upload records were safe throughout (RPO 0 for student work)."
stamp "Uploads -> DLQ:             $(mmss $(( $(secs "$IN_DLQ") - $(secs "$UPLOAD_START") ))) (3 attempts x 90 s visibility timeout)"
stamp "Fix -> all emails sent:     $(mmss $(( $(secs "$DONE") - $(secs "$FIX") ))) (includes 30 s IAM propagation wait)"
stamp "Redrive -> all emails sent: $(mmss $(( $(secs "$DONE") - $(secs "$REDRIVE") )))"
stamp "Email delay for students' tutors (upload -> email): $(mmss $(( $(secs "$DONE") - $(secs "$UPLOAD_START") ))) - set by how fast someone notices; no DLQ alarm exists in the demo"
