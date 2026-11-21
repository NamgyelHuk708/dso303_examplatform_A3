# Failure tests: scenarios, expected impact, measured result, fix

Four failures were caused on purpose on the deployed Singapore stack (19–20 Nov 2026), each with a script in this folder. Each one states the **expected impact** before the test, then the **measured** RPO and RTO against the targets (**RPO 5 min, RTO 1 hour**). A fifth scenario, **loss of an AZ**, can't be caused in a real AWS account and is covered by design and simulation.

Run any script from the repo root after `source scripts/real-aws.sh`. Every script that breaks something has an `EXIT` trap that undoes the fault if the script stops early.

## Summary

| # | Scenario (what was broken) | Expected impact | Measured **RPO** | Measured **RTO** | Target met? | Fix |
|---|---|---|---|---|---|---|
| **F1** | A student's saved answers **deleted** from the live table (faulty admin script) | Answers gone from the API; PITR can restore any second | **0**: restored item identical to the write at 19:53:01 | **25 min 32 s** (4 min 39 s waiting for a restorable point, 20 min 53 s restore + repair) | ✅ both | Deletion protection; least-privilege admin role; restore runbook (`f1-pitr.sh`) |
| **F2** | **API compute outage**: exam Lambda throttled to 0 | Every API call fails; the open page keeps the answers and saves them after recovery | **0**: answers typed during the outage saved by the next autosave | Outage 125 s; **4 s** after the fix | ✅ both | Alarm on Lambda throttles and API 5xx; no console changes (drift) |
| **F3** | **Notification path broken**: Deny `sns:Publish` on the notifier role | Uploads still stored; emails fail 3× and wait in the DLQ | **0**: all files and records stored; **0 of 4 emails lost** | DLQ in 4 min 41 s; all emails sent within ~1 min of the redrive | ✅ both | Alarm on DLQ > 0; redrive runbook; IAM only through IaC |
| **F4** | **Bad release**: one line breaks autosave; exam loading still works | Partial outage: autosave 500, load 200 | **0**: answers kept in the page | Autosave down **111 s**; rollback deploy **46 s** | ✅ both | Canary deployment with alarm-triggered automatic rollback |
| F5 | **Loss of one AZ** (not executable on a real account) | No outage: every service is regional and multi-AZ | 0 (DynamoDB confirms a write only after storing it in multiple AZs) | Seconds (no failover step) | ✅ by design | Nothing in the design lives in a single AZ since the VPC and NAT were removed |

## F1: accidental data deletion → DynamoDB point-in-time recovery

**Script:** [`f1-pitr.sh`](f1-pitr.sh) (`incident` → `restore` → `status` → `repair`). **Evidence:** [`F1-timeline.txt`](../../evidence/failure/F1-timeline.txt), `F1-01`…`F1-06`.

**Scenario.** A known good autosave was written for student `f1-victim` at 19:53:01. At 19:54:02 the item was deleted from the live table, as a faulty admin script would. The API immediately returned no answers.

**Recovery.**
1. Pick a restore point 30 s before the incident (19:53:31).
2. Wait until PITR can restore to it. PITR's latest restorable time lags a few minutes behind real time.
3. Restore the table to a **new table** (PITR never overwrites the live one).
4. Copy the single lost item back into the live table and verify it through the API.
5. Delete the restored table.

| Measure | Result | Target |
|---|---|---|
| RPO | **0**: the item came back exactly as written | 5 min |
| RTO | **25 min 32 s**: waiting 4 min 39 s, then restore + repair + verify 20 min 53 s | 60 min |

**Finding.** The restore itself took **21 minutes for a 2.4 MB table**. That's most of the RTO, and it grows with table size. The year-5 table (~5 GB) hasn't been restore-tested, and that's the main RTO risk.
**Fixes:**
- Turn on **deletion protection** (the demo had it off only for same-day teardown).
- Give admin scripts a role **without `DeleteItem` on `ATTEMPT#` items**.
- Keep `f1-pitr.sh` as the runbook and **rehearse a restore at full table size** before each exam season.
- Item-level repair (copying back only the damaged items) keeps the live table online during the restore. Nobody else is affected.

## F2: API compute outage

**Script:** [`f2-api-outage.sh`](f2-api-outage.sh). **Evidence:** [`F2-timeline.txt`](../../evidence/failure/F2-timeline.txt), [`F2-probe.csv`](../../evidence/failure/F2-probe.csv), `F2-01` … `F2-07`.

**Scenario.** The exam Lambda's reserved concurrency was set to **0**, so Lambda rejects every call, exactly like a compute outage. A probe autosaved every 5 s, while a real student kept typing in the browser.

| Measure | Result |
|---|---|
| Probes | 43 sent, 22 failed (all **503**) |
| Outage seen by clients | **125 s** (± 5 s probe interval) |
| Recovery after the fix | first good autosave **4 s** after the setting was removed |
| Student in the browser | page showed "Save failed, retrying in 30 s" ([`F2-03`](../../evidence/failure/F2-03-browser-save-failed.png)), kept the answers in memory, and the next autosave stored them ([`F2-04`](../../evidence/failure/F2-04-browser-saved-after.png), [`F2-06`](../../evidence/failure/F2-06-verify-saved-after-outage.txt)) |

**RPO 0, RTO seconds once fixed.**

**An unplanned finding.** About 5 minutes after the test, the API was returning 503s again. **CloudTrail** showed that opening the Lambda console page had saved the concurrency back to **0** by hand at 20:14:37 ([`F2-07`](../../evidence/failure/F2-07-unplanned-throttle-found.txt)). It went **unnoticed for about 5 minutes**, because nothing was alarming. **That's the real lesson of F2: detection was the weak point, not recovery.**
**Fixes:**
- **Alarms on Lambda `Throttles` > 0 and API `5xx`**, added to [`template.yaml`](../../template.yaml) (`ApiThrottleAlarm`, `Api5xxAlarm`), notifying the SNS topic.
- **Reserved concurrency set in the template** (200) rather than in the console, so drift is visible and the next deploy corrects it.
- In production, an IAM policy or SCP that denies `lambda:PutFunctionConcurrency` to people.
- Remaining gap: answers typed during an outage are lost if the student **refreshes** the page. Saving a copy in the browser's `localStorage` would close it.

## F3: notification path broken → dead-letter queue → redrive

**Script:** [`f3-notifier-dlq.sh`](f3-notifier-dlq.sh). **Evidence:** [`F3-timeline.txt`](../../evidence/failure/F3-timeline.txt), [`F3-01`](../../evidence/failure/F3-01-dlq-3-messages.png), [`F3-03`](../../evidence/failure/F3-03-emails-after-redrive.png), [`F3-04`](../../evidence/failure/F3-04-extra-message-and-second-redrive.txt).

**Scenario.** An inline **Deny `sns:Publish`** was attached to the notifier's role (a bad permissions change). Three students uploaded files. A fourth upload, made from the browser during the test, was also caught.

| Step | Result |
|---|---|
| Uploads | all **204** (stored in S3); `UPLOAD#` records written to DynamoDB |
| Emails | each failed 3 times (90 s visibility timeout), then went to the DLQ: **all 3 in the DLQ after 4 min 41 s** |
| Fix | Deny removed, then **DLQ redrive**: 3 emails sent within ~20 s; the 4th message, which reached the DLQ later, was redriven separately and sent |
| Lost | **0 of 4** |

**RPO 0** (no student data was ever at risk: the email is a side effect, and the file and record were stored first). **RTO** = time to notice + fix + redrive, a few minutes.
**Finding.** Without an alarm, messages would sit silently in the DLQ for up to 14 days.
**Fix:** a **`UploadDLQAlarm`** on DLQ messages > 0, added to [`template.yaml`](../../template.yaml); IAM changes only through IaC; the redrive is the runbook (`f3-notifier-dlq.sh` shows it).

## F4: bad release → rollback

**Script:** [`f4-bad-deploy.sh`](f4-bad-deploy.sh). **Evidence:** [`F4-timeline.txt`](../../evidence/failure/F4-timeline.txt), [`F4-probe.csv`](../../evidence/failure/F4-probe.csv), [`F4-03-cw-api-5xx.png`](../../evidence/failure/F4-03-cw-api-5xx.png).

**Scenario.** One line injected into `autosave()` (the file still compiles, so `sam validate` doesn't catch it) and deployed with `sam deploy`. A probe called autosave and exam load every 5 s.

| Measure | Result |
|---|---|
| Probes | 33; autosave failed 16 (all **500**); **exam load failed 0** (partial outage) |
| Detection | 47 s into the deploy (first failing probe) |
| Rollback (redeploy of the committed code) | **46 s** |
| Autosave outage seen by clients | **111 s**, of which 60 s was deliberately left broken for the CloudWatch graph |

**RPO 0** (answers stayed in students' pages and saved after the rollback). **RTO 111 s.**
**Finding.** All-at-once deployment exposes **every** student to a bad release, and the rollback relies on a person.
**Fix:** **SAM gradual deployment**: `AutoPublishAlias` + `DeploymentPreference: Canary10Percent5Minutes` with `Api5xxAlarm` as the rollback trigger. A bad release then reaches 10% of requests for at most a few minutes, and CodeDeploy rolls it back without anyone acting. Add a **freeze on deploys during exam windows** (a protected GitHub environment).

## F5: loss of one Availability Zone (by design)

This can't be triggered on a real account. In the revised design:
- **Every service is regional and multi-AZ**, operated by AWS: API Gateway, Lambda, DynamoDB (writes stored across AZs before success), S3, SQS, SNS, Cognito. CloudFront, WAF and Route 53 are global.
- **Nothing lives in one AZ any more.** A2's NAT gateways and endpoint network interfaces were per-AZ components, and they were removed with the VPC (change log, item 2).
- The A2 Cloud Architecture Lab simulation showed both request paths surviving the loss of AZ-A.

Expected impact: none visible. Requests already in flight in the failed AZ may fail once, and the 30-second autosave retries them.
