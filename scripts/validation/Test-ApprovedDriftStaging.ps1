#Requires -Version 7.6
[CmdletBinding()]
param(
    [switch]$EnableApprovedDriftStaging,
    [Parameter(Mandatory)][string]$InputRoot,
    [Parameter(Mandatory)][string]$ExpectedBaselineManifestSha256,
    [Parameter(Mandatory)][string]$ExpectedCurrentManifestSha256,
    [Parameter(Mandatory)][string]$TenantId,
    [Parameter(Mandatory)][string]$Environment,
    [Parameter(Mandatory)][string]$RunId,
    [Parameter(Mandatory)][string]$ProducerId,
    [Parameter(Mandatory)][string]$ProducerRevision
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (-not $EnableApprovedDriftStaging) { throw 'drift.stagingOptInRequired' }
if (-not [IO.Path]::IsPathFullyQualified($InputRoot)) { throw 'drift.stagingInputPathRequired' }

$scripts = Split-Path $PSScriptRoot -Parent
Import-Module (Join-Path $scripts 'Maester.DriftRun.psm1') -ErrorAction Stop
Import-Module (Join-Path $scripts 'Maester.DriftInputs.psm1') -ErrorAction Stop
$bindings = @{
    InputRoot = $InputRoot
    ExpectedBaselineManifestSha256 = $ExpectedBaselineManifestSha256
    ExpectedCurrentManifestSha256 = $ExpectedCurrentManifestSha256
    TenantId = $TenantId
    Environment = $Environment
    RunId = $RunId
    ProducerId = $ProducerId
    ProducerRevision = $ProducerRevision
}
$run = New-MaesterDriftRunRoot
try {
    $receipt = Initialize-MaesterDriftInput @bindings -StagingParent $run.StagingParent
}
finally {
    # Remove only the child returned by the exclusive allocator.
    $leafPattern = '^' + [regex]::Escape($run.Leaf) + '\z'
    Remove-DriftOwnedDirectory -Path $run.Root -Parent $run.Parent -LeafPattern $leafPattern
}
[pscustomobject]@{
    Kind = 'MaesterApprovedDriftStaging'
    Outcome = 'ValidatedAndRemoved'
    RunId = $receipt.RunId
    CaseCount = $receipt.CaseCount
    BaselineManifestSha256 = $receipt.BaselineManifestSha256
    CurrentManifestSha256 = $receipt.CurrentManifestSha256
}
