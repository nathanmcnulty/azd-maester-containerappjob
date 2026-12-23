BeforeAll {
  Import-Module (Join-Path $PSScriptRoot '../scripts/Maester.AssessmentEvidence.psm1') -Force
}
Describe 'Explicit offline 3.0 receipt validation' {
  BeforeEach {
    $run = [guid]'22222222-2222-4222-8222-222222222222'
    $now = [datetimeoffset]'2026-12-23T10:00:00+00:00'
    $archive = "maester-report-execution-one-$run.html.gz"
    $digest = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes('private fixture'))).ToLowerInvariant()
    $source = @{ RunnerSha256=('a'*64); GateSha256=('b'*64); PackageLockSha256=('c'*64) }
    $modules = @{ 'Az.Accounts'='5.5.3'; 'Microsoft.Graph.Authentication'='2.41.0'; Pester='6.2.0'; Maester='3.0.0'; 'DnsClient-PS'='1.2.1' }
    $latestUri = 'https://fixture.blob.core.windows.net/latest/latest.html'
    $archiveUri = "https://fixture.blob.core.windows.net/archive/$archive"
    $webUri = 'https://fixture.scm.azurewebsites.net/api/vfs/site/wwwroot/index.html'
    $archivePath = Join-Path $TestDrive 'archive.gz'
    $stream = [IO.File]::Create($archivePath)
    try {
      $gzip = [IO.Compression.GZipStream]::new($stream, [IO.Compression.CompressionMode]::Compress, $true)
      try { $gzip.Write([Text.Encoding]::UTF8.GetBytes('private fixture')) } finally { $gzip.Dispose() }
    } finally { $stream.Dispose() }
    $latest = Join-Path $TestDrive 'latest.html'
    $web = Join-Path $TestDrive 'index.html'
    [IO.File]::WriteAllText($latest, 'private fixture')
    [IO.File]::WriteAllText($web, 'private fixture')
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
        Outcome='Completed'; RunId=$run.ToString('D'); ReportSha256=$digest; JsonSha256=('d'*64); JunitSha256=('e'*64); PesterEngineSha256=('f'*64)
        Counts=@{ TotalCount=5; PassedCount=3; FailedCount=1; ErrorCount=0; InvestigateCount=0; SkippedCount=1; NotRunCount=0 }
        Coverage=@{ Core=@{ 'MT.1068'='Failed'; 'MT.1069'='Passed' }; Workloads=@{ Azure=1 } }
        ReportReadback=@{ StorageAccount='fixture'; ArchiveBlob=$archive; LatestBlob='latest.html'; WebApp='fixture' }
      }
      Publication=@{ Archive='Published'; Latest='Published'; WebApp='Published'; Mail='Disabled' }
    }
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
  It 'rejects <Case>' -ForEach @(
    @{Case='wrong-receipt-origin'}, @{Case='wrong-file-origin'}, @{Case='missing-web-file'},
    @{Case='wrong-execution'}, @{Case='wrong-run'}, @{Case='wrong-source'}, @{Case='wrong-runtime'},
    @{Case='stale'}, @{Case='wrong-kind'}, @{Case='duplicate'}, @{Case='singleton-root-array'}, @{Case='array-digest'},
    @{Case='wrong-archive'}, @{Case='wrong-latest'}, @{Case='wrong-web'}, @{Case='wrong-storage'},
    @{Case='missing-core'}, @{Case='skipped-core'}, @{Case='zero-workload'}, @{Case='wrong-workload'}, @{Case='impossible-workload-count'},
    @{Case='array-tally'}, @{Case='count-contradiction'}, @{Case='no-independent-case'}, @{Case='missing-witness'}, @{Case='mail'},
    @{Case='wrong-archive-bytes'}, @{Case='oversized-decoded-archive'}, @{Case='wrong-latest-bytes'}, @{Case='wrong-web-bytes'}
  ) {
    switch ($Case) {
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
