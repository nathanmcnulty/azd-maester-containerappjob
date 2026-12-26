BeforeAll {
  Import-Module (Join-Path $PSScriptRoot '../scripts/Maester.AssessmentEvidence.psm1') -Force
  function Compress-FixtureBytes([byte[]]$Bytes) {
    $stream = [IO.MemoryStream]::new()
    try {
      $gzip = [IO.Compression.GZipStream]::new($stream, [IO.Compression.CompressionMode]::Compress, $true)
      try { $gzip.Write($Bytes) } finally { $gzip.Dispose() }
      return ,$stream.ToArray()
    } finally { $stream.Dispose() }
  }

  function Write-FixtureReport([string]$Mutation) {
    $json = $report | ConvertTo-Json -Depth 10 -Compress
    if ($Mutation -eq 'duplicate-payload') { $json = '{"Result":"Passed",' + $json.Substring(1) }
    if ($Mutation -eq 'array-payload') { $json = "[$json]" }
    $payload = [Convert]::ToBase64String((Compress-FixtureBytes ([Text.Encoding]::UTF8.GetBytes($json))))
    if ($Mutation -eq 'bad-encoding') { $payload = 'broken' }
    $element = '<script type="application/octet-stream" id="maester-report-data" data-encoding="gzip+base64">' + $payload + '</script>'
    if ($Mutation -eq 'second-slot') { $element += $element }
    $html = "<html>$element</html>`n"
    if ($Mutation -eq 'wrong-template') { $html = '<!-- changed -->' + $html }
    if ($Mutation -eq 'opaque') { $html = 'private fixture' }
    $bytes = [Text.Encoding]::UTF8.GetBytes($html)
    [IO.File]::WriteAllBytes($archivePath, (Compress-FixtureBytes $bytes))
    [IO.File]::WriteAllBytes($latest, $bytes)
    [IO.File]::WriteAllBytes($web, $bytes)
    $receipt.Assessment.ReportSha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
  }
}
Describe 'Explicit offline 3.0 receipt validation' {
  BeforeEach {
    $run = [guid]'22222222-2222-4222-8222-222222222222'
    $now = [datetimeoffset]'2026-12-23T10:00:00+00:00'
    $archive = "maester-report-execution-one-$run.html.gz"
    $source = @{ RunnerSha256=('a'*64); GateSha256=('b'*64); PackageLockSha256=('c'*64) }
    $modules = @{ 'Az.Accounts'='5.5.3'; 'Microsoft.Graph.Authentication'='2.41.0'; Pester='6.2.0'; Maester='3.0.0'; 'DnsClient-PS'='1.2.1' }
    $latestUri = 'https://fixture.blob.core.windows.net/latest/latest.html'
    $archiveUri = "https://fixture.blob.core.windows.net/archive/$archive"
    $webUri = 'https://fixture.scm.azurewebsites.net/api/vfs/site/wwwroot/index.html'
    $archivePath = Join-Path $TestDrive 'archive.gz'
    $latest = Join-Path $TestDrive 'latest.html'
    $web = Join-Path $TestDrive 'index.html'
    $argsForReceipt = @{
      ReceiptUri='https://fixture.blob.core.windows.net/archive/validation-receipts/execution-one.json'
      ExecutionName='execution-one'; RunId=$run; NotBefore=$now.AddMinutes(-2); Now=$now
      ExpectedSource=$source; ExpectedModules=$modules; StorageAccount='fixture'; WebApp='fixture'; ExpectedWorkloads=@('Azure')
      FilesByUri=@{ $archiveUri=$archivePath; $latestUri=$latest; $webUri=$web }
    }
    $receipt = @{
      SchemaVersion=1; Kind='MaesterContainer300Assessment'; ExecutionName='execution-one'
      StartedAt=$now.AddMinutes(-1).ToString('o'); CompletedAt=$now.ToString('o'); Source=$source.Clone()
      Runtime=@{ PowerShell='7.6.6'; DotNet='10.0.0'; Edition='Core'; OS='Linux'; Architecture='X64'; Modules=$modules.Clone() }
      Assessment=@{
        Outcome='Completed'; RunId=$run.ToString('D'); ReportSha256=$null; JsonSha256=('d'*64); JunitSha256=('e'*64); PesterEngineSha256=('f'*64)
        Counts=@{ TotalCount=6; PassedCount=3; FailedCount=1; ErrorCount=0; InvestigateCount=0; SkippedCount=1; NotRunCount=1 }
        Coverage=@{ Core=@{ 'MT.1068'='Failed'; 'MT.1069'='Passed' }; Workloads=@{ Azure=1 } }
        ReportReadback=@{ StorageAccount='fixture'; ArchiveBlob=$archive; LatestBlob='latest.html'; WebApp='fixture' }
      }
      Publication=@{ Archive='Published'; Latest='Published'; WebApp='Published'; Mail='Disabled' }
    }
    # Small catalog and template for CI. Only the two reference hashes are
    # substituted. The locked profile fixture checks the real package hashes.
    Mock Get-Maester300OfflinePins -ModuleName Maester.AssessmentEvidence {
      @{
        Template = '90D200338415C374777FD5A40CC1A6A3D64EDB03CEC2308DF669BC06E8013BD5'
        'Graph+Azure' = 'E72F7215806F8ACF32DAD344AEA43923079768D9135B5B7C8487B59E9F5955A6'
      }
    }
    $rows = foreach ($id in 'MT.1068','MT.1069','MT.1059','AZ.1','OTHER.1','CAJ.3001') {
      @{
        Id=$id; Format='Native'; Name=$id; Block='fixture'; Result='Passed'; Source='Maester'
        ScriptBlockFile="$id.ps1"; ReasonCode=$null; ReasonDetail=$null; Diagnostics=@()
        Service=@('Graph'); ParentId=$null; InstanceId=$null; Lifecycle='Stable'
      }
    }
    $rows[0].Result = 'Failed'
    $rows[2].ParentId = 'MT.1059'
    $rows[2].Result = 'Skipped'
    $rows[2].ReasonCode = 'NoInstances'
    $rows[3].Service = @('Azure')
    $rows[4].Service = @('Teams')
    $rows[4].Result = 'NotRun'
    $rows[4].ReasonCode = 'ExcludedById'
    $rows[5].Format = 'Pester'
    $rows[5].Source = 'Custom'
    $rows[5].Name = 'CAJ.3001: Pinned catalog and report template match Maester 3.0.0'
    $rows[5].ScriptBlockFile = '/run/profile/Custom/Pilot.Tests.ps1'
    $report = $receipt.Assessment.Counts.Clone()
    $report += @{
      SchemaVersion='2.1'; CatalogVersion='3.0.0'; EndOfJson='EndOfJson'; Result='Failed'
      TenantId='11111111-1111-4111-8111-111111111111'; ExecutedAt=$now.AddSeconds(-5).ToString('o')
      RunMetadata=@{RunId=$run.ToString('D')}; Tests=$rows
      TenantContext=@{TenantId='11111111-1111-4111-8111-111111111111'; Services=@{Graph=$true; Azure=$true; ActiveDirectory=$false}}
      Selection=@{DryRun=$false; BuiltIn='All'; ExcludeTag=@('Preview','LongRunning','AD'); IncludeTag=@(); UnknownIds=@(); Superseded=@()}
      PowerShellInfo=@{Version='7.6.6'; Edition='Core'; Platform='Unix'}
      SystemInfo=@{ OSPlatform='Linux' }
      LoadedModules=@(foreach ($name in $modules.Keys) { @{ Name=$name; Version=$modules[$name] } })
      MaesterConfig=@{
        ModuleVersion='3.0.0'; Metadata=@{RunId=$run.ToString('D')}
        Selection=@{
          BuiltIn='All'; DefaultAction='Run'; IncludePreview=$false; IncludeLongRunning=$false
          Tag=@(); ExcludeTag=@(); TestId=@(); ExcludeTestId=@(); Product=@(); ExcludeProduct=@()
          Feature=@(); Area=@(); Severity=@(); Suite=@(); Pack=@()
        }
      }
      PesterConfig=@{
        Filter=@{Tag=@(); ExcludeTag=@('Preview','LongRunning','AD'); Line=@(); ExcludeLine=@(); FullName=@()}
        Run=@{Path=@('/run/profile/Custom/Pilot.Tests.ps1')}
        TestResult=@{ Enabled=$true; OutputFormat='NUnit3'; OutputPath='/run/pester-engine.nunit3.xml' }
      }
      OutputFiles=@{ OutputFolder='/run'; OutputFolderFileName='assessment'; OutputHtmlFile='/run/assessment.html'; OutputJsonFile='/run/assessment.json' }
    }
    Write-FixtureReport
    $digest = $receipt.Assessment.ReportSha256
  }
  It 'validates the exact receipt, decoded archive and both HTML files' {
    $json = $receipt | ConvertTo-Json -Depth 10 -Compress
    (Assert-Maester300OfflineReceipt @argsForReceipt -Json $json).Assessment.RunId | Should -BeExactly $run.ToString('D')
  }
  It 'supports the explicitly selected storage-only case' {
    $null = $argsForReceipt.Remove('WebApp')
    $null = $argsForReceipt.FilesByUri.Remove($webUri)
    $receipt.Assessment.ReportReadback.WebApp = $null
    $receipt.Publication.WebApp = 'Disabled'
    $json = $receipt | ConvertTo-Json -Depth 10 -Compress
    (Assert-Maester300OfflineReceipt @argsForReceipt -Json $json).Kind | Should -BeExactly 'MaesterContainer300Assessment'
  }
  It 'accepts two family children in place of an empty marker' {
    $rows[2].Result = 'Passed'
    $rows[2].ReasonCode = $null
    $rows[2].Id = $rows[2].InstanceId = 'MT.1059.one'
    $extra = $rows[2].Clone()
    $extra.Id = $extra.InstanceId = 'MT.1059.two'
    $report.Tests += $extra
    foreach ($counts in $report,$receipt.Assessment.Counts) {
      $counts.PassedCount += 2
      $counts.SkippedCount--
      $counts.TotalCount++
    }
    Write-FixtureReport
    $json = $receipt | ConvertTo-Json -Depth 10 -Compress
    (Assert-Maester300OfflineReceipt @argsForReceipt -Json $json).Assessment.Counts.TotalCount | Should -Be 7
  }
  It 'accepts the connected pair only with an independent connected expectation' {
    $report.TenantContext.Services.ActiveDirectory = $true
    $report.Selection.ExcludeTag = @('Preview','LongRunning')
    $report.PesterConfig.Filter.ExcludeTag = @('Preview','LongRunning')
    Write-FixtureReport
    $json = $receipt | ConvertTo-Json -Depth 10 -Compress
    { Assert-Maester300OfflineReceipt @argsForReceipt -Json $json } | Should -Throw 'validation.candidateReceiptInvalidOrMismatched'
    (Assert-Maester300OfflineReceipt @argsForReceipt -ExpectedActiveDirectoryConnected -Json $json).Assessment.Counts.TotalCount | Should -Be 6
  }
  It 'rejects a disconnected report when a connected session was expected' {
    $json = $receipt | ConvertTo-Json -Depth 10 -Compress
    { Assert-Maester300OfflineReceipt @argsForReceipt -ExpectedActiveDirectoryConnected -Json $json } | Should -Throw 'validation.candidateReceiptInvalidOrMismatched'
  }
  It 'rejects rehashed selection and context drift for <_>' -ForEach @(
    'missing-ad','duplicate-ad','duplicate-default','unknown','wrong-case','reordered','nested',
    'missing-state','null-state','string-state','array-state','wrong-state','disconnected-graph','disconnected-workload',
    'wrong-filter','hidden-filter','configured-ad','hidden-id','preview-override','long-override','lost-singleton'
  ) {
    switch ($_) {
      'missing-ad' { $report.Selection.ExcludeTag = @('Preview','LongRunning') }
      'duplicate-ad' { $report.Selection.ExcludeTag += 'AD' }
      'duplicate-default' { $report.Selection.ExcludeTag[0] = 'LongRunning' }
      'unknown' { $report.Selection.ExcludeTag[2] = 'Other' }
      'wrong-case' { $report.Selection.ExcludeTag[2] = 'ad' }
      'reordered' { $report.Selection.ExcludeTag = @('AD','Preview','LongRunning') }
      'nested' { $report.Selection.ExcludeTag[2] = @('AD') }
      'missing-state' { $report.TenantContext.Services.Remove('ActiveDirectory') }
      'null-state' { $report.TenantContext.Services.ActiveDirectory = $null }
      'string-state' { $report.TenantContext.Services.ActiveDirectory = 'false' }
      'array-state' { $report.TenantContext.Services.ActiveDirectory = @($false) }
      'wrong-state' { $report.TenantContext.Services.ActiveDirectory = $true }
      'disconnected-graph' { $report.TenantContext.Services.Graph = $false }
      'disconnected-workload' { $report.TenantContext.Services.Azure = $false }
      'wrong-filter' { $report.PesterConfig.Filter.ExcludeTag = @('Preview','LongRunning') }
      'hidden-filter' { $report.PesterConfig.Filter.ExcludeLine = @('hidden') }
      'configured-ad' { $report.MaesterConfig.Selection.ExcludeTag = @('AD') }
      'hidden-id' { $report.MaesterConfig.Selection.ExcludeTestId = @('MT.1069') }
      'preview-override' { $report.MaesterConfig.Selection.IncludePreview = $true }
      'long-override' { $report.MaesterConfig.Selection.IncludeLongRunning = $true }
      'lost-singleton' {
        $rows[3].Result = 'NotRun'
        $rows[3].ReasonCode = 'ExcludedById'
        foreach ($counts in $report,$receipt.Assessment.Counts) { $counts.PassedCount--; $counts.NotRunCount++ }
      }
    }
    Write-FixtureReport
    $receipt.Assessment.ReportSha256 | Should -Not -Be $digest
    $json = $receipt | ConvertTo-Json -Depth 10 -Compress
    { Assert-Maester300OfflineReceipt @argsForReceipt -Json $json } | Should -Throw 'validation.candidateReceiptInvalidOrMismatched'
  }
  It 'rejects inconsistent payloads even with matching file hashes for <_>' -ForEach @(
    'opaque','second-slot','wrong-template','bad-encoding','array-payload','duplicate-payload',
    'wrong-module','wrong-config-run','wrong-witness','wrong-pilot','wrong-run','wrong-time','wrong-catalog','dry-run','wrong-root','wrong-count','unknown-control',
    'service-change','wrong-omission','extra-family-marker','wrong-instance','bad-skip','wrong-pester-id',
    'failed-pester','investigate','native-error','duplicate-id','omitted-singleton','wrong-selection'
  ) {
    $mutation = $_
    switch ($mutation) {
      'wrong-module' { $report.LoadedModules[0].Version = '0.0.0' }
      'wrong-config-run' { $report.MaesterConfig.Metadata.RunId = [guid]::NewGuid().ToString() }
      'wrong-witness' { $report.PesterConfig.TestResult.Enabled = $false }
      'wrong-pilot' { $report.PesterConfig.Run.Path += '/run/second.ps1' }
      'wrong-run' { $report.RunMetadata.RunId = [guid]::NewGuid().ToString() }
      'wrong-time' { $report.ExecutedAt = $now.AddDays(-1).ToString('o') }
      'wrong-catalog' { $report.CatalogVersion = '3.0.1' }
      'dry-run' { $report.Selection.DryRun = $true }
      'wrong-selection' { $report.Selection.ExcludeTag = @() }
      'wrong-root' { $report.Result = 'Passed' }
      'wrong-count' { $report.TotalCount++ }
      'unknown-control' { $rows[3].Id = 'FAKE.1' }
      'service-change' { $rows[3].Service = @('Graph','Azure') }
      'wrong-omission' { $rows[4].ReasonCode = 'Preview' }
      'extra-family-marker' { $rows[3].ParentId = $rows[3].Id }
      'wrong-instance' { $rows[2].InstanceId = 'MT.1059.one' }
      'bad-skip' { $rows[2].ReasonCode = 'LicenseNotFound' }
      'wrong-pester-id' { $rows[5].Id = 'CAJ.3002' }
      'failed-pester' {
        $rows[5].Result = 'Failed'
        $rows[0].Result = 'Passed'
        $receipt.Assessment.Coverage.Core['MT.1068'] = 'Passed'
      }
      'investigate' {
        $rows[5].Result = 'Investigate'
        $report.PassedCount--
        $report.InvestigateCount++
        $receipt.Assessment.Counts.PassedCount--
        $receipt.Assessment.Counts.InvestigateCount++
      }
      'native-error' { $rows[3].Diagnostics = @('ERROR: denied') }
      'duplicate-id' { $rows[3].Id = 'MT.1068' }
      'omitted-singleton' {
        $report.Tests = @($rows | Where-Object Id -CNE 'OTHER.1')
        $report.TotalCount--
        $report.NotRunCount--
        $receipt.Assessment.Counts.TotalCount--
        $receipt.Assessment.Counts.NotRunCount--
      }
    }
    Write-FixtureReport $mutation
    $json = $receipt | ConvertTo-Json -Depth 10 -Compress
    { Assert-Maester300OfflineReceipt @argsForReceipt -Json $json } | Should -Throw 'validation.candidateReceiptInvalidOrMismatched'
  }
  It 'rejects <Case>' -ForEach @(
    @{Case='investigate-substitution'}, @{Case='core-swap'}, @{Case='balanced-shift'}, @{Case='plausible-workload-count'},
    @{Case='wrong-receipt-origin'}, @{Case='wrong-file-origin'}, @{Case='missing-web-file'},
    @{Case='wrong-execution'}, @{Case='wrong-run'}, @{Case='wrong-source'}, @{Case='wrong-runtime'},
    @{Case='stale'}, @{Case='wrong-kind'}, @{Case='duplicate'}, @{Case='singleton-root-array'}, @{Case='array-digest'},
    @{Case='wrong-archive'}, @{Case='wrong-latest'}, @{Case='wrong-web'}, @{Case='wrong-storage'},
    @{Case='missing-core'}, @{Case='skipped-core'}, @{Case='zero-workload'}, @{Case='wrong-workload'}, @{Case='impossible-workload-count'},
    @{Case='array-tally'}, @{Case='count-contradiction'}, @{Case='no-independent-case'}, @{Case='missing-witness'}, @{Case='mail'},
    @{Case='wrong-archive-bytes'}, @{Case='oversized-decoded-archive'}, @{Case='wrong-latest-bytes'}, @{Case='wrong-web-bytes'}
  ) {
    switch ($Case) {
      'investigate-substitution' {
        $receipt.Assessment.Counts = @{ TotalCount=3; PassedCount=1; FailedCount=1; InvestigateCount=1; SkippedCount=0; NotRunCount=0; ErrorCount=0 }
      }
      'core-swap' { $receipt.Assessment.Coverage.Core = @{ 'MT.1068'='Passed'; 'MT.1069'='Failed' } }
      'balanced-shift' { $receipt.Assessment.Counts.FailedCount++; $receipt.Assessment.Counts.PassedCount-- }
      'plausible-workload-count' { $receipt.Assessment.Coverage.Workloads.Azure = 2 }
      'wrong-receipt-origin' { $argsForReceipt.ReceiptUri = $argsForReceipt.ReceiptUri.Replace('fixture.', 'other.') }
      'wrong-file-origin' { $argsForReceipt.FilesByUri.Remove($latestUri); $argsForReceipt.FilesByUri[$latestUri.Replace('fixture.', 'other.')] = $latest }
      'missing-web-file' { $argsForReceipt.FilesByUri.Remove($webUri) }
      'wrong-execution' { $receipt.ExecutionName = 'execution-two' }
      'wrong-run' { $receipt.Assessment.RunId = [guid]::NewGuid().ToString('D') }
      'wrong-source' { $receipt.Source.GateSha256 = '0' * 64 }
      'wrong-runtime' { $receipt.Runtime.Modules.Maester = '2.3.0' }
      'stale' { $receipt.StartedAt = $now.AddMinutes(-5).ToString('o') }
      'wrong-kind' { $receipt.Kind = 'MaesterContainerAssessment' }
      'array-digest' { $receipt.Assessment.ReportSha256 = @($digest) }
      'wrong-archive' { $receipt.Assessment.ReportReadback.ArchiveBlob = 'other.html.gz' }
      'wrong-latest' { $receipt.Assessment.ReportReadback.LatestBlob = 'previous.html' }
      'wrong-web' { $receipt.Assessment.ReportReadback.WebApp = 'other' }
      'wrong-storage' { $receipt.Assessment.ReportReadback.StorageAccount = 'other' }
      'missing-core' { $receipt.Assessment.Coverage.Core.Remove('MT.1068') }
      'skipped-core' { $receipt.Assessment.Coverage.Core['MT.1068'] = 'Skipped' }
      'zero-workload' { $receipt.Assessment.Coverage.Workloads.Azure = 0 }
      'impossible-workload-count' { $receipt.Assessment.Coverage.Workloads.Azure = 4 }
      'wrong-workload' { $receipt.Assessment.Coverage.Workloads = @{ Teams=1 } }
      'array-tally' { $receipt.Assessment.Coverage.Workloads.Azure = @(1) }
      'count-contradiction' { $receipt.Assessment.Counts.FailedCount = 0; $receipt.Assessment.Counts.PassedCount = 4 }
      'no-independent-case' { $receipt.Assessment.Counts.PassedCount = 1; $receipt.Assessment.Counts.TotalCount = 3 }
      'oversized-decoded-archive' {
        $stream = [IO.File]::Create($archivePath)
        try {
          $gzip = [IO.Compression.GZipStream]::new($stream, [IO.Compression.CompressionMode]::Compress, $true)
          try {
            $block = [byte[]]::new(1MB)
            for ($i = 0; $i -lt 33; $i++) { $gzip.Write($block) }
          } finally { $gzip.Dispose() }
        } finally { $stream.Dispose() }
      }
      'missing-witness' { $receipt.Assessment.Remove('PesterEngineSha256') }
      'mail' { $receipt.Publication.Mail = 'UpstreamUnverified' }
      'wrong-archive-bytes' { [IO.File]::WriteAllText($archivePath, 'other bytes') }
      'wrong-latest-bytes' { [IO.File]::WriteAllText($latest, 'other bytes') }
      'wrong-web-bytes' { [IO.File]::WriteAllText($web, 'other bytes') }
    }
    $json = $receipt | ConvertTo-Json -Depth 10 -Compress
    if ($Case -ceq 'duplicate') { $json = '{"kind":"other",' + $json.Substring(1) }
    if ($Case -ceq 'singleton-root-array') { $json = "[$json]" }
    { Assert-Maester300OfflineReceipt @argsForReceipt -Json $json } | Should -Throw 'validation.candidateReceiptInvalidOrMismatched'
  }
}
