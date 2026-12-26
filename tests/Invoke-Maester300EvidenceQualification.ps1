#Requires -Version 7.6
[CmdletBinding()]
param([Parameter(Mandatory)][string]$PackageDirectory)

$ErrorActionPreference = 'Stop'
$PackageDirectory = (Resolve-Path -LiteralPath $PackageDirectory).Path
$repo = Split-Path $PSScriptRoot -Parent
$root = [IO.Directory]::CreateTempSubdirectory('maester-300-evidence-').FullName
try {
  $staged = "$root/candidate"
  $null = New-Item -ItemType Directory -Path $staged,"$root/engine","$root/modules","$root/home","$root/tmp"
  foreach ($file in 'Invoke-MaesterContainerJob.ps1','Maester.AssessmentEvidence.psm1') {
    Copy-Item -LiteralPath "$repo/scripts/$file" -Destination $staged
  }
  $lock = Get-Content -LiteralPath "$repo/runtime-packages.lock.json" -Raw | ConvertFrom-Json
  $pin = $lock.packages | Where-Object name -CEQ 'Maester'
  if ($pin.version -cne '2.3.0') { throw 'Expected the production rollback pin.' }
  $pin.version = '3.0.0'
  $pin.sha256 = '56803C2BFE4091DD25F9A3E2BE5B946805DDC8794D08C24C9835B096EF663C10'
  $lock | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath "$staged/runtime-packages.lock.json"

  $archive = "$PackageDirectory/powershell-7.6.6-linux-x64.tar.gz"
  if ((Get-FileHash -LiteralPath $archive).Hash -cne 'DDBC4A2D113BBD46D283CFEDCBCD117A70CAEFD7673F41F2B4E0000BADF103BC') {
    throw 'Unexpected PowerShell archive digest.'
  }
  & /usr/bin/tar -xzf $archive --no-same-owner --no-same-permissions -C "$root/engine"
  if ($LASTEXITCODE -ne 0) { throw 'Engine extraction failed.' }
  & /usr/bin/chmod +x "$root/engine/pwsh"
  if ($LASTEXITCODE -ne 0) { throw 'Engine chmod failed.' }

  $launch = @('-i', 'PATH=/usr/bin:/bin', "HOME=$root/home", "TMPDIR=$root/tmp",
    "PSModulePath=${root}/modules:$root/engine/Modules", 'POWERSHELL_TELEMETRY_OPTOUT=1', 'DOTNET_CLI_TELEMETRY_OPTOUT=1',
    "$root/engine/pwsh", '-NoLogo', '-NoProfile', '-NonInteractive', '-File')
  & /usr/bin/env @launch "$repo/scripts/Install-LockedModules.ps1" -LockPath "$staged/runtime-packages.lock.json" -PackageDirectory $PackageDirectory -DestinationRoot "$root/modules"
  if ($LASTEXITCODE -ne 0) { throw 'Locked candidate install failed.' }
  foreach ($scenario in 'WithPester','Profile','MissingPester') {
    if ($scenario -ceq 'MissingPester') { Move-Item -LiteralPath "$root/modules/Pester" -Destination "$root/hidden-pester" }
    & /usr/bin/env @launch "$PSScriptRoot/fixtures/Invoke-Maester300EvidenceFixture.ps1" -Root $root -Scenario $scenario
    if ($LASTEXITCODE -ne 0) { throw "Candidate fixture failed in $scenario." }
  }
}
finally {
  Remove-Item -LiteralPath $root -Recurse -Force
}
