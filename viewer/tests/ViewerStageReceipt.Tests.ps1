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
      PublisherJobName = 'fixture-job'
      ExpectedPublisherPrincipalId = '55555555-5555-4555-8555-555555555555'
      EnvironmentName = 'fixture-1'
      WorkerImage = 'ghcr.io/fixture/worker@sha256:' + ('a' * 64)
      CaddyImage = 'ghcr.io/fixture/caddy@sha256:' + ('b' * 64)
      ReceiptPath = Join-Path $TestDrive "viewer-$([guid]::NewGuid().ToString('N')).jsonl"
    }
    $global:MaesterViewerReceiptFixture.group = "/subscriptions/$($global:MaesterViewerReceiptFixture.viewerStageParameters.SubscriptionId)/resourceGroups/$($global:MaesterViewerReceiptFixture.viewerStageParameters.ResourceGroupName)"
    $global:MaesterViewerReceiptFixture.storage = "$($global:MaesterViewerReceiptFixture.group)/providers/Microsoft.Storage/storageAccounts/viewerstorage"
    $global:MaesterViewerReceiptFixture.projection = "$($global:MaesterViewerReceiptFixture.storage)/blobServices/default/containers/viewer-projection"
    $global:MaesterViewerReceiptFixture.blobStatus = 201
    $global:MaesterViewerReceiptFixture.blobError = ''
    $global:MaesterViewerReceiptFixture.blobMarker = ''
    $global:MaesterViewerReceiptFixture.deploymentName = ''
    $global:MaesterViewerReceiptFixture.parentOverride = @{}
    $global:MaesterViewerReceiptFixture.childOverride = @{}
    $global:MaesterViewerReceiptFixture.linkChild = $true
    $global:MaesterViewerReceiptFixture.publisherReads = 0
    $global:MaesterViewerReceiptFixture.publisherMode = ''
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
      $nestedName = 'maester-private-viewer-fixture'
      $nested = "$($fixture.group)/providers/Microsoft.Resources/deployments/$nestedName"
      $selection = $fixture.viewerStageParameters
      $environmentId = "$($fixture.group)/providers/Microsoft.App/managedEnvironments/fixture"
      if ($path -eq "$($fixture.group)/providers/Microsoft.App/jobs/$($selection.PublisherJobName)") {
        $fixture.publisherReads++
        $principal = $selection.ExpectedPublisherPrincipalId
        $settings = @([pscustomobject]@{ name = 'STORAGE_ACCOUNT_NAME'; value = $selection.StorageAccountName })
        switch ($fixture.publisherMode) {
          'PrincipalMismatch' { $principal = '66666666-6666-4666-8666-666666666666' }
          'StorageMismatch' { $settings[0].value = 'otherstorage' }
          'SecretRef' { $settings[0] | Add-Member -NotePropertyName secretRef -NotePropertyValue 'fixture-secret' }
          'NullSecretRef' { $settings[0] | Add-Member -NotePropertyName secretRef -NotePropertyValue $null }
          'ArrayValue' { $settings[0].value = @($selection.StorageAccountName) }
          'DuplicateStorage' { $settings += $settings[0] }
          'ChangedAfterBinding' { if ($fixture.publisherReads -gt 1) { $settings[0].value = 'otherstorage' } }
        }
        return [pscustomobject]@{
          id = $path; location = 'eastus2'
          properties = @{ environmentId = $environmentId; template = @{ containers = @(@{ env = $settings }) } }
          identity = @{ type = 'SystemAssigned'; principalId = $principal; tenantId = $selection.TenantId }
        }
      }
      $parameters = [ordered]@{}
      foreach ($name in 'publisherJobName', 'expectedPublisherPrincipalId', 'tenantId', 'storageAccountName', 'environmentName', 'workerImage', 'caddyImage') {
        $parameters[$name] = @{ value = $selection[$name] }
      }
      $parameters.replicaFloor = @{ value = 1 }
      if ($path -eq $nested) {
        $parameters.Remove('publisherJobName')
        $parameters.Remove('expectedPublisherPrincipalId')
        $parameters.managedEnvironmentResourceId = @{ value = $environmentId }
        $parameters.location = @{ value = 'eastus2' }
        $parameters.storageAccountResourceId = @{ value = $fixture.storage }
        $parameters.projectionContainerName = @{ value = 'viewer-projection' }
        foreach ($key in $fixture.childOverride.Keys) { $parameters[$key] = @{ value = $fixture.childOverride[$key] } }
        return [pscustomobject]@{ id = $path; properties = @{
          provisioningState = 'Succeeded'; parameters = [pscustomobject]$parameters
          outputs = @{ viewerAppResourceId = @{ value = $app }; viewerIdentityResourceId = @{ value = $identity }
                       projectionContainerResourceId = @{ value = $fixture.projection } }
        } }
      }
      if ($path.EndsWith("/$($fixture.deploymentName)")) {
        foreach ($key in $fixture.parentOverride.Keys) { $parameters[$key] = @{ value = $fixture.parentOverride[$key] } }
        return [pscustomobject]@{ id = $path; properties = @{
          provisioningState = 'Succeeded'; parameters = [pscustomobject]$parameters
          outputs = @{
            projectionContainerId = @{ value = $fixture.projection }; publisherRoleId = @{ value = $publisher }
            viewerReaderRoleId = @{ value = $reader }; viewerAppId = @{ value = $app }
            viewerIdentityId = @{ value = $identity }; viewerDeploymentName = @{ value = 'maester-private-viewer-fixture' }
          }
        } }
      }
      if ($path.EndsWith('/operations')) {
        $isParent = $path.EndsWith("/$($fixture.deploymentName)/operations")
        $resources = @(if ($isParent) { $publisher } else { $reader; $app; $identity })
        if ($isParent -and $fixture.linkChild) { $resources += $nested }
        return [pscustomobject]@{ value = @($resources | ForEach-Object {
          [pscustomobject]@{ properties = [pscustomobject]@{
            targetResource = @{ id = $_; resourceType = $(if ($_ -eq $nested) { 'Microsoft.Resources/deployments' } else { 'Fixture' }) }; provisioningState = 'Succeeded'; provisioningOperation = 'Create'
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

  It 'refuses an invalid publisher before recording intent or writing Blob data' -ForEach @(
    @{ Mode = 'PrincipalMismatch'; Expected = '*publisher job identity*' }
    @{ Mode = 'StorageMismatch'; Expected = '*publisher storage setting*' }
    @{ Mode = 'SecretRef'; Expected = '*without a secret reference*' }
    @{ Mode = 'ArrayValue'; Expected = '*publisher storage setting*' }
    @{ Mode = 'DuplicateStorage'; Expected = '*publisher storage setting*' }
  ) {
    $fixture = $global:MaesterViewerReceiptFixture
    $fixture.publisherMode = $Mode
    $params = $fixture.viewerStageParameters
    { & $entry -Phase Initialize @params } | Should -Throw $Expected
    Test-Path -LiteralPath $params.ReceiptPath | Should -BeFalse
    Should -Invoke Invoke-WebRequest -Times 0 -Exactly
  }

  It 'accepts the explicit null secret reference ARM shape' {
    $fixture = $global:MaesterViewerReceiptFixture
    $fixture.publisherMode = 'NullSecretRef'
    $params = $fixture.viewerStageParameters
    $null = & $entry -Phase Initialize @params
    Should -Invoke Invoke-WebRequest -Times 1 -Exactly
  }

  It 'preserves intent and suppresses creation when publisher readback changes before the write' {
    $fixture = $global:MaesterViewerReceiptFixture
    $fixture.publisherMode = 'ChangedAfterBinding'
    $params = $fixture.viewerStageParameters
    { & $entry -Phase Initialize @params } | Should -Throw '*publisher storage setting*'
    @(Get-Content $params.ReceiptPath | ConvertFrom-Json).kind | Should -Be @('Binding')
    Should -Invoke Invoke-WebRequest -Times 0 -Exactly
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
  It 'rejects a selected deployment with different bound parameters or without a linked child' {
    $fixture = $global:MaesterViewerReceiptFixture
    $params = $fixture.viewerStageParameters
    $stage = & $entry -Phase Initialize @params
    $fixture.deploymentName = $stage.DeploymentName
    foreach ($key in 'publisherJobName', 'expectedPublisherPrincipalId', 'environmentName', 'workerImage', 'caddyImage') {
      $fixture.parentOverride = @{ $key = 'different-fixture' }
      { & $entry -Phase Record @params } | Should -Throw "*differ from the receipt binding: $key*"
    }
    $fixture.parentOverride = @{}
    $fixture.linkChild = $false
    { & $entry -Phase Record @params } | Should -Throw '*Could not link the private viewer deployment*'
    @(Get-Content $params.ReceiptPath).Count | Should -Be 2
  }

  It 'rejects contradictory creation status and an altered ownership marker' {
    $fixture = $global:MaesterViewerReceiptFixture
    $params = $fixture.viewerStageParameters
    $null = & $entry -Phase Initialize @params
    $events = @(Get-Content $params.ReceiptPath | ConvertFrom-Json)
    $events[1].ownership = 'Adopted'
    $events | ForEach-Object { $_ | ConvertTo-Json -Compress -Depth 8 } | Set-Content $params.ReceiptPath
    { & $entry -Phase Record @params } | Should -Throw '*receipt is unresolved*'
    $events[1].ownership = 'Created'
    $events[0].marker = 'different-marker'
    $events | ForEach-Object { $_ | ConvertTo-Json -Compress -Depth 8 } | Set-Content $params.ReceiptPath
    { & $entry -Phase Record @params } | Should -Throw '*receipt is unresolved*'
    @(Get-Content $params.ReceiptPath).Count | Should -Be 2
  }

  It 'rejects non-scalar or wrongly typed ARM parameters at either deployment level' {
    $fixture = $global:MaesterViewerReceiptFixture
    $params = $fixture.viewerStageParameters
    $stage = & $entry -Phase Initialize @params
    $fixture.deploymentName = $stage.DeploymentName
    foreach ($level in 'parentOverride', 'childOverride') {
      $fixture[$level] = @{ workerImage = @() }
      { & $entry -Phase Record @params } | Should -Throw '*differ from the receipt binding: workerImage*'
      $fixture[$level] = @{ environmentName = @($params.EnvironmentName) }
      { & $entry -Phase Record @params } | Should -Throw '*differ from the receipt binding: environmentName*'
      $fixture[$level] = @{ replicaFloor = '1' }
      { & $entry -Phase Record @params } | Should -Throw '*differ from the receipt binding: replicaFloor*'
      $fixture[$level] = @{}
    }
    @(Get-Content $params.ReceiptPath).Count | Should -Be 2
  }

  It 'rejects non-scalar or wrongly typed values in the stored receipt' {
    $fixture = $global:MaesterViewerReceiptFixture
    $params = $fixture.viewerStageParameters
    $stage = & $entry -Phase Initialize @params
    $fixture.deploymentName = $stage.DeploymentName
    $events = @(Get-Content $params.ReceiptPath | ConvertFrom-Json -AsHashtable)
    foreach ($status in @(@(201, 409), @(), '201')) {
      $events[1].statusCode = $status
      $events | ForEach-Object { $_ | ConvertTo-Json -Compress -Depth 8 } | Set-Content $params.ReceiptPath
      { & $entry -Phase Record @params } | Should -Throw '*receipt is unresolved*'
    }
    $events[1].statusCode = 201
    $events[0].parameters.workerImage = @()
    $events | ForEach-Object { $_ | ConvertTo-Json -Compress -Depth 8 } | Set-Content $params.ReceiptPath
    { & $entry -Phase Record @params } | Should -Throw '*initial viewer receipt binding: workerImage*'
    $events[0].parameters.workerImage = $params.WorkerImage
    $events[0].parameters.replicaFloor = '1'
    $events | ForEach-Object { $_ | ConvertTo-Json -Compress -Depth 8 } | Set-Content $params.ReceiptPath
    { & $entry -Phase Record @params } | Should -Throw '*initial viewer receipt binding: replicaFloor*'
    @(Get-Content $params.ReceiptPath).Count | Should -Be 2
  }

}
