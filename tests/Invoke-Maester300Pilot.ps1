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

$root = Join-Path ([IO.Path]::GetTempPath()) ('maester-300-pilot-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $root
$stages = @()
try {
  $candidate = "$root/candidate"
  $null = New-Item -ItemType Directory -Path $candidate
  Copy-Item -LiteralPath "$project/scripts" -Destination $candidate -Recurse
  $lock = Get-Content -LiteralPath "$project/runtime-packages.lock.json" -Raw | ConvertFrom-Json
  $maester = @($lock.packages | Where-Object name -CEQ 'Maester')
  if ($maester.Count -ne 1 -or $maester[0].version -cne '2.3.0') { throw 'Expected the reviewed production rollback pin 2.3.0.' }
  $maester[0].version = '3.0.0'
  $maester[0].sha256 = '56803C2BFE4091DD25F9A3E2BE5B946805DDC8794D08C24C9835B096EF663C10'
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
  if ($LASTEXITCODE -ne 0) { throw 'Candidate bootstrap failed.' }
  $text = $receipt -join "`n"
  $start = $text.IndexOf("{`n")
  if ($start -lt 0) { throw 'Runtime receipt missing.' }
  $identity = $text.Substring($start) | ConvertFrom-Json
  if ($identity.validation -cne 'runtime-only' -or $identity.modules.Maester -cne '3.0.0') {
    throw 'Unexpected candidate runtime receipt.'
  }
  $identity | ConvertTo-Json -Depth 4 | Write-Output

  $modules = "$root/modules"
  & "$runtime/Install-LockedModules.ps1" -LockPath "$runtime/runtime-packages.lock.json" -PackageDirectory "$runtime/packages" -DestinationRoot $modules
  & "$PSHOME/pwsh" -NoLogo -NoProfile -NonInteractive -File "$PSScriptRoot/fixtures/Invoke-Maester300Assessment.ps1" -ModuleRoot $modules -Workspace $root
  if ($LASTEXITCODE -ne 0) { throw 'Candidate assessment fixture failed.' }
}
finally {
  foreach ($path in ($stages + $root)) {
    if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Recurse -Force }
  }
}
