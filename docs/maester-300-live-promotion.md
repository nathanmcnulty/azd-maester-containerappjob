# Maester 3.0.0 Container Apps Job Live-Promotion Candidate

## Candidate Pin and Reused Qualification Basis

This candidate deliberately pins **Maester `3.0.0`** in `runtime-packages.lock.json` with the verified PowerShell Gallery package digest:

- Package: `Maester` `3.0.0` (stable, non-prerelease)
- Verified SHA-256: `56803c2bfe4091dd25f9a3e2be5b946805ddc8794d08c24c9835b096ef663c10`
- Runtime host: PowerShell `7.6.6` / .NET `10` Linux x64 (`DDBC4A2D113BBD46D283CFEDCBCD117A70CAEFD7673F41F2B4E0000BADF103BC`)

Rather than reimplementing qualification or evidence gates, this branch integrates the reviewed exact commits from:

- **PR #68** (`7fadb4dca5f9b8857947032d098a74a2ee8eba38`) — deterministic offline bundle assembly, verified bundled engine execution, and Maester 3.0.0 native/Pester/missing-Pester pilot qualification (`tests/Invoke-Maester300Pilot.ps1`).
- **PR #69** (`4f3edd88aa90910dd62657f9b8869d03a626d72b`) — typed result/counter reconciliation, exact JSON/HTML/JUnit artifact binding, pinned `ReportTemplate.html` verification, verified HTML snapshot publication, and `MaesterContainer300Assessment` receipt emission (`tests/Invoke-Maester300EvidenceQualification.ps1`).

## Normal `azd` Entry, Consent Boundary, and Rollback to 2.3.0

- **Normal `azd` entry**: Both ACR (`Dockerfile` `CMD ["/bin/sh", "/opt/maester/Start-MaesterContainerJob.sh", "acr"]`) and non-ACR (`scripts/Start-MaesterRuntimeBootstrap.sh`) run the Maester 3.0.0 evidence-gated path automatically when `runtime-packages.lock.json` pins `Maester 3.0.0` with the exact reviewed SHA-256. No manual CLI switches are required; `-EnableMaester300Evidence` remains supported and still fails closed if invoked against a `2.3.0` lock.
- **Receipt consumer**: `Assert-MaesterValidationReceipt` (`scripts/Maester.AssessmentEvidence.psm1`) and `scripts/Invoke-JobValidation.ps1` validate `MaesterContainer300Assessment` receipts (including `RunId`, `Counts`, `ReportSha256`, `JsonSha256`, `JunitSha256`, and disabled inline mail) when `3.0.0` is locked, and continue to validate `MaesterContainerAssessment` receipts when `2.3.0` is locked.
- **Consent and permissions**: Vendored `maester-azd-hooks` `3.1.1` (`def75ea1d03636ebae234c5e0b9c0fda25f0f9bf`) and `graph-delegated-authentication` `1.1.0` (`552ade2f0267e6872bd681f9a1d8a67ac72d055b`) remain untouched. Setup still requires explicit read-only planning and exact plan-hash approval (`-Apply -ApprovedPlanHash` or interactive confirmation). No silent Graph or Azure RBAC grant expansion is introduced; the 3.0 permission delta (`AccessReview.Read.All`, `DeviceManagementApps.Read.All` vs 2.3 host `Policy.Read.DeviceConfiguration`, `Sites.Read.All`) remains a review input for live validation.
- **Safe offline rollback to `2.3.0`**: Reverting the `Maester` entry in `runtime-packages.lock.json` to `2.3.0` (`95F720822D04271F5E15F4665BC017111DC72E17B97E5D0525CB4EC2FF5BD0B0`) restores the `2.3.0` runner path and `MaesterContainerAssessment` receipt contract without code changes.

## Live Lab Validation Plan (`sub-patriot-lab`)

> **Execution status:** Deferred to the coordinator after independent Astra exact-head review and an exclusive lab check. No Azure or tenant writes were performed in this turn. Read-only Azure CLI check confirmed `sub-patriot-lab` (`43babb60-9e73-4dc8-b769-4401c01aad73`, tenant `847b5907-ca15-40f4-b171-eb18619dbfab`) is `Enabled` and active.

1. **Exclusive Lab Check & Read-Only Workload Selection**
   - Confirm active subscription/tenant (`az account show`) matches `sub-patriot-lab` (`43babb60-9e73-4dc8-b769-4401c01aad73`) / tenant `847b5907-ca15-40f4-b171-eb18619dbfab` and no conflicting live Maester lab run is active.
   - Select an isolated temporary `azd` environment (e.g., `maester300-lab-<stamp>`) with `JOB_TRIGGER_TYPE=Manual`, `INCLUDE_EXCHANGE=false`, `INCLUDE_TEAMS=false`, `INCLUDE_AZURE=false`, `INCLUDE_MAIL_SEND=false`, `INCLUDE_REPORT_SETTINGS_WRITE=false`, `MAIL_RECIPIENT=""`, and `MAESTER_REQUIRE_NO_MAIL=true`.
   - Test both delivery modes cleanly: non-ACR keyless bundle (`INCLUDE_ACR=false`) and ACR digest-pinned image (`INCLUDE_ACR=true`), with private Blob destinations (`archive`, `latest`) and optional private EasyAuth Web App (`INCLUDE_WEB_APP`).
2. **Managed Identity & Scoped Permissions (Plan-Then-Approve)**
   - Run normal `azd up` (or `azd provision` + `scripts/Setup-PostDeploy.ps1` plan-only first) and inspect the emitted `DeploymentSetupAccess` JSON plan and `planHash`.
   - Confirm only the deployment's system-assigned managed identity is targeted, Graph roles match the reviewed profile (`Minimal` or `Full`, read-only, zero write/MailSend grants), Storage Blob Data Contributor/Reader roles are scoped strictly to the deployment storage account/containers, and no existing unrelated grants are altered.
   - Approve the exact `planHash` explicitly.
3. **ACR Image / Non-ACR Bundle Build & Readback Verification**
   - **Non-ACR**: Verify `Publish-MaesterRuntimeFiles` uploads `bundles/<sha256>.zip` to the private `runtime` container with `If-None-Match: *`, verifies exact SHA-256 readback, and updates the job env to that exact bundle digest. Confirm storage account has `allowSharedKeyAccess=false`.
   - **ACR**: Run `scripts/Build-MaesterImage.ps1`, record the exact pushed image digest (`<acr>.azurecr.io/maester@sha256:...`), verify `Test-ContainerRuntime.ps1` and `Start-MaesterContainerJob.sh acr -ValidateRuntimeOnly` against the built image, and confirm the Container App Job template references the immutable `@sha256:` digest.
4. **Native Run Evidence & Private Report Destinations Readback**
   - Execute `scripts/Invoke-JobValidation.ps1 -RequireNoMail -PassThru` against the deployed job.
   - Confirm execution succeeds and `Assert-MaesterValidationReceipt` validates `validation-receipts/<executionName>.json` with `Kind: MaesterContainer300Assessment`, `Runtime.PowerShell: 7.6.6`, `Runtime.Modules.Maester: 3.0.0`, `Source.RunnerSha256`/`GateSha256`/`PackageLockSha256` matching this commit, `Assessment.Counts.ErrorCount == 0`, executed controls > 0, and non-empty 64-hex `ReportSha256`, `JsonSha256`, `JunitSha256`.
   - Read back the private `archive/maester-report-*.html.gz` (decompressed), `latest/latest.html`, and (if enabled) Web App `index.html` using authenticated operator credentials and verify all byte SHA-256 digests equal `Assessment.ReportSha256`.
5. **Idempotent Rerun Verification**
   - Trigger a second execution via `scripts/Invoke-JobValidation.ps1 -RequireNoMail -PassThru`.
   - Confirm a fresh execution name, fresh `Assessment.RunId`, fresh receipt at `validation-receipts/<executionName-2>.json`, and updated `latest.html` matching the second receipt's `ReportSha256` without duplicating grants or breaking storage state.
6. **Live Rollback Rehearsal to `2.3.0`**
   - Record the verified `3.0.0` image/bundle digest and receipt.
   - Switch the isolated lab job back to the verified `2.3.0` lock/image/bundle tuple (`Maester 2.3.0`, SHA-256 `95F720822D04271F5E15F4665BC017111DC72E17B97E5D0525CB4EC2FF5BD0B0`), run `scripts/Invoke-JobValidation.ps1 -RequireNoMail -PassThru`, and verify a fresh `MaesterContainerAssessment` receipt (`Runtime.Modules.Maester: 2.3.0`) and verified report publication.
7. **Exact Cleanup Verification**
   - Run `azd down --force --purge` (driving `Run-AzdPreDown.ps1` and `Run-AzdPostDown.ps1` with explicit cleanup plan approval) and confirm owned Entra app/SP/grants, RBAC assignments, and the temporary resource group are completely removed with zero lingering lab resources.

## Sibling Repository Dependency Reconciliation (Read-Only Snapshot)

Observed read-only on `2026-12-06` via GitHub API / `gh`:

| Repository | Current `main` | Relevant Open Draft PRs for Maester 3.0.0 / Dependencies |
| --- | --- | --- |
| `azd-maester-containerappjob` (this repo) | `947aa00` (PR #66 custom packages) | `#68` (`7fadb4dca5` offline 3.0.0 pilot, reused here), `#69` (`4f3edd88aa` 3.0.0 evidence gate, reused here); note `#67` Dependabot `dotnet/runtime-deps` bump is separate. |
| `azd-maester-functionapp` | `5d64da0d` | `#51` (`f4902d6d4e`) offline Maester 3.0.0 qualification; `#48` scalar-user discovery, `#47` native validation admission, `#46` validation ownership, `#45` inspectable packages, `#44` owned lifecycle, `#43` Maester 2.3.0 consent. |
| `azd-maester-azureautomation` | `dacb7dd4` | `#55` (`1fd46fda3c`) offline Maester 3.0.0 qualification; `#52` What-If/quota, `#51` rollback runtime targets, `#50` owned lifecycle, `#49` Maester 2.3.0 consent, `#48` assessment evidence. |
| `azd-maester-azuredevops` | `74cb3775` | `#46` (`856ae0a525`) offline Maester 3.0.0 qualification; `#39` owned lifecycle, `#36` Maester 2.3.0 federated consent. |
| `azd-maester` (retained catalog) | `04706057` | `#52` (`964c0e3927`) Maester 3.0.0 password-addition coverage, `#51` (`15d43f0dff`) upstream release tracking, `#49` reject emitted assessment errors, `#43`/`#42` retained 2.3.0 boundaries. |

Sibling promotions can follow the same pattern independently once each repo reconciles its prerequisite `2.3.0`/lifecycle/evidence PRs on its own `main`.
