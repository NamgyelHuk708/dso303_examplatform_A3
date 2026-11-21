# Cloud Architecture Lab files (A3 revised design)

Import into the Cloud Architecture Lab (https://main.d35uam9e2t7o65.amplifyapp.com/#lab): **Export** (top right) → **Upload JSON** → pick a file. Each file contains the same A3 design (31 services, 13 boundary and legend boxes, 18 connections) with a different scenario preset. Press **Send Request** to run it.

| File | Scenario | Result | Path |
|---|---|---|---|
| `a3-walkthrough1.json` | Student opens an exam, autosave (`PUT /api/attempts/42/autosave`) | **200**, all tiers | Student > Route 53 > CloudFront > WAF > API Gateway > exam Lambda > DynamoDB |
| `a3-walkthrough2.json` | Student uploads 40 MB, tutor notified (`POST`) | **202**: queue accepted, worker processed | Student > S3 (presigned POST) > SQS > workers Lambda > SNS |
| `a3-az-failure-walkthrough1.json` | Walkthrough 1 with **AZ-A failed** | **200**, **0 components failed** | same as walkthrough 1 |
| `a3-az-failure-walkthrough2.json` | Walkthrough 2 with **AZ-A failed** | **202**, **0 components failed** | same as walkthrough 2 |
| `a3-f2-api-outage.json` | **F2**: exam API Lambda unavailable | **503** "No healthy compute targets" (the real F2 also returned 503) | stops at API Gateway |

**Checked with the simulator's own code** (parser, `validateArchitecture`, `detectStrayComponents`, failure engine, `runSimulation`) before upload: **0 validator findings, 0 stray components** in every file. 14 of the 31 services are configuration-level (marked `referenceOnly`, no request hop drawn).

**A2 vs A3 under AZ-A failure:** in A2, losing AZ-A failed **4 components** (NAT gateway, two Lambda ENIs, the interface-endpoint ENI) and the design survived through AZ-B redundancy. In A3, **no component fails**, because nothing is placed in a single AZ any more. That's the SPOF removal from change 2 in the change log.

F3 (notifier failure) is **not** modelled here. The simulator's cascade logic treats a failed SQS consumer as breaking the upload itself, while real SQS holds the message (as the live F3 test showed: 0 of 4 lost). The real F3 evidence is in `evidence/failure/F3-*`.

## Evidence

- [Design export from the lab](../../evidence/simulator/A3-01-lab-design-export.png) and [the same design with every connection drawn](../../evidence/simulator/A3-02-lab-design-export-all-links.png). An image export shows only the canvas, which is identical in all five files; the scenario and any failure are applied when **Send Request** runs.
- [Scenario results from the simulator engine](../../evidence/simulator-a3-results.txt): the five files run through the simulator's own parser, validator, failure engine and request simulation, giving 200 / 202 / 200 / 202 / 503 as in the table above.
