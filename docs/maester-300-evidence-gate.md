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

The gate requires a fresh raw NUnit3 file written by Pester in the private
invocation directory. It checks the invocation timestamps, rejects failed
suites and reconciles each executed Pester case by assembly path, expanded
name and disposition. It records the witness SHA-256 before creating the
combined JUnit export. Runs with only native, skipped or excluded cases
cannot satisfy this mixed-profile gate. Native-only completeness requires
separate qualification.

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
package with controlled native and Pester cases. It intercepts authentication
and publication, checks the runner's approved invocation inputs and exercises
the same gate and publication boundary used by the candidate. It checks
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

The explicit `Assert-Maester300OfflineReceipt` function accepts independently
recorded execution and run IDs, time window, source and module pins, enabled
workloads, storage and optional Web App names, and a URI-to-file map for the
downloaded reports. It compares the receipt and downloaded bytes against those
inputs without Azure access or job dispatch. The operator supplies the
acquisition provenance for the local files. Native private destination access
and authenticated acquisition remain rollout requirements.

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
