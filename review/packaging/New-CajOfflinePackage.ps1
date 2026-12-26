#Requires -Version 7.6
# Prepare or independently rebuild two offline import checks. Never publish.
[CmdletBinding(DefaultParameterSetName='Prepare')]
param(
  [switch]$EnableMaester300Evidence,
  [Parameter(Mandatory)][string]$CandidateLock,
  [Parameter(Mandatory)][string]$PackageDirectory,
  [Parameter(Mandatory,ParameterSetName='Prepare')][string]$OutputDirectory,
  [Parameter(Mandatory,ParameterSetName='Verify')][string]$VerifyDirectory,
  [Parameter(Mandatory,ParameterSetName='Verify')][string]$ExpectedManifestSha256
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (-not $EnableMaester300Evidence) { throw 'package.optIn' }
if (-not $IsLinux -or $PSVersionTable.PSVersion.ToString() -cne '7.6.6' -or
    [Environment]::Version.Major -ne 10 -or [Runtime.InteropServices.RuntimeInformation]::ProcessArchitecture -ne 'X64') {
  throw 'package.engine'
}
$repo = [IO.Path]::GetFullPath("$PSScriptRoot/../..")
$lockPin = '7f153e39568c7da4269f2c091cfd582faa36cd2a11d928c2cca4f2edb75d9ff2'
$sourcePin = '940114a2fd7ede9e847a4dec68d32a9495eb826f1df20c5b1158c9bed8e80bd6'
$archive = 'powershell-7.6.6-linux-x64.tar.gz'
$enginePin = 'ddbc4a2d113bbd46d283cfedcbcd117a70caefd7673f41f2b4e0000badf103bc'
function Get-RegularDigest([string]$Path) {
  $file = Get-Item -LiteralPath $Path -Force
  if ($file -isnot [IO.FileInfo] -or $file.LinkType -or $file.Length -lt 1) { throw 'package.file' }
  (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
}
function Assert-Pin([string]$Path,[string]$Pin) {
  if (-not [object]::Equals((Get-RegularDigest $Path),$Pin)) { throw "package.pin/$([IO.Path]::GetFileName($Path))" }
}
function Replace-Once([string]$Text,[string]$Old,[string]$New) {
  $first = $Text.IndexOf($Old,[StringComparison]::Ordinal)
  if ($first -lt 0 -or $Text.LastIndexOf($Old,[StringComparison]::Ordinal) -ne $first) { throw 'package.sourceShape' }
  $Text.Replace($Old,$New)
}

Assert-Pin $CandidateLock $lockPin
Assert-Pin "$PSScriptRoot/candidate.lock.json" $lockPin
Assert-Pin "$PSScriptRoot/source.sha256" $sourcePin
$source = @{}
foreach ($line in Get-Content -LiteralPath "$PSScriptRoot/source.sha256") {
  $pin,$relative = $line -split '  ',2
  Assert-Pin "$repo/$relative" $pin
  $source.Add($relative,$pin)
}
$lock = Get-Content -LiteralPath "$PSScriptRoot/candidate.lock.json" -Raw | ConvertFrom-Json
$inputs = [IO.Path]::GetFullPath((Get-Item -LiteralPath $PackageDirectory).FullName)
Assert-Pin "$inputs/$archive" $enginePin
foreach ($item in $lock.packages) {
  Assert-Pin "$inputs/$($item.name).$($item.version).nupkg" $item.sha256.ToLowerInvariant()
}

$verify = $PSCmdlet.ParameterSetName -ceq 'Verify'
if ($verify) {
  $output = (Get-Item -LiteralPath $VerifyDirectory -Force)
  if ($output -isnot [IO.DirectoryInfo] -or $output.LinkType) { throw 'package.directory' }
  $destination = $output.FullName
  Assert-Pin "$destination/manifest.json" $ExpectedManifestSha256
} else {
  $destination = [IO.Path]::GetFullPath($OutputDirectory)
  if (Test-Path -LiteralPath $destination) { throw 'package.outputExists' }
}
Import-Module "$repo/scripts/Maester-RuntimeFiles.psm1" -Scope Local
$work = [IO.Directory]::CreateTempSubdirectory('caj-local-').FullName
$stage = $null
$acrStage = $null
try {
  $root = "$work/source"
  $out = "$work/sealed"
  $null = New-Item -ItemType Directory -Path "$root/scripts",$out
  foreach ($relative in $source.Keys) {
    if ($relative -cmatch '^scripts/[^/]+$') {
      [IO.File]::Copy("$repo/$relative","$root/$relative")
      Assert-Pin "$root/$relative" $source[$relative]
    }
  }
  [IO.File]::Copy("$PSScriptRoot/candidate.lock.json","$root/runtime-packages.lock.json")
  Assert-Pin "$root/runtime-packages.lock.json" $lockPin

  # Generate only runtime-validation entry points. Pin the entire lock before
  # even the first module extraction. The normal launcher stays unchanged.
  $inner = [IO.File]::ReadAllText("$root/scripts/Start-MaesterContainerJob.sh")
  $guard = @'
[ "$#" -eq 3 ] && [ "$1" = '@MODE@' ] && [ "$2" = '-ValidateRuntimeOnly' ] && [ "$3" = '-EnableMaester300Evidence' ] || { echo 'package.command' >&2; exit 2; }
base=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
printf '%s  %s\n' '@LOCK@' "$base/runtime-packages.lock.json" | sha256sum --check --strict - >/dev/null
'@
  function Set-CheckLauncher([string]$Mode,[string]$Path) {
    $prefix = $guard.Replace('@LOCK@',$lockPin).Replace('@MODE@',$Mode)
    [IO.File]::WriteAllText($Path,(Replace-Once $inner 'set -eu' ("set -eu`n" + $prefix)))
  }
  # The private runner uses the real import path but has no post-validation
  # entry point. Direct pwsh invocation must also fail without both switches.
  $runnerPath = "$root/scripts/Invoke-MaesterContainerJob.ps1"
  $runner = [IO.File]::ReadAllText($runnerPath)
  $start = $runner.IndexOf('# Defense in depth for direct invocation',[StringComparison]::Ordinal)
  $end = $runner.IndexOf("if (`$EnableCaddyViewerProjection) {`n  `$viewerScripts =",[StringComparison]::Ordinal)
  if ($start -lt 1 -or $end -le $start -or $runner.IndexOf('if ($ValidateRuntimeOnly) {',[StringComparison]::Ordinal) -ge $end) {
    throw 'package.runnerShape'
  }
  $check = @'
if (-not $EnableMaester300Evidence -or -not $ValidateRuntimeOnly -or $PSBoundParameters.Count -ne 2) {
  throw 'package.validationOnly'
}
if ((Get-FileHash -LiteralPath "$PSScriptRoot/runtime-packages.lock.json" -ErrorAction Stop).Hash -ine '@LOCK@') {
  throw 'package.lock'
}
'@
  $probe = $runner.Substring(0,$end).Insert($start,$check.Replace('@LOCK@',$lockPin) + "`n")
  [IO.File]::WriteAllText($runnerPath,$probe + "throw 'package.validationOnly'`n")

  Set-CheckLauncher nonacr "$root/scripts/Start-MaesterContainerJob.sh"
  $stage = New-MaesterRuntimeStaging -ProjectRoot $root -PackageDirectory $inputs -PowerShellArchive "$inputs/$archive"
  $zip = New-MaesterRuntimeBundle -Staging $stage
  [IO.File]::Move($zip.Path,"$out/nonacr.zip")

  # The job embeds this shell with /bin/sh -c. Use its actual handoff and
  # lifecycle. The embedded PowerShell transport is local-file only.
  $argv = @('-ValidateRuntimeOnly','-EnableMaester300Evidence')
  $outer = [IO.File]::ReadAllText("$root/scripts/Start-MaesterRuntimeBootstrap.sh")
  $handoff = '/bin/sh "$owned_dir/bundle/Start-MaesterContainerJob.sh" nonacr'
  $outer = Replace-Once $outer "$handoff &" "$handoff $($argv -join ' ') &"
  $reader = [IO.File]::ReadAllText("$root/scripts/Get-MaesterRuntimeBundle.ps1")
  $split = $reader.IndexOf('function New-MaesterRuntimeHttpClient {',[StringComparison]::Ordinal)
  if ($split -lt 1) { throw 'package.bootstrap' }
  $local = @'
$archive = Get-Item -LiteralPath $env:CAJ_OFFLINE_ZIP -Force
if ($archive -isnot [IO.FileInfo] -or $archive.LinkType -or $archive.Length -ne @SIZE@) { throw 'package.archive' }
$copy = Join-Path $Destination '.runtime.zip'
[IO.File]::Copy($archive.FullName,$copy)
if ((Get-FileHash -LiteralPath $copy).Hash -ine '@HASH@') { throw 'package.archiveDigest' }
Expand-MaesterRuntimeBundle -ArchivePath $copy -Destination $Destination
[IO.File]::Delete($copy)
'@
  [IO.File]::WriteAllText("$out/bootstrap.ps1",$reader.Substring(0,$split) +
    $local.Replace('@SIZE@',[string]$zip.Size).Replace('@HASH@',$zip.Sha256))

  $bootstrapPin = Get-RegularDigest "$out/bootstrap.ps1"
  $verifyBootstrap = @'
printf '%s  %s\n' '@BOOT@' "$owned_dir/bootstrap.ps1" | sha256sum --check --strict - >/dev/null
'@
  $outer = Replace-Once $outer 'unset MAESTER_RUNTIME_BOOTSTRAP' ("unset MAESTER_RUNTIME_BOOTSTRAP`n" + $verifyBootstrap.Replace('@BOOT@',$bootstrapPin))
  [IO.File]::WriteAllText("$out/outer.sh",$outer)

  # ACR supplies an explicit command in the job, so changing Docker CMD alone
  # would not suffice. Require matching prefixes before deriving the probe.
  $cmd = @('/bin/sh','/opt/maester/Start-MaesterContainerJob.sh','acr')
  $docker = [IO.File]::ReadAllText("$repo/Dockerfile")
  $infra = [IO.File]::ReadAllText("$repo/infra/resources.bicep")
  $expected = "command: includeACR ? [`n            '/bin/sh'`n            '/opt/maester/Start-MaesterContainerJob.sh'`n            'acr'`n          ] : [`n            '/bin/sh'`n            '-c'`n            loadTextContent('../scripts/Start-MaesterRuntimeBootstrap.sh')"
  if (-not $infra.Contains($expected) -or -not $docker.TrimEnd().EndsWith('CMD ["/bin/sh", "/opt/maester/Start-MaesterContainerJob.sh", "acr"]')) {
    throw 'package.command'
  }
  $layout = "$work/layout"
  $null = New-Item -ItemType Directory -Path "$layout/opt/maester","$layout/packages"
  Set-CheckLauncher acr "$root/scripts/Start-MaesterContainerJob.sh"
  $acrStage = New-MaesterRuntimeStaging -ProjectRoot $root -IncludeACR
  foreach ($file in $acrStage.Files) {
    $target = if ($file -eq 'Install-LockedModules.ps1') { "$layout/$file" } else { "$layout/opt/maester/$file" }
    [IO.File]::Copy("$($acrStage.Path)/$file",$target)
  }
  foreach ($file in $stage.Files) {
    if ($file -eq $archive -or $file.StartsWith('packages/')) {
      [IO.File]::Copy("$($stage.Path)/$file","$layout/$file")
    }
  }
  foreach ($file in $source.Keys.Where({ $_.StartsWith('viewer/') })) {
    $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName("$layout/opt/$file"))
    [IO.File]::Copy("$repo/$file","$layout/opt/$file")
    Assert-Pin "$layout/opt/$file" $source[$file]
  }
  $files = @(Get-ChildItem -LiteralPath $layout -File -Recurse | ForEach-Object { [IO.Path]::GetRelativePath($layout,$_.FullName) })
  $acr = New-MaesterRuntimeBundle -Staging @{Path=$layout; Files=$files}
  [IO.File]::Move($acr.Path,"$out/acr-inputs.zip")

  $metadata = [ordered]@{
    schema='caj-offline-imports/v1'; mode='ValidateRuntimeOnly'; activation=$false
    sourceRevision='87652fc7fb1d7271b935cfd13e4c0b9a6fc33e30'; sourceSha256=$sourcePin
    lockSha256=$lockPin; stableLockSha256=$source['runtime-packages.lock.json']; engineSha256=$enginePin
    nonacr=[ordered]@{ sha256=$zip.Sha256; size=$zip.Size; command=@('/bin/sh','-c',$outer)
      bootstrapSha256=Get-RegularDigest "$out/bootstrap.ps1" }
    acr=[ordered]@{ sha256=$acr.Sha256; size=$acr.Size; command=($cmd + $argv); imageDigest=$null }
  }
  [IO.File]::WriteAllText("$out/manifest.json",($metadata | ConvertTo-Json -Depth 6 -Compress))
  $manifest = Get-RegularDigest "$out/manifest.json"
  if ($verify) {
    # Rebuild from trusted bytes. Never execute a command supplied by a packet.
    $names = [IO.Directory]::GetFileSystemEntries($out)
    if ([IO.Directory]::GetFileSystemEntries($destination).Length -ne $names.Length) { throw 'package.members' }
    foreach ($path in $names) {
      Assert-Pin (Join-Path $destination ([IO.Path]::GetFileName($path))) (Get-RegularDigest $path)
    }
  } else {
    [IO.Directory]::Move($out,$destination)
  }
  [pscustomobject]@{ ManifestSha256=$manifest; NonAcrSha256=$zip.Sha256; AcrInputsSha256=$acr.Sha256
    Verified=$verify; Activation=$false }
} finally {
  if ($acrStage) { Remove-Item -LiteralPath $acrStage.Path -Recurse -Force }
  if ($stage) { Remove-Item -LiteralPath $stage.Path -Recurse -Force }
  Remove-Item -LiteralPath $work -Recurse -Force
}
