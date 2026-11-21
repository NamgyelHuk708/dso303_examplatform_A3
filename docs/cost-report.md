# Cost and service report (Assignment 3, Task 2)

**Region:** Asia Pacific (Singapore) `ap-southeast-1`. **Prices:** AWS Pricing Calculator, USD, checked **22 Nov 2026**.
**Calculator estimates** (CSV + PDF exports in [`evidence/calculator/`](../evidence/calculator/), links in [`LINKS.txt`](../evidence/calculator/LINKS.txt)):

| Estimate | Monthly | Link |
|---|---|---|
| Optimised design: normal month | **$333.44** | [calculator](https://calculator.aws/#/estimate?id=50f26a31ffed89d45d083b626892e98334ba6427) |
| Optimised design: exam month | **$382.77** | [calculator](https://calculator.aws/#/estimate?id=e13f50492ace1fae3235867b2a1b2a73383ad5cd) |
| Baseline (Assignment 2 design): exam month | **$725.50** | [calculator](https://calculator.aws/#/estimate?id=d2f3b7fdc42d52b755f2d220c8b1040810d20721) |

## 1. Workload model

Every quantity in the calculator comes from the brief or from measurements on the deployed system (load test L4, 21 Nov 2026, [`D11-cost-inputs-measured.txt`](../evidence/deploy/D11-cost-inputs-measured.txt)). The full input sheet is [`docs/calculator-inputs.md`](calculator-inputs.md).

| Driver | Normal month | Exam month | Source |
|---|---|---|---|
| API requests | 14.4 M | 20.2 M (+ 8,000 students × 3 exams × 2 h × 120 autosaves/h) | Brief: 300–500 concurrent users; autosave every 30 s |
| Lambda duration / memory | 15 ms, 256 MB, Arm | same | **Measured**: L4 average 15.06 ms |
| DynamoDB writes per request | 2 WRU | 2 WRU | **Measured** 1.0 WRU with demo answers; doubled for real 1–2 KB short answers |
| DynamoDB reads per request | 0.04 | 0.04 | **Measured** (exam paper cached in Lambda, fix 1) |
| Log volume per request | 452 bytes | 452 bytes | **Measured** (6.5 GB / 9.1 GB a month) |
| Uploads | 16,000 files, 240 GB | same | Assumption: 2 per student, 15 MB average (50 MB maximum) |
| Storage priced at | year 5 (retention full): 240 GB Standard, 1,200 GB IA, 13,000 GB archive | same | Worst case for the budget |
| Provisioned concurrency | none | 50, only during 120 h of exam windows | L3: 99 concurrent at 400 req/s; L4: 51 at about 350 req/s |
| Sign-ins (Cognito MAU) | 8,400 via university SSO | same | All students and staff active every month (worst case) |

## 2. Monthly cost per service

| Service | Normal month | Exam month | What drives it |
|---|---:|---:|---|
| Amazon Cognito (SSO federation) | 125.25 | 125.25 | (8,400 − 50 free) × $0.015 per federated MAU |
| Amazon S3: Standard + Standard-IA + Glacier Deep Archive | 49.99 | 49.99 | 240 GB + 1,200 GB + 13,000 GB at year 5, plus 32,000 lifecycle transitions |
| Amazon GuardDuty (incl. Malware Protection for S3) | 39.87 | 39.87 | 240 GB scanned × $0.135 + 16,000 objects × $0.000323 + $2.30 threat detection |
| DynamoDB: on-demand + PITR + backups | 29.90 | 38.15 | 28.8 M / 40.4 M WRU; $7.98 backups and PITR |
| Amazon CloudFront (India edge) | 29.54 | 30.14 | 260 GB × $0.109 + requests |
| AWS WAF | 19.00 | 22.60 | $5 web ACL + 3 rules + $0.60 per million requests |
| Amazon API Gateway (HTTP API) | 18.00 | 25.25 | $1.25 per million requests |
| AWS Lambda (incl. provisioned concurrency) | 3.62 | 27.45 | Exam month: 50 provisioned for 120 h = $23.83 |
| AWS KMS | 4.50 | 5.10 | 3 keys + 0.5 M / 0.7 M requests |
| AWS X-Ray | 4.14 | 5.79 | 5% sampling |
| Amazon CloudWatch | 3.27 | 4.19 | Logs (Infrequent Access) + 10 alarms |
| Amazon SES | 1.60 | 4.00 | 16,000 / 40,000 emails |
| Amazon Route 53 | 1.90 | 1.90 | Hosted zone, queries, HTTPS health check |
| AWS Secrets Manager | 1.05 | 1.05 | 2 secrets |
| Amazon SQS / SNS | 1.10 | 1.10 | |
| AWS Data Transfer (API responses) | 0.60 | 0.84 | 5 / 7 GB out to the internet |
| AWS CloudTrail | 0.10 | 0.10 | S3 data events |
| Amazon EventBridge Scheduler | 0.00 | 0.00 | Inside the free 14 M invocations |
| **Total** | **$333.44** | **$382.77** | |

### Annual total and cost per student

| | |
|---|---|
| Annual total | 10 × $333.44 + 2 × $382.77 = **$4,099.94** |
| Average per month | **$341.66** (budget $1,000) |
| Share of budget used | **34%** ($7,900 a year of headroom) |
| Cost per student per year | $4,099.94 ÷ 8,000 = **$0.51** |
| Cost per student per exam month | $382.77 ÷ 8,000 = **$0.048** |

### Hidden costs

| Hidden cost | Optimised design | Baseline (A2) | Note |
|---|---:|---:|---|
| Data transfer out | $30.14 CloudFront + $0.84 API | $3.98 + $29.64 | Tutor downloads are the volume; CloudFront's always-free 1 TB and AWS's 100 GB would make this about $0 in practice. The calculator ignores both, so the estimate is conservative. |
| NAT gateway processing + hours | **$0** | $89.68 (2 × 730 h + 60 GB) + $7.30 public IPv4 | Charged every hour even with no students online |
| Interface endpoints | **$0** | $95.40 (10 network interfaces × 730 h) | Same: an hourly floor |
| CloudWatch Logs | $2.28 / $3.19 (Infrequent Access) | $6.37 (Standard) | Measured 452 B per request; grows linearly with traffic |
| KMS requests | $1.50 / $2.10 | same | Kept low by S3 Bucket Keys; without them, every upload and download is a KMS call |
| Backups | $7.98 (60 GB backups + 5 GB PITR) | same | Monthly backups kept 5 years |
| Archive overhead | in the S3 line | | Deep Archive adds ~40 KB of metadata per object: small for 15 MB files, large for many small files |
| Malware scanning | $37.57 | same | About $0.0023 per uploaded file; scales with uploads |

**Free tiers not counted** (they make the real bill lower): CloudFront 1 TB + 10 M requests, 100 GB data transfer, 1 M SNS/SQS requests, 3 CloudWatch dashboards, Lambda 1 M requests and 400,000 GB-s. Together about **$35 a month**.

## 3. The three most expensive components

| # | Component | Normal / exam | Share of normal month | Why it costs this |
|---|---|---|---:|---|
| 1 | **Cognito with university SSO** | $125.25 / $125.25 | 38% | Priced per active user, not per request. Federated sign-ins get only 50 free MAU (direct sign-ins get 10,000), so all 8,400 users are billed at $0.015. The cost is fixed by headcount, whatever the traffic. |
| 2 | **S3 storage for 5-year retention** | $49.99 / $49.99 | 15% | At year 5, 14.4 TB is held. Deep Archive keeps the 13 TB of old files at $27.18; Standard-IA's 1.2 TB is the next biggest part. It grows every year until retention is full, then stays flat. |
| 3 | **GuardDuty Malware Protection for S3** | $39.87 / $39.87 | 12% | Every uploaded file is scanned before a tutor opens it: priced per GB and per object. It scales with uploads, not with exam traffic. |

The exam-driven services (Lambda, API Gateway, DynamoDB, WAF) together cost only **$62.52** in a normal month and **$121.62** in an exam month. The exam peak, which A2 was designed around, is **not** what drives the cost.

## 4. Service choices compared

### 4.1 Private traffic: NAT gateways vs VPC endpoints vs no VPC (optimisation O1)

| | NAT gateway per AZ | Interface + gateway endpoints | **Lambda outside a VPC (chosen)** |
|---|---|---|---|
| Cost / month | $89.68 + $7.30 IPv4 | $95.40 (5 services × 2 AZs) | **$0** |
| Performance | Extra hop; Lambda network setup | Private path, low latency | Direct to regional AWS endpoints; L3/L4: API p99 ≤ 54 ms |
| Resilience | One NAT per AZ needed, or it's an AZ single point of failure | Needs an ENI per AZ | Nothing to fail: AWS runs the endpoints across AZs |
| Effort | Subnets, route tables, security groups | Endpoint policies for each service | None |

Every service the functions call (DynamoDB, S3, SQS, SNS, KMS, Secrets Manager) has a public, TLS-only, IAM-authenticated regional endpoint, and nothing in the system needs a private IP. The VPC was the single biggest cost in the A2 design ($192.38 a month, **56% of the optimised normal month**) and was paid around the clock, even at 3 a.m. It would come back only if the system had to reach an on-premises network (e.g. a VPN to the student information system).

### 4.2 Answers database: DynamoDB on-demand vs RDS Multi-AZ vs Aurora Serverless v2

| | **DynamoDB on-demand (chosen)** | RDS Multi-AZ | Aurora Serverless v2 |
|---|---|---|---|
| Cost | $29.90 / $38.15 incl. backups; $0 when idle | Two instances 24/7 + storage + RDS Proxy for Lambda: a fixed floor | Minimum capacity × 2 AZs 24/7 + storage |
| Performance | Autosave = one 2 KB item write; L4 p99 Lambda 36 ms end to end | Connection limits under 3,000 starts need RDS Proxy | Scales, but in steps of capacity units |
| Resilience | Writes stored in 3 AZs before success; no failover; PITR to the second (F1: RPO 0) | Failover of 60–120 s on AZ loss | Failover ~30 s |
| Effort | No servers, no patching | Patching, parameter groups, proxy | Less than RDS, still VPC-bound |

The workload is key-value (one item per student per exam), and only DynamoDB gives AZ loss with no failover. In this account Aurora was also only available in "express" mode.

### 4.3 Backend: Lambda vs ECS Fargate vs EC2 Auto Scaling

| | **Lambda (chosen)** | ECS Fargate | EC2 Auto Scaling |
|---|---|---|---|
| Cost | $3.62 normal; $27.45 exam incl. provisioned concurrency | At least 2 tasks (one per AZ) 24/7 + load balancer hours: a fixed floor every month | At least 2 instances 24/7 + load balancer; cheapest per request only at sustained high load |
| Peak (3,000 starts in 5 min) | Scales per request in seconds: L3 0 errors at 400 req/s, peak concurrency 99 | Scale-out takes minutes; tasks must be pre-scaled | Slowest: instance boot |
| Resilience | AZ-independent | Tasks in 2 AZs | Instances in 2 AZs |
| Effort | Code only | Images, task definitions | AMIs, patching, scaling policies |

The load is spiky and mostly idle (15 ms of work per request), so paying for idle servers loses. The measured bottleneck was Lambda **concurrency**, not cost (L1: capped at 10, 24.7% failures). It was fixed by quota and reserved concurrency (L3/L4: 0 failures).

### 4.4 5-year retention: S3 Standard vs Intelligent-Tiering vs Glacier (optimisation O3)

| Storage for the 13,000 GB older than 180 days | Monthly cost | Retrieval |
|---|---:|---|
| S3 Standard-IA | ≈ $181 (at the IA rate of $0.0139/GB in the estimate) | Milliseconds |
| S3 Glacier Flexible Retrieval (baseline) | $59.37 | Minutes to hours |
| **S3 Glacier Deep Archive (chosen)** | **$27.18** | Up to 12 h (48 h bulk) |
| S3 Intelligent-Tiering | Similar to IA/archive tiers **plus** a per-object monitoring fee, and the deep archive tiers must be opted into | Varies |

The access pattern is known: files are marked within weeks, then kept only for appeals and audit. Fixed lifecycle rules (Standard → IA at 30 days → Deep Archive at 180 days → delete at 1,825 days) are cheaper than paying Intelligent-Tiering to discover it. The 12-hour retrieval time is acceptable for a records request.

### 4.5 Sign-in: university SSO via Cognito federation vs Cognito user-pool accounts

| | **SSO federation (chosen)** | Cognito user-pool passwords |
|---|---|---|
| Cost / month | $125.25 | **$0** (8,400 < 10,000 free MAU) |
| Security | University password and MFA; leavers lose access the day they leave | A second set of passwords to manage; MFA must be enrolled separately |
| Effort | One SAML/OIDC set-up | Provisioning and de-provisioning 8,400 accounts, password resets |

This is the largest single saving **not** taken. $1,503 a year buys one identity for students, MFA and automatic de-provisioning. Within the budget the trade-off is worth it. If the budget were cut, this is the first lever.

### 4.6 Pricing model: On-Demand vs Savings Plans vs Reserved Instances

The design has **no EC2, RDS or Fargate**, so there is nothing to reserve. A Compute Savings Plan covers Lambda, but Lambda compute is about $3–27 a month, so a commitment would save a few dollars at most and lock in spend. **On-demand, pay-per-use** is the right model.

## 5. Optimisations and their savings

All savings are differences between the baseline and optimised exam-month estimates (calculator CSVs):

| # | Optimisation | Baseline → optimised | Saving per exam month | Saving per year |
|---|---|---|---:|---:|
| O1 | Lambda outside a VPC (no NAT, endpoints or public IPv4) | $192.38 → $0 | **$192.38** | $2,308.56 (every month) |
| O2 | Provisioned concurrency only in exam windows (120 h, not 720 h) | $139.75 → $27.45 | **$112.30** | $224.60 (2 exam months) |
| O3 | Glacier Deep Archive instead of Flexible Retrieval | $59.37 → $27.18 | **$32.19** | $386.28 |
| O5 | CloudWatch Logs Infrequent Access class | $7.41 → $4.19 | **$3.22** | about $34 |
| O4 | Tutor downloads through CloudFront, not S3 directly | $33.62 → $30.98 | **$2.64** (about $31 with CloudFront's free 1 TB) | $32–$370 |
| | **Total** | **$725.50 → $382.77** | **$342.73 (47%)** | **≈ $3,000** |

Without the optimisations, the year would cost about **$7,100** (59% of the budget) instead of $4,100.

## 6. Singapore compared with Mumbai (ap-south-1), including latency from Bhutan

Latency was measured from Bhutan (laptops on Tashicell, Thimphu, and GovTech, Phuentsholing) with 20 samples per target ([`evidence/latency/`](../evidence/latency/)):

| Target | T1 TCP connect, min / median | T2 TCP connect, min / median |
|---|---|---|
| **Singapore** (ap-southeast-1) | 101 / 240 ms | 84 / 155 ms |
| **Mumbai** (ap-south-1) | **70 / 183 ms** | **56 / 114 ms** |
| us-east-1 (reference) | 276 / 402 ms | 322 / 394 ms |
| CloudFront frontend | Marseille edge (PriceClass_100) | **Delhi edge** after PriceClass_200: 39 / 71 ms |

| | Singapore (chosen by the brief) | Mumbai |
|---|---|---|
| Network round trip from Bhutan | ~30 ms slower | ~30 ms faster |
| User impact | Small: the page loads from the Delhi edge in either case. Only API calls go to the region, and autosave runs in the background every 30 s, so 30 ms is not noticeable. | Slightly faster exam start |
| Cost | $333.44 / $382.77 | About $176 a month of the bill doesn't depend on region (Cognito, CloudFront, WAF, Route 53); the rest differs by region by roughly ±10–15%, i.e. ±$20–30 a month. Not decisive either way. |
| Quotas in this account | Lambda concurrency **1,000** (P3) | Lambda concurrency **10** (P3): would need a quota increase before any exam |
| Services | All used services available | All used services available; check GuardDuty Malware Protection for S3 availability before moving |

**Verdict:** Mumbai is about 30 ms closer, but the difference is hidden by the Delhi CloudFront edge and background autosave, and the costs are within a few percent. Singapore meets the targets. Moving to Mumbai would be worth reconsidering only if exam-start latency becomes a complaint.

## 7. Feasibility verdict

| Target | Verdict | Evidence |
|---|---|---|
| **Budget: $1,000/month averaged** | ✅ **Met with 66% headroom**: $341.66 average, $382.77 worst month | Calculator estimates (section 2) |
| **Peak: 3,000 students start one exam in 5 minutes** (~110 req/s with autosave) | ✅ **Met at 3.6× the peak**: L3 and L4 at up to 400 req/s with 0 failures, 0 throttles, peak concurrency 99 / 51, Lambda p99 36 ms, API p99 44–54 ms | `evidence/loadtest/L3-*`, `L4-*` |
| **RPO: 5 minutes** | ✅ **Met**: answers autosaved every 30 s; DynamoDB writes in 3 AZs; F1 restored with **RPO 0**; F2 and F4 lost no answers (kept in the open page) | `evidence/failure/F1`, `F2`, `F4` |
| **RTO: 1 hour** | ✅ **Met for every tested failure**: F1 data loss 25 min 32 s; F2 API outage recovered 4 s after the fix; F3 notifications redriven, 0 of 4 lost; F4 bad release rolled back in 46 s | `evidence/failure/F*-timeline.txt` |
| **Loss of one AZ** | ✅ **By design**: every service is regional and multi-AZ; no VPC, NAT or instances that live in one AZ. Simulated in the Cloud Architecture Lab (A2); it can't be triggered in a real account. | Architecture, A2 lab evidence |
| **Files kept 5 years** | ✅ Lifecycle to Deep Archive, delete at 1,825 days; costed at year-5 volume | S3 line, section 2 |

**Risks behind the verdict:**
- The F1 restore took 21 minutes for a 2.4 MB table. Restore time grows with table size, and the year-5 table (~5 GB) has not been restore-tested.
- The load test came from one laptop in Bhutan, which became the limit at 400 req/s (L4: client p99 7.2 s vs server p99 54 ms).
- The calculator assumes all 8,400 users are active every month; fewer active users only lowers the Cognito line.

**Conclusion:** the design is **feasible**: it meets the budget, the peak, RPO, RTO and AZ loss, at about **$4,100 a year, or $0.51 per student**.
