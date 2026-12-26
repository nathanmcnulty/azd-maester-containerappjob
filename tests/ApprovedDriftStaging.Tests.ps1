BeforeAll {
    $repo = Split-Path $PSScriptRoot -Parent
    $entry = Join-Path $repo 'scripts/validation/Test-ApprovedDriftStaging.ps1'

    function Write-FixtureManifest($Path, $Value) {
        [IO.File]::WriteAllText($Path, ($Value | ConvertTo-Json -Depth 10 -Compress))
        (Get-FileHash -LiteralPath $Path).Hash.ToLowerInvariant()
    }
}

Describe 'Offline approved drift staging command' {
    BeforeEach {
        $root = [IO.Path]::Combine($TestDrive, [guid]::NewGuid().ToString('N'))
        $inputPath = Join-Path $root 'input'
        $temporaryPath = Join-Path $root 'temporary'
        $null = New-Item -ItemType Directory -Path $inputPath, $temporaryPath
        $priorTemp = [Environment]::GetEnvironmentVariable('TMPDIR', 'Process')
        $priorDrift = [Environment]::GetEnvironmentVariable('MAESTER_FOLDER_DRIFT', 'Process')
        $env:TMPDIR = $temporaryPath
        $env:MAESTER_FOLDER_DRIFT = 'unapproved-ambient-input'

        $binding = @{
            InputRoot = $inputPath
            TenantId = '00000000-0000-0000-0000-000000000001'
            Environment = 'fixture'
            RunId = '00000000-0000-0000-0000-000000000002'
            ProducerId = 'fixture'
            ProducerRevision = 'a' * 40
        }
        $baselineData = Join-Path $inputPath 'case-1.baseline.json'
        $currentData = Join-Path $inputPath 'case-1.current.json'
        $schema = @{
            type='object'; properties=@{enabled=@{type='boolean'}}
            required=@('enabled'); additionalProperties=$false
        }
        $b = @{
            schemaVersion='2.0';maesterVersion='3.0.0'; host='containerappjob'; tenantId=$binding.TenantId
            environment=$binding.Environment; revision=$binding.ProducerRevision
            approvalReference='test-only'; normalizationRevision='fixture.v1'
            cases=@(@{
                id='case-1'; sha256=Write-FixtureManifest $baselineData @{enabled=$true}
                length=(Get-Item -LiteralPath $baselineData).Length
                schemaRevision='fixture.v1'; schema=$schema; excludeProperties=@()
            })
        }
        $baselineManifest = Join-Path $inputPath 'baseline-manifest.json'
        $binding.ExpectedBaselineManifestSha256 = Write-FixtureManifest $baselineManifest $b
        $c = @{
            schemaVersion='2.0';maesterVersion='3.0.0'; host='containerappjob'; tenantId=$binding.TenantId
            environment=$binding.Environment; runId=$binding.RunId
            baselineManifestSha256=$binding.ExpectedBaselineManifestSha256
            producerId=$binding.ProducerId; producerRevision=$binding.ProducerRevision
            normalizationRevision='fixture.v1'
            capturedAt=[datetimeoffset]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
            cases=@(@{
                id='case-1'; sha256=Write-FixtureManifest $currentData @{enabled=$false}
                length=(Get-Item -LiteralPath $currentData).Length
            })
        }
        $currentManifest = Join-Path $inputPath 'current-manifest.json'
        $binding.ExpectedCurrentManifestSha256 = Write-FixtureManifest $currentManifest $c
    }

    AfterEach {
        try {
            @(Get-ChildItem -LiteralPath $temporaryPath -Force).Count | Should -Be 0
            $env:MAESTER_FOLDER_DRIFT | Should -BeExactly 'unapproved-ambient-input'
        }
        finally {
            $restoredTemp = if ($null -eq $priorTemp) { [Management.Automation.Language.NullString]::Value } else { $priorTemp }
            $restoredDrift = if ($null -eq $priorDrift) { [Management.Automation.Language.NullString]::Value } else { $priorDrift }
            [Environment]::SetEnvironmentVariable('TMPDIR', $restoredTemp, 'Process')
            [Environment]::SetEnvironmentVariable('MAESTER_FOLDER_DRIFT', $restoredDrift, 'Process')
        }
    }

    It 'requires an explicit opt-in despite the ambient drift root' {
        { & $entry @binding } | Should -Throw '*drift.stagingOptInRequired*'
        { & $entry @binding -EnableApprovedDriftStaging:$false } | Should -Throw '*drift.stagingOptInRequired*'
    }

    It 'verifies both manifest digests and removes the private stage before returning' {
        $before = @(Get-ChildItem -LiteralPath $inputPath -File | Sort-Object Name | Get-FileHash).Hash
        $receipt = & $entry @binding -EnableApprovedDriftStaging
        $receipt.Outcome | Should -BeExactly 'ValidatedAndRemoved'
        $receipt.RunId | Should -BeExactly $binding.RunId
        $receipt.CaseCount | Should -Be 1
        $receipt.BaselineManifestSha256 | Should -BeExactly $binding.ExpectedBaselineManifestSha256
        $receipt.CurrentManifestSha256 | Should -BeExactly $binding.ExpectedCurrentManifestSha256
        @(Get-ChildItem -LiteralPath $inputPath -File | Sort-Object Name | Get-FileHash).Hash | Should -Be $before
    }

    It 'refuses a changed current manifest even when its revised file hashes agree' {
        $c.cases[0].sha256 = Write-FixtureManifest $currentData @{enabled=$true}
        $c.cases[0].length = (Get-Item -LiteralPath $currentData).Length
        $null = Write-FixtureManifest $currentManifest $c
        { & $entry @binding -EnableApprovedDriftStaging } | Should -Throw '*drift.currentApprovalMismatch*'
    }

    It 'refuses a legacy manifest even when its old bytes are approved' {
        $c.schemaVersion = '1.0'
        $c.Remove('maesterVersion')
        $binding.ExpectedCurrentManifestSha256 = Write-FixtureManifest $currentManifest $c
        { & $entry @binding -EnableApprovedDriftStaging } | Should -Throw '*drift.manifestShape*'
    }

    It 'still requires the manifest target to match even when both digests match' {
        $binding.RunId = '00000000-0000-0000-0000-000000000003'
        { & $entry @binding -EnableApprovedDriftStaging } | Should -Throw '*drift.targetBinding*'
    }

    It 'still rejects stale current data even when the stale manifest bytes are pinned' {
        $c.capturedAt = [datetimeoffset]::UtcNow.AddHours(-1).ToString('yyyy-MM-ddTHH:mm:ssZ')
        $binding.ExpectedCurrentManifestSha256 = Write-FixtureManifest $currentManifest $c
        { & $entry @binding -EnableApprovedDriftStaging } | Should -Throw '*drift.inputFreshness*'
    }
}
