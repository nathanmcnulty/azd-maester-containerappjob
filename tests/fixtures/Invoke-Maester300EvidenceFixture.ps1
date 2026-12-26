[CmdletBinding()]
param(
  [Parameter(Mandatory)][string]$Root,
  [Parameter(Mandatory)][ValidateSet('WithPester','Profile','MissingPester')][string]$Scenario,
  [switch]$GraphProfileOnly,
  [switch]$SimulateConnectedAD
)

$ErrorActionPreference = 'Stop'
if (($GraphProfileOnly -or $SimulateConnectedAD) -and $Scenario -cne 'Profile') { throw 'Profile scenario required.' }
$PSModuleAutoloadingPreference = 'None'
Import-Module "$PSHOME/Modules/Microsoft.PowerShell.Management/Microsoft.PowerShell.Management.psd1"
Import-Module "$PSHOME/Modules/Microsoft.PowerShell.Utility/Microsoft.PowerShell.Utility.psd1"
Import-Module "$PSHOME/Modules/Microsoft.PowerShell.Security/Microsoft.PowerShell.Security.psd1"
$env:PSModulePath = "$Root/modules:$PSHOME/Modules"
if ([Environment]::ProcessPath -cne "$Root/engine/pwsh" -or $PSVersionTable.PSVersion.ToString() -cne '7.6.6') {
  throw "Unexpected qualification engine: $([Environment]::ProcessPath) vs $Root/engine/pwsh, $($PSVersionTable.PSVersion)."
}
# Load the actual candidate modules once, then keep the fixture's command
# overrides in place when the runner requests the same exact imports.
$lock = Get-Content -LiteralPath "$Root/candidate/runtime-packages.lock.json" -Raw | ConvertFrom-Json
foreach ($name in 'Az.Accounts','Microsoft.Graph.Authentication','Pester','Maester','DnsClient-PS','ExchangeOnlineManagement','MicrosoftTeams') {
  if ($GraphProfileOnly -and $name -cin 'ExchangeOnlineManagement','MicrosoftTeams') { continue }
  if ($name -ceq 'Pester' -and $Scenario -ceq 'MissingPester') { continue }
  $version = ($lock.packages | Where-Object name -CEQ $name).version
  Import-Module "$Root/modules/$name/$version/$name.psd1"
  $env:PSModulePath = "$Root/modules:$PSHOME/Modules"
}
function Import-Module {
  [CmdletBinding()]
  param($Name, $RequiredVersion, [switch]$Force)
  if ($Name -ceq 'MicrosoftTeams' -and -not $RequiredVersion -and (Get-Module MicrosoftTeams)) { return }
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

$runner = "$Root/candidate/Invoke-MaesterContainerJob.ps1"
$env:CONTAINER_APP_JOB_EXECUTION_NAME = 'offline-execution'
$env:STORAGE_ACCOUNT_NAME = 'offline'
$env:WEB_APP_NAME = 'offline'
$env:WEB_APP_RESOURCE_GROUP_NAME = 'offline'
$state = @{
  Uploads = [Collections.Generic.List[string]]::new()
  PublishedHashes = [Collections.Generic.List[string]]::new()
  PublishedReports = @{}
  Auth = 0; Receipt = $null; Mode = ''; InPackage = $false
}
$fixtureTenant = '19620426-7374-4a86-bbae-58e8871726cc'
$dataElement = [regex]'<script type="application/octet-stream" id="maester-report-data" data-encoding="gzip\+base64">([A-Za-z0-9+/=]+)</script>'
function Connect-AzAccount { [CmdletBinding()] param([switch]$Identity) $state.Auth++ }
function Get-MgContext {
  if ($Scenario -ceq "Profile") { return [pscustomobject]@{ TenantId = "11111111-1111-4111-8111-111111111111" } }
  if (-not $state.InPackage -and $state.Mode -ceq 'graph-tenant-mismatch') { [pscustomobject]@{ TenantId = $fixtureTenant } }
}
function Get-AzContext {
  if ($Scenario -ceq "Profile") { return [pscustomobject]@{ Tenant = @{ Id = "11111111-1111-4111-8111-111111111111" } } }
  if ($state.Mode -ceq 'azure-tenant-mismatch') { [pscustomobject]@{ Tenant = @{ Id = $fixtureTenant } } }
}
function Connect-MgGraph { [CmdletBinding()] param([switch]$Identity,[switch]$NoWelcome) $state.Auth++ }
function Invoke-MgGraphRequest {
  param($Method,$Uri)
  if ($Method -cne 'GET' -or $Uri -cne 'https://graph.microsoft.com/v1.0/domains') { throw 'Unexpected Graph fixture read.' }
  @{value=@(@{isInitial=$true;id='offline.example.test'})}
}
function Invoke-EvidenceExchangeConnection {
  param([switch]$ManagedIdentity,$ShowBanner,$ConnectionUri,$Organization)
  if (-not $ManagedIdentity -or ($ConnectionUri -and $ConnectionUri -cne 'https://ps.compliance.protection.outlook.com/powershell-liveid/')) {
    throw 'Unexpected Exchange fixture connection.'
  }
}
function Invoke-EvidenceTeamsConnection {
  param([switch]$Identity,$TenantId)
  if (-not $Identity) { throw 'Unexpected Teams fixture connection.' }
}
# Aliases take precedence over the optional modules' exported commands.
Set-Alias -Name Connect-ExchangeOnline -Value Invoke-EvidenceExchangeConnection -Scope Global
Set-Alias -Name Connect-MicrosoftTeams -Value Invoke-EvidenceTeamsConnection -Scope Global
function Get-AzAccessToken {
  param($ResourceUrl, [switch]$AsSecureString)
  [pscustomobject]@{ Token = (ConvertTo-SecureString -String 'offline' -AsPlainText -Force) }
}
function Invoke-RestMethod {
  [CmdletBinding()]
  param($Method,$Uri,$Headers,$InFile,$ContentType,[byte[]]$Body)
  if ($Method -ne 'Put' -or ($Uri -notlike 'https://offline.blob.core.windows.net/*' -and
      $Uri -cne 'https://offline.scm.azurewebsites.net/api/vfs/site/wwwroot/index.html')) { throw 'Unexpected transport.' }
  $state.Uploads.Add($Uri)
  if ($state.Mode -ceq 'rewrite-after-validation' -and $state.Uploads.Count -eq 1) {
    [IO.File]::WriteAllText($state.OriginalReportPath, '<html>Rewritten after validation</html>')
  }
  if ($Uri -like '*/validation-receipts/*') {
    $state.ReceiptJson = Get-Content -LiteralPath $InFile -Raw
    $state.Receipt = $state.ReceiptJson | ConvertFrom-Json
  } elseif ($ContentType -ceq 'application/gzip') {
    $state.ArchiveBytes = [IO.File]::ReadAllBytes($InFile)
    $gzip = [IO.Compression.GZipStream]::new([IO.File]::OpenRead($InFile), [IO.Compression.CompressionMode]::Decompress)
    try {
      $buffer = [IO.MemoryStream]::new()
      try {
        $gzip.CopyTo($buffer)
        $state.PublishedReports.Archive = $buffer.ToArray()
      }
      finally { $buffer.Dispose() }
      $state.PublishedHashes.Add([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($state.PublishedReports.Archive)))
    }
    finally { $gzip.Dispose() }
  } else {
    $bytes = if ($PSBoundParameters.ContainsKey('Body')) { ,$Body } else { ,[IO.File]::ReadAllBytes($InFile) }
    $destination = if ($Uri -clike '*/latest.html') { 'Latest' } else { 'WebApp' }
    $state.PublishedReports[$destination] = $bytes
    $state.PublishedHashes.Add([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)))
  }
}

function Invoke-WebRequest {
  [CmdletBinding()]
  param($Method,$Uri,$Headers,$OutFile,$MaximumRedirection)
  if ($Method -cne 'Get' -or $MaximumRedirection -ne 0 -or $Headers.Authorization -cne 'Bearer offline') {
    throw 'Unexpected fixture readback request.'
  }
  $destination = switch -Regex ($Uri.ToString()) {
    '^https://offline[.]blob[.]core[.]windows[.]net/archive/maester-report-offline-execution-[a-f0-9-]+[.]html[.]gz$' { 'Archive' }
    '^https://offline[.]blob[.]core[.]windows[.]net/latest/latest[.]html$' { 'Latest' }
    '^https://offline[.]scm[.]azurewebsites[.]net/api/vfs/site/wwwroot/index[.]html$' { 'WebApp' }
    default { throw 'Unexpected fixture readback destination.' }
  }
  if (-not $state.Uploads.Contains($Uri.ToString())) { throw 'Readback did not use the exact written destination.' }
  if ($destination -ceq 'Archive' -and $state.Mode -cne 'tamper-Archive') {
    [IO.File]::WriteAllBytes($OutFile, $state.ArchiveBytes)
    return
  }
  $bytes = $state.PublishedReports[$destination]
  if ($state.Mode -ceq "tamper-${destination}") {
    $bytes = [byte[]]$bytes.Clone()
    $bytes[0] = $bytes[0] -bxor 1
  }
  if ($destination -ceq 'Archive') {
    $stream = [IO.File]::Create($OutFile)
    try {
      $gzip = [IO.Compression.GZipStream]::new($stream, [IO.Compression.CompressionMode]::Compress, $true)
      try { $gzip.Write($bytes) } finally { $gzip.Dispose() }
    } finally { $stream.Dispose() }
  } else { [IO.File]::WriteAllBytes($OutFile, $bytes) }
}

function Assert-Rejected {
  param([string]$Mode,[string]$Expected)
  $state.Mode = $Mode
  $state.Uploads.Clear()
  $state.PublishedHashes.Clear()
  try {
    $null = & $runner -EnableMaester300Evidence
    throw "Expected $Mode to fail."
  }
  catch {
    if ($_.Exception.Message -cnotlike $Expected) { throw }
  }
  if ($state.Uploads.Count) { throw "${Mode} reached publication." }
  Write-Output "Rejected $Mode before publication ($Expected)."
}

if ($Scenario -ceq 'Profile') {
  . "$PSScriptRoot/Invoke-Maester300ProfileFixture.ps1"
  if ($transport.Count) { throw "Unexpected Maester transport: $($transport -join ', ')" }
  return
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
  It 'GATE.1003: Pester pass' {
    if ($env:MAESTER_EVIDENCE_FIXTURE_SLOW -eq '1') { Start-Sleep -Milliseconds 500 }
    42 | Should -Be 42
  }
  It 'GATE.1004: Pester policy finding' { 42 | Should -Be 7 }
  It 'GATE.1005: Pester skip' -Skip {}
}
'@ | Set-Content -LiteralPath "$tests/Custom/Compatibility.Tests.ps1"

function Edit-FixtureReportField {
  param([string]$Json, [string]$Name, [string]$OldValue, [string]$NewValue)

  $field = [regex]('("' + $Name + '":\s*")' + [regex]::Escape($OldValue) + '"')
  if (-not $field.IsMatch($Json)) { throw "Missing $Name in fixture report." }
  $field.Replace($Json, ('${1}' + $NewValue + '"'), 1)
}

function Edit-FixtureHtmlField {
  param([string]$Html, [string]$Name, [string]$OldValue, [string]$NewValue)

  $element = $dataElement.Match($Html)
  if (-not $element.Success) { throw 'Missing package HTML data element.' }
  $payload = $element.Groups[1]
  $buffer = [IO.MemoryStream]::new([Convert]::FromBase64String($payload.Value))
  $reader = [IO.StreamReader]::new([IO.Compression.GZipStream]::new($buffer, [IO.Compression.CompressionMode]::Decompress))
  try { $json = Edit-FixtureReportField ($reader.ReadToEnd()) $Name $OldValue $NewValue }
  finally { $reader.Dispose() }
  $buffer = [IO.MemoryStream]::new()
  $gzip = [IO.Compression.GZipStream]::new($buffer, [IO.Compression.CompressionLevel]::SmallestSize, $true)
  try { $gzip.Write([Text.Encoding]::UTF8.GetBytes($json)) }
  finally { $gzip.Dispose() }
  try { $Html.Remove($payload.Index, $payload.Length).Insert($payload.Index, [Convert]::ToBase64String($buffer.ToArray())) }
  finally { $buffer.Dispose() }
}

# Only these malformed-evidence probes use GATE cases instead of the profile.
Set-Alias Invoke-Maester300WithPlan Invoke-MalformedProbe -Scope Global
function Invoke-MalformedProbe {
  [CmdletBinding()]
  param($Parameters,[ref]$NativePlan)
  Invoke-MalformedMaester @Parameters
}

function Invoke-MalformedMaester {
  [CmdletBinding()]
  param($Path,$OutputFolder,$OutputFolderFileName,$PesterConfiguration,$Config,$ExcludeTestId,
    [switch]$NonInteractive,[switch]$PassThru,[switch]$DisableTelemetry,[switch]$SkipVersionCheck,
    [switch]$SkipPack,[switch]$SkipGraphConnect)
  if (-not $SkipPack -or -not $SkipGraphConnect -or 'MT.1060' -cnotin $ExcludeTestId -or
      -not (Test-Path -LiteralPath "$Path/Custom/Pilot.Tests.ps1")) { throw 'Unexpected candidate invocation.' }
  if ((Get-Module Maester).Path -cne "$Root/modules/Maester/3.0.0/Maester.psm1") { throw 'Wrong Maester module.' }
  if (Microsoft.Graph.Authentication\Get-MgContext) { throw 'Offline qualification requires an empty Graph context.' }
  if ((Get-Module Pester).Path -cne "$Root/modules/Pester/6.2.0/Pester.psm1") { throw 'Wrong Pester module.' }
  $state.CandidateRun = [guid]$Config.Metadata.RunId
  $parameters = @{} + $PSBoundParameters
  $parameters.Path = $tests
  $parameters.ExcludeTestId = @('GATE.1002')
  if ($state.Mode -eq 'native-error') { $parameters.ExcludeTestId = @() }
  if ($state.Mode -eq 'no-executed') { $parameters.ExcludeTestId += 'GATE.1001','GATE.1003','GATE.1004','GATE.1006' }
  Protect-MaesterTransport
  $env:MAESTER_EVIDENCE_FIXTURE_SLOW = if ($state.Mode -ceq 'stale-engine') { '1' } else { '0' }
  $state.InPackage = $true
  if ($state.Mode -ceq 'no-engine') { $parameters.TestId = @('GATE.1001') }
  if ($state.Mode -ceq 'skipped-only') { $parameters.TestId = @('GATE.1001','GATE.1005') }
  try { $result = Maester\Invoke-Maester @parameters -SkipBuiltIn -NoLogo -OutputMode Plain }
  finally { $state.InPackage = $false }
  $jsonPath = Join-Path $OutputFolder 'assessment.json'
  $htmlPath = Join-Path $OutputFolder 'assessment.html'
  $pesterWitnessPath = $PesterConfiguration.TestResult.OutputPath.Value

  switch -Wildcard ($state.Mode) {
    'native-error' {
      $row = $result.Tests | Where-Object Id -CEQ 'GATE.1002'
      $aggregateProbe = Join-Path $OutputFolder 'test-only-native-error.junit.xml'
      & (Get-Module Maester) {
        param($Result, $Path)
        Export-MtTestResultXml -MaesterResults $Result -Path $Path -Format JUnitXml
      } $result $aggregateProbe
      [xml]$xml = Get-Content -LiteralPath $aggregateProbe -Raw
      if ($row.Result -cne 'Error' -or -not $xml.SelectSingleNode('//testcase[contains(@name,"GATE.1002:")]/skipped')) {
        throw 'Expected a typed native error projected as JUnit skipped.'
      }
    }
    'json-only-operational-record' {
      $json = Get-Content -LiteralPath $jsonPath -Raw | ConvertFrom-Json
      ($json.Tests | Where-Object Id -CEQ 'GATE.1004').ErrorRecord += [pscustomobject]@{
        FullyQualifiedErrorId = 'Authorization_RequestDenied'
      }
      $json | ConvertTo-Json -Depth 5 -WarningAction SilentlyContinue | Out-File -LiteralPath $jsonPath -Encoding UTF8
    }
    'typed-only-operational-record' {
      ($result.Tests | Where-Object Id -CEQ 'GATE.1004').ErrorRecord += [pscustomobject]@{
        FullyQualifiedErrorId = 'Authorization_RequestDenied'
      }
    }
    'matching-*' {
      $finding = $result.Tests | Where-Object Id -CEQ 'GATE.1004'
      $pass = $result.Tests | Where-Object Id -CEQ 'GATE.1003'
      $native = $result.Tests | Where-Object Id -CEQ 'GATE.1001'
      switch -Exact ($state.Mode) {
        'matching-native-diagnostic' { $native.Diagnostics = @('ERROR: Synthetic operation failed') }
        'matching-pass-with-error' {
          $pass.ErrorRecord = @([pscustomobject]@{ FullyQualifiedErrorId = 'Authorization_RequestDenied' })
        }
        'matching-invalid-skip' {
          $finding.Result = 'Skipped'
          $result.FailedCount--
          $result.SkippedCount++
        }
        'matching-unknown-result' { $finding.Result = 'UnknownFutureValue' }
        'matching-root-pass-with-failure' { $result.Result = 'Passed' }
        'matching-root-pass-with-investigation' {
          $finding.Result = 'Investigate'
          $result.FailedCount--
          $result.InvestigateCount++
          $result.Result = 'Passed'
        }
      }
      ConvertTo-Json -InputObject $result -Depth 5 -WarningAction SilentlyContinue | Out-File -LiteralPath $jsonPath -Encoding UTF8
      Maester\Get-MtHtmlReport -MaesterResults $result -RedactUserIdentity None | Out-File -LiteralPath $htmlPath -Encoding UTF8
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
    'invalid-root-result' { $result.Result = @($result.Result) }
    'invalid-tenant' { $result.TenantId = 'not-a-tenant' }
    'wrong-report-path' { $result.OutputFiles.OutputHtmlFile = Join-Path $OutputFolder 'other.html' }
    'json-tenant-mismatch' {
      $json = Edit-FixtureReportField (Get-Content -LiteralPath $jsonPath -Raw) TenantId $result.TenantId $fixtureTenant
      [IO.File]::WriteAllText($jsonPath, $json)
    }
    'json-result-mismatch' {
      $json = Edit-FixtureReportField (Get-Content -LiteralPath $jsonPath -Raw) Result Failed Passed
      [IO.File]::WriteAllText($jsonPath, $json)
    }
    'html-tenant-mismatch' {
      $html = Edit-FixtureHtmlField (Get-Content -LiteralPath $htmlPath -Raw) TenantId $result.TenantId $fixtureTenant
      [IO.File]::WriteAllText($htmlPath, $html)
    }
    'html-result-mismatch' {
      $html = Edit-FixtureHtmlField (Get-Content -LiteralPath $htmlPath -Raw) Result Failed Passed
      [IO.File]::WriteAllText($htmlPath, $html)
    }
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
      [IO.File]::WriteAllText($htmlPath, $state.Html)
    }
    'html-stale-first-*' {
      $html = Get-Content -LiteralPath $htmlPath -Raw
      $freshElement = $dataElement.Match($html)
      $staleElement = ($dataElement.Match($state.Html)).Value
      if (-not $freshElement.Success -or -not $staleElement -or $staleElement -ceq $freshElement.Value) {
        throw 'Expected two genuine payloads from distinct Maester runs.'
      }
      $staleOpening = switch -Exact ($state.Mode) {
        'html-stale-first-single-quote' { "id='maester-report-data'" }
        'html-stale-first-unquoted' { 'id=maester-report-data' }
        'html-stale-first-entity' { 'id="maester&#x2d;report-data"' }
        'html-stale-first-case-space' { "ID`t= `n'maester-report-data'" }
        'html-stale-first-duplicate-attribute' { "id='maester-report-data' ID='discarded'" }
      }
      $staleElement = $staleElement.Replace('id="maester-report-data"', $staleOpening)
      [IO.File]::WriteAllText($htmlPath, $html.Insert($freshElement.Index, $staleElement))
    }
    'html-inert-slot' {
      $html = Get-Content -LiteralPath $htmlPath -Raw
      $html = $dataElement.Replace($html, '<template>$0</template>', 1)
      [IO.File]::WriteAllText($htmlPath, $html)
    }
    'engine-count-mismatch' {
      [xml]$xml = Get-Content -LiteralPath $pesterWitnessPath -Raw
      $xml.DocumentElement.SetAttribute('failed', '0')
      $xml.Save($pesterWitnessPath)
    }
    'engine-case-substitution' {
      [xml]$xml = Get-Content -LiteralPath $pesterWitnessPath -Raw
      $case = $xml.SelectSingleNode("//test-case[@result='Passed']")
      $case.SetAttribute('fullname', $case.GetAttribute('fullname') + ' unrelated case')
      $xml.Save($pesterWitnessPath)
    }
    'engine-case-status-swap' {
      [xml]$xml = Get-Content -LiteralPath $pesterWitnessPath -Raw
      $xml.SelectSingleNode("//test-case[@result='Passed']").SetAttribute('result', 'Failed')
      $xml.SelectSingleNode("//test-case[@result='Failed' and contains(@fullname,'GATE.1004')]").SetAttribute('result', 'Passed')
      $xml.Save($pesterWitnessPath)
    }
    'engine-suite-failure' {
      [xml]$xml = Get-Content -LiteralPath $pesterWitnessPath -Raw
      $suite = $xml.SelectSingleNode('//test-suite')
      [void]$suite.AppendChild($xml.CreateElement('failure'))
      $xml.Save($pesterWitnessPath)
    }
    'engine-missing' { Remove-Item -LiteralPath $pesterWitnessPath }
    'stale-engine' {
      [xml]$previous = $state.PesterWitness
      [xml]$current = Get-Content -LiteralPath $pesterWitnessPath -Raw
      foreach ($attribute in 'total','passed','failed','skipped') {
        if ($previous.DocumentElement.GetAttribute($attribute) -cne $current.DocumentElement.GetAttribute($attribute)) {
          throw 'Expected matching engine counts.'
        }
      }
      [IO.File]::WriteAllText($pesterWitnessPath, $state.PesterWitness)
    }
    'aggregate-exists' { '<testsuites />' | Set-Content -LiteralPath (Join-Path $OutputFolder 'pester-junit.xml') }
    'error-stream' { Write-Error 'Synthetic nonterminating framework error.' }
    'policy' {
      $state.Html = Get-Content -LiteralPath $htmlPath -Raw
      $state.PesterWitness = Get-Content -LiteralPath $pesterWitnessPath -Raw
    }
  }
  $result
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
    $null = Get-Maester300AssessmentEvidence -Output $result -RunId $runId -OutputDirectory $outputDirectory -JunitPath $junit `
      -PesterWitnessPath (Join-Path $outputDirectory 'pester-engine.nunit3.xml') -PesterInvocationStartedAt ([datetimeoffset]::UtcNow)
    throw 'The gate accepted missing-Pester typed evidence.'
  }
  catch {
    if ($_.Exception.Message -cne 'assessment.v3.executionErrors') { throw }
  }
  Write-Output 'Rejected typed PesterNotAvailable evidence.'
} else {
  $env:STORAGE_ACCOUNT_NAME = $null
  $runtimeOutput = @(& $runner -ValidateRuntimeOnly -EnableMaester300Evidence)
  $runtime = $runtimeOutput[-1] | ConvertFrom-Json
  if ($runtime.validation -cne 'runtime-only' -or $runtime.modules.Maester -cne '3.0.0' -or $state.Auth -or $state.Uploads.Count) {
    throw 'Candidate runtime-only check reached assessment or failed to bind the module.'
  }
  Assert-Rejected 'missing-storage' 'assessment.v3.reportDestinationInvalid'
  if ($state.Auth) { throw 'Missing candidate destination reached authentication.' }
  $env:STORAGE_ACCOUNT_NAME = 'offline'
  # A fresh real Pester witness without the reviewed native plan cannot publish.
  Assert-Rejected 'policy' 'assessment.nativePlanMismatch'
  $cases = [ordered]@{
    'matching-native-diagnostic' = 'invalidNativeDiagnostics'
    'matching-pass-with-error' = 'unclassifiedFailure'
    'matching-invalid-skip' = 'unclassifiedFailure'
    'matching-unknown-result' = 'invalidRow'
    'matching-root-pass-with-failure' = 'resultContradiction'
    'matching-root-pass-with-investigation' = 'resultContradiction'
    'json-only-operational-record' = 'jsonMismatch'
    'typed-only-operational-record' = 'jsonMismatch'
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
    'invalid-root-result' = 'invalidMetadata'
    'invalid-tenant' = 'invalidTenant'
    'wrong-report-path' = 'invalidReportIdentity'
    'graph-tenant-mismatch' = 'tenantMismatch'
    'azure-tenant-mismatch' = 'tenantMismatch'
    'stale-json' = 'jsonMismatch'
    'json-array' = 'jsonMismatch'
    'json-row-mismatch' = 'jsonMismatch'
    'json-tenant-mismatch' = 'jsonMismatch'
    'json-result-mismatch' = 'jsonMismatch'
    'stale-html' = 'htmlMismatch'
    'html-tenant-mismatch' = 'htmlMismatch'
    'html-result-mismatch' = 'htmlMismatch'
    'html-stale-first-single-quote' = 'htmlMismatch'
    'html-stale-first-unquoted' = 'htmlMismatch'
    'html-stale-first-entity' = 'htmlMismatch'
    'html-stale-first-case-space' = 'htmlMismatch'
    'html-stale-first-duplicate-attribute' = 'htmlMismatch'
    'html-inert-slot' = 'htmlMismatch'
    'engine-missing' = 'invalidEngineWitness'
    'stale-engine' = 'engineWitnessOutsideInvocation'
    'aggregate-exists' = 'junitAlreadyExists'
    'error-stream' = 'unexpectedOutput'
    'no-executed' = 'noExecutedControls'
  }
  foreach ($mode in $cases.Keys) { Assert-Rejected $mode "assessment.v3.$($cases[$mode])" }
  Assert-Rejected 'engine-count-mismatch' 'assessment.pesterEngineCountMismatch'
  Assert-Rejected 'engine-suite-failure' 'assessment.pesterEngineFailure'
  Assert-Rejected 'no-engine' 'assessment.pesterEngineNoExecutedCases'
  Assert-Rejected 'skipped-only' 'assessment.pesterEngineNoExecutedCases'
  Assert-Rejected 'engine-case-substitution' 'assessment.pesterEngineMembershipMismatch'
  Assert-Rejected 'engine-case-status-swap' 'assessment.pesterEngineMembershipMismatch'
  $brokenSuite = Join-Path $tests 'Custom/BrokenDiscovery.Tests.ps1'
  @'
throw [IO.IOException]::new("Synthetic discovery container failure.")
Describe 'Failed discovery' {
  It 'GATE.1007: Unreachable fixture test' { $true | Should -BeTrue }
}
'@ | Set-Content -LiteralPath $brokenSuite
  try { Assert-Rejected 'mixed-discovery' 'assessment.pesterEngineFailure' }
  finally { Remove-Item -LiteralPath $brokenSuite }
  Assert-Rejected 'policy' 'assessment.nativePlanMismatch'
}
if ($transport.Count) { throw "Unexpected Maester transport: $($transport -join ', ')" }
