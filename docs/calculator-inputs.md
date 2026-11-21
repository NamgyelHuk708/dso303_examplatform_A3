# AWS Pricing Calculator inputs (Assignment 3)

Region for every service: **Asia Pacific (Singapore) ap-southeast-1**. Prices are taken from the AWS Pricing Calculator; record the date you checked them.
Turn **off** "Include Free Tier" wherever the calculator offers it, then note the free tiers as a separate saving in the report. That keeps the estimate honest for an account that has used up its free tier.

## Three estimates to build

| Estimate name | Design | Load | Purpose |
|---|---|---|---|
| `A3 optimised - normal month` | Revised design (no VPC) | Normal | Task 3 profile 1 |
| `A3 optimised - exam month` | Revised design (no VPC) | Exam | Task 3 profile 2 |
| `A3 baseline (A2 design) - exam month` | A2 design: VPC, 2 NAT, interface endpoints, PC 24/7, Glacier Flexible, S3-direct downloads, Logs Standard | Exam | Before/after for the optimisations: each saving = baseline line − optimised line |

## Workload model (state these assumptions in the report)

| Driver | Normal month | Exam month | Basis |
|---|---|---|---|
| Concurrent users (campus day) | 400 avg × 10 h × 30 days | same, plus exams | Brief: 300–500 |
| API requests from normal use | 400 × 2 req/min × 600 min × 30 = **14.4 M** | 14.4 M | Autosave-dominated rate (1 per 30 s), conservative |
| Exam traffic | — | 8,000 students × 3 exams × 2 h × 120 autosaves/h ≈ **5.8 M** | Autosave every 30 s |
| **Total API requests** | **14.4 M** | **20.2 M** | |
| Lambda duration per request | 15 ms, 256 MB, Arm | 15 ms | **Measured in L4**: avg 15.06 ms |
| DynamoDB writes per request | 2 WRU | 2 WRU | Measured 1.0 for the small demo answers; ×2 for real 1–2 KB short answers |
| DynamoDB reads per request | 0.04 RRU | 0.04 RRU | **Measured in L4** (cache fix) |
| Logs per request | 452 B | 452 B | **Measured in L4** |
| Response size | ~0.3 KB | ~0.3 KB | Measured in L4 (k6 22 MB / 70,284) |
| Assignment uploads | 8,000 × 2 × 15 MB = **240 GB**, 16,000 files | same | Assumption: 2 per student, 15 MB average (50 MB maximum) |
| Tutor downloads | 240 GB | 240 GB | Each file opened once |
| Emails (SES) | 16,000 receipts | 16,000 + 24,000 results = 40,000 | |
| Exam windows (provisioned concurrency) | 0 h | 15 days × 8 h = **120 h** | |
| Peak concurrency needed | — | about 25–30 at 110 req/s | L3: 99 at 400 req/s; L4: 51 at ~350 req/s |
| Cognito MAU | 8,400 | 8,400 | All students and staff active each month |

S3 storage is priced at the **year-5 steady state** (the 5-year retention is full), the worst case for the budget:
Standard = last 30 days = 240 GB; Standard-IA = days 30–180 = 1,200 GB; archive = 2.88 TB/yr × 5 − 1.44 TB ≈ **13,000 GB**.

## Inputs per service: optimised design

| Service | Calculator field | Normal | Exam |
|---|---|---|---|
| **AWS Lambda** (API + workers) | Architecture | Arm | Arm |
| | Number of requests | 14.5 million | 20.3 million |
| | Duration of each request (ms) | 15 | 15 |
| | Memory (MB) | 256 | 256 |
| | Ephemeral storage (MB) | 512 | 512 |
| **Lambda provisioned concurrency** (same Lambda entry, PC section) | Concurrency | 0 | 50 |
| | Time PC is enabled | 0 h | 120 h |
| | Requests served by PC | 0 | 5.8 million, 15 ms |
| **API Gateway** HTTP API | Requests per month | 14.4 million | 20.2 million |
| | Average request size (KB) | 1 | 1 |
| **DynamoDB** on-demand, Standard table class | Data storage (GB) | 5 | 5 |
| | Average item size (KB) | 2 | 2 |
| | Write request units | 28.8 million | 40.4 million |
| | Read request units | 0.6 million | 0.8 million |
| | Point-in-time recovery | on, 5 GB | on, 5 GB |
| | Backup storage (AWS Backup / on-demand backups) | 60 GB | 60 GB |
| **S3** (submissions) | S3 Standard storage (GB) | 240 | 240 |
| | PUT/POST requests | 16,000 | 16,000 |
| | GET requests | 16,000 | 16,000 |
| | S3 Standard-IA storage (GB) | 1,200 | 1,200 |
| | **S3 Glacier Deep Archive** storage (GB) | 13,000 | 13,000 |
| | Lifecycle transition requests (IA + Deep Archive) | 32,000 | 32,000 |
| **S3** (frontend) | Standard storage | 0.01 GB | 0.01 GB |
| **CloudFront** | Data transfer out to internet, **India** | 260 GB (240 downloads + frontend) | 260 GB |
| | HTTPS requests | 1 million | 1.5 million |
| **AWS WAF** | Web ACLs | 1 | 1 |
| | Rules (2 managed rule groups + 1 rate-based) | 3 | 3 |
| | Requests | 15 million | 21 million |
| **Amazon Cognito** (Essentials) | MAUs signing in via SAML/OIDC federation | 8,400 | 8,400 |
| **Route 53** | Hosted zones | 1 | 1 |
| | Standard queries | 1 million | 1 million |
| | Health checks (AWS endpoint) | 1 | 1 |
| **SQS** | Standard requests | 2 million | 2 million |
| **SNS** | Email notifications | 16,000 | 16,000 |
| **SES** | Emails sent from AWS compute | 16,000 | 40,000 |
| **EventBridge Scheduler** | Invocations | 100 | 1,000 |
| **AWS KMS** | Customer-managed keys | 3 | 3 |
| | Symmetric requests | 500,000 | 700,000 |
| **Secrets Manager** | Secrets / API calls | 2 / 50,000 | 2 / 50,000 |
| **CloudWatch** | Logs ingested, **Infrequent Access** class (GB) (O5) | 6.5 | 9.1 |
| | Logs stored (GB, 90-day retention) | 20 | 25 |
| | Alarms (standard) | 10 | 10 |
| | Dashboards | 1 | 1 |
| **AWS X-Ray** | Traces recorded (5% sampling) | 0.7 million | 1 million |
| | Traces retrieved/scanned | 0.1 million | 0.1 million |
| **CloudTrail** | Data events (submissions bucket) | 0.1 million | 0.1 million |
| **GuardDuty** | Malware Protection for S3: GB scanned / objects | 240 / 16,000 | 240 / 16,000 |
| | CloudTrail management events analysed | 0.5 million | 0.5 million |
| **Data transfer** (not via CloudFront) | Out to internet from Singapore (API responses) | 5 GB | 7 GB |

If a field name differs in the calculator, use the closest one and add a one-line note in the estimate's description.

## Extra lines for the baseline estimate (A2 design, exam month)

Start from the optimised exam-month inputs and change only these:

| Optimisation (savings measured against this baseline) | Baseline input | Optimised input |
|---|---|---|
| **O1** Lambda outside a VPC | **VPC**: 2 NAT gateways × 730 h, NAT data processed 30 GB; **interface endpoints**: 5 services × 2 AZ = 10 ENIs × 730 h, 50 GB processed | none |
| **O2** Provisioned concurrency only in exam windows | PC 50 for **720 h** | PC 50 for 120 h |
| **O3** Archive tier | 13,000 GB in **Glacier Flexible Retrieval** | 13,000 GB in Glacier Deep Archive |
| **O4** Tutor downloads through CloudFront | 240 GB **S3 data transfer out** to internet, CloudFront 20 GB | CloudFront 260 GB, S3 data transfer out 0 |
| **O5** CloudWatch Logs Infrequent Access class | 9.1 GB **Standard** ingestion | 9.1 GB Infrequent Access ingestion (API log group) |

## Save and export (evidence)

For each of the three estimates:
1. Name it exactly as in the first table and give it a description.
2. **Save and share**, then copy the public link into `README.md`.
3. **Export**: CSV and PDF. Save them as `evidence/calculator/<estimate-name>.csv` and `.pdf`.
4. Take one screenshot of the estimate summary page, showing the monthly total and the region.
5. Write the date you checked the prices in the README, e.g. "Prices checked 22 Nov 2026".

Rough sanity check before you export: normal month a few hundred USD, exam month somewhat higher, baseline exam month about $150–250 above the optimised one. If a line is thousands of dollars, a unit is wrong (GB vs TB, or millions vs units).
