#Requires -Version 7.6

Describe 'Container Apps Job private viewer stage' {
  BeforeAll {
    $root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $source = Join-Path $root 'infra/viewer-private-stage.bicep'
    $compiled = Join-Path $TestDrive 'viewer-host.json'
    $diagnostics = & $env:BICEP_CLI_PATH build $source --outfile $compiled --no-restore 2>&1
    if ($LASTEXITCODE -ne 0) { throw "Host stage did not compile: $diagnostics" }
    $script:arm = Get-Content -LiteralPath $compiled -Raw | ConvertFrom-Json
  }

  It 'references the selected job and projection container without deploying either' {
    $arm.resources.type | Should -Be @('Microsoft.Authorization/roleAssignments', 'Microsoft.Resources/deployments')
    $publisher = $arm.resources | Where-Object type -eq 'Microsoft.Authorization/roleAssignments'
    $principal = $publisher.properties.principalId
    foreach ($guard in 'tenantId', 'SystemAssigned', 'expectedPublisherPrincipalId', 'STORAGE_ACCOUNT_NAME', 'secretRef', 'allowSharedKeyAccess', 'allowBlobPublicAccess', 'publicAccess', 'fail\(') {
      $principal | Should -Match $guard
    }
  }

  It 'scopes the job publisher role to the projection container and uses the canonical nested viewer' {
    $publisher = $arm.resources | Where-Object type -eq 'Microsoft.Authorization/roleAssignments'
    $publisher.scope | Should -Match 'viewer-projection'
    $publisher.properties.roleDefinitionId | Should -Match 'ba92f5b4-2d11-453d-a403-e96b0029c9fe'
    $nested = $arm.resources | Where-Object type -eq 'Microsoft.Resources/deployments'
    $nested.properties.parameters.managedEnvironmentResourceId | Should -Match 'expectedPublisherPrincipalId.*fail\('
    $app = $nested.properties.template.resources.viewerApp
    $app.properties.configuration.PSObject.Properties.Name | Should -Not -Contain 'ingress'
    $app.properties.template.containers.name | Should -Be @('worker', 'caddy')
  }
}
