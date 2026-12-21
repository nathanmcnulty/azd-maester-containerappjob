Describe 'Maester ACR image target' {
  BeforeAll {
    Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts/vendor/Azd.MaesterHooks/Maester-SetupHelpers.psm1') -Force
    $buildScript = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts/Build-MaesterImage.ps1'
    $subscriptionId = '11111111-1111-1111-1111-111111111111'
    $resourceGroupName = 'rg-maester-test'
    $deployedJobName = 'caj-maester-verylongen-abc123'
    $jobId = "/subscriptions/$subscriptionId/resourceGroups/$resourceGroupName/providers/Microsoft.App/jobs/$deployedJobName"

    function New-AcrJobFixture {
      [pscustomobject]@{
        id = $jobId
        location = 'eastus2'
        tags = @{ environment = 'verylongenvironment' }
        identity = @{ type = 'SystemAssigned'; principalId = '33333333-3333-4333-8333-333333333333' }
        properties = [pscustomobject]@{
          configuration = [pscustomobject]@{
            registries = @()
            triggerType = 'Schedule'
            scheduleTriggerConfig = [pscustomobject]@{ cronExpression = '0 0 * * 0' }
          }
          template = [pscustomobject]@{
            containers = @(
              [pscustomobject]@{ name = 'maester'; image = 'old-image' },
              [pscustomobject]@{ name = 'sidecar'; image = 'sidecar-image' }
            )
          }
        }
      }
    }
  }

  BeforeEach {
    Mock Import-Module {} -ParameterFilter { $Name -like '*Maester-SetupHelpers.psm1' }
    Mock az -ModuleName Maester-SetupHelpers {
      $global:LASTEXITCODE = 0
      '{"id":"/subscriptions/11111111-1111-1111-1111-111111111111","subscriptionId":"11111111-1111-1111-1111-111111111111","tenantId":"22222222-2222-2222-2222-222222222222","displayName":"Selected","state":"Enabled"}'
    }
    $global:maesterBuildCalls = 0
    $global:maesterBuildDockerfile = $null
    $global:maesterDigest = 'sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
    $global:maesterAcrListResponse = '[{"name":"crmaestertest","loginServer":"crmaestertest.azurecr.io","tags":{"environment":"verylongenvironment","managedBy":"azd","workload":"maester","solution":"container-app-job"}}]'
    Mock az {
      $global:LASTEXITCODE = 0
      if ($args[0] -eq 'acr' -and $args[1] -eq 'list') {
        return $global:maesterAcrListResponse
      }
      if ($args[0] -eq 'account' -and $args[1] -eq 'get-access-token') {
        return 'local-test-token'
      }
      if ($args[0] -eq 'acr' -and $args[1] -eq 'build') {
        $global:maesterBuildCalls++
        $fileIndex = [array]::IndexOf($args, '--file')
        if ($fileIndex -ge 0 -and $fileIndex + 1 -lt $args.Count) {
          $global:maesterBuildDockerfile = $args[$fileIndex + 1]
        }
        return
      }
      if ($args[0] -eq 'acr' -and $args[1] -eq 'manifest' -and $args[2] -eq 'show-metadata') {
        return $global:maesterDigest
      }
      throw "Unexpected az command: $($args -join ' ')"
    }
  }

  AfterEach {
    Remove-Variable -Name maesterBuildCalls, maesterBuildDockerfile -Scope Global -ErrorAction SilentlyContinue
    Remove-Variable -Name maesterDigest -Scope Global -ErrorAction SilentlyContinue
    Remove-Variable -Name maesterAcrListResponse -Scope Global -ErrorAction SilentlyContinue
  }

  It 'updates the exact deployed name passed by postprovision' {
    Mock Invoke-RestMethod {
      if ($Method -eq 'GET') { New-AcrJobFixture }
    }

    & $buildScript -SubscriptionId $subscriptionId -TenantId '22222222-2222-2222-2222-222222222222' -ResourceGroupName $resourceGroupName `
      -EnvironmentName 'verylongenvironment' -ContainerAppJobName $deployedJobName `
      -AcrName 'crmaestertest'

    Should -Invoke Invoke-RestMethod -Times 2 -Exactly -ParameterFilter {
      $Method -eq 'GET' -and $Uri -like "*/jobs/${deployedJobName}?api-version=*"
    }
    Should -Invoke Invoke-RestMethod -Times 1 -Exactly -ParameterFilter {
      if ($Method -ne 'PATCH' -or $Uri -notlike "*/jobs/${deployedJobName}?api-version=*") { return $false }
      $patch = $Body | ConvertFrom-Json -AsHashtable
      $patch.Count -eq 1 -and $patch.properties.Count -eq 2 -and
        $patch.properties.template.Count -eq 1 -and $patch.properties.template.containers.Count -eq 2 -and
        $patch.properties.template.containers[0].image -ceq "crmaestertest.azurecr.io/maester@$global:maesterDigest" -and
        $patch.properties.template.containers[1].image -ceq 'sidecar-image' -and
        $patch.properties.configuration.Count -eq 1 -and $patch.properties.configuration.registries.Count -eq 1 -and
        $patch.properties.configuration.registries[0].identity -ceq 'system'
    }
    Should -Invoke Invoke-RestMethod -Times 0 -Exactly -ParameterFilter { $Method -eq 'PUT' }
    $global:maesterBuildCalls | Should -Be 1
    [System.IO.File]::Exists($global:maesterBuildDockerfile) | Should -BeTrue
    $global:maesterBuildDockerfile | Should -BeExactly (Join-Path (Split-Path -Parent $PSScriptRoot) 'Dockerfile')
  }

  It 'omits configuration entirely when the registry is already configured' {
    Mock Invoke-RestMethod {
      if ($Method -ne 'GET') { return }
      $job = New-AcrJobFixture
      $job.properties.configuration.registries = @(@{ server = 'crmaestertest.azurecr.io'; identity = 'system' })
      $job
    }

    & $buildScript -SubscriptionId $subscriptionId -TenantId '22222222-2222-2222-2222-222222222222' -ResourceGroupName $resourceGroupName `
      -EnvironmentName 'verylongenvironment' -ContainerAppJobName $deployedJobName -AcrName 'crmaestertest'

    Should -Invoke Invoke-RestMethod -Times 1 -Exactly -ParameterFilter {
      if ($Method -ne 'PATCH') { return $false }
      $patch = $Body | ConvertFrom-Json -AsHashtable
      $patch.properties.Count -eq 1 -and $patch.properties.Contains('template')
    }
  }

  It 'preserves a schedule change made after the final Job read' {
    $global:maesterConcurrentCron = $null
    Mock Invoke-RestMethod {
      if ($Method -eq 'GET') { return New-AcrJobFixture }
      # Simulate a scheduled Job edit immediately before the update arrives.
      $global:maesterConcurrentCron = '*/5 * * * *'
      $patch = $Body | ConvertFrom-Json -AsHashtable
      $schedule = if ($patch.properties.Contains('configuration')) { $patch.properties.configuration['scheduleTriggerConfig'] }
      if ($Method -eq 'PUT' -or $schedule) {
        $global:maesterConcurrentCron = if ($schedule) { $schedule.cronExpression }
      }
    }

    try {
      & $buildScript -SubscriptionId $subscriptionId -TenantId '22222222-2222-2222-2222-222222222222' -ResourceGroupName $resourceGroupName `
        -EnvironmentName 'verylongenvironment' -ContainerAppJobName $deployedJobName -AcrName 'crmaestertest'
      $global:maesterConcurrentCron | Should -BeExactly '*/5 * * * *'
      Should -Invoke Invoke-RestMethod -Times 1 -Exactly -ParameterFilter { $Method -eq 'PATCH' }
    }
    finally {
      Remove-Variable maesterConcurrentCron -Scope Global -ErrorAction SilentlyContinue
    }
  }

  It 'does not update the Job after <Drift> changes during the remote build' -ForEach @(
    @{ Drift = 'schedule' }
    @{ Drift = 'managed identity' }
    @{ Drift = 'container template' }
    @{ Drift = 'exact ARM resource ID' }
  ) {
    Mock Invoke-RestMethod {
      if ($Method -ne 'GET') { return }
      $job = New-AcrJobFixture
      if ($global:maesterBuildCalls) {
        switch ($Drift) {
          'schedule' { $job.properties.configuration.scheduleTriggerConfig.cronExpression = '*/5 * * * *' }
          'managed identity' { $job.identity.principalId = '44444444-4444-4444-8444-444444444444' }
          'container template' { $job.properties.template.containers[1].image = 'new-sidecar-image' }
          'exact ARM resource ID' { $job.id += '-different' }
        }
      }
      $job
    }

    { & $buildScript -SubscriptionId $subscriptionId -TenantId '22222222-2222-2222-2222-222222222222' -ResourceGroupName $resourceGroupName `
        -EnvironmentName 'verylongenvironment' -ContainerAppJobName $deployedJobName -AcrName 'crmaestertest' } |
      Should -Throw '*after the ACR build*'
    $global:maesterBuildCalls | Should -Be 1
    Should -Invoke Invoke-RestMethod -Times 0 -Exactly -ParameterFilter { $Method -in @('PATCH', 'PUT') }
  }

  It 'does not update the job if ACR cannot resolve a digest' {
    $global:maesterDigest = 'latest'
    Mock Invoke-RestMethod {
      if ($Method -ne 'GET') { throw 'Job update must not be attempted' }
      New-AcrJobFixture
    }
    { & $buildScript -SubscriptionId $subscriptionId -TenantId '22222222-2222-2222-2222-222222222222' -ResourceGroupName $resourceGroupName -EnvironmentName 'verylongenvironment' -ContainerAppJobName $deployedJobName -AcrName 'crmaestertest' } |
      Should -Throw '*did not return a valid digest*'
    Should -Invoke Invoke-RestMethod -Times 0 -ParameterFilter { $Method -in @('PATCH', 'PUT') }
  }

  It 'discovers the tagged job for direct invocation' {
    Mock Invoke-RestMethod {
      if ($Method -eq 'GET' -and $Uri -like '*/jobs?api-version=*') {
        return [pscustomobject]@{ value = @(
          [pscustomobject]@{ name = 'unrelated-job'; tags = [pscustomobject]@{ environment = 'other'; managedBy = 'azd'; workload = 'maester' } },
          [pscustomobject]@{ name = $deployedJobName; tags = [pscustomobject]@{ environment = 'verylongenvironment'; managedBy = 'azd'; workload = 'maester' } }
        ) }
      }
      if ($Method -eq 'GET') { New-AcrJobFixture }
    }

    & $buildScript -SubscriptionId $subscriptionId -TenantId '22222222-2222-2222-2222-222222222222' -ResourceGroupName $resourceGroupName `
      -EnvironmentName 'verylongenvironment'

    Should -Invoke Invoke-RestMethod -Times 2 -Exactly -ParameterFilter {
      $Method -eq 'GET' -and $Uri -like "*/jobs/${deployedJobName}?api-version=*"
    }
    $global:maesterBuildCalls | Should -Be 1
  }

  It 'fails before image build when the named job does not exist' {
    Mock Invoke-RestMethod { throw 'not found' }

    {
      & $buildScript -SubscriptionId $subscriptionId -TenantId '22222222-2222-2222-2222-222222222222' -ResourceGroupName $resourceGroupName `
        -EnvironmentName 'verylongenvironment' -ContainerAppJobName $deployedJobName
    } | Should -Throw "*Failed to read Container App Job '$deployedJobName'*"
    $global:maesterBuildCalls | Should -Be 0
  }

  It 'does not select a sole unrelated job' {
    Mock Invoke-RestMethod {
      return [pscustomobject]@{ value = @(
        [pscustomobject]@{ name = 'unrelated-job' }
      ) }
    }

    {
      & $buildScript -SubscriptionId $subscriptionId -TenantId '22222222-2222-2222-2222-222222222222' -ResourceGroupName $resourceGroupName `
        -EnvironmentName 'verylongenvironment'
    } | Should -Throw '*Could not identify one Maester Container App Job*'
    $global:maesterBuildCalls | Should -Be 0
    Should -Invoke Invoke-RestMethod -Times 0 -Exactly -ParameterFilter { $Method -eq 'PUT' }
  }

  It 'rejects ambiguous matching jobs before building' {
    Mock Invoke-RestMethod {
      return [pscustomobject]@{ value = @(
        [pscustomobject]@{ name = 'job-one'; tags = [pscustomobject]@{ environment = 'verylongenvironment'; managedBy = 'azd'; workload = 'maester' } },
        [pscustomobject]@{ name = 'job-two'; tags = [pscustomobject]@{ environment = 'verylongenvironment'; managedBy = 'azd'; workload = 'maester' } }
      ) }
    }

    {
      & $buildScript -SubscriptionId $subscriptionId -TenantId '22222222-2222-2222-2222-222222222222' -ResourceGroupName $resourceGroupName `
        -EnvironmentName 'verylongenvironment'
    } | Should -Throw '*Could not identify one Maester Container App Job*'
    $global:maesterBuildCalls | Should -Be 0
    Should -Invoke Invoke-RestMethod -Times 0 -Exactly -ParameterFilter { $Method -eq 'PUT' }
  }

  It 'rejects a partial job list before building' {
    Mock Invoke-RestMethod {
      return [pscustomobject]@{
        value = @([pscustomobject]@{ name = $deployedJobName; tags = [pscustomobject]@{ environment = 'verylongenvironment'; managedBy = 'azd'; workload = 'maester' } })
        nextLink = 'https://management.azure.com/next-page'
      }
    }

    {
      & $buildScript -SubscriptionId $subscriptionId -TenantId '22222222-2222-2222-2222-222222222222' -ResourceGroupName $resourceGroupName `
        -EnvironmentName 'verylongenvironment'
    } | Should -Throw '*Container App Job list is incomplete*'
    $global:maesterBuildCalls | Should -Be 0
    Should -Invoke Invoke-RestMethod -Times 0 -Exactly -ParameterFilter { $Method -eq 'PUT' }
  }

  It 'rejects an unrelated singleton registry before building' {
    $global:maesterAcrListResponse = '[{"name":"otherregistry","loginServer":"otherregistry.azurecr.io","tags":{"environment":"other","managedBy":"azd","workload":"maester","solution":"container-app-job"}}]'
    Mock Invoke-RestMethod { throw 'Unexpected ARM request' }

    {
      & $buildScript -SubscriptionId $subscriptionId -TenantId '22222222-2222-2222-2222-222222222222' -ResourceGroupName $resourceGroupName `
        -EnvironmentName 'verylongenvironment' -ContainerAppJobName $deployedJobName
    } | Should -Throw '*Could not identify one Maester Azure Container Registry*'
    $global:maesterBuildCalls | Should -Be 0
    Should -Invoke Invoke-RestMethod -Times 0 -Exactly
  }

  It 'rejects ambiguous matching registries before building' {
    $global:maesterAcrListResponse = '[{"name":"registryone","loginServer":"registryone.azurecr.io","tags":{"environment":"verylongenvironment","managedBy":"azd","workload":"maester","solution":"container-app-job"}},{"name":"registrytwo","loginServer":"registrytwo.azurecr.io","tags":{"environment":"verylongenvironment","managedBy":"azd","workload":"maester","solution":"container-app-job"}}]'
    Mock Invoke-RestMethod { throw 'Unexpected ARM request' }

    {
      & $buildScript -SubscriptionId $subscriptionId -TenantId '22222222-2222-2222-2222-222222222222' -ResourceGroupName $resourceGroupName `
        -EnvironmentName 'verylongenvironment' -ContainerAppJobName $deployedJobName
    } | Should -Throw '*Could not identify one Maester Azure Container Registry*'
    $global:maesterBuildCalls | Should -Be 0
    Should -Invoke Invoke-RestMethod -Times 0 -Exactly
  }

  It 'rejects an explicit registry name absent from the selected resource group' {
    Mock Invoke-RestMethod { throw 'Unexpected ARM request' }

    {
      & $buildScript -SubscriptionId $subscriptionId -TenantId '22222222-2222-2222-2222-222222222222' -ResourceGroupName $resourceGroupName `
        -EnvironmentName 'verylongenvironment' -ContainerAppJobName $deployedJobName `
        -AcrName 'missingregistry'
    } | Should -Throw '*Could not identify one Maester Azure Container Registry*'
    $global:maesterBuildCalls | Should -Be 0
    Should -Invoke Invoke-RestMethod -Times 0 -Exactly
  }
}
