Describe 'Maester 3.0.0 live-promotion candidate and offline rollback' {
  BeforeAll {
    $repo = Split-Path $PSScriptRoot -Parent
    Import-Module (Join-Path $repo 'scripts/Maester.AssessmentEvidence.psm1') -Force
    $expected300Sha = '56803C2BFE4091DD25F9A3E2BE5B946805DDC8794D08C24C9835B096EF663C10'
    $expected230Sha = '95F720822D04271F5E15F4665BC017111DC72E17B97E5D0525CB4EC2FF5BD0B0'

    function New-V3Receipt {
      param(
        [hashtable]$ExpectedSource,
        [hashtable]$ExpectedModules,
        [string]$ExecutionName = 'exec-300-01',
        [bool]$ExpectWebApp = $false
      )
      $now = [datetimeoffset]::UtcNow
      [ordered]@{
        SchemaVersion = 1
        Kind          = 'MaesterContainer300Assessment'
        ExecutionName = $ExecutionName
        StartedAt     = $now.AddSeconds(-15).ToString('o')
        CompletedAt   = $now.ToString('o')
        Source        = [ordered]@{
          RunnerSha256      = $ExpectedSource.RunnerSha256
          GateSha256        = $ExpectedSource.GateSha256
          PackageLockSha256 = $ExpectedSource.PackageLockSha256
        }
        Runtime       = [ordered]@{
          PowerShell   = '7.6.6'
          DotNet       = '10.0.5'
          Edition      = 'Core'
          OS           = 'Linux'
          Architecture = 'X64'
          Modules      = $ExpectedModules
        }
        Assessment    = [ordered]@{
          Outcome      = 'Completed'
          Counts       = [ordered]@{
            TotalCount       = 6
            PassedCount      = 2
            FailedCount      = 1
            ErrorCount       = 0
            InvestigateCount = 1
            SkippedCount     = 1
            NotRunCount      = 1
          }
          RunId        = '11111111-2222-4333-8444-555555555555'
          ReportSha256 = ('a' * 64)
          JsonSha256   = ('b' * 64)
          JunitSha256  = ('c' * 64)
        }
        Publication   = [ordered]@{
          Archive = 'Published'
          Latest  = 'Published'
          WebApp  = $(if ($ExpectWebApp) { 'Published' } else { 'Disabled' })
          Mail    = 'Disabled'
        }
      }
    }
  }

  It 'deliberately pins Maester 3.0.0 with the verified PowerShell Gallery SHA-256' {
    $lock = Get-Content -LiteralPath (Join-Path $repo 'runtime-packages.lock.json') -Raw | ConvertFrom-Json
    $maester = @($lock.packages | Where-Object name -CEQ 'Maester')
    $maester.Count | Should -Be 1
    $maester[0].version | Should -BeExactly '3.0.0'
    $maester[0].sha256 | Should -BeExactly $expected300Sha
  }

  It 'preserves normal azd entrypoints without requiring manual runner switches' {
    $azureYaml = Get-Content -LiteralPath (Join-Path $repo 'azure.yaml') -Raw
    $dockerfile = Get-Content -LiteralPath (Join-Path $repo 'Dockerfile') -Raw
    $bootstrap = Get-Content -LiteralPath (Join-Path $repo 'scripts/Start-MaesterRuntimeBootstrap.sh') -Raw
    $azureYaml | Should -Match 'run:\s*\./scripts/Run-AzdPreUp\.ps1'
    $azureYaml | Should -Match 'run:\s*\./scripts/Run-AzdPreProvision\.ps1'
    $azureYaml | Should -Match 'run:\s*\./scripts/Run-AzdPostProvision\.ps1 -InteractiveConsent'
    $dockerfile | Should -Match 'CMD \["/bin/sh", "/opt/maester/Start-MaesterContainerJob\.sh", "acr"\]'
    $bootstrap | Should -Match 'Start-MaesterContainerJob\.sh" nonacr'
  }

  It 'validates a genuine MaesterContainer300Assessment receipt and rejects tampered variants' {
    $source = @{ RunnerSha256 = ('1' * 64); GateSha256 = ('2' * 64); PackageLockSha256 = ('3' * 64) }
    $modules = [ordered]@{
      'Az.Accounts'                    = '5.5.3'
      'Microsoft.Graph.Authentication' = '2.41.0'
      'Pester'                         = '6.2.0'
      'Maester'                        = '3.0.0'
      'DnsClient-PS'                   = '1.2.1'
    }
    $valid = New-V3Receipt -ExpectedSource $source -ExpectedModules $modules -ExpectWebApp $true
    $verified = Assert-MaesterValidationReceipt -Json ($valid | ConvertTo-Json -Depth 10) `
      -ExecutionName 'exec-300-01' -ExpectedSource $source -ExpectedModules $modules `
      -NotBefore ([datetimeoffset]::UtcNow.AddMinutes(-1)) -ExpectWebApp $true -ExpectMail $false
    $verified.Kind | Should -BeExactly 'MaesterContainer300Assessment'
    $verified.Assessment.JsonSha256 | Should -BeExactly ('b' * 64)

    # Reject wrong kind (2.3.0 receipt when 3.0.0 is locked)
    $wrongKind = New-V3Receipt -ExpectedSource $source -ExpectedModules $modules
    $wrongKind.Kind = 'MaesterContainerAssessment'
    { Assert-MaesterValidationReceipt -Json ($wrongKind | ConvertTo-Json -Depth 10) -ExecutionName 'exec-300-01' -ExpectedSource $source -ExpectedModules $modules -NotBefore ([datetimeoffset]::UtcNow.AddMinutes(-1)) -ExpectWebApp $false } | Should -Throw '*validation.receiptInvalidOrMismatched*'

    # Reject 3.0.0 receipt when expecting 2.3.0 rollback lock
    $modules230 = [ordered]@{ 'Az.Accounts' = '5.5.3'; 'Microsoft.Graph.Authentication' = '2.41.0'; 'Pester' = '6.2.0'; 'Maester' = '2.3.0'; 'DnsClient-PS' = '1.2.1' }
    { Assert-MaesterValidationReceipt -Json ($valid | ConvertTo-Json -Depth 10) -ExecutionName 'exec-300-01' -ExpectedSource $source -ExpectedModules $modules230 -NotBefore ([datetimeoffset]::UtcNow.AddMinutes(-1)) -ExpectWebApp $true } | Should -Throw '*validation.receiptInvalidOrMismatched*'

    # Reject empty/invalid RunId
    $badRunId = New-V3Receipt -ExpectedSource $source -ExpectedModules $modules
    $badRunId.Assessment.RunId = '00000000-0000-0000-0000-000000000000'
    { Assert-MaesterValidationReceipt -Json ($badRunId | ConvertTo-Json -Depth 10) -ExecutionName 'exec-300-01' -ExpectedSource $source -ExpectedModules $modules -NotBefore ([datetimeoffset]::UtcNow.AddMinutes(-1)) -ExpectWebApp $false } | Should -Throw '*validation.receiptInvalidOrMismatched*'

    # Reject missing JsonSha256
    $noJsonHash = New-V3Receipt -ExpectedSource $source -ExpectedModules $modules
    $noJsonHash.Assessment.Remove('JsonSha256')
    { Assert-MaesterValidationReceipt -Json ($noJsonHash | ConvertTo-Json -Depth 10) -ExecutionName 'exec-300-01' -ExpectedSource $source -ExpectedModules $modules -NotBefore ([datetimeoffset]::UtcNow.AddMinutes(-1)) -ExpectWebApp $false } | Should -Throw '*validation.receiptInvalidOrMismatched*'

    # Reject zero executed controls
    $zeroExec = New-V3Receipt -ExpectedSource $source -ExpectedModules $modules
    $zeroExec.Assessment.Counts.PassedCount = 0
    $zeroExec.Assessment.Counts.FailedCount = 0
    $zeroExec.Assessment.Counts.InvestigateCount = 0
    $zeroExec.Assessment.Counts.SkippedCount = 3
    $zeroExec.Assessment.Counts.NotRunCount = 3
    { Assert-MaesterValidationReceipt -Json ($zeroExec | ConvertTo-Json -Depth 10) -ExecutionName 'exec-300-01' -ExpectedSource $source -ExpectedModules $modules -NotBefore ([datetimeoffset]::UtcNow.AddMinutes(-1)) -ExpectWebApp $false } | Should -Throw '*validation.receiptInvalidOrMismatched*'

    # Reject ExpectMail = $true on 3.0.0
    { Assert-MaesterValidationReceipt -Json ($valid | ConvertTo-Json -Depth 10) -ExecutionName 'exec-300-01' -ExpectedSource $source -ExpectedModules $modules -NotBefore ([datetimeoffset]::UtcNow.AddMinutes(-1)) -ExpectWebApp $true -ExpectMail $true } | Should -Throw '*validation.receiptInvalidOrMismatched*'
  }

  It 'fails closed on normal entry with a tampered 3.0.0 SHA-256 or incompatible options before auth' {
    $staged = Join-Path $TestDrive 'tampered-300'
    New-Item -ItemType Directory -Path $staged | Out-Null
    Copy-Item -LiteralPath (Join-Path $repo 'scripts/Invoke-MaesterContainerJob.ps1') -Destination $staged
    $lock = Get-Content -LiteralPath (Join-Path $repo 'runtime-packages.lock.json') -Raw | ConvertFrom-Json
    ($lock.packages | Where-Object name -CEQ 'Maester').sha256 = '0' * 64
    $lock | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $staged 'runtime-packages.lock.json')
    { & (Join-Path $staged 'Invoke-MaesterContainerJob.ps1') -ValidateRuntimeOnly } | Should -Throw '*assessment.v3.candidateLockRequired*'

    # Restore exact 3.0.0 SHA-256 and test MAIL_RECIPIENT rejection on normal entry
    ($lock.packages | Where-Object name -CEQ 'Maester').sha256 = $expected300Sha
    $lock | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $staged 'runtime-packages.lock.json')
    $prevMail = $env:MAIL_RECIPIENT
    try {
      $env:MAIL_RECIPIENT = 'ops@example.com'
      { & (Join-Path $staged 'Invoke-MaesterContainerJob.ps1') -ValidateRuntimeOnly } | Should -Throw '*assessment.v3.incompatibleOptions*'
    }
    finally {
      $env:MAIL_RECIPIENT = $prevMail
    }
  }

  It 'supports safe offline rollback to 2.3.0 while rejecting explicit -EnableMaester300Evidence on a 2.3.0 lock' {
    $staged = Join-Path $TestDrive 'rollback-230'
    New-Item -ItemType Directory -Path $staged | Out-Null
    Copy-Item -LiteralPath (Join-Path $repo 'scripts/Invoke-MaesterContainerJob.ps1') -Destination $staged
    $lock = Get-Content -LiteralPath (Join-Path $repo 'runtime-packages.lock.json') -Raw | ConvertFrom-Json
    $maester = $lock.packages | Where-Object name -CEQ 'Maester'
    $maester.version = '2.3.0'
    $maester.sha256 = $expected230Sha
    $lock | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $staged 'runtime-packages.lock.json')

    { & (Join-Path $staged 'Invoke-MaesterContainerJob.ps1') -ValidateRuntimeOnly -EnableMaester300Evidence } | Should -Throw '*assessment.v3.candidateLockRequired*'
  }

  It 'refuses inline mail in Invoke-JobValidation.ps1 when Maester 3.0.0 is locked' {
    $validator = Get-Content -LiteralPath (Join-Path $repo 'scripts/Invoke-JobValidation.ps1') -Raw
    $validator | Should -Match ([regex]::Escape("if (`$expectedModules['Maester'] -ceq '3.0.0' -and `$expectMail) { throw 'validation.mailMustBeDisabled' }"))
  }
}
