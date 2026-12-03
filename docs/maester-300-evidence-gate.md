# Maester 3.0.0 Container Apps Job evidence gate

The checked-in lock and deployment entry points select Maester 2.3.0. The
3.0.0 branch requires the explicit runner switch `-EnableMaester300Evidence`
and a separately staged lock and immutable runtime containing the exact
reviewed 3.0.0 package. The bundled launcher accepts the switch on an
explicit invocation. For a pre-authentication import check, pass
`-ValidateRuntimeOnly -EnableMaester300Evidence` in that order. Running the switch with the 2.3.0 lock fails before
authentication. The 3.0.0 candidate disables pack loading, custom suites,
configuration drift and inline mail. It uses the existing managed-identity
connection and publication code. The candidate receipt has its own kind,
`MaesterContainer300Assessment`. The existing production job validator
continues to qualify the 2.3.0 receipt.

The gate follows the typed row and counter reconciliation from Function App
#51 and the JUnit projection exercised in Azure DevOps #46. The runner passes an
explicit config with a fresh run ID. The gate matches the ID and non-dry-run
identity in the single pass-through result, JSON export, and compressed data
inside the HTML. It reconciles all seven counters, compares row identities,
outcomes and reasons, and checks the JUnit export against the typed rows.
Maester omits `NotRun` rows from JUnit and can represent native execution errors
as JUnit skips. A typed error, PowerShell error record, unexecuted assessment,
or contradictory or malformed evidence stops publication. Policy findings can
produce a completed assessment. The receipt records hashes of the checked
HTML, JSON and JUnit.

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
the same gate and publication boundary used by the candidate. This change can
be reviewed and run independently of merging #68.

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
  coverage, managed identity, required application roles, optional workload
  connections, artifact readback and candidate receipt consumer. Review the
  full 3.0.0 coverage and permission delta before changing any grants.
- **Rollback.** Record the verified 2.3.0 image and bundle digests and their
  lock/configuration tuple. Rehearse switching a qualified manual target
  back to those artifacts, restoring the production runner parameters, and
  obtaining a fresh 2.3.0 receipt and verified publication.
