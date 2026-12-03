[CmdletBinding()]
param(
  [Parameter(Mandatory)][string]$Root,
  [Parameter(Mandatory)][ValidateSet('WithPester','MissingPester')][string]$Scenario
)

$ErrorActionPreference = 'Stop'
$PSModuleAutoloadingPreference = 'None'
Import-Module "$PSHOME/Modules/Microsoft.PowerShell.Management/Microsoft.PowerShell.Management.psd1"
Import-Module "$PSHOME/Modules/Microsoft.PowerShell.Utility/Microsoft.PowerShell.Utility.psd1"
Import-Module "$PSHOME/Modules/Microsoft.PowerShell.Security/Microsoft.PowerShell.Security.psd1"
$env:PSModulePath = "$Root/modules:$PSHOME/Modules"
if ([Environment]::ProcessPath -cne "$Root/engine/pwsh" -or $PSVersionTable.PSVersion.ToString() -cne '7.6.6') {
  throw 'Unexpected qualification engine.'
}
# Load the actual candidate modules once, then keep the fixture's command
# overrides in place when the runner requests the same exact imports.
$lock = Get-Content -LiteralPath "$Root/candidate/runtime-packages.lock.json" -Raw | ConvertFrom-Json
foreach ($name in 'Az.Accounts','Microsoft.Graph.Authentication','Pester','Maester','DnsClient-PS') {
  if ($name -ceq 'Pester' -and $Scenario -ceq 'MissingPester') { continue }
  $version = ($lock.packages | Where-Object name -CEQ $name).version
  Import-Module "$Root/modules/$name/$version/$name.psd1"
  $env:PSModulePath = "$Root/modules:$PSHOME/Modules"
}
function Import-Module {
  [CmdletBinding()]
  param($Name, $RequiredVersion, [switch]$Force)
  if ($RequiredVersion) {
    $loaded = @(Get-Module -Name $Name)
    if ($loaded.Count -ne 1 -or $loaded[0].Version -ne [version]$RequiredVersion) {
      throw "Unexpected fixture import identity for ${Name}: $($loaded | Select-Object Name,Version,Path | Out-String)"
    }
  } else {
    Microsoft.PowerShell.Core\Import-Module @PSBoundParameters -Global
  }
}

# Detect Maester transport even if the engine catches the exception.
$transport = [Collections.Generic.List[string]]::new()
function Protect-MaesterTransport {
  & (Get-Module Maester) {
    param($Attempts)
    $script:TransportAttempts = $Attempts
    foreach ($command in 'Invoke-WebRequest','Invoke-RestMethod','Invoke-MgGraphRequest','Connect-MgGraph','Connect-AzAccount','Send-MtMail','Install-MtPack','Restore-MtPack') {
      Set-Item -Path "function:script:$command" -Value {
        $script:TransportAttempts.Add($MyInvocation.MyCommand.Name)
        throw 'Offline fixture transport forbidden.'
      }
    }
  } $transport
}

$tests = "$Root/controls-$Scenario"
$null = New-Item -ItemType Directory -Path "$tests/Custom"
@'
function Test-EvidenceNativePass {
  [MaesterTest(Id = 'GATE.1001', Title = 'Native pass', Service = 'None')]
  [CmdletBinding()]
  param()
  return $true
}
'@ | Set-Content -LiteralPath "$tests/Test.GATE.1001.ps1"
@'
function Test-EvidenceNativeError {
  [MaesterTest(Id = 'GATE.1002', Title = 'Native exception', Service = 'None')]
  [CmdletBinding()]
  param()
  throw [IO.IOException]::new('Synthetic execution error.')
}
'@ | Set-Content -LiteralPath "$tests/Test.GATE.1002.ps1"
@'
function Test-EvidenceInvestigate {
  [MaesterTest(Id = 'GATE.1006', Title = 'Investigation', Service = 'None')]
  [CmdletBinding()]
  param()
  Add-MtTestResultDetail -Result 'Synthetic observation.' -Investigate
  return $true
}
'@ | Set-Content -LiteralPath "$tests/Test.GATE.1006.ps1"
foreach ($id in 'GATE.1001','GATE.1002','GATE.1006') { 'Offline evidence control' | Set-Content -LiteralPath "$tests/Test.$id.md" }
@'
Describe 'Compatibility' {
  It 'GATE.1003: Pester pass' { 42 | Should -Be 42 }
  It 'GATE.1004: Pester policy finding' { 42 | Should -Be 7 }
  It 'GATE.1005: Pester skip' -Skip {}
}
'@ | Set-Content -LiteralPath "$tests/Custom/Compatibility.Tests.ps1"

$runner = "$Root/candidate/Invoke-MaesterContainerJob.ps1"
$env:CONTAINER_APP_JOB_EXECUTION_NAME = 'offline-execution'
$env:STORAGE_ACCOUNT_NAME = 'offline'
$env:WEB_APP_NAME = 'offline'
$env:WEB_APP_RESOURCE_GROUP_NAME = 'offline'
$state = @{ Uploads = [Collections.Generic.List[string]]::new(); Auth = 0; Receipt = $null; Mode = '' }
function Connect-AzAccount { [CmdletBinding()] param([switch]$Identity) $state.Auth++ }
function Get-MgContext {}
function Connect-MgGraph { [CmdletBinding()] param([switch]$Identity,[switch]$NoWelcome) $state.Auth++ }
function Get-AzAccessToken {
  param($ResourceUrl, [switch]$AsSecureString)
  [pscustomobject]@{ Token = (ConvertTo-SecureString -String 'offline' -AsPlainText -Force) }
}
function Invoke-RestMethod {
  [CmdletBinding()]
  param($Method,$Uri,$Headers,$InFile,$ContentType)
  if ($Method -ne 'Put' -or ($Uri -notlike 'https://offline.blob.core.windows.net/*' -and
      $Uri -cne 'https://offline.scm.azurewebsites.net/api/vfs/site/wwwroot/index.html')) { throw 'Unexpected transport.' }
  $state.Uploads.Add($Uri)
  if ($Uri -like '*/validation-receipts/*') { $state.Receipt = Get-Content -LiteralPath $InFile -Raw | ConvertFrom-Json }
}

function Invoke-Maester {
  [CmdletBinding()]
  param($Path,$OutputFolder,$OutputFolderFileName,$PesterConfiguration,$Config,$ExcludeTestId,
    [switch]$NonInteractive,[switch]$PassThru,[switch]$DisableTelemetry,[switch]$SkipVersionCheck,
    [switch]$SkipPack,[switch]$SkipGraphConnect)
  if (-not $SkipPack -or -not $SkipGraphConnect -or $ExcludeTestId.Count -ne 1 -or $ExcludeTestId[0] -cne 'MT.1060' -or
      @(Get-ChildItem -LiteralPath $Path -Force).Count) { throw 'Unexpected candidate invocation.' }
  if ((Get-Module Maester).Path -cne "$Root/modules/Maester/3.0.0/Maester.psm1") { throw 'Wrong Maester module.' }
  if (Microsoft.Graph.Authentication\Get-MgContext) { throw 'Offline qualification requires an empty Graph context.' }
  if ((Get-Module Pester).Path -cne "$Root/modules/Pester/6.2.0/Pester.psm1") { throw 'Wrong Pester module.' }
  $parameters = @{} + $PSBoundParameters
  $parameters.Path = $tests
  $parameters.ExcludeTestId = @('GATE.1002')
  if ($state.Mode -eq 'clean') { $parameters.ExcludeTestId += 'GATE.1004' }
  if ($state.Mode -eq 'native-error') { $parameters.ExcludeTestId = @() }
  if ($state.Mode -eq 'no-executed') { $parameters.ExcludeTestId += 'GATE.1001','GATE.1003','GATE.1004','GATE.1006' }
  Protect-MaesterTransport
  $result = Maester\Invoke-Maester @parameters -SkipBuiltIn -NoLogo -OutputMode Plain
  $jsonPath = Join-Path $OutputFolder 'assessment.json'

  switch ($state.Mode) {
    'native-error' {
      $row = $result.Tests | Where-Object Id -CEQ 'GATE.1002'
      [xml]$xml = Get-Content -LiteralPath $PesterConfiguration.TestResult.OutputPath.Value -Raw
      if ($row.Result -cne 'Error' -or -not $xml.SelectSingleNode('//testcase[contains(@name,"GATE.1002:")]/skipped')) {
        throw 'Expected a typed native error projected as JUnit skipped.'
      }
    }
    'forged-count' { $result.FailedCount = 0 }
    'root-array' {
      # Emit an array as one success-stream object.
      Write-Output -NoEnumerate @($result)
      return
    }
    'selection-array' { $result.Selection = @($result.Selection) }
    'metadata-array' { $result.RunMetadata = @($result.RunMetadata) }
    'tests-scalar' { $result.Tests = $result.Tests[0] }
    'row-array' { $result.Tests[0] = @($result.Tests[0]) }
    'ordinal-variant' { $result.Tests[0].Format += [char]0 }
    'dry-run' { $result.Selection.DryRun = $true }
    'bad-run-id' { $result.RunMetadata.RunId = @($result.RunMetadata.RunId) }
    'json-array' {
      $json = Get-Content -LiteralPath $jsonPath -Raw | ConvertFrom-Json
      ConvertTo-Json -InputObject @($json) -Depth 30 -WarningAction SilentlyContinue | Set-Content -LiteralPath $jsonPath
    }
    'json-row-mismatch' {
      $json = Get-Content -LiteralPath $jsonPath -Raw | ConvertFrom-Json
      $json.Tests[0].Id = $json.Tests[0].Id.ToLowerInvariant()
      $json | ConvertTo-Json -Depth 30 -WarningAction SilentlyContinue | Set-Content -LiteralPath $jsonPath
    }
    'stale-json' {
      $json = Get-Content -LiteralPath $jsonPath -Raw | ConvertFrom-Json
      $json.RunMetadata.RunId = [guid]::NewGuid().ToString('D')
      $json | ConvertTo-Json -Depth 30 -WarningAction SilentlyContinue | Set-Content -LiteralPath $jsonPath
    }
    'stale-html' {
      Set-Content -LiteralPath (Join-Path $OutputFolder 'assessment.html') $state.Html
    }
    'bad-junit' {
      $junitPath = $PesterConfiguration.TestResult.OutputPath.Value
      [xml]$xml = Get-Content -LiteralPath $junitPath -Raw
      $xml.DocumentElement.SetAttribute('failures', '0')
      $xml.Save($junitPath)
    }
    'error-stream' { Write-Error 'Synthetic nonterminating framework error.' }
    'policy' { $state.Html = Get-Content -LiteralPath (Join-Path $OutputFolder 'assessment.html') -Raw }
  }
  $result
}

function Assert-Rejected {
  param([string]$Mode,[string]$Expected)
  $state.Mode = $Mode
  $state.Uploads.Clear()
  try {
    $null = & $runner -EnableMaester300Evidence
    throw "Expected $Mode to fail."
  }
  catch {
    if ($_.Exception.Message -cnotlike $Expected) { throw }
  }
  if ($state.Uploads.Count) { throw "${Mode} reached publication." }
  Write-Output "Rejected $Mode before publication."
}

if ($Scenario -ceq 'MissingPester') {
  if (Get-Module Pester -ListAvailable) { throw 'Pester is still discoverable.' }
  Assert-Rejected 'missing Pester' 'Required locked modules*Pester*'
  if ($state.Auth) { throw 'Missing Pester reached authentication.' }
  # Also prove the typed failure when invoking the actual engine without the runner preflight.
  Protect-MaesterTransport
  $outputDirectory = "$Root/missing-pester-output"
  $runId = [guid]::NewGuid().ToString('D')
  $junit = "$outputDirectory/junit.xml"
  $result = Maester\Invoke-Maester -Path $tests -Config @{ Metadata = @{ RunId = $runId } } -OutputFolder $outputDirectory `
    -OutputFolderFileName assessment -SkipBuiltIn -SkipPack -SkipGraphConnect -SkipVersionCheck -DisableTelemetry `
    -NonInteractive -PassThru -NoLogo -OutputMode Plain -ExcludeTestId GATE.1002 `
    -PesterConfiguration @{ TestResult = @{ Enabled = $true; OutputFormat = 'JUnitXml'; OutputPath = $junit } }
  if ($result.ErrorCount -lt 1 -or -not @($result.Tests | Where-Object ReasonCode -CEQ 'PesterNotAvailable').Count) {
    throw 'Expected typed PesterNotAvailable evidence.'
  }
  Import-Module "$Root/candidate/Maester.AssessmentEvidence.psm1"
  try {
    $null = Get-Maester300AssessmentEvidence -Output $result -RunId $runId -OutputDirectory $outputDirectory -JunitPath $junit
    throw 'The gate accepted missing-Pester typed evidence.'
  }
  catch {
    if ($_.Exception.Message -cne 'assessment.v3.executionErrors') { throw }
  }
  Write-Output 'Rejected typed PesterNotAvailable evidence.'
} else {
  $state.Mode = 'policy'
  $null = & $runner -EnableMaester300Evidence
  $receipt = $state.Receipt
  if ($state.Uploads.Count -ne 4 -or $receipt.Kind -cne 'MaesterContainer300Assessment' -or
      $receipt.Assessment.Counts.PassedCount -ne 2 -or $receipt.Assessment.Counts.FailedCount -ne 1 -or
      $receipt.Assessment.Counts.InvestigateCount -ne 1 -or $receipt.Assessment.Counts.SkippedCount -ne 1 -or $receipt.Assessment.Counts.NotRunCount -ne 1) {
    throw 'Expected mixed policy evidence and three intercepted publications.'
  }
  $state.Mode = 'clean'
  $state.Uploads.Clear()
  $null = & $runner -EnableMaester300Evidence
  if ($state.Uploads.Count -ne 4 -or $state.Receipt.Assessment.Counts.FailedCount -ne 0) { throw 'Expected a clean publication.' }
  Write-Output 'Accepted mixed Native/Pester results with a policy finding, a skip and an excluded control.'
  $cases = [ordered]@{
    'native-error' = 'executionErrors'
    'forged-count' = 'invalidCount.FailedCount'
    'root-array' = 'invalidShape'
    'selection-array' = 'invalidShape'
    'metadata-array' = 'invalidShape'
    'tests-scalar' = 'invalidShape'
    'row-array' = 'invalidShape'
    'ordinal-variant' = 'invalidRow'
    'bad-run-id' = 'invalidMetadata'
    'dry-run' = 'invalidMetadata'
    'stale-json' = 'invalidMetadata'
    'json-array' = 'invalidShape'
    'json-row-mismatch' = 'resultMismatch'
    'stale-html' = 'invalidMetadata'
    'bad-junit' = 'invalidJUnit'
    'error-stream' = 'unexpectedOutput'
    'no-executed' = 'noExecutedControls'
  }
  foreach ($mode in $cases.Keys) { Assert-Rejected $mode "assessment.v3.$($cases[$mode])" }
}
if ($transport.Count) { throw "Unexpected Maester transport: $($transport -join ', ')" }
