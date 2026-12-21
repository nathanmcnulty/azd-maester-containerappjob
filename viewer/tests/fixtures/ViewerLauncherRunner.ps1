#Requires -Version 7.6
[CmdletBinding()]
param(
  [switch]$EnableCaddyViewerProjection,
  [string]$CaddyViewerTenantId,
  [string]$CaddyViewerEnvironment
)
if ($EnableCaddyViewerProjection) {
  if ($CaddyViewerTenantId -cne '11111111-1111-4111-8111-111111111111' -or $CaddyViewerEnvironment -cne 'fixture-1') {
    throw 'Launcher did not forward the exact projection inputs.'
  }
  'viewer-arguments-forwarded'
}
else {
  if ($PSBoundParameters.Count) { throw 'Default launcher passed unexpected arguments.' }
  'viewer-disabled'
}
