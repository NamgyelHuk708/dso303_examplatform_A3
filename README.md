# Online exam platform: cost, feasibility and failure analysis (DSO303 Assignment 3)

## Summary

This assignment answers the university's three questions about the Assignment 2 exam platform: **what it costs to run in Asia Pacific (Singapore), whether that's affordable, and where it fails or slows down.**

The A2 stack was redeployed **from code** to `ap-southeast-1`. It was **load-tested** to 3.6× the exam peak, **broken on purpose** in four ways, measured from Bhutan for latency, **priced** in the AWS Pricing Calculator for a normal and an exam month, and then revised. The revised design drops the VPC, caches the exam paper, reserves Lambda concurrency, moves the CDN edge to Delhi, archives to Deep Archive and adds the alarms the failure tests showed were missing. The stack was torn down afterwards.

## Feasibility verdict: **feasible**

| Target | Result | Evidence |
|---|---|---|
| **Budget: USD 1,000/month averaged over the year** | ✅ **$341.66/month average** (normal month $333.44, exam month $382.77): **34% of budget, $4,099.94 a year, $0.51 per student per year** | [`docs/cost-report.md`](docs/cost-report.md) |
| **Peak: 3,000 students start one exam within 5 minutes** (~110 req/s) | ✅ **0 failures and 0 throttles at 400 req/s** (3.6× peak); Lambda p99 36 ms, API p99 ≤ 54 ms | [`loadtest/README.md`](loadtest/README.md) |
| **RPO 5 minutes** | ✅ **RPO 0** in all four failure tests (autosave every 30 s; PITR restores to the second) | [`infra/failure-tests/README.md`](infra/failure-tests/README.md) |
| **RTO 1 hour** | ✅ Worst measured **25 min 32 s** (PITR restore); API outage 4 s after the fix; bad release rolled back in 46 s | same |
| **Survives loss of one AZ** | ✅ By design: every component is regional/multi-AZ; no VPC, NAT or instance lives in one AZ | [`architecture/README.md`](architecture/README.md) |
| **Files kept 5 years** | ✅ Standard → IA (30 d) → Deep Archive (180 d) → delete (1,825 d), priced at year-5 volume | cost report §2 |

**Risks behind the verdict:**
- The PITR restore time grows with table size, and it was tested on a small table.
- The load came from one laptop, which itself became the limit at 400 req/s.
- A Region-wide outage is an accepted risk (SPOF-8).

## Pricing Calculator (prices checked 22 Nov 2026, USD)

| Estimate | Monthly | Link | Exports |
|---|---:|---|---|
| Optimised: **normal month** | $333.44 | [calculator.aws …50f26a31](https://calculator.aws/#/estimate?id=50f26a31ffed89d45d083b626892e98334ba6427) | [CSV](evidence/calculator/A3-optimised-normal-month.csv) · [PDF](evidence/calculator/A3-optimised-normal-month.pdf) |
| Optimised: **exam month** | $382.77 | [calculator.aws …e13f5049](https://calculator.aws/#/estimate?id=e13f50492ace1fae3235867b2a1b2a73383ad5cd) | [CSV](evidence/calculator/A3-optimised-exam-month.csv) · [PDF](evidence/calculator/A3-optimised-exam-month.pdf) |
| **Baseline**: A2 design, exam month | $725.50 | [calculator.aws …d2f3b7fd](https://calculator.aws/#/estimate?id=d2f3b7fdc42d52b755f2d220c8b1040810d20721) | [CSV](evidence/calculator/A3-baseline-A2-design-exam-month.csv) · [PDF](evidence/calculator/A3-baseline-A2-design-exam-month.pdf) |

**Five optimisations save $342.73 per exam month (47%)**:

| | Optimisation | Saving per exam month |
|---|---|---:|
| O1 | No VPC/NAT | $192.38 |
| O2 | Provisioned concurrency only in exam windows | $112.30 |
| O3 | Deep Archive | $32.19 |
| O5 | Infrequent Access logs | $3.22 |
| O4 | Downloads via CloudFront | $2.64 (≈ $31 with the free tier) |

Inputs and assumptions: [`docs/calculator-inputs.md`](docs/calculator-inputs.md).

## Demo evidence (screenshots instead of a video)

**The tutor approved screenshot evidence in place of the demo video.** These sets show what the video would have shown:

**One failure test: F2, API outage** ([`infra/failure-tests/README.md`](infra/failure-tests/README.md#f2-api-compute-outage)):
1. [`F2-01`](evidence/failure/F2-01-browser-saved-before.png): the student's answers saved before the outage
2. [`F2-03`](evidence/failure/F2-03-browser-save-failed.png): "Save failed, retrying in 30 s" during the outage, with the answers kept in the page
3. [`F2-04`](evidence/failure/F2-04-browser-saved-after.png): saved again after recovery
4. [`F2-05`](evidence/failure/F2-05-terminal-result.png): the measured result (503s for 125 s, recovery 4 s after the fix)
5. [`F2-07`](evidence/failure/F2-07-unplanned-throttle-found.txt): the accidental re-throttle found with CloudTrail

**The load test** ([`loadtest/README.md`](loadtest/README.md)):
- **L1, the bottleneck:** [`L1-03b`](evidence/loadtest/L1-03b-cw-lambda-throttles-concurrency-fixed-axis.png) (concurrency flat at 10, throttles rising) and [`L1-02`](evidence/loadtest/L1-02-k6-running-step300.png) (k6 running)
- **L2, cache fix:** [`L2-04`](evidence/loadtest/L2-04-cw-lambda-duration.png) (duration halved), [`L2-03`](evidence/loadtest/L2-03-cw-lambda-throttles-concurrency.png)
- **L3/L4, re-test:** [`L3-03`](evidence/loadtest/L3-03-cw-lambda-throttles-concurrency.png), [`L4-03`](evidence/loadtest/L4-03-cw-lambda-throttles-concurrency.png) and [`L4-05`](evidence/loadtest/L4-05-cw-api-count-5xx-latency.png) (0 throttles, 0 5xx)

## Repository layout

| Path | Contents |
|---|---|
| [`README.md`](README.md) | This summary, verdict, calculator links, deploy and tear-down |
| [`architecture/`](architecture/) | Revised diagram with single points of failure marked, SPOF table, **change log against A2** ([`architecture/README.md`](architecture/README.md)) |
| [`docs/cost-report.md`](docs/cost-report.md) | Cost and service report (Task 2) |
| [`docs/calculator-inputs.md`](docs/calculator-inputs.md) | Every calculator input and where it came from |
| [`infra/failure-tests/`](infra/failure-tests/) | F1–F4 scripts + [README](infra/failure-tests/README.md): expected impact, measured RPO/RTO, fix |
| [`infra/bootstrap.yaml`](infra/bootstrap.yaml), [`template.yaml`](template.yaml), [`samconfig.toml`](samconfig.toml) | Infrastructure as code (AWS SAM) |
| [`loadtest/`](loadtest/) | k6 script, CloudWatch graph sources, [load-test write-up](loadtest/README.md) |
| [`src/`](src/), [`frontend/`](frontend/) | Lambda code (with the A3 cache fix) and exam page |
| [`scripts/`](scripts/) | real-aws guard, publish, smoke test, load test, CloudWatch stats, latency, teardown |
| [`evidence/`](evidence/) | `calculator/` (exports), `preflight/`, `deploy/`, `loadtest/`, `failure/`, `latency/` |

## Deploy

You need the AWS CLI, AWS SAM CLI, k6 and Python 3, and an administrator in the target account.

```bash
source scripts/real-aws.sh            # clears AWS_* overrides, selects the real account, region ap-southeast-1
aws cloudformation deploy --stack-name dso303-exam-namgyelw-bootstrap \
  --template-file infra/bootstrap.yaml --capabilities CAPABILITY_NAMED_IAM \
  --tags owner=NamgyelW project=dso303-exam
aws cloudformation describe-stacks --stack-name dso303-exam-namgyelw-bootstrap --query 'Stacks[0].Outputs' --output table
```

Put `ArtifactBucketName` into `s3_bucket` in [`samconfig.toml`](samconfig.toml): a new bootstrap creates a new bucket name. Then:

```bash
sam validate --lint && sam deploy     # confirm the SNS subscription email afterwards
scripts/publish-frontend.sh           # prints the CloudFront URL
scripts/smoke-test.sh a3-run-1        # exam, autosave, resume, submit, upload, async email
```

To reproduce the tests:

```bash
scripts/loadtest.sh L5 step 50,100,200,300,400   # then: scripts/lambda-stats.sh L5
infra/failure-tests/f2-api-outage.sh             # see infra/failure-tests/README.md for F1-F4
scripts/measure-latency.sh
```

## Tear down

```bash
source scripts/real-aws.sh
scripts/teardown.sh        # type DELETE: empties buckets, deletes the app stack, then the bootstrap stack, then lists leftovers
```

The account's GitHub OIDC provider is shared and left in place. The A3 teardown on 21 Nov 2026 ran in two parts because of a network drop; both outputs are in `evidence/deploy/D12a`, `D12b` and the note.
