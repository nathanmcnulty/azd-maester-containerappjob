# Maester 3.0.0 Container Apps Job evidence gate

The checked-in lock and deployment entry points select Maester 2.3.0. The
3.0.0 branch requires the explicit runner switch `-EnableMaester300Evidence`
and a separately staged lock and immutable runtime containing the exact
reviewed 3.0.0 package. The bundled launcher accepts the switch on an
explicit invocation. For a pre-authentication import check, pass
`-ValidateRuntimeOnly -EnableMaester300Evidence` in that order. Running the switch with the 2.3.0 lock fails before
authentication. The 3.0.0 candidate disables pack loading, custom suites,
configuration drift and optional mail. It uses the existing managed-identity
connection and publication code. The candidate receipt has its own kind,
`MaesterContainer300Assessment`. The existing production job validator
continues to qualify the 2.3.0 receipt.

The gate follows the typed row and counter reconciliation from Function App
#51 and the JUnit projection exercised in Azure DevOps #46. The runner passes an
explicit config with a fresh run ID. The gate validates the typed result's
run ID, schema, catalog, non-dry-run status, overall result, tenant and
output paths. It reconciles all seven counters against the rows. A tenant
must agree with any recorded Maester tenant context and with the available
Graph, Azure and explicit `AZURE_TENANT_ID` context.

## Candidate profile pending independent review

The manual pilot writes a single repository-owned Pester case, `CAJ.3001`,
to `profile/Custom/Pilot.Tests.ps1` in its private directory. The case checks
the loaded Maester version and the SHA-256 digests of
`Maester.TestCatalog.json` and `assets/ReportTemplate.html`. The runner and
gate bind the case file before execution and at validation to SHA-256
`616EF93E4F5BE810E4734623CAA51EFD1C660AD387F8EF316CE951F6D514D9EF`.
The gate requires exactly one passing Pester row with the expected ID, name,
source and file. This check witnesses the local package and Pester engine.
Only native workload controls contribute to tenant coverage.

The gate requires a fresh raw NUnit3 file written by Pester in the private
invocation directory. It checks the invocation timestamps, rejects failed
suites and reconciles each executed Pester case by assembly path, expanded
name and disposition. It records the witness SHA-256 before creating the
combined JUnit export. Runs with only native, skipped or excluded cases
cannot satisfy this mixed-profile gate. Native-only completeness requires
separate qualification.

The pinned catalog has 914 native controls. Graph is always in scope.
Azure, Teams and Exchange follow the existing flags. Exchange enables both
Exchange Online and Security & Compliance. A control needs every declared
service enabled, even when storage has already established Azure context.
The caller excludes controls with disabled or unsupported dependencies and
controls without a declared service, including drift, through `ExcludeTestId`.
It leaves `TestId` unset to preserve Preview and LongRunning defaults.

Following [Azure DevOps #65](https://github.com/nathanmcnulty/azd-maester-azuredevops/tree/eabe204993a57b65f1fd0c222ca6853764681a5a),
the runner observes the pinned native planner and family expansion within
the invocation. It retains a transient record of the run ID, decisions,
provenance and expanded IDs. It checks every catalog decision and consumes
every returned native row exactly once. Only the expected exclusions and
defaults may be `NotRun`. An empty family needs an observed `NoInstances`
marker. All other selected controls and children must pass or fail as policy
evaluations. Incomplete discovery, missing licenses, configuration skips,
service failures and unexpected membership block the success receipt.
Changes to the engine internals or the profile require fresh qualification.

## Report integrity

The gate compares the JSON and HTML bytes against the pinned 3.0.0 exports
of that same result. The unredacted single-tenant report uses a
digest-pinned template with exactly one data element. Maester substitutes a
Base64 gzip payload at that element, and the renderer reads its text with
`getElementById`. Byte agreement binds the renderer and the complete payload
without interpreting the submitted markup or scripts. The candidate accepts
the single-tenant report without attachments. The pinned JUnit writer runs
in the original Maester session after the raw witness passes and preserves
its case duration rounding, message fallbacks and native Investigate
projection.

The gate compares exact JSON bytes before classifying operational row
evidence. Matching bytes still require healthy Native diagnostics and
state-appropriate Pester error records. A reported pass cannot coexist
with a failed policy row or a raw Pester assertion failure. A typed
error, PowerShell error record, unexecuted assessment, or artifact
mismatch stops publication. Policy findings can produce a completed
assessment. The receipt records hashes of the checked HTML, JSON and JUnit.

## Offline reproduction

Use the local artifacts and package digests from Container Apps Job #68
at `7fadb4dca5f9b8857947032d098a74a2ee8eba38`. The qualification script stages
its own temporary lock and verifies the packages through the repository
installer. Run it on Linux x64 with PowerShell 7.6 or later and network
access disabled.

```sh
pwsh -NoProfile -NonInteractive -File tests/Invoke-Maester300EvidenceQualification.ps1 \
  -PackageDirectory /path/to/offline-artifacts
```

The fixture runs the verified PowerShell 7.6.6 binary and the Maester 3.0.0
package. The profile fixture uses the caller's actual path, exclusions, native
planner, expansions, Pester and report writers. It supplies local contexts,
synthetic licenses and Graph responses, and replaces unrelated control
bodies with passing functions in memory. MT.1068, MT.1069, MT.1070 and
the MT.1024 and MT.1059 families use locked implementations. All provider
and publication boundaries are simulated. Only malformed-evidence probes
use a separate suite with built-ins disabled. The profile fixture regenerates
matching typed, JSON and HTML results for membership mutations while keeping
the raw witness intact. It checks
both a mixed run and a clean run with executed passes. Stale and altered
artifacts, including an earlier duplicate data element and JUnit with
matching case names and counts, must produce zero uploads. For the mixed
run, the archived, latest and web report bytes must match the receipt's HTML
digest. This change can be reviewed and run independently of merging #68.

- [Container Apps Job #68 at the reviewed head](https://github.com/nathanmcnulty/azd-maester-containerappjob/tree/7fadb4dca5f9b8857947032d098a74a2ee8eba38)
- [Function App #51 at the reviewed head](https://github.com/nathanmcnulty/azd-maester-functionapp/tree/f4902d6d4ee8295503f8176cb2a40b7c3cb11837)
- [Azure DevOps #46](https://github.com/nathanmcnulty/azd-maester-azuredevops/pull/46)

The candidate requires executed native MT.1068 and MT.1069 and at least one
executed singleton native control for each enabled workload. The Exchange
option requires both Exchange Online and Security & Compliance coverage. A passed or failed policy evaluation counts as executed.
The pinned catalog binds each qualifying control to its origin and script file;
the exact exported JSON must agree with the typed rows before coverage is
accepted. The mixed profile still requires the independent Pester witness.

Before writing a candidate success receipt, the runner reads the execution-
and invocation-specific archive, latest HTML, and configured Web App SCM file
using its existing tokens and compares decoded bytes to the verified HTML
SHA-256. An unreadable or changed destination prevents a success receipt.
A failed readback can leave report writes in place. The candidate receipt
records the coverage and exact readback destinations.

## What the offline receipt establishes

Run `Assert-Maester300OfflineReceipt` on PowerShell 7.6 / .NET 10 with
independently recorded execution and run IDs, time window, source and module
pins, enabled workloads, storage and optional Web App names, and a URI-to-file
map. The reader verifies all destination digests, including the decoded
archive, and parses the same latest HTML bytes it hashed. It restores the
locked template placeholder and checks the entire template digest before
decoding the one gzip/base64 payload. The HTML and expanded JSON each have
a 32 MiB limit. The reader executes no HTML or scripts.

The result must agree with the run, timing, reported module versions, pilot
path and NUnit3 settings. The reader recounts all seven counters and
reconciles the overall result, the passing CAJ.3001 row, each core result
and every enabled workload tally. Error and Investigate rows cannot satisfy
this profile. The total varies with family expansion.

### Automatic exclusions and connection state

For a normal isolated job the reader expects disconnected Active Directory
(AD). The locked engine then emits exactly `Preview`, `LongRunning`, `AD` in
that order. Use `-ExpectedActiveDirectoryConnected` only for a separately
established connected context, which emits exactly `Preview`, `LongRunning`.
Never select the expectation by inspecting the received report. This switch
only checks an offline claim. It cannot connect AD or enable any AD test.

The boolean `TenantContext.Services.ActiveDirectory`, reported selection and
Pester exclusions must agree with that expectation. Graph and each enabled
service must appear connected. Other connected services do not expand scope.
The base Maester config has no explicit selectors, and the pilot has no other
Pester filters. At execution the observer also checks the planner's automatic
and effective exclusion lists and connection state. Both the caller's original
ID list and the resolved list must match the exact workload exclusions before
accepting any native results.

AD tests remain excluded by ID in **both** contexts. An AD tag never excuses a
missing control or changes the expected reason. The offline reader still
requires the same pinned inventory. Rehashing altered HTML and all downloaded
copies cannot legitimize reduced membership. The connection fields are claims
and cannot independently prove the actual session state.

For each of the eight flag combinations the locked qualification derives a
SHA-256 digest from the 914 catalog entries. Each entry is a compact JSON
array of ID, source, script file, lifecycle, family flag, disposition and
ordered service list. The entries are sorted ordinally, joined with LF and
encoded as UTF-8 without a trailing LF. The reader reconstructs that inventory
from the report. It retains each default or exclusion reason and represents
executions and valid empty markers as `Run`. Siblings must agree on their
parent's catalog entry. A family may contain children or one empty marker.

The HTML omits raw error records and the transient planner and expansion
observations. It cannot establish whether discovery returned every child,
whether an empty family was genuinely empty, or whether the Pester file was
executed. The reader checks the format of the JSON, JUnit and raw NUnit3
digests. Recomputing them requires the original artifacts. The receipt and
reports alone cannot authenticate their origin, job identity, runtime or
publication. Independent private acquisition, execution evidence and the
native approval gates remain required.

## Remaining qualification

- **ACR and runtime delivery.** Build and smoke-test the candidate ACR
  image by digest. Record its base and OS package inventory. Verify the
  non-ACR candidate bundle and authenticated readback independently, then
  qualify activation and pull from the actual native job host.
- **Native assessment and publication.** In a separately authorized manual
  run with private test destinations, verify a real execution's catalog
  coverage, managed identity, required application roles, optional workload
  connections, artifact readback and candidate receipt consumer. Review the
  full 3.0.0 coverage and permission delta before changing any grants.
- **Rollback.** Record the verified 2.3.0 image and bundle digests and their
  lock/configuration tuple. Rehearse switching a qualified manual target
  back to those artifacts, restoring the production runner parameters, and
  obtaining a fresh 2.3.0 receipt and verified publication.
