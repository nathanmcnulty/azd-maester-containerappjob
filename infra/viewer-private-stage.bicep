targetScope = 'resourceGroup'

@description('The existing Container Apps Job that publishes the Maester projection.')
param publisherJobName string

@description('The system-assigned principal verified for the selected job.')
param expectedPublisherPrincipalId string

@description('Existing private storage account in this resource group.')
param storageAccountName string

@description('Selected tenant and azd environment.')
param tenantId string
param environmentName string

@description('Reviewed public registry image references pinned by digest.')
param workerImage string
param caddyImage string

@allowed([
  1
  2
  3
])
param replicaFloor int = 1

resource publisherJob 'Microsoft.App/jobs@2024-03-01' existing = {
  name: publisherJobName
}

resource storageAccount 'Microsoft.Storage/storageAccounts@2023-05-01' existing = {
  name: storageAccountName
}

resource projectionContainer 'Microsoft.Storage/storageAccounts/blobServices/containers@2023-05-01' existing = {
  name: '${storageAccountName}/default/viewer-projection'
}

var publisherIdentity = publisherJob.identity
var environmentId = publisherJob.properties.environmentId
var jobContainers = publisherJob.properties.template.containers ?? []
var jobStorageSettings = length(jobContainers) == 1
  ? filter(first(jobContainers).?env ?? [], entry => entry.name == 'STORAGE_ACCOUNT_NAME')
  : []
var jobStorageMatches = length(jobStorageSettings) == 1
  ? first(jobStorageSettings).?value == storageAccountName && (first(jobStorageSettings).?secretRef ?? '') == ''
  : false
var accountIsKeyless = storageAccount.properties.allowSharedKeyAccess == false && storageAccount.properties.allowBlobPublicAccess == false
var storageIsPrivate = accountIsKeyless && projectionContainer.properties.publicAccess == 'None'
var publisherIsSystemAssigned = publisherIdentity.type == 'SystemAssigned' && publisherIdentity.tenantId == tenantId
var publisherMatches = !empty(expectedPublisherPrincipalId) && publisherIdentity.principalId == expectedPublisherPrincipalId
var targetMatches = tenantId == subscription().tenantId && publisherIsSystemAssigned && publisherMatches && jobStorageMatches && storageIsPrivate
var publisherPrincipalId = targetMatches
  ? expectedPublisherPrincipalId
  : fail('The selected job identity, tenant and private keyless projection target must match.')

module privateViewer '../viewer/vendor/Azd.MaesterCaddyViewer/infra/modules/maester-viewer-private.bicep' = {
  name: 'maester-private-viewer-${uniqueString(deployment().name, environmentName)}'
  params: {
    managedEnvironmentResourceId: !empty(publisherPrincipalId) ? environmentId : fail('The publisher identity must be verified.')
    location: publisherJob.location
    storageAccountName: storageAccount.name
    storageAccountResourceId: storageAccount.id
    projectionContainerName: 'viewer-projection'
    tenantId: tenantId
    environmentName: environmentName
    workerImage: workerImage
    caddyImage: caddyImage
    replicaFloor: replicaFloor
  }
}

resource publisher 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(projectionContainer.id, publisherJob.id, 'StorageBlobDataContributor')
  scope: projectionContainer
  properties: {
    principalId: publisherPrincipalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', 'ba92f5b4-2d11-453d-a403-e96b0029c9fe')
  }
  dependsOn: [
    privateViewer
  ]
}

output projectionContainerId string = projectionContainer.id
output publisherRoleId string = publisher.id
output viewerAppId string = privateViewer.outputs.viewerAppResourceId
output viewerIdentityId string = privateViewer.outputs.viewerIdentityResourceId
output viewerReaderRoleId string = extensionResourceId(projectionContainer.id, 'Microsoft.Authorization/roleAssignments', guid(projectionContainer.id, privateViewer.outputs.viewerIdentityResourceId, 'StorageBlobDataReader'))
output viewerDeploymentName string = privateViewer.name
