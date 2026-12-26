#Requires -Version 7.6
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent
$viewer = Join-Path $repo 'viewer/vendor/Azd.MaesterCaddyViewer'
Import-Module (Join-Path $viewer 'scripts/Maester.ViewerProjection.psm1') -Force
Import-Module (Join-Path $viewer 'scripts/Maester.ViewerContent.psm1') -Force
Import-Module Maester -RequiredVersion 3.0.0 -Force
$module = Get-Module Maester
if ($module.Version -ne [version]'3.0.0') { throw 'Maester 3.0.0 is required.' }
$template = [IO.File]::ReadAllBytes((Join-Path $module.ModuleBase 'assets/ReportTemplate.html'))
$locks = (Get-Content (Join-Path $repo 'azd-components.lock.json') -Raw | ConvertFrom-Json).components |
  Where-Object id -CEQ 'maester-caddy-viewer'
foreach ($file in $locks.files) {
  if ((Get-FileHash -LiteralPath (Join-Path $repo $file.target)).Hash.ToLowerInvariant() -cne $file.sha256) {
    throw "Caddy component hash differs for $($file.target)."
  }
}
if ((Get-Command Get-MgContext -ErrorAction SilentlyContinue) -and (Get-MgContext)) { throw 'Use an offline process without a Graph context.' }
$ambient = [Environment]::GetEnvironmentVariable('MAESTER_FOLDER_DRIFT', 'Process')
$work = [IO.Directory]::CreateTempSubdirectory('container-viewer-3-').FullName
try {
  $drift = (New-Item -ItemType Directory -Path (Join-Path $work 'drift/example')).FullName
  foreach ($side in 'baseline','current') { [IO.File]::WriteAllText((Join-Path $drift "$side.json"), '{"example":true}') }
  $tests = (New-Item -ItemType Directory -Path (Join-Path $work 'no-custom-tests')).FullName
  $report = Invoke-Maester -Path $tests -TestId 'MT.1060' -Config @{} -DriftRoot (Split-Path $drift -Parent) `
    -OutputFolder $work -OutputFolderFileName 'fixture' -SkipGraphConnect -SkipVersionCheck -SkipPack -DisableTelemetry -NonInteractive -PassThru
  $reportBytes = [IO.File]::ReadAllBytes($report.OutputFiles.OutputHtmlFile)
  $projected = ConvertTo-MaesterViewerReportProjection $reportBytes $template
  $verified = Assert-MaesterViewerReportProjection $projected.HtmlBytes $template
  if ($verified.Policy -cne 'maester-viewer-content-v3' -or $verified.HtmlSha256 -cne $projected.HtmlSha256) {
    throw 'Publisher and viewer did not agree on the pinned 3.0.0 projection.'
  }

  $text = [Text.Encoding]::UTF8.GetString($reportBytes)
  $attachment = '<script type="application/octet-stream" id="maester-attachment-fixture" data-encoding="gzip+base64">QUJD</script>'
  $body = $text.LastIndexOf('</body>', [StringComparison]::Ordinal)
  $withAttachment = $text.Insert($body, $attachment + "`n")
  if ((ConvertTo-MaesterViewerReportProjection ([Text.Encoding]::UTF8.GetBytes($withAttachment)) $template).HtmlSha256 -cne $verified.HtmlSha256) {
    throw 'Embedded HTML attachments changed the qualified projection.'
  }

  $mutated = $text.Insert($body, '<script>throw Error("untrusted")</script>')
  $old = $text.Replace('data-encoding="gzip+base64"', 'type="application/json"')
  foreach ($candidate in $mutated, $old) {
    try {
      $null = ConvertTo-MaesterViewerReportProjection ([Text.Encoding]::UTF8.GetBytes($candidate)) $template
      throw 'Unqualified report was published.'
    } catch { if ($_.Exception.Message -notlike 'Viewer report*') { throw } }
  }
  $altered = [Text.Encoding]::UTF8.GetBytes(([Text.Encoding]::UTF8.GetString($projected.HtmlBytes)).Replace('connect-src ''none''', 'connect-src *'))
  try {
    $null = Assert-MaesterViewerReportProjection $altered $template
    throw 'Worker accepted an altered CSP.'
  } catch { if ($_.Exception.Message -cne 'Viewer report is not an approved qualified projection.') { throw } }
  $blobs = @{}
  $store = {
    param($Operation, $Key, $Bytes, $ContentType, $IfMatch, $IfNoneMatch, $MaximumBytes)
    if ($Operation -eq 'Get') {
      if (!$blobs.ContainsKey($Key)) { return @{ status = 'missing' } }
      return @{ status = 'found'; bytes = $blobs[$Key]; etag = '"fixture"' }
    }
    if ($IfNoneMatch -eq '*' -and $blobs.ContainsKey($Key)) { return @{ status = 'preconditionFailed' } }
    $blobs[$Key] = $Bytes
    @{ status = 'created' }
  }.GetNewClosure()
  $target = @{
    TenantId = '11111111-1111-4111-8111-111111111111'; Environment = 'fixture'; TemplateBytes = $template; Store = $store
  }
  $publication = Publish-MaesterViewerProjection @target -HtmlBytes $projected.HtmlBytes -RunId '22222222-2222-4222-8222-222222222222' -RunStartedAtUtc ([datetimeoffset]::UtcNow)
  $snapshot = Read-MaesterViewerProjection @target
  if ($publication.disposition -cne 'advanced' -or -not $snapshot.verified -or $snapshot.HtmlSha256 -cne $verified.HtmlSha256) {
    throw 'The worker did not read the published Maester 3.0.0 projection.'
  }
  $legacy = [Text.Encoding]::UTF8.GetString($blobs['latest.json']) | ConvertFrom-Json -AsHashtable
  $legacy.schemaVersion = '1.0'
  $legacy.Remove('contentPolicy')
  $blobs['latest.json'] = [Text.Encoding]::UTF8.GetBytes(($legacy | ConvertTo-Json -Depth 8 -Compress))
  try {
    $null = Read-MaesterViewerProjection @target
    throw 'The worker accepted a legacy projection pointer.'
  } catch { if ($_.Exception.Message -cne 'Projection document is invalid.') { throw } }
  'Maester 3.0.0 report generation, bounded projection, attachment stripping and CSP verification passed.'
}
finally {
  $restored = if ($null -eq $ambient) { [Management.Automation.Language.NullString]::Value } else { $ambient }
  [Environment]::SetEnvironmentVariable('MAESTER_FOLDER_DRIFT', $restored, 'Process')
  [IO.Directory]::Delete($work, $true)
}
