# Revised architecture (Assignment 3, Task 1)

![A3 revised, cost-optimised architecture](a3-architecture.png)

The diagram is generated from code: [`a3_diagram.py`](a3_diagram.py) (`pip install diagrams`, then `python3 architecture/a3_diagram.py architecture/a3-architecture`). Single points of failure are tagged **[SPOF-n]** on the diagram and explained below.

**In one line:** the A2 design, with its VPC removed, pointed at Singapore, and changed wherever the A3 cost estimate or a test found a problem. Every remaining component is either global (edge) or regional and multi-AZ, so nothing in the design lives in one Availability Zone.

## Cloud Architecture Lab

The same design is in [`lab/`](lab/) as importable Cloud Architecture Lab files: both walkthroughs, AZ-A failure for each, and F2. All pass the simulator's validator with 0 findings. Under AZ-A failure, **0 components fail** (A2: 4). See [`lab/README.md`](lab/README.md).

## Request paths (unchanged from A2 except where marked)

1. **Open an exam and autosave** (blue): Route 53 → CloudFront (**Delhi edge**, PriceClass_200) + WAF → `/api/*` → API Gateway (Cognito JWT) → exam Lambda (**exam paper served from its in-memory cache**) → DynamoDB. Autosave every 30 s writes one item per student.
2. **Upload a 40 MB assignment** (green): API returns a presigned POST → the browser uploads **straight to S3** (≤ 50 MB enforced by S3) → `ObjectCreated` → SQS (+ DLQ, **now alarmed**) → notifier Lambda (**max concurrency 2**) → DynamoDB record + SNS email to the tutor. After 30 days the file moves to IA, after 180 days to **Deep Archive**, and it's deleted at 1,825 days.

## Single points of failure

| SPOF | Component | Failure | Status | How |
|---|---|---|---|---|
| **SPOF-1** | University identity provider (SSO) | IdP down: no one can sign in | **Accepted** | Outside AWS; the university runs it highly available. Mitigation: a few Cognito break-glass accounts for admins; a student already signed in keeps a 60-min token, so exams in progress continue. |
| **SPOF-2** | Manual configuration change (drift) | A console edit breaks production, as found in F2 | **Mitigated** | Settings live in `template.yaml`; **`ApiThrottleAlarm` + `Api5xxAlarm`** now alert within a minute; in production, an SCP denies people `lambda:PutFunctionConcurrency`. |
| **SPOF-3** | Lambda concurrency (one shared pool) | Throttling: proven in L1 (24.7% failed at a cap of 10) | **Removed** | Singapore quota 1,000; **API reserved 200**; notifier capped at 2. L3/L4: 0 throttles at 3.6× peak. |
| **SPOF-4** | One hot DynamoDB item (the exam paper all 3,000 students read) | Partition read limit | **Removed** | Paper and answer key cached per Lambda environment: reads 0.04 per request (L4). |
| **SPOF-5** | The single DynamoDB table (logical damage) | Bad write or delete: tested in F1 | **Mitigated** | PITR to the second (F1: RPO 0, RTO 25.5 min); deletion protection; AWS Backup monthly, 5 years. |
| **SPOF-6** | Release pipeline | A bad release breaks autosave: tested in F4 | **Mitigated** | Canary deployment with alarm rollback (design); F4 manual rollback 46 s; deploy freeze in exam windows. |
| **SPOF-7** | Notification path (notifier role) | Emails fail: tested in F3 | **Mitigated** | SQS retries + DLQ (14 days) + **`UploadDLQAlarm`**; redrive runbook. 0 of 4 lost. |
| **SPOF-8** | The single Region (ap-southeast-1) | Region-wide outage | **Accepted** | The brief requires surviving an AZ, not a Region. AWS Backup copies to a second Region and the stack redeploys from code. A Region loss would take hours, outside the 1-hour RTO; that's a documented, accepted risk at this budget. |
| SPOF-9 | The student's browser | Tab closed or refreshed during an outage | **Accepted** | At most 30 s of typing lost (autosave interval, F2); localStorage backup would close the gap. |
| *(A2)* | NAT gateway in each AZ | AZ loss takes that AZ's egress | **Removed** | VPC and NAT removed (change 2) |

## Change log against Assignment 2

| # | Area | Assignment 2 | Assignment 3 | Why (finding) | Evidence |
|---|---|---|---|---|---|
| 1 | Region | Design ap-south-1; demo us-west-2 | **ap-southeast-1** | Required by the brief; the account's Lambda quota there is 1,000 (10 elsewhere) | `evidence/preflight/P3-*` |
| 2 | Network | VPC, private subnets in 2 AZs, **NAT gateway per AZ**, 5 interface endpoints | **No VPC**: Lambda uses AWS's regional endpoints | **Cost O1: −$192.38/month**, the largest line in the A2 design and paid every hour; it also removes per-AZ components (SPOF) | `docs/cost-report.md` §4.1, §5 |
| 3 | Code | Exam paper and answer key read from DynamoDB on every request | **Cached per Lambda environment** (5 min) | **Load test L1 → L2**: Lambda duration 33 → 15 ms; reads 0.04 per request; removes the hot item (SPOF-4) | `loadtest/README.md` |
| 4 | Compute | No concurrency setting | **API `ReservedConcurrentExecutions: 200`** | **L1 bottleneck**: throttles = failures (18,690); L3 peak 99, so 200 = 2× headroom; L4 re-test 0 failures | `evidence/loadtest/L1`, `L3`, `L4` |
| 5 | Async | Notifier unlimited | **SQS trigger `MaximumConcurrency: 2`** | Upload bursts must not take the exam API's concurrency (bottleneck B3) | `template.yaml` |
| 6 | Edge | CloudFront PriceClass_100 | **PriceClass_200** | **Latency T1**: Bhutan was served from **Marseille**; T2: **Delhi**, min round trip 179 → 39 ms | `evidence/latency/T1`, `T2` |
| 7 | Compute | Provisioned concurrency "during exam windows" (unpriced) | **50, only 120 h in exam months**, none otherwise | **Cost O2: −$112.30 per exam month** vs 24/7 | cost report §5 |
| 8 | Storage | Lifecycle Standard → IA 30 d → Glacier Flexible 180 d → delete 1,825 d | Glacier → **Deep Archive** (`template.yaml`) | **Cost O3: −$32.19/month** at year-5 volume; 12 h retrieval is acceptable for records | cost report §4.4 |
| 9 | Logs | Standard log class | API log group **Infrequent Access** (`template.yaml`) | **Cost O5: −$3.22/month**; alarms come from metrics, so log filters aren't needed | cost report §5 |
| 10 | Downloads | Tutors download from S3 (presigned GET) | **Through CloudFront** (signed URL) | **Cost O4**: −$2.64 in the calculator, ~−$31/month with CloudFront's free 1 TB | cost report §5 |
| 11 | Monitoring | Alarms described, not deployed | **`ApiThrottleAlarm`, `Api5xxAlarm`, `UploadDLQAlarm`** in `template.yaml` → SNS | **Failure tests F2 and F3**: both problems were found only by a person looking | `infra/failure-tests/README.md` |
| 12 | Delivery | All-at-once `sam deploy` | **Canary 10% / 5 min with alarm rollback** (design), deploy freeze in exam weeks | **Failure test F4**: a bad release hit 100% of autosaves for 111 s | `infra/failure-tests/README.md` |
| 13 | Recovery | PITR "restores within 1 hour" (untested) | PITR **measured**: RPO 0, RTO 25.5 min; restore rehearsal before each exam season | **Failure test F1**: restore time dominated by table size | `evidence/failure/F1-*` |
| — | Identity | Cognito federated to the university IdP | **Kept** | The largest cost ($125/month) but bought on purpose: one university identity, MFA, automatic de-provisioning (cost report §4.5) | cost report §3 |

Items 3, 4, 5, 6, 8, 9 and 11 are in the code. 3–6 were deployed and tested on 19–21 Nov. 8, 9 and 11 were added after teardown and pass `cfn-lint`, with the matching permission added to `infra/bootstrap.yaml`. Items 7, 10, 12 and 13 are design and operations changes, priced in the calculator.
