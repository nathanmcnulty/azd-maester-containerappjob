[CmdletBinding()]
param(
  [Parameter(Mandatory = $false)]
  [string]$SubscriptionId,

  [Parameter(Mandatory = $false)]
  [string]$TenantId
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $PSScriptRoot 'vendor\Azd.MaesterHooks\Maester-PreProvision.psm1') -Force

if (-not $TenantId) { $TenantId = $env:AZURE_TENANT_ID }
if ([string]::IsNullOrWhiteSpace($TenantId)) { throw 'TenantId is required. Pass -TenantId or set AZURE_TENANT_ID.' }

$projectRoot = Split-Path $PSScriptRoot -Parent

# Compatibility guard precedes wizard, keyless inventory, and ARM provisioning so
# incompatible 2.3.0 configurations (mail, custom tests, approved drift) never mutate.
Import-Module (Join-Path $PSScriptRoot 'Maester-RuntimeCompatibility.psm1') -Force
Assert-MaesterRuntimeCompatibility -ProjectRoot $projectRoot -Stage 'PreProvision'

# Read-only migration inventory precedes the wizard and ownership writes. An old
# incremental deployment cannot silently retain keyed mounts or inherited grants.
if (-not $SubscriptionId) { $SubscriptionId = $env:AZURE_SUBSCRIPTION_ID }
$targetGroup = if ($env:AZURE_RESOURCE_GROUP) { $env:AZURE_RESOURCE_GROUP } else { "rg-$env:AZURE_ENV_NAME" }
Import-Module (Join-Path $PSScriptRoot 'Maester-KeylessMigration.psm1') -Force
$migrationInventory = Assert-MaesterKeylessProvisioning -SubscriptionId $SubscriptionId -TenantId $TenantId `
  -ResourceGroupName $targetGroup -EnvironmentName $env:AZURE_ENV_NAME -PassThru

# Inspect existing azd environment values and any deployed Container App Job
# command/args/env before the wizard or Bicep can replace a custom deployment.
$existingJobEnv = @()
$existingJobCommand = @()
if ($null -ne $migrationInventory) {
  foreach ($existingJob in @($migrationInventory.Jobs)) {
    if ($existingJob.Env) { $existingJobEnv += @($existingJob.Env) }
    if ($existingJob.Command) { $existingJobCommand += @($existingJob.Command) }
  }
  Assert-MaesterRuntimeCompatibility -ProjectRoot $projectRoot -Stage 'PreProvision' `
    -EnvironmentValues $migrationInventory.EnvironmentValues `
    -JobEnv $existingJobEnv -JobCommand $existingJobCommand
}

Invoke-MaesterPreProvision `
  -SolutionName 'container-app-job' `
  -SubscriptionId $SubscriptionId `
  -TenantId $TenantId `
  -Location $env:AZURE_LOCATION

# Re-check final wizard selections (for example MAIL_RECIPIENT or INCLUDE_MAIL_SEND
# chosen interactively) before ownership writes, ARM provisioning, or consent.
. (Join-Path $PSScriptRoot 'Resolve-DeploymentTargets.ps1')
$finalValues = Get-MaesterDeploymentValues -EnvironmentName $env:AZURE_ENV_NAME `
  -SubscriptionId $SubscriptionId -ResourceGroupName $targetGroup
Assert-MaesterRuntimeCompatibility -ProjectRoot $projectRoot -Stage 'PreProvision' `
  -EnvironmentValues $finalValues -JobEnv $existingJobEnv -JobCommand $existingJobCommand

# Capture infrastructure separately from optional Graph/setup. Only this hook's
# exact HTTP 201 response can establish fresh dedicated resource-group ownership.
Import-Module (Join-Path $PSScriptRoot 'vendor/Azd.MaesterHooks/Maester-InfrastructureOwnership.psm1') -Force
$ownership = Initialize-MaesterInfrastructureOwnership -ProjectRoot $projectRoot `
  -EnvironmentName $env:AZURE_ENV_NAME -SolutionName 'container-app-job' `
  -TenantId $TenantId -SubscriptionId $SubscriptionId
Import-Module (Join-Path $PSScriptRoot 'Maester-ResourceGroupMetadata.psm1') -Force
Set-MaesterResourceGroupMetadata -ProjectRoot $projectRoot `
  -EnvironmentName $env:AZURE_ENV_NAME -TenantId $TenantId -SubscriptionId $SubscriptionId `
  -ResourceGroupId $ownership.ResourceGroupId -FreshOwned ([bool]$ownership.Owned) | Out-Null
