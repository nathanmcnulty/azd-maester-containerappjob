Set-StrictMode -Version Latest

function Get-MaesterLockedVersion {
  [CmdletBinding()]
  param(
    [string]$ProjectRoot,
    [string]$LockPath
  )
  $ErrorActionPreference = 'Stop'
  if ([string]::IsNullOrWhiteSpace($LockPath)) {
    if ([string]::IsNullOrWhiteSpace($ProjectRoot)) {
      $ProjectRoot = Split-Path $PSScriptRoot -Parent
    }
    $LockPath = Join-Path $ProjectRoot 'runtime-packages.lock.json'
  }
  $lock = Get-Content -LiteralPath $LockPath -Raw -ErrorAction Stop | ConvertFrom-Json
  $pin = @($lock.packages | Where-Object name -CEQ 'Maester')
  if ($pin.Count -ne 1 -or $pin[0].version -isnot [string] -or $pin[0].sha256 -isnot [string]) {
    throw 'compatibility.lockInvalid: runtime-packages.lock.json must contain exactly one Maester entry.'
  }
  [pscustomobject]@{
    Version = $pin[0].version
    Sha256  = $pin[0].sha256
  }
}

function Test-CompatibilityFlagTrue {
  param($Value)
  if ($Value -is [bool]) { return $Value }
  if ($Value -is [string]) { return $Value.Trim().Equals('true', [StringComparison]::OrdinalIgnoreCase) }
  return $false
}

function Get-CompatibilityJobEnvMap {
  param([object[]]$JobEnv)
  $map = @{}
  foreach ($entry in @($JobEnv)) {
    if ($null -eq $entry) { continue }
    $name = $null
    $value = $null
    if ($entry -is [Collections.IDictionary]) {
      if ($entry.Contains('name')) { $name = [string]$entry['name'] }
      if ($entry.Contains('value')) { $value = [string]$entry['value'] }
    }
    elseif ($entry.PSObject.Properties['name']) {
      $name = [string]$entry.name
      if ($entry.PSObject.Properties['value']) { $value = [string]$entry.value }
    }
    if (-not [string]::IsNullOrWhiteSpace($name) -and -not [string]::IsNullOrWhiteSpace($value)) {
      $map[$name] = $value
    }
  }
  $map
}

function Assert-MaesterRuntimeCompatibility {
  [CmdletBinding()]
  param(
    [string]$ProjectRoot,
    [string]$LockPath,
    [Parameter(Mandatory)][string]$Stage,
    [Collections.IDictionary]$EnvironmentValues,
    [string]$MailRecipient,
    [bool]$IncludeMailSend = $false,
    [bool]$EnableCustomTests = $false,
    [bool]$EnableApprovedDrift = $false,
    [object[]]$JobEnv,
    [string[]]$JobCommand
  )
  $ErrorActionPreference = 'Stop'
  $locked = Get-MaesterLockedVersion -ProjectRoot $ProjectRoot -LockPath $LockPath
  if ($locked.Version -cne '3.0.0') {
    return
  }

  $blockers = [Collections.Generic.List[string]]::new()
  $jobEnvMap = Get-CompatibilityJobEnvMap -JobEnv $JobEnv

  $hasMailRecipient = -not [string]::IsNullOrWhiteSpace($MailRecipient)
  if (-not $hasMailRecipient -and $null -ne $EnvironmentValues -and $EnvironmentValues.Contains('MAIL_RECIPIENT')) {
    $hasMailRecipient = -not [string]::IsNullOrWhiteSpace([string]$EnvironmentValues['MAIL_RECIPIENT'])
  }
  if (-not $hasMailRecipient -and -not [string]::IsNullOrWhiteSpace($env:MAIL_RECIPIENT)) {
    $hasMailRecipient = $true
  }
  if (-not $hasMailRecipient -and $jobEnvMap.ContainsKey('MAIL_RECIPIENT')) {
    $hasMailRecipient = $true
  }
  if ($hasMailRecipient) {
    $blockers.Add('MAIL_RECIPIENT (inline mail)')
  }

  $hasMailSend = $IncludeMailSend
  if (-not $hasMailSend -and $null -ne $EnvironmentValues -and $EnvironmentValues.Contains('INCLUDE_MAIL_SEND')) {
    $hasMailSend = Test-CompatibilityFlagTrue $EnvironmentValues['INCLUDE_MAIL_SEND']
  }
  if (-not $hasMailSend -and (Test-CompatibilityFlagTrue $env:INCLUDE_MAIL_SEND)) {
    $hasMailSend = $true
  }
  if (-not $hasMailSend -and $jobEnvMap.ContainsKey('INCLUDE_MAIL_SEND') -and (Test-CompatibilityFlagTrue $jobEnvMap['INCLUDE_MAIL_SEND'])) {
    $hasMailSend = $true
  }
  if ($hasMailSend) {
    $blockers.Add('INCLUDE_MAIL_SEND (Mail.Send)')
  }

  $hasCustomTests = $EnableCustomTests
  if (-not $hasCustomTests -and $null -ne $EnvironmentValues -and $EnvironmentValues.Contains('ENABLE_CUSTOM_TESTS')) {
    $hasCustomTests = Test-CompatibilityFlagTrue $EnvironmentValues['ENABLE_CUSTOM_TESTS']
  }
  if (-not $hasCustomTests -and (Test-CompatibilityFlagTrue $env:ENABLE_CUSTOM_TESTS)) {
    $hasCustomTests = $true
  }
  if (-not $hasCustomTests -and $jobEnvMap.ContainsKey('ENABLE_CUSTOM_TESTS') -and (Test-CompatibilityFlagTrue $jobEnvMap['ENABLE_CUSTOM_TESTS'])) {
    $hasCustomTests = $true
  }
  if (-not $hasCustomTests -and $null -ne $JobCommand) {
    foreach ($token in @($JobCommand)) {
      if ([string]$token -match '(?i)(^|\s)-EnableCustomTests(\s|\z)') {
        $hasCustomTests = $true
        break
      }
    }
  }
  if ($hasCustomTests) {
    $blockers.Add('CustomTests')
  }

  $hasApprovedDrift = $EnableApprovedDrift
  if (-not $hasApprovedDrift -and $null -ne $EnvironmentValues -and $EnvironmentValues.Contains('ENABLE_APPROVED_DRIFT')) {
    $hasApprovedDrift = Test-CompatibilityFlagTrue $EnvironmentValues['ENABLE_APPROVED_DRIFT']
  }
  if (-not $hasApprovedDrift -and (Test-CompatibilityFlagTrue $env:ENABLE_APPROVED_DRIFT)) {
    $hasApprovedDrift = $true
  }
  if (-not $hasApprovedDrift -and $jobEnvMap.ContainsKey('ENABLE_APPROVED_DRIFT') -and (Test-CompatibilityFlagTrue $jobEnvMap['ENABLE_APPROVED_DRIFT'])) {
    $hasApprovedDrift = $true
  }
  if (-not $hasApprovedDrift -and $null -ne $JobCommand) {
    foreach ($token in @($JobCommand)) {
      if ([string]$token -match '(?i)(^|\s)-EnableApprovedDrift(\s|\z)') {
        $hasApprovedDrift = $true
        break
      }
    }
  }
  if ($hasApprovedDrift) {
    $blockers.Add('ApprovedDrift')
  }

  if ($blockers.Count -gt 0) {
    throw ("compatibility.v3.incompatibleConfiguration: Maester 3.0.0 does not support $($blockers -join ', ') at stage '$Stage'. " +
      'No ARM, consent, or job activation changes were made. To preserve these supported 2.3.0 features, retain or roll back ' +
      'the Maester entry in runtime-packages.lock.json to 2.3.0 (SHA-256 95F720822D04271F5E15F4665BC017111DC72E17B97E5D0525CB4EC2FF5BD0B0).')
  }
}

Export-ModuleMember -Function Get-MaesterLockedVersion, Assert-MaesterRuntimeCompatibility
