#Requires -Version 7.6
[CmdletBinding()]
param(
  [Parameter(Mandatory)][string]$PackageDirectory
)

$ErrorActionPreference = 'Stop'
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
  $lock = Get-Content -LiteralPath "$project/runtime-packages.lock.json" -Raw | ConvertFrom-Json
  $maester = @($lock.packages | Where-Object name -CEQ 'Maester')
  $expected300Sha = '56803C2BFE4091DD25F9A3E2BE5B946805DDC8794D08C24C9835B096EF663C10'
  if ($maester.Count -ne 1) { throw 'Expected a single Maester entry in runtime-packages.lock.json.' }
  if ($maester[0].version -ceq '3.0.0') {
    if ($maester[0].sha256 -cne $expected300Sha) { throw 'Unexpected Maester 3.0.0 package digest in runtime-packages.lock.json.' }
  }
  elseif ($maester[0].version -ceq '2.3.0') {
    $maester[0].version = '3.0.0'
    $maester[0].sha256 = $expected300Sha
  }
  else {
    throw "Expected Maester 3.0.0 candidate pin or 2.3.0 rollback pin; found '$($maester[0].version)'."
  }
  $lock | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath "$candidate/runtime-packages.lock.json"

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
  $receipt = @(& /bin/sh "$runtime/Start-MaesterContainerJob.sh" nonacr -ValidateRuntimeOnly)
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
