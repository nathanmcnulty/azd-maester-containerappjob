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

function Test-CompatibilityFlagExplicitFalseOrEmpty {
  param($Value)
  if ($null -eq $Value) { return $true }
  if ($Value -is [bool]) { return (-not $Value) }
  if ($Value -is [string]) {
    $trimmed = $Value.Trim()
    return ($trimmed -eq '' -or $trimmed.Equals('false', [StringComparison]::OrdinalIgnoreCase))
  }
  return $false
}

function Get-CompatibilityProperty {
  param($Object, [string]$Name)
  if ($null -eq $Object) { return @{ Found = $false; Value = $null } }
  if ($Object -is [Collections.IDictionary]) {
    foreach ($k in $Object.Keys) {
      if ([string]$k -ieq $Name) {
        return @{ Found = $true; Value = $Object[$k] }
      }
    }
    return @{ Found = $false; Value = $null }
  }
  $prop = $Object.PSObject.Properties | Where-Object { $_.Name -ieq $Name } | Select-Object -First 1
  if ($null -ne $prop) {
    return @{ Found = $true; Value = $prop.Value }
  }
  return @{ Found = $false; Value = $null }
}

function Test-CompatibilityObjectLike {
  param($Value)
  if ($null -eq $Value) { return $false }
  if ($Value -is [Collections.IDictionary]) { return $true }
  if ($Value -is [string] -or $Value -is [ValueType] -or $Value -is [Array]) { return $false }
  if ($Value -is [Collections.IEnumerable]) { return $false }
  return $true
}

function Test-CompatibilitySequence {
  param($Value)
  if ($null -eq $Value) { return $false }
  if ($Value -is [string] -or $Value -is [Collections.IDictionary]) { return $false }
  return ($Value -is [Collections.IEnumerable])
}

function Get-CompatibilityTargetContainers {
  param(
    [Parameter(Mandatory)]$TargetJob,
    [Parameter(Mandatory)][string]$Stage
  )

  $idProp = Get-CompatibilityProperty -Object $TargetJob -Name 'Id'
  $nameProp = Get-CompatibilityProperty -Object $TargetJob -Name 'Name'
  $jobLabel = if ($idProp.Found -and -not [string]::IsNullOrWhiteSpace([string]$idProp.Value)) {
    [string]$idProp.Value
  }
  elseif ($nameProp.Found -and -not [string]::IsNullOrWhiteSpace([string]$nameProp.Value)) {
    [string]$nameProp.Value
  }
  else {
    'unknown-job'
  }

  $hasContainers = $false
  $rawContainers = $null
  $invHasProp = Get-CompatibilityProperty -Object $TargetJob -Name 'HasContainers'
  $invContainersProp = Get-CompatibilityProperty -Object $TargetJob -Name 'Containers'
  if ($invHasProp.Found -or $invContainersProp.Found) {
    $hasContainers = if ($invHasProp.Found) { [bool]$invHasProp.Value } else { $true }
    $rawContainers = $invContainersProp.Value
  }
  else {
    $propsProp = Get-CompatibilityProperty -Object $TargetJob -Name 'properties'
    if ($propsProp.Found -and (Test-CompatibilityObjectLike $propsProp.Value)) {
      $templateProp = Get-CompatibilityProperty -Object $propsProp.Value -Name 'template'
      if ($templateProp.Found -and (Test-CompatibilityObjectLike $templateProp.Value)) {
        $containersProp = Get-CompatibilityProperty -Object $templateProp.Value -Name 'containers'
        if ($containersProp.Found) {
          $hasContainers = $true
          $rawContainers = $containersProp.Value
        }
      }
    }
  }

  if (-not $hasContainers -or $null -eq $rawContainers) {
    throw "compatibility.v3.incompleteInventory: Target Container App Job '$jobLabel' is missing its container template list at stage '$Stage'. No ARM, consent, or job activation changes were made."
  }
  if (-not (Test-CompatibilitySequence $rawContainers)) {
    throw "compatibility.v3.incompleteInventory: Target Container App Job '$jobLabel' has a malformed container list at stage '$Stage'. No ARM, consent, or job activation changes were made."
  }

  $containers = [Collections.Generic.List[object]]::new()
  foreach ($item in $rawContainers) {
    if (-not (Test-CompatibilityObjectLike $item)) {
      throw "compatibility.v3.incompleteInventory: Target Container App Job '$jobLabel' has a malformed container entry at stage '$Stage'. No ARM, consent, or job activation changes were made."
    }
    $containers.Add($item)
  }
  if ($containers.Count -eq 0) {
    throw "compatibility.v3.incompleteInventory: Target Container App Job '$jobLabel' has an empty container list at stage '$Stage'. No ARM, consent, or job activation changes were made."
  }

  return [pscustomobject]@{
    JobLabel   = $jobLabel
    Containers = @($containers)
  }
}

function Add-CompatibilityBlockerUnique {
  param(
    [Parameter(Mandatory)][AllowEmptyCollection()][Collections.Generic.List[string]]$Blockers,
    [Parameter(Mandatory)][string]$Message
  )
  if (-not $Blockers.Contains($Message)) {
    $Blockers.Add($Message)
  }
}

function Add-CompatibilityEnvBlockers {
  param(
    [Parameter(Mandatory)][AllowEmptyCollection()][Collections.Generic.List[string]]$Blockers,
    [AllowNull()]$EnvEntries,
    [string]$ContextLabel,
    [Parameter(Mandatory)][string]$Stage
  )
  if ($null -eq $EnvEntries) { return }
  if (-not (Test-CompatibilitySequence $EnvEntries)) {
    $where = if ($ContextLabel) { " on $ContextLabel" } else { '' }
    throw "compatibility.v3.incompleteInventory: Malformed container env list$where at stage '$Stage'. No ARM, consent, or job activation changes were made."
  }

  $featureMap = @{
    'MAIL_RECIPIENT'        = @{ Label = 'MAIL_RECIPIENT (inline mail)'; Kind = 'string' }
    'INCLUDE_MAIL_SEND'     = @{ Label = 'INCLUDE_MAIL_SEND (Mail.Send)'; Kind = 'bool' }
    'ENABLE_CUSTOM_TESTS'   = @{ Label = 'ENABLE_CUSTOM_TESTS (CustomTests)'; Kind = 'bool' }
    'ENABLE_APPROVED_DRIFT' = @{ Label = 'ENABLE_APPROVED_DRIFT (ApprovedDrift)'; Kind = 'bool' }
  }

  $suffix = if ($ContextLabel) { " on $ContextLabel" } else { '' }
  foreach ($entry in $EnvEntries) {
    if ($null -eq $entry) { continue }
    if (-not (Test-CompatibilityObjectLike $entry)) {
      throw "compatibility.v3.incompleteInventory: Malformed container env entry$suffix at stage '$Stage'. No ARM, consent, or job activation changes were made."
    }
    $nameProp = Get-CompatibilityProperty -Object $entry -Name 'name'
    $name = if ($nameProp.Found -and $null -ne $nameProp.Value) { ([string]$nameProp.Value).Trim() } else { '' }
    if ([string]::IsNullOrWhiteSpace($name)) { continue }
    $upperName = $name.ToUpperInvariant()
    if (-not $featureMap.ContainsKey($upperName)) { continue }

    $feature = $featureMap[$upperName]
    $secretRefProp = Get-CompatibilityProperty -Object $entry -Name 'secretRef'
    if ($secretRefProp.Found -and $null -ne $secretRefProp.Value -and -not [string]::IsNullOrWhiteSpace([string]$secretRefProp.Value)) {
      # Never resolve or log the secretRef name or secret value.
      Add-CompatibilityBlockerUnique -Blockers $Blockers -Message "$($feature.Label)$suffix (unverifiable secretRef)"
      continue
    }

    $valueProp = Get-CompatibilityProperty -Object $entry -Name 'value'
    if (-not $valueProp.Found -or $null -eq $valueProp.Value) { continue }

    if ($feature.Kind -eq 'string') {
      if (-not [string]::IsNullOrWhiteSpace([string]$valueProp.Value)) {
        Add-CompatibilityBlockerUnique -Blockers $Blockers -Message "$($feature.Label)$suffix"
      }
    }
    else {
      if (-not (Test-CompatibilityFlagExplicitFalseOrEmpty -Value $valueProp.Value)) {
        Add-CompatibilityBlockerUnique -Blockers $Blockers -Message "$($feature.Label)$suffix"
      }
    }
  }
}

function Add-CompatibilitySwitchBlockers {
  param(
    [Parameter(Mandatory)][AllowEmptyCollection()][Collections.Generic.List[string]]$Blockers,
    [AllowNull()]$Tokens,
    [string]$ContextLabel,
    [Parameter(Mandatory)][string]$SourceName,
    [Parameter(Mandatory)][string]$Stage
  )
  if ($null -eq $Tokens) { return }
  if (-not (Test-CompatibilitySequence $Tokens)) {
    $where = if ($ContextLabel) { " on $ContextLabel" } else { '' }
    throw "compatibility.v3.incompleteInventory: Malformed container $SourceName list$where at stage '$Stage'. No ARM, consent, or job activation changes were made."
  }

  $switches = @(
    @{ Name = 'EnableCustomTests'; MinPrefix = 'EnableC'; Label = 'ENABLE_CUSTOM_TESTS (CustomTests)' }
    @{ Name = 'EnableApprovedDrift'; MinPrefix = 'EnableA'; Label = 'ENABLE_APPROVED_DRIFT (ApprovedDrift)' }
  )
  $suffix = if ($ContextLabel) { " on $ContextLabel" } else { '' }
  # Match single- or double-dash PowerShell parameter prefixes (-, --, U+2013,
  # U+2014, U+2015, as bound by pwsh -File) and unambiguous switch prefixes
  # without evaluating command expressions.
  $pattern = '(?i)(?:^|[\s"''`;&|(])[\-\u2013\u2014\u2015]{1,2}([A-Za-z][A-Za-z0-9_]*)(?::([^\s"''`;&|)]*))?(?=$|[\s"''`;&|)])'

  foreach ($token in $Tokens) {
    if ($null -eq $token) { continue }
    if ($token -is [Collections.IDictionary] -or (($token -is [Collections.IEnumerable]) -and -not ($token -is [string]))) {
      throw "compatibility.v3.incompleteInventory: Malformed container $SourceName entry$suffix at stage '$Stage'. No ARM, consent, or job activation changes were made."
    }
    $text = [string]$token
    if ([string]::IsNullOrWhiteSpace($text)) { continue }

    foreach ($match in [regex]::Matches($text, $pattern)) {
      $paramName = $match.Groups[1].Value
      foreach ($sw in $switches) {
        if ($paramName.Length -lt $sw.MinPrefix.Length -or
            $paramName.Length -gt $sw.Name.Length -or
            -not $sw.Name.StartsWith($paramName, [StringComparison]::OrdinalIgnoreCase)) {
          continue
        }
        if (-not $match.Groups[2].Success) {
          # Bare switch enables the feature.
          Add-CompatibilityBlockerUnique -Blockers $Blockers -Message "$($sw.Label)$suffix ($SourceName)"
          continue
        }
        $argVal = $match.Groups[2].Value
        if ($argVal -ieq '$false' -or $argVal -ieq 'false') {
          continue
        }
        if ($argVal -ieq '$true' -or $argVal -ieq 'true') {
          Add-CompatibilityBlockerUnique -Blockers $Blockers -Message "$($sw.Label)$suffix ($SourceName)"
          continue
        }
        # Indeterminate expression on a recognized feature switch blocks without evaluation.
        Add-CompatibilityBlockerUnique -Blockers $Blockers -Message "$($sw.Label)$suffix ($SourceName indeterminate expression)"
      }
    }
  }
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
    [string[]]$JobCommand,
    [object]$TargetJob
  )
  $ErrorActionPreference = 'Stop'
  $locked = Get-MaesterLockedVersion -ProjectRoot $ProjectRoot -LockPath $LockPath
  if ($locked.Version -cne '3.0.0') {
    return
  }

  $blockers = [Collections.Generic.List[string]]::new()

  $hasMailRecipient = -not [string]::IsNullOrWhiteSpace($MailRecipient)
  if (-not $hasMailRecipient -and $null -ne $EnvironmentValues -and $EnvironmentValues.Contains('MAIL_RECIPIENT')) {
    $hasMailRecipient = -not [string]::IsNullOrWhiteSpace([string]$EnvironmentValues['MAIL_RECIPIENT'])
  }
  if (-not $hasMailRecipient -and -not [string]::IsNullOrWhiteSpace($env:MAIL_RECIPIENT)) {
    $hasMailRecipient = $true
  }
  if ($hasMailRecipient) {
    Add-CompatibilityBlockerUnique -Blockers $blockers -Message 'MAIL_RECIPIENT (inline mail)'
  }

  $hasMailSend = $IncludeMailSend
  if (-not $hasMailSend -and $null -ne $EnvironmentValues -and $EnvironmentValues.Contains('INCLUDE_MAIL_SEND')) {
    $hasMailSend = -not (Test-CompatibilityFlagExplicitFalseOrEmpty $EnvironmentValues['INCLUDE_MAIL_SEND'])
  }
  if (-not $hasMailSend -and -not (Test-CompatibilityFlagExplicitFalseOrEmpty $env:INCLUDE_MAIL_SEND)) {
    $hasMailSend = $true
  }
  if ($hasMailSend) {
    Add-CompatibilityBlockerUnique -Blockers $blockers -Message 'INCLUDE_MAIL_SEND (Mail.Send)'
  }

  $hasCustomTests = $EnableCustomTests
  if (-not $hasCustomTests -and $null -ne $EnvironmentValues -and $EnvironmentValues.Contains('ENABLE_CUSTOM_TESTS')) {
    $hasCustomTests = -not (Test-CompatibilityFlagExplicitFalseOrEmpty $EnvironmentValues['ENABLE_CUSTOM_TESTS'])
  }
  if (-not $hasCustomTests -and -not (Test-CompatibilityFlagExplicitFalseOrEmpty $env:ENABLE_CUSTOM_TESTS)) {
    $hasCustomTests = $true
  }
  if ($hasCustomTests) {
    Add-CompatibilityBlockerUnique -Blockers $blockers -Message 'ENABLE_CUSTOM_TESTS (CustomTests)'
  }

  $hasApprovedDrift = $EnableApprovedDrift
  if (-not $hasApprovedDrift -and $null -ne $EnvironmentValues -and $EnvironmentValues.Contains('ENABLE_APPROVED_DRIFT')) {
    $hasApprovedDrift = -not (Test-CompatibilityFlagExplicitFalseOrEmpty $EnvironmentValues['ENABLE_APPROVED_DRIFT'])
  }
  if (-not $hasApprovedDrift -and -not (Test-CompatibilityFlagExplicitFalseOrEmpty $env:ENABLE_APPROVED_DRIFT)) {
    $hasApprovedDrift = $true
  }
  if ($hasApprovedDrift) {
    Add-CompatibilityBlockerUnique -Blockers $blockers -Message 'ENABLE_APPROVED_DRIFT (ApprovedDrift)'
  }

  if ($PSBoundParameters.ContainsKey('TargetJob') -and $null -ne $TargetJob) {
    $targetInfo = Get-CompatibilityTargetContainers -TargetJob $TargetJob -Stage $Stage
    for ($i = 0; $i -lt $targetInfo.Containers.Count; $i++) {
      $container = $targetInfo.Containers[$i]
      $cNameProp = Get-CompatibilityProperty -Object $container -Name 'name'
      $cName = if ($cNameProp.Found -and -not [string]::IsNullOrWhiteSpace([string]$cNameProp.Value)) {
        [string]$cNameProp.Value
      }
      else {
        "containers[$i]"
      }
      $contextLabel = "job '$($targetInfo.JobLabel)' container '$cName'"

      $envProp = Get-CompatibilityProperty -Object $container -Name 'env'
      if ($envProp.Found -and $null -ne $envProp.Value) {
        Add-CompatibilityEnvBlockers -Blockers $blockers -EnvEntries $envProp.Value -ContextLabel $contextLabel -Stage $Stage
      }
      $cmdProp = Get-CompatibilityProperty -Object $container -Name 'command'
      if ($cmdProp.Found -and $null -ne $cmdProp.Value) {
        Add-CompatibilitySwitchBlockers -Blockers $blockers -Tokens $cmdProp.Value -ContextLabel $contextLabel -SourceName 'command' -Stage $Stage
      }
      $argsProp = Get-CompatibilityProperty -Object $container -Name 'args'
      if ($argsProp.Found -and $null -ne $argsProp.Value) {
        Add-CompatibilitySwitchBlockers -Blockers $blockers -Tokens $argsProp.Value -ContextLabel $contextLabel -SourceName 'args' -Stage $Stage
      }
    }
  }
  else {
    if ($null -ne $JobEnv) {
      Add-CompatibilityEnvBlockers -Blockers $blockers -EnvEntries $JobEnv -ContextLabel '' -Stage $Stage
    }
    if ($null -ne $JobCommand) {
      Add-CompatibilitySwitchBlockers -Blockers $blockers -Tokens $JobCommand -ContextLabel '' -SourceName 'command' -Stage $Stage
    }
  }

  if ($blockers.Count -gt 0) {
    throw ("compatibility.v3.incompatibleConfiguration: Maester 3.0.0 does not support $($blockers -join ', ') at stage '$Stage'. " +
      'No ARM, consent, or job activation changes were made. To preserve these supported 2.3.0 features, retain or roll back ' +
      'the Maester entry in runtime-packages.lock.json to 2.3.0 (SHA-256 95F720822D04271F5E15F4665BC017111DC72E17B97E5D0525CB4EC2FF5BD0B0).')
  }
}

Export-ModuleMember -Function Get-MaesterLockedVersion, Assert-MaesterRuntimeCompatibility
