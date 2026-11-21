# Load test: bottleneck found, proven with CloudWatch, fixed and re-tested

**Tool:** k6 ([`exam-load.js`](exam-load.js)), run by [`scripts/loadtest.sh`](../scripts/loadtest.sh); CloudWatch figures by [`scripts/lambda-stats.sh`](../scripts/lambda-stats.sh).
**Target:** the deployed HTTP API in Singapore (ap-southeast-1), from a laptop in Bhutan.
**Traffic mix** = the exam peak's ratio: **84% autosave (PUT), 8% exam start (GET), 8% submit (POST)**, spread over 3,000 student IDs.
**Profile:** steps of **50 → 100 → 200 → 300 → 400 req/s**, each ramped for 15 s and held for 60 s (one CloudWatch minute).

**The peak in requests per second.** 3,000 students starting in 5 minutes is about 10 exam starts/s. Once they're all writing, autosave adds 3,000 ÷ 30 s = 100 writes/s. So the peak is **about 110 req/s**, and the 400 req/s step tests **3.6× the peak**.

All windows are in [`evidence/loadtest/RUNS.md`](../evidence/loadtest/RUNS.md). Each run has k6 output, a k6 summary (JSON), CloudWatch per-minute statistics (text) and three CloudWatch screenshots (`-03` throttles/concurrency, `-04` duration, `-05` API count/5xx/latency).

## Results

| Run | Change under test | Requests | **Failed** | Lambda throttles | Peak concurrency | Lambda avg duration | Client p99 |
|---|---|---:|---:|---:|---:|---:|---:|
| **L1** baseline | A2 code; API capped at **10** concurrent (the course account's limit) | 75,683 | **18,690 (24.7%)** | **18,690** | **10** (flat) | 28 → 34 ms | 714 ms |
| **L2** fix 1 | Exam paper + answer key **cached** in each Lambda; cap still 10 | 74,051 | **13,953 (18.8%)** | **13,953** | 10 (flat) | **14 → 16 ms** | 2.28 s |
| **L3** fix 2 | Concurrency cap **removed** (Singapore quota 1,000) | 75,606 | **0** | **0** | 99 | 13–15 ms | 393 ms |
| **L4** final | Final template: API **reserved concurrency 200**, notifier capped at 2 | 70,284 | **0** | **0** | 51 | 15.06 ms (p99 36 ms) | 4.7 s (client limit, see B1) |

## The bottleneck: Lambda concurrency, proven with CloudWatch

**What CloudWatch shows in L1** ([`L1-03b`](../evidence/loadtest/L1-03b-cw-lambda-throttles-concurrency-fixed-axis.png), [`L1-cloudwatch-stats.txt`](../evidence/loadtest/L1-cloudwatch-stats.txt)):
- `ConcurrentExecutions` climbs to **10** at 10:53 and stays flat while the load keeps rising.
- From that minute on, `Throttles` grows with the load: 184 → 2,207 → 5,821 → **10,468 per minute**.
- `Errors` stays at **0** the whole time. The code never failed; Lambda refused to run it.

**Why this is the cause, not a correlation:**
- The **sum of all L1 throttles is 18,690, exactly the number of requests k6 saw fail.**
- In L2 it's the same: throttles **13,953** = failures **13,953**.
- Per minute, API Gateway's request count equals Lambda's invocations plus throttles. For example, L2 at 11:53: **19,572 = 14,812 + 4,760**. And API Gateway's `5xx` equals Lambda's `Throttles` (4,760). **Every failed request is a throttle.**

**Little's law** explains the limit: concurrency ≈ arrival rate × duration. With L1's ~33 ms and 10 slots, the *average* ceiling is 10 ÷ 0.033 ≈ **300 req/s**. Throttling actually starts below that, from the 200 req/s step: requests arrive in bursts, not evenly, so within a second more than 10 can overlap long before the average reaches 10. Each environment is also busy slightly longer than its billed duration.

### Fix 1: cache the exam paper (code), re-tested in L2

The A2 code read the exam paper from DynamoDB on every request, and the answer key on every submit. They don't change during an exam, so [`src/api.py`](../src/api.py) now caches them per Lambda environment for 5 minutes. Student answers are never cached.

| | L1 | L2 |
|---|---|---|
| Lambda average duration | ~33 ms | **~15 ms** (halved) |
| DynamoDB reads per request | 1–2 | **0.04** (L4: 2,878 RCU for 70,284 requests) |
| Average ceiling at 10 slots (Little's law) | ~300 req/s | ~650 req/s |
| Failures | 24.7% | **18.8%** |

Fix 1 halved the work per request and raised the average ceiling to ~650 req/s. Yet 18.8% still failed, from the 200 req/s step upwards, because bursts within each second overflowed 10 slots well before the average did. **A 10-slot cap is fragile at any duration, so the cap itself had to go.**

### Fix 2: concurrency (configuration), re-tested in L3 and L4

- The deployment moved to Singapore, where the account's Lambda quota is **1,000**. It is 10 in every other region of the course account ([`P3-lambda-concurrency-by-region.txt`](../evidence/preflight/P3-lambda-concurrency-by-region.txt)).
- **L3** (no cap): **0 throttles, 0 errors of 75,606**. Peak concurrency was **99** at 400 req/s, which is 3.6× the exam peak.
- [`template.yaml`](../template.yaml) then gives the API **`ReservedConcurrentExecutions: 200`**: twice L3's peak, and guaranteed so that no other function in the account can use up the API's share.
- **L4** re-tested that final template: **0 throttles, 0 errors of 70,284**, peak concurrency 51, Lambda p99 **36 ms**, API Gateway p99 **41–54 ms**.

Screenshots: [`L3-03`](../evidence/loadtest/L3-03-cw-lambda-throttles-concurrency.png) / [`L4-03`](../evidence/loadtest/L4-03-cw-lambda-throttles-concurrency.png) (throttles flat at zero), `-04` (duration), `-05` (API 5xx at zero).

## Two more bottlenecks (reasoned, with evidence)

### B1: the load generator itself (seen in L4)

At the 400 req/s step, k6 reported **5,465 dropped iterations** and a **client p99 of 7.17 s** (max 20 s). In the same minutes, AWS reported a **server-side API p99 of 44 ms** and Lambda p99 of 36 ms, with zero errors. The time was lost **between the laptop and AWS**: one laptop on a Bhutanese ISP couldn't open connections fast enough for 400 req/s. L4 therefore sent ~5,300 fewer requests than L3. That's not a platform limit.
**Fix (for a real certification test):** run k6 from an EC2 instance in ap-southeast-1, or use distributed k6 / Distributed Load Testing on AWS, so the generator isn't the bottleneck.

### B2: a hot DynamoDB item, the exam paper (removed by fix 1)

When 3,000 students open the **same exam**, every request reads the **same item** (`EXAM#id / META`), which lives in one partition. A single DynamoDB partition serves at most **3,000 read units/s and 1,000 write units/s**. At the 400 req/s step the A2 code made up to 2 reads of that one item per request, and a real exam start can spike well above the 5-minute average. Fix 1 moved that read into each Lambda environment's memory: reads fell to **0.04 per request**. The partition can no longer become the limit. Each student's autosave writes to **their own item** (`ATTEMPT#exam#student`), so writes spread across partitions.

### B3 (also guarded): the notifier competing for concurrency

Lambda concurrency is shared by every function in the account and region. A burst of uploads at an assignment deadline could make the notifier take slots the exam API needs. [`template.yaml`](../template.yaml) caps the SQS trigger at **`MaximumConcurrency: 2`** (SQS just holds the messages longer) and reserves 200 slots for the API. Upload bursts can't starve an exam.

## What's still unproven

- The load came from one client, so 400 req/s is the most proven, not the maximum. Nothing failed at any step.
- The 10 → 1,000 quota was a property of the account and region. A new production account must have its Lambda quota confirmed (or raised) before the first exam.
