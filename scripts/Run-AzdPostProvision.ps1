[CmdletBinding()]
param(
  [Parameter(Mandatory = $false)]
  [string]$SubscriptionId,

  [Parameter(Mandatory = $false)]
  [string]$TenantId,

  [Parameter(Mandatory = $false)]
  [string]$EnvironmentName,

  [Parameter(Mandatory = $false)]
  [string]$ResourceGroupName,

  [Parameter(Mandatory = $false)]
  [string]$SecurityGroupObjectId,

  [Parameter(Mandatory = $false)]
  [string]$SecurityGroupDisplayName,

  [Parameter(Mandatory = $false)]
  [ValidateSet('Minimal', 'Full', 'Extended')]
  [string]$PermissionProfile = 'Full',
  [switch]$Apply,
  [string]$ApprovedPlanHash,
  [switch]$InteractiveConsent,
  [switch]$AllowInteractiveGraphLogin,
  [switch]$AllowGraphContextReplacement,
  [switch]$IncludeMailSend,
  [switch]$IncludeReportSettingsWrite
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'vendor\Azd.MaesterHooks\Maester-SetupHelpers.psm1') -Force
. (Join-Path $PSScriptRoot 'Resolve-DeploymentTargets.ps1')

function Get-EnvValue {
  param(
    [Parameter(Mandatory = $true)]
    $Lines,

    [Parameter(Mandatory = $true)]
    [string]$Name
  )

  if ($Lines -is [hashtable]) {
    if ($Lines.ContainsKey($Name)) {
      return [string]$Lines[$Name]
    }
    return $null
  }

  foreach ($line in @($Lines)) {
    if ($line -like "$Name=*") {
      return $line.Split('=', 2)[1].Trim('"')
    }
  }

  return $null
}

if (-not $SubscriptionId) {
  $SubscriptionId = $env:AZURE_SUBSCRIPTION_ID
}
if (-not $TenantId -and $env:AZURE_TENANT_ID) {
  $TenantId = $env:AZURE_TENANT_ID
}
if (-not $EnvironmentName) {
  $EnvironmentName = if ($env:AZURE_ENV_NAME) { $env:AZURE_ENV_NAME } else { 'dev' }
}
if (-not $ResourceGroupName) {
  $ResourceGroupName = if ($env:AZURE_RESOURCE_GROUP) { $env:AZURE_RESOURCE_GROUP } else { "rg-$EnvironmentName" }
}
if (-not $SecurityGroupObjectId) {
  if ($env:SECURITY_GROUP_OBJECT_ID) {
    $SecurityGroupObjectId = $env:SECURITY_GROUP_OBJECT_ID
  }
  elseif ($env:EASY_AUTH_SECURITY_GROUP_OBJECT_ID) {
    $SecurityGroupObjectId = $env:EASY_AUTH_SECURITY_GROUP_OBJECT_ID
  }
}
if (-not $SecurityGroupDisplayName -and $env:SECURITY_GROUP_DISPLAY_NAME) {
  $SecurityGroupDisplayName = $env:SECURITY_GROUP_DISPLAY_NAME
}
if (-not $PSBoundParameters.ContainsKey('PermissionProfile') -and $env:PERMISSION_PROFILE) {
  $PermissionProfile = $env:PERMISSION_PROFILE
}

# Capture infrastructure ownership before optional setup can be declined or fail.
$ownershipRoot = Split-Path $PSScriptRoot -Parent
$infrastructureReceipt = Join-Path $ownershipRoot ".azure/$EnvironmentName/maester-infrastructure-ownership.json"
if (Test-Path -LiteralPath $infrastructureReceipt) {
  Import-Module (Join-Path $PSScriptRoot 'vendor/Azd.MaesterHooks/Maester-InfrastructureOwnership.psm1') -ErrorAction Stop
  Complete-MaesterInfrastructureOwnership -ProjectRoot $ownershipRoot -EnvironmentName $EnvironmentName -SolutionName 'container-app-job' `
    -TenantId $TenantId -SubscriptionId $SubscriptionId -ResourceGroupName $ResourceGroupName
} else {
  Write-Warning 'No fresh infrastructure ownership receipt exists. Existing deployment behavior is preserved; automatic down requires explicit ownership recovery.'
}

Write-Host 'Running postprovision setup...'

$setupParams = @{
  SubscriptionId    = $SubscriptionId
  EnvironmentName   = $EnvironmentName
  ResourceGroupName = $ResourceGroupName
  PermissionProfile = $PermissionProfile
}
if ($TenantId) {
  $setupParams['TenantId'] = $TenantId
}
if ($SecurityGroupObjectId) {
  $setupParams['SecurityGroupObjectId'] = $SecurityGroupObjectId
}
if ($SecurityGroupDisplayName) {
  $setupParams['SecurityGroupDisplayName'] = $SecurityGroupDisplayName
}

foreach ($name in @('Apply', 'ApprovedPlanHash', 'InteractiveConsent', 'AllowInteractiveGraphLogin', 'AllowGraphContextReplacement', 'IncludeMailSend', 'IncludeReportSettingsWrite')) {
  if ($PSBoundParameters.ContainsKey($name)) { $setupParams[$name] = $PSBoundParameters[$name] }
}
$setupResult = & "$PSScriptRoot\Setup-PostDeploy.ps1" @setupParams
if ($setupResult -and $setupResult.PSObject.Properties['capability'] -and $setupResult.capability -eq 'DeploymentSetupAccess') {
  return $setupResult
}

$easyAuthAppObjectId = 'n/a'
$easyAuthAppClientIdFromEnv = 'n/a'
$easyAuthAppDisplayName = 'n/a'
$includeExchangeFromEnv = 'n/a'
$includeTeamsFromEnv = 'n/a'
$includeAzureFromEnv = 'n/a'
$includeACRFromEnv = 'n/a'
$azureScopesFromEnv = 'n/a'
$exchangeSetupStatusFromEnv = 'n/a'
$teamsSetupStatusFromEnv = 'n/a'
$azureSetupStatusFromEnv = 'n/a'
$exoAppRoleAssignmentIdsFromEnv = 'n/a'
$teamsRoleAssignmentIdsFromEnv = 'n/a'
$azureRoleAssignmentIdsFromEnv = 'n/a'
$exoServicePrincipalDisplayNameFromEnv = 'n/a'
$envValues = Get-MaesterDeploymentValues -EnvironmentName $EnvironmentName -SubscriptionId $SubscriptionId -ResourceGroupName $ResourceGroupName

if ($envValues.Count -gt 0) {
  $easyAuthAppObjectIdValue = Get-EnvValue -Lines $envValues -Name 'EASY_AUTH_ENTRA_APP_OBJECT_ID'
  $easyAuthAppClientIdValue = Get-EnvValue -Lines $envValues -Name 'EASY_AUTH_ENTRA_APP_CLIENT_ID'
  $easyAuthAppDisplayNameValue = Get-EnvValue -Lines $envValues -Name 'EASY_AUTH_ENTRA_APP_DISPLAY_NAME'

  if (-not [string]::IsNullOrWhiteSpace($easyAuthAppObjectIdValue)) {
    $easyAuthAppObjectId = $easyAuthAppObjectIdValue
  }
  if (-not [string]::IsNullOrWhiteSpace($easyAuthAppClientIdValue)) {
    $easyAuthAppClientIdFromEnv = $easyAuthAppClientIdValue
  }
  if (-not [string]::IsNullOrWhiteSpace($easyAuthAppDisplayNameValue)) {
    $easyAuthAppDisplayName = $easyAuthAppDisplayNameValue
  }

  $includeExchangeValue = Get-EnvValue -Lines $envValues -Name 'INCLUDE_EXCHANGE'
  $includeTeamsValue = Get-EnvValue -Lines $envValues -Name 'INCLUDE_TEAMS'
  $includeAzureValue = Get-EnvValue -Lines $envValues -Name 'INCLUDE_AZURE'
  $includeACRValue = Get-EnvValue -Lines $envValues -Name 'INCLUDE_ACR'
  $azureScopesValue = Get-EnvValue -Lines $envValues -Name 'AZURE_RBAC_SCOPES'
  $exchangeStatusValue = Get-EnvValue -Lines $envValues -Name 'SETUP_EXCHANGE_STATUS'
  $teamsStatusValue = Get-EnvValue -Lines $envValues -Name 'SETUP_TEAMS_STATUS'
  $azureStatusValue = Get-EnvValue -Lines $envValues -Name 'SETUP_AZURE_STATUS'
  $exoAppRoleIdsValue = Get-EnvValue -Lines $envValues -Name 'EXO_APPROLE_ASSIGNMENT_IDS'
  $teamsRoleIdsValue = Get-EnvValue -Lines $envValues -Name 'TEAMS_READER_ROLE_ASSIGNMENT_IDS'
  $azureRoleIdsValue = Get-EnvValue -Lines $envValues -Name 'AZURE_ROLE_ASSIGNMENT_IDS'
  $exoSpDisplayNameValue = Get-EnvValue -Lines $envValues -Name 'EXO_SERVICE_PRINCIPAL_DISPLAY_NAME'

  if (-not [string]::IsNullOrWhiteSpace($includeExchangeValue)) { $includeExchangeFromEnv = $includeExchangeValue }
  if (-not [string]::IsNullOrWhiteSpace($includeTeamsValue)) { $includeTeamsFromEnv = $includeTeamsValue }
  if (-not [string]::IsNullOrWhiteSpace($includeAzureValue)) { $includeAzureFromEnv = $includeAzureValue }
  if (-not [string]::IsNullOrWhiteSpace($includeACRValue)) { $includeACRFromEnv = $includeACRValue }
  if (-not [string]::IsNullOrWhiteSpace($azureScopesValue)) { $azureScopesFromEnv = $azureScopesValue }
  if (-not [string]::IsNullOrWhiteSpace($exchangeStatusValue)) { $exchangeSetupStatusFromEnv = $exchangeStatusValue }
  if (-not [string]::IsNullOrWhiteSpace($teamsStatusValue)) { $teamsSetupStatusFromEnv = $teamsStatusValue }
  if (-not [string]::IsNullOrWhiteSpace($azureStatusValue)) { $azureSetupStatusFromEnv = $azureStatusValue }
  if (-not [string]::IsNullOrWhiteSpace($exoAppRoleIdsValue)) { $exoAppRoleAssignmentIdsFromEnv = $exoAppRoleIdsValue }
  if (-not [string]::IsNullOrWhiteSpace($teamsRoleIdsValue)) { $teamsRoleAssignmentIdsFromEnv = $teamsRoleIdsValue }
  if (-not [string]::IsNullOrWhiteSpace($azureRoleIdsValue)) { $azureRoleAssignmentIdsFromEnv = $azureRoleIdsValue }
  if (-not [string]::IsNullOrWhiteSpace($exoSpDisplayNameValue)) { $exoServicePrincipalDisplayNameFromEnv = $exoSpDisplayNameValue }
}

# When Exchange or Teams permissions were just provisioned, poll Graph API
# to verify the app role assignments are visible before triggering validation.
# This replaces a static 120-second delay with active polling that proceeds
# as soon as the permissions are verified.
$needsReplicationWait = $false
if ($exchangeSetupStatusFromEnv -eq 'configured' -or $teamsSetupStatusFromEnv -eq 'configured') {
  $needsReplicationWait = $true
}
if ($needsReplicationWait) {
  # Retrieve the managed identity principal ID from azd env
  $miPrincipalId = Get-EnvValue -Lines $envValues -Name 'CONTAINER_JOB_MI_PRINCIPAL_ID'
  if ($miPrincipalId) {
    $pollInterval = 15
    $maxWaitSeconds = 180
    $elapsed = 0
    $confirmed = $false
    Write-Host "Polling Graph API to verify Exchange/Teams permission assignments (up to ${maxWaitSeconds}s)..."
    while ($elapsed -lt $maxWaitSeconds) {
      try {
        if ($elapsed -eq 0) { Assert-GraphAccess -TenantId $TenantId -SubscriptionId $SubscriptionId -Scopes 'Application.Read.All','Directory.Read.All' }
        $assignments = Invoke-GraphRestRequest -Method GET -Uri "https://graph.microsoft.com/v1.0/servicePrincipals/$miPrincipalId/appRoleAssignments" -TenantId $TenantId
        $assignedRoles = @($assignments.value | ForEach-Object { $_.appRoleId })
        # Exchange.ManageAsApp role ID: dc50a0fb-09a3-484d-be87-e023b12c6440
        $exoReady = ($exchangeSetupStatusFromEnv -ne 'configured') -or ($assignedRoles -contains 'dc50a0fb-09a3-484d-be87-e023b12c6440')
        # Check for any Teams-related app role assignment
        $teamsReady = ($teamsSetupStatusFromEnv -ne 'configured') -or ($assignedRoles.Count -gt 0)
        if ($exoReady -and $teamsReady) {
          Write-Host "  Permission assignments confirmed in Graph after ${elapsed}s."
          $confirmed = $true
          break
        }
      } catch {
        Write-Verbose "  Graph poll attempt failed: $($_.Exception.Message)"
      }
      Start-Sleep -Seconds $pollInterval
      $elapsed += $pollInterval
      Write-Host "  Waiting for permission replication... (${elapsed}s elapsed)"
    }
    if (-not $confirmed) {
      Write-Warning "Permission verification timed out after ${maxWaitSeconds}s. Proceeding to validation (retry logic in container job will handle any remaining delay)."
    }
  } else {
    Write-Warning 'Managed identity principal ID not found in environment. Skipping permission verification polling.'
  }
}

$containerAppJobName = Get-EnvValue -Lines $envValues -Name 'CONTAINER_JOB_NAME'
if ([string]::IsNullOrWhiteSpace($containerAppJobName)) {
  throw "Post-provision setup did not record the deployed Container App Job name for environment '$EnvironmentName'."
}
$testParams = @{
  SubscriptionId      = $SubscriptionId
  ResourceGroupName   = $ResourceGroupName
  ContainerAppJobName = $containerAppJobName
}
if ($TenantId) {
  $testParams['TenantId'] = $TenantId
}

$testParams['PassThru'] = $true

$validationScriptPath = Join-Path $PSScriptRoot 'Invoke-JobValidation.ps1'
$validationAction = {
  param($validationOptions)
  if ($validationOptions.RequireNoMail) { $testParams['RequireNoMail'] = $true }
  & $validationScriptPath @testParams
}.GetNewClosure()
$validationPolicyPath = Join-Path $PSScriptRoot 'Maester-PostProvisionValidation.psm1'
Import-Module $validationPolicyPath -Force
$validationResult = Invoke-MaesterPostProvisionValidation `
  -JobTriggerType (Get-EnvValue -Lines $envValues -Name 'JOB_TRIGGER_TYPE') `
  -RunValidation $env:MAESTER_RUN_POSTPROVISION_VALIDATION `
  -RequireNoMail $env:MAESTER_REQUIRE_NO_MAIL `
  -ValidationAction $validationAction

if ($validationResult.ValidationSkipped) {
  Write-Host "Skipping postprovision job validation: $($validationResult.SkipReason)"
}
else {
  Write-Host 'Running postprovision job validation...'
}

$armToken = az account get-access-token --subscription $SubscriptionId --resource https://management.azure.com/ --query accessToken -o tsv
$armHeaders = @{ Authorization = "Bearer $armToken" }
$customDnsDocsUrl = 'https://learn.microsoft.com/azure/app-service/app-service-web-tutorial-custom-domain'
$getExactResource = {
  param($path)
  Invoke-RestMethod -Method GET -Uri "https://management.azure.com$path" -Headers $armHeaders
}
$summaryTargets = Resolve-MaesterDeploymentTargets -EnvironmentValues $envValues -SubscriptionId $SubscriptionId -ResourceGroupName $ResourceGroupName -EnvironmentName $EnvironmentName -SolutionName 'container-app-job' -GetResource $getExactResource
$containerJobResource = Resolve-MaesterMainDeploymentTarget -EnvironmentValues $envValues -NameOutput 'containerAppJobName' -PrincipalOutput 'containerAppJobPrincipalId' -ProviderType 'Microsoft.App/jobs' -ApiVersion '2024-03-01' -SubscriptionId $SubscriptionId -ResourceGroupName $ResourceGroupName -EnvironmentName $EnvironmentName -SolutionName 'container-app-job' -GetResource $getExactResource
$storageResource = $summaryTargets.StorageAccount
$webAppResource = $summaryTargets.WebApp
$scope = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroupName"
$environmentNameOutput = [string]$envValues['managedEnvironmentName']
if ($environmentNameOutput -notmatch '^[A-Za-z0-9][A-Za-z0-9-]{0,78}[A-Za-z0-9]$') { throw 'Deployment output managedEnvironmentName is missing or invalid.' }
$environmentId = "$scope/providers/Microsoft.App/managedEnvironments/$environmentNameOutput"
$environmentResource = & $getExactResource "${environmentId}?api-version=2024-03-01"
if (-not $environmentResource -or $environmentResource.id -ine $environmentId -or $environmentResource.type -ine 'Microsoft.App/managedEnvironments' -or $environmentResource.name -ine $environmentNameOutput) { throw 'The deployed Container App environment does not match its exact output and scope.' }
$acrResource = $null
$acrNameOutput = [string]$envValues['acrName']
if (-not [string]::IsNullOrWhiteSpace($acrNameOutput)) {
  if ($acrNameOutput -notmatch '^[A-Za-z0-9][A-Za-z0-9-]{0,48}[A-Za-z0-9]$') { throw 'Deployment output acrName is invalid.' }
  $acrId = "$scope/providers/Microsoft.ContainerRegistry/registries/$acrNameOutput"
  $acrResource = & $getExactResource "${acrId}?api-version=2023-07-01"
  if (-not $acrResource -or $acrResource.id -ine $acrId -or $acrResource.type -ine 'Microsoft.ContainerRegistry/registries' -or $acrResource.name -ine $acrNameOutput) { throw 'The deployed Container Registry does not match its exact output and scope.' }
}
$planResource = $null
if ($webAppResource -and $webAppResource.properties.serverFarmId) {
  $planId = [string]$webAppResource.properties.serverFarmId
  if ($planId -notmatch "^$([regex]::Escape($scope))/providers/Microsoft\.Web/serverfarms/[A-Za-z0-9-]+$") { throw 'The deployed Web App plan is outside the selected scope.' }
  $planResource = & $getExactResource "${planId}?api-version=2023-12-01"
  if (-not $planResource -or $planResource.id -ine $planId -or $planResource.type -ine 'Microsoft.Web/serverfarms') { throw 'The deployed Web App plan does not match its exact scope.' }
}
$includeWebAppEffective = [string]$envValues['WEB_APP_ENABLED'] -eq 'true'
$deploymentModeEffective = if ($includeWebAppEffective) { 'webapp' } else { 'quick' }

$summaryDir = Join-Path -Path (Resolve-Path (Join-Path $PSScriptRoot '..')).Path -ChildPath 'outputs'
if (-not (Test-Path -Path $summaryDir)) {
  New-Item -Path $summaryDir -ItemType Directory -Force | Out-Null
}

$summaryPath = Join-Path -Path $summaryDir -ChildPath ("{0}-setup-summary.md" -f $EnvironmentName)
$summaryLines = @()
$summaryLines += '# Deployment and Validation Summary'
$summaryLines += ""
$summaryLines += "Generated: $(Get-Date -Format u)"
$summaryLines += "Environment: $EnvironmentName"
$summaryLines += "Subscription: $SubscriptionId"
$summaryLines += "Resource group: $ResourceGroupName"
$summaryLines += "Deployment mode: $deploymentModeEffective"
$summaryLines += "Include web app: $($includeWebAppEffective.ToString().ToLower())"
$summaryLines += "Include ACR: $includeACRFromEnv"
$summaryLines += "Include Exchange: $includeExchangeFromEnv"
$summaryLines += "Include Teams: $includeTeamsFromEnv"
$summaryLines += "Include Azure: $includeAzureFromEnv"
$summaryLines += "Permission profile: $PermissionProfile"
$summaryLines += "Azure RBAC scopes: $azureScopesFromEnv"
$summaryLines += "Exchange setup status: $exchangeSetupStatusFromEnv"
$summaryLines += "Teams setup status: $teamsSetupStatusFromEnv"
$summaryLines += "Azure setup status: $azureSetupStatusFromEnv"
$summaryLines += "Exchange appRoleAssignment ids: $exoAppRoleAssignmentIdsFromEnv"
$summaryLines += "Teams roleAssignment ids: $teamsRoleAssignmentIdsFromEnv"
$summaryLines += "Azure roleAssignment ids: $azureRoleAssignmentIdsFromEnv"
$summaryLines += "Exchange SP display name: $exoServicePrincipalDisplayNameFromEnv"
$summaryLines += "Security group object id: $(if ($SecurityGroupObjectId) { $SecurityGroupObjectId } else { 'n/a' })"
$summaryLines += "Security group display name: $(if ($SecurityGroupDisplayName) { $SecurityGroupDisplayName } else { 'n/a' })"
$easyAuthClientId = 'n/a'
$easyAuthIssuer = 'n/a'
if ($webAppResource) {
  $authPath = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroupName/providers/Microsoft.Web/sites/$($webAppResource.name)/config/authsettingsV2?api-version=2023-12-01"
  $auth = Invoke-RestMethod -Method GET -Uri "https://management.azure.com$authPath" -Headers $armHeaders
  if ($auth.properties.identityProviders.azureActiveDirectory.registration.clientId) {
    $easyAuthClientId = $auth.properties.identityProviders.azureActiveDirectory.registration.clientId
  }
  if ($auth.properties.identityProviders.azureActiveDirectory.registration.openIdIssuer) {
    $easyAuthIssuer = $auth.properties.identityProviders.azureActiveDirectory.registration.openIdIssuer
  }
}
$effectiveEasyAuthClientId = if ($easyAuthClientId -and $easyAuthClientId -ne 'n/a') { $easyAuthClientId } else { $easyAuthAppClientIdFromEnv }
$summaryLines += "Easy Auth clientId: $easyAuthClientId"
$summaryLines += "Easy Auth issuer: $easyAuthIssuer"
$summaryLines += "Easy Auth Entra app objectId: $easyAuthAppObjectId"
$summaryLines += "Easy Auth Entra app display name: $easyAuthAppDisplayName"
$summaryLines += "Easy Auth Entra app clientId (azd env): $easyAuthAppClientIdFromEnv"
$summaryLines += "Easy Auth effective clientId: $effectiveEasyAuthClientId"
$summaryLines += ""
$summaryLines += '## Resources Created'
$summaryLines += "- Container App Job: $(if ($containerJobResource) { $containerJobResource.name } else { 'not found' })"
$summaryLines += "- Container App Environment: $(if ($environmentResource) { $environmentResource.name } else { 'not found' })"
$summaryLines += "- Storage Account: $(if ($storageResource) { $storageResource.name } else { 'not found' })"
$summaryLines += "- Container Registry: $(if ($acrResource) { $acrResource.name } else { 'not deployed' })"
$summaryLines += "- App Service Plan: $(if ($planResource) { $planResource.name } else { 'not deployed' })"
$summaryLines += "- Web App: $(if ($webAppResource) { $webAppResource.name } else { 'not deployed' })"
$summaryLines += ""
$summaryLines += '## How Components Interoperate'
$summaryLines += '- Container App Job executes the postprovision validation and any explicitly configured scheduled runs.'
$summaryLines += '- The managed identity loads the verified private runtime bundle from Blob storage; ACR mode uses its digest-pinned image.'
$summaryLines += '- Container App Job managed identity calls Microsoft Graph using the configured permission profile.'
$summaryLines += '- Container App Job managed identity uploads gzip-compressed dated reports to storage container `archive` and `latest.html` to `latest`.'
if ($acrResource) {
  $summaryLines += '- Azure Container Registry stores a custom pre-built image with Maester and dependencies for faster startup.'
}
if ($webAppResource) {
  $summaryLines += '- Web App hosts the latest dashboard experience and is protected by Easy Auth + Entra security group restriction.'
  $summaryLines += "- Optional custom DNS setup guidance: $customDnsDocsUrl"
}
else {
  $summaryLines += '- Web App is not deployed in quick mode; reports remain available through storage-backed workflow.'
}
$summaryLines += ""
$summaryLines += '## Validation Results'
$summaryLines += "- Job validation status: $(if ($validationResult.ValidationSkipped) { "Not run ($($validationResult.FinalStatus))" } elseif ($validationResult.ValidationPassed) { 'Passed' } else { 'Failed' })"
if ($validationResult.ValidationSkipped) { $summaryLines += "- Validation reason: $($validationResult.SkipReason)" }
$summaryLines += "- Job execution name: $($validationResult.ExecutionName)"
$summaryLines += "- Job final status: $($validationResult.FinalStatus)"
$summaryLines += "- Validation completed at: $($validationResult.CompletedAt)"

Set-Content -Path $summaryPath -Value ($summaryLines -join [Environment]::NewLine) -Encoding utf8

Write-Host "Deployment summary written to: $summaryPath"

if ($webAppResource) {
  Write-Host "Optional custom DNS setup guide: $customDnsDocsUrl"
}

Write-Host 'azd postprovision completed successfully.'
