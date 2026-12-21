function Assert-MaesterAzdEnvironmentContext {
  [CmdletBinding()]
  param([Parameter(Mandatory)][string]$EnvironmentName)

  if ($env:AZURE_ENV_NAME -and -not [string]::Equals([string]$env:AZURE_ENV_NAME, $EnvironmentName, [StringComparison]::Ordinal)) {
    throw 'The process Azure environment differs from the requested azd environment.'
  }
  $defaultValues = & azd env get-values --output json | ConvertFrom-Json -AsHashtable -NoEnumerate
  if ($LASTEXITCODE -ne 0 -or $defaultValues -isnot [Collections.IDictionary] -or
      $defaultValues['AZURE_ENV_NAME'] -isnot [string] -or -not [string]::Equals($defaultValues['AZURE_ENV_NAME'], $EnvironmentName, [StringComparison]::Ordinal)) {
    throw 'The default azd environment differs from the requested environment.'
  }
  return $defaultValues
}

function Get-MaesterDeploymentValues {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string]$EnvironmentName,
    [Parameter(Mandatory)][string]$SubscriptionId,
    [Parameter(Mandatory)][string]$ResourceGroupName,
    [ValidateNotNullOrEmpty()][string]$TenantId
  )

  $defaultValues = Assert-MaesterAzdEnvironmentContext -EnvironmentName $EnvironmentName
  if ($defaultValues['AZURE_SUBSCRIPTION_ID'] -isnot [string] -or $defaultValues['AZURE_SUBSCRIPTION_ID'] -ine $SubscriptionId -or
      ($TenantId -and ($defaultValues['AZURE_TENANT_ID'] -isnot [string] -or $defaultValues['AZURE_TENANT_ID'] -ine $TenantId))) {
    throw 'The default azd subscription or tenant differs from the requested binding.'
  }

  $values = & azd env get-values -e $EnvironmentName --output json | ConvertFrom-Json -AsHashtable -NoEnumerate
  if ($LASTEXITCODE -ne 0 -or $values -isnot [Collections.IDictionary] -or
      $values['AZURE_ENV_NAME'] -isnot [string] -or -not [string]::Equals($values['AZURE_ENV_NAME'], $EnvironmentName, [StringComparison]::Ordinal) -or
      $values['AZURE_SUBSCRIPTION_ID'] -isnot [string] -or $values['AZURE_SUBSCRIPTION_ID'] -ine $SubscriptionId -or
      ($values.Contains('AZURE_RESOURCE_GROUP') -and ($values['AZURE_RESOURCE_GROUP'] -isnot [string] -or
        ($values['AZURE_RESOURCE_GROUP'] -and $values['AZURE_RESOURCE_GROUP'] -ine $ResourceGroupName))) -or
      ($TenantId -and ($values['AZURE_TENANT_ID'] -isnot [string] -or $values['AZURE_TENANT_ID'] -ine $TenantId))) {
    throw 'The requested azd environment and selected Azure subscription/resource group/tenant could not be verified.'
  }
  return $values
}

function Resolve-MaesterPreProvisionContext {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory = $false)][string]$EnvironmentName,
    [Parameter(Mandatory = $false)][string]$SubscriptionId,
    [Parameter(Mandatory = $false)][string]$TenantId,
    [Parameter(Mandatory = $false)][string]$Location,
    [Parameter(Mandatory = $false)][string]$ProcessResourceGroupName
  )

  if ([string]::IsNullOrWhiteSpace($EnvironmentName)) {
    $EnvironmentName = [string]$env:AZURE_ENV_NAME
  }
  if ([string]::IsNullOrWhiteSpace($EnvironmentName)) {
    throw 'AZURE_ENV_NAME is required before preprovision.'
  }

  if ([string]::IsNullOrWhiteSpace($SubscriptionId)) {
    $SubscriptionId = [string]$env:AZURE_SUBSCRIPTION_ID
  }
  if ([string]::IsNullOrWhiteSpace($SubscriptionId)) {
    throw 'AZURE_SUBSCRIPTION_ID is required before preprovision.'
  }
  if (-not [string]::IsNullOrWhiteSpace($env:AZURE_SUBSCRIPTION_ID) -and $env:AZURE_SUBSCRIPTION_ID -ine $SubscriptionId) {
    throw 'The process Azure subscription differs from the requested subscription.'
  }

  if ([string]::IsNullOrWhiteSpace($TenantId)) {
    $TenantId = [string]$env:AZURE_TENANT_ID
  }
  if ([string]::IsNullOrWhiteSpace($TenantId)) {
    throw 'TenantId is required. Pass -TenantId or set AZURE_TENANT_ID.'
  }
  if (-not [string]::IsNullOrWhiteSpace($env:AZURE_TENANT_ID) -and $env:AZURE_TENANT_ID -ine $TenantId) {
    throw 'The process Azure tenant differs from the requested tenant.'
  }

  $defaultValues = Assert-MaesterAzdEnvironmentContext -EnvironmentName $EnvironmentName
  $defaultSub = if ($defaultValues.Contains('AZURE_SUBSCRIPTION_ID')) { [string]$defaultValues['AZURE_SUBSCRIPTION_ID'] } else { '' }
  $defaultTenant = if ($defaultValues.Contains('AZURE_TENANT_ID')) { [string]$defaultValues['AZURE_TENANT_ID'] } else { '' }
  if ($defaultSub -ine $SubscriptionId -or $defaultTenant -ine $TenantId) {
    throw 'The default azd environment differs from the requested subscription or tenant.'
  }

  $namedValues = & azd env get-values -e $EnvironmentName --output json | ConvertFrom-Json -AsHashtable
  $namedEnv = if ($namedValues -is [Collections.IDictionary] -and $namedValues.Contains('AZURE_ENV_NAME')) { [string]$namedValues['AZURE_ENV_NAME'] } else { '' }
  $namedSub = if ($namedValues -is [Collections.IDictionary] -and $namedValues.Contains('AZURE_SUBSCRIPTION_ID')) { [string]$namedValues['AZURE_SUBSCRIPTION_ID'] } else { '' }
  $namedTenant = if ($namedValues -is [Collections.IDictionary] -and $namedValues.Contains('AZURE_TENANT_ID')) { [string]$namedValues['AZURE_TENANT_ID'] } else { '' }
  if ($LASTEXITCODE -ne 0 -or -not ($namedValues -is [Collections.IDictionary]) -or
      -not [string]::Equals($namedEnv, $EnvironmentName, [StringComparison]::Ordinal) -or $namedSub -ine $SubscriptionId -or $namedTenant -ine $TenantId) {
    throw 'The requested azd environment and selected Azure subscription/tenant could not be verified.'
  }

  $defaultGroup = if ($defaultValues.Contains('AZURE_RESOURCE_GROUP')) { [string]$defaultValues['AZURE_RESOURCE_GROUP'] } else { '' }
  $namedGroup = if ($namedValues.Contains('AZURE_RESOURCE_GROUP')) { [string]$namedValues['AZURE_RESOURCE_GROUP'] } else { '' }
  if ((-not [string]::IsNullOrWhiteSpace($defaultGroup) -or -not [string]::IsNullOrWhiteSpace($namedGroup)) -and
      $defaultGroup -ine $namedGroup) {
    throw 'The default and named azd environments disagree on AZURE_RESOURCE_GROUP.'
  }

  # Match Maester-UpWizard.psm1 exactly: use persisted AZURE_RESOURCE_GROUP when present;
  # otherwise compute rg-<env>-<normalized-location> with eastus2 fallback.
  if (-not [string]::IsNullOrWhiteSpace($namedGroup)) {
    $selectedGroup = $namedGroup
  }
  else {
    $effectiveLocation = if (-not [string]::IsNullOrWhiteSpace($Location)) {
      $Location
    }
    elseif (-not [string]::IsNullOrWhiteSpace($env:AZURE_LOCATION)) {
      $env:AZURE_LOCATION
    }
    else {
      'eastus2'
    }
    $normalizedLocation = ($effectiveLocation -replace '\s+', '').ToLower()
    $selectedGroup = "rg-$($EnvironmentName.ToLower())-$normalizedLocation"
  }

  $processGroup = if ($PSBoundParameters.ContainsKey('ProcessResourceGroupName')) {
    $ProcessResourceGroupName
  }
  else {
    [string]$env:AZURE_RESOURCE_GROUP
  }
  if (-not [string]::IsNullOrWhiteSpace($processGroup) -and $processGroup -ine $selectedGroup) {
    throw "The process AZURE_RESOURCE_GROUP ('$processGroup') conflicts with the resource group selected for azd environment '$EnvironmentName' ('$selectedGroup')."
  }
  if ($selectedGroup -notmatch '^[A-Za-z0-9_().-]{1,90}(?<!\.)$') {
    throw "Resolved AZURE_RESOURCE_GROUP '$selectedGroup' is not a valid Azure resource group name."
  }

  return [pscustomobject]@{
    EnvironmentName   = $EnvironmentName
    SubscriptionId    = $SubscriptionId
    TenantId          = $TenantId
    ResourceGroupName = $selectedGroup
    EnvironmentValues = $namedValues
  }
}

function Assert-MaesterPostWizardContext {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string]$EnvironmentName,
    [Parameter(Mandatory)][string]$SubscriptionId,
    [Parameter(Mandatory)][string]$TenantId,
    [Parameter(Mandatory)][string]$ExpectedResourceGroupName
  )

  $defaultValues = Assert-MaesterAzdEnvironmentContext -EnvironmentName $EnvironmentName
  $defaultSub = if ($defaultValues.Contains('AZURE_SUBSCRIPTION_ID')) { [string]$defaultValues['AZURE_SUBSCRIPTION_ID'] } else { '' }
  $defaultTenant = if ($defaultValues.Contains('AZURE_TENANT_ID')) { [string]$defaultValues['AZURE_TENANT_ID'] } else { '' }
  $defaultGroup = if ($defaultValues.Contains('AZURE_RESOURCE_GROUP')) { [string]$defaultValues['AZURE_RESOURCE_GROUP'] } else { '' }
  if ($defaultSub -ine $SubscriptionId -or $defaultTenant -ine $TenantId) {
    throw 'Post-wizard default azd environment differs from the verified subscription or tenant.'
  }

  $finalValues = Get-MaesterDeploymentValues -EnvironmentName $EnvironmentName -SubscriptionId $SubscriptionId -ResourceGroupName $ExpectedResourceGroupName
  $finalTenant = if ($finalValues.Contains('AZURE_TENANT_ID')) { [string]$finalValues['AZURE_TENANT_ID'] } else { '' }
  $finalGroup = if ($finalValues.Contains('AZURE_RESOURCE_GROUP')) { [string]$finalValues['AZURE_RESOURCE_GROUP'] } else { '' }
  if ($finalTenant -ine $TenantId) {
    throw 'Post-wizard azd environment differs from the verified tenant.'
  }
  if ([string]::IsNullOrWhiteSpace($finalGroup) -or $finalGroup -ine $ExpectedResourceGroupName -or
      [string]::IsNullOrWhiteSpace($defaultGroup) -or $defaultGroup -ine $ExpectedResourceGroupName) {
    throw "Post-wizard persisted AZURE_RESOURCE_GROUP must be non-empty and match the inventoried resource group '$ExpectedResourceGroupName'."
  }
  return $finalValues
}

function Set-MaesterAzdEnvValue {
  [CmdletBinding()]
  param([Parameter(Mandatory)][string]$EnvironmentName, [Parameter(Mandatory)][string]$Name, [AllowEmptyString()][string]$Value)

  & azd env set -e $EnvironmentName $Name $Value | Out-Null
  if ($LASTEXITCODE -ne 0) { throw "Failed to persist $Name to azd environment '$EnvironmentName'." }
}

function Set-MaesterAzdEnvJsonArray {
  [CmdletBinding()]
  param([Parameter(Mandatory)][string]$EnvironmentName, [Parameter(Mandatory)][string]$Name, [AllowEmptyCollection()][string[]]$Values = @())

  $serialized = (@($Values) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Sort-Object -Unique) -join ';'
  Set-MaesterAzdEnvValue -EnvironmentName $EnvironmentName -Name $Name -Value $serialized
}

function Resolve-MaesterDeploymentTargets {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][System.Collections.IDictionary]$EnvironmentValues,
    [Parameter(Mandatory)][string]$SubscriptionId,
    [Parameter(Mandatory)][string]$ResourceGroupName,
    [Parameter(Mandatory)][string]$EnvironmentName,
    [Parameter(Mandatory)][string]$SolutionName,
    [Parameter(Mandatory)][scriptblock]$GetResource
  )

  $storageName = [string]$EnvironmentValues['STORAGE_ACCOUNT_NAME']
  if ($storageName -cnotmatch '^[a-z0-9]{3,24}$') {
    throw 'Deployment output STORAGE_ACCOUNT_NAME is missing or invalid.'
  }
  $includeWebApp = [string]$EnvironmentValues['WEB_APP_ENABLED']
  if ($includeWebApp -notin @('true', 'false')) {
    throw 'Deployment output WEB_APP_ENABLED must be true or false.'
  }

  $scope = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroupName"
  $storageId = "$scope/providers/Microsoft.Storage/storageAccounts/$storageName"
  $storage = & $GetResource "${storageId}?api-version=2023-05-01"
  if (-not $storage -or $storage.id -ine $storageId -or $storage.name -ine $storageName -or $storage.type -ine 'Microsoft.Storage/storageAccounts' -or
      -not $storage.tags -or $storage.tags.workload -ine 'maester' -or $storage.tags.solution -ine $SolutionName -or
      $storage.tags.environment -ine $EnvironmentName -or $storage.tags.managedBy -ine 'azd') {
    throw "The deployed storage account '$storageName' was not found at its exact subscription and resource-group scope."
  }

  $webApp = $null
  if ($includeWebApp -eq 'true') {
    $webAppName = [string]$EnvironmentValues['WEB_APP_NAME']
    if ($webAppName -notmatch '^[a-zA-Z0-9][a-zA-Z0-9-]{0,58}[a-zA-Z0-9]$') {
      throw 'Deployment output WEB_APP_NAME is missing or invalid for WEB_APP_ENABLED=true.'
    }
    $webAppId = "$scope/providers/Microsoft.Web/sites/$webAppName"
    $webApp = & $GetResource "${webAppId}?api-version=2023-12-01"
    if (-not $webApp -or $webApp.id -ine $webAppId -or $webApp.name -ine $webAppName -or $webApp.type -ine 'Microsoft.Web/sites' -or
        -not $webApp.tags -or $webApp.tags.workload -ine 'maester' -or $webApp.tags.solution -ine $SolutionName -or
        $webApp.tags.environment -ine $EnvironmentName -or $webApp.tags.managedBy -ine 'azd' -or $webApp.kind -like '*functionapp*') {
      throw "The deployed Web App '$webAppName' was not found at its exact subscription and resource-group scope."
    }
    if ([string]::IsNullOrWhiteSpace([string]$webApp.properties.defaultHostName)) {
      throw "The deployed Web App '$webAppName' has no default host name."
    }
  }

  return [pscustomobject]@{ StorageAccount = $storage; WebApp = $webApp }
}

function Resolve-MaesterMainDeploymentTarget {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][System.Collections.IDictionary]$EnvironmentValues,
    [Parameter(Mandatory)][string]$NameOutput,
    [Parameter(Mandatory)][string]$PrincipalOutput,
    [Parameter(Mandatory)][string]$ProviderType,
    [Parameter(Mandatory)][string]$ApiVersion,
    [Parameter(Mandatory)][string]$SubscriptionId,
    [Parameter(Mandatory)][string]$ResourceGroupName,
    [Parameter(Mandatory)][string]$EnvironmentName,
    [Parameter(Mandatory)][string]$SolutionName,
    [ValidateSet('Any', 'FunctionApp')][string]$Kind = 'Any',
    [Parameter(Mandatory)][scriptblock]$GetResource
  )

  $name = [string]$EnvironmentValues[$NameOutput]
  $principal = [string]$EnvironmentValues[$PrincipalOutput]
  $parsedPrincipal = [guid]::Empty
  if ($name -notmatch '^[A-Za-z0-9][A-Za-z0-9-]{0,78}[A-Za-z0-9]$' -or
      -not [guid]::TryParse($principal, [ref]$parsedPrincipal) -or
      $parsedPrincipal -eq [guid]::Empty) {
    throw "Deployment outputs $NameOutput and $PrincipalOutput must identify the main runtime resource."
  }
  $id = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroupName/providers/$ProviderType/$name"
  $resource = & $GetResource "${id}?api-version=$ApiVersion"
  $getMember = {
    param($obj, [string]$key)
    if ($null -eq $obj) { return $null }
    if ($obj -is [Collections.IDictionary]) {
      foreach ($k in $obj.Keys) { if ([string]$k -ieq $key) { return $obj[$k] } }
      return $null
    }
    $p = $obj.PSObject.Properties | Where-Object { $_.Name -ieq $key } | Select-Object -First 1
    if ($null -ne $p) { return $p.Value }
    return $null
  }
  $resId = [string](& $getMember $resource 'id')
  $resName = [string](& $getMember $resource 'name')
  $resType = [string](& $getMember $resource 'type')
  $resTags = & $getMember $resource 'tags'
  $resIdentity = & $getMember $resource 'identity'
  if (-not $resource -or $resId -ine $id -or $resName -ine $name -or
      $resType -ine $ProviderType -or -not $resTags -or
      [string](& $getMember $resTags 'workload') -ine 'maester' -or
      [string](& $getMember $resTags 'solution') -ine $SolutionName -or
      [string](& $getMember $resTags 'environment') -ine $EnvironmentName -or
      [string](& $getMember $resTags 'managedBy') -ine 'azd' -or
      [string](& $getMember $resIdentity 'principalId') -ine $principal -or
      [string](& $getMember $resIdentity 'type') -notmatch '(^|,\s*)SystemAssigned($|\s*,)') {
    throw "The deployed $ProviderType resource '$name' does not match its exact output, scope, tags, and managed identity."
  }
  if ($Kind -eq 'FunctionApp' -and [string]$resource.kind -notmatch '(^|,)functionapp(,|$)') {
    throw "The deployed resource '$name' is not a Function App."
  }
  return $resource
}
