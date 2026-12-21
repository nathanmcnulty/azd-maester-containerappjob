# Maester 3.0.0 Container Apps Job Live-Promotion Candidate

## Candidate Pin and Reused Qualification Basis

This candidate deliberately pins **Maester `3.0.0`** in `runtime-packages.lock.json` with the verified PowerShell Gallery package digest:

- Package: `Maester` `3.0.0` (stable, non-prerelease)
- Verified SHA-256: `56803c2bfe4091dd25f9a3e2be5b946805ddc8794d08c24c9835b096ef663c10`
- Runtime host: PowerShell `7.6.6` / .NET `10` Linux x64 (`DDBC4A2D113BBD46D283CFEDCBCD117A70CAEFD7673F41F2B4E0000BADF103BC`)

Rather than reimplementing qualification or evidence gates, this branch integrates the reviewed exact commits from:

- **PR #68** (`7fadb4dca5f9b8857947032d098a74a2ee8eba38`) — deterministic offline bundle assembly, verified bundled engine execution, and Maester 3.0.0 native/Pester/missing-Pester pilot qualification (`tests/Invoke-Maester300Pilot.ps1`).
- **PR #69** (`4f3edd88aa90910dd62657f9b8869d03a626d72b`) — typed result/counter reconciliation, exact JSON/HTML/JUnit artifact binding, pinned `ReportTemplate.html` verification, verified HTML snapshot publication, and `MaesterContainer300Assessment` receipt emission (`tests/Invoke-Maester300EvidenceQualification.ps1`).

## Normal `azd` Entry, Compatibility Guard, Core Controls, and Rollback to 2.3.0

- **Normal `azd` entry**: Both ACR (`Dockerfile` `CMD ["/bin/sh", "/opt/maester/Start-MaesterContainerJob.sh", "acr"]`) and non-ACR (`scripts/Start-MaesterRuntimeBootstrap.sh`) run the Maester 3.0.0 evidence-gated path automatically when `runtime-packages.lock.json` pins `Maester 3.0.0` with the exact reviewed SHA-256. No manual CLI switches are required; `-EnableMaester300Evidence` remains supported and still fails closed if invoked against a `2.3.0` lock.
- **Pre-provision / pre-consent / pre-activation compatibility guard (`scripts/Maester-RuntimeCompatibility.psm1`)**: Existing configurations that rely on optional mail (`MAIL_RECIPIENT`, `INCLUDE_MAIL_SEND=true`), custom test packages (`-EnableCustomTests`), or approved drift (`-EnableApprovedDrift`) are **not** supported on Maester 3.0.0. `Run-AzdPreProvision.ps1`, `Setup-PostDeploy.ps1`, `Build-MaesterImage.ps1`, `Invoke-JobValidation.ps1`, and `Invoke-MaesterContainerJob.ps1` fail closed **before** ARM provisioning, Graph sign-in/consent, image build, job activation, or runtime authentication (`compatibility.v3.incompatibleConfiguration` / `validation.mailMustBeDisabled` / `assessment.v3.incompatibleOptions`). No silent downgrade occurs; affected environments must retain or roll back `Maester` in `runtime-packages.lock.json` to `2.3.0` (`95F720822D04271F5E15F4665BC017111DC72E17B97E5D0525CB4EC2FF5BD0B0`).
- **Core control binding**: `Get-Maester300AssessmentEvidence` and `Assert-MaesterValidationReceipt` bind `MaesterContainer300Assessment` to the reviewed core native controls `MT.1068` (`tests/maester/entra/Test.MT.1068.ps1`) and `MT.1069` (`tests/maester/entra/Test.MT.1069.ps1`) with `Format = 'Native'`, `Source = 'Maester'`, and `Passed`/`Failed` outcome, preventing partial assessments from qualifying.
- **Receipt consumer**: `Assert-MaesterValidationReceipt` (`scripts/Maester.AssessmentEvidence.psm1`) and `scripts/Invoke-JobValidation.ps1` validate `MaesterContainer300Assessment` receipts (including `CoreCases`, `RunId`, `Counts`, `ReportSha256`, `JsonSha256`, `JunitSha256`, `PesterEngineSha256`, and disabled optional mail) when `3.0.0` is locked, and continue to validate `MaesterContainerAssessment` receipts when `2.3.0` is locked.
- **Safe offline rollback to `2.3.0`**: Reverting the `Maester` entry in `runtime-packages.lock.json` to `2.3.0` (`95F720822D04271F5E15F4665BC017111DC72E17B97E5D0525CB4EC2FF5BD0B0`) restores the `2.3.0` runner path, `2.3.0` feature compatibility (optional mail, custom tests, approved drift), and `MaesterContainerAssessment` receipt contract without code changes.

## Graph Application-Role Profile Mapping and Grant Accounting

This branch pins `maester-azd-hooks` `3.1.2` to the reviewed Reference source commit [`b0214dc8`](https://github.com/nathanmcnulty/azd-reference/commit/b0214dc85197983f67524a69aab8d225a56eadac) for the pilot. The patch requires exact azd environment identity for the named environment, process environment, and ownership receipt while preserving case-insensitive ARM ID matching. Production component distribution requires separate [signed release acceptance](https://github.com/nathanmcnulty/azd-reference/blob/main/docs/component-releases.md). The Graph coordinator remains pinned to `graph-delegated-authentication` `1.1.0` (`552ade2f0267e6872bd681f9a1d8a67ac72d055b`). Setup still plans against `scripts/vendor/Azd.MaesterHooks/Maester-GraphPermissions.json` (`maesterVersion: 2.3.0`), requires exact `planHash` approval, and **preserves existing `appRoleAssignments`** (including pre-existing optional `Mail.Send` or `ReportSettings.ReadWrite.All` grants even when `INCLUDE_MAIL_SEND=false` or `INCLUDE_REPORT_SETTINGS_WRITE=false`).

| Profile | Application Roles Planned | Maester 3.0.0 Control & Expected-Skip Mapping |
| --- | --- | --- |
| `Minimal` | 8 core read roles (`Directory.Read.All`, `DirectoryRecommendations.Read.All`, `IdentityRiskEvent.Read.All`, `Policy.Read.All`, `Policy.Read.ConditionalAccess`, `RoleManagement.Read.All`, `Reports.Read.All`, `UserAuthenticationMethod.Read.All`) | Core controls `MT.1068` and `MT.1069` execute natively. Intune (including `MT.1094`, which requires `DeviceManagementServiceConfig.Read.All`), SharePoint, ThreatHunting, EntitlementManagement, DeviceRegistration, and AccessReview controls surface as expected skips/unverified coverage. |
| `Full` | 27 read roles (25 upstream 2.3.0 defaults + `Policy.Read.DeviceConfiguration` + `Sites.Read.All`) | `Policy.Read.DeviceConfiguration` remains required for app-only `MT.1061`, `MT.1070`, `MT.1090`, `MT.1091` (`GET beta/policies/deviceRegistrationPolicy`). `Sites.Read.All` remains required for app-only `MT.1106`. `MT.1094` (`Test-MtAppleVolumePurchaseProgramToken`, `GET /beta/deviceAppManagement/vppTokens`) is already authorized for app-only execution by `DeviceManagementServiceConfig.Read.All` (present in both `Full` and `Extended` in `scripts/vendor/Azd.MaesterHooks/Maester-GraphPermissions.json`); do **not** treat `DeviceManagementApps.Read.All` as a missing grant or expand consent (effective outcome still depends on tenant assignments and Intune licensing). `AccessReview.Read.All` (`Test-MtCisGuestAccessReviews`, `Test-MtCisPrivilegedRoleAccessReviews`) is **not** granted; those controls surface as expected skips/unauthorized unless separately reviewed and approved. |
| `Extended` (legacy) | 19 legacy read roles | Retained for explicit legacy compatibility; lacks `AuditLog.Read.All`, `EntitlementManagement.Read.All`, `NetworkAccess.Read.All`, `OnPremDirectorySynchronization.Read.All`, `OrgSettings-*.Read.All`, `Policy.Read.DeviceConfiguration`, `RoleManagementAlert.Read.Directory`, `Sites.Read.All`, plus the ungranted `AccessReview.Read.All` role above (`DeviceManagementServiceConfig.Read.All` is already included in `Extended` for `MT.1094`). |

- **Mandatory grant accounting**: Record the managed identity's complete Microsoft Graph `appRoleAssignments` list (assignment IDs and `appRoleId` values) **before upgrade (2.3.0 baseline)**, **after 3.0.0 promotion**, and **immediately after 2.3.0 rollback** (do not rely on final teardown to establish rollback state). Reconcile any grant differences only via separately approved, deployment-owned changes. Operator storage roles (`Storage Blob Data Contributor` on `runtime`, `Storage Blob Data Reader` on the storage account) must be recorded separately from the Container App Job's managed-identity roles.

## Live Lab Validation Plan (`sub-patriot-lab`)

> **Execution status:** Deferred until after green CI on the repaired candidate SHA, independent final Astra exact-head review of that same SHA, and an exclusive lab check. Release order: **green CI on the repaired SHA -> independent final Astra review of that same SHA -> exclusive live lab through rollback and cleanup -> merge**. No Azure or tenant writes were performed in this builder turn.

All validation commands below must pass the explicit target parameters (`-SubscriptionId`, `-TenantId`, `-ResourceGroupName`, `-ContainerAppJobName`) and run against the **checkout matching the artifact under test** so `Invoke-JobValidation.ps1` binds `RunnerSha256`, `GateSha256`, and `PackageLockSha256` to that exact revision. (`-ContainerAppJobName` belongs to `Invoke-JobValidation.ps1`; `Setup-PostDeploy.ps1` resolves the Container App Job from verified deployment outputs.)

1. **Exclusive Lab Check & Isolated Target Setup**
   - Confirm active subscription/tenant (`az account show`) matches `sub-patriot-lab` (`43babb60-9e73-4dc8-b769-4401c01aad73`) / tenant `847b5907-ca15-40f4-b171-eb18619dbfab` and no conflicting live Maester lab run is active.
   - Create an isolated temporary `azd` environment per delivery mode (`INCLUDE_ACR=false` for non-ACR; `INCLUDE_ACR=true` for ACR) with `INCLUDE_WEB_APP=false` (this scoped live lab transparently excludes the optional Easy Auth report viewer; verify the resulting persisted deployment output `WEB_APP_ENABLED=false` after Stage A provisioning and before Stage B), `JOB_TRIGGER_TYPE=Manual`, `INCLUDE_EXCHANGE=false`, `INCLUDE_TEAMS=false`, `INCLUDE_AZURE=false`, `INCLUDE_MAIL_SEND=false`, `INCLUDE_REPORT_SETTINGS_WRITE=false`, `MAIL_RECIPIENT=""`, and `MAESTER_REQUIRE_NO_MAIL=true`. If promoting a viewer-enabled environment (`INCLUDE_WEB_APP=true`, yielding persisted output `WEB_APP_ENABLED=true`) instead, Stage A must also record the verified Easy Auth security group object ID (`SECURITY_GROUP_OBJECT_ID`) for Stage B.
   - **Trigger safety**: Keep `JOB_TRIGGER_TYPE=Manual` throughout provisioning, upgrade, and rollback. Bicep applies `Schedule` while image or bundle pins are still placeholders if `JOB_TRIGGER_TYPE=Schedule` is set. Before switching any existing job, quiesce running executions and verify `properties.configuration.triggerType == 'Manual'` with no `scheduleTriggerConfig`. Restore and verify any intended `Schedule` trigger only after validation succeeds.
2. **Stage A — Working 2.3.0 Baseline (Same Isolated Job & Identity)**
   - From the base `2.3.0` checkout (`947aa005134e38eb20b6f9ea3d95da59f9462e6b`), deploy via normal `azd up` (plan-then-approve exact `planHash`).
   - Record: base commit SHA, checkout `RunnerSha256`/`GateSha256`/`PackageLockSha256`, **actual `PERMISSION_PROFILE` (`Minimal`, `Full`, or `Extended`)**, verified `MAESTER_SETUP_CLIENT_ID` and `MAESTER_SETUP_ACCOUNT`, `INCLUDE_ACR`, persisted deployment output `WEB_APP_ENABLED` (`false` for this scoped lab), resource group and exact job ARM ID, **Stage A job principal ID (`containerAppJobPrincipalId`)**, tags, system-assigned identity type, effective job command/env/trigger, full `appRoleAssignments` inventory (IDs + `appRoleId`s), operator vs job storage RBAC inventory, and:
     - **ACR**: verified `acrName` and `acrLoginServer` outputs, exact digest applied by normal `Setup-PostDeploy.ps1` (`<acrLoginServer>/maester@sha256:...`), and installed OS package inventory (`dpkg-query -W`) retained for rollback.
     - **Non-ACR**: verified `STORAGE_ACCOUNT_NAME`, baseline bootstrap (`MAESTER_RUNTIME_BOOTSTRAP` / `MAESTER_RUNTIME_STORAGE_ACCOUNT`), exact private bundle blob name (`bundles/<sha256>.zip`), SHA-256, size, and independent readback comparison against a ZIP built from the unmodified `2.3.0` checkout lock.
   - Validate the `2.3.0` baseline using the **matching `2.3.0` checkout's** validator:
     ```powershell
     ./scripts/Invoke-JobValidation.ps1 `
       -SubscriptionId '43babb60-9e73-4dc8-b769-4401c01aad73' `
       -TenantId '847b5907-ca15-40f4-b171-eb18619dbfab' `
       -ResourceGroupName '<rg-name>' `
       -ContainerAppJobName '<job-name>' `
       -RequireNoMail -PassThru
     ```
   - Confirm fresh `MaesterContainerAssessment` receipt (`Runtime.Modules.Maester: 2.3.0`) and matching private report bytes.
3. **Stage B — Candidate 3.0.0 Promotion (Reproducible from a Clean Shell, Same Isolated Job & Identity)**
   - For each delivery mode, use the matching isolated `azd` environment and its preserved ownership journal (`.azure/<env>/maester-setup-ownership.json` and `.azure/<env>/.env`) in the reviewed candidate `3.0.0` checkout at the exact reviewed PR #70 SHA.
   - **Pre-plan AND pre-apply verification gate (run before both plan-only and `-Apply`)**:
     - Verify default (`azd env get-values --output json`) and named (`azd env get-values -e <env-name> --output json`) `azd` environments agree on `AZURE_ENV_NAME`, `AZURE_SUBSCRIPTION_ID` (`43babb60-9e73-4dc8-b769-4401c01aad73`), `AZURE_TENANT_ID` (`847b5907-ca15-40f4-b171-eb18619dbfab`), `AZURE_RESOURCE_GROUP`, `WEB_APP_ENABLED` (`false` for this scoped lab), `containerAppJobName`, and `containerAppJobPrincipalId`.
     - Read the live job (`GET /subscriptions/<sub>/resourceGroups/<rg>/providers/Microsoft.App/jobs/<job>?api-version=2024-03-01`) and active executions (`GET .../executions?api-version=2024-03-01`), and verify:
       1. Exact group and job ARM ID match.
       2. Deployment-output `containerAppJobPrincipalId` matches **both** the live ARM job's `identity.principalId` **and the recorded Stage A principal ID** (matching today's outputs against today's ARM object alone would accept an identity replaced since baseline).
       3. Expected tags (`workload=maester`, `solution=container-app-job`, `environment=<env-name>`, `managedBy=azd`) and `SystemAssigned` identity type.
       4. Quiescent `Manual` job (`properties.configuration.triggerType == 'Manual'`, no `scheduleTriggerConfig`, zero running executions).
       5. Existing delivery configuration matches the Stage A record: for **ACR**, verify `acrName` output and `acrLoginServer` and confirm the existing container image/command match Stage A; for **non-ACR**, verify the baseline bootstrap (`MAESTER_RUNTIME_BOOTSTRAP`, `MAESTER_RUNTIME_STORAGE_ACCOUNT`) and storage target (`STORAGE_ACCOUNT_NAME`, `allowSharedKeyAccess == false`).
   - **Direct `Setup-PostDeploy.ps1` invocation from a clean shell (plan-only first, then exact `-ApprovedPlanHash` apply)**:
     - Direct script invocation does **not** acquire `azd` hook environment variables or a process-scoped Microsoft Graph session merely by switching checkouts or selecting an environment.
     - **Process-scoped Graph session prerequisite**: `Setup-PostDeploy.ps1` enforces `Assert-GraphAccess` (`scripts/vendor/Azd.GraphAuthentication/Azd.GraphAuthentication.psm1`) with scopes from `Get-MaesterSetupScopes` (`scripts/vendor/Azd.MaesterHooks/Maester-SetupHelpers.psm1`). In a clean shell, either pass `-AllowInteractiveGraphLogin` on the plan-only call below so it establishes the verified process-scoped session interactively, or establish the matching process-scoped session first (`Connect-MgGraph -TenantId $tenant -ClientId $env:MAESTER_SETUP_CLIENT_ID -Scopes 'Application.Read.All','AppRoleAssignment.ReadWrite.All','Directory.Read.All' -ContextScope Process -NoWelcome`, adding `'Application.ReadWrite.All','DelegatedPermissionGrant.ReadWrite.All','Group.Read.All'` only if persisted `WEB_APP_ENABLED=true`, and `'RoleManagement.ReadWrite.Directory'` only if `-IncludeTeams` is enabled). Once established in that shell, the `-Apply` call reuses the same process-scoped session non-interactively.
     - **Viewer scope**: This scoped live lab runs with `WEB_APP_ENABLED=false` (viewer excluded). If running against a viewer-enabled environment (`WEB_APP_ENABLED=true`), also bind the verified Stage A Easy Auth security group by setting `$env:SECURITY_GROUP_OBJECT_ID = '<verified-stage-a-easy-auth-group-id>'` (or passing `-SecurityGroupObjectId`).
     - Explicitly populate the verified per-mode process environment variables, and pass `Setup-PostDeploy.ps1`'s real parameters `-EnvironmentName`, `-SubscriptionId`, `-TenantId`, `-ResourceGroupName`, and explicit `-PermissionProfile` (preserving the recorded Stage A profile even when it differs from `Setup-PostDeploy.ps1`'s `Full` default):
       ```powershell
       $sub = '43babb60-9e73-4dc8-b769-4401c01aad73'
       $tenant = '847b5907-ca15-40f4-b171-eb18619dbfab'
       $envName = '<stage-a-env-name>'
       $rg = '<stage-a-rg-name>'
       $stageAPermissionProfile = '<stage-a-permission-profile>' # e.g. 'Minimal' or 'Full'
       $modeIncludeAcr = '<true-or-false>'                       # 'true' for ACR, 'false' for non-ACR

       # Explicit verified setup process environment (clean shell does not inherit azd hook env vars).
       # Note: Setup-PostDeploy.ps1 reads the persisted WEB_APP_ENABLED deployment output from azd
       # (verified 'false' above); setting a process variable cannot override the deployed viewer state.
       # If persisted WEB_APP_ENABLED is 'true', also pass -SecurityGroupObjectId '<verified-group-id>'.
       $env:AZURE_ENV_NAME = $envName
       $env:INCLUDE_ACR = $modeIncludeAcr
       if ($modeIncludeAcr -eq 'true') {
         $env:ACR_NAME = '<verified-stage-a-acrName-output>'
       } else {
         Remove-Item Env:ACR_NAME -ErrorAction SilentlyContinue
       }
       $env:MAESTER_SETUP_CLIENT_ID = '<verified-stage-a-setup-client-id>'
       $env:MAESTER_SETUP_ACCOUNT = '<verified-stage-a-setup-account>'
       $env:INCLUDE_EXCHANGE = 'false'
       $env:INCLUDE_TEAMS = 'false'
       $env:INCLUDE_AZURE = 'false'
       $env:INCLUDE_MAIL_SEND = 'false'
       $env:INCLUDE_REPORT_SETTINGS_WRITE = 'false'
       $env:MAIL_RECIPIENT = ''

       # 1. Plan-only first (no writes): establishes the process-scoped Graph session (omit
       #    -AllowInteractiveGraphLogin if a matching process-scoped session is already active)
       #    and returns the concrete plan for review.
       $plan = ./scripts/Setup-PostDeploy.ps1 `
         -EnvironmentName $envName `
         -SubscriptionId $sub `
         -TenantId $tenant `
         -ResourceGroupName $rg `
         -PermissionProfile $stageAPermissionProfile `
         -AllowInteractiveGraphLogin

       # 2. After reviewing $plan and repeating the pre-apply verification gate above, apply exact
       #    planHash in the same shell (reusing the verified process-scoped Graph session):
       ./scripts/Setup-PostDeploy.ps1 `
         -EnvironmentName $envName `
         -SubscriptionId $sub `
         -TenantId $tenant `
         -ResourceGroupName $rg `
         -PermissionProfile $stageAPermissionProfile `
         -Apply -ApprovedPlanHash $plan.planHash
       ```
   - **Post-apply readback**:
     - Read back the live job and confirm unchanged exact job ARM ID, unchanged **Stage A principal ID**, and `triggerType == 'Manual'` with no `scheduleTriggerConfig`, plus:
       - **ACR**: Read back the exact `@sha256:` image digest and command (`/bin/sh`, `/opt/maester/Start-MaesterContainerJob.sh`, `acr`) applied by normal `Setup-PostDeploy.ps1` — do **not** re-run `Build-MaesterImage.ps1` afterward (which would overwrite the postprovision digest). Record the exact digest and OS package inventory.
       - **Non-ACR**: Read back all four `MAESTER_RUNTIME_*` bundle pins (`MAESTER_RUNTIME_STORAGE_ACCOUNT`, `MAESTER_RUNTIME_BLOB_NAME`, `MAESTER_RUNTIME_SHA256`, `MAESTER_RUNTIME_SIZE`), confirm `Publish-MaesterRuntimeFiles` uploaded `bundles/<sha256>.zip` with `If-None-Match: *` and `allowSharedKeyAccess == false`, reproduce the ZIP from the **unmodified candidate checkout lock**, and compare with independently read back private Blob bytes.
   - Record the post-promotion `appRoleAssignments` inventory and compare against the `2.3.0` Stage A baseline.
4. **Stage C — Two Normal Candidate 3.0.0 Executions per Mode**
   - From the candidate `3.0.0` checkout, run execution #1:
     ```powershell
     ./scripts/Invoke-JobValidation.ps1 `
       -SubscriptionId '43babb60-9e73-4dc8-b769-4401c01aad73' `
       -TenantId '847b5907-ca15-40f4-b171-eb18619dbfab' `
       -ResourceGroupName '<rg-name>' `
       -ContainerAppJobName '<job-name>' `
       -RequireNoMail -PassThru
     ```
   - Verify sanitized `MaesterContainer300Assessment` receipt: `Runtime.PowerShell == '7.6.6'`, `Runtime.Modules.Maester == '3.0.0'`, exact candidate `Source` hashes, `CoreCases['MT.1068']` and `CoreCases['MT.1069']` in `Passed`/`Failed`, reviewed coverage/skip reasons, `ErrorCount == 0`, `Publication.Mail == 'Disabled'`, and 64-hex `ReportSha256`, `JsonSha256`, `JunitSha256`, and `PesterEngineSha256`.
   - **Before** starting execution #2, read back and SHA-256 hash: (1) decompressed `archive/maester-report-*.html.gz`, (2) `latest/latest.html`, and (3) authenticated Web App `index.html` (wherever viewer support is claimed). Confirm all three equal execution #1's `Assessment.ReportSha256`.
   - Run execution #2 via the same `Invoke-JobValidation.ps1` command and confirm a distinct execution name, distinct `Assessment.RunId`, fresh receipt, and updated `latest/latest.html` + archive + Web App matching execution #2's `Assessment.ReportSha256`.
5. **Stage D — Live Rollback to Retained 2.3.0 Artifact (Before Cleanup)**
   - **Preserve the ownership journal across checkout switches**: `.azure/<env>/maester-setup-ownership.json` (and `.azure/<env>/.env`) is gitignored and required for owned cleanup (`azd down`). Never delete `.azure/<env>/` and never symlink it (reparse points are rejected by `Maester-OwnershipJournal.psm1`). Switch revisions in-place within the same working tree (or keep `.azure/<env>/` in the primary working tree and run read-only validation from a separate worktree at the matching commit).
   - Quiesce active executions and verify `properties.configuration.triggerType == 'Manual'`.
   - **Non-ACR same-job rollback (scoped `Set-MaesterRuntimeBundlePin`)**: From the retained `2.3.0` checkout, reapply the retained `2.3.0` bundle pin on the **same isolated job** and verified managed-identity principal (`Set-MaesterRuntimeBundlePin` verifies job `id`, `identity.principalId`, template stability, and post-PATCH readback of all four `MAESTER_RUNTIME_*` env vars):
     ```powershell
     Import-Module ./scripts/Maester-RuntimeFiles.psm1 -Force
     Set-MaesterRuntimeBundlePin `
       -SubscriptionId '43babb60-9e73-4dc8-b769-4401c01aad73' `
       -TenantId '847b5907-ca15-40f4-b171-eb18619dbfab' `
       -OperatorObjectId '<operator-oid>' `
       -ResourceGroupName '<rg-name>' `
       -JobName '<job-name>' `
       -RuntimePrincipalId '<job-principal-id>' `
       -Bundle ([pscustomobject]@{
         StorageAccountName = '<retained-storage-account>'
         BlobName           = 'bundles/<retained-230-sha256>.zip'
         Sha256             = '<retained-230-sha256>'
         Size               = [long]<retained-230-size>
       })
     ```
   - **ACR same-job rollback (scoped ARM `PATCH` + `GET` readback)**: Reapply the retained `2.3.0` `@sha256:` image digest and matching ACR command on the **same isolated job** without rebuilding or reprovisioning, then read back and verify:
     ```powershell
     Import-Module ./scripts/vendor/Azd.MaesterHooks/Maester-SetupHelpers.psm1 -Force
     $sub = '43babb60-9e73-4dc8-b769-4401c01aad73'
     $tenant = '847b5907-ca15-40f4-b171-eb18619dbfab'
     $rg = '<rg-name>'; $jobName = '<job-name>'; $principalId = '<job-principal-id>'
     $retainedImage = '<acr-login-server>/maester@sha256:<retained-230-digest>'
     $expectedCommand = @('/bin/sh', '/opt/maester/Start-MaesterContainerJob.sh', 'acr')
     $null = Get-AzCliSubscriptionContext -SubscriptionId $sub -TenantId $tenant
     $armToken = az account get-access-token --subscription $sub --resource https://management.azure.com/ --query accessToken -o tsv
     $headers = @{ Authorization = "Bearer $armToken" }
     $jobId = "/subscriptions/$sub/resourceGroups/$rg/providers/Microsoft.App/jobs/$jobName"
     $uri = "https://management.azure.com${jobId}?api-version=2024-03-01"
     $job = Invoke-RestMethod -Method GET -Uri $uri -Headers $headers -MaximumRedirection 0
     if ($job.id -ine $jobId -or $job.identity.principalId -ine $principalId -or
         $job.properties.configuration.triggerType -cne 'Manual' -or
         @($job.properties.template.containers).Count -ne 1 -or
         $job.properties.template.containers[0].name -cne 'maester') { throw 'Rollback target mismatch.' }
     $container = $job.properties.template.containers[0]
     $container.image = $retainedImage
     $container.command = $expectedCommand
     if ($container.PSObject.Properties['args']) { $container.args = @() }
     $patchBody = @{ properties = @{ template = $job.properties.template } } | ConvertTo-Json -Depth 50 -Compress
     $null = Invoke-RestMethod -Method PATCH -Uri $uri -Headers $headers -Body $patchBody -ContentType 'application/json' -MaximumRedirection 0
     $verified = Invoke-RestMethod -Method GET -Uri $uri -Headers $headers -MaximumRedirection 0
     if ($verified.id -ine $jobId -or $verified.identity.principalId -ine $principalId -or
         $verified.properties.configuration.triggerType -cne 'Manual' -or
         $verified.properties.template.containers[0].image -cne $retainedImage -or
         (@($verified.properties.template.containers[0].command) -join '|') -cne ($expectedCommand -join '|')) {
       throw 'ACR rollback readback verification failed.'
     }
     ```
   - Switch to the **matching `2.3.0` checkout** (`947aa005134e38eb20b6f9ea3d95da59f9462e6b`, preserving `.azure/<env>/`) and run `scripts/Invoke-JobValidation.ps1` with all mandatory parameters (`-SubscriptionId`, `-TenantId`, `-ResourceGroupName`, `-ContainerAppJobName`, `-RequireNoMail`, `-PassThru`).
   - Confirm a fresh `MaesterContainerAssessment` receipt (`Runtime.Modules.Maester: 2.3.0`), matching private report bytes, `appRoleAssignments` matching the `2.3.0` baseline, and intended trigger/compatibility configuration.
   - **Verified trigger-only restoration (only if restoring `Schedule` on a retained job)**: Never re-run `azd provision` / Bicep to restore `Schedule`, because `infra/resources.bicep` (`:285`, `:321`) overwrites `properties.template` with placeholder image/bundle pins. Use a scoped configuration-only `PATCH` and read back both the schedule and unchanged template pins:
     ```powershell
     Import-Module ./scripts/vendor/Azd.MaesterHooks/Maester-SetupHelpers.psm1 -Force
     $sub = '43babb60-9e73-4dc8-b769-4401c01aad73'
     $tenant = '847b5907-ca15-40f4-b171-eb18619dbfab'
     $rg = '<rg-name>'; $jobName = '<job-name>'; $principalId = '<job-principal-id>'
     $cron = '<intended-cron-expression>' # e.g. '0 6 * * *'
     $null = Get-AzCliSubscriptionContext -SubscriptionId $sub -TenantId $tenant
     $armToken = az account get-access-token --subscription $sub --resource https://management.azure.com/ --query accessToken -o tsv
     $headers = @{ Authorization = "Bearer $armToken" }
     $jobId = "/subscriptions/$sub/resourceGroups/$rg/providers/Microsoft.App/jobs/$jobName"
     $uri = "https://management.azure.com${jobId}?api-version=2024-03-01"
     $before = Invoke-RestMethod -Method GET -Uri $uri -Headers $headers -MaximumRedirection 0
     if ($before.id -ine $jobId -or $before.identity.principalId -ine $principalId) { throw 'Trigger target mismatch.' }
     $beforeTemplate = $before.properties.template | ConvertTo-Json -Depth 50 -Compress
     $cfg = [ordered]@{
       triggerType           = 'Schedule'
       replicaRetryLimit     = $before.properties.configuration.replicaRetryLimit
       replicaTimeout        = $before.properties.configuration.replicaTimeout
       registries            = @($before.properties.configuration.registries)
       scheduleTriggerConfig = @{ cronExpression = $cron; parallelism = 1; replicaCompletionCount = 1 }
     }
     $patchBody = @{ properties = @{ configuration = $cfg } } | ConvertTo-Json -Depth 50 -Compress
     $null = Invoke-RestMethod -Method PATCH -Uri $uri -Headers $headers -Body $patchBody -ContentType 'application/json' -MaximumRedirection 0
     $after = Invoke-RestMethod -Method GET -Uri $uri -Headers $headers -MaximumRedirection 0
     if ($after.id -ine $jobId -or $after.identity.principalId -ine $principalId -or
         $after.properties.configuration.triggerType -cne 'Schedule' -or
         $after.properties.configuration.scheduleTriggerConfig.cronExpression -cne $cron -or
         ($after.properties.template | ConvertTo-Json -Depth 50 -Compress) -cne $beforeTemplate) {
       throw 'Trigger-only restoration verification failed.'
     }
     ```
6. **Stage E — Exact Owned-Resource Cleanup Verification**
   - Only after Stage D rollback is proven, run `azd down --force --purge` (driving `Run-AzdPreDown.ps1` and `Run-AzdPostDown.ps1` with explicit cleanup plan approval) and confirm owned Entra app/SP/grants, RBAC assignments, and the temporary resource group are completely removed with zero lingering lab resources.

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
