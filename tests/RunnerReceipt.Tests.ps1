Describe 'Maintained complete runner entrypoint evidence (offline)' {
  BeforeAll {
    $repo = Split-Path $PSScriptRoot -Parent
    $importModuleCommand = Get-Command Import-Module -CommandType Cmdlet
    $getModuleCommand = Get-Command Get-Module -CommandType Cmdlet
    . (Join-Path $PSScriptRoot 'fixtures/AssessmentEvidence.ps1')
    $staged = Join-Path $TestDrive 'mounted'
    New-Item -ItemType Directory $staged | Out-Null
    foreach ($name in 'Invoke-MaesterContainerJob.ps1','Maester.AssessmentEvidence.psm1') { Copy-Item (Join-Path $repo "scripts/$name") $staged }
    $stagedLock = Join-Path $staged 'runtime-packages.lock.json'
    $deployableLock = Get-Content -LiteralPath (Join-Path $repo 'runtime-packages.lock.json') -Raw
    $deployableLock | Set-Content -LiteralPath $stagedLock
    $moduleRoot = (New-Item -ItemType Directory -Path (Join-Path $TestDrive 'maester-module')).FullName
    @{ CatalogVersion = '3.0.0'; Tests = @(@{ Id = 'MT.1068'; Service = @('Graph'); InstanceSource = $null }) } |
      ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $moduleRoot 'Maester.TestCatalog.json')
    $nativeSource = {
      function Invoke-Maester {
        [CmdletBinding()]
        param($Path, $Config, $OutputFolder, $OutputFolderFileName, [string[]]$ExcludeTestId, $PesterConfiguration,
            [switch]$PassThru, [switch]$SkipVersionCheck, [switch]$DisableTelemetry, [switch]$SkipGraphConnect,
            [switch]$SkipPack, [switch]$NonInteractive)
        if ($ExcludeTestId -cnotcontains 'MT.1238' -or -not $SkipGraphConnect -or -not $PassThru) { throw 'Unexpected hosted selection' }
        $global:ReceiptRunner.Assessments++
        $mode = $global:ReceiptRunner.Mode
        $report = Join-Path $OutputFolder 'assessment.html'
        if ($mode -ne 'no-report') { '<html>private fixture</html>' | Set-Content -LiteralPath $report }
        if ($mode -eq 'engine-error') {
          '<test-run><test-suite result="Error"><failure/></test-suite></test-run>' | Set-Content -LiteralPath $PesterConfiguration.TestResult.OutputPath
        }
        if ($mode -eq 'error-stream') { Write-Error 'synthetic upstream detail' -ErrorAction Continue }
        $extraResult = if ($mode -eq 'maester-error') { 'Error' } else { 'Passed' }
        [pscustomobject]@{
          CurrentVersion = '3.0.0'; CatalogVersion = '3.0.0'; SchemaVersion = '2.1'; EndOfJson = 'EndOfJson'
          Selection = [pscustomobject]@{ DryRun = $false }
          OutputFiles = [pscustomobject]@{ OutputHtmlFile = $report }
          Tests = @(
            [pscustomobject]@{ Id = 'MT.1068'; Format = 'Native'; ErrorRecord = @(); Diagnostics = @(); ReasonCode = $null; Result = 'Passed' }
            [pscustomobject]@{ Id = 'MT.1069'; Format = 'Native'; ErrorRecord = @(); Diagnostics = @(); ReasonCode = $null; Result = 'Failed' }
            [pscustomobject]@{ Id = 'MT.1024.fixture'; Format = 'Native'; ErrorRecord = @(); Diagnostics = @(); ReasonCode = $null; Result = $extraResult }
            [pscustomobject]@{ Id = 'MT.1238'; Format = 'Native'; ErrorRecord = @(); Diagnostics = @(); ReasonCode = $null; Result = 'NotRun' }
          )
          TotalCount = 4; PassedCount = (1 + [int]($extraResult -eq 'Passed')); FailedCount = 1
          InvestigateCount = 0; SkippedCount = 0; NotRunCount = 1; ErrorCount = [int]($extraResult -eq 'Error')
        }
      }
      function Export-MtTestResultXml {
        param($MaesterResults, $Path, $Format)
        '<testsuites tests="3"/>' | Set-Content -LiteralPath $Path
      }
      Export-ModuleMember -Function Invoke-Maester
    }
    $nativePath = Join-Path $moduleRoot 'OfflineMaester.psm1'
    $nativeSource.ToString() | Set-Content -LiteralPath $nativePath
    & $getModuleCommand -Name Maester -All | Remove-Module -Force
    $nativeModule = & $importModuleCommand -Name $nativePath -Global -PassThru
    $gatePath = Join-Path $staged 'Maester.AssessmentEvidence.psm1'
    $gateSource = Get-Content -LiteralPath $gatePath -Raw
    $gateSource.Replace('Maester\Invoke-Maester', 'OfflineMaester\Invoke-Maester').
      Replace('$discoveryWitness = Get-MaesterDiscoveryWitness', '$discoveryWitness = [ordered]@{}') |
      Set-Content -LiteralPath $gatePath
    $fixtureVersions = @{}
    (Get-Content (Join-Path $staged 'runtime-packages.lock.json') -Raw | ConvertFrom-Json).packages | ForEach-Object { $fixtureVersions[$_.name]=$_.version }
    $envNames = @('TEMP','TMPDIR','STORAGE_ACCOUNT_NAME','INCLUDE_EXCHANGE','INCLUDE_TEAMS','INCLUDE_AZURE','MAIL_RECIPIENT','WEB_APP_NAME','WEB_APP_RESOURCE_GROUP_NAME','CONTAINER_APP_JOB_EXECUTION_NAME')
    $savedEnv = @{}
    foreach ($name in $envNames) { $savedEnv[$name] = [Environment]::GetEnvironmentVariable($name) }
    $savedFunctions = @{}
    foreach ($name in 'Connect-AzAccount','Connect-MgGraph','Get-MgContext','Get-AzAccessToken','Invoke-Maester','Send-MtMail','Get-MgRequestContext','Set-MgRequestContext') {
      $savedFunctions[$name] = (Get-Command $name -CommandType Function -ErrorAction SilentlyContinue).ScriptBlock
    }
    function global:Connect-AzAccount { param([switch]$Identity) throw 'Unmocked authentication forbidden' }
    function global:Connect-MgGraph { param([switch]$Identity,[switch]$NoWelcome) throw 'Unmocked authentication forbidden' }
    function global:Get-MgContext { throw 'Unmocked Graph forbidden' }
    function global:Get-AzAccessToken { param($ResourceUrl,[switch]$AsSecureString) throw 'Unmocked token forbidden' }
    function global:Invoke-Maester { param($Path,$OutputFolder,$PesterConfiguration,[switch]$NonInteractive,[switch]$PassThru,$OutputFolderFileName,[switch]$DisableTelemetry,[switch]$SkipVersionCheck,$MailRecipient,$MailUserId) throw 'Unmocked assessment forbidden' }
    function global:Send-MtMail { param($MaesterResults,$Recipient,$UserId,$TestResultsUri) throw 'Unmocked mail transport forbidden' }
    function global:Get-MgRequestContext { [CmdletBinding()]param() throw 'Unstubbed Graph context read forbidden' }
    function global:Set-MgRequestContext { [CmdletBinding()]param([int]$MaxRetry) throw 'Unstubbed Graph context change forbidden' }
  }
  BeforeEach {
    foreach ($name in $envNames) { [Environment]::SetEnvironmentVariable($name, $null) }
    $env:TEMP = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory $env:TEMP | Out-Null
    $env:TMPDIR = $env:TEMP
    $env:STORAGE_ACCOUNT_NAME = 'offlinestorage'
    $env:CONTAINER_APP_JOB_EXECUTION_NAME = 'offline-execution'
    $global:ReceiptRunner = @{ Mode='good'; Uploads=[Collections.Generic.List[string]]::new(); Receipt=$null; ReceiptJson=$null; Assessments=0; Auth=0; Claims=0; MaxRetry=3 }
    Mock Get-Module { & $getModuleCommand -Name $Name -ListAvailable:$ListAvailable }
    Mock Get-Module {
      [pscustomobject]@{ Name=$Name; Version=[version]$fixtureVersions[([string]$Name[0])]; Path=(Join-Path $moduleRoot 'Maester.psd1'); ModuleBase=$moduleRoot }
    } -ParameterFilter { $Name -in @('Az.Accounts','Microsoft.Graph.Authentication','Pester','Maester','DnsClient-PS') }
    Mock Import-Module {
      if ([string]$Name -cne (Join-Path $staged 'Maester.AssessmentEvidence.psm1')) { throw 'Unexpected module import' }
      & $importModuleCommand -Name $Name -Force -Global -ErrorAction Stop
    }
    Mock Import-Module {} -ParameterFilter { $Name -in @('Az.Accounts','Microsoft.Graph.Authentication','Pester','Maester','DnsClient-PS') }
    Mock Connect-AzAccount { $global:ReceiptRunner.Auth++ }
    Mock Connect-MgGraph { $global:ReceiptRunner.Auth++ }
    Mock Get-MgContext { [pscustomobject]@{ TenantId='offline-tenant' } }
    Mock Get-AzAccessToken { [pscustomobject]@{ Token=(ConvertTo-SecureString 'offline-token' -AsPlainText -Force) } }
    Mock Invoke-WebRequest {
      $global:ReceiptRunner.Claims++
      if ($Uri -cne 'https://offlinestorage.blob.core.windows.net/latest/mail-dispatch/container-app-job/offline-execution.json' -or
          $Method -ne 'Put' -or $Headers['If-None-Match'] -cne '*' -or $Headers.Authorization -cne 'Bearer offline-token' -or
          $MaximumRetryCount -ne 0 -or $MaximumRedirection -ne 0) { throw 'Unexpected conditional claim request' }
      switch ($global:ReceiptRunner.Mode) {
        'claim-denied' { [pscustomobject]@{ StatusCode=403; Headers=@{'x-ms-error-code'='AuthorizationPermissionMismatch'} } }
        'claim-lost' { throw 'private storage transport detail' }
        'claim-unknown-conflict' { [pscustomobject]@{ StatusCode=409; Headers=@{'x-ms-error-code'='BlobImmutableDueToPolicy'} } }
        'claim-already-exists' { [pscustomobject]@{ StatusCode=409; Headers=@{'x-ms-error-code'=@('BlobAlreadyExists')} } }
        'claim-malformed' { [pscustomobject]@{ StatusCode=@(201,403); Headers=@{} } }
        default { [pscustomobject]@{ StatusCode=201; Headers=@{} } }
      }
    }
    Mock Get-MgRequestContext { [pscustomobject]@{ MaxRetry=$global:ReceiptRunner.MaxRetry } }
    Mock Set-MgRequestContext {
      if ($MaxRetry -eq 0 -and $global:ReceiptRunner.Mode -eq 'mail-context-unchanged') { return }
      if ($MaxRetry -eq 3 -and $global:ReceiptRunner.Mode -eq 'mail-context-restore-failure') { throw 'synthetic restore failure' }
      $global:ReceiptRunner.MaxRetry = $MaxRetry
    }
    Mock Send-MtMail {
      if ($global:ReceiptRunner.MaxRetry -ne 0) { throw 'Graph retry must be disabled during the sender call.' }
      if ($global:ReceiptRunner.Mode -eq 'mail-write-error') { Write-Error 'private mail dispatch detail' -ErrorAction Continue }
      if ($global:ReceiptRunner.Mode -eq 'mail-throw') { throw 'private mail dispatch detail' }
    }
    Mock Invoke-RestMethod {
      if ($Method -ne 'Put' -or $Uri -notlike 'https://offlinestorage.blob.core.windows.net/*') { throw 'Unexpected network request' }
      $global:ReceiptRunner.Uploads.Add($Uri)
      if ($global:ReceiptRunner.Mode -eq 'archive-failure' -and $Uri -like '*.gz') { throw 'offline archive failure' }
      if ($global:ReceiptRunner.Mode -eq 'latest-failure' -and $Uri -like '*/latest.html') { throw 'offline latest failure' }
      if ($Uri -like '*/validation-receipts/*') {
        if ($global:ReceiptRunner.Mode -eq 'receipt-failure') { throw 'offline receipt failure' }
        $global:ReceiptRunner.ReceiptJson = Get-Content -LiteralPath $InFile -Raw
        $global:ReceiptRunner.Receipt = $global:ReceiptRunner.ReceiptJson | ConvertFrom-Json -AsHashtable -DateKind String
      }
    }
  }
  AfterEach {
    foreach ($name in $envNames) { [Environment]::SetEnvironmentVariable($name,$savedEnv[$name]) }
  }
  AfterAll {
    if ($nativeModule) { Remove-Module -ModuleInfo $nativeModule -Force }
    foreach ($name in $savedFunctions.Keys) {
      Remove-Item "function:$name" -ErrorAction SilentlyContinue
      if ($savedFunctions[$name]) { Set-Item "function:global:$name" $savedFunctions[$name] }
    }
    Remove-Variable ReceiptRunner -Scope Global
  }
  It 'emits the real test-host receipt and validates an explicit production-runtime fixture' {
    $output = & (Join-Path $staged 'Invoke-MaesterContainerJob.ps1')
    $global:ReceiptRunner.Uploads.Count | Should -Be 3
    $global:ReceiptRunner.Uploads[2] | Should -Be 'https://offlinestorage.blob.core.windows.net/archive/validation-receipts/offline-execution.json'
    $r = $global:ReceiptRunner.Receipt
    $r.Assessment.Counts.FailedCount | Should -Be 1
    $r.Source.RunnerSha256 | Should -Be ((Get-FileHash (Join-Path $staged 'Invoke-MaesterContainerJob.ps1')).Hash.ToLowerInvariant())
    $r.Publication.Archive | Should -Be 'Published'
    $r.Publication.Mail | Should -Be 'Disabled'
    $r.Runtime.PowerShell | Should -BeExactly $PSVersionTable.PSVersion.ToString()
    $expected = @{ ExecutionName='offline-execution'; ExpectedSource=$r.Source; ExpectedModules=$r.Runtime.Modules; NotBefore=[datetimeoffset]::UtcNow.AddMinutes(-1); ExpectWebApp=$false }
    # Hosted repository tests may use a newer 7.6 patch than the exact production
    # image. Preserve its real emitted evidence: a different host must not pass
    # the production gate. The image/runtime jobs qualify the actual locked host.
    if ($PSVersionTable.PSVersion.ToString() -ceq '7.6.6') {
      (Assert-MaesterValidationReceipt -Json $global:ReceiptRunner.ReceiptJson @expected).Runtime.PowerShell | Should -BeExactly '7.6.6'
    } else {
      { Assert-MaesterValidationReceipt -Json $global:ReceiptRunner.ReceiptJson @expected } | Should -Throw '*validation.receiptInvalidOrMismatched*'
    }
    # Only this explicitly synthetic verification fixture supplies the reviewed
    # production version. Never rewrite the emitted/uploaded receipt or the gate.
    $productionFixture = $global:ReceiptRunner.ReceiptJson | ConvertFrom-Json -AsHashtable -DateKind String
    $productionFixture.Runtime.PowerShell = '7.6.6'
    $verified = Assert-MaesterValidationReceipt -Json ($productionFixture | ConvertTo-Json -Depth 20) @expected
    $verified.Assessment.Outcome | Should -Be 'Completed'
    $global:ReceiptRunner.Receipt.Runtime.PowerShell | Should -BeExactly $PSVersionTable.PSVersion.ToString()
    ($output -join "`n") | Should -Not -Match 'private fixture|offline-token|offline-tenant'
    $global:ReceiptRunner.Assessments | Should -Be 1
    Should -Invoke Send-MtMail -Times 0 -Exactly
    $global:ReceiptRunner.Claims | Should -Be 0
  }
  It 'rejects an unreviewed production PowerShell version <_>' -ForEach @('7.6.7','7.7.0') {
    $null = & (Join-Path $staged 'Invoke-MaesterContainerJob.ps1')
    $r = $global:ReceiptRunner.ReceiptJson | ConvertFrom-Json -AsHashtable -DateKind String
    $r.Runtime.PowerShell = $_
    { Assert-MaesterValidationReceipt -Json ($r | ConvertTo-Json -Depth 20) -ExecutionName 'offline-execution' -ExpectedSource $r.Source -ExpectedModules $r.Runtime.Modules -NotBefore ([datetimeoffset]::UtcNow.AddMinutes(-1)) -ExpectWebApp $false } | Should -Throw '*validation.receiptInvalidOrMismatched*'
  }
  It 'dispatches mail once for an ordinary policy finding after the assessment gate' {
    $env:MAIL_RECIPIENT = 'recipient@example.invalid'
    $null = & (Join-Path $staged 'Invoke-MaesterContainerJob.ps1')
    $global:ReceiptRunner.Receipt.Publication.Mail | Should -Be 'UpstreamUnverified'
    $global:ReceiptRunner.MaxRetry | Should -Be 3
    $global:ReceiptRunner.Assessments | Should -Be 1
    Should -Invoke Send-MtMail -Times 1 -Exactly -ParameterFilter {
      $Recipient -eq 'recipient@example.invalid' -and $UserId -eq $Recipient -and
        [string]::IsNullOrEmpty($TestResultsUri) -and $MaesterResults.FailedCount -eq 1 -and $MaesterResults.ErrorCount -eq 0
    }
  }
  It 'reports ambiguous <_> once without claiming delivery or publishing a receipt' -ForEach @('mail-write-error','mail-throw') {
    $env:MAIL_RECIPIENT = 'recipient@example.invalid'
    $global:ReceiptRunner.Mode = $_
    $observed = [Collections.Generic.List[object]]::new()
    $failure = $null
    try {
      & (Join-Path $staged 'Invoke-MaesterContainerJob.ps1') *>&1 | ForEach-Object { $observed.Add($_) }
    } catch {
      $failure = $_.Exception.Message
    }
    $failure | Should -BeExactly 'assessment.mailDispatchUnverified'
    ($observed -join "`n") | Should -Not -Match 'private mail dispatch detail'
    $global:ReceiptRunner.Uploads.Count | Should -Be 0
    $global:ReceiptRunner.Receipt | Should -BeNullOrEmpty
    $global:ReceiptRunner.MaxRetry | Should -Be 3
    Should -Invoke Send-MtMail -Times 1 -Exactly
  }
  It 'does not send when the Graph SDK retry setting cannot be verified' {
    $env:MAIL_RECIPIENT = 'recipient@example.invalid'
    $global:ReceiptRunner.Mode = 'mail-context-unchanged'
    { & (Join-Path $staged 'Invoke-MaesterContainerJob.ps1') } | Should -Throw '*assessment.mailDispatchUnverified*'
    $global:ReceiptRunner.Claims | Should -Be 1
    $global:ReceiptRunner.MaxRetry | Should -Be 3
    Should -Invoke Send-MtMail -Times 0 -Exactly
  }
  It 'keeps the claim and fails without a receipt when the SDK context cannot be restored' {
    $env:MAIL_RECIPIENT = 'recipient@example.invalid'
    $global:ReceiptRunner.Mode = 'mail-context-restore-failure'
    { & (Join-Path $staged 'Invoke-MaesterContainerJob.ps1') } | Should -Throw '*assessment.mailDispatchUnverified*'
    $global:ReceiptRunner.Claims | Should -Be 1
    $global:ReceiptRunner.Receipt | Should -BeNullOrEmpty
    Should -Invoke Send-MtMail -Times 1 -Exactly
  }
  It 'blocks mail if the create-only claim is unavailable: <mode>' -ForEach @(
    @{mode='claim-denied';code='assessment.mailClaimUnverified'},
    @{mode='claim-lost';code='assessment.mailClaimUnverified'},
    @{mode='claim-unknown-conflict';code='assessment.mailClaimUnverified'},
    @{mode='claim-malformed';code='assessment.mailClaimUnverified'},
    @{mode='claim-already-exists';code='assessment.mailClaimAlreadyExists'}
  ) {
    $env:MAIL_RECIPIENT = 'recipient@example.invalid'
    $global:ReceiptRunner.Mode = $mode
    { & (Join-Path $staged 'Invoke-MaesterContainerJob.ps1') } | Should -Throw "*$code*"
    $global:ReceiptRunner.Claims | Should -Be 1
    $global:ReceiptRunner.Uploads.Count | Should -Be 0
    Should -Invoke Send-MtMail -Times 0 -Exactly
  }
  It 'fails closed when configured mail has no authorized storage destination' {
    $env:MAIL_RECIPIENT = 'recipient@example.invalid'
    $env:STORAGE_ACCOUNT_NAME = $null
    { & (Join-Path $staged 'Invoke-MaesterContainerJob.ps1') } | Should -Throw '*assessment.mailClaimStorageRequired*'
    $global:ReceiptRunner.Claims | Should -Be 0
    Should -Invoke Send-MtMail -Times 0 -Exactly
  }
  It 'rejects <_> before any report or receipt upload' -ForEach @('maester-error','engine-error','no-report') {
    $env:MAIL_RECIPIENT = 'recipient@example.invalid'
    $global:ReceiptRunner.Mode = $_
    { & (Join-Path $staged 'Invoke-MaesterContainerJob.ps1') } | Should -Throw '*assessment.*'
    $global:ReceiptRunner.Uploads.Count | Should -Be 0
    Should -Invoke Send-MtMail -Times 0 -Exactly
  }
  It 'rejects a nonterminating assessment error even when the evidence is otherwise valid' {
    $env:MAIL_RECIPIENT = 'recipient@example.invalid'
    $global:ReceiptRunner.Mode = 'error-stream'
    $observed = [Collections.Generic.List[object]]::new()
    $failure = $null
    try {
      & (Join-Path $staged 'Invoke-MaesterContainerJob.ps1') *>&1 | ForEach-Object { $observed.Add($_) }
    } catch {
      $failure = $_.Exception.Message
    }
    $receiptCount = [int]($null -ne $global:ReceiptRunner.Receipt)
    "Writes=$($global:ReceiptRunner.Uploads.Count); Receipts=$receiptCount" | Should -BeExactly 'Writes=0; Receipts=0'
    $failure | Should -BeExactly 'assessment.invocationErrors'
    [bool](($observed -join "`n") -match 'synthetic upstream detail|private fixture|offline-token|offline-tenant') | Should -BeFalse
    $global:ReceiptRunner.Assessments | Should -Be 1
    Should -Invoke Send-MtMail -Times 0 -Exactly
  }
  It 'records archive failure without claiming required publication succeeded' {
    $global:ReceiptRunner.Mode = 'archive-failure'
    $null = & (Join-Path $staged 'Invoke-MaesterContainerJob.ps1')
    $global:ReceiptRunner.Receipt.Publication.Archive | Should -Be 'Failed'
    $global:ReceiptRunner.Receipt.Publication.Latest | Should -Be 'Published'
  }
  It 'terminates on <_> without a successful receipt' -ForEach @('latest-failure','receipt-failure') {
    $global:ReceiptRunner.Mode = $_
    { & (Join-Path $staged 'Invoke-MaesterContainerJob.ps1') } | Should -Throw '*offline*failure*'
    $global:ReceiptRunner.Receipt | Should -BeNullOrEmpty
  }
  It 'returns runtime-only diagnostics before execution metadata and authentication' {
    $env:CONTAINER_APP_JOB_EXECUTION_NAME = $null
    $output = & (Join-Path $staged 'Invoke-MaesterContainerJob.ps1') -ValidateRuntimeOnly
    ($output -join "`n") | Should -Match 'runtime-only'
    $global:ReceiptRunner.Auth | Should -Be 0
    $global:ReceiptRunner.Uploads.Count | Should -Be 0
    $global:ReceiptRunner.Assessments | Should -Be 0
    Should -Invoke Send-MtMail -Times 0 -Exactly
  }
  It 'rejects missing or newline-suffixed execution identity before authentication' -ForEach @($null, "offline-execution`n") {
    $env:CONTAINER_APP_JOB_EXECUTION_NAME = $_
    { & (Join-Path $staged 'Invoke-MaesterContainerJob.ps1') } | Should -Throw '*executionIdentityMissing*'
    $global:ReceiptRunner.Auth | Should -Be 0
  }
  It 'rejects the legacy package lock before authentication' {
    $legacy = $deployableLock | ConvertFrom-Json
    ($legacy.packages | Where-Object name -eq 'Maester').version = '2.3.0'
    try {
      $legacy | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $stagedLock
      { & (Join-Path $staged 'Invoke-MaesterContainerJob.ps1') } | Should -Throw '*assessment.maester300Required*'
      $global:ReceiptRunner.Auth | Should -Be 0
    } finally { $deployableLock | Set-Content -LiteralPath $stagedLock }
  }

}
