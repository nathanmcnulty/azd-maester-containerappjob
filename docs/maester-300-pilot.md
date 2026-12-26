# Maester 3.0 Container Apps Job qualification


## Breaking change for administrators

The deployable default uses Maester **3.0.0** with its broad built-in
selection. Azure, Exchange Online, Security & Compliance, and Teams
coverage follows the existing connector choices. Disabled connectors are
excluded using the exact test IDs in the shipped catalog. Other disconnected
services, licensing, preview and long-running controls follow Maester's
default selection rules. Optional packs are disabled.

The report verifies MT.1068 and MT.1069 as authorization-policy sentinels and
requires other controls to execute before publication. MT.1060 stays outside
the scheduled assessment because drift requires approved baseline inputs.
Approved custom and drift runs and the paired Caddy viewer use the retained Maester 2.3.0 runtime. The vendored Caddy worker verifies a 2.3.0 report template.

The retained custom-package approvals bind Maester 2.x and a copied Pester
suite. Approved drift also pins the exact 2.x Pester file and its result
format. Maester 3.0 discovers native built-ins from its catalog and has
different report contracts. The 3.0 cutover leaves those approved paths
on the engine covered by their manifests.

Set the Bicep parameter `enableAdditionalGraphChecks` to `true` in the deployment parameters. This adds only
the licensed checks below. Review and consent to their application roles
through your existing administrator workflow before enabling them.

| Checks when selected and licensed | Graph application permission |
| --- | --- |
| Guest and privileged-role access reviews (CIS.M365.5.3.2–5.3.3) | [AccessReview.Read.All](https://learn.microsoft.com/graph/api/resources/accessreviewsv2-overview?view=graph-rest-1.0) |
| iOS and Android app protection (MT.1238–MT.1251) | [DeviceManagementApps.Read.All](https://learn.microsoft.com/en-us/graph/api/intune-shared-iosmanagedappprotection-list?view=graph-rest-beta) |

These built-in checks can run with the applicable Graph connection and
license. The pilot did not execute their real Graph requests. The top-level
catalog scope list also covers checks outside the selected run, including
license-dependent checks and optional packs such as ZTA. Evaluate grants
against the endpoints used by the tests you enable. Additional grants are
opt-in through an administrator's existing consent process. The template
does not add them automatically.

## Candidate and decision

Qualify **Maester 3.0.0** from PowerShell Gallery, SHA-256
`56803c2bfe4091dd25f9a3e2be5b946805ddc8794d08c24c9835b096ef663c10`.
The local pilot compared 3.0.0 with the previous 2.3.0 baseline. On 2026-12-02 GitHub release metadata showed 3.0.0 as the latest
non-draft stable release (2026-11-30), 3.1.0-preview04 as the newest prerelease,
and 3.0.0-rc84 as the last 3.0 prerelease. Gallery listings agree and the
December 1 announcement supersedes the earlier README preview warning. Pin the
stable 3.0.0 package without allowing prereleases.
[GitHub releases](https://github.com/maester365/maester/releases),
[Gallery stable](https://www.powershellgallery.com/packages/Maester/3.0.0),
[Gallery preview](https://www.powershellgallery.com/packages/Maester/3.1.0-preview04),
[release announcement](https://maester.dev/blog/maester-3).

## Reproduce the local pilot

Use a fresh PowerShell 7.6.6 process on Linux x64. In a scratch artifact
directory, place every exact Gallery package from `runtime-packages.lock.json`
as `<name>.<version>.nupkg`, substituting Maester 3.0.0. The public Gallery
package endpoint is `https://www.powershellgallery.com/api/v2/package/<name>/<version>`.
Add the [official PowerShell 7.6.6 Linux x64 archive](https://github.com/PowerShell/PowerShell/releases/tag/v7.6.6)
under its original filename. Run:

```sh
pwsh -NoProfile -NonInteractive -File tests/Invoke-Maester300Pilot.ps1 -PackageDirectory /path/to/artifacts
```

Run the fixture in a network-disabled environment if available. The pilot
uses local artifacts, builds two private bundles with the production staging
and ZIP code, checks byte identity, expands using the production allowlist,
and runs the launcher with `-ValidateRuntimeOnly` before authentication. It
rechecks the unpacked bundle's PowerShell archive against the pinned SHA-256
and uses that engine to install the locked modules and run both assessments.
Each assessment starts in a fresh process with its own scratch HOME and XDG
directories and a module path limited to the staged modules and bundled engine
modules. Each process reports and checks its executable path, PowerShell
version, and loaded Maester and Pester identities. The second assessment moves
Pester outside the module path and verifies that it cannot be discovered. Set
`TMPDIR` to a writable directory with enough space for bundle staging and
extraction if the system temporary directory is small. The emitted ZIP digest
identifies the bundle inputs and runner at this revision.

## Findings and promotion gates

- **Runtime and delivery.** Upstream requires PowerShell 7.4+ and Graph
  Authentication 2.27.0+. Keep the Container runtime at PowerShell 7.6.6 /
  .NET 10 Linux x64 and Graph Authentication 2.42.0. Keep Pester 6.3.0 for
  approved legacy custom cases. Leave Az.Accounts, DNS, Exchange, Teams and
  their dependency pins in place until workload-by-workload validation. The
  runtime receipt confirms core imports. The other package hashes and extraction
  establish availability. Separately build the ACR candidate with reviewed
  runner bytes and run both launchers with networking disabled. A private ZIP
  rebuild proves local assembly, while managed-identity Blob readback,
  activation and image pull remain host acceptance. The Dockerfile pins its
  base and PowerShell archive but its apt inputs are mutable. Record the built
  image digest and installed OS packages for promotion and rollback.
- **Layout and packs.** 3.0 ships built-ins with the module. Replace the 2.x
  copied suite and source-path checks with native inventory bound to the exact
  module and catalog. Migrate settings and test selectors using the shipped
  legacy ID/tag maps. Preserve the explicit custom-package review boundary and
  test stable IDs for legacy Pester and native custom tests before adopting
  `Convert-MtTest`. Turn off packs for the first full baseline. Review ZTA
  separately even though discovery sees the shipped pack. External packs add
  executable content and dependencies. Require explicit enablement, reviewed
  origin, commit, digest, test inventory, dependency hashes and permission
  diff. Stage them immutably, with no production restore or update.
  [Upstream migration guide](https://maester.dev/docs/upgrading-from-2x),
  [pack security](https://maester.dev/docs/packs/security).
- **Auth and consent.** The exact 3.0 catalog default Graph permission list
  matches `Get-MtGraphScope`. Comparing this delegated list to the existing
  2.3 Full application role profile surfaces `AccessReview.Read.All` and
  `DeviceManagementApps.Read.All` on the 3.0 side and
  `Policy.Read.DeviceConfiguration` and `Sites.Read.All` on the host side.
  This is a review input. Map selected tests and packs to actual endpoints and
  supported application roles before proposing grants or removals. Preserve the
  tenant-owned setup client, selected administrator, Process-scoped sign-in,
  managed-identity runtime and fresh, explicitly approved setup plan. Verify
  Graph context, app-role readback, fresh token effectiveness and optional
  Exchange/Teams/Azure access separately in authorized interactive acceptance.
  Keep mail and write capabilities separately opted in. Disable upstream
  telemetry and interactive version checks in the hosted invocation.
- **Evidence and reports.** The fixture covers schema 2.1 JSON and pass-through
  rows, HTML, Markdown and combined JUnit. The 2.3 gate rejects 3.0 by version
  and expects Pester XML root counters (`errors`, `disabled`) absent from the
  3.0 JUnit fixture. The new JUnit counts the synthetic native runtime exception as skipped,
  while JSON records it as an error. When Pester is unavailable, both affected
  test IDs report `Error` with format `Pester` and reason `PesterNotAvailable`
  in pass-through and JSON. JUnit maps both to failures, and native tests
  continue to run. Use typed JSON rows, diagnostics, execution identity
  and result-to-report binding in a separate 3.0 validator. Reconcile JUnit
  against this schema, verify the two core IDs and their source, and regression
  test stream, discovery, runtime, mixed-engine, skip and partial-coverage
  cases. Gate private publication on those checks and use execution-bound
  receipts. Check HTML in a browser offline and verify the private archive,
  latest pointer and viewer access in host acceptance. Verify approved drift
  independently before enabling it with 3.0. Preserve 2.x history and baseline
  snapshots separately.
- **Rollback.** Record the current qualified host/runtime/image or bundle
  digests, module and pack pins, config, consent plan, report schema and
  receipt contract before switching. Approve an exact candidate tuple by PR
  and pilot it against an isolated manual target. Promote it only after native
  runtime, assessment and private publication acceptance. Roll back by
  restoring the whole prior tuple, including runner, config, evidence gate
  and report pointer contract, then verify a fresh native receipt. Review any
  reversal of grants separately against current usage and the ownership journal.

## Port to other hosts

Use the same package hash, catalog audit, mixed-engine fixture and versioned
evidence checks. Inventory each host's current pinned modules and 2.x results
before changing it. Use the host's existing deployment artifact and rollback
mechanism and retain an exact 2.x qualification baseline.

| Surface | Existing work | Host-specific qualification |
| --- | --- | --- |
| Container Apps Job | [#62 integrated baseline](https://github.com/nathanmcnulty/azd-maester-containerappjob/pull/62), [#52 2.3 upgrade](https://github.com/nathanmcnulty/azd-maester-containerappjob/pull/52), [#65 error stream](https://github.com/nathanmcnulty/azd-maester-containerappjob/pull/65), [#64 keyless storage policy](https://github.com/nathanmcnulty/azd-maester-containerappjob/pull/64), [#67 base image](https://github.com/nathanmcnulty/azd-maester-containerappjob/pull/67) | Reconcile runner and runtime changes before a deployable 3.0 diff, including [#58 What-If](https://github.com/nathanmcnulty/azd-maester-containerappjob/pull/58). Test ACR and private non-ACR, exact job receipt, report delivery and immutable rollback. |
| Azure Automation | [#49 2.3 upgrade](https://github.com/nathanmcnulty/azd-maester-azureautomation/pull/49), [#45 runtime labeling](https://github.com/nathanmcnulty/azd-maester-azureautomation/issues/45) | Verify actual Runtime Environment engine, module import and native DLL loading in a sandbox job, then managed identity, runbook output and private report. Keep the old runtime environment/package set for rollback. |
| Azure DevOps | [#36 2.3 upgrade](https://github.com/nathanmcnulty/azd-maester-azuredevops/pull/36), [#23 runtime floors](https://github.com/nathanmcnulty/azd-maester-azuredevops/issues/23) | Verify exact pipeline agent runtime and locked modules, separate staged federated service connection, native/Pester JUnit ingestion and private pipeline/report artifacts. Roll back the pipeline revision and lock together. |
| Function App | [#43 2.3 upgrade](https://github.com/nathanmcnulty/azd-maester-functionapp/pull/43), [#48 What-If](https://github.com/nathanmcnulty/azd-maester-functionapp/pull/48) | Verify native worker/profile startup, ZIP contents and architecture, cold start, managed identity and timer behavior. Keep exact prior ZIP, settings and report pointer for rollback. |
| Catalog legacy | [#41 retained migration](https://github.com/nathanmcnulty/azd-maester/issues/41), [#42](https://github.com/nathanmcnulty/azd-maester/pull/42), [#43](https://github.com/nathanmcnulty/azd-maester/pull/43), [#49](https://github.com/nathanmcnulty/azd-maester/pull/49) | Route new deployments to the four standalone sources. For existing catalog checkouts account for all four nested hosts, shared hooks, `runtime-contracts.lock.json` and local deviations. Preserve the catalog root guard and retained 2.x paths until explicit migration policy and native evidence exist. |

The four 2.3 upgrade PRs were open drafts when checked. Keep them as
compatibility and consent provenance. No overlapping 3.0 upgrade PR surfaced
in the host title searches. Recheck exact PR heads and adoption on main
before marking earlier work superseded.

## Release tracking and admin notification

Use one canonical upstream tracker in the shared Maester component backlog
and link its host entries and the catalog migration. A read-only scheduled
collector reads GitHub release IDs/tags and prerelease flags, PSGallery listed
package versions and metadata, and upstream issues by repository and issue
number. Use NuGet package ordering and keep stable and prerelease streams.
GitHub and Gallery entries for the same normalized package version share
one qualification record. Incomplete metadata, source disagreement or changed
bytes under an existing version blocks that candidate. Persist source IDs,
URLs, observed hash, classification, last-seen state and per-host evidence
status. Reconcile issue aliases before opening work, use an upsert key of
upstream repository plus issue number, and update the same item on upstream
status change. Host-specific implementation tasks link the canonical item and
deduplicate by candidate version and host.

Notify subscribed admins from a separate scheduled service or backlog digest.
Deduplicate delivery by environment, channel, candidate version and state
transition. Report installed and qualified versions, candidate channel, affected
hosts, evidence gaps and the reviewed upgrade path. Deliver a new notice when
qualification or a material blocker changes. Keep notification credentials and
state outside the assessment job. The notification has no deployment privileges.
The explicit upgrade workflow consumes only a reviewed exact pin and digests
with a rollback tuple. Feed failures leave pinned jobs running.

### Existing issue dispositions

- Container [#40](https://github.com/nathanmcnulty/azd-maester-containerappjob/issues/40)
  and [#26](https://github.com/nathanmcnulty/azd-maester-containerappjob/issues/26)
  stay open for native assessment and runtime evidence. [#33](https://github.com/nathanmcnulty/azd-maester-containerappjob/issues/33)
  and [#39](https://github.com/nathanmcnulty/azd-maester-containerappjob/issues/39)
  are closed historical delivery/integration work.
- Container [#41](https://github.com/nathanmcnulty/azd-maester-containerappjob/issues/41)
  has an implementation in [#66](https://github.com/nathanmcnulty/azd-maester-containerappjob/pull/66).
  Reconcile its scope with the merged ACR-only support; retain
  [#47](https://github.com/nathanmcnulty/azd-maester-containerappjob/issues/47)
  for native custom-package evidence and [#44](https://github.com/nathanmcnulty/azd-maester-containerappjob/issues/44)
  for native drift evidence. Keep [#54](https://github.com/nathanmcnulty/azd-maester-containerappjob/issues/54)
  linked to the keyless path and verify remaining legacy scope before closure.
  Viewer #42, #43, #45 and #46 remain independent integration and
  audience/lifecycle work.
- Retain Automation [#34](https://github.com/nathanmcnulty/azd-maester-azureautomation/issues/34),
  DevOps [#30](https://github.com/nathanmcnulty/azd-maester-azuredevops/issues/30)
  and Function [#34](https://github.com/nathanmcnulty/azd-maester-functionapp/issues/34)
  for native host evidence. Catalog [#41](https://github.com/nathanmcnulty/azd-maester/issues/41)
  and [#36](https://github.com/nathanmcnulty/azd-maester/issues/36) retain legacy
  adoption and runtime scope. Prior catalog DevOps reports #12–#15 remain
  legacy investigations.
- Upstream [#2332](https://github.com/maester365/maester/issues/2332) is the
  closed rewrite/contribution announcement. Record it as release history.
  Open a new upstream issue only after reproducing a distinct package defect
  with sanitized evidence and checking existing issues. The known consumer
  JUnit contract change belongs in the host migration.
