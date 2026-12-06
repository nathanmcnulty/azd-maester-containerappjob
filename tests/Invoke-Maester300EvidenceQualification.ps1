#Requires -Version 7.6
[CmdletBinding()]
param(
  [string]$PackageDirectory,
  [switch]$UseInstalledModules
)

$ErrorActionPreference = 'Stop'
if (-not $UseInstalledModules -and [string]::IsNullOrWhiteSpace($PackageDirectory)) {
  throw 'Pass -PackageDirectory or -UseInstalledModules.'
}
if ($PackageDirectory) { $PackageDirectory = (Resolve-Path -LiteralPath $PackageDirectory).Path }
$repo = Split-Path $PSScriptRoot -Parent
$root = [IO.Directory]::CreateTempSubdirectory('maester-300-evidence-').FullName
try {
  $staged = "$root/candidate"
  $null = New-Item -ItemType Directory -Path $staged,"$root/engine","$root/modules","$root/home","$root/tmp"
  foreach ($file in 'Invoke-MaesterContainerJob.ps1','Maester.AssessmentEvidence.psm1') {
    Copy-Item -LiteralPath "$repo/scripts/$file" -Destination $staged
  }
  $lock = Get-Content -LiteralPath "$repo/runtime-packages.lock.json" -Raw | ConvertFrom-Json
  $pin = @($lock.packages | Where-Object name -CEQ 'Maester')
  $expected300Sha = '56803C2BFE4091DD25F9A3E2BE5B946805DDC8794D08C24C9835B096EF663C10'
  if ($pin.Count -ne 1) { throw 'Expected a single Maester entry in runtime-packages.lock.json.' }
  if ($pin[0].version -ceq '3.0.0') {
    if ($pin[0].sha256 -cne $expected300Sha) { throw 'Unexpected Maester 3.0.0 package digest in runtime-packages.lock.json.' }
  }
  elseif ($pin[0].version -ceq '2.3.0') {
    if ($UseInstalledModules -and -not (Test-Path -LiteralPath '/usr/local/share/powershell/Modules/Maester/3.0.0' -PathType Container)) {
      Write-Output 'Skipping Maester 3.0.0 installed-module qualification: image is locked to Maester 2.3.0.'
      return
    }
    $pin[0].version = '3.0.0'
    $pin[0].sha256 = $expected300Sha
  }
  else {
    throw "Expected Maester 3.0.0 candidate pin or 2.3.0 rollback pin; found '$($pin[0].version)'."
  }
  $lock | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath "$staged/runtime-packages.lock.json"

  if ($UseInstalledModules) {
    $installedRoot = '/usr/local/share/powershell/Modules'
    foreach ($package in $lock.packages) {
      $sourceDir = Join-Path $installedRoot "$($package.name)/$($package.version)"
      $targetParent = Join-Path "$root/modules" $package.name
      $null = New-Item -ItemType Directory -Path $targetParent -Force
      Copy-Item -LiteralPath $sourceDir -Destination $targetParent -Recurse
    }
    $engineBin = '/opt/microsoft/powershell/7/pwsh'
    $engineModules = '/opt/microsoft/powershell/7/Modules'
    $launch = @('-i', 'PATH=/usr/bin:/bin', "HOME=$root/home", "TMPDIR=$root/tmp",
      "PSModulePath=${root}/modules:$engineModules", 'POWERSHELL_TELEMETRY_OPTOUT=1', 'DOTNET_CLI_TELEMETRY_OPTOUT=1',
      $engineBin, '-NoLogo', '-NoProfile', '-NonInteractive', '-File')
  }
  else {
    $archive = "$PackageDirectory/powershell-7.6.6-linux-x64.tar.gz"
    if ((Get-FileHash -LiteralPath $archive).Hash -cne 'DDBC4A2D113BBD46D283CFEDCBCD117A70CAEFD7673F41F2B4E0000BADF103BC') {
      throw 'Unexpected PowerShell archive digest.'
    }
    & /usr/bin/tar -xzf $archive --no-same-owner --no-same-permissions -C "$root/engine"
    if ($LASTEXITCODE -ne 0) { throw 'Engine extraction failed.' }
    & /usr/bin/chmod +x "$root/engine/pwsh"
    if ($LASTEXITCODE -ne 0) { throw 'Engine chmod failed.' }

    $engineBin = "$root/engine/pwsh"
    $launch = @('-i', 'PATH=/usr/bin:/bin', "HOME=$root/home", "TMPDIR=$root/tmp",
      "PSModulePath=${root}/modules:$root/engine/Modules", 'POWERSHELL_TELEMETRY_OPTOUT=1', 'DOTNET_CLI_TELEMETRY_OPTOUT=1',
      $engineBin, '-NoLogo', '-NoProfile', '-NonInteractive', '-File')
    & /usr/bin/env @launch "$repo/scripts/Install-LockedModules.ps1" -LockPath "$staged/runtime-packages.lock.json" -PackageDirectory $PackageDirectory -DestinationRoot "$root/modules"
    if ($LASTEXITCODE -ne 0) { throw 'Locked candidate install failed.' }
  }
  foreach ($scenario in 'WithPester','MissingPester') {
    if ($scenario -ceq 'MissingPester') { Move-Item -LiteralPath "$root/modules/Pester" -Destination "$root/hidden-pester" }
    & /usr/bin/env @launch "$PSScriptRoot/fixtures/Invoke-Maester300EvidenceFixture.ps1" -Root $root -Scenario $scenario -EnginePath $engineBin
    if ($LASTEXITCODE -ne 0) { throw "Candidate fixture failed in $scenario." }
  }
}
finally {
  Remove-Item -LiteralPath $root -Recurse -Force
}
