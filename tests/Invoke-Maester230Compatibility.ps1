#Requires -Version 7.6
<#!
Offline release qualification. Uses the real locked Maester/Pester packages and
production invocation/health blocks with bundled test wrappers plus offline adapters,
synthetic policy responses, and transport tripwires. It never qualifies tenant
permissions, live workload coverage, publication, or a native Azure host.
#>
[CmdletBinding()]
param([string]$MaesterManifest)
$ErrorActionPreference = 'Stop'
Import-Module Microsoft.Graph.Authentication -RequiredVersion 2.41.0 -ErrorAction Stop
Import-Module Pester -RequiredVersion 6.2.0 -Force
if ($MaesterManifest) { Import-Module -Name $MaesterManifest -Force }
else { Import-Module Maester -RequiredVersion 2.3.0 -Force }
$module = Get-Module Maester
if ($module.Version -ne [version]'2.3.0') { throw 'The actual reviewed Maester 2.3.0 package is required.' }
$bundle = Join-Path $module.ModuleBase 'maester-tests'
if (@(Get-ChildItem $bundle -Recurse -File -Filter '*.Tests.ps1').Count -ne 519) { throw 'Unexpected bundled 2.3.0 test inventory.' }
$root = Split-Path $PSScriptRoot -Parent
$isContainer = Test-Path (Join-Path $root 'scripts/Invoke-MaesterContainerJob.ps1')
$runner = Get-Content (Join-Path $root $(if ($isContainer) { 'scripts/Invoke-MaesterContainerJob.ps1' } else { 'scripts/Invoke-MaesterAutomationRunbook.ps1' })) -Raw
if ($isContainer) {
    Import-Module (Join-Path $root 'scripts/Maester.AssessmentEvidence.psm1') -Force
    Import-Module (Join-Path $root 'scripts/Maester.CustomTests.psm1') -Force
    $runnerAst = [Management.Automation.Language.Parser]::ParseInput($runner, [ref]$null, [ref]$null)
    foreach ($name in 'Initialize-MaesterAssessmentTests','Repair-MaesterWhatIfDiscovery','Repair-MaesterRecommendationDiscovery','Repair-Maester230MdiDiscovery','New-MaesterMailDispatchClaim') {
        $definition = $runnerAst.Find({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq $name
        }, $true).Extent.Text
        . ([scriptblock]::Create($definition))
    }
}
else {
    $first = $runner.IndexOf('# BEGIN shared pure assessment health contract')
    $last = $runner.IndexOf('# END shared pure assessment health contract')
    if ($first -lt 0 -or $last -le $first) { throw 'Production health contract not found.' }
    . ([scriptblock]::Create($runner.Substring($first, $last - $first)))
}
$configStart = $runner.IndexOf('$pesterConfig = [PesterConfiguration]@{')
$invokeStart = if ($isContainer) { $runner.IndexOf('Write-Output "Running Invoke-Maester from') } else { $runner.IndexOf('$previousDriftRoot =') }
$configEnd = if ($isContainer) { $invokeStart } else { $runner.IndexOf("if (-not", $runner.IndexOf('$maesterInvokeParameters =', $configStart)) }
$invokeEnd = if ($isContainer) { $runner.IndexOf("Write-Output 'Invoke-Maester execution completed.'", $invokeStart) } else { $runner.IndexOf("Write-Output 'Maester assessment health verified", $invokeStart) }
if ($configStart -lt 0 -or $configEnd -le $configStart -or $invokeStart -lt 0 -or $invokeEnd -le $invokeStart) { throw 'Production invocation blocks not found.' }
$configBlock = [scriptblock]::Create($runner.Substring($configStart, $configEnd - $configStart))
$invokeBlock = [scriptblock]::Create($runner.Substring($invokeStart, $invokeEnd - $invokeStart))
# Real Graph package is imported but has no session. Block every network/auth
# entrypoint even if upstream behavior changes. Selected fixtures supply local responses.
$global:Maester230TransportAttempts = 0
foreach ($command in @('Invoke-WebRequest','Invoke-RestMethod','Invoke-MgGraphRequest','Connect-MgGraph','Connect-AzAccount','Connect-ExchangeOnline','Connect-MicrosoftTeams','Install-Module','Send-MtTeamsMessage')) {
    Set-Item -Path "function:global:$command" -Value {
      $global:Maester230TransportAttempts++
      Write-Host "Blocked offline mock: $($MyInvocation.MyCommand.Name) in $global:Maester230FixtureMode"
      throw 'OFFLINE_TRANSPORT_FORBIDDEN'
    }
}
if ($isContainer) {
    $mailStart = $runner.IndexOf('$publication = [ordered]@{')
    $mailEnd = $runner.IndexOf('if (-not [string]::IsNullOrWhiteSpace($StorageAccountName))', $mailStart)
    if ($mailStart -lt 0 -or $mailEnd -le $mailStart) { throw 'Production prepublication mail block not found.' }
    $mailBlock = [scriptblock]::Create($runner.Substring($mailStart, $mailEnd - $mailStart))
    $global:Maester230MockMail = [Collections.Generic.List[object]]::new()
    $global:Maester230RecommendationReads = 0
    $global:Maester230MailContext = $false
    function global:Get-MgContext {
        if ($global:Maester230MailContext) {
            [pscustomobject]@{ AuthType='AppOnly'; Scopes=@(Get-MtGraphScope) }
        } elseif ($global:Maester230FixtureMode -in 'recommendation-empty','recommendation-denied') {
            [pscustomobject]@{ Environment = 'Global'; TenantId = '00000000-0000-0000-0000-000000000001'; Account = 'assessment@example.invalid' }
        }
    }
    function Get-PlainToken { param($ResourceUrl) if ($ResourceUrl -cne 'https://storage.azure.com/') { throw 'Unexpected token scope.' }; 'offline-storage-token' }
    function global:Invoke-WebRequest {
        param($Method,$Uri,$Headers,$ContentType,$Body,[switch]$SkipHttpErrorCheck,$MaximumRedirection,$MaximumRetryCount)
        if ($Method -cne 'Put' -or $Uri -cne 'https://offlinestorage.blob.core.windows.net/latest/mail-dispatch/container-app-job/locked-maester-policy.json' -or
            $Headers['If-None-Match'] -cne '*' -or $Headers.Authorization -cne 'Bearer offline-storage-token') {
            $global:Maester230TransportAttempts++
            Write-Host "Blocked offline Blob mock: $Method $Uri in $global:Maester230FixtureMode"
            throw 'OFFLINE_TRANSPORT_FORBIDDEN'
        }
        [pscustomobject]@{ StatusCode=201; Headers=@{} }
    }
    function global:Invoke-MgGraphRequest {
        param($Method = 'GET',$Uri,$Body,$OutputType)
        if ($Method -ceq 'GET' -and $global:Maester230FixtureMode -in 'recommendation-empty','recommendation-denied') {
            switch -CaseSensitive ([string]$Uri) {
                '/v1.0/organization/00000000-0000-0000-0000-000000000001/branding/localizations/default/bannerLogo' {
                    if ($OutputType -cne 'HttpResponseMessage') { throw 'Unexpected branding output type.' }
                    return [pscustomobject]@{ IsSuccessStatusCode = $false }
                }
                'https://graph.microsoft.com/v1.0/organization' {
                    return [pscustomobject]@{ value = @([pscustomobject]@{ DisplayName = 'Offline assessment fixture' }) }
                }
                'https://graph.microsoft.com/beta/directory/recommendations?$expand=impactedResources' {
                    if ($OutputType -cne 'Hashtable') { throw 'Unexpected recommendation output type.' }
                    $global:Maester230RecommendationReads++
                    if ($global:Maester230FixtureMode -ceq 'recommendation-denied') { throw 'OFFLINE_RECOMMENDATION_DENIED' }
                    return @{ value = @() }
                }
            }
        }
        if ($Method -cne 'POST' -or $Uri -cne '/v1.0/users/recipient@example.invalid/sendMail') {
            $global:Maester230TransportAttempts++
            Write-Host "Blocked offline Graph mock: $Method $Uri in $global:Maester230FixtureMode"
            throw "OFFLINE_TRANSPORT_FORBIDDEN: $Method $Uri"
        }
        if ((Get-MgRequestContext -ErrorAction Stop).MaxRetry -ne 0) { throw 'The locked Graph setting did not disable retries.' }
        $global:Maester230MockMail.Add($Body)
    }
}
function global:Test-MtTenantCreationRestricted { $true }
function global:Test-MtSecurityGroupCreationRestricted {
    if ($global:Maester230FixtureMode -eq 'runtime-error') { throw [IO.IOException]::new('synthetic runtime error') }
    if ($global:Maester230FixtureMode -eq 'core-skipped') { Set-ItResult -Skipped -Because 'synthetic unavailable workload'; return }
    $false
}
$temp = Join-Path ([IO.Path]::GetTempPath()) "maester-230-compat-$([guid]::NewGuid().ToString('N'))"
$originalDrift = [Environment]::GetEnvironmentVariable('MAESTER_FOLDER_DRIFT', 'Process')
$checks = [Collections.Generic.List[object]]::new()
try {
    $modes = @('policy','runtime-error','setup-error','core-skipped')
    if ($isContainer) { $modes += 'recommendation-empty','recommendation-denied','custom','custom-runtime-error','custom-accounting-error' }
    foreach ($mode in $modes) {
        # A custom-looking tree beside the selected root must stay outside discovery.
        $ambient = Join-Path $temp "$mode/ambient/Custom"
        $null = New-Item -ItemType Directory -Path $ambient -Force
        "throw 'AMBIENT_CUSTOM_FILE_EXECUTED'" | Set-Content (Join-Path $ambient 'Ambient.Tests.ps1')
        $global:Maester230FixtureMode = $mode
        $testsPath = Join-Path $temp "$mode/tests"
        $tempRoot = Join-Path $temp "$mode/output"
        $entra = Join-Path $testsPath 'Maester/Entra'
        $null = New-Item -ItemType Directory -Path $entra, $tempRoot -Force
        foreach ($file in @('Test-MtTenantCreationRestricted.Tests.ps1','Test-MtSecurityGroupCreationRestricted.Tests.ps1')) {
            $adapter = @'
BeforeAll {
    function Test-MtTenantCreationRestricted { $true }
    function Test-MtSecurityGroupCreationRestricted {
        if ($global:Maester230FixtureMode -eq 'runtime-error') { throw [IO.IOException]::new('synthetic runtime error') }
        if ($global:Maester230FixtureMode -eq 'core-skipped') { Set-ItResult -Skipped -Because 'synthetic unavailable workload'; return }
        $false
    }
}
'@
            ($adapter + "`n" + (Get-Content (Join-Path $bundle "Maester/Entra/$file") -Raw)) | Set-Content (Join-Path $entra $file)
        }
        @'
Describe 'Release compatibility' {
    It 'OFFLINE.SKIP: Explicit unavailable service remains visible.' { Set-ItResult -Skipped -Because 'offline fixture' }
    It 'OFFLINE.PREVIEW: Upstream preview default remains visible.' -Tag Preview { throw 'Preview must remain opt-in.' }
    It 'OFFLINE.LONG: Upstream long-running default remains visible.' -Tag LongRunning { throw 'LongRunning must remain opt-in.' }
}
'@ | Set-Content (Join-Path $testsPath 'Compatibility.Tests.ps1')
        if ($mode -eq 'setup-error') {
            "Describe 'Engine failure' { BeforeAll { throw 'synthetic setup failure' }; It 'OFFLINE.SETUP: Unreachable.' { 1 | Should -Be 1 } }" | Set-Content (Join-Path $testsPath 'Engine.Tests.ps1')
        }
        if ($mode -in 'recommendation-empty','recommendation-denied') {
            $prepared = Initialize-MaesterAssessmentTests -SourcePath $bundle -DestinationPath (Join-Path $tempRoot 'full-tests')
            $relativePath = 'Maester/Entra/Test-EntraRecommendations.Tests.ps1'
            Copy-Item -LiteralPath (Join-Path $prepared.TestsPath $relativePath) -Destination $entra
        }
        $EnableCustomTests = $mode.StartsWith('custom')
        if ($EnableCustomTests) {
            $source = Join-Path $temp "$mode/package-source"
            $null = New-Item -ItemType Directory -Path $source
            @'
BeforeAll { . (Join-Path $PSScriptRoot 'Fixture.ps1') }
Describe 'Reviewed inert package' {
    It 'CUSTOM.FIXTURE.1: Local arithmetic via reviewed helper' { Get-FixtureNumber | Should -Be 42 }
}
'@ | Set-Content (Join-Path $source 'Fixture.Tests.ps1')
            'function Get-FixtureNumber { 42 }' | Set-Content (Join-Path $source 'Fixture.ps1')
            if ($mode -eq 'custom-runtime-error') {
                'function Get-FixtureNumber { throw [IO.IOException]::new("synthetic custom runtime error") }' | Set-Content (Join-Path $source 'Fixture.ps1')
            }
            if ($mode -eq 'custom-accounting-error') {
                @'
if ($false) {
    Describe 'Missing from discovery' {
        It 'CUSTOM.FIXTURE.2: Never discovered' { 42 | Should -Be 42 }
    }
}
'@ | Add-Content (Join-Path $source 'Fixture.Tests.ps1')
            }
            $built = New-MaesterCustomPackage $source (Join-Path $temp "$mode/package") FIXTURE https://example.org/synthetic ('a' * 40) ([guid]::NewGuid()) ([guid]::NewGuid())
            $customPackage = Read-MaesterCustomPackage $built.Path $built.ManifestSha256
            $lockedReadme = Join-Path $bundle 'Custom/README.md'
            $lockedReadmeHash = (Get-FileHash -LiteralPath $lockedReadme).Hash
            $prepared = Initialize-MaesterAssessmentTests -SourcePath $bundle -DestinationPath (Join-Path $tempRoot 'full-tests')
            $fullInventory = Add-MaesterCustomTests $customPackage $prepared.TestsPath
            Assert-MaesterCustomComposite $prepared.TestsPath $fullInventory
            if ($fullInventory['Custom/README.md'] -cne $lockedReadmeHash -or
                (Get-FileHash -LiteralPath $lockedReadme).Hash -cne $lockedReadmeHash -or
                @(Get-ChildItem -LiteralPath $prepared.TestsPath -Recurse -File -Filter '*.Tests.ps1').Count -ne 520) {
                throw 'The full locked suite or its Custom placeholder was not preserved.'
            }
            # Run only the inert package and the two wrapped built-ins offline.
            # Copy the verified Custom subtree from the full production composite.
            Copy-Item -LiteralPath (Join-Path $prepared.TestsPath 'Custom') -Destination $testsPath -Recurse
            $customInventory = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
            foreach ($item in Get-ChildItem -LiteralPath $testsPath -Recurse -Force) {
                $path = [IO.Path]::GetRelativePath($testsPath, $item.FullName)
                $customInventory.Add($path, $(if ($item.PSIsContainer) { 'directory' } else { (Get-FileHash -LiteralPath $item.FullName).Hash }))
            }
        }
        $junitPath = Join-Path $tempRoot 'pester-junit.xml'
        $outputHtmlPath = Join-Path $tempRoot 'assessment.html'
        $EnableApprovedDrift = $false
        $MailRecipient = if ($isContainer -and $mode -in 'policy','runtime-error','recommendation-denied') { 'recipient@example.invalid' } else { '' }
        if ($isContainer) {
            $global:Maester230MockMail.Clear()
            $StorageAccountName = 'offlinestorage'
            $executionName = "locked-maester-$mode"
        }
        . $configBlock
        $maesterInvokeParameters.SkipGraphConnect = $true # Harness-only offline adapter.
        [Environment]::SetEnvironmentVariable('MAESTER_FOLDER_DRIFT', 'unapproved-inherited-fixture', 'Process')
        $failure = $null
        try {
            . $invokeBlock
            if ($isContainer) {
                $assessmentEvidence = Get-MaesterAssessmentEvidence -Output $maesterOutput -JunitPath $junitPath -TestsPath $testsPath -ReportPath $outputHtmlPath
                if ($EnableCustomTests) {
                    $customEvidence = Get-MaesterCustomEvidence $customPackage $maesterOutput $testsPath
                }
                $originalMaxRetry = (Get-MgRequestContext).MaxRetry
                $global:Maester230MailContext = $true
                try { . $mailBlock }
                finally { $global:Maester230MailContext = $false }
                if ((Get-MgRequestContext).MaxRetry -ne $originalMaxRetry) { throw 'The locked Graph request setting was not restored.' }
            }
        } catch { $failure = $_.Exception.Message }
        if ([Environment]::GetEnvironmentVariable('MAESTER_FOLDER_DRIFT', 'Process') -cne 'unapproved-inherited-fixture') { throw 'Ambient drift state was not restored.' }
        if ($isContainer) {
            $expectedAttempts = [int]($mode -ceq 'policy')
            if ($global:Maester230MockMail.Count -ne $expectedAttempts) { throw "Unexpected mail request count for ${mode}. Runner failure: $failure" }
            if ($expectedAttempts -and (
                $publication.Mail -cne 'UpstreamUnverified' -or
                $global:Maester230MockMail[0].message.toRecipients.Count -ne 1 -or
                $global:Maester230MockMail[0].message.toRecipients[0].emailAddress.address -cne 'recipient@example.invalid' -or
                $global:Maester230MockMail[0].message.body.content -match 'View detailed test results'
            )) { throw 'The locked Maester sender changed recipient, link or receipt semantics.' }
        }
        if ($mode -in @('policy','recommendation-empty','custom')) {
            if ($failure) { throw "Actual 2.3.0 $mode result failed the production gate: $failure" }
            $counts = $assessmentEvidence.Counts
            $extra = [int]$EnableCustomTests
            if ($EnableCustomTests -and ($customEvidence.DiscoveredCount -ne 1 -or $customEvidence.ExecutedCount -ne 1 -or
                ($customEvidence.ExecutedIds -join ',') -cne 'CUSTOM.FIXTURE.1')) { throw 'Unexpected custom test accounting.' }
            if ($counts.TotalCount -ne (5 + $extra) -or $counts.PassedCount -ne (1 + $extra) -or $counts.FailedCount -ne 1 -or $counts.SkippedCount -ne 1 -or $counts.NotRunCount -ne 2 -or $counts.ErrorCount -ne 0) { throw 'Unexpected actual 2.3.0 result accounting.' }
            $check = [ordered]@{ Mode = $mode; Outcome = 'ExpectedCompletion'; Counts = $counts }
            if ($EnableCustomTests) { $check.LockedCustomReadmeSha256 = $lockedReadmeHash; $check.CompositeTestFiles = 520 }
            $checks.Add($check)
        } else {
            $expected = switch ($mode) { 'runtime-error' { 'assessment.unclassifiedFailure' }; 'setup-error' { 'assessment.unclassifiedFailure' }; 'recommendation-denied' { 'assessment.junitErrors' }; 'core-skipped' { 'assessment.coreNotExecuted' }; 'custom-runtime-error' { 'assessment.unclassifiedFailure' }; 'custom-accounting-error' { 'custom.resultInventoryMismatch' } }
            if ($failure -cne $expected) { throw "Expected $expected for $mode; got '$failure'." }
            if ($mode -in 'setup-error','recommendation-denied' -and ([xml](Get-Content $junitPath -Raw)).testsuites.errors -lt 1) { throw 'Expected real Pester engine errors in JUnit.' }
            $checks.Add([ordered]@{ Mode = $mode; Outcome = 'ExpectedRejection'; Gate = $failure })
        }
    }
    if ($global:Maester230TransportAttempts -ne 0) { throw 'An upstream network/authentication boundary was reached.' }
    if ($isContainer -and $global:Maester230RecommendationReads -ne 2) { throw 'Expected one mocked recommendation read per assessment.' }
    [ordered]@{ Kind = 'OfflineMaester230Compatibility'; ModuleVersion = $module.Version.ToString(); BundledTestFiles = 519; TransportAttempts = $global:Maester230TransportAttempts; MockMailRequestsForPolicyFinding = [int]$isContainer; MockMailRequestsForOperationalFailure = 0; Checks = @($checks.ToArray()) } | ConvertTo-Json -Depth 6
} finally {
    [Environment]::SetEnvironmentVariable('MAESTER_FOLDER_DRIFT', $(if ($null -eq $originalDrift) { [System.Management.Automation.Language.NullString]::Value } else { $originalDrift }), 'Process')
    if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Recurse -Force }
}
