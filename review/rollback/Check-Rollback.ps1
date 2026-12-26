#Requires -Version 7.6
# Standalone offline synthetic controls. Only the fixture writer uses temporary files.
param([Parameter(Mandatory)][string]$StableZip)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$root = [IO.Path]::GetFullPath("$PSScriptRoot/../..")
$reader = "$PSScriptRoot/Test-CajRollbackEvidence.ps1"
$work = [IO.Directory]::CreateTempSubdirectory('rollback-test-').FullName
$tenant = '11111111-1111-1111-1111-111111111111'
$sub = '22222222-2222-2222-2222-222222222222'
$principal = '33333333-3333-3333-3333-333333333333'
$owner = '44444444-4444-4444-4444-444444444444'
$rg = "/subscriptions/$sub/resourceGroups/rg-review"
$base = "$rg/providers"
$job = "$base/Microsoft.App/jobs/caj-review"
$store = "$base/Microsoft.Storage/storageAccounts/offlinefixture"
$runtime = "$store/blobServices/default/containers/runtime"
$cae = "$base/Microsoft.App/managedEnvironments/cae-review"
$acr = "$base/Microsoft.ContainerRegistry/registries/fixtureacr"
$deploymentId = "$base/Microsoft.Resources/deployments/maester-resources"
$correlation = '55555555-5555-5555-5555-555555555555'
$tags = @{environment='review';solution='container-app-job';workload='maester';managedBy='azd'}
function Save-Json($Path,$Record) {
  [IO.File]::WriteAllText($Path,(ConvertTo-Json -InputObject $Record -Depth 30 -Compress))
  (Get-FileHash -LiteralPath $Path).Hash.ToLowerInvariant()
}
function New-Fixture($mode) {
  $resources = @($job,$store,$runtime,$cae,"$store/blobServices/default/containers/archive","$store/blobServices/default/containers/latest")
  $registries = @()
  $registry = $null
  $server = $name = $blob = $hash = $size = $loader = ''
  if ($mode -eq 'acr') {
    $resources += $acr
    $name = 'fixtureacr'
    $server = 'fixtureacr.azurecr.io'
    $registry = @{id=$acr;name=$name;type='Microsoft.ContainerRegistry/registries';tags=$tags
      properties=@{loginServer=$server;adminUserEnabled=$false}}
    $registries = @(@{server=$server;identity='system'})
    $artifact = @{registryId=$acr;repository='maester';digest="sha256:$('a'*64)"}
    $image = "fixtureacr.azurecr.io/maester@$($artifact.digest)"
    $command = @('/bin/sh','/opt/maester/Start-MaesterContainerJob.sh','acr')
  } else {
    $hash = (Get-FileHash -LiteralPath $StableZip).Hash.ToLowerInvariant()
    $blob = "bundles/$hash.zip"
    $size = [string](Get-Item -LiteralPath $StableZip).Length
    $artifact = @{containerId=$runtime;blobName=$blob;sha256=$hash;size=[long]$size}
    $image = 'mcr.microsoft.com/azure-powershell@sha256:3459545c448b8ae639370b3cf46e1816a3d68a045e45b96ba25e46e8de815581'
    $command = @('/bin/sh','-c',[IO.File]::ReadAllText("$root/scripts/Start-MaesterRuntimeBootstrap.sh"))
    $loader = [Convert]::ToBase64String([IO.File]::ReadAllBytes("$root/scripts/Get-MaesterRuntimeBundle.ps1"))
  }
  $lockIds = @("$store/providers/Microsoft.Authorization/locks/lock-cannot-delete-storage",
    "$cae/providers/Microsoft.Authorization/locks/lock-cannot-delete-environment")
  $resources += @($deploymentId,"$store/blobServices/default","$store/managementPolicies/default") + $lockIds
  $scopes = @($runtime,"$store/blobServices/default/containers/archive","$store/blobServices/default/containers/latest")
  if ($mode -eq 'acr') { $scopes += $acr }
  $n = 0
  foreach ($scope in $scopes) {
    $n++
    $resources += "$scope/providers/Microsoft.Authorization/roleAssignments/aaaaaaab-1111-2222-3333-00000000000$n"
  }
  $deployment = @{
    deployment=@{
      id=$deploymentId;correlationId=$correlation;provisioningState='Succeeded'
      parameters=@{
        environmentName='review';jobTriggerType='Manual';userAssignedIdentityResourceId=''
        enableResourceLocks=$true;includeACROption=($mode -eq 'acr').ToString().ToLowerInvariant()
        includeExchangeOption='false';includeTeamsOption='false';includeAzureOption='false'
        includeWebAppOption='false';mailRecipient=''
        imageName='mcr.microsoft.com/azure-powershell@sha256:3459545c448b8ae639370b3cf46e1816a3d68a045e45b96ba25e46e8de815581'
      }
    }
    tenantId=$tenant;subscriptionId=$sub;resourceGroupName='rg-review';environmentName='review'
    outputs=@{
      containerAppJobName='caj-review';containerAppJobPrincipalId=$principal;managedEnvironmentName='cae-review'
      STORAGE_ACCOUNT_NAME='offlinefixture';storageAccountName='offlinefixture';WEB_APP_ENABLED='false';WEB_APP_NAME=''
      acrName=$name;acrLoginServer=$server;MAESTER_INFRASTRUCTURE_OWNERSHIP_ID=$owner
      MAESTER_OWNED_RESOURCE_IDS=$resources;MAESTER_OWNED_LOCK_IDS=$lockIds
    }
    ownership=@{
      schemaVersion=1;state='Ready';ownershipId=$owner;createdAt='2026-01-01T00:00:00.0000000+00:00'
      sourceHash='2d1455703268cfa89fa28d36ae6f145793edc92259b450a5d09f736da8380db7'
      preexistenceStatus=404;createStatus=201;externalSetupStarted=$false;resourceIds=$resources;lockIds=$lockIds;lockStates=@{($lockIds[0])='Present';($lockIds[1])='Present'}
      binding=@{tenantId=$tenant;subscriptionId=$sub;resourceGroupId=$rg;environmentName='review';solutionName='container-app-job'}
    }
  }
  $values = [ordered]@{
    MAESTER_RUNTIME_BOOTSTRAP=$loader;MAESTER_RUNTIME_STORAGE_ACCOUNT='offlinefixture'
    MAESTER_RUNTIME_BLOB_NAME=$blob;MAESTER_RUNTIME_SHA256=$hash;MAESTER_RUNTIME_SIZE=$size
    STORAGE_ACCOUNT_NAME='offlinefixture';INCLUDE_EXCHANGE='false';INCLUDE_TEAMS='false';INCLUDE_AZURE='false'
    MAIL_RECIPIENT='';WEB_APP_NAME='';WEB_APP_RESOURCE_GROUP_NAME=''
  }
  $target = @{
    tenantId=$tenant;correlationId=$correlation;executions=@{jobId=$job;complete=$true;active=@()}
    group=@{StatusCode=200;Value=@{id=$rg;tags=@{'maester-ownership-id'=$owner;'azd-env-name'='review'};properties=@{provisioningState='Succeeded'}}}
    registry=$registry;runtime=@{id=$runtime;properties=@{publicAccess='None'}}
    storage=@{id=$store;name='offlinefixture';type='Microsoft.Storage/storageAccounts';tags=$tags.Clone()
      properties=@{allowBlobPublicAccess=$false;allowSharedKeyAccess=$false;supportsHttpsTrafficOnly=$true}}
    job=@{
      id=$job;name='caj-review';type='Microsoft.App/jobs';tags=$tags.Clone()
      identity=@{type='SystemAssigned';principalId=$principal;tenantId=$tenant}
      properties=@{
        provisioningState='Succeeded';environmentId=$cae
        configuration=@{triggerType='Manual';manualTriggerConfig=@{parallelism=1;replicaCompletionCount=1}
          replicaRetryLimit=1;replicaTimeout=3600;registries=$registries}
        template=@{containers=@(@{name='maester';image=$image;command=$command;args=@()
          env=@(foreach ($k in $values.Keys) { @{name=$k;value=$values[$k]} });resources=@{cpu=1;memory='2Gi'}})}
      }
    }
  }
  $approval = @{
    schema='caj-rollback-review.v1';approvalRef='synthetic-only';mode=$mode;decision='ApprovedForOfflineReview'
    scope=@{deploymentId=$deploymentId;correlationId=$correlation;tenantId=$tenant;jobId=$job;ownershipId=$owner;principalId=$principal}
    baseline=@{maester='2.3.0';lockSha256=(Get-FileHash "$root/runtime-packages.lock.json").Hash.ToLowerInvariant()
      sourceSha256=(Get-FileHash "$root/review/packaging/source.sha256").Hash.ToLowerInvariant()
      job=$target.job;artifact=$artifact}
  }
  ConvertTo-Json -InputObject @{deployment=$deployment;target=$target;approval=$approval} -Depth 30 -Compress
}

function Test-Variant($label, [scriptblock]$change, $reason) {
  $data = ConvertFrom-Json -InputObject $fixture -AsHashtable -DateKind String
  $d = $data.deployment
  $t = $data.target
  $a = $data.approval
  $p = $t.job.properties
  $c = $p.template.containers[0]
  $params = @{
    TenantId=$tenant;JobResourceId=$job;ApprovalPath="$work/approval.json"
    DeploymentPath="$work/deployment.json";ObservationPath="$work/target.json"
  }
  if ($mode -eq 'nonacr') { $params.PriorZip = $StableZip }
  & $change
  # Most negatives update both job copies and every digest to reach the semantic checks.
  if ($label -ne 'prior-state') { $a.baseline.job = $t.job }
  $a.deploymentSha256 = Save-Json $params.DeploymentPath $d
  $a.observationSha256 = Save-Json $params.ObservationPath $t
  $params.ExpectedApprovalSha256 = Save-Json $params.ApprovalPath $a
  if ($label -eq 'stale-pin') { $params.ExpectedApprovalSha256 = '0'*64 }
  if ($label -eq 'changed-observation') { [IO.File]::AppendAllText($params.ObservationPath,' ') }
  if ($label -eq 'duplicate-key') {
    $text = [IO.File]::ReadAllText($params.ApprovalPath)
    [IO.File]::WriteAllText($params.ApprovalPath,'{"mode":"acr",'+$text.Substring(1))
    $params.ExpectedApprovalSha256 = (Get-FileHash $params.ApprovalPath).Hash.ToLowerInvariant()
  }
  try { $result = & $reader @params }
  catch {
    if (!$reason -or $_.Exception.Message -notmatch $reason) { throw }
    Write-Output "REJECT $mode $label"
    return
  }
  if ($reason) { throw "Accepted $mode $label" }
  if (@($result).Count -ne 1 -or $result.Status -cne 'ConsistentSuppliedEvidence' -or $result.NativeProof -ne $false -or
      $result.RollbackPerformed -ne $false -or $result.ActivationAuthorized -ne $false -or $result.Mode -cne $mode) {
    throw 'Unexpected decision'
  }
  Write-Output "PASS $mode observation only"
}

try {
  foreach ($mode in 'acr','nonacr') {
    $fixture = New-Fixture $mode
    Test-Variant valid {}
    Test-Variant stale-pin {} 'rollback.digest'
    Test-Variant changed-observation {} 'rollback.digest'
    Test-Variant duplicate-key {} 'duplicate'
    Test-Variant extra-field { $a.allowActivation=$true } 'rollback.fields'
    Test-Variant different-job { $params.JobResourceId+="-other" } 'rollback.selection'
    Test-Variant tenant { $t.tenantId=$sub } 'rollback.selection'
    Test-Variant wrong-scope { $a.scope.principalId=$tenant } 'rollback.approvalScope'
    Test-Variant principal { $t.job.identity.principalId=$tenant } 'rollback.template'
    Test-Variant no-system { $t.job.identity.type='UserAssigned' } 'rollback.template'
    Test-Variant unrelated-job { $t.job.id+="-other" } 'rollback.template'
    Test-Variant environment { $p.environmentId+="-other" } 'rollback.template'
    Test-Variant tags { $t.job.tags.managedBy='other' } 'rollback.template'
    Test-Variant storage { $t.storage.tags.solution='other' } 'rollback.storage'
    Test-Variant wrong-group { $t.group.Value.tags['maester-ownership-id']=$tenant } 'ownership marker'
    Test-Variant group-unverified { $t.group.StatusCode=404 } 'ownership marker'
    Test-Variant missing-owner { $d.ownership.state='Pending' } 'Unfinished'
    Test-Variant infra { $d.ownership.sourceHash='f'*64 } 'rollback.infra'
    Test-Variant incomplete-inventory {
      $d.ownership.resourceIds=@($d.ownership.resourceIds | Where-Object { $_ -ne $job })
      $d.outputs.MAESTER_OWNED_RESOURCE_IDS=$d.ownership.resourceIds
    } 'rollback.inventory'
    Test-Variant pending { $a.decision='Pending' } 'rollback.value'
    Test-Variant other-attempt { $d.deployment.correlationId=$sub } 'rollback.deployment'
    Test-Variant other-deployment { $d.deployment.id+='2' } 'rollback.deployment'
    Test-Variant mode-option { $d.deployment.parameters.includeACROption='unknown' } 'rollback.deployment'
    Test-Variant deployment-trigger { $d.deployment.parameters.jobTriggerType='Schedule' } 'rollback.deployment'
    Test-Variant unproven-lock { $d.ownership.lockStates[$d.ownership.lockIds[0]]='Removed' } 'rollback.lockState'
    Test-Variant lock-drift { $d.deployment.parameters.enableResourceLocks=$false } 'rollback.locks'
    Test-Variant assignment-scope {
      $d.ownership.resourceIds=@($d.ownership.resourceIds | Where-Object { $_ -notlike '*/roleAssignments/*' })
      $d.outputs.MAESTER_OWNED_RESOURCE_IDS=$d.ownership.resourceIds
    } 'rollback.assignmentScope'
    Test-Variant scheduled { $p.configuration.triggerType='Schedule' } 'rollback.template'
    Test-Variant hidden-schedule { $p.configuration.scheduleTriggerConfig=@{} } 'rollback.template'
    Test-Variant active { $t.executions.active=@('running') } 'rollback.quiescence'
    Test-Variant incomplete-list { $t.executions.complete=$false } 'rollback.quiescence'
    Test-Variant missing-executions { $t.Remove('executions') } 'rollback.fields'
    Test-Variant other-list { $t.executions.jobId+="-other" } 'rollback.quiescence'
    Test-Variant configuration { $p.configuration.replicaRetryLimit=0 } 'rollback.template'
    Test-Variant extra-container { $p.template.containers+=@($c) } 'rollback.template'
    Test-Variant activation { $c.command+='-EnableMaester300Evidence' } 'rollback.template'
    Test-Variant args { $c.args=@('-EnableApprovedDrift') } 'rollback.template'
    Test-Variant secret { $c.env[0].secretRef='unresolved' } 'rollback.fields'
    Test-Variant duplicate-env { $c.env[1]=$c.env[0] } 'rollback.setting'
    Test-Variant alias-env { $c.env[1].name=$c.env[1].name.ToLowerInvariant() } 'rollback.setting'
    Test-Variant unknown-env { $c.env[1].name='PSModulePath' } 'rollback.setting'
    Test-Variant missing-env { $c.env=$c.env[1..11] } 'rollback.env'
    Test-Variant workload { $c.env[6].value='true' } 'rollback.setting'
    Test-Variant mail { $c.env[9].value='other' } 'rollback.setting'
    Test-Variant prior-state { $a.baseline.job.identity.principalId=$tenant } 'rollback.priorJob'
    Test-Variant prior-lock { $a.baseline.lockSha256='a'*64 } 'rollback.stable'
    Test-Variant prior-source { $a.baseline.sourceSha256='a'*64 } 'rollback.stable'
    Test-Variant candidate { $a.baseline.maester='3.0.0' } 'rollback.stable'
    if ($mode -eq 'acr') {
      Test-Variant registry { $t.registry.properties.loginServer='other.azurecr.io' } 'rollback.registry'
      Test-Variant output { $d.outputs.acrLoginServer='other.azurecr.io' } 'rollback.registryOutput'
      Test-Variant owner { $t.registry.tags.Remove('workload') } 'rollback.registry'
      Test-Variant unowned { $a.baseline.artifact.registryId+='2' } 'rollback.image'
      Test-Variant mutable { $c.image='fixtureacr.azurecr.io/maester:latest' } 'rollback.template'
      Test-Variant substitution { $a.baseline.artifact.digest="sha256:$('b'*64)" } 'rollback.template'
      Test-Variant zero { $a.baseline.artifact.digest="sha256:$('0'*64)" } 'rollback.value'
      Test-Variant pull-identity { $p.configuration.registries[0].identity='other' } 'rollback.template'
    } else {
      Test-Variant public { $t.runtime.properties.publicAccess='Blob' } 'rollback.privateContainer'
      Test-Variant shared-key { $t.storage.properties.allowSharedKeyAccess=$true } 'rollback.storage'
      Test-Variant wrong-account { $c.env[1].value='other' } 'rollback.setting'
      Test-Variant other-blob { $c.env[2].value='bundles/other.zip' } 'rollback.setting'
      Test-Variant hash { $c.env[3].value='b'*64 } 'rollback.setting'
      Test-Variant size { $c.env[4].value='1' } 'rollback.setting'
      Test-Variant bootstrap { $c.env[0].value+='A' } 'rollback.setting'
      Test-Variant outer { $c.command[2]+=' ' } 'rollback.template'
      Test-Variant scope { $a.baseline.artifact.containerId+='2' } 'rollback.zip'
      Test-Variant missing-zip { $params.Remove('PriorZip') } 'rollback.mode'
      $bad = "$work/bad.zip"
      $file = [IO.File]::Create($bad)
      try { $file.SetLength((Get-Item -LiteralPath $StableZip).Length) } finally { $file.Dispose() }
      Test-Variant corrupt-zip { $params.PriorZip=$bad } 'rollback.filePin'
    }
  }
} finally { Remove-Item -LiteralPath $work -Recurse -Force }
