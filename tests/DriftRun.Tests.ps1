#Requires -Version 7.6

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../scripts/Maester.DriftRun.psm1') -Force
    function New-SyntheticResult {
        [pscustomobject]@{
            CurrentVersion='3.0.0'; CatalogVersion='3.0.0'; SchemaVersion='2.1'; EndOfJson='EndOfJson'
            Tests=@(foreach ($suffix in 1..4) {
                [pscustomobject]@{
                    Id="MT.1060.case-1.$suffix"; Source='Maester'; Format='Native'; Result='Passed'
                    ScriptBlockFile='tests/maester/drift/Test.MT.1060.ps1'
                }
            })
        }
    }

    $runnerPath = Join-Path $PSScriptRoot '../scripts/Invoke-MaesterContainerJob.ps1'
    $ast = [Management.Automation.Language.Parser]::ParseFile($runnerPath, [ref]$null, [ref]$null)
    $options = $ast.Find({param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Assert-ApprovedDriftCliOptions'}, $true)
    . ([scriptblock]::Create($options.Extent.Text))
    $cleanup = $ast.Find({param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Remove-ApprovedDriftRunRoot'}, $true)
    . ([scriptblock]::Create($cleanup.Extent.Text))
    $outer = $ast.Find({param($node) $node -is [Management.Automation.Language.TryStatementAst] -and $null -ne $node.Finally -and $node.Finally.Extent.Text.Contains('Remove-ApprovedDriftRunRoot')}, $true)
    if ($null -eq $outer) { throw 'Runner outer lifecycle finally missing.' }
    $script:cleanupBlock = [scriptblock]::Create('$approvedDriftPrimaryFailure=$null; try { & $operation } ' + ($outer.CatchClauses.Extent.Text -join "`n") + ' finally ' + $outer.Finally.Extent.Text)
}

Describe 'Approved drift run boundary' {
    It 'accepts a finding only in the drift comparison checks' {
        $result = New-SyntheticResult
        $result.Tests[3].Result = 'Failed'
        Assert-MaesterDriftResults -MaesterResult $result -Receipt @{ CaseCount=1; CaseIds=@('case-1') }
    }

    It 'rejects invalid drift evidence (<_>)' -ForEach @('schema','duplicate','foreign','missing','badSource','badFormat','badFile','failedInput','skippedCheck') {
        $result = New-SyntheticResult
        switch ($_) {
            'schema' { $result.CurrentVersion = '2.3.0' }
            'duplicate' { $result.Tests += $result.Tests[0] }
            'foreign' { $result.Tests[0].Id = 'MT.1060.case-2.1' }
            'missing' { $result.Tests = $result.Tests[1..3] }
            'badSource' { $result.Tests[0].Source = 'Custom' }
            'badFormat' { $result.Tests[0].Format = 'Pester' }
            'badFile' { $result.Tests[0].ScriptBlockFile = 'elsewhere.ps1' }
            'failedInput' { $result.Tests[0].Result = 'Failed' }
            'skippedCheck' { $result.Tests[3].Result = 'Skipped' }
        }
        { Assert-MaesterDriftResults -MaesterResult $result -Receipt @{ CaseCount=1; CaseIds=@('case-1') } } |
            Should -Throw '*drift.resultAccounting*'
    }

    It 'refuses partial drift arguments before any workload access' {
        { Assert-ApprovedDriftCliOptions -Enabled $false -BoundParameters @{ DriftExpectedCurrentManifestSha256 = 'hash' } } |
            Should -Throw '*drift.*'
        { Assert-ApprovedDriftCliOptions -Enabled $true -BoundParameters @{} } | Should -Throw '*drift.*'
    }

    It 'creates and removes only its private owned run root' {
        $rootParent = Join-Path $TestDrive 'private'
        New-Item -ItemType Directory -Path $rootParent | Out-Null
        $run = New-MaesterDriftRunRoot
        $other = New-MaesterDriftRunRoot
        $run.Root | Should -Not -BeExactly $other.Root
        'private' | Set-Content (Join-Path $run.OutputParent 'report.json')
        'unrelated' | Set-Content (Join-Path $other.OutputParent 'sentinel.json')
        Remove-DriftOwnedDirectory -Path $run.Root -Parent $run.Parent -LeafPattern ('^' + [regex]::Escape($run.Leaf) + '\z')
        Test-Path -LiteralPath $run.Root | Should -BeFalse
        Get-Content -LiteralPath (Join-Path $other.OutputParent 'sentinel.json') | Should -BeExactly 'unrelated'
        Remove-DriftOwnedDirectory -Path $other.Root -Parent $other.Parent -LeafPattern ('^' + [regex]::Escape($other.Leaf) + '\z')
        Test-Path -LiteralPath $rootParent | Should -BeTrue
    }

    It 'cleans the complete owned run on terminal failure: <fails>' -ForEach @(@{fails=$false},@{fails=$true}) {
        $EnableApprovedDrift=$true
        $approvedDriftRun=New-MaesterDriftRunRoot
        $sentinel=Join-Path $TestDrive 'unrelated-baseline.json'
        'preserved' | Set-Content -LiteralPath $sentinel
        'private values' | Set-Content -LiteralPath (Join-Path $approvedDriftRun.OutputParent 'report.json')
        $operation={ if ($fails) { throw 'synthetic terminal failure' } }
        if ($fails) { { & $script:cleanupBlock } | Should -Throw '*synthetic terminal failure*' }
        else { & $script:cleanupBlock }
        Test-Path -LiteralPath $approvedDriftRun.Root | Should -BeFalse
        Get-Content -LiteralPath $sentinel | Should -BeExactly 'preserved'
    }

    It 'reports cleanup refusal and preserves any primary error: <primaryFailure>' -ForEach @(@{primaryFailure=$false},@{primaryFailure=$true}) {
        $EnableApprovedDrift=$true
        $approvedDriftRun=New-MaesterDriftRunRoot
        Mock -ModuleName Maester.DriftRun Remove-Item { throw 'PLANTED-PRIVATE-DETAIL' }
        $operation={ if ($primaryFailure) { throw 'synthetic publication failure' } }
        $caught=$null
        try { & $script:cleanupBlock } catch { $caught=$_.Exception }
        $caught.Message | Should -BeExactly 'drift.runCleanupFailed'
        $caught.Data['RunRoot'] | Should -BeExactly $approvedDriftRun.Root
        Test-Path -LiteralPath $approvedDriftRun.Root | Should -BeTrue
        if ($primaryFailure) { $caught.Data['PrimaryException'].Message | Should -BeExactly 'synthetic publication failure' }
        else { $caught.Data.Contains('PrimaryException') | Should -BeFalse }
        Mock -ModuleName Maester.DriftRun Remove-Item {param($LiteralPath) Microsoft.PowerShell.Management\Remove-Item -LiteralPath $LiteralPath -Recurse -Force -ErrorAction Stop }
        Remove-ApprovedDriftRunRoot
        Test-Path -LiteralPath $approvedDriftRun.Root | Should -BeFalse
    }

    It 'refuses deletion outside the selected run parent' {
        $unrelated=Join-Path $TestDrive 'maester-approved-drift-00000000000000000000000000000001'
        $null=New-Item -ItemType Directory -Path $unrelated
        { Remove-DriftOwnedDirectory -Path $unrelated -Parent (Join-Path $TestDrive 'other') -LeafPattern ('^' + [regex]::Escape([IO.Path]::GetFileName($unrelated)) + '\z') } | Should -Throw '*drift.unsafeCleanupPath*'
        Test-Path -LiteralPath $unrelated | Should -BeTrue
    }

    It 'cleans an exclusively allocated directory when the first normalization fails' {
        InModuleScope Maester.DriftRun { $script:normalizationCalls=0 }
        Mock -ModuleName Maester.DriftRun Get-DriftFullPath {
            param($Path)
            $script:normalizationCalls++
            if ($script:normalizationCalls -eq 1) { throw 'synthetic post-allocation failure' }
            [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($Path))
        }
        $caught=$null
        try { New-MaesterDriftRunRoot } catch { $caught=$_.Exception }
        $caught.Message | Should -BeExactly 'drift.privateOutputSetupFailed'
        $caught.Data['SetupException'].Message | Should -BeExactly 'synthetic post-allocation failure'
        $caught.Data['RunRoot'] | Should -Not -BeNullOrEmpty
        Test-Path -LiteralPath $caught.Data['RunRoot'] | Should -BeFalse
    }
}
