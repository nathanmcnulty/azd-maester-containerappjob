#Requires -Version 7.6
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('\A[A-Za-z0-9][A-Za-z0-9_-]{0,63}\z')][string]$EnvironmentName,
    [Parameter(Mandatory)][guid]$TenantId,
    [Parameter(Mandatory)][guid]$SubscriptionId,
    [Parameter(Mandatory)][ValidatePattern('\A[A-Za-z0-9][A-Za-z0-9_.()-]{0,89}\z')][string]$ResourceGroupName,
    [Parameter(Mandatory)][string]$ApprovalPath,
    [Parameter(Mandatory)][ValidatePattern('\A[0-9a-f]{64}\z')][string]$ApprovalSha256,
    [Parameter(Mandatory)][string]$ProjectionPath,
    [Parameter(Mandatory)][string]$OutputDirectory
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ($TenantId -eq [guid]::Empty -or $SubscriptionId -eq [guid]::Empty) {
    throw 'The selected tenant and subscription must be non-empty.'
}

$projectRoot = Split-Path $PSScriptRoot -Parent
. (Join-Path $projectRoot 'scripts/Resolve-DeploymentTargets.ps1')
# Resolve these in the caller's directory before selecting the host checkout.
$approval = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ApprovalPath)
$projection = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ProjectionPath)
$destination = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputDirectory)

Push-Location -LiteralPath $projectRoot
try {
    $values = Get-MaesterDeploymentValues -EnvironmentName $EnvironmentName -SubscriptionId $SubscriptionId.ToString() -ResourceGroupName $ResourceGroupName
    if ($values['AZURE_TENANT_ID'] -isnot [string] -or $values['AZURE_TENANT_ID'] -ine $TenantId.ToString() -or
        $values['AZURE_ENV_NAME'] -cne $EnvironmentName) {
        throw 'The selected azd environment does not match the expected publisher tenant and environment.'
    }

    $selection = @{}
    foreach ($name in 'INCLUDE_WEB_APP', 'INCLUDE_CONTAINER_WEB_APP', 'INCLUDE_STATIC_WEB_APP') {
        if ($values.Contains($name)) { $selection[$name] = $values[$name] }
    }
    # Deployed App Service output is independent of the next proposed flags.
    if ($values.Contains('WEB_APP_ENABLED')) {
        if ($values['WEB_APP_ENABLED'] -isnot [string] -or $values['WEB_APP_ENABLED'] -cnotin @('true', 'false')) {
            throw 'The existing App Service selection cannot be verified.'
        }
        if ($values['WEB_APP_ENABLED'] -ceq 'true') { $selection['INCLUDE_WEB_APP'] = 'true' }
    }

    $request = @{
        selection = $selection
        host = @{ tenantId = $TenantId.ToString(); subscriptionId = $SubscriptionId.ToString(); environmentName = $EnvironmentName }
        approvalPath = $approval; approvalSha256 = $ApprovalSha256
        projectionPath = $projection; outputDirectory = $destination
    }
    $request | ConvertTo-Json -Depth 4 -Compress | node (Join-Path $PSScriptRoot 'prepare-from-files.cjs')
    if ($LASTEXITCODE -ne 0) { throw 'Static Web Apps artifact preparation failed.' }
}
finally {
    Pop-Location
}
