# Maester 3.0.0 Container Apps Job evidence gate

The checked-in `runtime-packages.lock.json` pins **Maester `3.0.0`** (`56803C2BFE4091DD25F9A3E2BE5B946805DDC8794D08C24C9835B096EF663C10`),
so normal ACR and non-ACR entry points select the 3.0.0 evidence-gated path automatically without manual switches.
The explicit runner switch `-EnableMaester300Evidence` remains supported and fails closed before authentication if
invoked against a `2.3.0` lock. For a pre-authentication import check, pass `-ValidateRuntimeOnly` (or
`-ValidateRuntimeOnly -EnableMaester300Evidence` in that order). The 3.0.0 candidate disables pack loading,
custom suites, configuration drift, and optional mail; incompatible `2.3.0` configurations (`MAIL_RECIPIENT`,
`INCLUDE_MAIL_SEND=true`, custom tests, or approved drift) are blocked before ARM provisioning, consent planning,
image build, validation, and runtime authentication (`scripts/Maester-RuntimeCompatibility.psm1`). Existing
deployments requiring those features must retain or roll back `Maester` in `runtime-packages.lock.json` to `2.3.0`
(`95F720822D04271F5E15F4665BC017111DC72E17B97E5D0525CB4EC2FF5BD0B0`). The candidate uses the existing
managed-identity connection and publication code, emits receipt kind `MaesterContainer300Assessment` (including
verified native core controls `MT.1068` and `MT.1069` from `Source = 'Maester'`), and `scripts/Invoke-JobValidation.ps1`
validates `MaesterContainer300Assessment` when `3.0.0` is locked or `MaesterContainerAssessment` when `2.3.0` is locked.

The gate follows the typed row and counter reconciliation from Function App
#51 and the JUnit projection exercised in Azure DevOps #46. The runner passes an
explicit config with a fresh run ID. The gate validates the typed result's
run ID, schema, catalog, non-dry-run status, overall result, tenant and
output paths. It reconciles all seven counters against the rows. A tenant
must agree with any recorded Maester tenant context and with the available
Graph, Azure and explicit `AZURE_TENANT_ID` context.

Pester produces a raw NUnit3 witness in the new private run directory. The
gate binds its times to the invocation and reconciles each raw Pester case by
assembly path, expanded test name, and disposition. It requires an executed
pass or policy assertion, rejects failed suites before publication, and records
the witness SHA-256. A native-only, skipped-only, or excluded-only run cannot
qualify under this mixed profile. Maester's combined
JUnit export is generated only after the raw witness passes because converted
rows can omit failed discovery. The gate compares JSON and HTML bytes against
the pinned 3.0.0 exports of the same result. The unredacted single-tenant report uses a
digest-pinned template with exactly one data element. Maester substitutes a
Base64 gzip payload at that element, and the renderer reads its text with
`getElementById`. Byte agreement binds the renderer and the complete payload
without interpreting the submitted markup or scripts. The candidate accepts
the single-tenant report without attachments. The pinned JUnit writer runs
again in the original Maester session and preserves its case duration
rounding, message fallbacks and native Investigate projection.

A typed error, PowerShell error record, unexecuted assessment, or artifact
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
both a mixed run and a clean run with executed passes. It checks that a skipped-only
run and count-preserving substitutions of case names or dispositions block
publication. Stale and altered
artifacts, including an earlier duplicate data element and JUnit with
matching case names and counts, must produce zero uploads. For the mixed
run, the archived, latest and web report bytes must match the receipt's HTML
digest. This change can be reviewed and run independently of merging #68.

- [Container Apps Job #68 at the reviewed head](https://github.com/nathanmcnulty/azd-maester-containerappjob/tree/7fadb4dca5f9b8857947032d098a74a2ee8eba38)
- [Function App #51 at the reviewed head](https://github.com/nathanmcnulty/azd-maester-functionapp/tree/f4902d6d4ee8295503f8176cb2a40b7c3cb11837)
- [Azure DevOps #46](https://github.com/nathanmcnulty/azd-maester-azuredevops/pull/46)

## Remaining qualification

- **ACR and runtime delivery.** Build and smoke-test the candidate ACR
  image by digest. Record its base and OS package inventory. Verify the
  non-ACR candidate bundle and authenticated readback independently, then
  qualify activation and pull from the actual native job host.
- **Native assessment and publication.** In a separately authorized manual
  run with private test destinations, verify a real execution's catalog
  coverage against expected native instance IDs and executed dispositions,
  managed identity, required application roles, optional workload
  connections, artifact readback and candidate receipt consumer. Review the
  full 3.0.0 coverage and permission delta before changing any grants.
- **Rollback.** Record the verified 2.3.0 image and bundle digests and their
  lock/configuration tuple. Rehearse switching a qualified manual target
  back to those artifacts, restoring the production runner parameters, and
  obtaining a fresh 2.3.0 receipt and verified publication.
