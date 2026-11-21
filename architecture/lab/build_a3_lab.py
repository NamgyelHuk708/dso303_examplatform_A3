# Regenerates the Cloud Architecture Lab files:  python3 architecture/lab/build_a3_lab.py architecture/lab
"""Builds the Assignment 3 Cloud Architecture Lab files (format aws-architecture-lab v2)."""
import json, copy, os, sys
OUT = sys.argv[1]
REG = "ap-southeast-1"; ACCT = "123456789012"
TABLE = f"arn:aws:dynamodb:{REG}:{ACCT}:table/exam-platform"
UPQ = f"arn:aws:sqs:{REG}:{ACCT}:exam-platform-uploads"
MKQ = f"arn:aws:sqs:{REG}:{ACCT}:exam-platform-marking"
TOPIC = f"arn:aws:sns:{REG}:{ACCT}:exam-platform-tutor-uploads"
REF = {"referenceOnly": True, "note": "Configuration-level service (no request hop drawn); see docs/cost-report.md and architecture/README.md"}

nodes, edges = [], []
def box(i, x, y, w, h, label, kind="auth", z=-3):
    nodes.append({"id": i, "type": "boundaryNode", "position": {"x": x, "y": y},
                  "data": {"label": label, "boundaryType": kind, "width": w, "height": h},
                  "style": {"width": w, "height": h}, "draggable": True, "selectable": True, "zIndex": z})
def svc(i, x, y, sid, label, cat, az="Multi-AZ", cfg=None, iam=None):
    d = {"serviceId": sid, "label": label, "category": cat, "health": "healthy", "az": az,
         "subnet": "global", "replicas": 1, "multiAz": True}
    if cfg is not None: d["customConfig"] = cfg
    if iam is not None: d["iamRole"] = iam
    nodes.append({"id": i, "type": "serviceNode", "position": {"x": x, "y": y}, "data": d})
def edge(i, s, t, proto, step, label, kind="request", sync=True):
    d = {"protocol": proto, "stepNumber": step, "interactionType": "synchronous" if sync else "asynchronous",
         "isCriticalDependency": kind == "request", "timeoutMs": 3000, "relationship": kind, "label": label}
    if kind == "dependency": d.update({"traversal": "dependency", "dependencyRequired": False})
    edges.append({"id": i, "source": s, "target": t, "sourceHandle": "right", "targetHandle": "left", "type": "custom", "data": d})
def role(rid, stmts):
    return {"id": rid, "trustPolicy": {"id": rid + "-trust", "kind": "trust", "statements": [
        {"sid": "Lambda", "effect": "Allow", "actions": ["sts:AssumeRole"], "resources": [], "principals": ["lambda.amazonaws.com"]}]},
        "identityPolicies": [{"id": rid + "-policy", "kind": "identity", "statements": stmts}]}
TEL = {"sid": "Telemetry", "effect": "Allow", "actions": ["logs:CreateLogStream", "logs:PutLogEvents", "xray:PutTraceSegments", "cloudwatch:PutMetricData"], "resources": ["*"]}

# ---- boundaries ----
box("box-region", 0, 0, 2200, 1400,
    "AWS Region ap-southeast-1 (Singapore) - A3 revised, cost-optimised design - NO VPC: every component is regional multi-AZ or global, nothing lives in one AZ",
    "region", -4)
box("box-edge", 30, 60, 380, 880, "EDGE (global) - Delhi edge serves Bhutan (T2)")
box("box-compute", 450, 60, 820, 400, "API + COMPUTE (serverless, no VPC / NAT / endpoints - O1 saves $192/month)")
box("box-data", 450, 500, 820, 400, "DATA (regional, multi-AZ)")
box("box-async", 450, 940, 820, 420, "ASYNC (uploads, marking, email)")
box("box-ops", 1310, 60, 400, 1300, "OPERATE + RECOVER")
box("box-sec", 1750, 60, 420, 1300, "SECURITY + DELIVERY")

# ---- clients / external ----
svc("n-student-exam", -360, 140, "user", "Student - opens an exam (walkthrough 1)", "Client / Ingress", "Edge / Global")
svc("n-staff", -360, 420, "user", "Tutors and administrators (400)", "Client / Ingress", "Edge / Global", REF)
svc("n-student-upload", -360, 700, "user", "Student - uploads a 40 MB assignment (walkthrough 2)", "Client / Ingress", "Edge / Global")
svc("n-idp", -360, 1000, "on_premises", "University IdP (SAML/OIDC) [SPOF-1 accepted: outside AWS, university-run HA; break-glass Cognito admins]", "Third-Party & External", "Edge / Global", REF)

# ---- edge ----
svc("n-r53", 90, 120, "route53", "Route 53 - exams.<university domain> alias to CloudFront, health check", "Networking & Content Delivery", "Edge / Global")
svc("n-cf", 90, 320, "cloudfront", "CloudFront - PriceClass_200 (A3: was 100, Bhutan hit Marseille; now Delhi, min RTT 179 -> 39 ms)", "Networking & Content Delivery", "Edge / Global",
    {"tls": "TLS 1.2+, redirect-to-https", "priceClass": "200", "tutorDownloads": "signed URLs via CloudFront (O4)"})
svc("n-waf", 90, 520, "waf", "AWS WAF - managed rules + per-IP rate rule (campus NAT IPs higher)", "Security, Identity & Compliance", "Edge / Global")
svc("n-acm", 90, 720, "acm", "ACM certificate (us-east-1, DNS-validated)", "Security, Identity & Compliance", "Edge / Global", REF)

# ---- compute ----
svc("n-apigw", 490, 140, "api_gateway", "API Gateway HTTP API - Cognito JWT authorizer, throttling", "Networking & Content Delivery")
svc("n-api", 760, 140, "lambda",
    "Exam API Lambda (no VPC) - reserved concurrency 200 [SPOF-3 removed: L1 throttles], exam-paper cache [SPOF-4 removed], PC 50 only in exam windows (O2)",
    "Compute", cfg={"timeoutSeconds": 15, "memoryMb": 256, "architecture": "arm64", "reservedConcurrency": 200,
                    "provisionedConcurrency": "50, exam windows only (120 h/exam month)", "cache": "exam paper + answer key, 5 min per environment"},
    iam=role("exam-api-role", [
        {"sid": "AttemptsAndExams", "effect": "Allow", "actions": ["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:UpdateItem", "dynamodb:Query"], "resources": [TABLE]},
        {"sid": "PresignUploads", "effect": "Allow", "actions": ["s3:PutObject"], "resources": [f"arn:aws:s3:::exam-platform-submissions/submissions/*"]},
        {"sid": "QueueMarking", "effect": "Allow", "actions": ["sqs:SendMessage"], "resources": [MKQ]}, TEL]))
svc("n-cognito", 1030, 140, "cognito", "Cognito Essentials - federated to university SSO, groups students/tutors/admins (top cost $125/month)", "Security, Identity & Compliance", cfg=REF)
svc("n-sched", 1030, 320, "eventbridge_scheduler", "EventBridge Scheduler - exam open / close / results release", "Application Integration", cfg=REF)

# ---- data ----
svc("n-s3web", 490, 580, "s3", "S3 frontend bucket - private, CloudFront OAC only", "Storage")
svc("n-ddb", 760, 580, "dynamodb", "DynamoDB exam-platform - on-demand, PITR [SPOF-5 mitigated: F1 RPO 0, RTO 25.5 min], writes stored across AZs", "Database",
    cfg={"resourceArn": TABLE, "capacity": "on-demand", "pitr": "on (35 days)", "replication": "synchronous, multiple AZs", "deletionProtection": "on"})
svc("n-s3sub", 1030, 580, "s3", "S3 submissions - presigned POST <= 50 MB; Standard -> IA 30 d -> DEEP ARCHIVE 180 d (O3) -> delete 1,825 d", "Storage",
    cfg={"resourceArn": "arn:aws:s3:::exam-platform-submissions/submissions/CS101/A1/stu-00417/upload.pdf",
         "lifecycle": "IA@30d, DeepArchive@180d, expire@1825d", "events": "ObjectCreated submissions/ -> SQS"})

# ---- async ----
svc("n-sqs-mark", 490, 1000, "sqs", "SQS marking queue (+ DLQ after 3 receives)", "Application Integration",
    cfg={"resourceArn": MKQ, "visibilityTimeoutSeconds": 90})
svc("n-worker", 760, 1000, "lambda", "Workers Lambda (no VPC) - upload notifier, MCQ marking; SQS max concurrency 2 (B3)", "Compute",
    cfg={"timeoutSeconds": 15, "memoryMb": 256, "architecture": "arm64", "sqsMaximumConcurrency": 2},
    iam=role("worker-role", [
        {"sid": "ConsumeQueues", "effect": "Allow", "actions": ["sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:GetQueueAttributes"], "resources": [UPQ, MKQ]},
        {"sid": "Records", "effect": "Allow", "actions": ["dynamodb:PutItem", "dynamodb:GetItem"], "resources": [TABLE]},
        {"sid": "NotifyTutor", "effect": "Allow", "actions": ["sns:Publish"], "resources": [TOPIC]}, TEL]))
svc("n-sqs-up", 1030, 1000, "sqs", "SQS upload queue (+ DLQ, DLQ alarm) [SPOF-7 mitigated: F3, 0 of 4 lost]", "Application Integration",
    cfg={"resourceArn": UPQ, "visibilityTimeoutSeconds": 90})
svc("n-sns", 760, 1200, "sns", "SNS tutor-uploads topic - email to tutors", "Application Integration", cfg={"resourceArn": TOPIC})
svc("n-ses", 1030, 1200, "ses", "SES - upload receipts and results to students", "Application Integration", cfg=REF)

# ---- operate ----
svc("n-cw", 1350, 120, "cloudwatch", "CloudWatch - IA logs (O5), alarms: Lambda throttles, API 5xx, DLQ > 0 [SPOF-2 drift now alarmed: F2]", "Management & Governance")
svc("n-alarm-sns", 1350, 320, "sns", "SNS on-call alarm topic", "Application Integration")
svc("n-xray", 1350, 520, "xray", "X-Ray - 5% sampling", "Developer Tools", cfg=REF)
svc("n-trail", 1350, 720, "cloudtrail", "CloudTrail - found the F2 console re-throttle", "Management & Governance", cfg=REF)
svc("n-backup", 1350, 920, "backup", "AWS Backup - monthly 5 years, copy to 2nd region [SPOF-8 single region: accepted]", "Storage", cfg=REF)

# ---- security / delivery ----
svc("n-kms", 1800, 120, "kms", "KMS - 3 customer-managed keys, S3 Bucket Keys", "Security, Identity & Compliance", cfg=REF)
svc("n-secrets", 1800, 320, "secrets_manager", "Secrets Manager - IdP client secret, SIS key", "Security, Identity & Compliance", cfg=REF)
svc("n-iam", 1800, 520, "iam", "IAM - one role per function; GitHub OIDC deploy role", "Security, Identity & Compliance")
svc("n-gd", 1800, 720, "guardduty", "GuardDuty + Malware Protection for S3 (every upload)", "Security, Identity & Compliance", cfg=REF)
svc("n-gh", 1800, 920, "github", "GitHub Actions (OIDC) - canary 10% / 5 min + alarm rollback [SPOF-6 mitigated: F4]", "Third-Party & External", "Edge / Global", REF)
svc("n-cfn", 1800, 1120, "cloudformation", "CloudFormation (SAM template) - whole stack from code", "Management & Governance", cfg=REF)

# ---- walkthrough 1: open exam + autosave ----
edge("w1-1", "n-student-exam", "n-r53", "DNS", 1, "DNS")
edge("w1-2", "n-r53", "n-cf", "HTTPS", 2, "alias")
edge("w1-3", "n-cf", "n-waf", "HTTPS", 3, "inspect")
edge("w1-4", "n-waf", "n-apigw", "HTTPS", 4, "/api/* (JWT)")
edge("w1-5", "n-apigw", "n-api", "HTTPS", 5, "invoke")
edge("w1-6", "n-api", "n-ddb", "HTTPS", 6, "autosave: one 2 KB conditional write")
edge("d-web", "n-cf", "n-s3web", "HTTPS", 8, "app files (OAC)", "dependency", False)
edge("d-mark", "n-api", "n-sqs-mark", "HTTPS", 9, "submit: marking job (async)", "dependency", False)
edge("m-1", "n-sqs-mark", "n-worker", "Message", 10, "poll")
edge("d-logs", "n-api", "n-cw", "HTTPS", 11, "logs + metrics", "dependency", False)
edge("d-alarm", "n-cw", "n-alarm-sns", "HTTPS", 12, "alarms", "dependency", False)
# ---- walkthrough 2: 40 MB upload, tutor notified ----
edge("w2-1", "n-student-upload", "n-s3sub", "Object access", 1, "presigned POST, 40 MB, direct to S3")
edge("w2-2", "n-s3sub", "n-sqs-up", "Message", 2, "ObjectCreated")
edge("w2-3", "n-sqs-up", "n-worker", "Message", 3, "poll (max concurrency 2)")
edge("w2-4", "n-worker", "n-sns", "Event", 4, "publish: tutor email")
edge("d-rec", "n-worker", "n-ddb", "HTTPS", 6, "submission record", "dependency", False)
edge("auth-api", "n-api", "n-iam", "HTTPS", 20, "executes as", "authorization", False)
edge("auth-worker", "n-worker", "n-iam", "HTTPS", 20, "executes as", "authorization", False)

legend = [
    "Walkthrough 1 (start: Student - opens an exam): Route 53 > CloudFront (Delhi) > WAF > API Gateway (JWT) > exam Lambda (cached paper) > DynamoDB (one write per autosave)",
    "Walkthrough 2 (start: Student - uploads): presigned POST straight to S3 > ObjectCreated > SQS (+DLQ) > workers Lambda > SNS tutor email; record written to DynamoDB",
    "AZ failure: fail AZ-A - nothing is placed in a single AZ any more (A2's NAT gateways, Lambda ENIs and endpoint ENIs were removed with the VPC), so no component fails",
    "SPOFs: 1 University IdP (accepted) | 2 console drift (alarmed, F2) | 3 Lambda concurrency (removed, L1-L4) | 4 hot exam item (removed, cache) | 5 table damage (PITR, F1) | 6 bad release (canary, F4) | 7 notifier path (DLQ+alarm, F3) | 8 single region (accepted)",
    "Changes vs A2: no VPC/NAT (O1 -$192/mo) | cache + reserved 200 (load test) | PriceClass_200 (latency T1/T2) | PC only in exam windows (O2 -$112) | Deep Archive (O3 -$32) | IA logs (O5) | alarms (F2, F3) | canary (F4)",
]
box("legend", 0, 1440, 2200, 40 + 44 * len(legend), "Legend", "auth", -3)
for k, text in enumerate(legend):
    box(f"leg-{k}", 20, 1470 + 44 * k, 2160, 40, text, "auth", 0)

def state(name, scen, failures):
    return {"format": "aws-architecture-lab", "version": 2, "applicationRelease": None, "savedAt": "2026-11-22T03:00:00.000Z",
            "state": {"draftName": name, "nodes": copy.deepcopy(nodes), "edges": copy.deepcopy(edges), "scenario": scen,
                      "simulationResult": None, "activeFailures": failures, "activeLabReference": None, "activeChallengeId": None,
                      "challengeResult": None, "appMode": "design", "selectedNodeId": None, "selectedEdgeId": None,
                      "activeStepIndex": None, "playbackSpeed": 1, "highlightTaskFlow": False, "showNaclSideColumn": False, "viewport": None}}
def scen(name, method, path, start):
    return {"id": name, "name": name, "method": method, "path": path, "startNodeId": start, "trafficLevel": "normal"}
def fail(fid, target, ftype, reason):
    return {"id": fid, "targetResourceId": target, "failureType": ftype, "severity": "critical", "trigger": "manual",
            "state": "active", "triggeredAtMs": 0, "reason": reason, "affectedDependencies": []}

W1 = ("PUT", "/api/attempts/42/autosave", "n-student-exam")
W2 = ("POST", "/submissions/CS101/A1/upload.pdf", "n-student-upload")
AZ = fail("fail-az-a", "AZ-A", "az_failure", "Loss of Availability Zone AZ-A (ap-southeast-1a)")
files = {
    "a3-walkthrough1.json": ("A3 exam platform - walkthrough 1 - open exam and autosave", scen("A3 - walkthrough 1 - open exam and autosave", *W1), []),
    "a3-walkthrough2.json": ("A3 exam platform - walkthrough 2 - 40 MB upload, tutor notified", scen("A3 - walkthrough 2 - 40 MB upload, tutor notified", *W2), []),
    "a3-az-failure-walkthrough1.json": ("A3 exam platform - AZ-A failure - walkthrough 1", scen("A3 - AZ-A failure - walkthrough 1", *W1), [AZ]),
    "a3-az-failure-walkthrough2.json": ("A3 exam platform - AZ-A failure - walkthrough 2", scen("A3 - AZ-A failure - walkthrough 2", *W2), [AZ]),
    "a3-f2-api-outage.json": ("A3 exam platform - F2 exam API Lambda unavailable", scen("A3 - F2 - exam API unavailable (autosave)", *W1),
        [fail("fail-api", "n-api", "service_unavailable", "F2: exam API Lambda throttled to 0 (reserved concurrency 0)")]),
}
os.makedirs(OUT, exist_ok=True)
for fn, (name, sc, fl) in files.items():
    json.dump(state(name, sc, fl), open(os.path.join(OUT, fn), "w"), indent=2)
print("wrote", len(files), "files,", len(nodes), "nodes,", len(edges), "edges")
