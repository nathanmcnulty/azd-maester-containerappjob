#Requires -Version 7.6

Describe 'Private viewer stage ownership receipt' {
  BeforeAll {
    $root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $script:entry = Join-Path $root 'scripts/Write-MaesterCaddyStageReceipt.ps1'
    Import-Module (Join-Path $root 'scripts/vendor/Azd.MaesterHooks/Maester-SetupHelpers.psm1') -Force
  }

  BeforeEach {
    $global:MaesterViewerReceiptFixture = @{}
    $global:MaesterViewerReceiptFixture.viewerStageParameters = @{
      SubscriptionId = '11111111-1111-4111-8111-111111111111'
      TenantId = '22222222-2222-4222-8222-222222222222'
      ResourceGroupName = 'rg-viewer-fixture'
      StorageAccountName = 'viewerstorage'
      ReceiptPath = Join-Path $TestDrive "viewer-$([guid]::NewGuid().ToString('N')).jsonl"
    }
    $global:MaesterViewerReceiptFixture.group = "/subscriptions/$($global:MaesterViewerReceiptFixture.viewerStageParameters.SubscriptionId)/resourceGroups/$($global:MaesterViewerReceiptFixture.viewerStageParameters.ResourceGroupName)"
    $global:MaesterViewerReceiptFixture.storage = "$($global:MaesterViewerReceiptFixture.group)/providers/Microsoft.Storage/storageAccounts/viewerstorage"
    $global:MaesterViewerReceiptFixture.projection = "$($global:MaesterViewerReceiptFixture.storage)/blobServices/default/containers/viewer-projection"
    $global:MaesterViewerReceiptFixture.blobStatus = 201
    $global:MaesterViewerReceiptFixture.blobError = ''
    $global:MaesterViewerReceiptFixture.blobMarker = ''
    $global:MaesterViewerReceiptFixture.deploymentName = ''
    Mock Import-Module {} -ParameterFilter { $Name -like '*Maester-SetupHelpers.psm1' }
    Mock Get-AzCliAccessToken { 'read-only-synthetic-fixture-token' }
    Mock Invoke-WebRequest {
      $fixture = $global:MaesterViewerReceiptFixture
      if ($Uri -ne 'https://viewerstorage.blob.core.windows.net/viewer-projection?restype=container' -or $Method -ne 'Put') {
        throw 'Unexpected fixture request.'
      }
      $fixture.blobMarker = $Headers['x-ms-meta-azdviewerstage']
      [pscustomobject]@{ StatusCode = $fixture.blobStatus; Headers = @{ 'x-ms-error-code' = $fixture.blobError } }
    }
    Mock Invoke-RestMethod {
      $fixture = $global:MaesterViewerReceiptFixture
      $path = ([uri]$Uri).AbsolutePath
      if ($path -eq "/subscriptions/$($fixture.viewerStageParameters.SubscriptionId)") {
        return [pscustomobject]@{ subscriptionId = $fixture.viewerStageParameters.SubscriptionId; tenantId = $fixture.viewerStageParameters.TenantId; state = 'Enabled' }
      }
      if ($path -eq $fixture.storage) {
        return [pscustomobject]@{ id = $fixture.storage; properties = @{ allowSharedKeyAccess = $false; allowBlobPublicAccess = $false } }
      }
      if ($path -eq $fixture.projection) {
        return [pscustomobject]@{ id = $fixture.projection; properties = @{ publicAccess = 'None'; metadata = @{ azdviewerstage = $fixture.blobMarker } } }
      }
      $publisher = "$($fixture.projection)/providers/Microsoft.Authorization/roleAssignments/33333333-3333-4333-8333-333333333333"
      $reader = "$($fixture.projection)/providers/Microsoft.Authorization/roleAssignments/44444444-4444-4444-8444-444444444444"
      $app = "$($fixture.group)/providers/Microsoft.App/containerApps/capp-maester-viewer-fixture"
      $identity = "$($fixture.group)/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-maester-viewer-fixture"
      if ($path.EndsWith("/$($fixture.deploymentName)")) {
        return [pscustomobject]@{ id = $path; properties = @{
          provisioningState = 'Succeeded'
          outputs = @{
            projectionContainerId = @{ value = $fixture.projection }; publisherRoleId = @{ value = $publisher }
            viewerReaderRoleId = @{ value = $reader }; viewerAppId = @{ value = $app }
            viewerIdentityId = @{ value = $identity }; viewerDeploymentName = @{ value = 'maester-private-viewer-fixture' }
          }
        } }
      }
      if ($path.EndsWith('/operations')) {
        $resources = if ($path.EndsWith("/$($fixture.deploymentName)/operations")) { @($publisher) } else { @($reader, $app, $identity) }
        return [pscustomobject]@{ value = @($resources | ForEach-Object {
          [pscustomobject]@{ properties = [pscustomobject]@{
            targetResource = @{ id = $_ }; provisioningState = 'Succeeded'; provisioningOperation = 'Create'
            statusCode = if ($_ -eq $app) { 'OK' } else { 'Created' }
          } }
        }) }
      }
      throw 'Unexpected ARM fixture read.'
    }
  }

  AfterEach { Remove-Variable MaesterViewerReceiptFixture -Scope Global -ErrorAction SilentlyContinue }

  It 'creates the container once and captures each foundation disposition' {
    $params = $global:MaesterViewerReceiptFixture.viewerStageParameters
    $stage = & $entry -Phase Initialize @params
    $global:MaesterViewerReceiptFixture.deploymentName = $stage.DeploymentName
    $null = & $entry -Phase Record @params
    $events = @(Get-Content $params.ReceiptPath | ConvertFrom-Json)
    $events.kind | Should -Be @('Binding', 'ProjectionContainer', 'Foundation')
    $events[1].ownership | Should -Be 'Created'
    $events[2].resources.kind | Should -Be @('PublisherRole', 'ViewerRole', 'ViewerApp', 'ViewerIdentity')
    $events[2].resources.ownership | Should -Be @('Created', 'Created', 'Unproven', 'Created')
    Should -Invoke Invoke-WebRequest -Times 1 -Exactly
  }

  It 'records an existing container as adopted and refuses an ambiguous conflict' {
    $params = $global:MaesterViewerReceiptFixture.viewerStageParameters
    $global:MaesterViewerReceiptFixture.blobStatus = 409
    $global:MaesterViewerReceiptFixture.blobError = 'ContainerAlreadyExists'
    $null = & $entry -Phase Initialize @params
    @(Get-Content $params.ReceiptPath | ConvertFrom-Json)[1].ownership | Should -Be 'Adopted'
    $params.ReceiptPath += '.pending'
    $global:MaesterViewerReceiptFixture.blobError = 'ContainerBeingDeleted'
    { & $entry -Phase Initialize @params } | Should -Throw '*did not return a confirmed result*'
    @(Get-Content $params.ReceiptPath | ConvertFrom-Json).kind | Should -Be @('Binding')
  }
}
