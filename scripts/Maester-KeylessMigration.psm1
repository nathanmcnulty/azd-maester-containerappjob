# Read-only fail-closed gate. This module never rewrites ownership receipts,
# removes grants, disables keys, deletes storage registrations, or deletes data.
Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'vendor/Azd.MaesterHooks/Maester-SetupHelpers.psm1')
. (Join-Path $PSScriptRoot 'Resolve-DeploymentTargets.ps1')

function Invoke-MaesterMigrationRead {
  param([string]$Path, [string]$GroupId, [string]$SubscriptionId, [string]$TenantId)
  if (-not $Path.StartsWith("$GroupId/", [StringComparison]::OrdinalIgnoreCase) -and $Path.Split('?')[0] -ine $GroupId) { throw 'Migration inventory escaped its selected resource group.' }
  if ($Path -match '[#\s]' -or $Path.Contains('..')) { throw 'Invalid migration inventory path.' }
  $token = Get-AzCliAccessToken -Resource 'https://management.azure.com/' -SubscriptionId $SubscriptionId -TenantId $TenantId
  if ([string]::IsNullOrWhiteSpace($token)) { throw 'No verified ARM token is available for migration inventory.' }
  try {
    try { $response = Invoke-WebRequest -Method GET -Uri "https://management.azure.com$Path" -Headers @{ Authorization = "Bearer $token" } -MaximumRedirection 0 -SkipHttpErrorCheck -TimeoutSec 60 -OperationTimeoutSeconds 60 -ErrorAction Stop }
    catch { throw 'Unable to read the exact migration target. No migration or provisioning is permitted.' }
    if ($response.StatusCode -eq 404 -and $Path.Split('?')[0] -ieq $GroupId) { return $null }
    if ($response.StatusCode -ne 200) { throw 'Migration inventory is incomplete. No migration or provisioning is permitted.' }
    try { $value = $response.Content | ConvertFrom-Json -AsHashtable -ErrorAction Stop }
    catch { throw 'Malformed migration inventory. No migration or provisioning is permitted.' }
    if ($value -isnot [Collections.IDictionary] -or $value['nextLink']) { throw 'Incomplete or paginated migration inventory. No migration or provisioning is permitted.' }
    return $value
  } finally { $token = $null }
}

function Assert-MaesterKeylessProvisioning {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string]$SubscriptionId,
    [Parameter(Mandatory)][string]$TenantId,
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_().-]{1,90}(?<!\.)$')][string]$ResourceGroupName,
    [Parameter(Mandatory)][string]$EnvironmentName,
    [switch]$PassThru
  )
  $ErrorActionPreference = 'Stop'
  $values = Get-MaesterDeploymentValues -EnvironmentName $EnvironmentName -SubscriptionId $SubscriptionId -ResourceGroupName $ResourceGroupName
  if ([string]$values['AZURE_TENANT_ID'] -ine $TenantId) { throw 'Migration tenant differs from the selected environment.' }
  $null = Get-AzCliSubscriptionContext -SubscriptionId $SubscriptionId -TenantId $TenantId
  $groupId = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroupName"
  $context = @{ GroupId = $groupId; SubscriptionId = $SubscriptionId; TenantId = $TenantId }
  $group = Invoke-MaesterMigrationRead @context -Path "${groupId}?api-version=2021-04-01"
  if ($null -eq $group) {
    if ($PassThru) { return [pscustomobject]@{ EnvironmentValues = $values; Jobs = @() } }
    return
  } # Exact RG 404 only; authentication failures are not absence.
  if ($group['id'] -ine $groupId) { throw 'Migration resource-group identity mismatch.' }
  $resources = Invoke-MaesterMigrationRead @context -Path "$groupId/resources?api-version=2021-04-01"
  if (-not $resources.Contains('value') -or $null -eq $resources['value']) { throw 'Missing migration resources inventory.' }
  $blockers = [Collections.Generic.List[string]]::new()
  $jobPrincipals = [Collections.Generic.List[string]]::new()
  $inspectedJobs = [Collections.Generic.List[object]]::new()
  $accounts = [Collections.Generic.List[object]]::new()
  foreach ($resource in $resources['value']) {
    $id = [string]$resource['id']
    if (-not $id.StartsWith("$groupId/providers/", [StringComparison]::OrdinalIgnoreCase) -or $id -match '[?#\s]' -or $id.Contains('..')) { throw 'Invalid resource in migration inventory.' }
    switch ([string]$resource['type']) {
      'Microsoft.App/jobs' {
        $job = Invoke-MaesterMigrationRead @context -Path "${id}?api-version=2024-03-01"
        if ($job['id'] -ine $id -or -not $job['properties'] -or -not ($job['identity'] -is [Collections.IDictionary]) -or -not $job['identity']['principalId']) { throw 'Incomplete job migration inventory.' }
        $jobPrincipals.Add([string]$job['identity']['principalId'])
        $template = if ($job['properties'] -is [Collections.IDictionary] -and $job['properties'].Contains('template')) { $job['properties']['template'] } else { $null }
        if ($template -is [Collections.IDictionary] -and $template.Contains('volumes') -and $null -ne $template['volumes']) {
          foreach ($volume in @($template['volumes'])) {
            if ($volume -is [Collections.IDictionary] -and [string]$volume['storageType'] -in @('AzureFile', 'NfsAzureFile')) { $blockers.Add("Job volume: $id/$($volume['name'])") }
          }
        }
        $hasContainersKey = ($template -is [Collections.IDictionary] -and $template.Contains('containers'))
        $rawContainers = $null
        if ($hasContainersKey) { $rawContainers = $template['containers'] }
        $jobName = if ($job.Contains('name') -and -not [string]::IsNullOrWhiteSpace([string]$job['name'])) { [string]$job['name'] } else { ($id -split '/')[-1] }
        $jobType = if ($job.Contains('type') -and -not [string]::IsNullOrWhiteSpace([string]$job['type'])) { [string]$job['type'] } else { 'Microsoft.App/jobs' }
        $jobTags = if ($job.Contains('tags')) { $job['tags'] } else { $null }
        $identityType = if ($job['identity'].Contains('type')) { [string]$job['identity']['type'] } else { '' }
        $inspectedJobs.Add([pscustomobject]@{
          Id            = [string]$job['id']
          Name          = $jobName
          Type          = $jobType
          Tags          = $jobTags
          IdentityType  = $identityType
          PrincipalId   = [string]$job['identity']['principalId']
          HasContainers = $hasContainersKey
          Containers    = $rawContainers
        })
      }
      'Microsoft.App/managedEnvironments' {
        $storages = Invoke-MaesterMigrationRead @context -Path "$id/storages?api-version=2024-03-01"
        if (-not $storages.Contains('value') -or $null -eq $storages['value']) { throw 'Missing environment storage inventory.' }
        foreach ($storage in $storages['value']) {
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
    if (-not $roles.Contains('value') -or $null -eq $roles['value']) { throw 'Missing role assignment migration inventory.' }
    foreach ($role in $roles['value']) {
      if ($role['properties']['principalId'] -in $jobPrincipals -and
          ([string]$role['properties']['roleDefinitionId']).Split('/')[-1] -in @('ba92f5b4-2d11-453d-a403-e96b0029c9fe', 'b7e6dc6d-f1e8-4753-8033-0f276bb0955b')) {
        $blockers.Add("Broad job Blob writer (Contributor/Owner): $($role['id'])")
      }
    }
  }
  if ($blockers.Count) {
    throw ("Keyless migration requires a separately reviewed, receipt-aware plan before provisioning. Preserve retained shares, grants and prior ownership receipts; this check changes nothing. Blockers: " + ($blockers -join '; '))
  }
  if ($PassThru) {
    return [pscustomobject]@{ EnvironmentValues = $values; Jobs = @($inspectedJobs) }
  }
}

function Get-InventoryJobTagValue {
  param($Tags, [string]$Key)
  if ($null -eq $Tags) { return $null }
  if ($Tags -is [Collections.IDictionary]) {
    foreach ($k in $Tags.Keys) {
      if ([string]$k -ieq $Key) { return [string]$Tags[$k] }
    }
    return $null
  }
  $prop = $Tags.PSObject.Properties | Where-Object { $_.Name -ieq $Key } | Select-Object -First 1
  if ($null -ne $prop) { return [string]$prop.Value }
  return $null
}

function Resolve-MaesterInventoryTargetJob {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][Collections.IDictionary]$EnvironmentValues,
    [AllowEmptyCollection()][object[]]$Jobs = @(),
    [Parameter(Mandatory)][string]$SubscriptionId,
    [Parameter(Mandatory)][string]$ResourceGroupName,
    [Parameter(Mandatory)][string]$EnvironmentName,
    [string]$SolutionName = 'container-app-job'
  )

  $ErrorActionPreference = 'Stop'
  $outName = if ($EnvironmentValues.Contains('containerAppJobName')) { [string]$EnvironmentValues['containerAppJobName'] } else { '' }
  $outPrincipal = if ($EnvironmentValues.Contains('containerAppJobPrincipalId')) { [string]$EnvironmentValues['containerAppJobPrincipalId'] } else { '' }
  $setupName = if ($EnvironmentValues.Contains('CONTAINER_JOB_NAME')) { [string]$EnvironmentValues['CONTAINER_JOB_NAME'] } else { '' }
  $setupPrincipal = if ($EnvironmentValues.Contains('CONTAINER_JOB_MI_PRINCIPAL_ID')) { [string]$EnvironmentValues['CONTAINER_JOB_MI_PRINCIPAL_ID'] } else { '' }

  $hasAnyOutput = -not [string]::IsNullOrWhiteSpace($outName) -or
    -not [string]::IsNullOrWhiteSpace($outPrincipal) -or
    -not [string]::IsNullOrWhiteSpace($setupName) -or
    -not [string]::IsNullOrWhiteSpace($setupPrincipal)

  if ($hasAnyOutput) {
    $parsedPrincipal = [guid]::Empty
    if ($outName -notmatch '^[A-Za-z0-9][A-Za-z0-9-]{0,78}[A-Za-z0-9]$' -or
        -not [guid]::TryParse($outPrincipal, [ref]$parsedPrincipal) -or
        $parsedPrincipal -eq [guid]::Empty) {
      throw 'Partial or invalid deployment outputs: containerAppJobName and containerAppJobPrincipalId must both identify the target Container App Job.'
    }
    if (-not [string]::IsNullOrWhiteSpace($setupName) -and $setupName -ine $outName) {
      throw 'Conflicting deployment outputs: CONTAINER_JOB_NAME differs from containerAppJobName.'
    }
    if (-not [string]::IsNullOrWhiteSpace($setupPrincipal) -and $setupPrincipal -ine $outPrincipal) {
      throw 'Conflicting deployment outputs: CONTAINER_JOB_MI_PRINCIPAL_ID differs from containerAppJobPrincipalId.'
    }

    $expectedId = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroupName/providers/Microsoft.App/jobs/$outName"
    $matchingJobs = @($Jobs | Where-Object { $null -ne $_ -and [string]$_.Id -ieq $expectedId })
    if ($matchingJobs.Count -ne 1) {
      throw "Stale deployment output: Container App Job '$outName' was not found at '$expectedId'."
    }
    $target = $matchingJobs[0]
    $workload = Get-InventoryJobTagValue -Tags $target.Tags -Key 'workload'
    $solution = Get-InventoryJobTagValue -Tags $target.Tags -Key 'solution'
    $environment = Get-InventoryJobTagValue -Tags $target.Tags -Key 'environment'
    $managedBy = Get-InventoryJobTagValue -Tags $target.Tags -Key 'managedBy'
    if ([string]$target.Name -ine $outName -or
        [string]$target.Type -ine 'Microsoft.App/jobs' -or
        $workload -ine 'maester' -or $solution -ine $SolutionName -or
        $environment -ine $EnvironmentName -or $managedBy -ine 'azd' -or
        [string]$target.PrincipalId -ine $outPrincipal -or
        [string]$target.IdentityType -notmatch '(^|,\s*)SystemAssigned($|\s*,)') {
      throw "Stale or conflicting deployment output: Container App Job '$outName' does not match its exact scope, tags, and system-assigned identity."
    }
    return $target
  }

  $jobList = @($Jobs | Where-Object { $null -ne $_ })
  if ($jobList.Count -eq 0) {
    return $null
  }

  $exactMatches = [Collections.Generic.List[object]]::new()
  $unclassified = [Collections.Generic.List[object]]::new()
  foreach ($job in $jobList) {
    $workload = Get-InventoryJobTagValue -Tags $job.Tags -Key 'workload'
    $solution = Get-InventoryJobTagValue -Tags $job.Tags -Key 'solution'
    $environment = Get-InventoryJobTagValue -Tags $job.Tags -Key 'environment'
    $managedBy = Get-InventoryJobTagValue -Tags $job.Tags -Key 'managedBy'

    $isExact = ($workload -ieq 'maester' -and $solution -ieq $SolutionName -and $environment -ieq $EnvironmentName -and $managedBy -ieq 'azd')
    $isExplicitlyUnrelated = (
      (-not [string]::IsNullOrWhiteSpace($workload) -and $workload -ine 'maester') -or
      (-not [string]::IsNullOrWhiteSpace($solution) -and $solution -ine $SolutionName) -or
      (-not [string]::IsNullOrWhiteSpace($environment) -and $environment -ine $EnvironmentName) -or
      (-not [string]::IsNullOrWhiteSpace($managedBy) -and $managedBy -ine 'azd')
    )

    if ($isExact) {
      $exactMatches.Add($job)
    }
    elseif (-not $isExplicitlyUnrelated) {
      $unclassified.Add($job)
    }
  }

  if ($exactMatches.Count -gt 1) {
    throw "Ambiguous Container App Job targets in resource group '$ResourceGroupName' ($($exactMatches.Count) matching candidates). Reconcile target outputs explicitly before provisioning."
  }
  if ($unclassified.Count -gt 0) {
    $names = (@($unclassified | ForEach-Object { [string]$_.Name }) -join ', ')
    throw "Unclassified Container App Job(s) ($names) in resource group '$ResourceGroupName' require explicit target reconciliation before provisioning."
  }
  if ($exactMatches.Count -eq 0) {
    return $null
  }

  $selected = $exactMatches[0]
  $parsedSelectedPrincipal = [guid]::Empty
  $expectedSelectedId = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroupName/providers/Microsoft.App/jobs/$($selected.Name)"
  if ([string]$selected.Id -ine $expectedSelectedId -or
      [string]$selected.Type -ine 'Microsoft.App/jobs' -or
      -not [guid]::TryParse([string]$selected.PrincipalId, [ref]$parsedSelectedPrincipal) -or
      $parsedSelectedPrincipal -eq [guid]::Empty -or
      [string]$selected.IdentityType -notmatch '(^|,\s*)SystemAssigned($|\s*,)') {
    throw "Selected Container App Job '$($selected.Name)' does not match its expected scope and system-assigned identity."
  }
  return $selected
}

Export-ModuleMember -Function Assert-MaesterKeylessProvisioning, Resolve-MaesterInventoryTargetJob
