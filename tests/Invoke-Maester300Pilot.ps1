#Requires -Version 7.6
[CmdletBinding()]
param(
  [switch]$EnableMaester300Evidence,
  [Parameter(Mandatory)][string]$PackageDirectory
)

$ErrorActionPreference = 'Stop'
if (-not $EnableMaester300Evidence) { throw 'package.optIn' }
$PackageDirectory = (Resolve-Path -LiteralPath $PackageDirectory).Path
$project = Split-Path $PSScriptRoot -Parent
Import-Module "$project/scripts/Maester-RuntimeFiles.psm1" -Force
. "$project/scripts/Get-MaesterRuntimeBundle.ps1"

$root = [IO.Directory]::CreateTempSubdirectory('maester-300-pilot-').FullName
$stages = @()
try {
  $candidate = "$root/candidate"
  $null = New-Item -ItemType Directory -Path $candidate
  Copy-Item -LiteralPath "$project/scripts" -Destination $candidate -Recurse
  $lock = "$project/review/packaging/candidate.lock.json"
  if ((Get-FileHash -LiteralPath "$project/runtime-packages.lock.json").Hash -ine
      '581f9fee92a73ff7a5897bc276441654538057983dc74fe8a517cc371d1a6705' -or
      (Get-FileHash -LiteralPath $lock).Hash -ine
      '7f153e39568c7da4269f2c091cfd582faa36cd2a11d928c2cca4f2edb75d9ff2') { throw 'package.pin' }
  Copy-Item -LiteralPath $lock -Destination "$candidate/runtime-packages.lock.json"

  $archive = Join-Path $PackageDirectory 'powershell-7.6.6-linux-x64.tar.gz'
  $bundles = foreach ($iteration in 1..2) {
    $stage = New-MaesterRuntimeStaging -ProjectRoot $candidate -PackageDirectory $PackageDirectory -PowerShellArchive $archive
    $stages += $stage.Path
    $bundle = New-MaesterRuntimeBundle -Staging $stage
    if ($iteration -eq 1) {
      if ((Get-FileHash -LiteralPath $bundle.Path).Hash -ine $bundle.Sha256) { throw 'Bundle digest mismatch.' }
      Expand-MaesterRuntimeBundle -ArchivePath $bundle.Path -Destination "$root/runtime"
    }
    Remove-Item -LiteralPath $stage.Path -Recurse -Force
    $bundle
  }
  if ($bundles[0].Sha256 -cne $bundles[1].Sha256) { throw 'Independent bundle builds differ.' }
  Write-Output "Reproduced local private bundle: $($bundles[0].Sha256) ($($bundles[0].Size) bytes)"
  $runtime = "$root/runtime"

  # A deliberately narrow production entry point returns before authentication.
  $receipt = @(& /bin/sh "$runtime/Start-MaesterContainerJob.sh" nonacr -ValidateRuntimeOnly -EnableMaester300Evidence)
  if ($LASTEXITCODE -ne 0) { throw "Candidate runtime-only bootstrap failed (exit $LASTEXITCODE)." }
  $text = $receipt -join "`n"
  $start = $text.IndexOf("{`n")
  if ($start -lt 0) { throw "Runtime receipt missing from bootstrap output: $text" }
  $identity = $text.Substring($start) | ConvertFrom-Json
  if ($identity.validation -cne 'runtime-only' -or $identity.modules.Maester -cne '3.0.0') {
    throw "Unexpected candidate runtime receipt: $text"
  }
  $identity | ConvertTo-Json -Depth 4 | Write-Output

  # Execute the engine from the unpacked bundle after rechecking its pinned archive.
  $bundledArchive = "$runtime/powershell-7.6.6-linux-x64.tar.gz"
  $archiveHash = (Get-FileHash -LiteralPath $bundledArchive -Algorithm SHA256).Hash
  if ($archiveHash -cne 'DDBC4A2D113BBD46D283CFEDCBCD117A70CAEFD7673F41F2B4E0000BADF103BC') {
    throw "Bundled PowerShell archive SHA-256 mismatch: $archiveHash"
  }
  Write-Output "Verified assessment PowerShell archive SHA-256: $archiveHash"
  $engineRoot = "$root/engine"
  $engine = "$engineRoot/pwsh"
  $modules = "$root/modules"
  $null = New-Item -ItemType Directory -Path $engineRoot,$modules
  & /usr/bin/tar --extract --gzip --no-same-owner --no-same-permissions --file $bundledArchive --directory $engineRoot
  if ($LASTEXITCODE -ne 0) { throw "Bundled engine extraction failed (exit $LASTEXITCODE)." }
  & /usr/bin/chmod +x $engine
  if ($LASTEXITCODE -ne 0) { throw "Could not make bundled engine executable (exit $LASTEXITCODE)." }

  foreach ($scenario in 'Mixed','MissingPester') {
    $workspace = "$root/$scenario"
    $null = New-Item -ItemType Directory -Path @("$workspace/home","$workspace/cache","$workspace/config","$workspace/data","$workspace/state","$workspace/runtime","$workspace/tmp")
    $environment = @(
      '-i', 'PATH=/usr/bin:/bin', "HOME=$workspace/home", "XDG_CACHE_HOME=$workspace/cache",
      "XDG_CONFIG_HOME=$workspace/config", "XDG_DATA_HOME=$workspace/data", "XDG_STATE_HOME=$workspace/state",
      "XDG_RUNTIME_DIR=$workspace/runtime", "TMPDIR=$workspace/tmp",
      "PSModulePath=${modules}:$engineRoot/Modules", 'POWERSHELL_TELEMETRY_OPTOUT=1', 'DOTNET_CLI_TELEMETRY_OPTOUT=1'
    )
    $launch = @($engine, '-NoLogo', '-NoProfile', '-NonInteractive', '-File')
    if ($scenario -ceq 'Mixed') {
      & /usr/bin/env @environment @launch "$runtime/Install-LockedModules.ps1" -LockPath "$runtime/runtime-packages.lock.json" -PackageDirectory "$runtime/packages" -DestinationRoot $modules
      if ($LASTEXITCODE -ne 0) { throw "Candidate module installation failed (exit $LASTEXITCODE)." }
    }
    else {
      Move-Item -LiteralPath "$modules/Pester" -Destination "$root/undiscoverable-pester"
    }
    & /usr/bin/env @environment @launch "$PSScriptRoot/fixtures/Invoke-Maester300Assessment.ps1" -Engine $engine -ModuleRoot $modules -Workspace $workspace -Scenario $scenario
    if ($LASTEXITCODE -ne 0) { throw "Candidate assessment fixture $scenario failed (exit $LASTEXITCODE)." }
  }
}
finally {
  foreach ($path in ($stages + $root)) {
    if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Recurse -Force }
  }
}
