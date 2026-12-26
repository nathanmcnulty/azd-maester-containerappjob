# Run the caller's own profile against the real planner, expansion and Pester.
# Keep transport synthetic, including the Azure session required for storage.
Protect-MaesterTransport
$state.ConnectedAD = $SimulateConnectedAD.IsPresent
& (Get-Module Maester) {
  param($State)
  $script:Offline = $State
  $catalogPath = Join-Path (Get-Module Maester).ModuleBase 'Maester.TestCatalog.json'
  $catalog = (Get-Content -LiteralPath $catalogPath -Raw | ConvertFrom-Json).Tests
  $script:Plans = @(foreach ($license in ($catalog.License -split '&' | Sort-Object -Unique)) {
    $id = if ($license -ceq 'AAD_PREMIUM_P2') { 'eec0eb4f-6444-4f95-aba0-50c24d67f998' } else { [guid]::Empty }
    @{ servicePlanName = $license; servicePlanId = $id }
  })
  # Leave the five relevant control bodies and both instance sources intact.
  $script:NewItemOriginal = (Get-Command New-MtNativeWorkItem).ScriptBlock
  function script:Test-CajSynthetic { $true }
  function script:New-MtNativeWorkItem {
    param($PlanRow,$Id,$Module,$Parameters,$Instance)
    $item = & $script:NewItemOriginal @PSBoundParameters
    if ($PlanRow.Test.Id -cnotin 'MT.1068','MT.1069','MT.1070','MT.1024','MT.1059') {
      $item.Command = 'Test-CajSynthetic'
      $item.Parameters = @{}
    }
    $item
  }

  $script:OriginalConnection = (Get-Command Test-MtConnection).ScriptBlock
  function script:Test-MtConnection {
    [CmdletBinding()]
    param([string[]]$Service)
    if ('ActiveDirectory' -cin $Service -and -not $script:Offline.ConnectedAD) {
      # The locked AD probe only reads local session state.
      return (& $script:OriginalConnection -Service ActiveDirectory)
    }
    $true
  }

  function script:Get-MgContext {
    [pscustomobject]@{
      TenantId = '11111111-1111-4111-8111-111111111111'
      ClientId = '22222222-2222-4222-8222-222222222222'
      AuthType = 'AppOnly'
      Account = ''
      Environment = 'Global'
      Scopes = @('Policy.Read.All')
    }
  }

  function script:Invoke-MgGraphRequest {
    [CmdletBinding()]
    param([string]$Uri, [string]$OutputType)
    if ($Uri -cne '/v1.0/organization/11111111-1111-4111-8111-111111111111/branding/localizations/default/bannerLogo' -or
        $OutputType -cne 'HttpResponseMessage') {
      $script:TransportAttempts.Add($Uri)
      throw 'Unexpected fixture Graph SDK read.'
    }
    [Net.Http.HttpResponseMessage]::new([Net.HttpStatusCode]::NotFound)
  }

  function script:Invoke-MtGraphRequest {
    [CmdletBinding()]
    param([string]$RelativeUri, [string]$ApiVersion, [string]$OutputType)
    switch -CaseSensitive ($RelativeUri) {
      'organization' { @{ id = '11111111-1111-4111-8111-111111111111'; displayName = 'Offline fixture' } }
      'subscribedSkus' { if ($script:Offline.Mode -ne 'license') { @{ capabilityStatus = 'Enabled'; servicePlans = $script:Plans } } }
      'policies/deviceRegistrationPolicy' {
        @{ azureADJoin = @{ allowedToJoin = @{ '@odata.type' = '#microsoft.graph.noDeviceRegistrationMembership' } } }
      }
      'directory/recommendations?$expand=impactedResources' {
        @{ value = @(foreach ($id in 'one','two') {
          @{ id = "fixture_$id"; displayName = "Fixture $id"; priority = 'medium'; status = 'completedBySystem'
             recommendationType = $id; actionSteps = @(); insights = 'fixture' }
        }) }
      }
      'security/identities/healthIssues' { @{ value = @() } }
      'policies/authorizationPolicy?$select=defaultUserRolePermissions' {
        @{ defaultUserRolePermissions = @{ allowedToCreateTenants = $false; allowedToCreateSecurityGroups = $script:Offline.Mode -ne 'clean' } }
      }
      default { $script:TransportAttempts.Add($RelativeUri); throw "Unexpected fixture Graph read: $RelativeUri" }
    }
  }
} $state

# Forward the caller's exact parameters. Mutations happen only after the real
# engine returns. Report mutations retain the original plan and raw NUnit3.
function Invoke-ProfileProbe {
  [CmdletBinding()]
  param($Parameters,[ref]$NativePlan)
  if ($Parameters.ContainsKey('TestId') -or $Parameters.SkipBuiltIn -or
      -not $Parameters.SkipPack -or -not $Parameters.SkipGraphConnect -or
      'MT.1060' -cnotin $Parameters.ExcludeTestId) { throw 'Unexpected profile invocation.' }
  $state.CandidateRun = [guid]$Parameters.Config.Metadata.RunId
  $result = Maester.AssessmentEvidence\Invoke-Maester300WithPlan @PSBoundParameters
  $plan = $NativePlan.Value
  if ($plan.Controls.Count -ne 914) { throw 'Missing native decisions.' }
  $file = Join-Path $Parameters.Path 'Custom/Pilot.Tests.ps1'
  $htmlPath = Join-Path $Parameters.OutputFolder 'assessment.html'
  $child = $result.Tests | Where-Object Id -CEQ 'MT.1024.two'
  if ($state.Mode -ceq 'policy') {
    $tags = if ($state.ConnectedAD) { 'Preview,LongRunning' } else { 'Preview,LongRunning,AD' }
    if ($plan.Defaults.Connected -ne $state.ConnectedAD -or
        ($plan.Defaults.Tags -join ',') -cne $tags -or ($plan.Defaults.Automatic -join ',') -cne $tags -or
        ($result.Selection.ExcludeTag -join ',') -cne $tags) { throw 'Unexpected locked defaults.' }
    Write-Host "Verified native defaults $tags and ActiveDirectory=$($state.ConnectedAD)."
    & (Get-Module Maester.AssessmentEvidence) {
      param($Observed,$Rows,$Directory)
      foreach ($case in 'original','duplicate-id','unknown-id','missing-auto','duplicate-tag','opposite-state') {
        $copy = $Observed.Clone()
        $copy.Defaults = $Observed.Defaults.Clone()
        switch ($case) {
          'duplicate-id' { $copy.RequestedIds += $copy.RequestedIds[0] }
          'unknown-id' {
            $copy.Defaults.ExcludedIds = $Observed.Defaults.ExcludedIds.Clone()
            $copy.Defaults.ExcludedIds[0] = 'OTHER.1'
          }
          'missing-auto' { $copy.Defaults.Automatic = @('Preview') }
          'duplicate-tag' { $copy.Defaults.Tags += 'Preview' }
          'opposite-state' { $copy.Defaults.Connected = -not $copy.Defaults.Connected }
        }
        try {
          $null = Get-Maester300Coverage -Rows $Rows -NativePlan $copy -RunId $copy.RunId -OutputDirectory $Directory -EnabledWorkloads @()
          if ($case -cne 'original') { throw "Accepted plan drift $case" }
        } catch {
          if ($case -ceq 'original' -or $_.Exception.Message -cnotin 'assessment.v3.defaultTags','assessment.nativePlanMismatch') { throw }
          Write-Host "Rejected native plan drift $case."
        }
      }
    } $plan $result.Tests $Parameters.OutputFolder
    $decisions = $plan.Controls.Values
    if (@($decisions | Where-Object Reason -CEQ 'Preview').Count -ne 40 -or
        @($decisions | Where-Object Reason -CEQ 'LongRunning').Count -ne 16 -or
        @($decisions | Where-Object Disposition -CEQ 'Run').Count -ne 313 -or
        $plan.Families['MT.1024'].Ids.Count -ne 2 -or -not $plan.Families['MT.1059'].Empty -or
        $child.Result -cne 'Passed' -or $plan.Controls['MT.1070'].Disposition -cne 'Run') {
      throw 'Unexpected Graph decisions or family expansion.'
    }
    foreach ($id in 'CIS.M365.9.1.1','CISA.MS.AAD.4.1','CIS.M365.1.2.2','CIS.M365.8.6.1','MT.1060') {
      if ($plan.Controls[$id].Reason -cne 'ExcludedById') { throw "Unexpected selection of $id." }
    }
    $teamsOnly = Get-Maester300Profile -EnabledWorkloads Teams
    $exchangeOnly = Get-Maester300Profile -EnabledWorkloads ExchangeOnline,SecurityCompliance
    if (-not $teamsOnly.Excluded.Contains('CIS.M365.8.6.1') -or
        -not $exchangeOnly.Excluded.Contains('CIS.M365.8.6.1') -or
        $exchangeOnly.Excluded.Contains('CIS.M365.1.2.2')) { throw 'Mixed-service exclusion failed.' }
    Write-Host '914 native decisions, 545 excluded, 40 Preview, 16 LongRunning, 313 runnable. MT.1024.one/two, empty MT.1059, executed MT.1070.'
    Write-Host "CAJ.3001 file SHA256 $((Get-FileHash $file).Hash)"
  }
  if ($state.Mode -ceq 'coverage-workload-valid') {
    $enabled = @('Azure','ExchangeOnline','SecurityCompliance','Teams')
    $catalog = (Get-Maester300Profile -EnabledWorkloads $enabled).Tests
    if ($plan.Controls['CIS.M365.8.6.1'].Disposition -cne 'Run') { throw 'Enabled mixed-service control missing.' }
    foreach ($workload in $enabled) {
      $missing = @($catalog | Where-Object { $workload -cin $_.Service -and $plan.Controls[$_.Id].Disposition -ceq 'Run' })
      if (-not $missing.Count) { throw "No controls for $workload." }
      $remaining = @($result.Tests | Where-Object Id -CNotIn $missing.Id)
      try {
        & (Get-Module Maester.AssessmentEvidence) {
          param($Rows,$Plan,$Directory)
          Get-Maester300Coverage -Rows $Rows -NativePlan $Plan -RunId $Plan.RunId -OutputDirectory $Directory `
            -EnabledWorkloads @('Azure','ExchangeOnline','SecurityCompliance','Teams')
        } $remaining $plan $Parameters.OutputFolder
        throw "Accepted missing $workload controls."
      } catch { if ($_.Exception.Message -cne 'assessment.nativeMembershipMismatch') { throw } }
      Write-Host "Rejected omitted $workload controls."
    }
  }
  switch ($state.Mode) {
    'rewrite-after-validation' {
      $state.OriginalReportPath = $htmlPath
      $state.OriginalReportBytes = [IO.File]::ReadAllBytes($htmlPath)
    }
    'digest' { Add-Content -LiteralPath $file -Value '# changed after execution' }
    'foreign-plan' { $plan.RunId = [guid]::NewGuid().ToString('D') }
    'disabled-config' { $plan.Controls['MT.1070'].Disposition = 'NotRun'; $plan.Controls['MT.1070'].Reason = 'DisabledByConfig' }
    'incomplete-expansion' { $plan.Families['MT.1024'].Complete = $false }
    'license' {
      $skips = @($plan.Controls.Values | Where-Object Reason -CEQ 'LicenseNotFound')
      if ($skips.Count -ne 148) { throw 'Expected genuine license skips.' }
      Write-Host "Observed $($skips.Count) license skips."
    }
    default {
      switch ($state.Mode) {
        'dropped-child' { $result.Tests = @($result.Tests | Where-Object Id -CNE 'MT.1024.two'); $result.TotalCount--; $result.PassedCount-- }
        'extra-child' {
          $extra = $child.PSObject.Copy()
          $extra.Id = $extra.InstanceId = 'MT.1024.three'
          $result.Tests += $extra
          $result.TotalCount++
          $result.PassedCount++
        }
        'wrong-parent' { $child.ParentId = 'MT.1059' }
        'wrong-instance' { $child.InstanceId = 'MT.1024.one' }
        'wrong-empty-reason' { ($result.Tests | Where-Object Id -CEQ 'MT.1059').ReasonCode = 'TestSkipped' }
        'wrong-file' { $child.ScriptBlockFile = 'foreign.ps1' }
        'wrong-source' { $child.Source = 'foreign' }
        'wrong-pester' { ($result.Tests | Where-Object Id -CEQ 'CAJ.3001').Id = 'CAJ.3002' }
        'omitted-singleton' { $result.Tests = @($result.Tests | Where-Object Id -CNE 'MT.1070'); $result.TotalCount--; $result.PassedCount-- }
        'core-skipped' {
          $core = $result.Tests | Where-Object Id -CEQ 'MT.1068'
          $core.Result = 'Skipped'
          $core.ReasonCode = 'ServiceNotConnected'
          $result.PassedCount--
          $result.SkippedCount++
        }
        default { return $result }
      }
      ConvertTo-Json -InputObject $result -Depth 5 -WarningAction SilentlyContinue |
        Out-File -LiteralPath (Join-Path $Parameters.OutputFolder 'assessment.json') -Encoding UTF8
      Maester\Get-MtHtmlReport -MaesterResults $result -RedactUserIdentity None | Out-File -LiteralPath $htmlPath -Encoding UTF8
    }
  }
  $result
}
Set-Alias Invoke-Maester300WithPlan Invoke-ProfileProbe -Scope Global
$state.Mode = 'policy'
$state.CandidateStartedAfter = [datetimeoffset]::UtcNow
$null = & $runner -EnableMaester300Evidence
$receipt = $state.Receipt
if ($state.Uploads.Count -ne 4 -or $receipt.Kind -cne 'MaesterContainer300Assessment' -or
    $receipt.Assessment.PesterEngineSha256 -cnotmatch '^[a-f0-9]{64}$' -or
    $receipt.Assessment.Counts.PassedCount -ne 313 -or $receipt.Assessment.Counts.FailedCount -ne 1 -or
    $receipt.Assessment.Counts.InvestigateCount -ne 0 -or $receipt.Assessment.Counts.SkippedCount -ne 1 -or $receipt.Assessment.Counts.NotRunCount -ne 601) {
  throw 'Expected mixed policy evidence, three reports and one receipt.'
}
if ($state.PublishedHashes.Count -ne 3 -or @($state.PublishedHashes | Where-Object { $_ -ine $receipt.Assessment.ReportSha256 }).Count) {
  throw 'Published report bytes differ from the attested HTML.'
}
# Recompute every offline inventory pin from the verified package. The offline
# consumer needs no module installation, service connection or live discovery.
& (Get-Module Maester.AssessmentEvidence) {
  $pins = Get-Maester300OfflinePins
  foreach ($flags in 0..7) {
    $enabled = @(
      if ($flags -band 1) { 'Azure' }
      if ($flags -band 2) { 'ExchangeOnline'; 'SecurityCompliance' }
      if ($flags -band 4) { 'Teams' }
    )
    $profile = Get-Maester300Profile -EnabledWorkloads $enabled
    $records = [string[]]@(foreach ($test in $profile.Tests) {
      $decision = if ($profile.Excluded.Contains($test.Id)) { 'ExcludedById' }
        elseif ($test.Lifecycle -ceq 'Preview') { 'Preview' }
        elseif ($test.LongRunning) { 'LongRunning' }
        else { 'Run' }
      ConvertTo-Json -Compress -InputObject @(
        $test.Id,$test.Source,$test.File,$test.Lifecycle,[bool]$test.InstanceSource,$decision,$test.Service
      )
    })
    [Array]::Sort($records, [StringComparer]::Ordinal)
    $key = (@('Graph') + $enabled) -join '+'
    $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($records -join "`n")))
    if ($records.Count -ne 914 -or $hash -cne $pins[$key]) { throw "Wrong offline pin for $key." }
  }
}
Write-Output 'Verified all eight offline inventory digests against the 914-entry catalog.'

# Rebuild all three downloaded copies and the receipt digest. The round-trip
# control proves that re-encoding alone does not explain a rejection.
function Test-RehashedDefaults {
  param($Arguments,$Downloads)
  function Compress-Bytes([byte[]]$Bytes) {
    $stream = [IO.MemoryStream]::new()
    try {
      $gzip = [IO.Compression.GZipStream]::new($stream,[IO.Compression.CompressionMode]::Compress,$true)
      try { $gzip.Write($Bytes) } finally { $gzip.Dispose() }
      return ,$stream.ToArray()
    } finally { $stream.Dispose() }
  }
  $html = [IO.File]::ReadAllText($Arguments.FilesByUri[$Downloads.Latest])
  $payload = $dataElement.Match($html).Groups[1].Value
  $original = & (Get-Module Maester.AssessmentEvidence) {
    param($Bytes)
    Read-Maester300OfflineReport $Bytes (Get-Maester300OfflinePins).Template
  } ([Text.Encoding]::UTF8.GetBytes($html))
  $json = ConvertTo-Json -InputObject $original -Depth 100 -Compress
  $options = $Arguments.Clone()
  $options.FilesByUri = @{}
  foreach ($case in 'round-trip','opposite-tags','opposite-context','duplicate','unknown','filter','lost-run','ad-reason') {
    $r = ConvertFrom-Json -InputObject $json -DateKind String
    $claim = $state.ReceiptJson | ConvertFrom-Json -AsHashtable -DateKind String
    $tags = @('Preview','LongRunning')
    if ($state.ConnectedAD) { $tags += 'AD' }
    switch ($case) {
      'opposite-context' {
        $r.TenantContext.Services.ActiveDirectory = -not $state.ConnectedAD
        $r.Selection.ExcludeTag = $r.PesterConfig.Filter.ExcludeTag = $tags
      }
      'opposite-tags' { $r.Selection.ExcludeTag = $r.PesterConfig.Filter.ExcludeTag = $tags }
      'duplicate' { $r.Selection.ExcludeTag += 'Preview'; $r.PesterConfig.Filter.ExcludeTag += 'Preview' }
      'unknown' { $r.Selection.ExcludeTag += 'Other'; $r.PesterConfig.Filter.ExcludeTag += 'Other' }
      'filter' { $r.PesterConfig.Filter.ExcludeTag = $tags }
      'lost-run' {
        $row = $r.Tests | Where-Object Id -CEQ 'MT.1070'
        $row.Result = 'NotRun'
        $row.ReasonCode = 'ExcludedById'
        foreach ($counts in $r,$claim.Assessment.Counts) { $counts.PassedCount--; $counts.NotRunCount++ }
      }
      'ad-reason' {
        $row = $r.Tests | Where-Object Id -CEQ 'AD-CFG-01'
        if ($row.ReasonCode -cne 'ExcludedById') { throw 'Expected host AD exclusion.' }
        $row.ReasonCode = 'OptInServiceNotConnected'
      }
    }
    $updated = [Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $r -Depth 100 -Compress))
    $bytes = [Text.Encoding]::UTF8.GetBytes($html.Replace($payload,[Convert]::ToBase64String((Compress-Bytes $updated))))
    $claim.Assessment.ReportSha256 = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData($bytes))
    foreach ($name in $Downloads.Keys) {
      $path = Join-Path $Root "mutated-$name"
      if ($name -ceq 'Archive') { [IO.File]::WriteAllBytes($path,(Compress-Bytes $bytes)) }
      else { [IO.File]::WriteAllBytes($path,$bytes) }
      $options.FilesByUri[$Downloads[$name]] = $path
    }
    $accepted = $true
    try { $null = Assert-Maester300OfflineReceipt @options -Json ($claim | ConvertTo-Json -Depth 12 -Compress) }
    catch {
      if ($_.Exception.Message -cne 'validation.candidateReceiptInvalidOrMismatched') { throw }
      $accepted = $false
    }
    if ($accepted -ne ($case -ceq 'round-trip')) { throw "Unexpected rehashed verdict for $case" }
    Write-Output "Rehashed $case accepted=$accepted"
  }
}

function Test-CapturedReceipt {
  param([string[]]$Workloads = @())
  $receipt = $state.Receipt
  $files = [ordered]@{}
  $downloads = [ordered]@{
    Archive = "https://offline.blob.core.windows.net/archive/$($receipt.Assessment.ReportReadback.ArchiveBlob)"
    Latest = 'https://offline.blob.core.windows.net/latest/latest.html'
    WebApp = 'https://offline.scm.azurewebsites.net/api/vfs/site/wwwroot/index.html'
  }
  foreach ($name in $downloads.Keys) {
    $path = Join-Path $Root "offline-download-$name"
    Invoke-WebRequest -Method Get -Uri $downloads[$name] -OutFile $path -Headers @{Authorization='Bearer offline'} -MaximumRedirection 0
    $files[$downloads[$name]] = $path
  }
  $expectedSource = Get-MaesterEvidenceSource -ScriptsRoot "$Root/candidate" -LockPath "$Root/candidate/runtime-packages.lock.json"
  $expectedModules = [ordered]@{}
  $names = @('Az.Accounts','Microsoft.Graph.Authentication','Pester','Maester','DnsClient-PS')
  if ('ExchangeOnline' -cin $Workloads) { $names += 'ExchangeOnlineManagement' }
  if ('Teams' -cin $Workloads) { $names += 'MicrosoftTeams' }
  foreach ($name in $names) {
    $expectedModules[$name] = ($lock.packages | Where-Object name -CEQ $name).version
  }
  $argsForReceipt = @{
    ReceiptUri='https://offline.blob.core.windows.net/archive/validation-receipts/offline-execution.json'
    ExecutionName='offline-execution'; RunId=$state.CandidateRun; NotBefore=$state.CandidateStartedAfter
    ExpectedSource=$expectedSource; ExpectedModules=$expectedModules; StorageAccount='offline'
    WebApp='offline'; FilesByUri=$files; ExpectedWorkloads=$Workloads
    ExpectedActiveDirectoryConnected=$state.ConnectedAD
  }
  $null = Assert-Maester300OfflineReceipt @argsForReceipt -Json $state.ReceiptJson
  Write-Output "Accepted the original $($receipt.Assessment.Counts.TotalCount)-row receipt and three exact downloaded reports."
  if (-not $Workloads.Count) { Test-RehashedDefaults $argsForReceipt $downloads }
  $cases = if ($Workloads.Count) { 'workload tally' } else { 'three-row Investigate'; 'balanced counts'; 'swapped core' }
  foreach ($case in $cases) {
    $modified = $state.ReceiptJson | ConvertFrom-Json -AsHashtable -DateKind String
    $assessment = $modified.Assessment
    switch ($case) {
      'three-row Investigate' {
        $assessment.Counts = @{ TotalCount=3; PassedCount=1; FailedCount=1; InvestigateCount=1; SkippedCount=0; NotRunCount=0; ErrorCount=0 }
      }
      'balanced counts' { $assessment.Counts.PassedCount--; $assessment.Counts.FailedCount++ }
      'swapped core' { $assessment.Coverage.Core = @{ 'MT.1068'='Failed'; 'MT.1069'='Passed' } }
      'workload tally' { $assessment.Coverage.Workloads.Azure-- }
    }
    try {
      $null = Assert-Maester300OfflineReceipt @argsForReceipt -Json ($modified | ConvertTo-Json -Depth 12 -Compress)
      throw "Unexpected acceptance of $case."
    } catch { if ($_.Exception.Message -cne 'validation.candidateReceiptInvalidOrMismatched') { throw } }
    Write-Output "Rejected $case with unchanged downloaded reports."
  }
}
Test-CapturedReceipt
Write-Output 'Accepted mixed Native/Pester results with a policy finding.'
if ($GraphProfileOnly) { return }

$env:INCLUDE_TEAMS = 'true'
try {
  $env:INCLUDE_AZURE = 'true'
  $env:INCLUDE_EXCHANGE = 'true'
  $state.Mode = 'coverage-workload-valid'
  $state.CandidateStartedAfter = [datetimeoffset]::UtcNow
  $state.Uploads.Clear()
  $state.Receipt = $null
  $null = & $runner -EnableMaester300Evidence
  $coverage = $state.Receipt.Assessment.Coverage.Workloads
  foreach ($workload in 'Azure','ExchangeOnline','SecurityCompliance','Teams') {
    if ($coverage.$workload -lt 1) { throw "Expected an executed fixture control for $workload." }
  }
  if ($state.Receipt.Assessment.Coverage.Core.'MT.1068' -cne 'Passed' -or
      $state.Receipt.Assessment.Coverage.Core.'MT.1069' -cne 'Failed' -or
      $state.Receipt.Assessment.ReportReadback.WebApp -cne 'offline') { throw 'Expected coverage and readback receipt.' }
  Test-CapturedReceipt -Workloads Azure,ExchangeOnline,SecurityCompliance,Teams
  Write-Output "Qualified core, enabled workload coverage and readback $($coverage | ConvertTo-Json -Compress)"
} finally {
  $env:INCLUDE_AZURE = $null
  $env:INCLUDE_EXCHANGE = $null
  $env:INCLUDE_TEAMS = $null
}

$state.Mode = 'rewrite-after-validation'
$state.Uploads.Clear()
$state.PublishedHashes.Clear()
$state.PublishedReports.Clear()
$state.Receipt = $null
$null = & $runner -EnableMaester300Evidence
if ($state.Uploads.Count -ne 4 -or $null -eq $state.Receipt) {
  throw 'Expected three report publications and a receipt after the original report was rewritten.'
}
$originalHash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($state.OriginalReportBytes)).ToLowerInvariant()
if ($state.Receipt.Assessment.ReportSha256 -cne $originalHash -or $state.Receipt.Assessment.PSObject.Properties['ReportBytes']) {
  throw 'Expected receipt to attest to the original report and omit the report bytes.'
}
$mismatches = foreach ($destination in 'Archive','Latest','WebApp') {
  if (-not $state.PublishedReports.ContainsKey($destination) -or
      [Convert]::ToBase64String($state.PublishedReports[$destination]) -cne [Convert]::ToBase64String($state.OriginalReportBytes)) {
    $destination
  }
}
if ($mismatches) { throw "Published report bytes differ from the original verified HTML at: $($mismatches -join ', ')." }
Write-Output 'Published the original verified HTML to archive, latest and Web App after the original file was rewritten.'
foreach ($destination in 'Archive','Latest','WebApp') {
  $state.Mode = "tamper-${destination}"
  $state.Uploads.Clear()
  $state.Receipt = $null
  try { $null = & $runner -EnableMaester300Evidence; throw 'Accepted different destination bytes.' }
  catch { if ($_.Exception.Message -cne 'assessment.v3.reportReadbackMismatch') { throw } }
  if ($null -ne $state.Receipt -or $state.Uploads.Count -ne 3) { throw 'Readback failure emitted a success receipt.' }
  Write-Output "Rejected changed $destination bytes without a success receipt."
}

$cases = [ordered]@{
  'license' = 'nativeControlNotRunnable'
  'digest' = 'pesterMembershipMismatch'
  'wrong-pester' = 'pesterMembershipMismatch'
  'foreign-plan' = 'nativePlanMismatch'
  'disabled-config' = 'nativeControlNotRunnable'
  'incomplete-expansion' = 'familyExpansionInvalid'
  'dropped-child' = 'nativeMembershipMismatch'
  'extra-child' = 'nativeMembershipMismatch'
  'wrong-parent' = 'familyMembershipMismatch'
  'wrong-instance' = 'familyMembershipMismatch'
  'wrong-empty-reason' = 'familyMembershipMismatch'
  'omitted-singleton' = 'nativeMembershipMismatch'
  'wrong-source' = 'coverageProvenanceMismatch'
  'wrong-file' = 'coverageProvenanceMismatch'
  'core-skipped' = 'nativeControlNotExecuted'
}
foreach ($mode in $cases.Keys) { Assert-Rejected $mode "assessment.$($cases[$mode])" }

# Final clean run calls the candidate directly, without an observer in the fixture.
Remove-Alias Invoke-Maester300WithPlan -Scope Global
$state.Mode = 'clean'
$state.Uploads.Clear()
$state.PublishedHashes.Clear()
$null = & $runner -EnableMaester300Evidence
$counts = $state.Receipt.Assessment.Counts
if ($state.Uploads.Count -ne 4 -or $counts.PassedCount -ne 314 -or
    $counts.FailedCount -ne 0 -or $counts.InvestigateCount -ne 0 -or $counts.ErrorCount -ne 0) {
  throw 'Expected a clean publication with executed passes.'
}
Write-Output 'Accepted a clean run with 314 passes and zero Failed, Investigate or Error rows.'
