#Requires -Version 7.6
# Read-only comparison of supplied records. No network or execution interface.
[CmdletBinding()]
param(
  [Parameter(Mandatory)][string]$TenantId,
  [Parameter(Mandatory)][string]$JobResourceId,
  [Parameter(Mandatory)][string]$ExpectedApprovalSha256,
  [Parameter(Mandatory)][string]$ApprovalPath,
  [Parameter(Mandatory)][string]$DeploymentPath,
  [Parameter(Mandatory)][string]$ObservationPath,
  [string]$PriorZip
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = [IO.Path]::GetFullPath("$PSScriptRoot/../..")
$sourcePin = '940114a2fd7ede9e847a4dec68d32a9495eb826f1df20c5b1158c9bed8e80bd6'
$stablePin = '581f9fee92a73ff7a5897bc276441654538057983dc74fe8a517cc371d1a6705'

function Assert-Shape($Record, [string[]]$Fields) {
  $names = [Collections.Generic.HashSet[string]]::new($Fields,[StringComparer]::Ordinal)
  if ($Record -isnot [Collections.IDictionary] -or !$names.SetEquals([string[]]$Record.psbase.Keys)) {
    throw 'rollback.fields'
  }
}

function Assert-Text($Value, [string]$Pattern) {
  if ($Value -isnot [string] -or $Value -cnotmatch "\A(?:$Pattern)\z") { throw 'rollback.value' }
}

function Assert-EqualRecord($Actual, $Expected, $Label) {
  $left = [Text.Json.Nodes.JsonNode]::Parse((ConvertTo-Json -InputObject $Actual -Depth 32 -Compress -WarningAction Stop))
  $right = [Text.Json.Nodes.JsonNode]::Parse((ConvertTo-Json -InputObject $Expected -Depth 32 -Compress -WarningAction Stop))
  if (![Text.Json.Nodes.JsonNode]::DeepEquals($left,$right)) { throw "rollback.$Label" }
}

function Read-Record([string]$Path, $Digest) {
  Assert-Text $Digest '[a-f0-9]{64}'
  $file = Get-Item -LiteralPath $Path -Force
  if ($file -isnot [IO.FileInfo] -or $file.LinkType -or $file.Length -lt 1 -or $file.Length -gt 256KB) { throw 'rollback.file' }
  $bytes = [IO.File]::ReadAllBytes($file.FullName)
  if ([Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData($bytes)) -cne $Digest) { throw 'rollback.digest' }
  $options = [Text.Json.JsonDocumentOptions]@{ AllowDuplicateProperties=$false; MaxDepth=24 }
  $doc = [Text.Json.JsonDocument]::Parse([ReadOnlyMemory[byte]]$bytes,$options)
  try {
    if ($doc.RootElement.ValueKind -ne 'Object') { throw 'rollback.object' }
    ConvertFrom-Json -InputObject $doc.RootElement.GetRawText() -AsHashtable -DateKind String
  } finally { $doc.Dispose() }
}

function Assert-FilePin($Path,$Hash) {
  $item = Get-Item -LiteralPath $Path -Force
  if ($item -isnot [IO.FileInfo] -or $item.LinkType -or
      (Get-FileHash -LiteralPath $item.FullName -Algorithm SHA256).Hash -ine $Hash) { throw 'rollback.filePin' }
}

# The approval digest must arrive separately from the supplied observations.
$a = Read-Record $ApprovalPath $ExpectedApprovalSha256
Assert-Shape $a schema,scope,approvalRef,decision,mode,deploymentSha256,observationSha256,baseline
Assert-Text $a.approvalRef '[a-zA-Z0-9][a-zA-Z0-9_.-]{0,95}'
Assert-Text $a.decision 'ApprovedForOfflineReview'
Assert-Text $a.mode 'acr|nonacr'
Assert-Text $a.schema 'caj-rollback-review[.]v1'
$d = Read-Record $DeploymentPath $a.deploymentSha256
$t = Read-Record $ObservationPath $a.observationSha256
Assert-Shape $d tenantId,subscriptionId,resourceGroupName,environmentName,deployment,outputs,ownership
Assert-Shape $t tenantId,correlationId,group,job,executions,storage,runtime,registry
$o = $d.outputs
Assert-Shape $o containerAppJobName,containerAppJobPrincipalId,managedEnvironmentName,STORAGE_ACCOUNT_NAME,storageAccountName,WEB_APP_ENABLED,WEB_APP_NAME,acrName,acrLoginServer,MAESTER_INFRASTRUCTURE_OWNERSHIP_ID,MAESTER_OWNED_RESOURCE_IDS,MAESTER_OWNED_LOCK_IDS
foreach ($id in $d.deployment.correlationId,$TenantId,$d.subscriptionId,$o.containerAppJobPrincipalId,$o.MAESTER_INFRASTRUCTURE_OWNERSHIP_ID) {
  Assert-Text $id '[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}'
  if ([guid]$id -eq [guid]::Empty) { throw 'rollback.guid' }
}
Assert-Text $d.resourceGroupName '[a-zA-Z0-9_()-][a-zA-Z0-9_().-]{0,89}(?<![.])'
Assert-Text $d.environmentName '[a-z0-9][a-z0-9-]{0,62}'
Assert-Text $o.containerAppJobName '[a-z](?!.*--)[a-z0-9-]{0,30}[a-z0-9]'
Assert-Text $o.managedEnvironmentName '[a-z][a-z0-9-]{0,58}[a-z0-9]'
Assert-Text $o.storageAccountName '[a-z0-9]{3,24}'
$rg = "/subscriptions/$($d.subscriptionId)/resourceGroups/$($d.resourceGroupName)"
$base = "$rg/providers"
$jobId = "$base/Microsoft.App/jobs/$($o.containerAppJobName)"
$environmentId = "$base/Microsoft.App/managedEnvironments/$($o.managedEnvironmentName)"
$storageId = "$base/Microsoft.Storage/storageAccounts/$($o.storageAccountName)"
$runtimeId = "$storageId/blobServices/default/containers/runtime"
$deploymentId = "$base/Microsoft.Resources/deployments/maester-resources"
$bootstrapImage = 'mcr.microsoft.com/azure-powershell@sha256:3459545c448b8ae639370b3cf46e1816a3d68a045e45b96ba25e46e8de815581'
$locks = $d.deployment.parameters.enableResourceLocks
if ($locks -isnot [bool]) { throw 'rollback.lockOption' }
Assert-EqualRecord $d.deployment @{
  id=$deploymentId;correlationId=$t.correlationId;provisioningState='Succeeded'
  parameters=@{
    environmentName=$d.environmentName;jobTriggerType='Manual';userAssignedIdentityResourceId=''
    enableResourceLocks=$locks;includeACROption=($a.mode -ceq 'acr').ToString().ToLowerInvariant()
    includeExchangeOption='false';includeTeamsOption='false';includeAzureOption='false'
    includeWebAppOption='false';mailRecipient='';imageName=$bootstrapImage
  }
} 'deployment'
$binding = @{
  tenantId=$TenantId; subscriptionId=$d.subscriptionId; resourceGroupId=$rg
  environmentName=$d.environmentName; solutionName='container-app-job'
}
$owner = $d.ownership
Assert-EqualRecord $owner.binding $binding 'binding'
$scope = @{ deploymentId=$deploymentId;correlationId=$t.correlationId;tenantId=$TenantId; jobId=$jobId; ownershipId=$o.MAESTER_INFRASTRUCTURE_OWNERSHIP_ID
  principalId=$o.containerAppJobPrincipalId }
Assert-EqualRecord $a.scope $scope 'approvalScope'
Assert-EqualRecord @($d.tenantId,$t.tenantId,$JobResourceId,$owner.ownershipId,$o.STORAGE_ACCOUNT_NAME,$o.WEB_APP_ENABLED,$o.WEB_APP_NAME) @(
  $TenantId,$TenantId,$jobId,$scope.ownershipId,$o.storageAccountName,'false',''
) 'selection'

# Reuse only the pure assertions from the ownership module. No live lookup.
$modulePath = "$root/scripts/vendor/Azd.MaesterHooks/Maester-InfrastructureOwnership.psm1"
# Removing this module in the calling session can also unload a shared
# nested setup helper. Dispose a private session instead. Only this constant
# script is evaluated. The supplied records are arguments, never code.
$assertOwnership = {
  param($ModulePath,$Receipt,$Context,$Group,$Project)
  $ErrorActionPreference = 'Stop'
  $module = Import-Module -Name $ModulePath -PassThru
  & $module {
    param($Receipt,$Context,$Group,$Project)
    Assert-MaesterInfrastructureReceipt $Receipt $Context
    Assert-MaesterInfrastructureGroup $Group $Receipt $Context
    if ($Receipt.sourceHash -cne (Get-MaesterInfrastructureSourceHash $Project)) { throw 'rollback.infra' }
  } $Receipt $Context $Group $Project
}
$session = [PowerShell]::Create()
try {
  $null = $session.AddScript($assertOwnership.ToString()).AddArgument($modulePath).AddArgument($owner).
    AddArgument(@{binding=$binding}).AddArgument($t.group).AddArgument($root).Invoke()
  if ($session.HadErrors) { throw 'rollback.ownership' }
} finally { $session.Dispose() }
Assert-EqualRecord $t.group @{StatusCode=200;Value=@{id=$rg;tags=@{'maester-ownership-id'=$scope.ownershipId;'azd-env-name'=$d.environmentName}
  properties=@{provisioningState='Succeeded'}}} 'group'
if ($owner.state -cne 'Ready' -or $owner.createStatus -isnot [long] -or $owner.preexistenceStatus -isnot [long] -or
    $owner.resourceIds -isnot [array] -or $owner.lockIds -isnot [array]) { throw 'rollback.ownership' }
foreach ($lockId in $owner.lockIds) {
  if (![object]::Equals($owner.lockStates[$lockId],'Present')) { throw 'rollback.lockState' }
}
Assert-EqualRecord $o.MAESTER_OWNED_RESOURCE_IDS $owner.resourceIds 'resourceInventory'
Assert-EqualRecord $o.MAESTER_OWNED_LOCK_IDS $owner.lockIds 'lockInventory'
$required = @($deploymentId,$jobId,$environmentId,$storageId,"$storageId/blobServices/default","$storageId/managementPolicies/default")
$roleScopes = @($runtimeId,"$storageId/blobServices/default/containers/archive","$storageId/blobServices/default/containers/latest")
$required += $roleScopes
$lockIds = @()
if ($locks) {
  $lockIds = @("$storageId/providers/Microsoft.Authorization/locks/lock-cannot-delete-storage",
    "$environmentId/providers/Microsoft.Authorization/locks/lock-cannot-delete-environment")
}
Assert-EqualRecord $owner.lockIds $lockIds 'locks'
$required += $lockIds
$tags = @{environment=$d.environmentName;solution='container-app-job';managedBy='azd';workload='maester'}
Assert-EqualRecord $t.storage @{id=$storageId;name=$o.storageAccountName;type='Microsoft.Storage/storageAccounts';tags=$tags
  properties=@{allowBlobPublicAccess=$false;allowSharedKeyAccess=$false;supportsHttpsTrafficOnly=$true}} 'storage'
Assert-EqualRecord $t.runtime @{id=$runtimeId;properties=@{publicAccess='None'}} 'privateContainer'
Assert-EqualRecord $t.executions @{jobId=$jobId;complete=$true;active=@()} 'quiescence'

$sourceList = "$root/review/packaging/source.sha256"
Assert-FilePin $sourceList $sourcePin
foreach ($line in Get-Content -LiteralPath $sourceList) {
  $hash,$name = $line -split '  ',2
  Assert-FilePin "$root/$name" $hash
}
$b = $a.baseline
Assert-Shape $b maester,lockSha256,sourceSha256,job,artifact
Assert-EqualRecord @($b.maester,$b.lockSha256,$b.sourceSha256) @('2.3.0',$stablePin,$sourcePin) 'stable'
Assert-EqualRecord $b.job $t.job 'priorJob'
$registries = @()
$vars = @{
  STORAGE_ACCOUNT_NAME=$o.storageAccountName; MAESTER_RUNTIME_STORAGE_ACCOUNT=$o.storageAccountName
  INCLUDE_EXCHANGE='false'; INCLUDE_TEAMS='false'; INCLUDE_AZURE='false'
  MAIL_RECIPIENT=''; WEB_APP_NAME=''; WEB_APP_RESOURCE_GROUP_NAME=''
  MAESTER_RUNTIME_BOOTSTRAP=''; MAESTER_RUNTIME_BLOB_NAME=''; MAESTER_RUNTIME_SHA256=''; MAESTER_RUNTIME_SIZE=''
}
if ($a.mode -ceq 'acr') {
  if ($PSBoundParameters.ContainsKey('PriorZip')) { throw 'rollback.mode' }
  Assert-Text $o.acrName '[a-z0-9]{5,50}'
  $registryId = "$base/Microsoft.ContainerRegistry/registries/$($o.acrName)"
  $required += $registryId
  $roleScopes += $registryId
  $server = "$($o.acrName).azurecr.io"
  Assert-EqualRecord $o.acrLoginServer $server 'registryOutput'
  Assert-EqualRecord $t.registry @{id=$registryId;name=$o.acrName;type='Microsoft.ContainerRegistry/registries';tags=$tags
    properties=@{loginServer=$server;adminUserEnabled=$false}} 'registry'
  $registries = @(@{server=$server;identity='system'})
  $command = @('/bin/sh','/opt/maester/Start-MaesterContainerJob.sh','acr')
  Assert-Shape $b.artifact registryId,repository,digest
  Assert-Text $b.artifact.digest 'sha256:(?!0{64})[a-f0-9]{64}'
  Assert-EqualRecord @($b.artifact.registryId,$b.artifact.repository) @($registryId,'maester') 'image'
  $image = "$server/maester@$($b.artifact.digest)"
} else {
  if ($null -ne $t.registry -or !$PriorZip) { throw 'rollback.mode' }
  Assert-EqualRecord @($o.acrName,$o.acrLoginServer) @('','') 'nonAcr'
  $image = $bootstrapImage
  $command = @('/bin/sh','-c',[IO.File]::ReadAllText("$root/scripts/Start-MaesterRuntimeBootstrap.sh"))
  # Reproduced with both stock staging functions from the reviewed 2.3.0 tree.
  $zipHash = 'c830dd40f8ba603bd19e03a16d4903790ea8a871af898cf0017d23c8003d70fe'
  $size = 143098012
  $blob = "bundles/$zipHash.zip"
  Assert-EqualRecord $b.artifact @{containerId=$runtimeId;blobName=$blob;sha256=$zipHash;size=$size} 'zip'
  if ($b.artifact.size -isnot [long] -or (Get-Item -LiteralPath $PriorZip -Force).Length -ne $size) { throw 'rollback.size' }
  $vars.MAESTER_RUNTIME_BOOTSTRAP = [Convert]::ToBase64String([IO.File]::ReadAllBytes("$root/scripts/Get-MaesterRuntimeBundle.ps1"))
  $vars.MAESTER_RUNTIME_BLOB_NAME = $blob
  $vars.MAESTER_RUNTIME_SHA256 = $zipHash
  $vars.MAESTER_RUNTIME_SIZE = [string]$size
}
# Account for every declared assignment scope without inferring a live grant.
foreach ($resource in $roleScopes) {
  $prefix = [regex]::Escape("$resource/providers/Microsoft.Authorization/roleAssignments/")
  $ids = @($owner.resourceIds | Where-Object { $_ -cmatch "\A${prefix}[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z" })
  if ($ids.Count -ne 1) { throw 'rollback.assignmentScope' }
  $required += $ids[0]
}
$inventory = [Collections.Generic.HashSet[string]]::new([string[]]$required,[StringComparer]::Ordinal)
if (!$inventory.SetEquals([string[]]$owner.resourceIds)) { throw 'rollback.inventory' }
$container = $t.job.properties.template.containers[0]
if ($container.env -isnot [array] -or $container.env.Count -ne $vars.Count) { throw 'rollback.env' }
$remaining = [Collections.Generic.HashSet[string]]::new([string[]]$vars.Keys,[StringComparer]::Ordinal)
foreach ($entry in $container.env) {
  Assert-Shape $entry name,value
  if ($entry.name -isnot [string] -or !$remaining.Remove($entry.name) -or
      ![object]::Equals($vars[$entry.name],$entry.value)) { throw 'rollback.setting' }
}
$expected = @{
  id=$jobId;name=$o.containerAppJobName;type='Microsoft.App/jobs';tags=$tags
  identity=@{type='SystemAssigned';principalId=$scope.principalId;tenantId=$TenantId}
  properties=@{
    provisioningState='Succeeded';environmentId=$environmentId
    configuration=@{triggerType='Manual';manualTriggerConfig=@{parallelism=1;replicaCompletionCount=1}
      replicaRetryLimit=1;replicaTimeout=3600;registries=$registries}
    template=@{containers=@(@{name='maester';image=$image;command=$command;args=@();env=$container.env
      resources=@{cpu=1;memory='2Gi'}})}
  }
}
Assert-EqualRecord $t.job $expected 'template'
# Both existing deployment resolvers receive only the two supplied resources.
. "$root/scripts/Resolve-DeploymentTargets.ps1"
$resolve = @{
  EnvironmentValues=$o;SubscriptionId=$d.subscriptionId;ResourceGroupName=$d.resourceGroupName
  EnvironmentName=$d.environmentName;SolutionName='container-app-job'
  GetResource={
    param($Uri)
    if ($Uri -ceq "${jobId}?api-version=2024-03-01") { return $t.job }
    if ($Uri -ceq "${storageId}?api-version=2023-05-01") { return $t.storage }
    throw 'rollback.lookup'
  }
}
$null = Resolve-MaesterMainDeploymentTarget @resolve -NameOutput containerAppJobName -PrincipalOutput containerAppJobPrincipalId -ProviderType Microsoft.App/jobs -ApiVersion '2024-03-01'
$null = Resolve-MaesterDeploymentTargets @resolve
if ($a.mode -ceq 'nonacr') { Assert-FilePin $PriorZip $zipHash }
[pscustomobject]@{
  Status='ConsistentSuppliedEvidence';Mode=$a.mode;ApprovalSha256=$ExpectedApprovalSha256
  DeploymentSha256=$a.deploymentSha256;ObservationSha256=$a.observationSha256
  NativeProof=$false;ActivationAuthorized=$false;RollbackPerformed=$false
}
