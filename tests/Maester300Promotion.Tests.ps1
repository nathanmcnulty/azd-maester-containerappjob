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
          PesterEngineSha256 = ('d' * 64)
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

    # Verify hashtable JobEnv entries (from ConvertFrom-Json -AsHashtable in ARM inventory) are inspected too.
    { Assert-MaesterRuntimeCompatibility -LockPath $lock300Path -Stage 'PreProvision' -JobEnv @(@{ name = 'MAIL_RECIPIENT'; value = 'ops@example.com' }) } | Should -Throw "*compatibility.v3.incompatibleConfiguration*MAIL_RECIPIENT*"
    { Assert-MaesterRuntimeCompatibility -LockPath $lock300Path -Stage 'PreProvision' -JobEnv @(@{ name = 'INCLUDE_MAIL_SEND'; value = 'true' }) } | Should -Throw "*compatibility.v3.incompatibleConfiguration*INCLUDE_MAIL_SEND*"
  }

  It 'enforces cumulative multi-container, secretRef, switch-form, and incomplete-inventory compatibility rules' {
    $lock300Path = Join-Path $TestDrive 'compat-multi-300.lock.json'
    $lock230Path = Join-Path $TestDrive 'compat-multi-230.lock.json'
    $lockObj = Get-Content -LiteralPath (Join-Path $repo 'runtime-packages.lock.json') -Raw | ConvertFrom-Json
    ($lockObj.packages | Where-Object name -CEQ 'Maester').version = '3.0.0'
    ($lockObj.packages | Where-Object name -CEQ 'Maester').sha256 = $expected300Sha
    $lockObj | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $lock300Path
    ($lockObj.packages | Where-Object name -CEQ 'Maester').version = '2.3.0'
    ($lockObj.packages | Where-Object name -CEQ 'Maester').sha256 = $expected230Sha
    $lockObj | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $lock230Path

    function New-TargetJobFixture {
      param([object[]]$Containers)
      [pscustomobject]@{
        Id            = '/subscriptions/11111111-1111-4111-8111-111111111111/resourceGroups/rg-test/providers/Microsoft.App/jobs/caj-maester-test-abc123'
        Name          = 'caj-maester-test-abc123'
        HasContainers = $true
        Containers    = $Containers
      }
    }

    # Clean unconfigured control (empty literal recipient, explicit false flags, unrelated secretRef, explicit :$false switches)
    $cleanJob = New-TargetJobFixture -Containers @(
      @{
        name    = 'maester'
        env     = @(
          @{ name = 'MAIL_RECIPIENT'; value = '' }
          @{ name = 'INCLUDE_MAIL_SEND'; value = 'false' }
          @{ name = 'ENABLE_CUSTOM_TESTS'; value = 'FALSE' }
          @{ name = 'ENABLE_APPROVED_DRIFT'; value = '' }
          @{ name = 'UNRELATED_TOKEN'; secretRef = 'unrelated-secret-ref' }
        )
        command = @('/bin/sh', '-c', 'pwsh -File /opt/maester/Invoke-MaesterContainerJob.ps1 -EnableCustomTests:$false')
        args    = @('-enableapproveddrift:$FALSE')
      }
      @{
        name    = 'sidecar'
        env     = @(@{ name = 'OTHER_SECRET'; secretRef = 'sidecar-secret' })
        command = @('/bin/sh', '-c', 'echo ok')
        args    = @()
      }
    )
    { Assert-MaesterRuntimeCompatibility -LockPath $lock300Path -Stage 'PreProvision' -TargetJob $cleanJob } | Should -Not -Throw

    # Conflicting entries within one container: later false/empty cannot erase earlier blocker
    $withinContainerMail = New-TargetJobFixture -Containers @(
      @{
        name = 'maester'
        env  = @(
          @{ name = 'MAIL_RECIPIENT'; value = 'ops@example.com' }
          @{ name = 'MAIL_RECIPIENT'; value = '' }
        )
      }
    )
    { Assert-MaesterRuntimeCompatibility -LockPath $lock300Path -Stage 'PreProvision' -TargetJob $withinContainerMail } |
      Should -Throw "*compatibility.v3.incompatibleConfiguration*MAIL_RECIPIENT*caj-maester-test-abc123*maester*"

    $withinContainerFlag = New-TargetJobFixture -Containers @(
      @{
        name = 'maester'
        env  = @(
          @{ name = 'INCLUDE_MAIL_SEND'; value = 'true' }
          @{ name = 'INCLUDE_MAIL_SEND'; value = 'false' }
        )
      }
    )
    { Assert-MaesterRuntimeCompatibility -LockPath $lock300Path -Stage 'PreProvision' -TargetJob $withinContainerFlag } |
      Should -Throw "*compatibility.v3.incompatibleConfiguration*INCLUDE_MAIL_SEND*caj-maester-test-abc123*maester*"

    # Conflicting entries across containers: container 1 false/empty cannot erase container 0 blocker, and container 1 blocker is caught
    $acrossContainers0 = New-TargetJobFixture -Containers @(
      @{ name = 'primary'; env = @(@{ name = 'ENABLE_CUSTOM_TESTS'; value = 'true' }) }
      @{ name = 'helper'; env = @(@{ name = 'ENABLE_CUSTOM_TESTS'; value = 'false' }) }
    )
    { Assert-MaesterRuntimeCompatibility -LockPath $lock300Path -Stage 'Setup' -TargetJob $acrossContainers0 } |
      Should -Throw "*compatibility.v3.incompatibleConfiguration*ENABLE_CUSTOM_TESTS*caj-maester-test-abc123*primary*"

    $acrossContainers1 = New-TargetJobFixture -Containers @(
      @{ name = 'primary'; env = @(@{ name = 'ENABLE_APPROVED_DRIFT'; value = 'false' }) }
      @{ name = 'helper'; env = @(@{ name = 'ENABLE_APPROVED_DRIFT'; value = 'true' }) }
    )
    { Assert-MaesterRuntimeCompatibility -LockPath $lock300Path -Stage 'Setup' -TargetJob $acrossContainers1 } |
      Should -Throw "*compatibility.v3.incompatibleConfiguration*ENABLE_APPROVED_DRIFT*caj-maester-test-abc123*helper*"

    # Every feature-bearing secretRef must block 3.0.0 without logging the secretRef value
    foreach ($featureEnv in @('MAIL_RECIPIENT', 'INCLUDE_MAIL_SEND', 'ENABLE_CUSTOM_TESTS', 'ENABLE_APPROVED_DRIFT')) {
      $secretName = "do-not-log-$($featureEnv.ToLowerInvariant())-ref"
      $secretJob = New-TargetJobFixture -Containers @(
        @{ name = 'maester'; env = @(@{ name = 'STORAGE_ACCOUNT_NAME'; value = 'stclean' }) }
        @{ name = 'worker-2'; env = @(@{ name = $featureEnv; secretRef = $secretName }) }
      )
      $err = $null
      try { Assert-MaesterRuntimeCompatibility -LockPath $lock300Path -Stage 'PreProvision' -TargetJob $secretJob }
      catch { $err = $_.Exception.Message }
      $err | Should -Not -BeNullOrEmpty
      $err | Should -Match 'compatibility\.v3\.incompatibleConfiguration'
      $err | Should -Match ([regex]::Escape($featureEnv))
      $err | Should -Match 'caj-maester-test-abc123'
      $err | Should -Match 'worker-2'
      $err | Should -Not -Match ([regex]::Escape($secretName))
    }

    # Both switches in command and args: bare, explicit :$true, explicit :$false, indeterminate, and cumulative conflict
    foreach ($sw in @(
        @{ Switch = 'EnableCustomTests'; Feature = 'ENABLE_CUSTOM_TESTS' }
        @{ Switch = 'EnableApprovedDrift'; Feature = 'ENABLE_APPROVED_DRIFT' }
      )) {
      # Bare in command and args (case-insensitive)
      $cmdBare = New-TargetJobFixture -Containers @(@{ name = 'c1'; command = @('/bin/sh', '-c', "pwsh -$($sw.Switch.ToLowerInvariant())") })
      { Assert-MaesterRuntimeCompatibility -LockPath $lock300Path -Stage 'PreProvision' -TargetJob $cmdBare } |
        Should -Throw "*compatibility.v3.incompatibleConfiguration*$($sw.Feature)*caj-maester-test-abc123*c1*"

      $argsBare = New-TargetJobFixture -Containers @(@{ name = 'c2'; args = @("-$($sw.Switch)") })
      { Assert-MaesterRuntimeCompatibility -LockPath $lock300Path -Stage 'PreProvision' -TargetJob $argsBare } |
        Should -Throw "*compatibility.v3.incompatibleConfiguration*$($sw.Feature)*caj-maester-test-abc123*c2*"

      # Explicit :$true in command and args
      $cmdTrue = New-TargetJobFixture -Containers @(@{ name = 'c1'; command = @("-$($sw.Switch):`$TRUE") })
      { Assert-MaesterRuntimeCompatibility -LockPath $lock300Path -Stage 'PreProvision' -TargetJob $cmdTrue } |
        Should -Throw "*compatibility.v3.incompatibleConfiguration*$($sw.Feature)*c1*"

      $argsTrue = New-TargetJobFixture -Containers @(@{ name = 'c2'; args = @("-$($sw.Switch):`$true") })
      { Assert-MaesterRuntimeCompatibility -LockPath $lock300Path -Stage 'PreProvision' -TargetJob $argsTrue } |
        Should -Throw "*compatibility.v3.incompatibleConfiguration*$($sw.Feature)*c2*"

      # Explicit :$false in command and args -> compatible
      $bothFalse = New-TargetJobFixture -Containers @(@{ name = 'c1'; command = @("-$($sw.Switch):`$false"); args = @("-$($sw.Switch.ToLowerInvariant()):`$FALSE") })
      { Assert-MaesterRuntimeCompatibility -LockPath $lock300Path -Stage 'PreProvision' -TargetJob $bothFalse } | Should -Not -Throw

      # Indeterminate expression -> blocks without evaluation
      $indet = New-TargetJobFixture -Containers @(@{ name = 'c3'; args = @("-$($sw.Switch):`$env:FEATURE_FLAG") })
      { Assert-MaesterRuntimeCompatibility -LockPath $lock300Path -Stage 'PreProvision' -TargetJob $indet } |
        Should -Throw "*compatibility.v3.incompatibleConfiguration*$($sw.Feature)*c3*indeterminate*"

      # Cumulative: :$true followed by :$false still blocks
      $conflictSw = New-TargetJobFixture -Containers @(@{ name = 'c4'; command = @("-$($sw.Switch):`$true -$($sw.Switch):`$false") })
      { Assert-MaesterRuntimeCompatibility -LockPath $lock300Path -Stage 'PreProvision' -TargetJob $conflictSw } |
        Should -Throw "*compatibility.v3.incompatibleConfiguration*$($sw.Feature)*c4*"
    }

    # PowerShell unambiguous binding prefixes and single/double dash characters (-, --, U+2013, U+2014, U+2015)
    $dashPrefixes = @('-', '--', [char]0x2013, [char]0x2014, [char]0x2015, "$([char]0x2013)$([char]0x2013)", "-$([char]0x2013)")
    foreach ($prefixCase in @(
        @{ Prefix = 'EnableCustomTests'; Feature = 'ENABLE_CUSTOM_TESTS' }
        @{ Prefix = 'EnableCustom'; Feature = 'ENABLE_CUSTOM_TESTS' }
        @{ Prefix = 'EnableC'; Feature = 'ENABLE_CUSTOM_TESTS' }
        @{ Prefix = 'EnableApprovedDrift'; Feature = 'ENABLE_APPROVED_DRIFT' }
        @{ Prefix = 'EnableApproved'; Feature = 'ENABLE_APPROVED_DRIFT' }
        @{ Prefix = 'EnableA'; Feature = 'ENABLE_APPROVED_DRIFT' }
      )) {
      foreach ($dash in $dashPrefixes) {
        $prefixBare = New-TargetJobFixture -Containers @(@{ name = 'c-prefix'; args = @("$dash$($prefixCase.Prefix)") })
        { Assert-MaesterRuntimeCompatibility -LockPath $lock300Path -Stage 'Build' -TargetJob $prefixBare } |
          Should -Throw "*compatibility.v3.incompatibleConfiguration*$($prefixCase.Feature)*c-prefix*"

        $prefixTrue = New-TargetJobFixture -Containers @(@{ name = 'c-true'; args = @("$dash$($prefixCase.Prefix):`$true") })
        { Assert-MaesterRuntimeCompatibility -LockPath $lock300Path -Stage 'Build' -TargetJob $prefixTrue } |
          Should -Throw "*compatibility.v3.incompatibleConfiguration*$($prefixCase.Feature)*c-true*"

        $secretArgValue = 'do-not-leak-arg-val-99'
        $prefixIndet = New-TargetJobFixture -Containers @(@{ name = 'c-indet'; args = @("$dash$($prefixCase.Prefix):$secretArgValue") })
        $indetErr = $null
        try { Assert-MaesterRuntimeCompatibility -LockPath $lock300Path -Stage 'Setup' -TargetJob $prefixIndet }
        catch { $indetErr = $_.Exception.Message }
        $indetErr | Should -Not -BeNullOrEmpty
        $indetErr | Should -Match 'compatibility\.v3\.incompatibleConfiguration'
        $indetErr | Should -Match ([regex]::Escape($prefixCase.Feature))
        $indetErr | Should -Match 'indeterminate expression'
        $indetErr | Should -Not -Match ([regex]::Escape($secretArgValue))

        $prefixFalse = New-TargetJobFixture -Containers @(@{ name = 'c-false'; args = @("$dash$($prefixCase.Prefix):`$false") })
        { Assert-MaesterRuntimeCompatibility -LockPath $lock300Path -Stage 'PreProvision' -TargetJob $prefixFalse } | Should -Not -Throw
      }
    }

    # Verify actual pwsh -File double-dash binding for both feature switches on the real runner
    $pwshBin = (Get-Process -Id $PID).Path
    $runnerProbeDir = Join-Path $TestDrive 'runner-doubledash-probe'
    New-Item -ItemType Directory -Path $runnerProbeDir -Force | Out-Null
    Copy-Item -LiteralPath (Join-Path $repo 'scripts/Invoke-MaesterContainerJob.ps1') -Destination (Join-Path $runnerProbeDir 'Invoke-MaesterContainerJob.ps1') -Force
    Copy-Item -LiteralPath (Join-Path $repo 'runtime-packages.lock.json') -Destination (Join-Path $runnerProbeDir 'runtime-packages.lock.json') -Force
    $probeRunner = Join-Path $runnerProbeDir 'Invoke-MaesterContainerJob.ps1'

    foreach ($probeCase in @(
        @{ Arg = '--EnableC'; ExpectedError = 'custom\.invalidRunnerOptions' }
        @{ Arg = '--EnableCustomTests'; ExpectedError = 'custom\.invalidRunnerOptions' }
        @{ Arg = '--EnableA'; ExpectedError = 'assessment\.v3\.incompatibleOptions' }
        @{ Arg = '--EnableApprovedDrift'; ExpectedError = 'assessment\.v3\.incompatibleOptions' }
      )) {
      $probeOut = (& $pwshBin -NoProfile -File $probeRunner -ValidateRuntimeOnly $probeCase.Arg 2>&1 | Out-String)
      $LASTEXITCODE | Should -Not -Be 0
      $probeOut | Should -Match $probeCase.ExpectedError
    }

    # Unrelated switch starting with -Enable does not false-positive
    $unrelatedEnable = New-TargetJobFixture -Containers @(@{ name = 'c-v3'; args = @('-EnableMaester300Evidence', "$([char]0x2013)EnableMaester300Evidence") })
    { Assert-MaesterRuntimeCompatibility -LockPath $lock300Path -Stage 'Build' -TargetJob $unrelatedEnable } | Should -Not -Throw

    # Missing or malformed target container list is incomplete inventory on 3.0.0
    $missingContainers = [pscustomobject]@{ Id = 'job-missing'; Name = 'job-missing'; HasContainers = $false; Containers = $null }
    { Assert-MaesterRuntimeCompatibility -LockPath $lock300Path -Stage 'Setup' -TargetJob $missingContainers } |
      Should -Throw '*compatibility.v3.incompleteInventory*job-missing*'

    $malformedContainers = [pscustomobject]@{ Id = 'job-bad'; Name = 'job-bad'; HasContainers = $true; Containers = 'not-a-list' }
    { Assert-MaesterRuntimeCompatibility -LockPath $lock300Path -Stage 'Setup' -TargetJob $malformedContainers } |
      Should -Throw '*compatibility.v3.incompleteInventory*job-bad*'

    $emptyContainers = [pscustomobject]@{ Id = 'job-empty'; Name = 'job-empty'; HasContainers = $true; Containers = @() }
    { Assert-MaesterRuntimeCompatibility -LockPath $lock300Path -Stage 'Setup' -TargetJob $emptyContainers } |
      Should -Throw '*compatibility.v3.incompleteInventory*job-empty*'

    # 2.3.0 retention control permits all of these features
    { Assert-MaesterRuntimeCompatibility -LockPath $lock230Path -Stage 'Setup' -TargetJob $acrossContainers1 } | Should -Not -Throw
  }

  It 'binds preprovision inventory to the exact wizard resource group, target job, and post-wizard state without premature side effects' {
    $sub = '11111111-1111-4111-8111-111111111111'
    $tenant = '22222222-2222-4222-8222-222222222222'
    $envName = 'PreProv-Test'
    $principal = '33333333-3333-4333-8333-333333333333'
    $otherPrincipal = '44444444-4444-4444-8444-444444444444'

    $savedEnv = @{}
    $envNames = @('AZURE_ENV_NAME','AZURE_SUBSCRIPTION_ID','AZURE_TENANT_ID','AZURE_RESOURCE_GROUP','AZURE_LOCATION','MAIL_RECIPIENT','INCLUDE_MAIL_SEND','ENABLE_CUSTOM_TESTS','ENABLE_APPROVED_DRIFT')
    foreach ($n in $envNames) { $savedEnv[$n] = [Environment]::GetEnvironmentVariable($n); Remove-Item "Env:$n" -ErrorAction SilentlyContinue }
    $savedAz = (Get-Command az -CommandType Function -ErrorAction SilentlyContinue).ScriptBlock
    $savedAzd = (Get-Command azd -CommandType Function -ErrorAction SilentlyContinue).ScriptBlock

    function New-RealisticJobDoc {
      param(
        [string]$GroupId,
        [string]$Name,
        [string]$PrincipalId,
        [hashtable]$Tags,
        [string]$IdentityType = 'SystemAssigned',
        [object]$Containers = @(@{ name = 'maester'; env = @(@{ name = 'STORAGE_ACCOUNT_NAME'; value = 'cleanstorage' }); command = @('/bin/sh', '/opt/maester/Start-MaesterContainerJob.sh', 'acr'); args = @() }),
        [switch]$OmitContainers
      )
      $template = @{ volumes = @() }
      if (-not $OmitContainers) { $template['containers'] = $Containers }
      $doc = @{
        id         = "$GroupId/providers/Microsoft.App/jobs/$Name"
        name       = $Name
        type       = 'Microsoft.App/jobs'
        identity   = @{ type = $IdentityType; principalId = $PrincipalId }
        properties = @{ template = $template }
      }
      if ($null -ne $Tags) { $doc['tags'] = $Tags }
      return $doc
    }

    $global:PreProvHookState = @{}

    function Reset-PreProvHarness {
      param(
        [string]$Location = 'East US 2',
        [string]$ProcessGroup = $null,
        [hashtable]$DefaultAzdValues = $null,
        [hashtable]$NamedAzdValues = $null,
        [hashtable]$Groups = @{},
        [int]$GroupStatusOverride = 0,
        [int]$ResourcesStatusOverride = 0,
        [string]$ResourcesNextLink = $null,
        [scriptblock]$WizardAction = $null
      )
      foreach ($n in $envNames) { Remove-Item "Env:$n" -ErrorAction SilentlyContinue }
      $env:AZURE_ENV_NAME = $envName
      $env:AZURE_SUBSCRIPTION_ID = $sub
      $env:AZURE_TENANT_ID = $tenant
      if ($null -ne $Location) { $env:AZURE_LOCATION = $Location }
      if ($null -ne $ProcessGroup) { $env:AZURE_RESOURCE_GROUP = $ProcessGroup }

      $baseValues = @{ AZURE_ENV_NAME = $envName; AZURE_SUBSCRIPTION_ID = $sub; AZURE_TENANT_ID = $tenant }
      $defVals = if ($null -ne $DefaultAzdValues) { $DefaultAzdValues.Clone() } else { $baseValues.Clone() }
      $namVals = if ($null -ne $NamedAzdValues) { $NamedAzdValues.Clone() } else { $baseValues.Clone() }

      $global:PreProvHookState = @{
        Sub                     = $sub
        Tenant                  = $tenant
        EnvName                 = $envName
        DefaultAzdValues        = $defVals
        NamedAzdValues          = $namVals
        Groups                  = $Groups
        GroupStatusOverride     = $GroupStatusOverride
        ResourcesStatusOverride = $ResourcesStatusOverride
        ResourcesNextLink       = $ResourcesNextLink
        WizardAction            = $WizardAction
        Events                  = [Collections.Generic.List[string]]::new()
        Gets                    = [Collections.Generic.List[string]]::new()
        WizardCalls             = 0
        OwnershipCalls          = 0
        OwnershipGroups         = [Collections.Generic.List[string]]::new()
        MetadataCalls           = 0
        ArmWrites               = 0
      }
    }

    try {
      function global:az {
        $a = @($args); $s = $global:PreProvHookState; $global:LASTEXITCODE = 0
        if ($a[0] -eq 'rest' -and ($a -join ' ') -like "*https://management.azure.com/subscriptions/$($s.Sub)?api-version=2022-12-01*") {
          return (@{ id = "/subscriptions/$($s.Sub)"; subscriptionId = $s.Sub; tenantId = $s.Tenant; displayName = 'PreProvTest'; state = 'Enabled' } | ConvertTo-Json -Compress)
        }
        if ($a[0] -eq 'account' -and $a[1] -eq 'get-access-token') { return 'offline-arm-token' }
        throw "Unexpected offline az call: $($a -join ' ')"
      }
      function global:azd {
        $a = @($args); $s = $global:PreProvHookState; $global:LASTEXITCODE = 0
        if ($a[0] -eq 'env' -and $a[1] -eq 'get-values') {
          if ($a -contains '-e') {
            $idx = [array]::IndexOf($a, '-e')
            $reqEnv = $a[$idx + 1]
            $s.Events.Add("AZD_NAMED:$reqEnv")
            return ($s.NamedAzdValues | ConvertTo-Json -Compress)
          }
          $s.Events.Add('AZD_DEFAULT')
          return ($s.DefaultAzdValues | ConvertTo-Json -Compress)
        }
        throw "Unexpected offline azd call: $($a -join ' ')"
      }

      Import-Module (Join-Path $repo 'scripts/vendor/Azd.MaesterHooks/Maester-PreProvision.psm1') -Force
      Import-Module (Join-Path $repo 'scripts/vendor/Azd.MaesterHooks/Maester-InfrastructureOwnership.psm1') -Force
      Import-Module (Join-Path $repo 'scripts/Maester-ResourceGroupMetadata.psm1') -Force
      Import-Module (Join-Path $repo 'scripts/Maester-KeylessMigration.psm1') -Force

      Mock Import-Module {} -ParameterFilter {
        $Name -like '*Maester-PreProvision.psm1' -or
        $Name -like '*Maester-KeylessMigration.psm1' -or
        $Name -like '*Maester-InfrastructureOwnership.psm1' -or
        $Name -like '*Maester-ResourceGroupMetadata.psm1' -or
        $Name -like '*Maester-RuntimeCompatibility.psm1'
      }

      Mock Invoke-MaesterPreProvision {
        param($SolutionName, $SubscriptionId, $TenantId, $Location)
        $s = $global:PreProvHookState
        $s.WizardCalls++
        $s.Events.Add('WIZARD')
        if ($null -ne $s.WizardAction) {
          & $s.WizardAction $s $Location
        }
        else {
          # Default wizard behavior mirrors Maester-UpWizard.psm1
          $effLoc = if (-not [string]::IsNullOrWhiteSpace($Location)) { $Location } elseif (-not [string]::IsNullOrWhiteSpace($env:AZURE_LOCATION)) { $env:AZURE_LOCATION } else { 'eastus2' }
          $normLoc = ($effLoc -replace '\s+', '').ToLower()
          $persisted = if ($s.NamedAzdValues.ContainsKey('AZURE_RESOURCE_GROUP') -and -not [string]::IsNullOrWhiteSpace([string]$s.NamedAzdValues['AZURE_RESOURCE_GROUP'])) {
            [string]$s.NamedAzdValues['AZURE_RESOURCE_GROUP']
          }
          else {
            "rg-$($s.EnvName.ToLower())-$normLoc"
          }
          $s.NamedAzdValues['AZURE_RESOURCE_GROUP'] = $persisted
          $s.DefaultAzdValues['AZURE_RESOURCE_GROUP'] = $persisted
        }
      }
      Mock Initialize-MaesterInfrastructureOwnership {
        param($ProjectRoot, $EnvironmentName, $SolutionName, $TenantId, $SubscriptionId, $ResourceGroupName)
        $s = $global:PreProvHookState
        $s.OwnershipCalls++
        $ResourceGroupName | Should -Not -BeNullOrEmpty
        $s.OwnershipGroups.Add($ResourceGroupName)
        $s.Events.Add("OWNERSHIP:$ResourceGroupName")
        [pscustomobject]@{ ResourceGroupId = "/subscriptions/$($s.Sub)/resourceGroups/$ResourceGroupName"; Owned = $true }
      }
      Mock Set-MaesterResourceGroupMetadata {
        $s = $global:PreProvHookState
        $s.MetadataCalls++
        $s.Events.Add("METADATA:$ResourceGroupId")
      }
      Mock Get-AzCliAccessToken -ModuleName Maester-KeylessMigration { 'offline-arm-token' }
      Mock Invoke-WebRequest -ModuleName Maester-KeylessMigration {
        $s = $global:PreProvHookState
        if ($Method -ne 'GET') { $s.ArmWrites++; $s.Events.Add("ARM_WRITE:$Method $Uri"); throw "Unexpected ARM write: $Method $Uri" }
        $s.Gets.Add($Uri)
        $s.Events.Add("GET:$Uri")

        if ($Uri -match '^https://management\.azure\.com(/subscriptions/[^/]+/resourceGroups/([^/?]+))\?api-version=2021-04-01$') {
          $gId = $Matches[1]; $gName = $Matches[2]
          if ($s.GroupStatusOverride -gt 0) { return [pscustomobject]@{ StatusCode = $s.GroupStatusOverride; Content = '{}' } }
          if (-not $s.Groups.ContainsKey($gName)) { return [pscustomobject]@{ StatusCode = 404; Content = '{}' } }
          return [pscustomobject]@{ StatusCode = 200; Content = (@{ id = $gId } | ConvertTo-Json -Compress) }
        }
        if ($Uri -match '^https://management\.azure\.com(/subscriptions/[^/]+/resourceGroups/([^/?]+))/resources\?api-version=2021-04-01$') {
          $gName = $Matches[2]
          if ($s.ResourcesStatusOverride -gt 0) { return [pscustomobject]@{ StatusCode = $s.ResourcesStatusOverride; Content = '{}' } }
          $jobs = @($s.Groups[$gName])
          $resList = @($jobs | ForEach-Object { @{ id = $_['id']; type = 'Microsoft.App/jobs' } })
          $payload = @{ value = $resList }
          if ($s.ResourcesNextLink) { $payload['nextLink'] = $s.ResourcesNextLink }
          return [pscustomobject]@{ StatusCode = 200; Content = ($payload | ConvertTo-Json -Depth 10 -Compress) }
        }
        if ($Uri -match '^https://management\.azure\.com(/subscriptions/[^/]+/resourceGroups/([^/?]+)/providers/Microsoft\.App/jobs/([^/?]+))\?api-version=2024-03-01$') {
          $fullId = $Matches[1]; $gName = $Matches[2]
          $matchJob = @($s.Groups[$gName] | Where-Object { $_['id'] -ieq $fullId }) | Select-Object -First 1
          if ($null -eq $matchJob) { return [pscustomobject]@{ StatusCode = 404; Content = '{}' } }
          return [pscustomobject]@{ StatusCode = 200; Content = ($matchJob | ConvertTo-Json -Depth 15 -Compress) }
        }
        throw "Unexpected migration GET: $Uri"
      }

      $matchingTags = @{ workload = 'maester'; solution = 'container-app-job'; environment = $envName.ToLower(); managedBy = 'azd' }
      $unrelatedTags = @{ workload = 'billing'; solution = 'other-app'; environment = 'shared'; managedBy = 'terraform' }
      $derivedRg = 'rg-preprov-test-eastus2'
      $derivedGroupId = "/subscriptions/$sub/resourceGroups/$derivedRg"

      # 1. Fresh selection with normalized location ('East US 2') -> exact group 404 -> wizard -> ownership once for same group
      Reset-PreProvHarness -Location 'East US 2'
      { & (Join-Path $repo 'scripts/Run-AzdPreProvision.ps1') -SubscriptionId $sub -TenantId $tenant } | Should -Not -Throw
      $global:PreProvHookState.Gets | Should -Be @("https://management.azure.com${derivedGroupId}?api-version=2021-04-01")
      $global:PreProvHookState.WizardCalls | Should -Be 1
      $global:PreProvHookState.OwnershipCalls | Should -Be 1
      $global:PreProvHookState.OwnershipGroups | Should -Be @($derivedRg)
      $global:PreProvHookState.MetadataCalls | Should -Be 1
      $global:PreProvHookState.ArmWrites | Should -Be 0
      $getIdx = $global:PreProvHookState.Events.IndexOf("GET:https://management.azure.com${derivedGroupId}?api-version=2021-04-01")
      $wizIdx = $global:PreProvHookState.Events.IndexOf('WIZARD')
      $ownIdx = $global:PreProvHookState.Events.IndexOf("OWNERSHIP:$derivedRg")
      $getIdx | Should -BeGreaterThan -1
      $getIdx | Should -BeLessThan $wizIdx
      $wizIdx | Should -BeLessThan $ownIdx

      # 2. Fresh selection with location absent -> eastus2 fallback -> exact group URI
      Reset-PreProvHarness -Location $null
      { & (Join-Path $repo 'scripts/Run-AzdPreProvision.ps1') -SubscriptionId $sub -TenantId $tenant } | Should -Not -Throw
      $global:PreProvHookState.Gets | Should -Be @("https://management.azure.com${derivedGroupId}?api-version=2021-04-01")
      $global:PreProvHookState.OwnershipGroups | Should -Be @($derivedRg)

      # 3. Fresh environment (unset RG in azd & process) with an INCOMPATIBLE existing job at the wizard-derived group -> blocks BEFORE wizard
      $incompatFreshJob = New-RealisticJobDoc -GroupId $derivedGroupId -Name 'caj-maester-preprov-111111' -PrincipalId $principal -Tags $matchingTags -Containers @(
        @{ name = 'maester'; env = @(@{ name = 'MAIL_RECIPIENT'; value = 'ops@example.com' }); command = @('/bin/sh', '/opt/maester/Start-MaesterContainerJob.sh', 'acr'); args = @() }
      )
      Reset-PreProvHarness -Location 'East US 2' -Groups @{ $derivedRg = @($incompatFreshJob) }
      { & (Join-Path $repo 'scripts/Run-AzdPreProvision.ps1') -SubscriptionId $sub -TenantId $tenant } |
        Should -Throw '*compatibility.v3.incompatibleConfiguration*MAIL_RECIPIENT*caj-maester-preprov-111111*maester*'
      $global:PreProvHookState.Gets[0] | Should -BeExactly "https://management.azure.com${derivedGroupId}?api-version=2021-04-01"
      $global:PreProvHookState.WizardCalls | Should -Be 0
      $global:PreProvHookState.OwnershipCalls | Should -Be 0
      $global:PreProvHookState.MetadataCalls | Should -Be 0
      $global:PreProvHookState.ArmWrites | Should -Be 0

      # 4. Persisted custom group with NO process AZURE_RESOURCE_GROUP -> asserts exact custom group URI
      $customRg = 'rg-custom-persisted'
      $customGroupId = "/subscriptions/$sub/resourceGroups/$customRg"
      $customVals = @{ AZURE_ENV_NAME = $envName; AZURE_SUBSCRIPTION_ID = $sub; AZURE_TENANT_ID = $tenant; AZURE_RESOURCE_GROUP = $customRg }
      Reset-PreProvHarness -Location 'West US 3' -ProcessGroup $null -DefaultAzdValues $customVals -NamedAzdValues $customVals
      { & (Join-Path $repo 'scripts/Run-AzdPreProvision.ps1') -SubscriptionId $sub -TenantId $tenant } | Should -Not -Throw
      $global:PreProvHookState.Gets | Should -Be @("https://management.azure.com${customGroupId}?api-version=2021-04-01")
      $global:PreProvHookState.OwnershipGroups | Should -Be @($customRg)

      # 5. Conflicting process AZURE_RESOURCE_GROUP (against persisted group AND against wizard-derived default) -> stops BEFORE any GET or wizard
      Reset-PreProvHarness -Location 'East US 2' -ProcessGroup 'rg-wrong-process' -DefaultAzdValues $customVals -NamedAzdValues $customVals
      { & (Join-Path $repo 'scripts/Run-AzdPreProvision.ps1') -SubscriptionId $sub -TenantId $tenant } | Should -Throw '*conflicts*'
      $global:PreProvHookState.Gets.Count | Should -Be 0
      $global:PreProvHookState.WizardCalls | Should -Be 0

      Reset-PreProvHarness -Location 'East US 2' -ProcessGroup 'rg-preprov-test'
      { & (Join-Path $repo 'scripts/Run-AzdPreProvision.ps1') -SubscriptionId $sub -TenantId $tenant } | Should -Throw '*conflicts*'
      $global:PreProvHookState.Gets.Count | Should -Be 0
      $global:PreProvHookState.WizardCalls | Should -Be 0

      # 6. Conflicting default vs named azd context (including case-only azd env name mismatch) -> stops BEFORE any GET or wizard
      $badDefaultVals = @{ AZURE_ENV_NAME = $envName; AZURE_SUBSCRIPTION_ID = $sub; AZURE_TENANT_ID = $tenant; AZURE_RESOURCE_GROUP = 'rg-default-other' }
      Reset-PreProvHarness -Location 'East US 2' -DefaultAzdValues $badDefaultVals -NamedAzdValues $customVals
      { & (Join-Path $repo 'scripts/Run-AzdPreProvision.ps1') -SubscriptionId $sub -TenantId $tenant } | Should -Throw '*disagree*'
      $global:PreProvHookState.Gets.Count | Should -Be 0
      $global:PreProvHookState.WizardCalls | Should -Be 0

      $caseMismatchDefault = @{ AZURE_ENV_NAME = $envName.ToLowerInvariant(); AZURE_SUBSCRIPTION_ID = $sub; AZURE_TENANT_ID = $tenant; AZURE_RESOURCE_GROUP = $customRg }
      Reset-PreProvHarness -Location 'East US 2' -DefaultAzdValues $caseMismatchDefault -NamedAzdValues $customVals
      { & (Join-Path $repo 'scripts/Run-AzdPreProvision.ps1') -SubscriptionId $sub -TenantId $tenant } | Should -Throw '*default azd environment differs*'
      $global:PreProvHookState.Gets.Count | Should -Be 0
      $global:PreProvHookState.WizardCalls | Should -Be 0

      # Case-insensitive Azure resource group / resource ID casing still succeeds when azd env name matches exactly
      $upperRg = 'RG-CUSTOM-PERSISTED'
      $upperRgVals = @{ AZURE_ENV_NAME = $envName; AZURE_SUBSCRIPTION_ID = $sub.ToUpperInvariant(); AZURE_TENANT_ID = $tenant.ToUpperInvariant(); AZURE_RESOURCE_GROUP = $upperRg }
      Reset-PreProvHarness -Location 'East US 2' -ProcessGroup $customRg -DefaultAzdValues $upperRgVals -NamedAzdValues $upperRgVals
      { & (Join-Path $repo 'scripts/Run-AzdPreProvision.ps1') -SubscriptionId $sub -TenantId $tenant } | Should -Not -Throw
      $global:PreProvHookState.WizardCalls | Should -Be 1
      $global:PreProvHookState.OwnershipCalls | Should -Be 1

      # 7. Denied inventory (403) and incomplete inventory (paginated nextLink / missing containers) -> fail BEFORE wizard
      Reset-PreProvHarness -Location 'East US 2' -GroupStatusOverride 403
      { & (Join-Path $repo 'scripts/Run-AzdPreProvision.ps1') -SubscriptionId $sub -TenantId $tenant } | Should -Throw '*incomplete*'
      $global:PreProvHookState.WizardCalls | Should -Be 0

      Reset-PreProvHarness -Location 'East US 2' -Groups @{ $derivedRg = @() } -ResourcesNextLink 'https://management.azure.com/next'
      { & (Join-Path $repo 'scripts/Run-AzdPreProvision.ps1') -SubscriptionId $sub -TenantId $tenant } | Should -Throw '*paginated*'
      $global:PreProvHookState.WizardCalls | Should -Be 0

      $missingContainersJob = New-RealisticJobDoc -GroupId $derivedGroupId -Name 'caj-maester-preprov-222222' -PrincipalId $principal -Tags $matchingTags -OmitContainers
      Reset-PreProvHarness -Location 'East US 2' -Groups @{ $derivedRg = @($missingContainersJob) }
      { & (Join-Path $repo 'scripts/Run-AzdPreProvision.ps1') -SubscriptionId $sub -TenantId $tenant } | Should -Throw '*compatibility.v3.incompleteInventory*'
      $global:PreProvHookState.WizardCalls | Should -Be 0

      # 8. Stale deployment outputs (job missing, principal mismatch, or Guid.Empty) -> fail BEFORE wizard
      $staleVals = @{ AZURE_ENV_NAME = $envName; AZURE_SUBSCRIPTION_ID = $sub; AZURE_TENANT_ID = $tenant; AZURE_RESOURCE_GROUP = $customRg; containerAppJobName = 'caj-maester-stale'; containerAppJobPrincipalId = $principal }
      Reset-PreProvHarness -Location 'East US 2' -DefaultAzdValues $staleVals -NamedAzdValues $staleVals -Groups @{ $customRg = @() }
      { & (Join-Path $repo 'scripts/Run-AzdPreProvision.ps1') -SubscriptionId $sub -TenantId $tenant } | Should -Throw '*Stale deployment output*'
      $global:PreProvHookState.WizardCalls | Should -Be 0

      $emptyGuid = [guid]::Empty.ToString()
      $emptyGuidJob = New-RealisticJobDoc -GroupId $customGroupId -Name 'caj-maester-emptyguid' -PrincipalId $emptyGuid -Tags $matchingTags
      $emptyGuidVals = @{ AZURE_ENV_NAME = $envName; AZURE_SUBSCRIPTION_ID = $sub; AZURE_TENANT_ID = $tenant; AZURE_RESOURCE_GROUP = $customRg; containerAppJobName = 'caj-maester-emptyguid'; containerAppJobPrincipalId = $emptyGuid }
      Reset-PreProvHarness -Location 'East US 2' -DefaultAzdValues $emptyGuidVals -NamedAzdValues $emptyGuidVals -Groups @{ $customRg = @($emptyGuidJob) }
      { & (Join-Path $repo 'scripts/Run-AzdPreProvision.ps1') -SubscriptionId $sub -TenantId $tenant } | Should -Throw '*Partial or invalid deployment outputs*'
      $global:PreProvHookState.WizardCalls | Should -Be 0

      # Tag-fallback selection also rejects Guid.Empty before wizard
      $emptyGuidFallbackJob = New-RealisticJobDoc -GroupId $derivedGroupId -Name 'caj-maester-emptyfallback' -PrincipalId $emptyGuid -Tags $matchingTags
      Reset-PreProvHarness -Location 'East US 2' -Groups @{ $derivedRg = @($emptyGuidFallbackJob) }
      { & (Join-Path $repo 'scripts/Run-AzdPreProvision.ps1') -SubscriptionId $sub -TenantId $tenant } | Should -Throw '*does not match its expected scope and system-assigned identity*'
      $global:PreProvHookState.WizardCalls | Should -Be 0

      # 9. Ambiguous candidates (two matching jobs, or lone untagged job with no outputs) -> fail BEFORE wizard
      $cand1 = New-RealisticJobDoc -GroupId $derivedGroupId -Name 'caj-maester-preprov-aaaaaa' -PrincipalId $principal -Tags $matchingTags
      $cand2 = New-RealisticJobDoc -GroupId $derivedGroupId -Name 'caj-maester-preprov-bbbbbb' -PrincipalId $otherPrincipal -Tags $matchingTags
      Reset-PreProvHarness -Location 'East US 2' -Groups @{ $derivedRg = @($cand1, $cand2) }
      { & (Join-Path $repo 'scripts/Run-AzdPreProvision.ps1') -SubscriptionId $sub -TenantId $tenant } | Should -Throw '*Ambiguous Container App Job*'
      $global:PreProvHookState.WizardCalls | Should -Be 0

      $loneUntagged = New-RealisticJobDoc -GroupId $derivedGroupId -Name 'caj-maester-preprov-cccccc' -PrincipalId $principal -Tags @{}
      Reset-PreProvHarness -Location 'East US 2' -Groups @{ $derivedRg = @($loneUntagged) }
      { & (Join-Path $repo 'scripts/Run-AzdPreProvision.ps1') -SubscriptionId $sub -TenantId $tenant } | Should -Throw '*Unclassified Container App Job*'
      $global:PreProvHookState.WizardCalls | Should -Be 0

      # 10. Clean selected job alongside an UNRELATED feature-bearing job -> succeeds!
      $unrelatedFeatureJob = New-RealisticJobDoc -GroupId $derivedGroupId -Name 'billing-mailer' -PrincipalId $otherPrincipal -Tags $unrelatedTags -Containers @(
        @{
          name    = 'mailer'
          env     = @(
            @{ name = 'MAIL_RECIPIENT'; value = 'billing@example.com' }
            @{ name = 'INCLUDE_MAIL_SEND'; secretRef = 'billing-secret' }
          )
          command = @('/bin/sh', '-c', 'pwsh -EnableCustomTests -EnableApprovedDrift')
          args    = @()
        }
      )
      Reset-PreProvHarness -Location 'East US 2' -Groups @{ $derivedRg = @($unrelatedFeatureJob, $cand1) }
      { & (Join-Path $repo 'scripts/Run-AzdPreProvision.ps1') -SubscriptionId $sub -TenantId $tenant } | Should -Not -Throw
      $global:PreProvHookState.WizardCalls | Should -Be 1
      $global:PreProvHookState.OwnershipCalls | Should -Be 1
      $global:PreProvHookState.MetadataCalls | Should -Be 1

      # 11. Wizard changes persisted group -> fails AFTER wizard, 0 ownership/metadata/ARM writes
      Reset-PreProvHarness -Location 'East US 2' -WizardAction {
        param($s, $loc)
        $s.NamedAzdValues['AZURE_RESOURCE_GROUP'] = 'rg-wizard-drifted'
        $s.DefaultAzdValues['AZURE_RESOURCE_GROUP'] = 'rg-wizard-drifted'
      }
      { & (Join-Path $repo 'scripts/Run-AzdPreProvision.ps1') -SubscriptionId $sub -TenantId $tenant } | Should -Throw '*verified*'
      $global:PreProvHookState.WizardCalls | Should -Be 1
      $global:PreProvHookState.OwnershipCalls | Should -Be 0
      $global:PreProvHookState.MetadataCalls | Should -Be 0
      $global:PreProvHookState.ArmWrites | Should -Be 0

      # 12. Wizard leaves persisted group MISSING -> fails AFTER wizard, 0 ownership/metadata/ARM writes
      Reset-PreProvHarness -Location 'East US 2' -WizardAction {
        param($s, $loc)
        $s.NamedAzdValues.Remove('AZURE_RESOURCE_GROUP')
        $s.DefaultAzdValues.Remove('AZURE_RESOURCE_GROUP')
      }
      { & (Join-Path $repo 'scripts/Run-AzdPreProvision.ps1') -SubscriptionId $sub -TenantId $tenant } | Should -Throw '*Post-wizard persisted AZURE_RESOURCE_GROUP*'
      $global:PreProvHookState.WizardCalls | Should -Be 1
      $global:PreProvHookState.OwnershipCalls | Should -Be 0
      $global:PreProvHookState.MetadataCalls | Should -Be 0
      $global:PreProvHookState.ArmWrites | Should -Be 0

      # 13. Wizard newly selects inline mail (MAIL_RECIPIENT and INCLUDE_MAIL_SEND=true) -> fails AFTER wizard, 0 ownership/metadata/ARM writes
      Reset-PreProvHarness -Location 'East US 2' -WizardAction {
        param($s, $loc)
        $s.NamedAzdValues['AZURE_RESOURCE_GROUP'] = $derivedRg
        $s.DefaultAzdValues['AZURE_RESOURCE_GROUP'] = $derivedRg
        $s.NamedAzdValues['MAIL_RECIPIENT'] = 'ops@example.com'
      }
      { & (Join-Path $repo 'scripts/Run-AzdPreProvision.ps1') -SubscriptionId $sub -TenantId $tenant } | Should -Throw '*compatibility.v3.incompatibleConfiguration*MAIL_RECIPIENT*'
      $global:PreProvHookState.WizardCalls | Should -Be 1
      $global:PreProvHookState.OwnershipCalls | Should -Be 0
      $global:PreProvHookState.MetadataCalls | Should -Be 0

      Reset-PreProvHarness -Location 'East US 2' -WizardAction {
        param($s, $loc)
        $s.NamedAzdValues['AZURE_RESOURCE_GROUP'] = $derivedRg
        $s.DefaultAzdValues['AZURE_RESOURCE_GROUP'] = $derivedRg
        $s.NamedAzdValues['INCLUDE_MAIL_SEND'] = 'true'
      }
      { & (Join-Path $repo 'scripts/Run-AzdPreProvision.ps1') -SubscriptionId $sub -TenantId $tenant } | Should -Throw '*compatibility.v3.incompatibleConfiguration*INCLUDE_MAIL_SEND*'
      $global:PreProvHookState.WizardCalls | Should -Be 1
      $global:PreProvHookState.OwnershipCalls | Should -Be 0
      $global:PreProvHookState.MetadataCalls | Should -Be 0
    }
    finally {
      foreach ($n in $envNames) {
        if ($null -eq $savedEnv[$n]) { Remove-Item "Env:$n" -ErrorAction SilentlyContinue }
        else { [Environment]::SetEnvironmentVariable($n, $savedEnv[$n]) }
      }
      Remove-Item function:az, function:azd -ErrorAction SilentlyContinue
      if ($savedAz) { Set-Item function:global:az $savedAz }
      if ($savedAzd) { Set-Item function:global:azd $savedAzd }
      foreach ($mod in 'Maester-PreProvision','Maester-UpWizard','Maester-InfrastructureOwnership','Maester-ResourceGroupMetadata','Maester-KeylessMigration','Maester-SetupHelpers','Maester-Helpers') {
        Remove-Module $mod -Force -ErrorAction SilentlyContinue
      }
      Remove-Variable PreProvHookState -Scope Global -ErrorAction SilentlyContinue
    }
  }

  It 'blocks direct Setup-PostDeploy.ps1 on a non-first-container blocker before Graph sign-in' {
    $sub = '11111111-1111-4111-8111-111111111111'
    $tenant = '22222222-2222-4222-8222-222222222222'
    $rg = 'rg-setup-direct'
    $envName = 'setup-direct'
    $jobName = 'caj-maester-setup-123456'
    $principal = '33333333-3333-4333-8333-333333333333'

    $savedEnv = @{}
    $envNames = @('AZURE_ENV_NAME','AZURE_SUBSCRIPTION_ID','AZURE_TENANT_ID','AZURE_RESOURCE_GROUP','MAIL_RECIPIENT','INCLUDE_MAIL_SEND','ENABLE_CUSTOM_TESTS','ENABLE_APPROVED_DRIFT','MAESTER_SETUP_CLIENT_ID','MAESTER_SETUP_ACCOUNT')
    foreach ($n in $envNames) { $savedEnv[$n] = [Environment]::GetEnvironmentVariable($n); Remove-Item "Env:$n" -ErrorAction SilentlyContinue }
    $savedAz = (Get-Command az -CommandType Function -ErrorAction SilentlyContinue).ScriptBlock
    $savedAzd = (Get-Command azd -CommandType Function -ErrorAction SilentlyContinue).ScriptBlock

    $global:SetupDirectState = @{
      Sub = $sub; Tenant = $tenant; Rg = $rg; Env = $envName; JobName = $jobName; Principal = $principal
      GraphSignInCalls = 0
      Values = @{
        AZURE_ENV_NAME             = $envName
        AZURE_SUBSCRIPTION_ID      = $sub
        AZURE_TENANT_ID            = $tenant
        AZURE_RESOURCE_GROUP       = $rg
        STORAGE_ACCOUNT_NAME       = 'stmaestersetup01'
        WEB_APP_ENABLED            = 'false'
        containerAppJobName        = $jobName
        containerAppJobPrincipalId = $principal
      }
    }

    try {
      $env:AZURE_ENV_NAME = $envName
      $env:MAESTER_SETUP_CLIENT_ID = '99999999-9999-4999-8999-999999999999'
      $env:MAESTER_SETUP_ACCOUNT = 'admin@example.com'

      function global:az {
        $a = @($args); $s = $global:SetupDirectState; $global:LASTEXITCODE = 0
        if ($a[0] -eq 'rest' -and ($a -join ' ') -like "*https://management.azure.com/subscriptions/$($s.Sub)?api-version=2022-12-01*") {
          return (@{ id = "/subscriptions/$($s.Sub)"; subscriptionId = $s.Sub; tenantId = $s.Tenant; displayName = 'SetupDirect'; state = 'Enabled' } | ConvertTo-Json -Compress)
        }
        if ($a[0] -eq 'account' -and $a[1] -eq 'get-access-token') { return 'offline-arm-token' }
        throw "Unexpected offline az call: $($a -join ' ')"
      }
      function global:azd {
        $a = @($args); $s = $global:SetupDirectState; $global:LASTEXITCODE = 0
        if ($a[0] -eq 'env' -and $a[1] -eq 'get-values') { return ($s.Values | ConvertTo-Json -Compress) }
        throw "Unexpected offline azd call: $($a -join ' ')"
      }

      Import-Module (Join-Path $repo 'scripts/vendor/Azd.MaesterHooks/Maester-SetupHelpers.psm1') -Force
      Import-Module (Join-Path $repo 'scripts/Maester-KeylessMigration.psm1') -Force

      Mock Import-Module {} -ParameterFilter {
        $Name -like '*Maester-SetupHelpers.psm1' -or
        $Name -like '*Maester-KeylessMigration.psm1' -or
        $Name -like '*Maester-RuntimeCompatibility.psm1' -or
        $Name -like '*Maester-ConsentPlan.psm1' -or
        $Name -like '*Maester-SetupConsent.psm1'
      }
      Mock Assert-MaesterKeylessProvisioning {}
      Mock Assert-GraphAccess { $global:SetupDirectState.GraphSignInCalls++ }
      Mock Invoke-RestMethod {
        $s = $global:SetupDirectState
        $id = ([uri]$Uri).AbsolutePath
        if ($id -like '*/storageAccounts/*') {
          return [pscustomobject]@{
            id = $id; name = 'stmaestersetup01'; type = 'Microsoft.Storage/storageAccounts'
            tags = @{ workload = 'maester'; solution = 'container-app-job'; environment = $s.Env; managedBy = 'azd' }
          }
        }
        if ($id -like '*/Microsoft.App/jobs/*') {
          return [pscustomobject]@{
            id = $id; name = $s.JobName; type = 'Microsoft.App/jobs'
            tags = @{ workload = 'maester'; solution = 'container-app-job'; environment = $s.Env; managedBy = 'azd' }
            identity = @{ type = 'SystemAssigned'; principalId = $s.Principal }
            properties = @{
              template = @{
                containers = @(
                  @{
                    name    = 'maester'
                    env     = @(@{ name = 'MAIL_RECIPIENT'; value = '' })
                    command = @('/bin/sh', '/opt/maester/Start-MaesterContainerJob.sh', 'acr')
                    args    = @()
                  }
                  @{
                    name    = 'sidecar-drift'
                    env     = @()
                    command = @('/bin/sh', '-c', 'pwsh -File /opt/maester/Invoke-MaesterContainerJob.ps1')
                    args    = @('-EnableApprovedDrift:$true')
                  }
                )
              }
            }
          }
        }
        throw "Unexpected ARM GET: $Uri"
      }

      { & (Join-Path $repo 'scripts/Setup-PostDeploy.ps1') `
          -EnvironmentName $envName -SubscriptionId $sub -TenantId $tenant `
          -ResourceGroupName $rg -PermissionProfile Minimal } |
        Should -Throw "*compatibility.v3.incompatibleConfiguration*ENABLE_APPROVED_DRIFT*$jobName*sidecar-drift*"
      $global:SetupDirectState.GraphSignInCalls | Should -Be 0
    }
    finally {
      foreach ($n in $envNames) {
        if ($null -eq $savedEnv[$n]) { Remove-Item "Env:$n" -ErrorAction SilentlyContinue }
        else { [Environment]::SetEnvironmentVariable($n, $savedEnv[$n]) }
      }
      Remove-Item function:az, function:azd -ErrorAction SilentlyContinue
      if ($savedAz) { Set-Item function:global:az $savedAz }
      if ($savedAzd) { Set-Item function:global:azd $savedAzd }
      Remove-Variable SetupDirectState -Scope Global -ErrorAction SilentlyContinue
    }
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
    $verified.Assessment.PesterEngineSha256 | Should -BeExactly ('d' * 64)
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

    $missingEngine = New-V3Receipt -ExpectedSource $source -ExpectedModules $modules
    $missingEngine.Assessment.Remove('PesterEngineSha256')
    { Assert-MaesterValidationReceipt -Json ($missingEngine | ConvertTo-Json -Depth 10) -ExecutionName 'exec-300-01' -ExpectedSource $source -ExpectedModules $modules -NotBefore ([datetimeoffset]::UtcNow.AddMinutes(-1)) -ExpectWebApp $false } | Should -Throw '*validation.receiptInvalidOrMismatched*'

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
    foreach ($n in $envNames) { $savedEnv[$n] = [Environment]::GetEnvironmentVariable($n); Remove-Item "Env:$n" -ErrorAction SilentlyContinue }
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
      $emittedReceipt = $captured.ReceiptJson | ConvertFrom-Json -AsHashtable -DateKind String
      $emittedReceipt.Runtime.PowerShell | Should -BeExactly $PSVersionTable.PSVersion.ToString()
      $expectedSource = Get-MaesterEvidenceSource -ScriptsRoot $staged -LockPath $lockPath
      $expectedModules = [ordered]@{
        'Az.Accounts'                    = $fixtureVersions['Az.Accounts']
        'Microsoft.Graph.Authentication' = $fixtureVersions['Microsoft.Graph.Authentication']
        'Pester'                         = $fixtureVersions['Pester']
        'Maester'                        = '2.3.0'
        'DnsClient-PS'                   = $fixtureVersions['DnsClient-PS']
      }
      $validationParams = @{
        ExecutionName   = 'rollback-exec-01'
        ExpectedSource  = $expectedSource
        ExpectedModules = $expectedModules
        NotBefore       = $startedAt
        ExpectWebApp    = $false
        ExpectMail      = $false
      }

      # Reproduce the exact host-version mismatch (e.g., hosted CI PowerShell 7.6.10):
      # Assert-MaesterValidationReceipt must reject any non-7.6.6 runtime without weakening receipt identity.
      $host7610Receipt = $captured.ReceiptJson | ConvertFrom-Json -AsHashtable -DateKind String
      $host7610Receipt.Runtime.PowerShell = '7.6.10'
      { Assert-MaesterValidationReceipt -Json ($host7610Receipt | ConvertTo-Json -Depth 20) @validationParams } | Should -Throw '*validation.receiptInvalidOrMismatched*'

      if ($PSVersionTable.PSVersion.ToString() -ceq '7.6.6') {
        # Under the pinned 7.6.6 engine (local 7.6.6 and container-runtime CI), the unmodified
        # rollback receipt emitted by the normal runner must pass directly.
        $validated = Assert-MaesterValidationReceipt -Json $captured.ReceiptJson @validationParams
      }
      else {
        # Under a non-7.6.6 test host (e.g., hosted CI 7.6.10), the unmodified host receipt must
        # fail closed, and only an explicit pinned-runtime fixture validates the 2.3.0 contract.
        { Assert-MaesterValidationReceipt -Json $captured.ReceiptJson @validationParams } | Should -Throw '*validation.receiptInvalidOrMismatched*'
        $pinnedFixture = $captured.ReceiptJson | ConvertFrom-Json -AsHashtable -DateKind String
        $pinnedFixture.Runtime.PowerShell = '7.6.6'
        $validated = Assert-MaesterValidationReceipt -Json ($pinnedFixture | ConvertTo-Json -Depth 20) @validationParams
      }
      $validated.Kind | Should -BeExactly 'MaesterContainerAssessment'
      $validated.Runtime.PowerShell | Should -BeExactly '7.6.6'
      $validated.Runtime.Modules.Maester | Should -BeExactly '2.3.0'
      $validated.Assessment.CoreCases['MT.1068'] | Should -BeExactly 'Passed'
      $validated.Assessment.CoreCases['MT.1069'] | Should -BeExactly 'Failed'
    }
    finally {
      foreach ($n in $envNames) {
        if ($null -eq $savedEnv[$n]) { Remove-Item "Env:$n" -ErrorAction SilentlyContinue }
        else { [Environment]::SetEnvironmentVariable($n, $savedEnv[$n]) }
      }
      foreach ($fn in $savedFunctions.Keys) {
        Remove-Item "function:global:$fn" -ErrorAction SilentlyContinue
        if ($savedFunctions[$fn]) { Set-Item "function:global:$fn" $savedFunctions[$fn] }
      }
    }
  }

  It 'matches vendored Maester-UpWizard resource group selection across normalized location, fallback, and persisted group' {
    . (Join-Path $repo 'scripts/Resolve-DeploymentTargets.ps1')
    Import-Module (Join-Path $repo 'scripts/vendor/Azd.MaesterHooks/Maester-UpWizard.psm1') -Force
    $sub = '11111111-1111-4111-8111-111111111111'
    $tenant = '22222222-2222-4222-8222-222222222222'
    $envName = 'MixedCase-Env'

    $savedEnv = @{}
    $envNames = @('AZURE_ENV_NAME','AZURE_SUBSCRIPTION_ID','AZURE_TENANT_ID','AZURE_RESOURCE_GROUP','AZURE_LOCATION','AZD_NON_INTERACTIVE')
    foreach ($n in $envNames) { $savedEnv[$n] = [Environment]::GetEnvironmentVariable($n); Remove-Item "Env:$n" -ErrorAction SilentlyContinue }
    $savedAzd = (Get-Command azd -CommandType Function -ErrorAction SilentlyContinue).ScriptBlock

    $global:WizardParityState = @{ Values = @{}; Persisted = @{} }
    try {
      function global:azd {
        $a = @($args); $global:LASTEXITCODE = 0
        if ($a[0] -eq 'env' -and $a[1] -eq 'get-values') {
          if ($a -contains '--output' -and $a -contains 'json') {
            return ($global:WizardParityState.Values | ConvertTo-Json -Compress)
          }
          return @($global:WizardParityState.Values.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" })
        }
        if ($a[0] -eq 'env' -and $a[1] -eq 'set') {
          $global:WizardParityState.Persisted[$a[2]] = $a[3]
          return
        }
        throw "Unexpected offline azd call: $($a -join ' ')"
      }

      $env:AZD_NON_INTERACTIVE = 'true'
      $env:AZURE_ENV_NAME = $envName
      $env:AZURE_SUBSCRIPTION_ID = $sub
      $env:AZURE_TENANT_ID = $tenant

      $cases = @(
        @{ Location = 'East US 2'; PersistedRg = $null; Expected = 'rg-mixedcase-env-eastus2' }
        @{ Location = $null; PersistedRg = $null; Expected = 'rg-mixedcase-env-eastus2' }
        @{ Location = 'West Europe'; PersistedRg = 'rg-custom-persisted'; Expected = 'rg-custom-persisted' }
      )
      foreach ($c in $cases) {
        Remove-Item Env:AZURE_LOCATION, Env:AZURE_RESOURCE_GROUP -ErrorAction SilentlyContinue
        if ($null -ne $c.Location) { $env:AZURE_LOCATION = $c.Location }
        $vals = @{
          AZURE_ENV_NAME          = $envName
          AZURE_SUBSCRIPTION_ID   = $sub
          AZURE_TENANT_ID         = $tenant
          MAESTER_SETUP_CLIENT_ID = '99999999-9999-4999-8999-999999999999'
          MAESTER_SETUP_ACCOUNT   = 'admin@example.com'
        }
        if ($null -ne $c.PersistedRg) { $vals['AZURE_RESOURCE_GROUP'] = $c.PersistedRg }
        $global:WizardParityState.Values = $vals
        $global:WizardParityState.Persisted = @{}

        $resolved = Resolve-MaesterPreProvisionContext -EnvironmentName $envName -SubscriptionId $sub -TenantId $tenant -Location $c.Location
        Invoke-MaesterUpWizard -SolutionName 'container-app-job' -SubscriptionId $sub -TenantId $tenant -Location $c.Location | Out-Null

        $resolved.ResourceGroupName | Should -BeExactly $c.Expected
        $global:WizardParityState.Persisted['AZURE_RESOURCE_GROUP'] | Should -BeExactly $resolved.ResourceGroupName
      }
    }
    finally {
      foreach ($n in $envNames) {
        if ($null -eq $savedEnv[$n]) { Remove-Item "Env:$n" -ErrorAction SilentlyContinue }
        else { [Environment]::SetEnvironmentVariable($n, $savedEnv[$n]) }
      }
      Remove-Item function:azd -ErrorAction SilentlyContinue
      if ($savedAzd) { Set-Item function:global:azd $savedAzd }
      Remove-Module Maester-UpWizard -Force -ErrorAction SilentlyContinue
      Remove-Variable WizardParityState -Scope Global -ErrorAction SilentlyContinue
    }
  }

  It 'blocks actual Run-AzdPreProvision to Maester-InfrastructureOwnership handoff when the named environment group changes' {
    $sub = '11111111-1111-4111-8111-111111111111'
    $tenant = '22222222-2222-4222-8222-222222222222'
    $envName = 'Handoff-Test'
    $derivedRg = 'rg-handoff-test-eastus2'

    $savedEnv = @{}
    $envNames = @('AZURE_ENV_NAME','AZURE_SUBSCRIPTION_ID','AZURE_TENANT_ID','AZURE_RESOURCE_GROUP','AZURE_LOCATION','MAIL_RECIPIENT','INCLUDE_MAIL_SEND','ENABLE_CUSTOM_TESTS','ENABLE_APPROVED_DRIFT')
    foreach ($n in $envNames) { $savedEnv[$n] = [Environment]::GetEnvironmentVariable($n); Remove-Item "Env:$n" -ErrorAction SilentlyContinue }
    $savedAz = (Get-Command az -CommandType Function -ErrorAction SilentlyContinue).ScriptBlock
    $savedAzd = (Get-Command azd -CommandType Function -ErrorAction SilentlyContinue).ScriptBlock

    $global:OwnershipHandoffState = @{
      Sub            = $sub
      Tenant         = $tenant
      EnvName        = $envName
      NamedReads     = 0
      WizardDone     = $false
      MetadataCalls  = 0
      OwnershipArmCalls = 0
    }

    try {
      $env:AZURE_ENV_NAME = $envName
      $env:AZURE_SUBSCRIPTION_ID = $sub
      $env:AZURE_TENANT_ID = $tenant
      $env:AZURE_LOCATION = 'East US 2'
      # Process AZURE_RESOURCE_GROUP is intentionally unset to prove the explicit
      # -ResourceGroupName handoff catches a changed named-environment group.

      function global:az {
        $a = @($args); $s = $global:OwnershipHandoffState; $global:LASTEXITCODE = 0
        if ($a[0] -eq 'rest' -and ($a -join ' ') -like "*https://management.azure.com/subscriptions/$($s.Sub)?api-version=2022-12-01*") {
          return (@{ id = "/subscriptions/$($s.Sub)"; subscriptionId = $s.Sub; tenantId = $s.Tenant; displayName = 'HandoffTest'; state = 'Enabled' } | ConvertTo-Json -Compress)
        }
        if ($a[0] -eq 'account' -and $a[1] -eq 'get-access-token') { return 'offline-arm-token' }
        throw "Unexpected offline az call: $($a -join ' ')"
      }
      function global:azd {
        $a = @($args); $s = $global:OwnershipHandoffState; $global:LASTEXITCODE = 0
        if ($a[0] -eq 'env' -and $a[1] -eq 'get-values') {
          $vals = @{ AZURE_ENV_NAME = $s.EnvName; AZURE_SUBSCRIPTION_ID = $s.Sub; AZURE_TENANT_ID = $s.Tenant }
          if ($s.WizardDone) {
            if ($a -contains '-e') {
              $s.NamedReads++
              # Post-wizard Assert-MaesterPostWizardContext reads the named env first (read #1 -> derivedRg).
              # Real Initialize-MaesterInfrastructureOwnership reads it next (read #2 -> rg-changed).
              $vals['AZURE_RESOURCE_GROUP'] = if ($s.NamedReads -ge 2) { 'rg-changed' } else { $derivedRg }
            }
            else {
              $vals['AZURE_RESOURCE_GROUP'] = $derivedRg
            }
          }
          return ($vals | ConvertTo-Json -Compress)
        }
        throw "Unexpected offline azd call: $($a -join ' ')"
      }

      Import-Module (Join-Path $repo 'scripts/vendor/Azd.MaesterHooks/Maester-PreProvision.psm1') -Force
      Import-Module (Join-Path $repo 'scripts/Maester-KeylessMigration.psm1') -Force
      Import-Module (Join-Path $repo 'scripts/Maester-ResourceGroupMetadata.psm1') -Force
      Import-Module (Join-Path $repo 'scripts/vendor/Azd.MaesterHooks/Maester-InfrastructureOwnership.psm1') -Force

      Mock Import-Module {} -ParameterFilter {
        $Name -like '*Maester-PreProvision.psm1' -or
        $Name -like '*Maester-KeylessMigration.psm1' -or
        $Name -like '*Maester-InfrastructureOwnership.psm1' -or
        $Name -like '*Maester-ResourceGroupMetadata.psm1' -or
        $Name -like '*Maester-RuntimeCompatibility.psm1'
      }
      Mock Invoke-MaesterPreProvision { $global:OwnershipHandoffState.WizardDone = $true }
      Mock Set-MaesterResourceGroupMetadata { $global:OwnershipHandoffState.MetadataCalls++ }
      Mock Get-AzCliAccessToken -ModuleName Maester-KeylessMigration { 'offline-arm-token' }
      Mock Invoke-WebRequest -ModuleName Maester-KeylessMigration {
        [pscustomobject]@{ StatusCode = 404; Content = '{}' }
      }
      Mock Invoke-WebRequest -ModuleName Maester-InfrastructureOwnership {
        $global:OwnershipHandoffState.OwnershipArmCalls++
        throw 'Ownership ARM request must not run when explicit ResourceGroupName mismatches'
      }

      { & (Join-Path $repo 'scripts/Run-AzdPreProvision.ps1') -SubscriptionId $sub -TenantId $tenant } |
        Should -Throw '*Explicit infrastructure target differs from the selected azd environment*'

      $global:OwnershipHandoffState.NamedReads | Should -BeGreaterOrEqual 2
      $global:OwnershipHandoffState.OwnershipArmCalls | Should -Be 0
      $global:OwnershipHandoffState.MetadataCalls | Should -Be 0
    }
    finally {
      foreach ($n in $envNames) {
        if ($null -eq $savedEnv[$n]) { Remove-Item "Env:$n" -ErrorAction SilentlyContinue }
        else { [Environment]::SetEnvironmentVariable($n, $savedEnv[$n]) }
      }
      Remove-Item function:az, function:azd -ErrorAction SilentlyContinue
      if ($savedAz) { Set-Item function:global:az $savedAz }
      if ($savedAzd) { Set-Item function:global:azd $savedAzd }
      foreach ($mod in 'Maester-PreProvision','Maester-InfrastructureOwnership','Maester-ResourceGroupMetadata','Maester-KeylessMigration','Maester-SetupHelpers') {
        Remove-Module $mod -Force -ErrorAction SilentlyContinue
      }
      Remove-Variable OwnershipHandoffState -Scope Global -ErrorAction SilentlyContinue
    }
  }

  It 'uses Ordinal equality for azd environment identity across process, default, named, and ownership checks while keeping Azure resource IDs case-insensitive' {
    . (Join-Path $repo 'scripts/Resolve-DeploymentTargets.ps1')
    Import-Module (Join-Path $repo 'scripts/Maester-ResourceGroupMetadata.psm1') -Force
    $sub = '11111111-1111-4111-8111-111111111111'
    $tenant = '22222222-2222-4222-8222-222222222222'
    $rg = 'rg-lab-eastus2'
    $requestedEnv = 'lab'
    $softHyphenEnv = "l$([char]0x00AD)ab"
    $caseDiffEnv = 'Lab'

    $savedEnvName = $env:AZURE_ENV_NAME
    $savedAz = (Get-Command az -CommandType Function -ErrorAction SilentlyContinue).ScriptBlock
    $savedAzd = (Get-Command azd -CommandType Function -ErrorAction SilentlyContinue).ScriptBlock
    $global:OrdinalEnvState = @{
      DefaultEnv = $requestedEnv
      NamedEnv   = $requestedEnv
      Sub        = $sub
      Tenant     = $tenant
      Rg         = $rg
      ArmReads   = 0
      AzdWrites  = 0
    }
    try {
      function global:azd {
        $a = @($args); $s = $global:OrdinalEnvState; $global:LASTEXITCODE = 0
        if ($a[0] -eq 'env' -and $a[1] -eq 'get-values') {
          $envVal = if ($a -contains '-e') { $s.NamedEnv } else { $s.DefaultEnv }
          return (@{
            AZURE_ENV_NAME        = $envVal
            AZURE_SUBSCRIPTION_ID = $s.Sub
            AZURE_TENANT_ID       = $s.Tenant
            AZURE_RESOURCE_GROUP  = $s.Rg
          } | ConvertTo-Json -Compress)
        }
        if ($a[0] -eq 'env' -and $a[1] -eq 'set') { $s.AzdWrites++; return }
        throw "Unexpected azd command: $($a -join ' ')"
      }
      function global:az {
        $a = @($args); $s = $global:OrdinalEnvState; $global:LASTEXITCODE = 0
        $s.ArmReads++
        $upperId = "/SUBSCRIPTIONS/$($s.Sub.ToUpperInvariant())/RESOURCEGROUPS/$($s.Rg.ToUpperInvariant())"
        return (@{
          id         = $upperId
          name       = $s.Rg.ToUpperInvariant()
          location   = 'eastus2'
          tags       = @{ 'maester-ownership-id' = '33333333-3333-4333-8333-333333333333' }
          properties = @{ provisioningState = 'Succeeded' }
        } | ConvertTo-Json -Depth 5 -Compress)
      }
      Mock Get-AzCliSubscriptionContext -ModuleName Maester-ResourceGroupMetadata {
        @{ id = $sub; tenantId = $tenant }
      }

      foreach ($mismatchEnv in @($softHyphenEnv, $caseDiffEnv)) {
        # 1. Process check
        $env:AZURE_ENV_NAME = $mismatchEnv
        { Assert-MaesterAzdEnvironmentContext -EnvironmentName $requestedEnv } |
          Should -Throw '*process Azure environment*'

        # 2. Default azd env check
        Remove-Item Env:AZURE_ENV_NAME -ErrorAction SilentlyContinue
        $global:OrdinalEnvState.DefaultEnv = $mismatchEnv
        $global:OrdinalEnvState.NamedEnv = $requestedEnv
        { Assert-MaesterAzdEnvironmentContext -EnvironmentName $requestedEnv } |
          Should -Throw '*default azd environment*'

        # 3. Named azd env checks (Get-MaesterDeploymentValues & Resolve-MaesterPreProvisionContext)
        $global:OrdinalEnvState.DefaultEnv = $requestedEnv
        $global:OrdinalEnvState.NamedEnv = $mismatchEnv
        { Get-MaesterDeploymentValues -EnvironmentName $requestedEnv -SubscriptionId $sub -ResourceGroupName $rg } |
          Should -Throw '*requested azd environment*'
        { Resolve-MaesterPreProvisionContext -EnvironmentName $requestedEnv -SubscriptionId $sub -TenantId $tenant } |
          Should -Throw '*requested azd environment*'

        # 4. Resource-group metadata named azd env check & ownership receipt binding check
        $proj = Join-Path $TestDrive ("ordinal-" + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path (Join-Path $proj ".azure/$requestedEnv") -Force | Out-Null
        $receiptPath = Join-Path $proj ".azure/$requestedEnv/maester-infrastructure-ownership.json"
        $rgId = "/subscriptions/$sub/resourceGroups/$rg"

        # 4a. Mismatched AZURE_ENV_NAME from azd env get-values
        @{ state = 'Created'; ownershipId = '33333333-3333-4333-8333-333333333333'; binding = @{ environmentName = $requestedEnv; subscriptionId = $sub; tenantId = $tenant; resourceGroupId = $rgId } } |
          ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $receiptPath
        $global:OrdinalEnvState.ArmReads = 0; $global:OrdinalEnvState.AzdWrites = 0
        { Set-MaesterResourceGroupMetadata -ProjectRoot $proj -EnvironmentName $requestedEnv -TenantId $tenant -SubscriptionId $sub -ResourceGroupId $rgId -FreshOwned $true } |
          Should -Throw '*Selected environment differs*'
        $global:OrdinalEnvState.ArmReads | Should -Be 0
        $global:OrdinalEnvState.AzdWrites | Should -Be 0

        # 4b. Mismatched ownership receipt binding.environmentName
        $global:OrdinalEnvState.NamedEnv = $requestedEnv
        @{ state = 'Created'; ownershipId = '33333333-3333-4333-8333-333333333333'; binding = @{ environmentName = $mismatchEnv; subscriptionId = $sub; tenantId = $tenant; resourceGroupId = $rgId } } |
          ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $receiptPath
        $global:OrdinalEnvState.AzdWrites = 0
        { Set-MaesterResourceGroupMetadata -ProjectRoot $proj -EnvironmentName $requestedEnv -TenantId $tenant -SubscriptionId $sub -ResourceGroupId $rgId -FreshOwned $true } |
          Should -Throw '*ownership marker differs*'
        $global:OrdinalEnvState.AzdWrites | Should -Be 0
      }

      # 5. Exact Ordinal azd env name succeeds even when Azure resource IDs differ in case
      $global:OrdinalEnvState.DefaultEnv = $requestedEnv
      $global:OrdinalEnvState.NamedEnv = $requestedEnv
      $projOk = Join-Path $TestDrive ("ordinal-ok-" + [guid]::NewGuid().ToString('N'))
      New-Item -ItemType Directory -Path (Join-Path $projOk ".azure/$requestedEnv") -Force | Out-Null
      $rgIdMixed = "/Subscriptions/$($sub.ToUpperInvariant())/ResourceGroups/$($rg.ToUpperInvariant())"
      @{ state = 'Created'; ownershipId = '33333333-3333-4333-8333-333333333333'; binding = @{ environmentName = $requestedEnv; subscriptionId = $sub; tenantId = $tenant; resourceGroupId = $rgIdMixed } } |
        ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $projOk ".azure/$requestedEnv/maester-infrastructure-ownership.json")
      $global:OrdinalEnvState.AzdWrites = 0
      { Set-MaesterResourceGroupMetadata -ProjectRoot $projOk -EnvironmentName $requestedEnv -TenantId $tenant -SubscriptionId $sub -ResourceGroupId $rgIdMixed -FreshOwned $true } |
        Should -Not -Throw
      $global:OrdinalEnvState.AzdWrites | Should -Be 1
    }
    finally {
      if ($null -eq $savedEnvName) { Remove-Item Env:AZURE_ENV_NAME -ErrorAction SilentlyContinue }
      else { $env:AZURE_ENV_NAME = $savedEnvName }
      Remove-Item function:az, function:azd -ErrorAction SilentlyContinue
      if ($savedAz) { Set-Item function:global:az $savedAz }
      if ($savedAzd) { Set-Item function:global:azd $savedAzd }
      Remove-Module Maester-ResourceGroupMetadata -Force -ErrorAction SilentlyContinue
      Remove-Variable OrdinalEnvState -Scope Global -ErrorAction SilentlyContinue
    }
  }

  It 'refuses inline mail in Invoke-JobValidation.ps1 when Maester 3.0.0 is locked' {
    $validator = Get-Content -LiteralPath (Join-Path $repo 'scripts/Invoke-JobValidation.ps1') -Raw
    $validator | Should -Match ([regex]::Escape("if (`$expectedModules['Maester'] -ceq '3.0.0' -and `$expectMail) { throw 'validation.mailMustBeDisabled' }"))
  }
}
