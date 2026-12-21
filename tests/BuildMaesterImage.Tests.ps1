Describe 'Maester ACR image target' {
  BeforeAll {
    # Ensure Pester can attach Mock azd even on bare runners without azd installed.
    function azd { throw 'azd stub should be mocked' }
    Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts/vendor/Azd.MaesterHooks/Maester-SetupHelpers.psm1') -Force
    Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts/Maester-RuntimeCompatibility.psm1') -Force
    $buildScript = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts/Build-MaesterImage.ps1'
    $subscriptionId = '11111111-1111-1111-1111-111111111111'
    $tenantId = '22222222-2222-2222-2222-222222222222'
    $resourceGroupName = 'rg-maester-test'
    $environmentName = 'verylongenvironment'
    $deployedJobName = 'caj-maester-verylongen-abc123'
    $deployedPrincipalId = '33333333-3333-4333-8333-333333333333'
    $deployedJobId = "/subscriptions/$subscriptionId/resourceGroups/$resourceGroupName/providers/Microsoft.App/jobs/$deployedJobName"

    function New-VerifiedJobPayload {
      param(
        [string]$Id = $deployedJobId,
        [string]$Name = $deployedJobName,
        [string]$Type = 'Microsoft.App/jobs',
        [hashtable]$Tags = @{
          workload    = 'maester'
          solution    = 'container-app-job'
          environment = $environmentName
          managedBy   = 'azd'
        },
        [hashtable]$Identity = @{
          type        = 'SystemAssigned'
          principalId = $deployedPrincipalId
        },
        [object[]]$Containers = @([pscustomobject]@{
            name    = 'maester'
            image   = 'old-image'
            env     = @()
            command = @('/bin/sh', '/opt/maester/Start-MaesterContainerJob.sh', 'acr')
            args    = @()
          }, [pscustomobject]@{ name = 'sidecar'; image = 'sidecar-image' })
      )
      [pscustomobject]@{
        id         = $Id
        name       = $Name
        type       = $Type
        location   = 'eastus2'
        tags       = $Tags
        identity   = $Identity
        properties = [pscustomobject]@{
          configuration = [pscustomobject]@{
            registries = @()
            triggerType = 'Schedule'
            scheduleTriggerConfig = [pscustomobject]@{ cronExpression = '0 0 * * 0' }
          }
          template      = [pscustomobject]@{ containers = $Containers }
        }
      }
    }
  }

  BeforeEach {
    $script:savedEnvName = $env:AZURE_ENV_NAME
    Remove-Item Env:AZURE_ENV_NAME -ErrorAction SilentlyContinue
    Mock Import-Module {} -ParameterFilter { $Name -like '*Maester-SetupHelpers.psm1' -or $Name -like '*Maester-RuntimeCompatibility.psm1' }
    Mock az -ModuleName Maester-SetupHelpers {
      $global:LASTEXITCODE = 0
      '{"id":"/subscriptions/11111111-1111-1111-1111-111111111111","subscriptionId":"11111111-1111-1111-1111-111111111111","tenantId":"22222222-2222-2222-2222-222222222222","displayName":"Selected","state":"Enabled"}'
    }
    $global:maesterBuildCalls = 0
    $global:maesterBuildDockerfile = $null
    $global:maesterAcrListCalls = 0
    $global:maesterDigest = 'sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
    $global:maesterAcrListResponse = '[{"name":"crmaestertest","loginServer":"crmaestertest.azurecr.io","tags":{"environment":"verylongenvironment","managedBy":"azd","workload":"maester","solution":"container-app-job"}}]'
    $global:maesterDefaultAzdValues = @{
      AZURE_ENV_NAME             = $environmentName
      AZURE_SUBSCRIPTION_ID      = $subscriptionId
      AZURE_TENANT_ID            = $tenantId
      AZURE_RESOURCE_GROUP       = $resourceGroupName
      containerAppJobName        = $deployedJobName
      containerAppJobPrincipalId = $deployedPrincipalId
    }
    $global:maesterNamedAzdValues = $global:maesterDefaultAzdValues.Clone()
    Mock azd {
      $global:LASTEXITCODE = 0
      if ($args[0] -eq 'env' -and $args[1] -eq 'get-values') {
        if ($args -contains '-e') {
          return ($global:maesterNamedAzdValues | ConvertTo-Json -Compress)
        }
        return ($global:maesterDefaultAzdValues | ConvertTo-Json -Compress)
      }
      throw "Unexpected azd command: $($args -join ' ')"
    }
    Mock az {
      $global:LASTEXITCODE = 0
      if ($args[0] -eq 'acr' -and $args[1] -eq 'list') {
        $global:maesterAcrListCalls++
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
    if ($null -eq $script:savedEnvName) { Remove-Item Env:AZURE_ENV_NAME -ErrorAction SilentlyContinue }
    else { $env:AZURE_ENV_NAME = $script:savedEnvName }
    Remove-Variable -Name maesterBuildCalls, maesterBuildDockerfile -Scope Global -ErrorAction SilentlyContinue
    Remove-Variable -Name maesterAcrListCalls -Scope Global -ErrorAction SilentlyContinue
    Remove-Variable -Name maesterDigest -Scope Global -ErrorAction SilentlyContinue
    Remove-Variable -Name maesterAcrListResponse -Scope Global -ErrorAction SilentlyContinue
    Remove-Variable -Name maesterDefaultAzdValues -Scope Global -ErrorAction SilentlyContinue
    Remove-Variable -Name maesterNamedAzdValues -Scope Global -ErrorAction SilentlyContinue
  }

  It 'updates the exact deployed name passed by postprovision' {
    Mock Invoke-RestMethod {
      if ($Method -eq 'GET') { return New-VerifiedJobPayload }
    }

    & $buildScript -SubscriptionId $subscriptionId -TenantId $tenantId -ResourceGroupName $resourceGroupName `
      -EnvironmentName $environmentName -ContainerAppJobName $deployedJobName `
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
      $job = New-VerifiedJobPayload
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
      if ($Method -eq 'GET') { return New-VerifiedJobPayload }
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
      $job = New-VerifiedJobPayload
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
      New-VerifiedJobPayload
    }
    { & $buildScript -SubscriptionId $subscriptionId -TenantId $tenantId -ResourceGroupName $resourceGroupName -EnvironmentName $environmentName -ContainerAppJobName $deployedJobName -AcrName 'crmaestertest' } |
      Should -Throw '*did not return a valid digest*'
    Should -Invoke Invoke-RestMethod -Times 0 -ParameterFilter { $Method -in @('PATCH', 'PUT') }
  }

  It 'resolves the verified job from deployment outputs on direct invocation without listing jobs' {
    Mock Invoke-RestMethod {
      if ($Method -eq 'GET' -and $Uri -like '*/jobs?api-version=*') {
        throw 'Direct image build must reuse shared exact target helpers rather than listing jobs'
      }
      if ($Method -eq 'GET') { return New-VerifiedJobPayload }
    }

    & $buildScript -SubscriptionId $subscriptionId -TenantId $tenantId -ResourceGroupName $resourceGroupName `
      -EnvironmentName $environmentName

    Should -Invoke Invoke-RestMethod -Times 2 -Exactly -ParameterFilter {
      $Method -eq 'GET' -and $Uri -like "*/jobs/${deployedJobName}?api-version=*"
    }
    $global:maesterBuildCalls | Should -Be 1
  }

  It 'fails before image build when the target job is missing the solution tag or has empty tags/identity' {
    Mock Invoke-RestMethod {
      New-VerifiedJobPayload -Tags @{ workload = 'maester'; environment = $environmentName; managedBy = 'azd' }
    }

    {
      & $buildScript -SubscriptionId $subscriptionId -TenantId $tenantId -ResourceGroupName $resourceGroupName `
        -EnvironmentName $environmentName
    } | Should -Throw '*does not match its exact output, scope, tags, and managed identity*'
    $global:maesterBuildCalls | Should -Be 0
    Should -Invoke Invoke-RestMethod -Times 0 -Exactly -ParameterFilter { $Method -eq 'PUT' }

    Mock Invoke-RestMethod {
      New-VerifiedJobPayload -Tags @{} -Identity @{}
    }

    {
      & $buildScript -SubscriptionId $subscriptionId -TenantId $tenantId -ResourceGroupName $resourceGroupName `
        -EnvironmentName $environmentName
    } | Should -Throw '*does not match its exact output, scope, tags, and managed identity*'
    $global:maesterBuildCalls | Should -Be 0
    Should -Invoke Invoke-RestMethod -Times 0 -Exactly -ParameterFilter { $Method -eq 'PUT' }
  }

  It 'fails before image build when the target job principal differs or outputs contain Guid.Empty' {
    Mock Invoke-RestMethod {
      New-VerifiedJobPayload -Identity @{ type = 'SystemAssigned'; principalId = '44444444-4444-4444-8444-444444444444' }
    }

    {
      & $buildScript -SubscriptionId $subscriptionId -TenantId $tenantId -ResourceGroupName $resourceGroupName `
        -EnvironmentName $environmentName
    } | Should -Throw '*does not match its exact output, scope, tags, and managed identity*'
    $global:maesterBuildCalls | Should -Be 0

    $global:maesterNamedAzdValues['containerAppJobPrincipalId'] = [guid]::Empty.ToString()
    Mock Invoke-RestMethod { throw 'Unexpected ARM request' }
    {
      & $buildScript -SubscriptionId $subscriptionId -TenantId $tenantId -ResourceGroupName $resourceGroupName `
        -EnvironmentName $environmentName
    } | Should -Throw '*containerAppJobName and containerAppJobPrincipalId must identify the main runtime resource*'
    $global:maesterBuildCalls | Should -Be 0
  }

  It 'blocks direct image build on persisted-only incompatible feature settings before ACR work' {
    $global:maesterNamedAzdValues['MAIL_RECIPIENT'] = 'ops@example.com'
    Mock Invoke-RestMethod { throw 'Unexpected ARM request' }

    {
      & $buildScript -SubscriptionId $subscriptionId -TenantId $tenantId -ResourceGroupName $resourceGroupName `
        -EnvironmentName $environmentName
    } | Should -Throw '*compatibility.v3.incompatibleConfiguration*MAIL_RECIPIENT*'
    $global:maesterAcrListCalls | Should -Be 0
    $global:maesterBuildCalls | Should -Be 0
    Should -Invoke Invoke-RestMethod -Times 0 -Exactly
  }

  It 'rejects case-mismatched default vs named azd environment names before ACR work' {
    $global:maesterDefaultAzdValues['AZURE_ENV_NAME'] = 'VeryLongEnvironment'
    Mock Invoke-RestMethod { throw 'Unexpected ARM request' }

    {
      & $buildScript -SubscriptionId $subscriptionId -TenantId $tenantId -ResourceGroupName $resourceGroupName `
        -EnvironmentName $environmentName
    } | Should -Throw '*default azd environment differs*'
    $global:maesterAcrListCalls | Should -Be 0
    $global:maesterBuildCalls | Should -Be 0
  }

  It 'rejects an explicit job name that differs from deployment outputs before ACR work' {
    Mock Invoke-RestMethod { throw 'Unexpected ARM request' }

    {
      & $buildScript -SubscriptionId $subscriptionId -TenantId $tenantId -ResourceGroupName $resourceGroupName `
        -EnvironmentName $environmentName -ContainerAppJobName 'caj-other-job'
    } | Should -Throw '*differs from deployment output containerAppJobName*'
    $global:maesterAcrListCalls | Should -Be 0
    $global:maesterBuildCalls | Should -Be 0
  }

  It 'fails before image build when the named job does not exist' {
    Mock Invoke-RestMethod { throw 'not found' }

    {
      & $buildScript -SubscriptionId $subscriptionId -TenantId $tenantId -ResourceGroupName $resourceGroupName `
        -EnvironmentName $environmentName -ContainerAppJobName $deployedJobName
    } | Should -Throw '*not found*'
    $global:maesterBuildCalls | Should -Be 0
  }

  It 'rejects an unrelated singleton registry before building' {
    $global:maesterAcrListResponse = '[{"name":"otherregistry","loginServer":"otherregistry.azurecr.io","tags":{"environment":"other","managedBy":"azd","workload":"maester","solution":"container-app-job"}}]'
    Mock Invoke-RestMethod { throw 'Unexpected ARM request' }

    {
      & $buildScript -SubscriptionId $subscriptionId -TenantId $tenantId -ResourceGroupName $resourceGroupName `
        -EnvironmentName $environmentName -ContainerAppJobName $deployedJobName
    } | Should -Throw '*Could not identify one Maester Azure Container Registry*'
    $global:maesterBuildCalls | Should -Be 0
    Should -Invoke Invoke-RestMethod -Times 0 -Exactly
  }

  It 'rejects ambiguous matching registries before building' {
    $global:maesterAcrListResponse = '[{"name":"registryone","loginServer":"registryone.azurecr.io","tags":{"environment":"verylongenvironment","managedBy":"azd","workload":"maester","solution":"container-app-job"}},{"name":"registrytwo","loginServer":"registrytwo.azurecr.io","tags":{"environment":"verylongenvironment","managedBy":"azd","workload":"maester","solution":"container-app-job"}}]'
    Mock Invoke-RestMethod { throw 'Unexpected ARM request' }

    {
      & $buildScript -SubscriptionId $subscriptionId -TenantId $tenantId -ResourceGroupName $resourceGroupName `
        -EnvironmentName $environmentName -ContainerAppJobName $deployedJobName
    } | Should -Throw '*Could not identify one Maester Azure Container Registry*'
    $global:maesterBuildCalls | Should -Be 0
    Should -Invoke Invoke-RestMethod -Times 0 -Exactly
  }

  It 'rejects an explicit registry name absent from the selected resource group' {
    Mock Invoke-RestMethod { throw 'Unexpected ARM request' }

    {
      & $buildScript -SubscriptionId $subscriptionId -TenantId $tenantId -ResourceGroupName $resourceGroupName `
        -EnvironmentName $environmentName -ContainerAppJobName $deployedJobName `
        -AcrName 'missingregistry'
    } | Should -Throw '*Could not identify one Maester Azure Container Registry*'
    $global:maesterBuildCalls | Should -Be 0
    Should -Invoke Invoke-RestMethod -Times 0 -Exactly
  }

  It 'rejects an explicit registry name whose ownership tags do not match before building' {
    $softHyphenEnv = "very$([char]0x00AD)longenvironment"
    foreach ($badTags in @(
        @{ environment = $environmentName; managedBy = 'azd'; workload = 'maester'; solution = 'other' }
        @{ environment = 'otherenv'; managedBy = 'azd'; workload = 'maester'; solution = 'container-app-job' }
        @{ environment = $softHyphenEnv; managedBy = 'azd'; workload = 'maester'; solution = 'container-app-job' }
        @{ environment = $environmentName; workload = 'maester'; solution = 'container-app-job' }
      )) {
      $global:maesterAcrListResponse = (@(@{
            name        = 'crmaestertest'
            loginServer = 'crmaestertest.azurecr.io'
            tags        = $badTags
          }) | ConvertTo-Json -Depth 5 -Compress)
      Mock Invoke-RestMethod { throw 'Unexpected ARM request' }

      {
        & $buildScript -SubscriptionId $subscriptionId -TenantId $tenantId -ResourceGroupName $resourceGroupName `
          -EnvironmentName $environmentName -ContainerAppJobName $deployedJobName `
          -AcrName 'crmaestertest'
      } | Should -Throw '*Could not identify one Maester Azure Container Registry*'
      $global:maesterBuildCalls | Should -Be 0
      Should -Invoke Invoke-RestMethod -Times 0 -Exactly
    }
  }

  It 'rejects a deployment-output-selected registry whose ownership tags do not match before building' {
    $global:maesterDefaultAzdValues['acrName'] = 'recordedacr'
    $global:maesterNamedAzdValues['acrName'] = 'recordedacr'
    $global:maesterAcrListResponse = '[{"name":"recordedacr","loginServer":"recordedacr.azurecr.io","tags":{"environment":"verylongenvironment","managedBy":"azd","workload":"maester","solution":"other"}}]'
    Mock Invoke-RestMethod { throw 'Unexpected ARM request' }

    {
      & $buildScript -SubscriptionId $subscriptionId -TenantId $tenantId -ResourceGroupName $resourceGroupName `
        -EnvironmentName $environmentName -ContainerAppJobName $deployedJobName
    } | Should -Throw '*Could not identify one Maester Azure Container Registry*'
    $global:maesterBuildCalls | Should -Be 0
    Should -Invoke Invoke-RestMethod -Times 0 -Exactly
  }
}
