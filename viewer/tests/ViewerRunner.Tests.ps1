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
