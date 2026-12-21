[CmdletBinding()]
param(
  [Parameter(Mandatory = $false)]
  [string]$SubscriptionId,

  [Parameter(Mandatory = $false)]
  [string]$TenantId,

  [Parameter(Mandatory = $false)]
  [string]$ResourceGroupName,

  [Parameter(Mandatory = $false)]
  [string]$EnvironmentName,

  [Parameter(Mandatory = $false)]
  [string]$ContainerAppJobName,

  [Parameter(Mandatory = $false)]
  [string]$AcrName,

  [Parameter(Mandatory = $false)]
  [string]$ImageTag = ([guid]::NewGuid().ToString('N'))
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not $SubscriptionId) {
  $SubscriptionId = $env:AZURE_SUBSCRIPTION_ID
}
if (-not $SubscriptionId) {
  throw 'SubscriptionId is required. Pass -SubscriptionId or set AZURE_SUBSCRIPTION_ID.'
}

if (-not $EnvironmentName) {
  $EnvironmentName = if ($env:AZURE_ENV_NAME) { $env:AZURE_ENV_NAME } else { 'dev' }
}

$resolvedResourceGroupName = if ($ResourceGroupName) { $ResourceGroupName } elseif ($env:AZURE_RESOURCE_GROUP) { $env:AZURE_RESOURCE_GROUP } else { "rg-$EnvironmentName" }
$projectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path

Import-Module (Join-Path $PSScriptRoot 'vendor/Azd.MaesterHooks/Maester-SetupHelpers.psm1') -Force
if (-not $TenantId) { $TenantId = $env:AZURE_TENANT_ID }
if ([string]::IsNullOrWhiteSpace($TenantId)) { throw 'TenantId is required. Pass -TenantId or set AZURE_TENANT_ID.' }
$azAccount = Get-AzCliSubscriptionContext -SubscriptionId $SubscriptionId -TenantId $TenantId
$TenantId = $azAccount.tenantId

# Reuse the shared exact target helpers so direct image builds verify the azd
# environment, persisted feature settings, and target Container App Job with the
# same target-selection contract as setup before starting ACR work.
. (Join-Path $PSScriptRoot 'Resolve-DeploymentTargets.ps1')
$deploymentValues = Get-MaesterDeploymentValues `
  -EnvironmentName $EnvironmentName `
  -SubscriptionId $SubscriptionId `
  -ResourceGroupName $resolvedResourceGroupName `
  -TenantId $TenantId
$outputJobName = if ($deploymentValues.Contains('containerAppJobName')) { [string]$deploymentValues['containerAppJobName'] } else { '' }
if (-not [string]::IsNullOrWhiteSpace($ContainerAppJobName) -and
    -not [string]::IsNullOrWhiteSpace($outputJobName) -and
    $ContainerAppJobName -ine $outputJobName) {
  throw "Requested Container App Job '$ContainerAppJobName' differs from deployment output containerAppJobName '$outputJobName'."
}
$outputAcrName = if ($deploymentValues.Contains('acrName')) { [string]$deploymentValues['acrName'] } else { '' }
if (-not [string]::IsNullOrWhiteSpace($AcrName) -and
    -not [string]::IsNullOrWhiteSpace($outputAcrName) -and
    $AcrName -ine $outputAcrName) {
  throw "Requested Azure Container Registry '$AcrName' differs from deployment output acrName '$outputAcrName'."
}
if ([string]::IsNullOrWhiteSpace($AcrName) -and -not [string]::IsNullOrWhiteSpace($outputAcrName)) {
  $AcrName = $outputAcrName
}

Import-Module (Join-Path $PSScriptRoot 'Maester-RuntimeCompatibility.psm1') -Force
Assert-MaesterRuntimeCompatibility -ProjectRoot $projectRoot -Stage 'Build' -EnvironmentValues $deploymentValues

# Discover ACR in the resource group
$acrListJson = & az acr list --resource-group $resolvedResourceGroupName --query '[].{name:name,loginServer:loginServer,tags:tags}' -o json --subscription $SubscriptionId
if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($acrListJson)) {
  throw "Failed to list Azure Container Registries in resource group '$resolvedResourceGroupName'."
}

$acrList = @($acrListJson | ConvertFrom-Json)
if ($acrList.Count -eq 0) {
  throw "No Azure Container Registry found in resource group '$resolvedResourceGroupName'. Ensure -IncludeACR was set during provisioning."
}

$ownedAcrs = @($acrList | Where-Object {
    $tags = if ($_.PSObject.Properties['tags']) { $_.tags } else { $null }
    if (-not $tags) { return $false }
    $getTag = {
      param($tagObj, [string]$key)
      if ($tagObj -is [Collections.IDictionary]) {
        foreach ($k in $tagObj.Keys) {
          if ([string]::Equals([string]$k, $key, [StringComparison]::OrdinalIgnoreCase)) { return [string]$tagObj[$k] }
        }
        return $null
      }
      $prop = $tagObj.PSObject.Properties | Where-Object { [string]::Equals($_.Name, $key, [StringComparison]::OrdinalIgnoreCase) } | Select-Object -First 1
      if ($null -ne $prop) { return [string]$prop.Value }
      return $null
    }
    [string]::Equals((& $getTag $tags 'environment'), $EnvironmentName, [StringComparison]::OrdinalIgnoreCase) -and
    [string]::Equals((& $getTag $tags 'managedBy'), 'azd', [StringComparison]::OrdinalIgnoreCase) -and
    [string]::Equals((& $getTag $tags 'workload'), 'maester', [StringComparison]::OrdinalIgnoreCase) -and
    [string]::Equals((& $getTag $tags 'solution'), 'container-app-job', [StringComparison]::OrdinalIgnoreCase)
  })
$matchingAcr = @(if ([string]::IsNullOrWhiteSpace($AcrName)) {
    $ownedAcrs
  }
  else {
    $ownedAcrs | Where-Object { [string]::Equals([string]$_.name, $AcrName, [StringComparison]::OrdinalIgnoreCase) }
  })
if ($matchingAcr.Count -ne 1) {
  throw "Could not identify one Maester Azure Container Registry in resource group '$resolvedResourceGroupName'. Pass -AcrName from the deployment output."
}
$acr = $matchingAcr[0]

$acrName = $acr.name
$acrLoginServer = $acr.loginServer
$imageFqdn = "${acrLoginServer}/maester:${ImageTag}"

# Resolve the deployed job through the shared exact target helper before starting
# an image build. This verifies deployment outputs, exact ARM scope, tags, and identity.
$armToken = az account get-access-token --subscription $SubscriptionId --resource https://management.azure.com/ --query accessToken -o tsv
if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($armToken)) {
  throw "Failed to acquire an Azure management token for subscription '$SubscriptionId'."
}
$armHeaders = @{ Authorization = "Bearer $armToken" }
function Get-AcrBuildJob {
  param([string]$Stage)

  try {
    $job = Resolve-MaesterMainDeploymentTarget `
      -EnvironmentValues $deploymentValues `
      -NameOutput 'containerAppJobName' `
      -PrincipalOutput 'containerAppJobPrincipalId' `
      -ProviderType 'Microsoft.App/jobs' `
      -ApiVersion '2024-03-01' `
      -SubscriptionId $SubscriptionId `
      -ResourceGroupName $resolvedResourceGroupName `
      -EnvironmentName $EnvironmentName `
      -SolutionName 'container-app-job' `
      -GetResource {
        param($path)
        Invoke-RestMethod -Method GET -Uri "https://management.azure.com$path" -Headers $armHeaders -MaximumRedirection 0
      }
    if (-not $job.properties.template.containers -or -not $job.properties.configuration) {
      throw 'The exact job template or registry configuration is missing.'
    }
    $job
  } catch {
    throw "Failed to verify the selected Container App Job ${Stage}: $($_.Exception.Message)"
  }
}

function Get-AcrBuildJobState {
  param($Job)

  $state = @{
    identity = $Job.identity
    template = $Job.properties.template
    configuration = $Job.properties.configuration
  } | ConvertTo-Json -Depth 100 -Compress -WarningAction Stop
  return ,([System.Text.Json.Nodes.JsonNode]::Parse($state))
}

$jobPayload = Get-AcrBuildJob -Stage 'before the ACR build'
$ContainerAppJobName = [string]$jobPayload.name
$jobUri = "https://management.azure.com$($jobPayload.id)?api-version=2024-03-01"
Assert-MaesterRuntimeCompatibility -ProjectRoot $projectRoot -Stage 'Build' `
  -EnvironmentValues $deploymentValues -TargetJob $jobPayload
$beforeBuild = Get-AcrBuildJobState $jobPayload

Write-Host "Building and pushing Maester image to ACR '$acrName'..."
Write-Host "Image: $imageFqdn"

# Revalidate immediately before the remote build, after discovery.
$null = Get-AzCliSubscriptionContext -SubscriptionId $SubscriptionId -TenantId $TenantId

# Build remotely using az acr build (no local Docker required)
& az acr build `
  --registry $acrName `
  --resource-group $resolvedResourceGroupName `
  --subscription $SubscriptionId `
  --image "maester:${ImageTag}" `
  --file (Join-Path $projectRoot 'Dockerfile') `
  $projectRoot
if ($LASTEXITCODE -ne 0) {
  throw "ACR build failed for image 'maester:${ImageTag}'."
}

Write-Host "Image built and pushed: $imageFqdn"

# Resolve the just-built tag to an immutable manifest before updating the job.
$imageDigest = (& az acr manifest show-metadata `
  --registry $acrName `
  --name "maester:${ImageTag}" `
  --subscription $SubscriptionId `
  --query digest `
  --output tsv `
  --only-show-errors) -join ''
if ($LASTEXITCODE -ne 0 -or $imageDigest -notmatch '^sha256:[a-fA-F0-9]{64}$') {
  throw "ACR did not return a valid digest for newly built image 'maester:${ImageTag}'."
}
$imageFqdn = "${acrLoginServer}/maester@$imageDigest"

# Revalidate after the remote build and abort if the selected Job changed.
$null = Get-AzCliSubscriptionContext -SubscriptionId $SubscriptionId -TenantId $TenantId
$jobPayload = Get-AcrBuildJob -Stage 'after the ACR build'
if (-not [System.Text.Json.Nodes.JsonNode]::DeepEquals($beforeBuild, (Get-AcrBuildJobState $jobPayload))) {
  throw "Container App Job '$ContainerAppJobName' changed after the ACR build. The image was built, but no Job update was submitted."
}

# Use JSON Merge Patch and omit unrelated fields, including trigger and schedule.
# The API does not document a conditional update. Serialize other edits to the
# container and registry arrays, which JSON Merge Patch replaces as a whole.
Write-Host "Updating Container App Job '$ContainerAppJobName' to use image '$imageFqdn'..."
$jobPayload.properties.template.containers[0].image = $imageFqdn
$patchProperties = @{ template = @{ containers = @($jobPayload.properties.template.containers) } }

# Configure ACR registry on the job (not done during Bicep to avoid circular dependency)
$registryEntry = @{
  server   = $acrLoginServer
  identity = 'system'
}
$registriesProperty = $jobPayload.properties.configuration.PSObject.Properties['registries']
$existingRegistries = @(if ($registriesProperty) { $registriesProperty.Value | Where-Object { $_ -and $_.server } })
$alreadyConfigured = $existingRegistries | Where-Object { $_.server -eq $acrLoginServer }
if (-not $alreadyConfigured) {
  $patchProperties.configuration = @{ registries = $existingRegistries + $registryEntry }
}

$updateBody = @{ properties = $patchProperties } | ConvertTo-Json -Depth 100 -Compress -WarningAction Stop
try {
  Invoke-RestMethod -Method PATCH -Uri $jobUri -Headers $armHeaders -Body $updateBody -ContentType 'application/json' -MaximumRedirection 0 | Out-Null
}
catch {
  throw "Failed to update Container App Job image: $($_.Exception.Message)"
}

Write-Host "Submitted image '$imageFqdn' for Container App Job '$ContainerAppJobName'."
