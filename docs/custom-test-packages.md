# Reviewed custom test packages

The Container App Job uses locked Maester 3.0.0 and Pester 6.3.0 on Linux x64 with PowerShell 7.6.6. Ordinary ACR and non-ACR launches run the built-in assessment and ignore ambient package files and environment variables. This local package flow follows the [merged Core design](https://github.com/nathanmcnulty/azd-maester/blob/829bdd736c28cba702be6c750246e211ee78f2ee/docs/custom-tests-design.md). [Container issue #41](https://github.com/nathanmcnulty/azd-maester-containerappjob/issues/41)

Custom tests and their helpers run as trusted PowerShell with the job's managed identity and process privileges. A hash identifies reviewed bytes. Review every script and Markdown dependency, the exact source commit, service permissions, and the report data the package can emit before approving that hash.

## Build and review

Export a deliberately selected directory from the reviewed Git commit. Include nested `.Tests.ps1` files, `.ps1` or `.psm1` helpers, and `.md` dependencies. Use ordinary files with ASCII relative paths and no links. Declare each test once in its owning test file using a literal `CUSTOM.<PACKAGE-ID>.<CASE-ID>: Test title` name. Avoid dynamically generated declarations or multiple Pester cases for the same ID. Resolve reviewed dependencies relative to `$PSScriptRoot`.

```powershell
Describe 'Example checks' {
  It 'CUSTOM.EXAMPLE.1: Inert arithmetic check' { 6 * 7 | Should -Be 42 }
}
```

```powershell
Import-Module ./scripts/Maester.CustomTests.psm1 -Force
$options = @{
  SourcePath = $reviewedSourceDirectory
  Destination = $newPackageDirectory
  PackageId = 'EXAMPLE'
  SourceRepository = $sourceRepository
  SourceRevision = $fullGitCommit
  TenantId = $expectedTenantId
  SubscriptionId = $expectedSubscriptionId
  PermissionRequirements = @()
  PermissionGaps = @()
}
$built = New-MaesterCustomPackage @options
```

The builder records the supplied repository and immutable revision. The reviewer verifies that the selected files match that revision. The two output files are `manifest.json` and `package.zip`. The manifest uses schema 2 and binds the host kind, tenant, subscription, source, runtime versions, archive hash and length, and a closed inventory of file hashes, lengths, and test IDs. Limits are 128 KiB for the manifest, 8 MiB for the ZIP, 16 MiB for extracted bytes, 1 MiB per file, and 128 each for files and test IDs.

Record the package's service permission needs in `PermissionRequirements` and unresolved requirements in `PermissionGaps`. Any unresolved gap prevents staging and execution. This metadata triggers no grants or permission discovery. Rebuild and obtain fresh approval with Maester 3.0.0 and Pester 6.3.0. Only Pester-format custom cases are accepted.

Verify with the separately approved manifest SHA-256. Keep the approved digest separate from the package directory. Recomputing it from an incoming manifest and trusting that value would let the package approve itself.

```powershell
$verified = Read-MaesterCustomPackage -PackageRoot $newPackageDirectory -ManifestSha256 $approvedManifestSha256
$verified.Manifest
```

## Include in a digest-pinned image

Use a reviewed digest-pinned ACR runtime image built from this version of the repository.

```powershell
$imageOptions = @{
  PackageRoot = $newPackageDirectory
  ManifestSha256 = $approvedManifestSha256
  BaseImage = $reviewedRuntimeImageDigestReference
  Destination = $newBuildContext
}
$context = ./scripts/New-MaesterCustomImageContext.ps1 @imageOptions
```

The private build context contains a Dockerfile and the two verified files. Build it under your authorized image process and record the resulting image digest. The existing Container App Job template overrides the image's default command, so an independently authorized rollout must select **both** the derived image by digest and the exact `$context.JobCommand` as the container command. Existing azd hooks and `Build-MaesterImage.ps1` continue to deploy the baseline. The non-ACR publisher and bootstrap continue delivering the locked runtime without a custom-package transport.

An explicitly managed local invocation can use `-EnableCustomTests -CustomPackageRoot <local-directory> -CustomManifestSha256 <approved-hash>`. Verification precedes authentication. The runner checks the Graph tenant and Azure tenant/subscription against the manifest before discovery. Runtime-only diagnostics and approved drift are separate modes. Custom mode requires an empty `MAIL_RECIPIENT` because mail delivery is outside the approved custom-mode contract.

## Assessment and rollback

The runner stages the approved files under `Custom/` in a private directory and invokes them alongside the locked built-in catalog. It validates that each custom result is a Pester row with an exact approved ID and source file. A separate raw NUnit3 witness detects Pester discovery failures. Runtime failures and unexpected, missing, or duplicate custom results block report publication. Ordinary assertion failures remain findings. The private run directory is cleaned up on success and failure.

The private execution receipt adds `CustomTests` with source and package identity, manifest and archive SHA-256, a target fingerprint, discovered IDs and states, and the IDs and count with states other than Skipped or NotRun. The manifest hash commits to the file inventory. The existing report and publication evidence stays in its existing fields. The baseline receipt checker continues to accept baseline receipts only.

Rollback selects a verified Maester 3.0.0 image digest and approved schema 2 manifest hash, or restores the 3.0.0 baseline image and command. It needs no changes to report history, Blob ownership, schedules, or permissions. Offline validation exercises inert code. Running a real package remains a separate approval for the exact package and deployment target.
