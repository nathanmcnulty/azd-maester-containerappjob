[CmdletBinding()]
param(
  [Parameter(Mandatory)][string]$Engine,
  [Parameter(Mandatory)][string]$ModuleRoot,
  [Parameter(Mandatory)][string]$Workspace,
  [Parameter(Mandatory)][ValidateSet('Mixed','MissingPester')][string]$Scenario
)

$ErrorActionPreference = 'Stop'
$env:MAESTER_DISABLE_TELEMETRY = '1'
$env:MAESTER_CONFIG = $null
$env:MAESTER_PACK_LOCK = $null
$env:MAESTER_PACK_HOME = "$Workspace/packs"
$env:MAESTER_PACK_POLICY = $null
$PSModuleAutoloadingPreference = 'None'
# PowerShell prepends its default discovery roots at startup even with PSModulePath set.
$env:PSModulePath = "${ModuleRoot}:$PSHOME/Modules"
Import-Module "$PSHOME/Modules/Microsoft.PowerShell.Management/Microsoft.PowerShell.Management.psd1"
Import-Module "$PSHOME/Modules/Microsoft.PowerShell.Utility/Microsoft.PowerShell.Utility.psd1"
if ([Environment]::ProcessPath -cne $Engine -or $PSHOME -cne [IO.Path]::GetDirectoryName($Engine) -or
    $PSVersionTable.PSVersion.ToString() -cne '7.6.6' -or -not $IsLinux -or
    [Runtime.InteropServices.RuntimeInformation]::ProcessArchitecture -ne 'X64' -or [Environment]::Version.Major -ne 10) {
  throw "Unexpected assessment engine: $([Environment]::ProcessPath), PSHOME=$PSHOME, PowerShell=$($PSVersionTable.PSVersion), .NET=$([Environment]::Version)"
}
Import-Module "$ModuleRoot/Microsoft.Graph.Authentication/2.41.0/Microsoft.Graph.Authentication.psd1"
# The Graph import also initializes PowerShell's default module paths.
$env:PSModulePath = "${ModuleRoot}:$PSHOME/Modules"
$withPester = $Scenario -ceq 'Mixed'
if (-not $withPester -and (Get-Module -Name Pester -ListAvailable)) {
  throw "Pester is discoverable in ${Scenario}: $((Get-Module -Name Pester -ListAvailable).Path -join ', ')"
}
Import-Module "$ModuleRoot/Maester/3.0.0/Maester.psd1"
if (Get-MgContext) { throw 'Run the assessment fixture in a fresh process without a Graph session.' }

$transportAttempts = [Collections.Generic.List[string]]::new()
& (Get-Module Maester) {
  param($Attempts)
  $script:PilotTransportAttempts = $Attempts
  foreach ($command in 'Invoke-WebRequest','Invoke-RestMethod','Invoke-MgGraphRequest','Connect-MgGraph','Send-MtMail','Install-MtPack','Restore-MtPack') {
    Set-Item -Path "function:script:$command" -Value {
      $script:PilotTransportAttempts.Add($MyInvocation.MyCommand.Name)
      throw 'Offline fixture transport forbidden.'
    }
  }
} $transportAttempts

$catalog = Get-Content -LiteralPath "$(Get-Module Maester | Select-Object -ExpandProperty ModuleBase)/Maester.TestCatalog.json" -Raw | ConvertFrom-Json
$roles = Get-Content -LiteralPath "$PSScriptRoot/../../scripts/vendor/Azd.MaesterHooks/Maester-GraphPermissions.json" -Raw | ConvertFrom-Json
$scopes = @(Get-MtGraphScope)
if ($catalog.CatalogVersion -cne '3.0.0' -or (Compare-Object $catalog.GraphPermissions $scopes)) {
  throw 'Unexpected pinned catalog version or default delegated scope inventory.'
}
Compare-Object $roles.profiles.Full $scopes | Format-Table | Out-String | Write-Output

$custom = "$Workspace/custom"
$null = New-Item -ItemType Directory -Path $custom
Push-Location $Workspace
try {
  $pack = @(Get-MtPack -Id 'maester.zero-trust-assessment')
  if ($pack.Count -ne 1 -or -not $pack[0].BuiltIn -or $pack[0].Status -ne 'Ready' -or $pack[0].Tests -le 0) {
    throw 'Shipped Zero Trust pack inventory failed.'
  }
  Write-Output "Shipped pack $($pack[0].Id) $($pack[0].Version): $($pack[0].Tests) tests"
  $null = New-MtTest -Id PILOT.1001 -Title 'Offline native control' -Path $custom
  @'
function Test-Pilot1004 {
  [MaesterTest(Id = 'PILOT.1004', Title = 'Native pass', Service = 'None')]
  [CmdletBinding()]
  param()
  return $true
}
'@ | Set-Content -LiteralPath "$custom/Test.PILOT.1004.ps1"
  @'
function Test-Pilot1005 {
  [MaesterTest(Id = 'PILOT.1005', Title = 'Native runtime error', Service = 'None')]
  [CmdletBinding()]
  param()
  throw [IO.IOException]::new('Synthetic fixture error.')
}
'@ | Set-Content -LiteralPath "$custom/Test.PILOT.1005.ps1"
  foreach ($id in 'PILOT.1004','PILOT.1005') {
    Copy-Item -LiteralPath "$custom/Test.PILOT.1001.md" -Destination "$custom/Test.$id.md"
  }
  @'
Describe 'Offline custom compatibility' {
  It 'PILOT.1002: Pester passes' { 42 | Should -Be 42 }
  It 'PILOT.1003: Pester policy finding' { 42 | Should -Be 7 }
}
'@ | Set-Content -LiteralPath "$custom/Pilot.Tests.ps1"
  $params = @{
    Path = $custom
    Config = @{}
    OutputFolder = "$Workspace/results"
    OutputFolderFileName = 'assessment'
    PesterConfiguration = @{ TestResult = @{ Enabled = $true; OutputFormat = 'JUnitXml'; OutputPath = "$Workspace/junit.xml" } }
    SkipBuiltIn = $true
    SkipPack = $true
    SkipGraphConnect = $true
    SkipVersionCheck = $true
    DisableTelemetry = $true
    NonInteractive = $true
    PassThru = $true
  }
  $builtInParams = $params.Clone()
  $builtInParams.Path = "$Workspace/empty"
  $null = New-Item -ItemType Directory -Path $builtInParams.Path
  $builtInParams.SkipBuiltIn = $false
  $builtInParams.OutputFolder = "$Workspace/builtin-results"
  $builtInParams.Remove('PesterConfiguration')
  $builtIn = Invoke-Maester @builtInParams -DryRun -TestId 'MT.1068','MT.1069'
  foreach ($id in 'MT.1068','MT.1069') {
    $row = @($builtIn.Tests | Where-Object Id -CEQ $id)
    if ($row.Count -ne 1 -or $row[0].Format -cne 'Native' -or $row[0].Result -cne 'Skipped' -or
        $row[0].ReasonCode -cne 'ServiceNotConnected') {
      throw "Expected native built-in discovery for ${id}: $($row | Select-Object Id,Format,Result,ReasonCode | ConvertTo-Json -Compress)"
    }
  }
  $result = Invoke-Maester @params
  $loadedMaester = @(Get-Module -Name Maester)
  $loadedPester = @(Get-Module -Name Pester)
  $identity = [ordered]@{
    Scenario = $Scenario
    Engine = [Environment]::ProcessPath
    PowerShell = $PSVersionTable.PSVersion.ToString()
    DotNet = [Environment]::Version.ToString()
    PSModulePath = $env:PSModulePath
    Maester = @($loadedMaester | Select-Object Path,@{Name='Version'; Expression={$_.Version.ToString()}})
    Pester = @($loadedPester | Select-Object Path,@{Name='Version'; Expression={$_.Version.ToString()}})
  }
  $identity | ConvertTo-Json -Depth 4 | Write-Output
  if ($env:PSModulePath -cne "${ModuleRoot}:$PSHOME/Modules") {
    throw "Assessment module discovery path changed in $Scenario."
  }
  if ($loadedMaester.Count -ne 1 -or $loadedMaester[0].Path -cne "$ModuleRoot/Maester/3.0.0/Maester.psm1" -or
      $loadedMaester[0].Version -ne [version]'3.0.0') {
    throw "Unexpected loaded Maester identity in $Scenario."
  }
  if ($withPester) {
    if ($loadedPester.Count -ne 1 -or $loadedPester[0].Path -cne "$ModuleRoot/Pester/6.2.0/Pester.psm1" -or
        $loadedPester[0].Version -ne [version]'6.2.0') {
      throw "Unexpected loaded Pester identity in $Scenario."
    }
  }
  elseif ($loadedPester.Count -or (Get-Module -Name Pester -ListAvailable)) {
    throw "Pester became available in $Scenario."
  }

  $expected = @{
    'PILOT.1001' = @{ Result = 'Skipped'; Format = 'Native'; JUnit = 'skipped' }
    'PILOT.1002' = @{ Result = 'Passed'; Format = 'Pester'; JUnit = 'pass' }
    'PILOT.1003' = @{ Result = 'Failed'; Format = 'Pester'; JUnit = 'failure' }
    'PILOT.1004' = @{ Result = 'Passed'; Format = 'Native'; JUnit = 'pass' }
    'PILOT.1005' = @{ Result = 'Error'; Format = 'Native'; JUnit = 'skipped' }
  }
  if (-not $withPester) {
    foreach ($id in 'PILOT.1002','PILOT.1003') {
      $expected[$id] = @{ Result = 'Error'; Format = 'Pester'; ReasonCode = 'PesterNotAvailable'; JUnit = 'failure' }
    }
  }
  $errorCount = @($expected.Values | Where-Object Result -CEQ 'Error').Count
  $failureCount = @($expected.Values | Where-Object JUnit -CEQ 'failure').Count
  $skippedCount = @($expected.Values | Where-Object JUnit -CEQ 'skipped').Count
  $json = Get-Content -LiteralPath "$Workspace/results/assessment.json" -Raw | ConvertFrom-Json
  $outputs = @{ 'pass-through' = $result; JSON = $json }
  foreach ($source in $outputs.Keys) {
    $output = $outputs[$source]
    if ($output.SchemaVersion -cne '2.1' -or $output.TotalCount -ne $expected.Count -or
        $output.Tests.Count -ne $expected.Count -or $output.ErrorCount -ne $errorCount) {
      $rows = $output.Tests | Select-Object Id,Result,Format,ReasonCode | ConvertTo-Json -Compress
      throw "Unexpected $Scenario $source schema $($output.SchemaVersion), total $($output.TotalCount), errors $($output.ErrorCount): $rows"
    }
    foreach ($id in $expected.Keys) {
      $row = @($output.Tests | Where-Object Id -CEQ $id)
      if ($row.Count -ne 1 -or $row[0].Id -isnot [string] -or
          $row[0].Result -cne $expected[$id].Result -or $row[0].Format -cne $expected[$id].Format -or
          ($expected[$id].ReasonCode -and $row[0].ReasonCode -cne $expected[$id].ReasonCode)) {
        $observed = $row | Select-Object Id,Result,Format,ReasonCode | ConvertTo-Json -Compress
        throw "Unexpected $Scenario $source row for ${id}: $observed"
      }
    }
  }
  foreach ($extension in 'html','md') {
    if ((Get-Item -LiteralPath "$Workspace/results/assessment.$extension").Length -le 0) { throw "Empty $extension report." }
  }
  $junit = [xml](Get-Content -LiteralPath "$Workspace/junit.xml" -Raw)
  $xmlRoot = $junit.DocumentElement
  if ($xmlRoot.get_Name() -cne 'testsuites' -or $xmlRoot.GetAttribute('tests') -cne [string]$expected.Count -or
      $xmlRoot.GetAttribute('failures') -cne [string]$failureCount -or $xmlRoot.GetAttribute('skipped') -cne [string]$skippedCount -or
      $xmlRoot.HasAttribute('errors') -or $xmlRoot.HasAttribute('disabled') -or
      @($junit.SelectNodes('//testcase')).Count -ne $expected.Count) {
    throw "Unexpected $Scenario JUnit report: $($xmlRoot.OuterXml)"
  }
  foreach ($id in $expected.Keys) {
    $case = @($junit.SelectNodes("//testcase[contains(@name,'${id}:')]"))
    $outcome = $expected[$id].JUnit
    if ($case.Count -ne 1 -or $case[0].SelectSingleNode('error') -or
        [bool]$case[0].SelectSingleNode('failure') -ne ($outcome -ceq 'failure') -or
        [bool]$case[0].SelectSingleNode('skipped') -ne ($outcome -ceq 'skipped')) {
      throw "Unexpected $Scenario JUnit case for ${id}, expected ${outcome}: $($case.OuterXml)"
    }
    if ($expected[$id].ReasonCode -ceq 'PesterNotAvailable') {
      $row = $result.Tests | Where-Object Id -CEQ $id
      if (-not $row.ReasonDetail -or $case[0].SelectSingleNode('failure').GetAttribute('message') -cne $row.ReasonDetail) {
        throw "Unexpected $Scenario JUnit failure detail for ${id}: $($case[0].OuterXml)"
      }
    }
  }

  Import-Module "$PSScriptRoot/../../scripts/Maester.AssessmentEvidence.psm1"
  try {
    $null = Get-MaesterAssessmentEvidence -Output $result -JunitPath "$Workspace/junit.xml" -TestsPath $custom -ReportPath "$Workspace/results/assessment.html"
    throw 'The 2.x evidence gate accepted a 3.x result.'
  }
  catch {
    if ($_.Exception.Message -cne 'assessment.resultInvalid') { throw }
  }
  if ($transportAttempts.Count) { throw "Transport invoked: $($transportAttempts -join ', ')" }
  Write-Output "$Scenario result and reports verified ($errorCount typed errors, $failureCount JUnit failures, $skippedCount JUnit skips). The existing evidence gate rejected 3.0.0 as expected."
}
finally {
  Pop-Location
}
