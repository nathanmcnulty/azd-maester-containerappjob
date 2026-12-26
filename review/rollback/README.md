# Offline Container Apps Job rollback review

This read-only check compares supplied records of the **previous 2.3.0
baseline**. It never discovers a target or changes one. A successful result
is `ConsistentSuppliedEvidence` with `NativeProof`, `ActivationAuthorized`
and `RollbackPerformed` all false. Failure throws. No runtime, deployment or
validation workflow consumes the result. The separate [package
checks](../packaging/README.md) cannot create an approved baseline.

## Trust and inputs

Use an offline Linux x64 checkout of the reviewed source and PowerShell
7.6.6. The owner must supply the tenant and exact job ARM ID, an independent
approval reference and the trusted lowercase SHA-256 of the approved record
out of band. Never derive the trusted pin from an incoming packet. The check
can establish consistency relative to those inputs only. It cannot establish
the approver's identity, freshness, complete collection, or the existence of
a resource. The example records in [Check-Rollback.ps1](Check-Rollback.ps1)
are synthetic. No approved target or approval hash ships here.

```powershell
$selection = @{
  TenantId = $selectedTenant
  JobResourceId = $selectedJob
  ExpectedApprovalSha256 = $trustedApprovalHash
  ApprovalPath = $approvalFile
  DeploymentPath = $deploymentFile
  ObservationPath = $observationFile
}
# For non-ACR only, supply the actual previous ZIP in $selection.PriorZip.
& ./review/rollback/Test-CajRollbackEvidence.ps1 @selection
```

Supply three local UTF-8 JSON objects of at most 256 KiB each. Use the exact
field names and types in `New-Fixture`. These are deliberately narrow
projections of the evidence. Do not include credentials or secret values.
Keep all command tokens, arguments, settings, containers, trigger and registry
configuration. Reject a source that cannot be represented faithfully. In
particular never drop an extra setting, schedule, unresolved reference,
execution or continuation to make a record fit.

* **Deployment** contains tenant, subscription, resource group, environment,
  successful scoped `maester-resources` deployment ID, correlation ID,
  relevant parameters, outputs and the original Ready ownership receipt.
  Decode the two JSON inventory strings in the outputs to arrays without
  changing order. The reader reuses the repository's receipt, ownership
  marker, infrastructure source hash and deployment target checks. Resource
  lookups are restricted to the supplied job and storage objects. The
  resource list must match the reviewed topology including assignment scopes
  and the declared lock option. An assignment ID cannot prove a permission.
* **Observation** carries that tenant and correlation ID, group response (StatusCode and Value), job, storage,
  private runtime container, registry or JSON null and a complete active
  execution list for that job. The only acceptable list is empty. The only
  supported configuration is a quiescent Manual job with the stock system
  identity, single maester container, command, no arguments, default resource
  limits and the exact environment. An absent args list representing no
  arguments is recorded as an empty array. The narrow review covers default
  Graph settings with Exchange, Teams, Azure, mail and web publishing off.
  Other deployments require separate review.
* **Approval** uses `caj-rollback-review.v1`, a review reference, decision
  `ApprovedForOfflineReview`, scope, mode, exact SHA-256 of both supplied
  files, and one baseline containing the prior job, artifact, version,
  production lock hash and [source list](../packaging/source.sha256) hash.
  The complete prior job must match the observation and the stock template.
  A caller cannot transform this review decision into an activation approval.

For **acr**, require the owned registry output and tags, system pull identity,
exact `<login>/maester@sha256:<digest>` and matching prior artifact. A tag
alone is insufficient. Binding the supplied digest to the 2.3.0 source and
lock is an owner attestation. Only independent build provenance and a native
pull can establish image contents. The offline package input ZIP is never
an image digest.

For **nonacr**, require the scoped private runtime container, content-addressed
`bundles/<sha256>.zip`, byte count, hash, original bootstrap image, shell and
base64 loader. Supply the matching local ZIP. The reader checks its bytes
against the reproducible stock ZIP for this source without extracting or
running it. Older source sets require separate review. A matching local file
cannot establish private Blob readback or custody.

## Reproduce locally

In a clean checkout with networking disabled, set HOME, caches and temporary
paths to scratch. Use the verified offline inputs from the package checks.

```powershell
Import-Module ./scripts/Maester-RuntimeFiles.psm1
$stage = New-MaesterRuntimeStaging -PackageDirectory $env:PACKAGES -PowerShellArchive "$env:PACKAGES/powershell-7.6.6-linux-x64.tar.gz"
try {
  $zip = New-MaesterRuntimeBundle -Staging $stage
  & ./review/rollback/Check-Rollback.ps1 -StableZip $zip.Path
} finally {
  Remove-Item -LiteralPath $stage.Path -Recurse -Force
}
```

Use the Python interpreter containing the Azure CLI package to run
`review/rollback/check_context.py` offline. It uses only the CLI's local tar
packer, verifies every Dockerfile COPY input byte-for-byte, and rejects either
review directory in the source archive. No upload, build or Docker service
is used. Keep the existing Manual preflight, independent identification,
owner and permission review, candidate pull, private readback, same-job
rollback, evidence and applicability gates in force. This review cannot
satisfy them.
