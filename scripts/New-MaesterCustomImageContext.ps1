#Requires -Version 7.6
[CmdletBinding()]
param(
  [Parameter(Mandatory)][string]$PackageRoot,
  [Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{64}\z')][string]$ManifestSha256,
  [Parameter(Mandatory)][ValidatePattern('^[a-z0-9.-]+(?::[0-9]+)?/[a-z0-9_./-]+@sha256:[0-9a-f]{64}\z')][string]$BaseImage,
  [Parameter(Mandatory)][string]$Destination
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Maester.CustomTests.psm1') -Force
$package = Read-MaesterCustomPackage -PackageRoot $PackageRoot -ManifestSha256 $ManifestSha256
if ($package.Manifest.PermissionGaps.Count) { throw 'custom.unresolvedPermissions' }

$destinationPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Destination)
$parent = [IO.Path]::GetDirectoryName($destinationPath)
if (-not [IO.Directory]::Exists($parent) -or (Test-Path -LiteralPath $destinationPath)) { throw 'custom.invalidContextDestination' }
$staging = Join-Path $parent ('.maester-image-' + [guid]::NewGuid().ToString('N'))
$null = [IO.Directory]::CreateDirectory($staging, [IO.UnixFileMode]'UserRead,UserWrite,UserExecute')
try {
  [IO.File]::WriteAllBytes((Join-Path $staging 'manifest.json'), $package.ManifestBytes)
  [IO.File]::WriteAllBytes((Join-Path $staging 'package.zip'), $package.ArchiveBytes)
  $command = @('/bin/sh','/opt/maester/Start-MaesterContainerJob.sh','acr','-EnableCustomTests',$ManifestSha256)
  $commandJson = ConvertTo-Json -InputObject $command -Compress
  @"
FROM $BaseImage
COPY --chmod=0444 manifest.json package.zip /opt/maester/custom-package/
CMD $commandJson
"@ | Set-Content -LiteralPath (Join-Path $staging 'Dockerfile') -Encoding utf8
  [IO.Directory]::Move($staging, $destinationPath)
} finally {
  if ([IO.Directory]::Exists($staging)) { [IO.Directory]::Delete($staging, $true) }
}
[pscustomobject]@{ Context = $destinationPath; BaseImage = $BaseImage; ManifestSha256 = $ManifestSha256; JobCommand = $command }
