Describe 'Maester 3.0.0 live-promotion candidate, compatibility guards, and offline rollback' {
  BeforeAll {
    $repo = Split-Path $PSScriptRoot -Parent
    Import-Module (Join-Path $repo 'scripts/Maester.AssessmentEvidence.psm1') -Force
    Import-Module (Join-Path $repo 'scripts/Maester-RuntimeCompatibility.psm1') -Force
    . (Join-Path $PSScriptRoot 'fixtures/AssessmentEvidence.ps1')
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
          CoreCases    = [ordered]@{
            'MT.1068' = 'Passed'
            'MT.1069' = 'Failed'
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

  It 'pins Maester to an exact reviewed version and PowerShell Gallery SHA-256 (3.0.0 candidate or 2.3.0 rollback)' {
    $lock = Get-Content -LiteralPath (Join-Path $repo 'runtime-packages.lock.json') -Raw | ConvertFrom-Json
    $maester = @($lock.packages | Where-Object name -CEQ 'Maester')
    $maester.Count | Should -Be 1
    $maester[0].version | Should -BeIn @('3.0.0', '2.3.0')
    $expectedSha = if ($maester[0].version -ceq '3.0.0') { $expected300Sha } else { $expected230Sha }
    $maester[0].sha256 | Should -BeExactly $expectedSha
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

  It 'protects incompatible 2.3.0 configurations before ARM provision, consent, and image build' {
    $preprov = Get-Content -LiteralPath (Join-Path $repo 'scripts/Run-AzdPreProvision.ps1') -Raw
    $preprov.IndexOf('Assert-MaesterRuntimeCompatibility') | Should -BeGreaterThan -1
    $preprov.IndexOf('Assert-MaesterRuntimeCompatibility') | Should -BeLessThan $preprov.IndexOf('Invoke-MaesterPreProvision')

    $setup = Get-Content -LiteralPath (Join-Path $repo 'scripts/Setup-PostDeploy.ps1') -Raw
    $setup.IndexOf('Assert-MaesterRuntimeCompatibility') | Should -BeGreaterThan -1
    $setup.IndexOf('Assert-MaesterRuntimeCompatibility') | Should -BeLessThan $setup.IndexOf('Assert-GraphAccess')

    $build = Get-Content -LiteralPath (Join-Path $repo 'scripts/Build-MaesterImage.ps1') -Raw
    $build.IndexOf('Assert-MaesterRuntimeCompatibility') | Should -BeGreaterThan -1
    $build.IndexOf('Assert-MaesterRuntimeCompatibility') | Should -BeLessThan $build.IndexOf('az acr build')

    # Stage a 3.0.0 lock and verify every incompatible feature fails closed with the 2.3.0 retention pin.
    $lock300Path = Join-Path $TestDrive 'compat-300.lock.json'
    $lock230Path = Join-Path $TestDrive 'compat-230.lock.json'
    $lockObj = Get-Content -LiteralPath (Join-Path $repo 'runtime-packages.lock.json') -Raw | ConvertFrom-Json
    ($lockObj.packages | Where-Object name -CEQ 'Maester').version = '3.0.0'
    ($lockObj.packages | Where-Object name -CEQ 'Maester').sha256 = $expected300Sha
    $lockObj | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $lock300Path
    ($lockObj.packages | Where-Object name -CEQ 'Maester').version = '2.3.0'
    ($lockObj.packages | Where-Object name -CEQ 'Maester').sha256 = $expected230Sha
    $lockObj | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $lock230Path

    { Assert-MaesterRuntimeCompatibility -LockPath $lock300Path -Stage 'PreProvision' -MailRecipient 'ops@example.com' } | Should -Throw "*compatibility.v3.incompatibleConfiguration*$expected230Sha*"
    { Assert-MaesterRuntimeCompatibility -LockPath $lock300Path -Stage 'Setup' -IncludeMailSend $true } | Should -Throw "*compatibility.v3.incompatibleConfiguration*INCLUDE_MAIL_SEND*"
    { Assert-MaesterRuntimeCompatibility -LockPath $lock300Path -Stage 'Setup' -JobEnv @([pscustomobject]@{ name = 'MAIL_RECIPIENT'; value = 'ops@example.com' }) } | Should -Throw "*compatibility.v3.incompatibleConfiguration*MAIL_RECIPIENT*"
    { Assert-MaesterRuntimeCompatibility -LockPath $lock300Path -Stage 'Build' -JobCommand @('/bin/sh', '/opt/maester/Start-MaesterContainerJob.sh', 'acr', '-EnableCustomTests') } | Should -Throw "*compatibility.v3.incompatibleConfiguration*CustomTests*"
    { Assert-MaesterRuntimeCompatibility -LockPath $lock300Path -Stage 'Build' -JobCommand @('/bin/sh', '/opt/maester/Start-MaesterContainerJob.sh', 'acr', '-EnableApprovedDrift') } | Should -Throw "*compatibility.v3.incompatibleConfiguration*ApprovedDrift*"

    # Verify the same supported features remain permitted on the 2.3.0 retention lock.
    { Assert-MaesterRuntimeCompatibility -LockPath $lock230Path -Stage 'PreProvision' -MailRecipient 'ops@example.com' -IncludeMailSend $true -EnableCustomTests $true -EnableApprovedDrift $true } | Should -Not -Throw
  }

  It 'validates a genuine MaesterContainer300Assessment receipt and rejects tampered or partial-coverage variants' {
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
    $verified.Assessment.CoreCases['MT.1068'] | Should -BeExactly 'Passed'
    $verified.Assessment.CoreCases['MT.1069'] | Should -BeExactly 'Failed'

    # Reject wrong kind (2.3.0 receipt when 3.0.0 is locked)
    $wrongKind = New-V3Receipt -ExpectedSource $source -ExpectedModules $modules
    $wrongKind.Kind = 'MaesterContainerAssessment'
    { Assert-MaesterValidationReceipt -Json ($wrongKind | ConvertTo-Json -Depth 10) -ExecutionName 'exec-300-01' -ExpectedSource $source -ExpectedModules $modules -NotBefore ([datetimeoffset]::UtcNow.AddMinutes(-1)) -ExpectWebApp $false } | Should -Throw '*validation.receiptInvalidOrMismatched*'

    # Reject 3.0.0 receipt when expecting 2.3.0 rollback lock
    $modules230 = [ordered]@{ 'Az.Accounts' = '5.5.3'; 'Microsoft.Graph.Authentication' = '2.41.0'; 'Pester' = '6.2.0'; 'Maester' = '2.3.0'; 'DnsClient-PS' = '1.2.1' }
    { Assert-MaesterValidationReceipt -Json ($valid | ConvertTo-Json -Depth 10) -ExecutionName 'exec-300-01' -ExpectedSource $source -ExpectedModules $modules230 -NotBefore ([datetimeoffset]::UtcNow.AddMinutes(-1)) -ExpectWebApp $true } | Should -Throw '*validation.receiptInvalidOrMismatched*'

    # Reject missing CoreCases (partial assessment)
    $noCore = New-V3Receipt -ExpectedSource $source -ExpectedModules $modules
    $noCore.Assessment.Remove('CoreCases')
    { Assert-MaesterValidationReceipt -Json ($noCore | ConvertTo-Json -Depth 10) -ExecutionName 'exec-300-01' -ExpectedSource $source -ExpectedModules $modules -NotBefore ([datetimeoffset]::UtcNow.AddMinutes(-1)) -ExpectWebApp $false } | Should -Throw '*validation.receiptInvalidOrMismatched*'

    # Reject skipped core control (partial coverage)
    $skippedCore = New-V3Receipt -ExpectedSource $source -ExpectedModules $modules
    $skippedCore.Assessment.CoreCases['MT.1068'] = 'Skipped'
    { Assert-MaesterValidationReceipt -Json ($skippedCore | ConvertTo-Json -Depth 10) -ExecutionName 'exec-300-01' -ExpectedSource $source -ExpectedModules $modules -NotBefore ([datetimeoffset]::UtcNow.AddMinutes(-1)) -ExpectWebApp $false } | Should -Throw '*validation.receiptInvalidOrMismatched*'

    # Reject single executed control (below core count)
    $singleControl = New-V3Receipt -ExpectedSource $source -ExpectedModules $modules
    $singleControl.Assessment.Counts.PassedCount = 1
    $singleControl.Assessment.Counts.FailedCount = 0
    $singleControl.Assessment.Counts.SkippedCount = 3
    { Assert-MaesterValidationReceipt -Json ($singleControl | ConvertTo-Json -Depth 10) -ExecutionName 'exec-300-01' -ExpectedSource $source -ExpectedModules $modules -NotBefore ([datetimeoffset]::UtcNow.AddMinutes(-1)) -ExpectWebApp $false } | Should -Throw '*validation.receiptInvalidOrMismatched*'

    # Reject empty/invalid RunId
    $badRunId = New-V3Receipt -ExpectedSource $source -ExpectedModules $modules
    $badRunId.Assessment.RunId = '00000000-0000-0000-0000-000000000000'
    { Assert-MaesterValidationReceipt -Json ($badRunId | ConvertTo-Json -Depth 10) -ExecutionName 'exec-300-01' -ExpectedSource $source -ExpectedModules $modules -NotBefore ([datetimeoffset]::UtcNow.AddMinutes(-1)) -ExpectWebApp $false } | Should -Throw '*validation.receiptInvalidOrMismatched*'

    # Reject missing JsonSha256
    $noJsonHash = New-V3Receipt -ExpectedSource $source -ExpectedModules $modules
    $noJsonHash.Assessment.Remove('JsonSha256')
    { Assert-MaesterValidationReceipt -Json ($noJsonHash | ConvertTo-Json -Depth 10) -ExecutionName 'exec-300-01' -ExpectedSource $source -ExpectedModules $modules -NotBefore ([datetimeoffset]::UtcNow.AddMinutes(-1)) -ExpectWebApp $false } | Should -Throw '*validation.receiptInvalidOrMismatched*'

    # Reject ExpectMail = $true on 3.0.0
    { Assert-MaesterValidationReceipt -Json ($valid | ConvertTo-Json -Depth 10) -ExecutionName 'exec-300-01' -ExpectedSource $source -ExpectedModules $modules -NotBefore ([datetimeoffset]::UtcNow.AddMinutes(-1)) -ExpectWebApp $true -ExpectMail $true } | Should -Throw '*validation.receiptInvalidOrMismatched*'
  }

  It 'fails closed on normal entry with a tampered 3.0.0 SHA-256 or incompatible options before auth' {
    $staged = Join-Path $TestDrive 'tampered-300'
    New-Item -ItemType Directory -Path $staged | Out-Null
    Copy-Item -LiteralPath (Join-Path $repo 'scripts/Invoke-MaesterContainerJob.ps1') -Destination $staged
    $lock = Get-Content -LiteralPath (Join-Path $repo 'runtime-packages.lock.json') -Raw | ConvertFrom-Json
    ($lock.packages | Where-Object name -CEQ 'Maester').version = '3.0.0'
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

  It 'proves offline rollback to 2.3.0 succeeds through normal entry and validator while rejecting -EnableMaester300Evidence' {
    $importModuleCommand = Get-Command Import-Module -CommandType Cmdlet
    $getModuleCommand = Get-Command Get-Module -CommandType Cmdlet
    $staged = Join-Path $TestDrive 'rollback-230-e2e'
    $moduleRoot = Join-Path $TestDrive 'rollback-230-module'
    New-Item -ItemType Directory -Path $staged, (Join-Path $moduleRoot 'tests/Maester/Entra') -Force | Out-Null
    foreach ($name in 'Invoke-MaesterContainerJob.ps1','Maester.AssessmentEvidence.psm1') {
      Copy-Item -LiteralPath (Join-Path $repo "scripts/$name") -Destination $staged
    }
    Set-Content -LiteralPath (Join-Path $moduleRoot 'tests/fixture.Tests.ps1') '# offline rollback fixture'
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'fixtures/maester-230/WhatIfDiscovery.ps1') -Destination (Join-Path $moduleRoot 'tests/Maester/Entra/Test-ConditionalAccessWhatIf.Tests.ps1')

    $lock = Get-Content -LiteralPath (Join-Path $repo 'runtime-packages.lock.json') -Raw | ConvertFrom-Json
    $maester = $lock.packages | Where-Object name -CEQ 'Maester'
    $maester.version = '2.3.0'
    $maester.sha256 = $expected230Sha
    $lockPath = Join-Path $staged 'runtime-packages.lock.json'
    $lock | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $lockPath

    # 1. Explicit v3 switch still fails closed against the 2.3.0 lock.
    { & (Join-Path $staged 'Invoke-MaesterContainerJob.ps1') -ValidateRuntimeOnly -EnableMaester300Evidence } | Should -Throw '*assessment.v3.candidateLockRequired*'

    # 2. Normal entry (no switches) executes the 2.3.0 path and emits a receipt accepted by Assert-MaesterValidationReceipt.
    $fixtureVersions = @{}
    foreach ($p in $lock.packages) { $fixtureVersions[[string]$p.name] = [string]$p.version }
    $savedEnv = @{}
    $envNames = @('TEMP','TMPDIR','STORAGE_ACCOUNT_NAME','INCLUDE_EXCHANGE','INCLUDE_TEAMS','INCLUDE_AZURE','MAIL_RECIPIENT','WEB_APP_NAME','WEB_APP_RESOURCE_GROUP_NAME','CONTAINER_APP_JOB_EXECUTION_NAME')
    foreach ($n in $envNames) { $savedEnv[$n] = [Environment]::GetEnvironmentVariable($n); [Environment]::SetEnvironmentVariable($n, $null) }
    $savedFunctions = @{}
    foreach ($fn in 'Connect-AzAccount','Connect-MgGraph','Get-MgContext','Get-AzAccessToken','Invoke-Maester') {
      $savedFunctions[$fn] = (Get-Command $fn -CommandType Function -ErrorAction SilentlyContinue).ScriptBlock
    }
    $captured = @{ ReceiptJson = $null }
    try {
      $env:TEMP = Join-Path $TestDrive 'rollback-temp'
      New-Item -ItemType Directory -Path $env:TEMP | Out-Null
      $env:TMPDIR = $env:TEMP
      $env:STORAGE_ACCOUNT_NAME = 'rollbackstorage'
      $env:CONTAINER_APP_JOB_EXECUTION_NAME = 'rollback-exec-01'
      function global:Connect-AzAccount { param([switch]$Identity) }
      function global:Connect-MgGraph { param([switch]$Identity,[switch]$NoWelcome) }
      function global:Get-MgContext { [pscustomobject]@{ TenantId = 'offline-tenant' } }
      function global:Get-AzAccessToken { param($ResourceUrl,[switch]$AsSecureString) [pscustomobject]@{ Token = (ConvertTo-SecureString 'offline-token' -AsPlainText -Force) } }
      function global:Invoke-Maester {
        param($Path,$OutputFolder,$PesterConfiguration,[switch]$NonInteractive,[switch]$PassThru,$OutputFolderFileName,[switch]$DisableTelemetry,[switch]$SkipVersionCheck,$MailRecipient,$MailUserId)
        $report = Join-Path $OutputFolder 'assessment.html'
        Set-Content -LiteralPath $report -Value '<html><body>2.3.0 rollback report</body></html>'
        Set-Content -LiteralPath $PesterConfiguration.TestResult.OutputPath.Value -Value '<testsuites tests="5" errors="0" failures="1" disabled="3" />'
        $r = New-TestAssessmentResult $Path
        $r | Add-Member OutputFiles ([pscustomobject]@{ OutputHtmlFile = $report })
        return $r
      }
      Mock Get-Module { & $getModuleCommand -Name $Name -ListAvailable:$ListAvailable }
      Mock Get-Module {
        [pscustomobject]@{ Name = $Name; Version = [version]$fixtureVersions[([string]$Name[0])]; Path = (Join-Path $moduleRoot 'Maester.psd1') }
      } -ParameterFilter { $Name -in @('Az.Accounts','Microsoft.Graph.Authentication','Pester','Maester','DnsClient-PS') }
      Mock Import-Module {
        if ([string]$Name -cne (Join-Path $staged 'Maester.AssessmentEvidence.psm1')) { throw "Unexpected import: $Name" }
        & $importModuleCommand -Name $Name -Force -Global -ErrorAction Stop
      }
      Mock Import-Module {} -ParameterFilter { $Name -in @('Az.Accounts','Microsoft.Graph.Authentication','Pester','Maester','DnsClient-PS') }
      Mock Invoke-RestMethod {
        if ($Uri -like '*/validation-receipts/rollback-exec-01.json') {
          $captured.ReceiptJson = Get-Content -LiteralPath $InFile -Raw
        }
      }

      $startedAt = [datetimeoffset]::UtcNow
      & (Join-Path $staged 'Invoke-MaesterContainerJob.ps1') | Out-Null

      $captured.ReceiptJson | Should -Not -BeNullOrEmpty
      $expectedSource = Get-MaesterEvidenceSource -ScriptsRoot $staged -LockPath $lockPath
      $expectedModules = [ordered]@{
        'Az.Accounts'                    = $fixtureVersions['Az.Accounts']
        'Microsoft.Graph.Authentication' = $fixtureVersions['Microsoft.Graph.Authentication']
        'Pester'                         = $fixtureVersions['Pester']
        'Maester'                        = '2.3.0'
        'DnsClient-PS'                   = $fixtureVersions['DnsClient-PS']
      }
      $validated = Assert-MaesterValidationReceipt -Json $captured.ReceiptJson -ExecutionName 'rollback-exec-01' `
        -ExpectedSource $expectedSource -ExpectedModules $expectedModules -NotBefore $startedAt -ExpectWebApp $false -ExpectMail $false
      $validated.Kind | Should -BeExactly 'MaesterContainerAssessment'
      $validated.Runtime.Modules.Maester | Should -BeExactly '2.3.0'
      $validated.Assessment.CoreCases['MT.1068'] | Should -BeExactly 'Passed'
      $validated.Assessment.CoreCases['MT.1069'] | Should -BeExactly 'Failed'
    }
    finally {
      foreach ($n in $envNames) { [Environment]::SetEnvironmentVariable($n, $savedEnv[$n]) }
      foreach ($fn in $savedFunctions.Keys) {
        Remove-Item "function:global:$fn" -ErrorAction SilentlyContinue
        if ($savedFunctions[$fn]) { Set-Item "function:global:$fn" $savedFunctions[$fn] }
      }
    }
  }

  It 'refuses inline mail in Invoke-JobValidation.ps1 when Maester 3.0.0 is locked' {
    $validator = Get-Content -LiteralPath (Join-Path $repo 'scripts/Invoke-JobValidation.ps1') -Raw
    $validator | Should -Match ([regex]::Escape("if (`$expectedModules['Maester'] -ceq '3.0.0' -and `$expectMail) { throw 'validation.mailMustBeDisabled' }"))
  }
}
