#Requires -Version 7.6

Describe 'Container Apps Job Caddy projection runner entry' {
  BeforeAll {
    $root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    Copy-Item -LiteralPath (Join-Path $root 'scripts/Invoke-MaesterContainerJob.ps1') -Destination $TestDrive
    Copy-Item -LiteralPath (Join-Path $root 'runtime-packages.lock.json') -Destination $TestDrive
    $script:runner = Join-Path $TestDrive 'Invoke-MaesterContainerJob.ps1'
  }

  It 'rejects viewer inputs without explicit enablement' {
    { & $runner -ValidateRuntimeOnly -CaddyViewerEnvironment 'fixture' } |
      Should -Throw '*viewer.explicitEnablementRequired*'
  }

  It 'rejects mutually exclusive runtime and projection modes before authenticating' {
    { & $runner -ValidateRuntimeOnly -EnableCaddyViewerProjection -CaddyViewerEnvironment 'fixture' } |
      Should -Throw '*viewer.invalidProjectionOptions*'
  }

  It 'rejects legacy App Service projection before authenticating' {
    $priorWebApp = $env:WEB_APP_NAME
    $priorStorageAccount = $env:STORAGE_ACCOUNT_NAME
    try {
      $env:WEB_APP_NAME = 'fixture-web'
      $env:STORAGE_ACCOUNT_NAME = 'fixturestorage'
      { & $runner -EnableCaddyViewerProjection -CaddyViewerEnvironment 'fixture' `
        -CaddyViewerTenantId '11111111-1111-4111-8111-111111111111' } |
        Should -Throw '*viewer.invalidProjectionOptions*'
    }
    finally {
      $env:WEB_APP_NAME = $priorWebApp
      $env:STORAGE_ACCOUNT_NAME = $priorStorageAccount
    }
  }
}

Describe 'Container Apps Job Caddy projection provenance' {
  It 'records the Reference projection hash and locks the host policy ledger' {
    $root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $ledgerPath = 'viewer/vendor/Azd.MaesterCaddyViewer/content-policy-sources.json'
    $ledgerFile = Join-Path $root $ledgerPath
    $ledger = Get-Content -LiteralPath $ledgerFile -Raw | ConvertFrom-Json
    $lock = Get-Content -LiteralPath (Join-Path $root 'azd-components.lock.json') -Raw | ConvertFrom-Json
    $component = $lock.components | Where-Object id -EQ 'maester-caddy-viewer'

    # The upstream digest records the original schema 1 projection. The current lock pins schema 2.
    $component.sourceRevision | Should -BeExactly '8ad18001486bb4bb4eb96de73cc97f91d43b885d'
    $component.version | Should -BeExactly '2.0.0'
    $ledger.componentVersion | Should -BeExactly $component.version
    $ledger.projectionEvidence.path | Should -BeExactly 'scripts/Maester.ViewerProjection.psm1'
    $ledger.projectionEvidence.upstreamComponentSha256 |
      Should -BeExactly '3a3bb89699a378cdc6061062ae36b2f5fff89a58553bb94f4d58d533fa244011'
    $projectionFile = Join-Path (Split-Path $ledgerFile -Parent) $ledger.projectionEvidence.path
    (Get-FileHash -LiteralPath $projectionFile -Algorithm SHA256).Hash.ToLowerInvariant() |
      Should -BeExactly $ledger.projectionEvidence.sha256
    $entry = $component.files | Where-Object target -CEQ $ledgerPath
    (Get-FileHash -LiteralPath $ledgerFile -Algorithm SHA256).Hash.ToLowerInvariant() |
      Should -BeExactly $entry.sha256
  }
}
