#Requires -Version 7.6
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('Initialize', 'Record')][string]$Phase,
    [Parameter(Mandatory)][guid]$SubscriptionId,
    [Parameter(Mandatory)][guid]$TenantId,
    [Parameter(Mandatory)][ValidatePattern('\A[A-Za-z0-9][A-Za-z0-9_.()-]{0,89}\z')][string]$ResourceGroupName,
    [Parameter(Mandatory)][ValidatePattern('\A[a-z0-9]{3,24}\z')][string]$StorageAccountName,
    [Parameter(Mandatory)][ValidatePattern('\A[a-z0-9][a-z0-9-]{0,31}\z')][string]$PublisherJobName,
    [Parameter(Mandatory)][guid]$ExpectedPublisherPrincipalId,
    [Parameter(Mandatory)][ValidatePattern('\A[A-Za-z0-9][A-Za-z0-9._-]{0,63}\z')][string]$EnvironmentName,
    [Parameter(Mandatory)][ValidatePattern('\A(?:mcr\.microsoft\.com|docker\.io|ghcr\.io)/[a-z0-9/._-]+@sha256:[0-9a-f]{64}\z')][string]$WorkerImage,
    [Parameter(Mandatory)][ValidatePattern('\A(?:mcr\.microsoft\.com|docker\.io|ghcr\.io)/[a-z0-9/._-]+@sha256:[0-9a-f]{64}\z')][string]$CaddyImage,
    [ValidateRange(1, 3)][int]$ReplicaFloor = 1,
    [Parameter(Mandatory)][string]$ReceiptPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ($SubscriptionId -eq [guid]::Empty -or $TenantId -eq [guid]::Empty -or $ExpectedPublisherPrincipalId -eq [guid]::Empty) {
    throw 'Explicit subscription, tenant and expected publisher principal are required.'
}

Import-Module (Join-Path $PSScriptRoot 'vendor/Azd.MaesterHooks/Maester-SetupHelpers.psm1') -Force
$armToken = Get-AzCliAccessToken -Resource 'https://management.azure.com/' -SubscriptionId $SubscriptionId -TenantId $TenantId
if (-not $armToken) { throw 'Could not acquire an exact Azure ARM token.' }
$armHeaders = @{ Authorization = "Bearer $armToken" }
$subscriptionPath = "/subscriptions/$SubscriptionId"
$groupPath = "$subscriptionPath/resourceGroups/$ResourceGroupName"
$storagePath = "$groupPath/providers/Microsoft.Storage/storageAccounts/$StorageAccountName"
$projectionPath = "$storagePath/blobServices/default/containers/viewer-projection"
$jobPath = "$groupPath/providers/Microsoft.App/jobs/$PublisherJobName"
$intendedParameters = [ordered]@{
    publisherJobName = $PublisherJobName; expectedPublisherPrincipalId = $ExpectedPublisherPrincipalId.ToString()
    tenantId = $TenantId.ToString(); storageAccountName = $StorageAccountName; environmentName = $EnvironmentName
    workerImage = $WorkerImage; caddyImage = $CaddyImage; replicaFloor = $ReplicaFloor
}

function Read-ViewerArm {
    param([string]$Path)
    Invoke-RestMethod -Method Get -Uri "https://management.azure.com$Path" -Headers $armHeaders -MaximumRedirection 0
}

function Test-ViewerScalarEqual {
    param($Actual, $Expected, [switch]$IgnoreCase)
    if ($Expected -is [string]) {
        if ($Actual -isnot [string]) { return $false }
        $comparison = if ($IgnoreCase) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
        return [string]::Equals($Actual, $Expected, $comparison)
    }
    if ($Expected -is [bool]) { return ($Actual -is [bool] -and $Actual -eq $Expected) }
    return (($Expected -is [int] -or $Expected -is [long]) -and
        ($Actual -is [int] -or $Actual -is [long]) -and $Actual -eq $Expected)
}

function Assert-ViewerStageTarget {
    $subscription = Read-ViewerArm "${subscriptionPath}?api-version=2022-12-01"
    if (-not (Test-ViewerScalarEqual $subscription.subscriptionId $SubscriptionId.ToString() -IgnoreCase) -or
        -not (Test-ViewerScalarEqual $subscription.tenantId $TenantId.ToString() -IgnoreCase) -or
        -not (Test-ViewerScalarEqual $subscription.state 'Enabled')) {
        throw 'Azure subscription and tenant do not match an enabled target.'
    }
    $storage = Read-ViewerArm "${storagePath}?api-version=2023-05-01"
    if (-not (Test-ViewerScalarEqual $storage.id $storagePath -IgnoreCase) -or
        -not (Test-ViewerScalarEqual $storage.properties.allowSharedKeyAccess $false) -or
        -not (Test-ViewerScalarEqual $storage.properties.allowBlobPublicAccess $false)) {
        throw 'Expected the exact private keyless storage account.'
    }
}

function Read-VerifiedViewerPublisher {
    $publisher = Read-ViewerArm "${jobPath}?api-version=2024-03-01"
    if (-not (Test-ViewerScalarEqual $publisher.id $jobPath -IgnoreCase) -or -not (Test-ViewerScalarEqual $publisher.identity.type 'SystemAssigned') -or
        -not (Test-ViewerScalarEqual $publisher.identity.principalId $ExpectedPublisherPrincipalId.ToString() -IgnoreCase) -or -not (Test-ViewerScalarEqual $publisher.identity.tenantId $TenantId.ToString() -IgnoreCase)) {
        throw 'The exact publisher job identity no longer matches the receipt.'
    }
    $containers = $publisher.properties.template.containers
    if ($containers -isnot [array] -or $containers.Count -ne 1 -or $containers[0].env -isnot [array]) {
        throw 'The publisher must have one container with an explicit storage setting.'
    }
    $storageSettings = @($containers[0].env | Where-Object { Test-ViewerScalarEqual $_.name 'STORAGE_ACCOUNT_NAME' })
    if ($storageSettings.Count -ne 1 -or -not (Test-ViewerScalarEqual $storageSettings[0].value $StorageAccountName)) {
        throw 'The publisher storage setting does not match the selected account.'
    }
    $setting = $storageSettings[0]
    if ($setting.PSObject.Properties['secretRef'] -and $null -ne $setting.secretRef -and
        -not (Test-ViewerScalarEqual $setting.secretRef '')) {
        throw 'The publisher storage setting must be a literal value without a secret reference.'
    }
    $publisher
}

function Assert-ViewerDeploymentParameters {
    param($Parameters, [System.Collections.IDictionary]$Expected)
    foreach ($key in $Expected.Keys) {
        if (-not $Parameters.PSObject.Properties[$key] -or -not (Test-ViewerScalarEqual $Parameters.$key.value $Expected[$key])) {
            throw "Viewer deployment parameters differ from the receipt binding: $key."
        }
    }
}

function Add-ViewerStageEvent {
    param([System.Collections.IDictionary]$Event)
    $Event.recordedUtc = [datetimeoffset]::UtcNow.ToString('o')
    $bytes = [Text.Encoding]::UTF8.GetBytes(($Event | ConvertTo-Json -Compress -Depth 8) + "`n")
    $receipt.Write($bytes)
    $receipt.Flush($true)
}

Assert-ViewerStageTarget
if ($Phase -eq 'Initialize') { $null = Read-VerifiedViewerPublisher }
$receiptPathFull = [IO.Path]::GetFullPath($ReceiptPath)
$mode = if ($Phase -eq 'Initialize') { [IO.FileMode]::CreateNew } else { [IO.FileMode]::Open }
$receiptOptions = [IO.FileStreamOptions]@{ Mode = $mode; Access = [IO.FileAccess]::ReadWrite; Share = [IO.FileShare]::None }
if ($Phase -eq 'Initialize' -and -not $IsWindows) {
    $receiptOptions.UnixCreateMode = [IO.UnixFileMode]::UserRead -bor [IO.UnixFileMode]::UserWrite
}
$receipt = [IO.FileStream]::new($receiptPathFull, $receiptOptions)
try {
    if ($Phase -eq 'Initialize') {
        $owner = [guid]::NewGuid().ToString('N')
        $deploymentName = "maester-viewer-$owner"
        Add-ViewerStageEvent ([ordered]@{
            kind = 'Binding'; contentPolicy = 'maester-viewer-content-v3'; subscriptionId = $SubscriptionId.ToString(); tenantId = $TenantId.ToString()
            storageId = $storagePath; projectionId = $projectionPath; marker = $owner; deploymentName = $deploymentName
            parameters = $intendedParameters
        })
        $storageToken = Get-AzCliAccessToken -Resource 'https://storage.azure.com/' -SubscriptionId $SubscriptionId -TenantId $TenantId
        if (-not $storageToken) { throw 'Could not acquire an exact Azure Storage token.' }
        $blobHeaders = @{
            Authorization = "Bearer $storageToken"; 'x-ms-version' = '2023-11-03'
            'x-ms-date' = [datetime]::UtcNow.ToString('R'); 'x-ms-meta-azdviewerstage' = $owner
        }
        try {
            Assert-ViewerStageTarget
            $null = Read-VerifiedViewerPublisher
            $response = Invoke-WebRequest -Uri "https://$StorageAccountName.blob.core.windows.net/viewer-projection?restype=container" `
                -Method Put -Headers $blobHeaders -SkipHttpErrorCheck -MaximumRedirection 0
        } finally {
            $blobHeaders.Clear()
            $storageToken = $null
        }
        $status = [int]$response.StatusCode
        $storageErrors = @($response.Headers['x-ms-error-code'])
        $alreadyExists = $status -eq 409 -and $storageErrors.Count -eq 1 -and (Test-ViewerScalarEqual $storageErrors[0] 'ContainerAlreadyExists')
        if ($status -ne 201 -and -not $alreadyExists) {
            throw "Projection creation did not return a confirmed result (HTTP $status). Inspect the exact target without replaying the write."
        }
        $container = Read-ViewerArm "${projectionPath}?api-version=2023-05-01"
        if (-not (Test-ViewerScalarEqual $container.id $projectionPath -IgnoreCase) -or -not (Test-ViewerScalarEqual $container.properties.publicAccess 'None') -or
            ($status -eq 201 -and -not (Test-ViewerScalarEqual $container.properties.metadata.azdviewerstage $owner))) {
            throw 'Projection container readback does not confirm the expected private target and ownership marker.'
        }
        Add-ViewerStageEvent ([ordered]@{
            kind = 'ProjectionContainer'; id = $projectionPath; statusCode = $status
            ownership = if ($status -eq 201) { 'Created' } else { 'Adopted' }
        })
        [pscustomobject]@{ DeploymentName = $deploymentName; ProjectionId = $projectionPath; ReceiptPath = $receiptPathFull }
        return
    }

    $reader = [IO.StreamReader]::new($receipt, [Text.Encoding]::UTF8, $true, 4096, $true)
    try { $events = @($reader.ReadToEnd().Split("`n", [StringSplitOptions]::RemoveEmptyEntries) | ConvertFrom-Json -AsHashtable) }
    finally { $reader.Dispose() }
    if ($events.Count -ne 2 -or $events[0] -isnot [Collections.IDictionary] -or $events[1] -isnot [Collections.IDictionary]) {
        throw 'Projection receipt is unresolved or belongs to a different target.'
    }
    $binding = $events[0]
    $containerReceipt = $events[1]
    $containerWasCreated = (Test-ViewerScalarEqual $containerReceipt.statusCode 201) -and (Test-ViewerScalarEqual $containerReceipt.ownership 'Created')
    $containerWasAdopted = (Test-ViewerScalarEqual $containerReceipt.statusCode 409) -and (Test-ViewerScalarEqual $containerReceipt.ownership 'Adopted')
    if (-not (Test-ViewerScalarEqual $binding.kind 'Binding') -or
        -not (Test-ViewerScalarEqual $binding.contentPolicy 'maester-viewer-content-v3') -or
        -not (Test-ViewerScalarEqual $containerReceipt.kind 'ProjectionContainer') -or
        -not (Test-ViewerScalarEqual $binding.subscriptionId $SubscriptionId.ToString()) -or
        -not (Test-ViewerScalarEqual $binding.tenantId $TenantId.ToString()) -or
        -not (Test-ViewerScalarEqual $binding.storageId $storagePath -IgnoreCase) -or
        -not (Test-ViewerScalarEqual $binding.projectionId $projectionPath -IgnoreCase) -or
        -not (Test-ViewerScalarEqual $containerReceipt.id $projectionPath -IgnoreCase) -or
        $binding.deploymentName -isnot [string] -or $binding.deploymentName -cnotmatch '\Amaester-viewer-[0-9a-f]{32}\z' -or
        -not (Test-ViewerScalarEqual $binding.marker $binding.deploymentName.Substring('maester-viewer-'.Length)) -or
        $binding.parameters -isnot [Collections.IDictionary] -or -not ($containerWasCreated -or $containerWasAdopted)) {
        throw 'Projection receipt is unresolved or belongs to a different target.'
    }
    foreach ($key in $intendedParameters.Keys) {
        if (-not (Test-ViewerScalarEqual $binding.parameters[$key] $intendedParameters[$key])) {
            throw "Record inputs differ from the initial viewer receipt binding: $key."
        }
    }
    $container = Read-ViewerArm "${projectionPath}?api-version=2023-05-01"
    if (-not (Test-ViewerScalarEqual $container.id $projectionPath -IgnoreCase) -or
        -not (Test-ViewerScalarEqual $container.properties.publicAccess 'None') -or
        ($containerWasCreated -and -not (Test-ViewerScalarEqual $container.properties.metadata.azdviewerstage $binding.marker))) {
        throw 'The private projection container no longer matches its receipt.'
    }
    $deploymentPath = "$groupPath/providers/Microsoft.Resources/deployments/$($binding.deploymentName)"
    $deployment = Read-ViewerArm "${deploymentPath}?api-version=2025-04-01"
    if (-not (Test-ViewerScalarEqual $deployment.id $deploymentPath -IgnoreCase) -or -not (Test-ViewerScalarEqual $deployment.properties.provisioningState 'Succeeded')) {
        throw 'The exact private foundation deployment has not succeeded.'
    }
    Assert-ViewerDeploymentParameters -Parameters $deployment.properties.parameters -Expected $intendedParameters
    $outputs = $deployment.properties.outputs
    $nestedName = $outputs.viewerDeploymentName.value
    if (-not (Test-ViewerScalarEqual $outputs.projectionContainerId.value $projectionPath -IgnoreCase) -or $nestedName -isnot [string] -or $nestedName -cnotmatch '\Amaester-private-viewer-[0-9a-z]+\z') {
        throw 'Deployment readback does not match the selected projection foundation.'
    }
    $ids = [ordered]@{
        PublisherRole = $outputs.publisherRoleId.value
        ViewerRole = $outputs.viewerReaderRoleId.value
        ViewerApp = $outputs.viewerAppId.value
        ViewerIdentity = $outputs.viewerIdentityId.value
    }
    $expectedPrefixes = [ordered]@{
        PublisherRole = "$projectionPath/providers/Microsoft.Authorization/roleAssignments/"
        ViewerRole = "$projectionPath/providers/Microsoft.Authorization/roleAssignments/"
        ViewerApp = "$groupPath/providers/Microsoft.App/containerApps/capp-maester-viewer-"
        ViewerIdentity = "$groupPath/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-maester-viewer-"
    }
    if (@($ids.Values | Sort-Object -Unique).Count -ne $ids.Count) { throw 'Deployment returned duplicate resource IDs.' }
    foreach ($name in $ids.Keys) {
        if ($ids[$name] -isnot [string] -or $ids[$name] -notmatch ('\A' + [regex]::Escape($expectedPrefixes[$name]) + '[a-z0-9-]+\z')) {
            throw 'Deployment returned a resource outside the selected stage.'
        }
    }
    $nestedPath = "$groupPath/providers/Microsoft.Resources/deployments/$nestedName"
    $parentOperations = Read-ViewerArm "$deploymentPath/operations?api-version=2025-04-01"
    $linkedOperation = @($parentOperations.value.properties | Where-Object {
        $_.PSObject.Properties['targetResource'] -and (Test-ViewerScalarEqual $_.targetResource.id $nestedPath -IgnoreCase) -and
        (Test-ViewerScalarEqual $_.targetResource.resourceType 'Microsoft.Resources/deployments' -IgnoreCase) -and (Test-ViewerScalarEqual $_.provisioningState 'Succeeded')
    })
    if ($linkedOperation.Count -ne 1) { throw 'Could not link the private viewer deployment to a succeeded parent operation.' }

    $child = Read-ViewerArm "${nestedPath}?api-version=2025-04-01"
    if (-not (Test-ViewerScalarEqual $child.id $nestedPath -IgnoreCase) -or -not (Test-ViewerScalarEqual $child.properties.provisioningState 'Succeeded') -or
        -not (Test-ViewerScalarEqual $child.properties.outputs.viewerAppResourceId.value $ids.ViewerApp -IgnoreCase) -or
        -not (Test-ViewerScalarEqual $child.properties.outputs.viewerIdentityResourceId.value $ids.ViewerIdentity -IgnoreCase) -or
        -not (Test-ViewerScalarEqual $child.properties.outputs.projectionContainerResourceId.value $projectionPath -IgnoreCase)) {
        throw 'Private viewer child deployment differs from the parent receipt outputs.'
    }
    $publisher = Read-VerifiedViewerPublisher
    $childParameters = [ordered]@{
        managedEnvironmentResourceId = $publisher.properties.environmentId; location = $publisher.location
        storageAccountName = $StorageAccountName; storageAccountResourceId = $storagePath
        projectionContainerName = 'viewer-projection'; tenantId = $TenantId.ToString(); environmentName = $EnvironmentName
        workerImage = $WorkerImage; caddyImage = $CaddyImage; replicaFloor = $ReplicaFloor
    }
    Assert-ViewerDeploymentParameters -Parameters $child.properties.parameters -Expected $childParameters
    $operationSets = @($parentOperations; (Read-ViewerArm "$nestedPath/operations?api-version=2025-04-01"))
    foreach ($set in $operationSets) {
        if ($set.PSObject.Properties['nextLink'] -and $set.nextLink) { throw 'Deployment operations are incomplete.' }
    }
    $observed = @($operationSets.value.properties | Where-Object { $_.PSObject.Properties['targetResource'] -and $_.targetResource })
    $resources = foreach ($name in $ids.Keys) {
        $operations = @($observed | Where-Object { (Test-ViewerScalarEqual $_.targetResource.id $ids[$name] -IgnoreCase) })
        $created = @($operations | Where-Object {
            (Test-ViewerScalarEqual $_.provisioningOperation 'Create') -and (Test-ViewerScalarEqual $_.provisioningState 'Succeeded') -and ((Test-ViewerScalarEqual $_.statusCode 'Created') -or (Test-ViewerScalarEqual $_.statusCode '201'))
        })
        [ordered]@{
            kind = $name; id = $ids[$name]; ownership = if ($created.Count -eq 1) { 'Created' } else { 'Unproven' }
            statusCodes = @($operations | ForEach-Object statusCode)
        }
    }
    Add-ViewerStageEvent ([ordered]@{ kind = 'Foundation'; deploymentId = $deploymentPath; resources = @($resources) })
    $resources
}
finally {
    $receipt.Dispose()
    $armHeaders.Clear()
    $armToken = $null
}
