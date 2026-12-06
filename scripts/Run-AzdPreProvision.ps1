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
. (Join-Path $PSScriptRoot 'Resolve-DeploymentTargets.ps1')
$preProvisionContext = Resolve-MaesterPreProvisionContext `
  -EnvironmentName $env:AZURE_ENV_NAME `
  -SubscriptionId $SubscriptionId `
  -TenantId $TenantId `
  -Location $env:AZURE_LOCATION `
  -ProcessResourceGroupName $env:AZURE_RESOURCE_GROUP
$SubscriptionId = $preProvisionContext.SubscriptionId
$TenantId = $preProvisionContext.TenantId
$environmentName = $preProvisionContext.EnvironmentName
$targetGroup = $preProvisionContext.ResourceGroupName

Import-Module (Join-Path $PSScriptRoot 'Maester-KeylessMigration.psm1') -Force
$migrationInventory = Assert-MaesterKeylessProvisioning -SubscriptionId $SubscriptionId -TenantId $TenantId `
  -ResourceGroupName $targetGroup -EnvironmentName $environmentName -PassThru

# Inspect existing azd environment values and the selected Container App Job's
# containers before the wizard or Bicep can replace a custom deployment.
$targetJob = $null
if ($null -ne $migrationInventory) {
  $targetJob = Resolve-MaesterInventoryTargetJob `
    -EnvironmentValues $migrationInventory.EnvironmentValues `
    -Jobs @($migrationInventory.Jobs) `
    -SubscriptionId $SubscriptionId `
    -ResourceGroupName $targetGroup `
    -EnvironmentName $environmentName `
    -SolutionName 'container-app-job'
  $preCompatParams = @{
    ProjectRoot       = $projectRoot
    Stage             = 'PreProvision'
    EnvironmentValues = $migrationInventory.EnvironmentValues
  }
  if ($null -ne $targetJob) {
    $preCompatParams['TargetJob'] = $targetJob
  }
  Assert-MaesterRuntimeCompatibility @preCompatParams
}

Invoke-MaesterPreProvision `
  -SolutionName 'container-app-job' `
  -SubscriptionId $SubscriptionId `
  -TenantId $TenantId `
  -Location $env:AZURE_LOCATION

# Re-check final wizard selections (for example MAIL_RECIPIENT or INCLUDE_MAIL_SEND
# chosen interactively) and require a non-empty persisted group matching the
# inventoried group before ownership writes, ARM provisioning, or consent.
$finalValues = Assert-MaesterPostWizardContext `
  -EnvironmentName $environmentName `
  -SubscriptionId $SubscriptionId `
  -TenantId $TenantId `
  -ExpectedResourceGroupName $targetGroup
$postCompatParams = @{
  ProjectRoot       = $projectRoot
  Stage             = 'PreProvision'
  EnvironmentValues = $finalValues
}
if ($null -ne $targetJob) {
  $postCompatParams['TargetJob'] = $targetJob
}
Assert-MaesterRuntimeCompatibility @postCompatParams

# Capture infrastructure separately from optional Graph/setup. Only this hook's
# exact HTTP 201 response can establish fresh dedicated resource-group ownership.
Import-Module (Join-Path $PSScriptRoot 'vendor/Azd.MaesterHooks/Maester-InfrastructureOwnership.psm1') -Force
$ownership = Initialize-MaesterInfrastructureOwnership -ProjectRoot $projectRoot `
  -EnvironmentName $environmentName -SolutionName 'container-app-job' `
  -TenantId $TenantId -SubscriptionId $SubscriptionId -ResourceGroupName $targetGroup
Import-Module (Join-Path $PSScriptRoot 'Maester-ResourceGroupMetadata.psm1') -Force
Set-MaesterResourceGroupMetadata -ProjectRoot $projectRoot `
  -EnvironmentName $environmentName -TenantId $TenantId -SubscriptionId $SubscriptionId `
  -ResourceGroupId $ownership.ResourceGroupId -FreshOwned ([bool]$ownership.Owned) | Out-Null
