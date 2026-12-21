Describe 'Container Apps Job mail dispatch across replica processes' {
  BeforeAll {
    $runner = Join-Path $PSScriptRoot '../scripts/Invoke-MaesterContainerJob.ps1'
    $source = Get-Content -LiteralPath $runner -Raw
    $ast = [Management.Automation.Language.Parser]::ParseInput($source, [ref]$null, [ref]$null)
    $claimDefinition = $ast.Find({
      param($node)
      $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq 'New-MaesterMailDispatchClaim'
    }, $true).Extent.Text
    $dispatchStart = $source.IndexOf('$publication = [ordered]@{')
    $dispatchEnd = $source.IndexOf('if (-not [string]::IsNullOrWhiteSpace($StorageAccountName))', $dispatchStart)
    $dispatch = $source.Substring($dispatchStart, $dispatchEnd - $dispatchStart)
    $worker = Join-Path $TestDrive 'Replica.ps1'
    $stub = @'
param([string]$State, [string]$ExecutionName, [string]$Fault)
$ErrorActionPreference = 'Stop'
$script:maxRetry = 3
$initialMaxRetry = $script:maxRetry
function Get-MgRequestContext { [CmdletBinding()]param() [pscustomobject]@{ MaxRetry=$script:maxRetry } }
function Set-MgRequestContext { [CmdletBinding()]param([int]$MaxRetry) $script:maxRetry = $MaxRetry }
$storageAccountName = 'offlinestorage'
$MailRecipient = 'recipient@example.invalid'
$maesterOutput = @([pscustomobject]@{ Tests=@(); FailedCount=1 })
function Get-PlainToken { param($ResourceUrl) if ($ResourceUrl -cne 'https://storage.azure.com/') { throw 'Unexpected audience.' }; 'inert-token' }
function Invoke-WebRequest {
  param($Method, $Uri, $Headers, $Body, $ContentType, [switch]$SkipHttpErrorCheck, $MaximumRetryCount, $MaximumRedirection, $ConnectionTimeoutSeconds, $OperationTimeoutSeconds)
  if ($Method -cne 'Put' -or $Uri -cne "https://offlinestorage.blob.core.windows.net/latest/mail-dispatch/container-app-job/$ExecutionName.json" -or
      $Headers['If-None-Match'] -cne '*' -or $Headers.Authorization -cne 'Bearer inert-token' -or
      $MaximumRetryCount -ne 0 -or $MaximumRedirection -ne 0) { throw 'Unexpected storage request.' }
  $path = Join-Path $State "$ExecutionName.claim"
  try {
    $claim = [IO.File]::Open($path, [IO.FileMode]::CreateNew)
    $claim.Dispose()
  } catch [IO.IOException] {
    if (-not [IO.File]::Exists($path)) { throw }
    return [pscustomobject]@{ StatusCode=412; Headers=@{'x-ms-error-code'=@('ConditionNotMet')} }
  }
  if ($Fault -ceq 'claim-response-lost') { throw 'Provider created claim, reply lost.' }
  [pscustomobject]@{ StatusCode=201; Headers=@{} }
}
function Send-MtMail {
  param($MaesterResults, $Recipient, $UserId, $TestResultsUri)
  if ((Get-MgRequestContext).MaxRetry -ne 0 -or $MaesterResults.FailedCount -ne 1 -or $Recipient -cne 'recipient@example.invalid' -or $UserId -cne $Recipient -or $TestResultsUri -ne '') {
    throw 'Unexpected send arguments.'
  }
  Add-Content -LiteralPath (Join-Path $State 'provider.log') -Value $ExecutionName
  if ($Fault -ceq 'send-response-lost') { Write-Error 'Provider accepted POST, reply lost.' -ErrorAction Continue }
}
'@
    $body = @'
try {
  . $dispatchBlock
  $publication.Mail
} catch {
  $_.Exception.Message
  exit 1
} finally {
  if ((Get-MgRequestContext).MaxRetry -ne $initialMaxRetry) { throw 'Graph retry setting leaked outside the dispatch.' }
}
'@
    $fixture = $stub + "`n" + $claimDefinition + "`n" + '$dispatchBlock = {' + "`n" + $dispatch + "}`n" + $body
    Set-Content -LiteralPath $worker -Value $fixture
    $state = New-Item -ItemType Directory -Path (Join-Path $TestDrive 'outside-replica-state')
    $pwsh = Join-Path $PSHOME 'pwsh'
  }

  It 'retains the first claim after an accepted POST loses its reply and allows the next schedule' {
    (& $pwsh -NoProfile -File $worker -State $state.FullName -ExecutionName 'job-100' -Fault 'send-response-lost') |
      Should -BeExactly 'assessment.mailDispatchUnverified'
    $LASTEXITCODE | Should -Be 1
    Test-Path (Join-Path $state 'job-100.claim') | Should -BeTrue
    @(Get-Content (Join-Path $state 'provider.log')) | Should -Be @('job-100')

    (& $pwsh -NoProfile -File $worker -State $state.FullName -ExecutionName 'job-100') |
      Should -BeExactly 'assessment.mailClaimAlreadyExists'
    $LASTEXITCODE | Should -Be 1
    @(Get-Content (Join-Path $state 'provider.log')) | Should -Be @('job-100')

    (& $pwsh -NoProfile -File $worker -State $state.FullName -ExecutionName 'job-101') |
      Should -BeExactly 'UpstreamUnverified'
    $LASTEXITCODE | Should -Be 0
    @(Get-Content (Join-Path $state 'provider.log')) | Should -Be @('job-100','job-101')
  }

  It 'withholds mail after claim creation loses its reply and on replay' {
    (& $pwsh -NoProfile -File $worker -State $state.FullName -ExecutionName 'job-102' -Fault 'claim-response-lost') |
      Should -BeExactly 'assessment.mailClaimUnverified'
    $LASTEXITCODE | Should -Be 1
    Test-Path (Join-Path $state 'job-102.claim') | Should -BeTrue
    (& $pwsh -NoProfile -File $worker -State $state.FullName -ExecutionName 'job-102') |
      Should -BeExactly 'assessment.mailClaimAlreadyExists'
    $LASTEXITCODE | Should -Be 1
    if (Test-Path (Join-Path $state 'provider.log')) {
      Get-Content (Join-Path $state 'provider.log') | Should -Not -Contain 'job-102'
    }
  }
}
