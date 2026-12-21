BeforeAll {
  $runner = Join-Path $PSScriptRoot '../scripts/Invoke-MaesterContainerJob.ps1'
  $tokens = $null
  $errors = $null
  $ast = [Management.Automation.Language.Parser]::ParseFile($runner, [ref]$tokens, [ref]$errors)
  $definition = $ast.Find({
    param($node)
    $node -is [Management.Automation.Language.FunctionDefinitionAst] -and
      $node.Name -ceq 'Repair-MaesterRecommendationDiscovery'
  }, $true)
  . ([scriptblock]::Create($definition.Extent.Text))

  function Invoke-RecommendationFixture {
    param([string]$Case, [switch]$Original)

    $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
    $folder = Join-Path $root 'Maester/Entra'
    New-Item $folder -ItemType Directory -Force | Out-Null
    $path = Join-Path $folder 'Test-EntraRecommendations.Tests.ps1'
    Copy-Item (Join-Path $PSScriptRoot 'fixtures/maester-230/RecommendationDiscovery.ps1') $path
    if (-not $Original) {
      Repair-MaesterRecommendationDiscovery $root
      $hash = (Get-FileHash $path).Hash
      Repair-MaesterRecommendationDiscovery $root
      (Get-FileHash $path).Hash | Should -BeExactly $hash
    }

    $mockPath = Join-Path $root 'Graph.ps1'
    @'
function global:Get-MgContext { @{ Environment = 'Mock' } }
function global:Get-MgEnvironment { param($Name) @{ GraphEndpoint = 'https://graph.example.test' } }
function global:Invoke-MtGraphRequest { throw 'Graph unavailable in fixture' }
function global:Invoke-MgGraphRequest {
  param($Method, [uri]$Uri, $OutputType, $ErrorAction)
  if ($Method -cne 'GET' -or $OutputType -cne 'Hashtable' -or
      $Uri.Authority -cne 'graph.example.test' -or $Uri.AbsolutePath -cne '/beta/directory/recommendations') {
    throw 'Unexpected Graph request in fixture'
  }
  $one = @{ id = 'tenant_first'; displayName = 'First'; status = 'completedBySystem'; recommendationType = 'first'; priority = 'low' }
  $two = @{ id = 'tenant_second'; displayName = 'Second'; status = 'completedBySystem'; recommendationType = 'second'; priority = 'low' }
  $next = 'https://graph.example.test/beta/directory/recommendations?$skiptoken=2'
  switch ($env:CAJ_RECOMMENDATION_FIXTURE_CASE) {
    Empty { return @{ value = @() } }
    Singleton { return @{ value = @($one) } }
    Pages {
      if ($Uri.Query -eq '?$skiptoken=2') { return @{ value = @($two) } }
      return @{ value = @($one); '@odata.nextLink' = $next }
    }
    Denied { throw 'Graph unavailable in fixture' }
    Malformed { return @{ value = $one } }
    InvalidRecord { $one.displayName = $true; return @{ value = @($one) } }
    Foreign { return @{ value = @($one); '@odata.nextLink' = 'https://other.example.test/beta/directory/recommendations' } }
    Repeat { return @{ value = @(); '@odata.nextLink' = $next } }
    Duplicate {
      if ($Uri.Query -eq '?$skiptoken=2') { return @{ value = @($one) } }
      return @{ value = @($one); '@odata.nextLink' = $next }
    }
    default { throw 'Unknown fixture selector' }
  }
}
'@ | Set-Content -LiteralPath $mockPath
    $harness = Join-Path $root 'Discover.ps1'
    @'
param($FixturePath, $MockPath, $ResultPath, $Case)
$env:CAJ_RECOMMENDATION_FIXTURE_CASE = $Case
. $MockPath
$config = New-PesterConfiguration
$config.Run.Path = $FixturePath
$config.Run.SkipRun = $true
$config.Run.PassThru = $true
$config.Output.Verbosity = 'None'
$result = Invoke-Pester -Configuration $config
@{
  ContainerErrors = $result.FailedContainersCount
  BlockErrors = $result.FailedBlocksCount
  Names = @($result.Tests | ForEach-Object Name)
  Errors = @($result.Containers.ErrorRecord | ForEach-Object { $_.Exception.Message })
} | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $ResultPath
'@ | Set-Content -LiteralPath $harness
    $output = Join-Path $root 'result.json'
    & (Get-Process -Id $PID).Path -NoProfile -File $harness $path $mockPath $output $Case *> (Join-Path $root 'child.log')
    $LASTEXITCODE | Should -Be 0
    Get-Content $output -Raw | ConvertFrom-Json
  }
}

Describe 'Locked Maester 2.3 recommendation discovery' {
  It 'reproduces the original masking of a Graph error as a Pester data error' {
    $result = Invoke-RecommendationFixture Denied -Original
    ($result.ContainerErrors + $result.BlockErrors) | Should -BeGreaterThan 0
    $result.Errors | Should -Not -Contain 'Graph unavailable in fixture'
    $result.Names.Count | Should -Be 0
  }

  It 'preserves <Case> Graph inventory and original test IDs' -ForEach @(
    @{ Case = 'Empty'; IDs = @() }
    @{ Case = 'Singleton'; IDs = @('first') }
    @{ Case = 'Pages'; IDs = @('first', 'second') }
  ) {
    $result = Invoke-RecommendationFixture $Case
    ($result.ContainerErrors + $result.BlockErrors) | Should -Be 0
    $result.Names.Count | Should -Be $IDs.Count
    @($result.Names | ForEach-Object { ($_ -split ':', 2)[0] }) | Should -Be @($IDs | ForEach-Object { "MT.1024.$_" })
  }

  It 'fails discovery for <Case> instead of returning an empty or partial inventory' -ForEach @(
    @{ Case = 'Denied'; ErrorText = 'Graph unavailable in fixture' }
    @{ Case = 'Malformed'; ErrorText = 'assessment.recommendationResponseInvalid' }
    @{ Case = 'InvalidRecord'; ErrorText = 'assessment.recommendationRecordInvalid' }
    @{ Case = 'Foreign'; ErrorText = 'assessment.recommendationContinuationInvalid' }
    @{ Case = 'Repeat'; ErrorText = 'assessment.recommendationPageRepeated' }
    @{ Case = 'Duplicate'; ErrorText = 'assessment.recommendationRecordInvalid' }
  ) {
    $result = Invoke-RecommendationFixture $Case
    ($result.ContainerErrors + $result.BlockErrors) | Should -BeGreaterThan 0
    $result.Errors | Should -Contain $ErrorText
    $result.Names.Count | Should -Be 0
  }
}
