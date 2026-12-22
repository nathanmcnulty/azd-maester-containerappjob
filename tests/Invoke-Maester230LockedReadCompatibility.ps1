#Requires -Version 7.6
[CmdletBinding()]
param(
  [Parameter(Mandatory, ParameterSetName='Archives')][string]$PackageDirectory,
  [Parameter(Mandatory, ParameterSetName='Installed')][switch]$UseInstalledModules,
  [string]$RunnerPath = (Join-Path $PSScriptRoot '../scripts/Invoke-MaesterContainerJob.ps1'),
  [switch]$Baseline
)
$ErrorActionPreference = 'Stop'
$PSDefaultParameterValues["Invoke-Maester:SkipVersionCheck"] = $true
$work = [IO.Directory]::CreateTempSubdirectory('caj-locked-reads-').FullName
try {
  $pins = @{
    'Maester.2.3.0' = '95F720822D04271F5E15F4665BC017111DC72E17B97E5D0525CB4EC2FF5BD0B0'
    'Pester.6.2.0' = 'E6AC7418D4F12500269AACA58AE56CF1CAAFBBF1AFA2CEC334E289D1CF50A239'
    'Microsoft.Graph.Authentication.2.41.0' = '42E8B7A8BBA6AFD1910510D8108C1871EE5D12C5A4818CC4C36CA406369A7AFD'
  }
  if ($UseInstalledModules) {
    Import-Module Pester -RequiredVersion 6.2.0 -Force
    Import-Module Microsoft.Graph.Authentication -RequiredVersion 2.41.0 -Force
    Import-Module Maester -RequiredVersion 2.3.0 -Force
  } else {
    foreach ($package in 'Pester.6.2.0','Microsoft.Graph.Authentication.2.41.0','Maester.2.3.0') {
      $archive = Join-Path $PackageDirectory "$package.nupkg"
      if ((Get-FileHash $archive).Hash -cne $pins[$package]) { throw "Invalid package digest for $package" }
      $destination = Join-Path $work $package
      [IO.Compression.ZipFile]::ExtractToDirectory($archive, $destination)
      Import-Module (Join-Path $destination ($package -replace '\.\d+\.\d+\.\d+$','.psd1')) -Force
    }
  }
  $maesterModule = Get-Module Maester
  $global:CajFixtureScopes = & $maesterModule { @(Get-MtGraphScope) }
  $lockedTests = Join-Path $maesterModule.ModuleBase 'maester-tests'
  $ast = [Management.Automation.Language.Parser]::ParseFile($RunnerPath, [ref]$null, [ref]$null)
  Import-Module (Join-Path $PSScriptRoot '../scripts/Maester.AssessmentEvidence.psm1') -Force
  $definition = $ast.Find({
    param($node)
    $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq 'Repair-Maester230MdiDiscovery'
  }, $true)
  if ($definition) { . ([scriptblock]::Create($definition.Extent.Text)) }
  elseif (-not $Baseline) { throw 'Production MDI repair missing' }
  $runner = Get-Content $RunnerPath -Raw
  $configStart = $runner.IndexOf('$junitPath = Join-Path $tempRoot')
  $start = $runner.IndexOf('Write-Output "Running Invoke-Maester', $configStart)
  $config = [scriptblock]::Create($runner.Substring($configStart, $start - $configStart))
  $end = $runner.IndexOf('# Publish to web app', $start)
  if ($start -lt 0 -or $end -lt $start) { throw 'Production assessment block missing' }
  $invoke = [scriptblock]::Create($runner.Substring($start, $end - $start))
  function New-MaesterMailDispatchClaim { param($AccountName,$ExecutionName) }
  function Get-MgRequestContext { @{ MaxRetry = $retry } }
  function Set-MgRequestContext { param($MaxRetry); $script:retry = $MaxRetry }
  function Get-PlainToken { 'offline-token' }
  function Compress-GzipFile { param($SourcePath,$OutputPath) Copy-Item $SourcePath $OutputPath }
  function Set-BlobContent {
    param($AccountName,$Container,$BlobName,$SourcePath,$StorageToken,$ContentType,$AccessTier,$ContentEncoding)
    $uploads.Add($Container)
    Copy-Item $SourcePath (Join-Path $tempRoot "$Container.blob") -Force
  }
  foreach ($cmd in 'Connect-MgGraph','Connect-AzAccount','Invoke-RestMethod','Invoke-WebRequest') {
    Set-Item "function:global:$cmd" { throw 'Unexpected external transport' }
  }
  function global:Get-MgContext {
    @{ Environment = 'Global'; AuthType = 'ManagedIdentity'; Scopes = $global:CajFixtureScopes; TenantId = '11111111-1111-4111-8111-111111111111' }
  }
  function global:Get-MgEnvironment { param($Name) @{ GraphEndpoint = 'https://graph.microsoft.com' } }
  function global:Invoke-MgGraphRequest {
    [CmdletBinding()]
    param([string]$Method, [uri]$Uri, $Headers, $OutputType, $Body, [switch]$SkipHttpErrorCheck, $StatusCodeVariable)
    if ($Method -ceq 'POST' -and $Uri.OriginalString -ceq '/v1.0/users/fixture@example.invalid/sendMail') {
      if ($Body.message.toRecipients.Count -ne 1 -or $Body.message.toRecipients[0].emailAddress.address -cne 'fixture@example.invalid' -or
          $Body.message.subject -cne 'Maester Test Results' -or $retry -ne 0 -or $uploads.Count) { throw 'Unexpected mail binding or order' }
      $mail.Add($Uri.OriginalString)
      if ($case -ceq 'mail-uncertain') {
        $response = [Net.Http.HttpResponseMessage]::new([Net.HttpStatusCode]::ServiceUnavailable)
        throw [Microsoft.Graph.PowerShell.Authentication.Helpers.HttpResponseException]::new('Synthetic lost response', $response)
      }
      return
    }
    if ($Uri.Authority -cne 'graph.microsoft.com' -or $Method -cne 'GET') { throw 'Unexpected fixture transport.' }

    $path = $Uri.AbsolutePath
    $case = $global:EntitlementReadCase
    $global:EntitlementReadRequests.Add(($path + $Uri.Query))
    $status = switch ($case) {
      'service-forbidden' { if ($path -ceq '/beta/servicePrincipals/fixture-sp') { 403 } }
      'group-unauthorized' { if ($path -ceq '/beta/groups/fixture-group') { 401 } }
      'catalog-unavailable' { if ($path.EndsWith('/accessPackageCatalogs')) { 503 } }
      'objects-not-found' { if ($path -cin '/beta/servicePrincipals/fixture-sp', '/beta/groups/fixture-group') { 404 } }
      'policies-second-page' { if ($path.EndsWith('/accessPackageAssignmentPolicies') -and $Uri.Query -ceq '?page=2') { 403 } }
      'resources-second-page' { if ($path.EndsWith('/accessPackageResourceRoleScopes') -and $Uri.Query -ceq '?page=2') { 404 } }
      'approvers-second-page' { if ($path.EndsWith('/accessPackageAssignmentPolicies') -and $Uri.Query -ceq '?page=2&test=approvers') { 404 } }
    }
    if ($status) {
      $response = [Net.Http.HttpResponseMessage]::new([Net.HttpStatusCode]$status)
      throw [Microsoft.Graph.PowerShell.Authentication.Helpers.HttpResponseException]::new("Synthetic Graph status $status", $response)
    }

    if ($path -ceq '/beta/directory/recommendations') { return @{ value = @() } }
    if ($path -ceq '/beta/security/identities/healthIssues') {
      $json = switch ($case) {
        'mdi-open' {
          if (-not $Uri.Query) { '{"value":[],"@odata.nextLink":"https://graph.microsoft.com/beta/security/identities/healthIssues?page=2"}' }
          else { '{"value":[{"displayName":"Synthetic issue","status":"open","severity":"medium","domainNames":["example.invalid"],"sensorDNSNames":["sensor.example.invalid"],"recommendations":["Synthetic action"],"createdDateTime":"2026-01-01T00:00:00Z"}]}' }
        }
        'mdi-malformed' { '{"value":null}' }
        'mdi-alias-next' { '{"value":[],"@odata.NextLink":"https://graph.microsoft.com/beta/security/identities/healthIssues?page=2"}' }
        'mdi-keys-error' { '{"value":[],"Keys":[],"ERROR":{"code":"SyntheticFailure"}}' }
        'mdi-keys-next' { '{"value":[],"Keys":[],"@odata.NextLink":"https://graph.microsoft.com/beta/security/identities/healthIssues?page=2"}' }
        'mdi-alias-error' { '{"value":[],"Error":{"code":"SyntheticFailure"}}' }
        default { '{"value":[]}' }
      }
      if ($OutputType -eq 'Hashtable') { return (ConvertFrom-Json $json -AsHashtable) }
      if ($OutputType -cne 'HttpResponseMessage' -or -not $SkipHttpErrorCheck) { throw 'Expected raw MDI HTTP response' }
      $code = if ($case -eq 'mdi-denied' -or ($case -eq 'mdi-denied-page' -and $Uri.Query)) { 403 } else { 200 }
      if ($case -eq 'mdi-denied-page' -and -not $Uri.Query) {
        $json = '{"value":[],"@odata.nextLink":"https://graph.microsoft.com/beta/security/identities/healthIssues?page=2"}'
      }
      $response = [Net.Http.HttpResponseMessage]::new([Net.HttpStatusCode]$code)
      $response.Content = [Net.Http.StringContent]::new($json)
      return $response
    }
    $base = '/beta/identityGovernance/entitlementManagement'
    switch -CaseSensitive ($path) {
      '/v1.0/organization' { return [pscustomobject]@{ value = @(@{ displayName = 'Synthetic organization' }) } }
      '/v1.0/organization/11111111-1111-4111-8111-111111111111/branding/localizations/default/bannerLogo' { return }
      '/v1.0/subscribedSkus' {
        if ($case -ceq 'no-license') { return [pscustomobject]@{ value = @() } }
        return [pscustomobject]@{ value = @(@{ capabilityStatus = 'Enabled'; servicePlans = @(@{ servicePlanId = 'eec0eb4f-6444-4f95-aba0-50c24d67f998' }) }) }
      }
      "$base/accessPackageCatalogs" { return [pscustomobject]@{ value = @(@{ id = 'fixture-catalog'; displayName = 'Synthetic catalog' }) } }
      "$base/accessPackages" { return [pscustomobject]@{ value = @(@{ id = 'fixture-package'; displayName = 'Synthetic package'; catalogId = 'fixture-catalog' }) } }
      "$base/accessPackageCatalogs/fixture-catalog/accessPackageResources" {
        return [pscustomobject]@{ value = @(@{ id = 'fixture-resource'; originId = 'fixture-sp'; displayName = 'Synthetic resource'; resourceType = 'Application' }) }
      }
      "$base/accessPackages/fixture-package/assignmentPolicies" {
        return [pscustomobject]@{ value = @(@{ requestApprovalSettings = @{
          approvalStages = @(@{ primaryApprovers = @(@{ '@odata.type' = '#microsoft.graph.groupMembers'; groupId = 'fixture-group' }) })
        } }) }
      }
      "$base/accessPackageAssignmentPolicies" {
        $page = @{ value = @(@{ id = 'fixture-policy'; displayName = 'Synthetic policy'; requestorSettings = @{ acceptRequests = $false } }) }
        if ($case -ceq 'policies-second-page') { $page['@odata.nextLink'] = "https://graph.microsoft.com${path}?page=2" }
        if ($Uri.Query -match 'filter') {
          if ($case -ceq 'approvers-second-page') { $page['@odata.nextLink'] = "https://graph.microsoft.com${path}?page=2&test=approvers" }
          if ($case -cin 'ordinary', 'objects-not-found') {
            $page.value[0].requestApprovalSettings = @{
              isApprovalRequired = $true
              approvalStages = @(@{ primaryApprovers = @(@{ '@odata.type' = '#microsoft.graph.groupMembers'; groupId = 'fixture-group' }) })
            }
          }
        }
        return [pscustomobject]$page
      }
      "$base/accessPackages/fixture-package/accessPackageResourceRoleScopes" {
        $page = @{ value = @(@{ accessPackageResourceScope = @{ originId = 'other-sp' } }) }
        if ($case -ceq 'resources-second-page') { $page['@odata.nextLink'] = "https://graph.microsoft.com${path}?page=2" }
        return [pscustomobject]$page
      }
      '/beta/servicePrincipals/fixture-sp' { return [pscustomobject]@{ id = 'fixture-sp'; appRoles = @() } }
      '/beta/groups/fixture-group' { return [pscustomobject]@{ id = 'fixture-group' } }
      '/beta/groups/fixture-group/members' { return [pscustomobject]@{ value = @(@{ id = 'fixture-member' }) } }
      default { throw 'Unexpected synthetic Graph route.' }
    }
  }


  $names = if ($Baseline) { 'mdi-empty','resources-second-page','approvers-second-page','ordinary' } else {
    'mdi-empty','mdi-open','mdi-denied','mdi-malformed','mdi-denied-page','mdi-alias-next','mdi-alias-error','mdi-keys-error','mdi-keys-next','ordinary','no-license','objects-not-found',
    'service-forbidden','group-unauthorized','catalog-unavailable','policies-second-page','resources-second-page','approvers-second-page','mail-uncertain','mail-disabled'
  }
  foreach ($case in $names) {
    $global:EntitlementReadCase = $case
    $global:EntitlementReadRequests = [Collections.Generic.List[string]]::new()
    $uploads = [Collections.Generic.List[string]]::new()
    $tempRoot = Join-Path $work $case
    $testsPath = Join-Path $tempRoot 'tests'
    $relative = @()
    if ($case.StartsWith('mdi-') -or -not $Baseline) { $relative += 'Maester/Defender/Test-MtMdiHealthIssues.Tests.ps1' }
    if (-not $case.StartsWith('mdi-')) {
      $relative += foreach ($name in 'ValidResourceRoles','DeletedGroups','InactivePolicies','OrphanedResources','ValidApprovers') {
        "Maester/Entra/Test-MtEntitlementManagement$name.Tests.ps1"
      }
    }
    foreach ($file in $relative) {
      $dest = Join-Path $testsPath $file
      $null = New-Item -ItemType Directory (Split-Path $dest) -Force
      Copy-Item (Join-Path $lockedTests $file) $dest
    }
    Set-Content (Join-Path $testsPath 'Sentinel.Tests.ps1') "Describe 'Offline sentinel' { It 'FIXTURE.1: succeeds' { 1 | Should -Be 1 } }"
    foreach ($core in @{
      'Test-MtTenantCreationRestricted.Tests.ps1' = 'MT.1068'
      'Test-MtSecurityGroupCreationRestricted.Tests.ps1' = 'MT.1069'
    }.GetEnumerator()) {
      $null = New-Item -ItemType Directory (Join-Path $testsPath 'Maester/Entra') -Force
      Set-Content (Join-Path $testsPath "Maester/Entra/$($core.Key)") "Describe 'Offline core control' { It '$($core.Value): passes' { 1 | Should -Be 1 } }"
    }
    $StorageAccountName = 'fixture'; $ExportContainer = 'archive'; $DashboardContainer = 'latest'
    $MailRecipient = if ($case -ceq 'mail-disabled') { '' } else { 'fixture@example.invalid' }
    $executionName = 'offline-fixture'; $script:retry = 3
    $mail = [Collections.Generic.List[string]]::new()
    $EnableApprovedDrift = $EnableCustomTests = $EnableMaester300Evidence = $EnableCaddyViewerProjection = $false
    $WebAppName = $null
    if (-not $Baseline) { Repair-Maester230MdiDiscovery -TestsPath $testsPath }
    . $config
    $maesterInvokeParameters.SkipGraphConnect = $true
    Set-Content (Join-Path $tempRoot 'latest.blob') 'last good'
    $maesterOutput = @(); $decision = 'accepted'
    try { . $invoke | Out-Null } catch { $decision = $_.Exception.Message }
    $rows = @($maesterOutput | Where-Object { $_.PSObject.Properties['Tests'] } | ForEach-Object { $_.Tests } | ForEach-Object { "$($_.Id)=$($_.Result)" })
    $continuation = [bool]($global:EntitlementReadRequests -match '\?page=2(?:&|$)')
    [pscustomobject]@{ Case=$case; Decision=$decision; Uploads=$uploads.Count; Mail=$mail.Count; Rows=$rows; Continuation=$continuation } | ConvertTo-Json -Compress
    $expected = switch -Wildcard ($case) {
      'mdi-empty' { if ($Baseline) { 'assessment.junitErrors' } else { 'accepted' }; break }
      'mdi-open' { 'accepted'; break }
      'mdi-*' { 'assessment.junitErrors' }
      'approvers-second-page' { if ($Baseline) { 'accepted' } else { 'Invoke-Maester failed: assessment.entitlementReadIncomplete' } }
      'resources-second-page' { if ($Baseline) { 'accepted' } else { 'Invoke-Maester failed: assessment.entitlementReadIncomplete' } }
      'policies-second-page' { 'Invoke-Maester failed: assessment.entitlementReadIncomplete' }
      'service-forbidden' { 'Invoke-Maester failed: assessment.entitlementReadIncomplete' }
      'group-unauthorized' { 'Invoke-Maester failed: assessment.entitlementReadIncomplete' }
      'catalog-unavailable' { 'Invoke-Maester failed: assessment.entitlementReadIncomplete' }
      'mail-uncertain' { 'assessment.mailDispatchUnverified' }
      default { 'accepted' }
    }
    $expectedMail = if ($case -ne 'mail-disabled' -and $expected -in 'accepted','assessment.mailDispatchUnverified') { 1 } else { 0 }
    if ($mail.Count -ne $expectedMail -or $retry -ne 3) { throw "Unexpected mail behavior for $case." }
    if ($decision -cne $expected -or $uploads.Count -ne $(if ($expected -eq 'accepted') { 2 } else { 0 })) { throw "Unexpected result for $case." }
    if ($expected -ne 'accepted' -and (Get-Content (Join-Path $tempRoot 'latest.blob') -Raw).Trim() -cne 'last good') {
      throw "Last-good report changed for $case."
    }
    if ($case -ceq 'mdi-empty' -and -not $Baseline -and 'MT.1059=Skipped' -cnotin $rows) { throw 'Missing confirmed empty result' }
    if ($case -ceq 'mdi-open' -and -not ($rows -cmatch '^MT\.1059\..+=Failed$')) { throw 'Missing populated policy finding' }
    if ($case -ceq 'objects-not-found' -and ('MT.1106=Failed' -cnotin $rows -or 'MT.1107=Failed' -cnotin $rows -or 'MT.1109=Failed' -cnotin $rows)) { throw 'Legitimate 404 findings lost' }
    if ($case -ceq 'no-license' -and ($global:EntitlementReadRequests -match '/entitlementManagement/')) {
      throw 'The no-license case unexpectedly made an entitlement read.'
    }
    if ($case -match 'second-page|mdi-open|mdi-denied-page' -and -not $continuation) { throw "Missing continuation for $case." }
  }
}
finally { Remove-Item -LiteralPath $work -Recurse -Force }
