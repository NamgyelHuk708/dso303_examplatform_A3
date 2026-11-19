#!/usr/bin/env bash
# scripts/measure-latency.sh - network latency from this laptop (Bhutan) to AWS, for the region comparison.
#
# Measures, SAMPLES times each (default 20, 1 s apart):
#   - TCP connect time (about one network round trip) and TLS handshake time to the regional
#     DynamoDB endpoint of Singapore, Mumbai and N. Virginia (no deployed resources needed);
#   - one full request to the deployed exam API in Singapore (if the stack exists);
#   - which CloudFront edge serves the frontend (x-amz-cf-pop header) and how fast (if the stack exists).
# Prints median / p90 / min per target.
#
# Usage:  scripts/measure-latency.sh | tee evidence/latency/T1-latency-from-bhutan.txt
set -euo pipefail
cd "$(dirname "$0")/.."

SAMPLES="${SAMPLES:-20}"
OUT=evidence/latency
mkdir -p "$OUT"
CSV="$OUT/T1-latency-samples.csv"
STACK=dso303-exam-namgyelw-app

echo "== latency from this laptop, $(date -u +%FT%TZ) UTC, $SAMPLES samples per target"
echo "== public IP / ISP of this laptop (for context):"
curl -s --max-time 5 https://ipinfo.io/json | python3 -c 'import sys,json; d=json.load(sys.stdin); print(d.get("city"), d.get("country"), d.get("org"))' 2>/dev/null || echo "(not available)"

echo "target,sample,tcp_connect_ms,tls_done_ms,total_ms,http_status" > "$CSV"
measure() {  # name url
  local name="$1" url="$2" i r
  for i in $(seq 1 "$SAMPLES"); do
    r=$(curl -s -o /dev/null --max-time 10 -w '%{time_connect},%{time_appconnect},%{time_total},%{http_code}' "$url") || r="0,0,0,000"
    python3 -c "import sys; c,a,t,h=sys.argv[2].split(','); print(f'{sys.argv[1]},{sys.argv[3]},{float(c)*1000:.1f},{float(a)*1000:.1f},{float(t)*1000:.1f},{h}')" \
      "$name" "$r" "$i" >> "$CSV"
    sleep 1
  done
}

for region in ap-southeast-1 ap-south-1 us-east-1; do
  echo "measuring $region (DynamoDB regional endpoint)..."
  measure "$region" "https://dynamodb.$region.amazonaws.com/"
done

if aws cloudformation describe-stacks --stack-name "$STACK" >/dev/null 2>&1; then
  API=$(aws cloudformation describe-stacks --stack-name "$STACK" --query "Stacks[0].Outputs[?OutputKey=='ApiUrl'].OutputValue" --output text)
  FRONT=$(aws cloudformation describe-stacks --stack-name "$STACK" --query "Stacks[0].Outputs[?OutputKey=='FrontendUrl'].OutputValue" --output text)
  echo "measuring the deployed API in Singapore (full GET /exam/demo)..."
  measure "api-singapore-full-request" "$API/exam/demo?studentId=latency-probe"
  echo "measuring the CloudFront frontend..."
  measure "cloudfront-frontend" "$FRONT/index.html"
  echo "== CloudFront edge serving this laptop (x-amz-cf-pop; the first 3 letters are an airport code):"
  curl -sI "$FRONT/index.html" | grep -iE '^(x-amz-cf-pop|x-cache):' || echo "(headers not found)"
else
  echo "(app stack not deployed - skipping the API and CloudFront measurements)"
fi

echo
echo "== summary (milliseconds; TCP connect is about one round trip; TLS adds about one more)"
python3 - "$CSV" <<'PY'
import csv, sys, statistics
rows = list(csv.DictReader(open(sys.argv[1])))
def pct(v, p):
    v = sorted(v); k = (len(v) - 1) * p; f = int(k); c = min(f + 1, len(v) - 1)
    return v[f] + (v[c] - v[f]) * (k - f)
print(f"{'target':32} {'tcp med':>8} {'tcp p90':>8} {'tcp min':>8} {'tls med':>8} {'total med':>10} {'total p90':>10}")
for name in dict.fromkeys(r["target"] for r in rows):
    rs = [r for r in rows if r["target"] == name and r["http_status"] != "000"]
    if not rs:
        print(f"{name:32} no successful samples"); continue
    tcp = [float(r["tcp_connect_ms"]) for r in rs]
    tls = [float(r["tls_done_ms"]) for r in rs]
    tot = [float(r["total_ms"]) for r in rs]
    print(f"{name:32} {statistics.median(tcp):8.1f} {pct(tcp,.9):8.1f} {min(tcp):8.1f} "
          f"{statistics.median(tls):8.1f} {statistics.median(tot):10.1f} {pct(tot,.9):10.1f}")
PY
echo "Raw samples: $CSV"
