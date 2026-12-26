BeforeAll {
  $repoRoot = Split-Path $PSScriptRoot -Parent
  $migrationModule = Import-Module (Join-Path $repoRoot 'scripts/Maester-KeylessMigration.psm1') -Force -PassThru
}
AfterAll {
  # Other suites load a fixture copy by path. Leave no competing mock target.
  Remove-Module -ModuleInfo $migrationModule -Force -ErrorAction Stop
}
Describe 'Read-only keyless migration guard' {
  BeforeEach {
    InModuleScope Maester-KeylessMigration {
      $script:sub = '11111111-1111-4111-8111-111111111111'
      $script:tenant = '22222222-2222-4222-8222-222222222222'
      $script:group = "/subscriptions/$sub/resourceGroups/rg-test"
      $script:account = "$group/providers/Microsoft.Storage/storageAccounts/test"
      $script:job = "$group/providers/Microsoft.App/jobs/job"
      $script:environment = "$group/providers/Microsoft.App/managedEnvironments/env"
      $script:principal = '33333333-3333-4333-8333-333333333333'
      $script:state = @{ missing = $false; sharedKey = $false; omitSharedKey = $false; volume = $false; registration = $false; broadRole = $false; roleId = 'ba92f5b4-2d11-453d-a403-e96b0029c9fe'; roleScope = $script:account; rolesMissing = $false; wrongGroup = $false }
      Mock Get-MaesterDeploymentValues { @{ AZURE_TENANT_ID = $script:tenant } }
      Mock Get-AzCliSubscriptionContext { @{ id = $script:sub; tenantId = $script:tenant } }
      Mock Invoke-MaesterMigrationRead {
        param($Path)
        if ($Path -eq "${script:group}?api-version=2021-04-01") {
          if ($state.missing) { return $null }
          return @{ id = $(if ($state.wrongGroup) { '/wrong' } else { $script:group }) }
        }
        if ($Path -eq "$script:group/resources?api-version=2021-04-01") {
          return @{ value = @(@{ id = $script:account; type = 'Microsoft.Storage/storageAccounts' }, @{ id = $script:job; type = 'Microsoft.App/jobs' }, @{ id = $script:environment; type = 'Microsoft.App/managedEnvironments' }) }
        }
        if ($Path -eq "${script:account}?api-version=2023-05-01") {
          $properties = @{ provisioningState = 'Succeeded'; allowSharedKeyAccess = $state.sharedKey }
          if ($state.omitSharedKey) { $properties.Remove('allowSharedKeyAccess') }
          return @{ id = $script:account; properties = $properties }
        }
        if ($Path -eq "${script:job}?api-version=2024-03-01") { return @{ id = $script:job; identity = @{ principalId = $script:principal }; properties = @{ template = @{ volumes = @(if ($state.volume) { @(@{ name = 'scripts'; storageType = 'AzureFile' }) } else { @() }) } } } }
        if ($Path -eq "$script:environment/storages?api-version=2024-03-01") { return @{ value = @(if ($state.registration) { @(@{ id = "$script:environment/storages/scriptstorage"; name = 'scriptstorage'; properties = @{ azureFile = @{ accountName = 'test' } } }) } else { @() }) } }
        if ($Path -like '*/providers/Microsoft.Authorization/roleAssignments?*') {
          if ($state.rolesMissing) { return @{} }
          return @{ value = @(if ($state.broadRole) { @(@{ id = "$($state.roleScope)/providers/Microsoft.Authorization/roleAssignments/old"; properties = @{ principalId = $script:principal; roleDefinitionId = "/providers/Microsoft.Authorization/roleDefinitions/$($state.roleId)" } }) } else { @() }) }
        }
        throw "Unexpected read: $Path"
      }
      $script:parameters = @{ SubscriptionId = $sub; TenantId = $tenant; ResourceGroupName = 'rg-test'; EnvironmentName = 'test' }
    }
  }
  It 'permits a verified fresh resource group and a verified keyless deployment' {
    InModuleScope Maester-KeylessMigration {
      { Assert-MaesterKeylessProvisioning @parameters } | Should -Not -Throw
      $state.missing = $true
      { Assert-MaesterKeylessProvisioning @parameters } | Should -Not -Throw
    }
  }
  It 'blocks <Field> without any write path' -ForEach @(@{ Field = 'sharedKey' }, @{ Field = 'volume' }, @{ Field = 'registration' }, @{ Field = 'broadRole' }) {
    InModuleScope Maester-KeylessMigration -Parameters @{ Field = $Field } {
      $state[$Field] = $true
      { Assert-MaesterKeylessProvisioning @parameters } | Should -Throw '*receipt-aware*'
    }
  }
  It 'rejects inventory with the Shared Key setting absent' {
    InModuleScope Maester-KeylessMigration {
      $state.omitSharedKey = $true
      { Assert-MaesterKeylessProvisioning @parameters } | Should -Throw '*Shared Key*'
    }
  }
  It 'requires a JSON boolean false in storage inventory: <Value>' -ForEach @(
    @{ Value = 'false' }, @{ Value = 0 }, @{ Value = $null }, @{ Value = @(1) }
  ) {
    InModuleScope Maester-KeylessMigration -Parameters @{ Value = $Value } {
      $state.sharedKey = $Value
      { Assert-MaesterKeylessProvisioning @parameters } | Should -Throw '*Shared Key*'
    }
  }
  It 'blocks inherited Blob Data Owner without pretending Reader restricts it' {
    InModuleScope Maester-KeylessMigration {
      $state.broadRole = $true
      $state.roleId = 'b7e6dc6d-f1e8-4753-8033-0f276bb0955b'
      $state.roleScope = "/subscriptions/$sub"
      { Assert-MaesterKeylessProvisioning @parameters } | Should -Throw '*Broad job Blob writer*'
      Should -Invoke Invoke-MaesterMigrationRead -Times 1 -Exactly -ParameterFilter { $Path -like '*roleAssignments?*atScope()*' }
    }
  }
  It 'fails closed on incomplete inventories and wrong group identity' {
    InModuleScope Maester-KeylessMigration {
      $state.rolesMissing = $true
      { Assert-MaesterKeylessProvisioning @parameters } | Should -Throw '*Missing role assignment*'
      $state.wrongGroup = $true
      { Assert-MaesterKeylessProvisioning @parameters } | Should -Throw '*identity mismatch*'
    }
  }
  It 'runs before wizard and receipt initialization and has no mutation API' {
    $hook = Get-Content (Join-Path $repoRoot 'scripts/Run-AzdPreProvision.ps1') -Raw
    $hook.IndexOf('Assert-MaesterKeylessProvisioning -') | Should -BeLessThan $hook.IndexOf('Invoke-MaesterPreProvision `')
    $setup = Get-Content (Join-Path $repoRoot 'scripts/Setup-PostDeploy.ps1') -Raw
    $setup.IndexOf('Assert-MaesterKeylessProvisioning -') | Should -BeLessThan $setup.IndexOf('Assert-GraphAccess -')
    $setup | Should -Match '(?s)function Assert-CurrentSetupTargets \{\s+Assert-MaesterKeylessProvisioning -'
    $module = Get-Content (Join-Path $repoRoot 'scripts/Maester-KeylessMigration.psm1') -Raw
    $module | Should -Not -Match '-Method (PUT|POST|PATCH|DELETE)|Set-Content|Remove-Item|listKeys'
    $module | Should -Match '-MaximumRedirection 0'
  }
}

Describe 'Migration transport boundaries' {
  BeforeEach {
    InModuleScope Maester-KeylessMigration {
      $script:group = '/subscriptions/11111111-1111-4111-8111-111111111111/resourceGroups/rg-test'
      $script:transport = @{ status = 200; headers = @{}; content = '{"value":[]}' }
      Mock Get-AzCliAccessToken { 'test-token-never-logged' }
      Mock Invoke-WebRequest { [pscustomobject]@{ StatusCode = $script:transport.status; Headers = $script:transport.headers; Content = $script:transport.content } }
      $script:read = @{ GroupId = $group; SubscriptionId = '11111111-1111-4111-8111-111111111111'; TenantId = '22222222-2222-4222-8222-222222222222' }
    }
  }
  It 'allows only exact resource-group 404 as absence' {
    InModuleScope Maester-KeylessMigration {
      $transport.status = 404
      $transport.content = '{"error":{"code":"ResourceGroupNotFound"}}'
      Invoke-MaesterMigrationRead @read -Path "${group}?api-version=2021-04-01" | Should -BeNullOrEmpty
      { Invoke-MaesterMigrationRead @read -Path "$group/resources?api-version=2021-04-01" } | Should -Throw '*incomplete*'
    }
  }
  It 'rejects ambiguous migration group absence <Case>' -ForEach @(
    @{Case='empty';Body='';Status=404}
    @{Case='wrong group';Body='{"error":{"code":"ResourceGroupNotFound","target":"/other"}}';Status=404}
    @{Case='duplicate';Body='{"error":{"code":"NotFound","Code":"ResourceGroupNotFound"}}';Status=404}
    @{Case='string status';Body='{"error":{"code":"ResourceGroupNotFound"}}';Status='404'}
    @{Case='mixed';Body='{"error":{"code":"ResourceGroupNotFound"},"value":[]}';Status=404}
  ) {
    InModuleScope Maester-KeylessMigration -Parameters @{Body=$Body;Status=$Status} {
      $transport.status = $Status
      $transport.content = $Body
      { Invoke-MaesterMigrationRead @read -Path "${group}?api-version=2021-04-01" } | Should -Throw
      Should -Invoke Invoke-WebRequest -Exactly -Times 1
    }
  }
  It 'rejects redirect and denied inventory status <Code>' -ForEach @(301, 302, 401, 403, 500) {
    InModuleScope Maester-KeylessMigration -Parameters @{ Code = $_ } {
      $transport.status = $Code
      { Invoke-MaesterMigrationRead @read -Path "$group/resources?api-version=2021-04-01" } | Should -Throw '*incomplete*'
    }
  }
  It 'rejects pagination and target escapes before new requests' {
    InModuleScope Maester-KeylessMigration {
      $transport.content = '{"value":[],"nextLink":"https://evil.invalid"}'
      { Invoke-MaesterMigrationRead @read -Path "$group/resources?api-version=2021-04-01" } | Should -Throw '*paginated*'
      { Invoke-MaesterMigrationRead @read -Path "$group-other/resources?api-version=2021-04-01" } | Should -Throw '*escaped*'
      Should -Invoke Invoke-WebRequest -Times 1 -Exactly -ParameterFilter { $Method -eq 'GET' -and $MaximumRedirection -eq 0 -and $TimeoutSec -eq 60 -and $OperationTimeoutSeconds -eq 60 }
    }
  }
}

Describe 'Complete keyless ARM responses through the provisioning guard' {
  BeforeEach {
    InModuleScope Maester-KeylessMigration {
      $sub = '11111111-1111-4111-8111-111111111111'
      $tenant = '22222222-2222-4222-8222-222222222222'
      $script:bound = @{SubscriptionId=$sub;TenantId=$tenant;ResourceGroupName='rg-selected';EnvironmentName='selected'}
      $rg = "/subscriptions/$sub/resourceGroups/rg-selected"
      $environment = "$rg/providers/Microsoft.App/managedEnvironments/env"
      $account = "$rg/providers/Microsoft.Storage/storageAccounts/store"
      $role = "/subscriptions/$sub/providers/Microsoft.Authorization/roleAssignments/33333333-3333-4333-8333-333333333333"
      $script:pages = [ordered]@{
        group = @{Path="${rg}?api-version=2021-04-01"; Body=@{id=$rg}}
        resources = @{Path="$rg/resources?api-version=2021-04-01"; Body=@{count=2;value=@(
          @{id=$environment;type='Microsoft.App/managedEnvironments'}
          @{id=$account;type='Microsoft.Storage/storageAccounts'}
        )}}
        storages = @{Path="$environment/storages?api-version=2024-03-01"; Body=@{value=@()}}
        account = @{Path="${account}?api-version=2023-05-01"; Body=@{id=$account;properties=@{allowSharedKeyAccess=$false}}}
        roles = @{Path="$account/providers/Microsoft.Authorization/roleAssignments?`$filter=atScope()&api-version=2022-04-01"; Body=@{count=1;value=@(
          @{id=$role;properties=@{principalId=$tenant;roleDefinitionId='/providers/Microsoft.Authorization/roleDefinitions/acdd72a7-3385-48ef-bd42-f606fba81ae7'}}
        )}}
      }
      $script:reads = [Collections.Generic.List[string]]::new()
      $script:override = @{}
      Mock Get-MaesterDeploymentValues { @{AZURE_TENANT_ID=$bound.TenantId} }
      Mock Get-AzCliSubscriptionContext {}
      Mock Get-AzCliAccessToken { 'synthetic' }
      Mock Invoke-WebRequest {
        param($Method,$Uri,$MaximumRedirection)
        $key = @($pages.Keys)[$reads.Count]
        $page = $pages[$key]
        if ($Method -cne 'GET' -or $Uri -cne "https://management.azure.com$($page.Path)" -or $MaximumRedirection -ne 0) {
          throw 'Unexpected migration request'
        }
        $reads.Add($key)
        $response = @{StatusCode=200;Headers=@{};Content=($page.Body|ConvertTo-Json -Depth 8 -Compress)}
        if ($override.ContainsKey($key)) {
          foreach ($name in $override[$key].Keys) { $response[$name]=$override[$key][$name] }
        }
        $response
      }
    }
  }
  It 'accepts complete empty and nonempty arrays, optional counts and an inherited role' {
    InModuleScope Maester-KeylessMigration {
      Assert-MaesterKeylessProvisioning @bound
      $reads | Should -Be @('group','resources','storages','account','roles')
    }
  }
  It 'allows ordinary nested, extension and unrelated resources without extra requests' {
    InModuleScope Maester-KeylessMigration {
      $rg = $pages.group.Body.id
      $items = $pages.resources.Body.value
      $items[0].type = 'microsoft.app/MANAGEDENVIRONMENTS'
      $items += @(
        @{id="$rg/providers/Microsoft.Resources/deployments/provision";type='Microsoft.Resources/deployments'}
        @{id="$rg/providers/Microsoft.Network/virtualNetworks/hub/subnets/jobs";type='Microsoft.Network/virtualNetworks/subnets'}
        @{id="$rg/providers/Microsoft.App/jobs/job/executions/run";type='Microsoft.App/jobs/executions'}
        @{id="$rg/providers/Microsoft.Web/sites/providers";type='Microsoft.Web/sites'}
        @{id="$rg/providers/Microsoft.App/jobs/job/providers/Microsoft.Insights/diagnosticSettings/export";type='Microsoft.Insights/diagnosticSettings'}
      )
      $pages.resources.Body = @{count=$items.Count;value=$items}
      Assert-MaesterKeylessProvisioning @bound
      $reads | Should -Be @('group','resources','storages','account','roles')
    }
  }
  It 'refuses a contradictory or incomplete resource before dispatch for <Path>' -ForEach @(
    @{Path='Microsoft.App/jobs/job';Declared='Microsoft.Resources/deployments'}
    @{Path='Microsoft.Resources/deployments/main';Declared='Microsoft.App/jobs'}
    @{Path='Microsoft.App/managedEnvironments/env2';Declared='Microsoft.Web/sites'}
    @{Path='Microsoft.Storage/storageAccounts/second';Declared='Microsoft.Network/virtualNetworks'}
    @{Path='Microsoft.App/jobs/job/executions/run';Declared='Microsoft.App/jobs'}
    @{Path='Microsoft.App/jobs/job/providers/Microsoft.Insights/diagnosticSettings/d';Declared='Microsoft.App/jobs'}
    @{Path='Microsoft.App/jobs';Declared='Microsoft.App/jobs'}
    @{Path='Microsoft.App/jobs/';Declared='Microsoft.App/jobs'}
  ) {
    InModuleScope Maester-KeylessMigration -Parameters @{Suffix=$Path;Declared=$Declared} {
      $pages.resources.Body.value += @{id="$($pages.group.Body.id)/providers/$Suffix";type=$Declared}
      $pages.resources.Body.count++
      { Assert-MaesterKeylessProvisioning @bound } | Should -Throw '*resource*'
      $reads | Should -Be @('group','resources')
    }
  }
  It 'checks <Case> against the actual job principal and a subscription assignment' -ForEach @(
    @{Case='reader';Role='2a2b9908-6ea1-4ae2-8e65-a410df84e7d1';Failure=$null}
    @{Case='writer';Role='BA92F5B4-2D11-453D-A403-E96B0029C9FE';Failure='*Broad job Blob writer*'}
    @{Case='volume';Role='2a2b9908-6ea1-4ae2-8e65-a410df84e7d1';Failure='*Job volume*'}
    @{Case='malformed';Role=$null;Failure='*Invalid migration role definition ID*'}
  ) {
    InModuleScope Maester-KeylessMigration -Parameters @{Case=$Case;Role=$Role;Failure=$Failure} {
      $jobId = "$($pages.group.Body.id)/providers/Microsoft.App/jobs/assessment"
      $principal = '44444444-4444-4444-8444-444444444444'
      $volumes = @(if ($Case -eq 'volume') { @{name='old';storageType='AzureFile'} })
      $pages.resources.Body.value += @{id=$jobId;type='microsoft.app/jobs'}
      $pages.resources.Body.count++
      $pages.Insert(4, 'job', @{Path="${jobId}?api-version=2024-03-01"; Body=@{
        id=$jobId;identity=@{principalId=$principal};properties=@{template=@{volumes=$volumes}}
      }})
      $properties = $pages.roles.Body.value[0].properties
      $properties.principalId = $principal
      $properties.roleDefinitionId = if ($Role) {
        "/subscriptions/$($bound.SubscriptionId)/providers/Microsoft.Authorization/roleDefinitions/$Role"
      } else { 'not-an-arm-id' }
      if ($Failure) { { Assert-MaesterKeylessProvisioning @bound } | Should -Throw $Failure }
      else { Assert-MaesterKeylessProvisioning @bound }
      $reads | Should -Be @('group','resources','storages','account','job','roles')
    }
  }
  It 'accepts a reader at <Level> scope with <Definition> role definition' -ForEach @(
    @{Level='account';Definition='tenant'}
    @{Level='group';Definition='subscription'}
    @{Level='subscription';Definition='subscription'}
    @{Level='management';Definition='management'}
    @{Level='management';Definition='tenant'}
    @{Level='tenant';Definition='tenant'}
  ) {
    InModuleScope Maester-KeylessMigration -Parameters @{Level=$Level;Definition=$Definition} {
      $scopes = @{account=$pages.account.Body.id;group=$pages.group.Body.id;subscription="/subscriptions/$($bound.SubscriptionId)"
        management='/providers/Microsoft.Management/managementGroups/landing-zones';tenant=''}
      $assignment = $pages.roles.Body.value[0]
      $assignment.id = "$($scopes[$Level])/providers/Microsoft.Authorization/roleAssignments/33333333-3333-4333-8333-333333333333"
      $assignment.properties.roleDefinitionId = "$($scopes[$Definition])/providers/Microsoft.Authorization/roleDefinitions/2A2B9908-6EA1-4AE2-8E65-A410DF84E7D1"
      Assert-MaesterKeylessProvisioning @bound
      $reads | Should -Be @('group','resources','storages','account','roles')
    }
  }
  It 'validates the entire role definition even for an unrelated principal (<_>)' -ForEach @(
    'not-an-arm-id'
    '2a2b9908-6ea1-4ae2-8e65-a410df84e7d1'
    '/providers/Microsoft.Authorization/roleDefinitions/not-a-guid'
    '/providers/Microsoft.Authorization/roleDefinitions/00000000-0000-0000-0000-000000000000'
    '/providers/Microsoft.Authorization/roleAssignments/2a2b9908-6ea1-4ae2-8e65-a410df84e7d1'
    '/providers/Microsoft.Authorization/roleDefinitions/2a2b9908-6ea1-4ae2-8e65-a410df84e7d1/'
    '/providers/Microsoft.Authorization/roleDefinitions/2a2b9908-6ea1-4ae2-8e65-a410df84e7d1?fragment'
    '/providers/Microsoft.Management/managementGroups/../providers/Microsoft.Authorization/roleDefinitions/2a2b9908-6ea1-4ae2-8e65-a410df84e7d1'
    '/other/providers/Microsoft.Authorization/roleDefinitions/2a2b9908-6ea1-4ae2-8e65-a410df84e7d1'
  ) {
    InModuleScope Maester-KeylessMigration -Parameters @{Definition=$_} {
      $pages.roles.Body.value[0].properties.roleDefinitionId = $Definition
      { Assert-MaesterKeylessProvisioning @bound } | Should -Throw '*Invalid migration role definition ID*'
      $reads | Should -Be @('group','resources','storages','account','roles')
    }
  }
  It 'blocks <Fault> at <Page> without a retry or further reads' -ForEach @(
    foreach ($page in 'resources','storages','roles') {
      @{Page=$page;Fault='header';Reply=@{Headers=@{'X-Ms-ContinuationToken'=''}}}
      @{Page=$page;Fault='contradiction';Reply=@{Content='{"value":[],"count":1}'}}
      @{Page=$page;Fault='object';Reply=@{Content='{"value":{},"count":0}'}}
      @{Page=$page;Fault='bad item';Reply=@{Content='{"value":[null],"count":1}'}}
    }
    @{Page='resources';Fault='string count';Reply=@{Content='{"value":[],"count":"0"}'}}
    @{Page='resources';Fault='boolean count';Reply=@{Content='{"value":[],"count":false}'}}
    @{Page='resources';Fault='decimal count';Reply=@{Content='{"value":[],"count":0.0}'}}
    @{Page='resources';Fault='null count';Reply=@{Content='{"value":[],"count":null}'}}
    @{Page='resources';Fault='wrong case';Reply=@{Content='{"value":[],"Count":0}'}}
    @{Page='resources';Fault='duplicate';Reply=@{Content='{"value":[],"count":1,"count":0}'}}
    @{Page='resources';Fault='ambiguous value';Reply=@{Content='{"value":[],"Value":[]}'}}
    @{Page='resources';Fault='duplicate IDs';Reply=@{Content='{"value":[{"id":"a"},{"id":"A"}]}'}}
    @{Page='resources';Fault='root array';Reply=@{Content='[{"value":[]}]'}}
    @{Page='storages';Fault='partial status';Reply=@{StatusCode=206}}
    @{Page='storages';Fault='error';Reply=@{Content='{"value":[],"error":{}}'}}
    @{Page='roles';Fault='continuation';Reply=@{Content='{"value":[],"@odata.nextLink":null}'}}
    @{Page='roles';Fault='nonobject headers';Reply=@{Headers=''}}
    @{Page='account';Fault='missing headers';Reply=@{Headers=$null}}
    @{Page='group';Fault='uncertain absence';Reply=@{StatusCode=404;Headers=@{'x-ms-continuationtoken'='more'};Content='{"error":{"code":"ResourceGroupNotFound"}}'}}
    foreach ($header in 'Content-Range','link','X-MS-NEXTLINK','x-ms-skiptoken','x-ms-continuation') {
      @{Page='resources';Fault=$header;Reply=@{Headers=@{$header='more'}}}
    }
  ) {
    InModuleScope Maester-KeylessMigration -Parameters @{Page=$Page;Reply=$Reply} {
      $override[$Page]=$Reply
      { Assert-MaesterKeylessProvisioning @bound } | Should -Throw
      $expected = [array]::IndexOf(@($pages.Keys),$Page)+1
      $reads.Count | Should -Be $expected
      $reads[-1] | Should -BeExactly $Page
      Should -Invoke Invoke-WebRequest -Exactly -Times $expected
    }
  }
}
