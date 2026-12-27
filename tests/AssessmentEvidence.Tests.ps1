BeforeAll {
  $root = Split-Path $PSScriptRoot -Parent
  Import-Module (Join-Path $root 'scripts/Maester.AssessmentEvidence.psm1') -Force
  . (Join-Path $PSScriptRoot 'fixtures/AssessmentEvidence.ps1')
}
Describe 'Execution-bound sanitized receipt validator' {
  BeforeEach {
    $receipt = New-TestValidationReceipt $root
    $expected = @{ ExecutionName = 'execution-one'; ExpectedSource = ([hashtable]$receipt.Source).Clone(); ExpectedModules = $receipt.Runtime.Modules.Clone(); NotBefore = [datetimeoffset]::UtcNow.AddMinutes(-1); ExpectWebApp = $false }
  }
  It 'accepts a fresh exact-source receipt and policy findings' {
    $r = Assert-MaesterValidationReceipt -Json ($receipt | ConvertTo-Json -Depth 8) @expected
    $r.Assessment.Counts.FailedCount | Should -Be 1
  }
  It 'accepts configured mail only as unverified outside no-mail qualification' {
    $receipt.Publication.Mail = 'UpstreamUnverified'
    $r = Assert-MaesterValidationReceipt -Json ($receipt | ConvertTo-Json -Depth 8) @expected -ExpectMail $true
    $r.Publication.Mail | Should -Be 'UpstreamUnverified'
  }
  It 'rejects disabled mail evidence when the configured job has mail configured' {
    { Assert-MaesterValidationReceipt -Json ($receipt | ConvertTo-Json -Depth 8) @expected -ExpectMail $true } | Should -Throw '*receiptInvalidOrMismatched*'
  }
  It 'fails closed for <_>' -ForEach @('old-execution','stale','future','runner','gate','lock','runtime','modules','schema-string','schema-boolean','count-boolean','count-string','zero-tests','errors','junit','core','report-hash','archive','latest','webapp','mail','modules-count-key','core-count-key','wrong-type','extra-field') {
    switch ($_) {
      'old-execution' { $receipt.ExecutionName = 'older-good-run' }
      'stale' { $receipt.StartedAt = [datetimeoffset]::UtcNow.AddDays(-1).ToString('o') }
      'future' { $receipt.CompletedAt = [datetimeoffset]::UtcNow.AddDays(1).ToString('o') }
      'runner' { $receipt.Source.RunnerSha256 = 'c'*64 }
      'gate' { $receipt.Source.GateSha256 = 'c'*64 }
      'lock' { $receipt.Source.PackageLockSha256 = 'c'*64 }
      'runtime' { $receipt.Runtime.PowerShell = '7.6.0-preview.5' }
      'modules' { $receipt.Runtime.Modules.Maester = '2.1.0' }
      'schema-string' { $receipt.SchemaVersion = '1' }
      'schema-boolean' { $receipt.SchemaVersion = $true }
      'count-boolean' { $receipt.Assessment.Counts.PassedCount = $true }
      'count-string' { $receipt.Assessment.Counts.PassedCount = '1' }
      'zero-tests' { $receipt.Assessment.Counts.TotalCount = 0 }
      'errors' { $receipt.Assessment.Counts.ErrorCount = 1 }
      'junit' { $receipt.Assessment.JunitErrors = 1 }
      'core' { $receipt.Assessment.CoreCases['MT.1068'] = 'Skipped' }
      'report-hash' { $receipt.Assessment.ReportSha256 = 'invalid' }
      'archive' { $receipt.Publication.Archive = 'Failed' }
      'latest' { $receipt.Publication.Latest = 'Disabled' }
      'webapp' { $expected.ExpectWebApp = $true }
      'mail' { $receipt.Publication.Mail = 'UpstreamUnverified' }
      'modules-count-key' { $receipt.Runtime.Modules.Count = 5 }
      'core-count-key' { $receipt.Assessment.CoreCases.Count = 2 }
      'wrong-type' { $receipt.Runtime.Modules = @('Maester') }
      'extra-field' { $receipt.Source.Unexpected = 'must not be returned' }
    }
    { Assert-MaesterValidationReceipt -Json ($receipt | ConvertTo-Json -Depth 8) @expected } | Should -Throw '*receiptInvalidOrMismatched*'
  }
  It 'rejects array-valued string field <_>' -ForEach @('Kind','ExecutionName','StartedAt','CompletedAt','Source.RunnerSha256','Source.GateSha256','Source.PackageLockSha256','Runtime.PowerShell','Runtime.DotNet','Runtime.Edition','Runtime.OS','Runtime.Architecture','Runtime.Modules.Maester','Assessment.Outcome','Assessment.ReportSha256','Assessment.JunitSha256','Assessment.CoreCases.MT.1068','Publication.Archive','Publication.Latest','Publication.WebApp','Publication.Mail') {
    $keys = $_ -split '\.', 3
    $object = $receipt
    if ($_.StartsWith('Assessment.CoreCases.')) { $object = $receipt.Assessment.CoreCases; $key = 'MT.1068' }
    else {
      for ($i = 0; $i -lt $keys.Count - 1; $i++) { $object = $object[$keys[$i]] }
      $key = $keys[-1]
    }
    $value = $object[$key]
    $object[$key] = @($value,$value)
    { Assert-MaesterValidationReceipt -Json ($receipt | ConvertTo-Json -Depth 8) @expected } | Should -Throw '*receiptInvalidOrMismatched*'
  }
  It 'rejects malformed, duplicate-key and oversized receipt JSON' -ForEach @('{broken','{"SchemaVersion":1,"schemaVersion":1}',(' ' * 16385)) {
    { Assert-MaesterValidationReceipt -Json $_ @expected } | Should -Throw '*receiptInvalidOrMismatched*'
  }
}
