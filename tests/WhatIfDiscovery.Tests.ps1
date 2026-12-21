BeforeAll {
  $runbook=Join-Path $PSScriptRoot '../scripts/Invoke-MaesterContainerJob.ps1'
  $tokens=$null;$parseErrors=$null
  $ast=[Management.Automation.Language.Parser]::ParseFile($runbook,[ref]$tokens,[ref]$parseErrors)
  foreach($name in @('Initialize-MaesterAssessmentTests','Repair-MaesterWhatIfDiscovery')) {
    $definition=$ast.Find({param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq $name},$true)
    . ([scriptblock]::Create($definition.Extent.Text))
  }
  $fixture=Join-Path $PSScriptRoot 'fixtures/maester-230/WhatIfDiscovery.ps1'
  $harness=Join-Path $PSScriptRoot 'fixtures/Invoke-WhatIfDiscovery.ps1'
  function New-WhatIfFixture {
    $root=Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
    $dir=Join-Path $root 'Maester/Entra';New-Item -ItemType Directory -Path $dir -Force|Out-Null
    $target=Join-Path $dir 'Test-ConditionalAccessWhatIf.Tests.ps1';Copy-Item $fixture $target
    @{root=$root;target=$target}
  }
  function Invoke-WhatIfFixture {
    param($Fixture,[int]$Members,[int]$Emergency,[switch]$FilterMemberToOne,[switch]$StrictDiscovery,[string]$EmergencyFailure = 'None')
    if ($StrictDiscovery) {
      $content = [IO.File]::ReadAllText($Fixture.target)
      [IO.File]::WriteAllText($Fixture.target, ('Set-StrictMode -Version Latest' + "`n" + $content))
    }
    $output=Join-Path $Fixture.root 'result.json'
    & (Get-Process -Id $PID).Path -NoProfile -File $harness -TestPath $Fixture.target -ResultPath $output -MemberCount $Members -EmergencyCount $Emergency -FilterMemberToOne:$FilterMemberToOne -EmergencyFailure $EmergencyFailure -ProbeStrictPlan:$StrictDiscovery *> (Join-Path $Fixture.root 'child.log')
    $LASTEXITCODE|Should -Be 0
    Get-Content $output -Raw|ConvertFrom-Json
  }
}
Describe 'Locked Maester What-If collection compatibility' {
  It 'reproduces the actual scalar emergency-user discovery error before repair' {
    $f=New-WhatIfFixture;$result=Invoke-WhatIfFixture $f -Members 2 -Emergency 1
    ($result.containerErrors+$result.blockErrors)|Should -BeGreaterThan 0
  }
  It 'retains all tests and calls for singleton and multiple collections' -ForEach @(
    @{Members=2;Emergency=1;Filter=$false;Expected=3},
    @{Members=1;Emergency=2;Filter=$false;Expected=3},
    @{Members=2;Emergency=2;Filter=$false;Expected=4},
    @{Members=2;Emergency=1;Filter=$true;Expected=2},
    @{Members=0;Emergency=0;Filter=$false;Expected=0}
  ) {
    $f=New-WhatIfFixture;Repair-MaesterWhatIfDiscovery -TestsPath $f.root|Out-Null
    $result=Invoke-WhatIfFixture $f -Members $Members -Emergency $Emergency -FilterMemberToOne:$Filter
    $result.failed|Should -Be 0;($result.containerErrors+$result.blockErrors)|Should -Be 0
    $result.passed|Should -Be $Expected;@($result.calls).Count|Should -Be $Expected
    @($result.calls|Where-Object {-not $_.userId}).Count|Should -Be 0
    @($result.calls|Where-Object operation -eq emergency).Count|Should -Be $Emergency
    if ($Expected -eq 0) { $result.total|Should -Be 0 }
  }
  It 'keeps regular users when strict discovery finds no emergency users' {
    $f=New-WhatIfFixture;Repair-MaesterWhatIfDiscovery -TestsPath $f.root|Out-Null
    $result=Invoke-WhatIfFixture $f -Members 2 -Emergency 0 -StrictDiscovery
    ($result.containerErrors+$result.blockErrors)|Should -Be 0
    $result.passed|Should -Be 2
    $result.strictPlan|Should -BeExactly 'P1'
    @($result.calls|Where-Object operation -eq legacy).Count|Should -Be 2
    @($result.calls|Where-Object operation -eq emergency).Count|Should -Be 0
  }
  It 'refuses to treat <Failure> as an empty emergency-user result' -ForEach @(
    @{Failure='Malformed'}, @{Failure='Denied'}
  ) {
    $f=New-WhatIfFixture;Repair-MaesterWhatIfDiscovery -TestsPath $f.root|Out-Null
    $result=Invoke-WhatIfFixture $f -Members 2 -Emergency 0 -StrictDiscovery -EmergencyFailure $Failure
    ($result.failed+$result.containerErrors+$result.blockErrors)|Should -BeGreaterThan 0
    @($result.calls).Count|Should -Be 0
  }
  It 'keeps existing multi-user test identities and request arguments' {
    $original=New-WhatIfFixture;$patched=New-WhatIfFixture
    Repair-MaesterWhatIfDiscovery -TestsPath $patched.root|Out-Null
    $a=Invoke-WhatIfFixture $original -Members 2 -Emergency 2
    $b=Invoke-WhatIfFixture $patched -Members 2 -Emergency 2
    $b.names|Should -Be $a.names
    ($b.calls|Select-Object operation,userId,application,client|ConvertTo-Json -Depth 6 -Compress)|Should -BeExactly ($a.calls|Select-Object operation,userId,application,client|ConvertTo-Json -Depth 6 -Compress)
  }
  It 'recognizes its exact repair and is idempotent' {
    $f=New-WhatIfFixture;$first=Repair-MaesterWhatIfDiscovery -TestsPath $f.root
    $before=(Get-FileHash $f.target).Hash;$second=Repair-MaesterWhatIfDiscovery -TestsPath $f.root
    $first.Changed|Should -BeTrue;$second.Changed|Should -BeFalse
    (Get-FileHash $f.target).Hash|Should -BeExactly $before
    $second.EffectiveSha256|Should -BeExactly '9F0C92B4718C7402B36779E1CC0F5DB42664CF89F4C9AC8E34F94EBBA0C45D7F'
  }
  It 'rejects unknown upstream content without rewriting it' {
    $f=New-WhatIfFixture;Add-Content $f.target '# changed upstream'
    $before=(Get-FileHash $f.target).Hash
    {Repair-MaesterWhatIfDiscovery -TestsPath $f.root}|Should -Throw '*whatIfSourceUnrecognized*'
    (Get-FileHash $f.target).Hash|Should -BeExactly $before
  }
}
