# Container Apps Job applicability review for #95

**Pending owner decisions. Offline review only.** This tool models a possible
change to the 3.0.0 plan based on `eab7d8d17ef00c4bdd332b77725393e66f0f903a`
with the local reader revision bound separately by its exact gate digest.
The deployment default remains 2.3.0. Neither the launcher nor production packaging
includes this tool. The 3.0.0 gate rejects the three runtime skips and
also rejects the proposed additional exclusions. No result authorizes a receipt,
deployment, grant, publication, promotion or coverage claim.

## Scope and decisions outstanding

The local copy of `profile.v1.json` matches Function #90 offline review
`a5c24bb8d45dd09acb66ae361a76b6c8f59083c9` byte for byte. Its independent
SHA-256 pin is `1fb5c39464cafa2cc9a527c2cb8fb9c0eefb5da385f72d28bef3e8e67735ea79`.
Only this data travels. The six entries come from the locked Maester 3.0.0
body audit. No runtime fetch, cross-host approval or shared selection applies.
Any profile, engine, package, catalog or host change requires new review.

Exactly three audited singletons have a baseline decision of Run on this host.
All declare Graph, including both EXO IDs. All three bodies unconditionally
record a custom skip and return null. None has an automatic catalog successor.

| ID | Maester.psm1 line | What the accountable owner must resolve |
| --- | ---: | --- |
| CISA.MS.AAD.5.4 | 84979 | Group-owner consent to applications. Document current consent restrictions or retirement rationale and residual risk. |
| CISA.MS.EXO.17.2 | 87489 | Audit Premium. Identify the required audit events and how they are captured today or justify retirement and residual risk. |
| CISA.MS.EXO.2.1 | 87598 | Approved sending IP restrictions. Document the equivalent sender restrictions or retirement basis and residual risk. |

For **each** control choose Retirement or an exact named Successor. A successor
needs a separately reviewed mapping and evidence of equivalence. Retain a unique
decision reference and separate run-specific assessment with supporting bytes
for either choice. A Gap stays visible. The proposed row remains unexecuted
even if manual evidence says Met. No actual decision, mapping or artifact is supplied.

The other three audited controls, `CISA.MS.EXO.14.4`, `CISA.MS.EXO.16.2` and
`CISA.MS.EXO.8.3`, have no declared service. The host already excludes them
and other service-less entries such as `MT.1060`. They receive no decision.
Any separate policy obligation remains with its owner. Conditional skips such
as `EIDSCA.AP08` (consent policy) and `MT.1038` (PowerShell capability) still
block the review. Missing prerequisites, licensing or service failures cannot
be converted to dispositions.

## Offline contract

1. Use a clean, network-isolated Linux process with independently verified
   module files. Import the pinned Maester module and `Caj.Applicability.psm1`.
   Call `Get-CajApplicabilityPlan -OptIn` with the archive, synthetic license
   names and independent target expectations. Without a packet the only result
   is PendingOwner with baseline decisions. The private owner registry is empty.
   There is no parameter or environment variable to supply trusted pins.
2. Scope is compact PowerShell JSON in the exact order returned by
   `New-CajScope`, UTF-8 without BOM or newline. All fields are strings.
   The fields are `host`, `revision`, `gateSha256`, `tenantId`, `jobResourceId`,
   `deploymentSha256`, `runtimeSha256`, `executionName`, `runId`,
   `workloadMask`, `profileSha256`, `packageSha256` and `catalogSha256`.
   Use lowercase nonzero GUIDs and the full subscription, resource group and
   Microsoft.App/jobs ARM ID. Independently establish the exact deployed job
   specification digest (including identity and configuration), immutable runtime
   digest, execution name, tenant and run. A job name alone is insufficient.
   The tool checks bindings offline and cannot attest actual deployment state.
3. Independent trust would require a separately controlled entry keyed by scope
   SHA-256 with owner identity, raw packet SHA-256 and exact successor mappings.
   No trust may come from the packet itself. `-PacketDirectory` requires
   `decisions.json` with exactly `schema` (`caj-owner-decisions.v1`), `owner`,
   `scope` and three ordered `decisions` in table order. Each contains `id`,
   `state` (Approved), `approvalRef`, `disposition`, `target` (None for retirement)
   and `evidenceSha256`.
4. Each pinned `<id>.json` contains `schema` (`caj-manual-evidence.v1`),
   `scopeSha256`, `id`, `disposition`, `target`, `assessor` (different from owner),
   `artifactRef`, `artifactSha256` and `finding` (Met or Gap). Require distinct,
   nonempty, digest-matched `<id>.proof` files up to 8 MiB. JSON records are
   limited to 64 KiB. Record tokens outside scope use
   `[A-Za-z0-9][A-Za-z0-9._-]{0,127}`. File hashes cover exact bytes and are
   lowercase SHA-256. Identity, authority and evidence quality require independent review.
5. Reconstruct the exact host baseline using `Get-Maester300Profile` and the
   locked native planner. Keep TestId unset and preserve Preview, LongRunning
   and disconnected AD defaults. Check all declared services including mixed
   dependencies. Only the three table entries may move from Run to
   NotRun/ExcludedById under synthetic approval. Core MT.1068 and MT.1069 and
   required workload singletons must remain runnable.
6. Optional `-Observation` reruns planning. Supply an in-memory dictionary with
   `ScopeSha256`, `PacketSha256`, `Capture` (RunId, Excluded, Controls, Families),
   `PassThru` and `JsonBytes`. Compare the exact ID set, planner fields,
   complete family expansions, row membership, provenance, outcomes, tenant,
   filters, counters, run and exact depth-5 PowerShell JSON plus LF.
   This proposal always models disconnected AD. Both the Pester filter and
   selection must declare Preview, LongRunning and AD in order, with a false
   AD service flag and matching workload prerequisites. Only an
   observed complete empty family may use Skipped/NoInstances. Preserve native
   policy failures independently of manual findings. The pilot row must match
   CAJ.3001 and its pinned file. Every result has `CoverageClaim=false`.

## Planner proof with synthetic context

Graph is mandatory. Bits 1, 2 and 4 add Azure, Exchange Online plus Security
& Compliance, and Teams. Counts cover 914 catalog decisions before expansion.
The proposal columns require synthetic trust in the test process only.

| Mask | Excluded baseline → proposal | Run baseline → proposal | Preview | LongRunning |
| ---: | ---: | ---: | ---: | ---: |
| 0 | 545 → 548 | 313 → 310 | 40 | 16 |
| 1 | 524 → 527 | 334 → 331 | 40 | 16 |
| 2 | 389 → 392 | 467 → 464 | 40 | 18 |
| 3 | 368 → 371 | 488 → 485 | 40 | 18 |
| 4 | 523 → 526 | 335 → 332 | 40 | 16 |
| 5 | 502 → 505 | 356 → 353 | 40 | 16 |
| 6 | 366 → 369 | 490 → 487 | 40 | 18 |
| 7 | 345 → 348 | 511 → 508 | 40 | 18 |

Run from the repository root in a disposable PowerShell 7.6.6 / .NET 10
environment. Supply the extracted local Maester 3.0.0, Microsoft.Graph.Authentication
2.41.0 and Pester 6.2.0 modules under versioned folders and an empty absolute workspace.

```powershell
pwsh -NoProfile -NonInteractive -File review/maester300/Test-CajApplicability.ps1 -Modules $modules -Archive $archive -Workspace $workspace
```

The probe calls the genuine planner and runs the three audited bodies with a
local detail recorder. The tenant, service and license context, trust registry,
manual packets, captures, family expansions, Pester result and report projections
are synthetic. Matching report bytes cannot establish same-invocation capture,
complete discovery, actual execution, owner authority or a tenant finding.
No raw NUnit3, combined JUnit, HTML, publication or readback is qualified here.
The [existing gate](../../docs/maester-300-evidence-gate.md), offline inventory,
CAJ.3001 approval, native completeness, hosted evidence, rollback and promotion
holds remain in force. Any integration needs separate review and fresh evidence.
Keep #70 separate.
