# Read-only fail-closed gate. This module never rewrites ownership receipts,
# removes grants, disables keys, deletes storage registrations, or deletes data.
Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'vendor/Azd.MaesterHooks/Maester-SetupHelpers.psm1')
. (Join-Path $PSScriptRoot 'Resolve-DeploymentTargets.ps1')

# Inspect the wire object before PowerShell can collapse duplicate JSON members.
function ConvertFrom-MaesterMigrationObject {
  param([string]$Content)
  function Assert-UniqueMembers($Node) {
    if ($Node.ValueKind -eq [Text.Json.JsonValueKind]::Object) {
      $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
      foreach ($field in $Node.EnumerateObject()) {
        if (-not $names.Add($field.Name)) { throw 'Ambiguous migration response.' }
        Assert-UniqueMembers $field.Value
      }
    } elseif ($Node.ValueKind -eq [Text.Json.JsonValueKind]::Array) {
      foreach ($item in $Node.EnumerateArray()) { Assert-UniqueMembers $item }
    }
  }
  $document = [Text.Json.JsonDocument]::Parse($Content)
  try {
    if ($document.RootElement.ValueKind -ne [Text.Json.JsonValueKind]::Object) { throw 'Expected a migration response object.' }
    Assert-UniqueMembers $document.RootElement
  } finally { $document.Dispose() }
  ConvertFrom-Json -InputObject $Content -AsHashtable -NoEnumerate -DateKind String -ErrorAction Stop
}

function Assert-MaesterMigrationCollection {
  param($Page, [string]$Kind)
  if ($Page['value'] -isnot [array]) { throw "Missing $Kind inventory." }
  if ($Page.psbase.Keys -icontains 'count') {
    $count = $Page['count']
    if (($count -isnot [int] -and $count -isnot [long]) -or $count -ne $Page['value'].Length) {
      throw "Incomplete $Kind inventory count."
    }
  }
  $ids = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
  foreach ($item in $Page['value']) {
    if ($item -isnot [Collections.IDictionary] -or $item.psbase.Keys -icontains 'error' -or
        $item.psbase.Keys -icontains 'errors' -or $item['id'] -isnot [string] -or
        [string]::IsNullOrWhiteSpace($item['id']) -or -not $ids.Add($item['id'])) {
      throw "Malformed or duplicate $Kind inventory item."
    }
  }
}

function Invoke-MaesterMigrationRead {
  param([string]$Path, [string]$GroupId, [string]$SubscriptionId, [string]$TenantId)
  if (-not $Path.StartsWith("$GroupId/", [StringComparison]::OrdinalIgnoreCase) -and $Path.Split('?')[0] -ine $GroupId) { throw 'Migration inventory escaped its selected resource group.' }
  if ($Path -match '[#\s]' -or $Path.Contains('..')) { throw 'Invalid migration inventory path.' }
  $token = Get-AzCliAccessToken -Resource 'https://management.azure.com/' -SubscriptionId $SubscriptionId -TenantId $TenantId
  if ([string]::IsNullOrWhiteSpace($token)) { throw 'No verified ARM token is available for migration inventory.' }
  try {
    try { $response = Invoke-WebRequest -Method GET -Uri "https://management.azure.com$Path" -Headers @{ Authorization = "Bearer $token" } -MaximumRedirection 0 -SkipHttpErrorCheck -TimeoutSec 60 -OperationTimeoutSeconds 60 -ErrorAction Stop }
    catch { throw 'Unable to read the exact migration target. No migration or provisioning is permitted.' }
    if ($response.StatusCode -isnot [int] -or $response.Headers -isnot [Collections.IDictionary] -or
        ($response.StatusCode -ne 200 -and ($response.StatusCode -ne 404 -or $Path.Split('?')[0] -ine $GroupId))) {
      throw 'Migration inventory is incomplete. No migration or provisioning is permitted.'
    }
    # Even an empty continuation or range header invalidates a 404 absence proof.
    foreach ($name in $response.Headers.psbase.Keys) {
      if ($name -like 'x-ms-continuation*' -or $name -in 'Content-Range','Link','x-ms-nextlink','x-ms-skiptoken') {
        throw 'Partial or paginated migration response.'
      }
    }
    try { $value = ConvertFrom-MaesterMigrationObject $response.Content }
    catch { throw 'Malformed migration inventory. No migration or provisioning is permitted.' }
    if ($response.StatusCode -eq 404) {
      $failure = $value['error']
      if ($value.psbase.Count -ne 1 -or $failure -isnot [Collections.IDictionary] -or
          -not [object]::Equals($failure['code'], 'ResourceGroupNotFound')) {
        throw 'Unverified migration resource-group absence.'
      }
      foreach ($name in $failure.psbase.Keys) {
        if ($name -in 'nextLink','@odata.nextLink','odata.nextLink','continuationToken','errors' -or
            ($name -ieq 'target' -and ($name -cne 'target' -or $failure[$name] -isnot [string] -or
              -not [string]::Equals($failure[$name], $GroupId, [StringComparison]::OrdinalIgnoreCase)))) {
          throw 'Ambiguous migration resource-group absence.'
        }
      }
      return $null
    }
    foreach ($name in $value.psbase.Keys) {
      if ($name -in 'nextLink','@odata.nextLink','odata.nextLink','continuationToken','error','errors') {
        throw 'Incomplete or paginated migration inventory. No migration or provisioning is permitted.'
      }
    }
    return $value
  } finally { $token = $null }
}

function Assert-MaesterMigrationResourceType {
  param([string]$GroupId, $Resource)
  $id = $Resource['id']
  if (-not $id.StartsWith("$GroupId/providers/", [StringComparison]::OrdinalIgnoreCase) -or
      $id -match '[?#\\\s]' -or $id.Contains('..')) { throw 'Invalid resource in migration inventory.' }

  # ARM children append type/name pairs. An extension starts its own provider
  # namespace. A name equal to "providers" is still just a name.
  $parts = $id.Substring($GroupId.Length + 1).Split('/')
  if ($parts.Length % 2 -or $parts -contains '' -or $parts -contains '.') {
    throw 'Incomplete resource path in migration inventory.'
  }
  $type = ''
  for ($i = 0; $i -lt $parts.Length; $i += 2) {
    if ($parts[$i] -ieq 'providers') {
      if ($i + 3 -ge $parts.Length -or $parts[$i + 2] -ieq 'providers') {
        throw 'Incomplete provider path in migration inventory.'
      }
      $type = $parts[$i + 1]
    } else {
      $type += '/' + $parts[$i]
    }
  }
  if ($Resource['type'] -isnot [string] -or $type.Contains('%') -or
      -not [string]::Equals($type, $Resource['type'], [StringComparison]::OrdinalIgnoreCase)) {
    throw 'Migration resource type does not match its ARM ID.'
  }
}

function Get-MaesterMigrationRoleGuid {
  param([string]$DefinitionId, [string]$SubscriptionId, [string]$GroupId, [string]$AccountId)
  # The assignment can be inherited. A built-in definition may also be tenant-relative.
  if ($DefinitionId -notmatch '\A(?<scope>.*)/providers/Microsoft\.Authorization/roleDefinitions/(?<role>[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12})\z') {
    throw 'Invalid migration role definition ID.'
  }
  $roleId = $Matches.role
  $scope = $Matches.scope
  if ([guid]$roleId -eq [guid]::Empty -or
      ($scope -notin @('', "/subscriptions/$SubscriptionId", $GroupId, $AccountId) -and
       $scope -notmatch '\A/providers/Microsoft\.Management/managementGroups/(?!\.{1,2}\z)[a-z0-9_.()-]{1,90}\z')) {
    throw 'Invalid migration role definition ID.'
  }
  return $roleId
}

function Assert-MaesterKeylessProvisioning {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string]$SubscriptionId,
    [Parameter(Mandatory)][string]$TenantId,
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_().-]{1,90}(?<!\.)$')][string]$ResourceGroupName,
    [Parameter(Mandatory)][string]$EnvironmentName
  )
  $ErrorActionPreference = 'Stop'
  $values = Get-MaesterDeploymentValues -EnvironmentName $EnvironmentName -SubscriptionId $SubscriptionId -ResourceGroupName $ResourceGroupName
  if ([string]$values['AZURE_TENANT_ID'] -ine $TenantId) { throw 'Migration tenant differs from the selected environment.' }
  $null = Get-AzCliSubscriptionContext -SubscriptionId $SubscriptionId -TenantId $TenantId
  $groupId = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroupName"
  $context = @{ GroupId = $groupId; SubscriptionId = $SubscriptionId; TenantId = $TenantId }
  $group = Invoke-MaesterMigrationRead @context -Path "${groupId}?api-version=2021-04-01"
  if ($null -eq $group) { return } # Exact RG 404 only; authentication failures are not absence.
  if ($group['id'] -ine $groupId) { throw 'Migration resource-group identity mismatch.' }
  $resources = Invoke-MaesterMigrationRead @context -Path "$groupId/resources?api-version=2021-04-01"
  Assert-MaesterMigrationCollection $resources 'migration resources'
  $blockers = [Collections.Generic.List[string]]::new()
  $jobPrincipals = [Collections.Generic.List[string]]::new()
  $accounts = [Collections.Generic.List[object]]::new()
  foreach ($resource in $resources['value']) {
    Assert-MaesterMigrationResourceType -GroupId $groupId -Resource $resource
  }
  foreach ($resource in $resources['value']) {
    $id = $resource['id']
    switch ([string]$resource['type']) {
      'Microsoft.App/jobs' {
        $job = Invoke-MaesterMigrationRead @context -Path "${id}?api-version=2024-03-01"
        if ($job['id'] -ine $id -or -not $job['properties'] -or -not $job['identity']['principalId']) { throw 'Incomplete job migration inventory.' }
        $jobPrincipals.Add([string]$job['identity']['principalId'])
        foreach ($volume in $job['properties']['template']['volumes']) {
          if ([string]$volume['storageType'] -in @('AzureFile', 'NfsAzureFile')) { $blockers.Add("Job volume: $id/$($volume['name'])") }
        }
      }
      'Microsoft.App/managedEnvironments' {
        $storages = Invoke-MaesterMigrationRead @context -Path "$id/storages?api-version=2024-03-01"
        Assert-MaesterMigrationCollection $storages 'environment storage'
        foreach ($storage in $storages['value']) {
          if ($storage['properties'] -isnot [Collections.IDictionary] -or $storage['name'] -isnot [string] -or
              [string]::IsNullOrWhiteSpace($storage['name'])) { throw 'Incomplete environment storage entry.' }
          if ($storage['properties']['azureFile'] -or [string]$storage['name'] -eq 'scriptstorage') { $blockers.Add("Environment storage: $($storage['id'])") }
        }
      }
      'Microsoft.Storage/storageAccounts' {
        $account = Invoke-MaesterMigrationRead @context -Path "${id}?api-version=2023-05-01"
        if ($account['id'] -ine $id -or -not $account['properties']) { throw 'Incomplete storage migration inventory.' }
        $sharedKeyAccess = $account['properties']['allowSharedKeyAccess']
        if ($sharedKeyAccess -isnot [bool] -or $sharedKeyAccess) { $blockers.Add("Shared Key is not explicitly disabled: $id") }
        $accounts.Add($account)
      }
    }
  }
  foreach ($account in $accounts) {
    # atScope() includes ancestors, not descendants (Authorization REST 2022-04-01).
    # https://learn.microsoft.com/rest/api/authorization/role-assignments/list-for-scope
    $roles = Invoke-MaesterMigrationRead @context -Path "$($account['id'])/providers/Microsoft.Authorization/roleAssignments?`$filter=atScope()&api-version=2022-04-01"
    Assert-MaesterMigrationCollection $roles 'role assignment migration'
    foreach ($role in $roles['value']) {
      if ($role['properties'] -isnot [Collections.IDictionary] -or $role['properties']['principalId'] -isnot [string] -or
          [string]::IsNullOrWhiteSpace($role['properties']['principalId']) -or $role['properties']['roleDefinitionId'] -isnot [string] -or
          [string]::IsNullOrWhiteSpace($role['properties']['roleDefinitionId'])) { throw 'Incomplete role assignment entry.' }
      $roleId = Get-MaesterMigrationRoleGuid -DefinitionId $role['properties']['roleDefinitionId'] `
        -SubscriptionId $SubscriptionId -GroupId $groupId -AccountId $account['id']
      if ($role['properties']['principalId'] -in $jobPrincipals -and
          $roleId -in @('ba92f5b4-2d11-453d-a403-e96b0029c9fe', 'b7e6dc6d-f1e8-4753-8033-0f276bb0955b')) {
        $blockers.Add("Broad job Blob writer (Contributor/Owner): $($role['id'])")
      }
    }
  }
  if ($blockers.Count) {
    throw ("Keyless migration requires a separately reviewed, receipt-aware plan before provisioning. Preserve retained shares, grants and prior ownership receipts; this check changes nothing. Blockers: " + ($blockers -join '; '))
  }
}
Export-ModuleMember -Function Assert-MaesterKeylessProvisioning
