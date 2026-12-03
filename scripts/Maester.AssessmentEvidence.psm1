Set-StrictMode -Version Latest

# Deliberately separate framework health from policy compliance. These are two
# unconditional core tests in the locked Maester 2.3.0 suite, not a coverage claim.
$script:CoreCases = [ordered]@{
  'MT.1068' = 'Maester/Entra/Test-MtTenantCreationRestricted.Tests.ps1'
  'MT.1069' = 'Maester/Entra/Test-MtSecurityGroupCreationRestricted.Tests.ps1'
}

function Get-EvidenceCount {
  param($Value)
  if ($null -eq $Value -or $Value -is [bool] -or $Value -is [string] -or
      $Value -isnot [ValueType] -or $Value -lt 0 -or $Value -gt [int]::MaxValue -or
      [decimal]$Value -ne [math]::Truncate([decimal]$Value)) { throw 'assessment.invalidCount' }
  [int]$Value
}

function Get-MaesterEvidenceSource {
  param([Parameter(Mandatory)][string]$ScriptsRoot, [Parameter(Mandatory)][string]$LockPath)
  [ordered]@{
    RunnerSha256 = (Get-FileHash -LiteralPath (Join-Path $ScriptsRoot 'Invoke-MaesterContainerJob.ps1') -Algorithm SHA256 -ErrorAction Stop).Hash.ToLowerInvariant()
    GateSha256 = (Get-FileHash -LiteralPath (Join-Path $ScriptsRoot 'Maester.AssessmentEvidence.psm1') -Algorithm SHA256 -ErrorAction Stop).Hash.ToLowerInvariant()
    PackageLockSha256 = (Get-FileHash -LiteralPath $LockPath -Algorithm SHA256 -ErrorAction Stop).Hash.ToLowerInvariant()
  }
}

function Get-MaesterAssessmentEvidence {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][AllowNull()][AllowEmptyCollection()][object[]]$Output,
    [Parameter(Mandatory)][string]$JunitPath,
    [Parameter(Mandatory)][string]$TestsPath,
    [Parameter(Mandatory)][string]$ReportPath
  )
  $ErrorActionPreference = 'Stop'
  # Ignore incidental success-stream strings, but never select one of multiple
  # result objects. No HTML/JavaScript is evaluated to recover missing evidence.
  $results = @($Output | Where-Object { $null -ne $_ -and $_.PSObject.Properties['Tests'] })
  if ($results.Count -ne 1) { throw 'assessment.resultMissingOrAmbiguous' }
  $result = $results[0]
  if ($result.EndOfJson -isnot [string] -or $result.EndOfJson -cne 'EndOfJson' -or
      ($result.CurrentVersion -isnot [string] -and $result.CurrentVersion -isnot [version]) -or
      [string]$result.CurrentVersion -cne '2.3.0') { throw 'assessment.resultInvalid' }
  $tests = @($result.Tests)
  foreach ($test in $tests) {
    if ($null -eq $test -or $test.Result -isnot [string]) { throw 'assessment.resultInvalid' }
  }
  $counts = [ordered]@{}
  foreach ($state in 'Passed','Failed','Error','Investigate','Skipped','NotRun') {
    $name = $state + 'Count'
    $counts[$name] = Get-EvidenceCount $result.$name
    if ($counts[$name] -ne @($tests | Where-Object Result -CEQ $state).Count) { throw 'assessment.countMismatch' }
  }
  $counts.TotalCount = Get-EvidenceCount $result.TotalCount
  $sum = 0L
  foreach ($state in 'Passed','Failed','Error','Investigate','Skipped','NotRun') { $sum += $counts[$state + 'Count'] }
  if ($sum -ne $counts.TotalCount -or $tests.Count -ne $counts.TotalCount -or $sum -eq 0) { throw 'assessment.countMismatch' }
  if ($counts.ErrorCount -ne 0) { throw 'assessment.maesterErrors' }
  # Maester reclassifies only selected exception types. An IOException or a
  # mixed assertion/runtime error can still be labelled Failed (or Investigate).
  # Check every record, never only the first, using Pester's stable marker IDs.
  foreach ($test in $tests) {
    if (-not $test.PSObject.Properties['ErrorRecord']) { throw 'assessment.errorRecordsMissing' }
    $records = @($test.ErrorRecord | Where-Object { $null -ne $_ })
    $allowed = switch ($test.Result) {
      'Failed' { @('PesterAssertionFailed') }
      'Skipped' { @('PesterTestSkipped') }
      'Investigate' { @('PesterAssertionFailed','PesterTestSkipped','PesterTestInconclusive') }
      default { @() }
    }
    if ($test.Result -ceq 'Failed' -and $records.Count -eq 0) { throw 'assessment.unclassifiedFailure' }
    foreach ($record in $records) {
      if ($record.FullyQualifiedErrorId -isnot [string] -or $record.FullyQualifiedErrorId -cnotin $allowed) { throw 'assessment.unclassifiedFailure' }
    }
  }
  $core = [ordered]@{}
  foreach ($id in $script:CoreCases.Keys) {
    $matches = @($tests | Where-Object Id -CEQ $id)
    $expectedPath = [IO.Path]::GetFullPath((Join-Path $TestsPath $script:CoreCases[$id]))
    if ($matches.Count -ne 1 -or $matches[0].Result -cnotin @('Passed','Failed') -or
        [string]::IsNullOrWhiteSpace($matches[0].ScriptBlockFile) -or
        [IO.Path]::GetFullPath($matches[0].ScriptBlockFile) -cne $expectedPath) { throw 'assessment.coreNotExecuted' }
    $core[$id] = $matches[0].Result
  }
  $reader = $null
  try {
    $settings = [Xml.XmlReaderSettings]::new()
    $settings.DtdProcessing = [Xml.DtdProcessing]::Prohibit
    $settings.XmlResolver = $null
    $settings.MaxCharactersInDocument = 16777216
    $reader = [Xml.XmlReader]::Create($JunitPath, $settings)
    $document = [Xml.XmlDocument]::new()
    $document.XmlResolver = $null
    $document.Load($reader)
    $root = $document.DocumentElement
    if ($null -eq $root -or $root.get_Name() -cne 'testsuites') { throw 'assessment.junitInvalid' }
    $junit = [ordered]@{}
    foreach ($name in 'tests','errors','failures','disabled') {
      $n = 0
      if (-not $root.HasAttribute($name) -or $root.GetAttribute($name) -cnotmatch '^(0|[1-9][0-9]*)\z' -or
          -not [int]::TryParse($root.GetAttribute($name), [ref]$n)) { throw 'assessment.junitInvalid' }
      $junit[$name] = $n
    }
  }
  catch { throw 'assessment.junitInvalid' }
  finally { if ($null -ne $reader) { $reader.Dispose() } }
  # Pester 6.2.0 root errors = FailedContainersCount + FailedBlocksCount.
  # Maester can reclassify Pester failures/skips as Investigate, so do not equate
  # every Pester failure with a policy finding or reject expected exclusions.
  if ($junit.errors -ne 0) { throw 'assessment.junitErrors' }
  if ($junit.tests -ne $counts.TotalCount -or
      $junit.failures -lt $counts.FailedCount -or $junit.failures -gt ($counts.FailedCount + $counts.InvestigateCount) -or
      $junit.disabled -lt ($counts.SkippedCount + $counts.NotRunCount) -or
      $junit.disabled -gt ($counts.SkippedCount + $counts.NotRunCount + $counts.InvestigateCount) -or
      (($junit.failures - $counts.FailedCount) + ($junit.disabled - $counts.SkippedCount - $counts.NotRunCount)) -gt $counts.InvestigateCount -or
      ($junit.failures + $junit.disabled) -gt $junit.tests) { throw 'assessment.junitCountMismatch' }
  if ([string]::IsNullOrWhiteSpace($result.OutputFiles.OutputHtmlFile) -or [IO.Path]::GetFullPath($result.OutputFiles.OutputHtmlFile) -cne [IO.Path]::GetFullPath($ReportPath)) { throw 'assessment.reportMismatch' }
  if (-not (Test-Path -LiteralPath $ReportPath -PathType Leaf) -or (Get-Item -LiteralPath $ReportPath).Length -le 0) { throw 'assessment.reportMissing' }
  [ordered]@{
    Outcome = 'Completed'; Counts = $counts; CoreCases = $core
    JunitErrors = $junit.errors; JunitTests = $junit.tests
    ReportSha256 = (Get-FileHash -LiteralPath $ReportPath -Algorithm SHA256).Hash.ToLowerInvariant()
    JunitSha256 = (Get-FileHash -LiteralPath $JunitPath -Algorithm SHA256).Hash.ToLowerInvariant()
  }
}

function Assert-EvidenceObject {
  param($Value, [string[]]$Keys)
  if ($Value -isnot [Collections.IDictionary] -or $Value.get_Count() -ne $Keys.Count) { throw 'validation.receiptShape' }
  foreach ($key in $Value.Keys) { if ($key -cnotin $Keys) { throw 'validation.receiptShape' } }
}

function Assert-EvidenceStrings {
  param([Collections.IDictionary]$Value, [string[]]$Keys)
  foreach ($key in $Keys) {
    if ($Value[$key] -isnot [string]) { throw 'validation.receiptScalarRequired' }
  }
}

function Assert-MaesterValidationReceipt {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string]$Json,
    [Parameter(Mandatory)][string]$ExecutionName,
    [Parameter(Mandatory)][Collections.IDictionary]$ExpectedSource,
    [Parameter(Mandatory)][Collections.IDictionary]$ExpectedModules,
    [Parameter(Mandatory)][datetimeoffset]$NotBefore,
    [datetimeoffset]$Now = [datetimeoffset]::UtcNow,
    [Parameter(Mandatory)][bool]$ExpectWebApp,
    [bool]$ExpectMail = $false
  )
  $ErrorActionPreference = 'Stop'
  try {
    if ($Json.Length -gt 16384) { throw 'oversized' }
    # JsonDocument rejects malformed input; enumerate properties to reject
    # duplicate keys rather than allowing last-key-wins coercion.
    $doc = [Text.Json.JsonDocument]::Parse($Json)
    try {
      $stack = [Collections.Generic.Stack[Text.Json.JsonElement]]::new()
      $stack.Push($doc.RootElement)
      while ($stack.Count) {
        $element = $stack.Pop()
        if ($element.ValueKind -eq [Text.Json.JsonValueKind]::Object) {
          $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
          foreach ($property in $element.EnumerateObject()) {
            if (-not $names.Add($property.Name)) { throw 'duplicate' }
            $stack.Push($property.Value)
          }
        }
        elseif ($element.ValueKind -eq [Text.Json.JsonValueKind]::Array) { foreach ($item in $element.EnumerateArray()) { $stack.Push($item) } }
      }
    }
    finally { $doc.Dispose() }
    $r = ConvertFrom-Json -InputObject $Json -AsHashtable -DateKind String -ErrorAction Stop
    Assert-EvidenceObject $r @('SchemaVersion','Kind','ExecutionName','StartedAt','CompletedAt','Source','Runtime','Assessment','Publication')
    Assert-EvidenceObject $r.Source @('RunnerSha256','GateSha256','PackageLockSha256')
    Assert-EvidenceObject $r.Runtime @('PowerShell','DotNet','Edition','OS','Architecture','Modules')
    Assert-EvidenceObject $r.Runtime.Modules @($ExpectedModules.Keys)
    Assert-EvidenceObject $r.Assessment @('Outcome','Counts','CoreCases','JunitErrors','JunitTests','ReportSha256','JunitSha256')
    Assert-EvidenceObject $r.Assessment.Counts @('TotalCount','PassedCount','FailedCount','ErrorCount','InvestigateCount','SkippedCount','NotRunCount')
    Assert-EvidenceObject $r.Assessment.CoreCases @($script:CoreCases.Keys)
    Assert-EvidenceObject $r.Publication @('Archive','Latest','WebApp','Mail')
    # PowerShell comparison operators filter arrays; an array of matching
    # strings can otherwise pass -cne/-cnotmatch checks. Require scalar leaves.
    Assert-EvidenceStrings $r @('Kind','ExecutionName','StartedAt','CompletedAt')
    Assert-EvidenceStrings $r.Source @($r.Source.Keys)
    Assert-EvidenceStrings $r.Runtime @('PowerShell','DotNet','Edition','OS','Architecture')
    Assert-EvidenceStrings $r.Runtime.Modules @($ExpectedModules.Keys)
    Assert-EvidenceStrings $r.Assessment @('Outcome','ReportSha256','JunitSha256')
    Assert-EvidenceStrings $r.Assessment.CoreCases @($script:CoreCases.Keys)
    Assert-EvidenceStrings $r.Publication @($r.Publication.Keys)
    if ((Get-EvidenceCount $r.SchemaVersion) -ne 1 -or $r.Kind -cne 'MaesterContainerAssessment' -or $r.ExecutionName -cne $ExecutionName) { throw 'identity' }
    $started = [datetimeoffset]::ParseExact($r.StartedAt, 'o', [Globalization.CultureInfo]::InvariantCulture)
    $completed = [datetimeoffset]::ParseExact($r.CompletedAt, 'o', [Globalization.CultureInfo]::InvariantCulture)
    if ($started -lt $NotBefore.AddMinutes(-2) -or $completed -lt $started -or $completed -gt $Now.AddMinutes(2)) { throw 'time' }
    foreach ($name in 'RunnerSha256','GateSha256','PackageLockSha256') {
      if ($r.Source[$name] -cnotmatch '^[0-9a-f]{64}\z' -or $r.Source[$name] -cne $ExpectedSource[$name]) { throw 'source' }
    }
    if ($r.Runtime.Edition -cne 'Core' -or $r.Runtime.OS -cne 'Linux' -or $r.Runtime.Architecture -cne 'X64' -or
        $r.Runtime.PowerShell -cne '7.6.6' -or ([version]$r.Runtime.DotNet).Major -ne 10) { throw 'runtime' }
    foreach ($name in $ExpectedModules.Keys) { if ($r.Runtime.Modules[$name] -cne $ExpectedModules[$name]) { throw 'modules' } }
    $a = $r.Assessment
    if ($a.Outcome -cne 'Completed' -or (Get-EvidenceCount $a.Counts.ErrorCount) -ne 0 -or (Get-EvidenceCount $a.JunitErrors) -ne 0) { throw 'assessment' }
    $sum = 0L
    foreach ($state in 'Passed','Failed','Error','Investigate','Skipped','NotRun') { $sum += Get-EvidenceCount $a.Counts[$state + 'Count'] }
    if ($sum -ne (Get-EvidenceCount $a.Counts.TotalCount) -or $sum -eq 0 -or $sum -ne (Get-EvidenceCount $a.JunitTests) -or
        ($a.Counts.PassedCount + $a.Counts.FailedCount) -lt $script:CoreCases.Count) { throw 'counts' }
    foreach ($id in $script:CoreCases.Keys) { if ($a.CoreCases[$id] -cnotin @('Passed','Failed')) { throw 'core' } }
    foreach ($name in 'ReportSha256','JunitSha256') { if ($a[$name] -cnotmatch '^[0-9a-f]{64}\z') { throw 'hash' } }
    if ($r.Publication.Archive -cne 'Published' -or $r.Publication.Latest -cne 'Published' -or $r.Publication.Mail -cne $(if ($ExpectMail) { 'UpstreamUnverified' } else { 'Disabled' }) -or
        $r.Publication.WebApp -cne $(if ($ExpectWebApp) { 'Published' } else { 'Disabled' })) { throw 'publication' }
    $r
  }
  catch { throw 'validation.receiptInvalidOrMismatched' }
}

function ConvertFrom-Maester300Result {
  param($Result, [string]$RunId)

  $equals = [StringComparer]::Ordinal
  $objectType = [System.Management.Automation.PSCustomObject]
  if ($null -eq $Result -or $Result.GetType() -ne $objectType -or
      $null -eq $Result.Selection -or $Result.Selection.GetType() -ne $objectType -or
      $null -eq $Result.RunMetadata -or $Result.RunMetadata.GetType() -ne $objectType -or
      $Result.Tests -isnot [array] -or $Result.Tests.Rank -ne 1) {
    throw 'assessment.v3.invalidShape'
  }
  foreach ($field in 'SchemaVersion','CatalogVersion','EndOfJson') {
    if ($Result.$field -isnot [string]) { throw 'assessment.v3.invalidMetadata' }
  }
  if (-not $equals.Equals($Result.SchemaVersion, '2.1') -or -not $equals.Equals($Result.CatalogVersion, '3.0.0') -or
      -not $equals.Equals($Result.EndOfJson, 'EndOfJson') -or $Result.Selection.DryRun -isnot [bool] -or
      $Result.Selection.DryRun -or $Result.ExecutedAt -isnot [datetime] -or
      $Result.RunMetadata.RunId -isnot [string] -or -not $equals.Equals($Result.RunMetadata.RunId, $RunId)) {
    throw 'assessment.v3.invalidMetadata'
  }

  $counts = [ordered]@{ PassedCount = 0; FailedCount = 0; InvestigateCount = 0; SkippedCount = 0; NotRunCount = 0; ErrorCount = 0; TotalCount = $Result.Tests.Length }
  $states = [Collections.Generic.HashSet[string]]::new([string[]]@('Passed','Failed','Investigate','Skipped','NotRun','Error'), $equals)
  $rows = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::OrdinalIgnoreCase)
  foreach ($row in $Result.Tests) {
    if ($null -eq $row -or $row.GetType() -ne $objectType) { throw 'assessment.v3.invalidShape' }
    foreach ($field in 'Id','Format','Result','Block','Name') {
      if ($row.$field -isnot [string] -or [string]::IsNullOrWhiteSpace($row.$field)) { throw 'assessment.v3.invalidRow' }
    }
    if ((-not $equals.Equals($row.Format, 'Native') -and -not $equals.Equals($row.Format, 'Pester')) -or
        -not $states.Contains($row.Result) -or -not $rows.TryAdd($row.Id, $row)) {
      throw 'assessment.v3.invalidRow'
    }
    foreach ($field in 'ReasonCode','ReasonDetail') {
      if (-not $row.PSObject.Properties[$field] -or ($null -ne $row.$field -and $row.$field -isnot [string])) {
        throw 'assessment.v3.invalidRow'
      }
    }
    $counts[$row.Result + 'Count']++
  }
  foreach ($name in $counts.Keys) {
    $count = $Result.$name
    if (($count -isnot [int] -and $count -isnot [long]) -or $count -ne $counts[$name]) {
      throw "assessment.v3.invalidCount.$name"
    }
  }
  if ($counts.ErrorCount) { throw 'assessment.v3.executionErrors' }
  if (($counts.PassedCount + $counts.FailedCount + $counts.InvestigateCount) -eq 0) {
    throw 'assessment.v3.noExecutedControls'
  }

  [pscustomobject]@{ Counts = $counts; Rows = $rows; OrderedRows = $Result.Tests; ExecutedAt = $Result.ExecutedAt.ToUniversalTime() }
}

function Assert-Maester300ResultAgreement {
  param($Expected, $Actual)

  if ($Expected.ExecutedAt -ne $Actual.ExecutedAt -or $Expected.Rows.Count -ne $Actual.Rows.Count) {
    throw 'assessment.v3.resultMismatch'
  }
  foreach ($row in $Actual.Rows.Values) {
    $expectedRow = $null
    if (-not $Expected.Rows.TryGetValue($row.Id, [ref]$expectedRow)) { throw 'assessment.v3.resultMismatch' }
    foreach ($field in 'Id','Format','Result','ReasonCode','ReasonDetail','Block','Name') {
      if (-not [StringComparer]::Ordinal.Equals($expectedRow.$field, $row.$field)) { throw 'assessment.v3.resultMismatch' }
    }
  }
}

function Assert-Maester300JUnit {
  param([string]$Path, $Result)

  $xml = [xml]::new()
  $reader = [Xml.XmlReader]::Create($Path) # DTDs are prohibited by default.
  try { $xml.Load($reader) } finally { $reader.Dispose() }
  $root = $xml.DocumentElement
  $equals = [StringComparer]::Ordinal
  if (-not $root -or -not $equals.Equals($root.get_Name(), 'testsuites') -or
      $root.get_NamespaceURI() -or -not $equals.Equals($root.GetAttribute('name'), 'Maester')) {
    throw 'assessment.v3.invalidJUnit'
  }
  $cases = [Collections.Generic.Dictionary[string,Collections.Generic.Queue[string]]]::new([StringComparer]::Ordinal)
  foreach ($suite in $root.SelectNodes('*')) {
    if (-not $equals.Equals($suite.get_Name(), 'testsuite') -or $suite.get_NamespaceURI()) { throw 'assessment.v3.invalidJUnit' }
    foreach ($case in $suite.SelectNodes('*')) {
      $outcome = $case.SelectSingleNode('*')
      if (-not $equals.Equals($case.get_Name(), 'testcase') -or $case.get_NamespaceURI() -or $case.SelectNodes('*').Count -gt 1 -or
          ($outcome -and ($outcome.get_NamespaceURI() -or
            (-not $equals.Equals($outcome.get_Name(), 'failure') -and -not $equals.Equals($outcome.get_Name(), 'skipped')))) -or
          -not $equals.Equals($suite.GetAttribute('name'), $case.GetAttribute('classname'))) {
        throw 'assessment.v3.invalidJUnit'
      }
      $key = $case.GetAttribute('classname') + [char]0 + $case.GetAttribute('name')
      if (-not $cases.ContainsKey($key)) { $cases[$key] = [Collections.Generic.Queue[string]]::new() }
      $cases[$key].Enqueue($(if ($outcome) { $outcome.get_Name() } else { 'pass' }))
    }
  }
  foreach ($element in @($root) + @($root.SelectNodes('testsuite'))) {
    $counts = @{
      tests = $element.SelectNodes('.//testcase').Count
      failures = $element.SelectNodes('.//testcase/failure').Count
      skipped = $element.SelectNodes('.//testcase/skipped').Count
    }
    foreach ($name in $counts.Keys) {
      if (-not $equals.Equals($element.GetAttribute($name), $counts[$name].ToString([cultureinfo]::InvariantCulture)) -or
          $element.HasAttribute('errors') -or $element.HasAttribute('disabled')) { throw 'assessment.v3.invalidJUnit' }
    }
  }

  # Maester's XML writer strips XML 1.0-invalid characters from case names.
  $invalidXmlChars = '[^\x09\x0A\x0D\x20-\uD7FF\uE000-\uFFFD\uD800-\uDFFF]|[\uD800-\uDBFF](?![\uDC00-\uDFFF])|(?<![\uD800-\uDBFF])[\uDC00-\uDFFF]'
  foreach ($row in $Result.OrderedRows) {
    if ($equals.Equals($row.Result, 'NotRun')) { continue }
    $block = [regex]::Replace($row.Block, $invalidXmlChars, '')
    $name = [regex]::Replace("$($row.Block).$($row.Name)", $invalidXmlChars, '')
    $key = $block + [char]0 + $name
    if (-not $cases.ContainsKey($key) -or -not $cases[$key].Count) { throw 'assessment.v3.junitMismatch' }
    $actual = $cases[$key].Dequeue()
    $expected = switch -CaseSensitive ($row.Result) {
      'Passed' { 'pass' }
      'Failed' { 'failure' }
      'Skipped' { 'skipped' }
    }
    # Investigate can project to any JUnit outcome depending on the native return value.
    if ($expected -and -not $equals.Equals($actual, $expected)) { throw 'assessment.v3.junitMismatch' }
  }
  if ($root.SelectNodes('testsuite/testcase').Count -ne ($Result.Counts.TotalCount - $Result.Counts.NotRunCount)) {
    throw 'assessment.v3.junitMismatch'
  }
}

function Get-Maester300AssessmentEvidence {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Output,
    [Parameter(Mandatory)][string]$RunId,
    [Parameter(Mandatory)][string]$OutputDirectory,
    [Parameter(Mandatory)][string]$JunitPath
  )
  $ErrorActionPreference = 'Stop'
  if ($Output.Count -ne 1 -or $Output[0] -is [Management.Automation.ErrorRecord]) { throw 'assessment.v3.unexpectedOutput' }
  # Check typed execution errors before considering JUnit, which may record them as skips.
  $result = ConvertFrom-Maester300Result $Output[0] $RunId
  $jsonPath = Join-Path $OutputDirectory 'assessment.json'
  $reportPath = Join-Path $OutputDirectory 'assessment.html'
  foreach ($path in $jsonPath, $reportPath, $JunitPath) {
    $file = Get-Item -LiteralPath $path
    if ($file -isnot [IO.FileInfo] -or $file.LinkType -or $file.Length -le 0) { throw 'assessment.v3.invalidReportFile' }
  }
  $json = ConvertFrom-Json -InputObject (Get-Content -LiteralPath $jsonPath -Raw) -NoEnumerate -DateKind Utc
  Assert-Maester300ResultAgreement $result (ConvertFrom-Maester300Result $json $RunId)

  $html = Get-Content -LiteralPath $reportPath -Raw
  $payload = [regex]::Matches($html, '<script type="application/octet-stream" id="maester-report-data" data-encoding="gzip\+base64">([A-Za-z0-9+/=]+)</script>')
  if ($payload.Count -ne 1 -or [regex]::Matches($html, 'id="maester-report-data"').Count -ne 1) {
    throw 'assessment.v3.invalidHtml'
  }
  $buffer = [IO.MemoryStream]::new([Convert]::FromBase64String($payload[0].Groups[1].Value))
  $gzip = [IO.Compression.GZipStream]::new($buffer, [IO.Compression.CompressionMode]::Decompress)
  $reader = [IO.StreamReader]::new($gzip)
  try { $embedded = ConvertFrom-Json -InputObject ($reader.ReadToEnd()) -NoEnumerate -DateKind Utc }
  finally { $reader.Dispose() }
  Assert-Maester300ResultAgreement $result (ConvertFrom-Maester300Result $embedded $RunId)
  Assert-Maester300JUnit $JunitPath $result

  [ordered]@{
    Outcome = 'Completed'; Counts = $result.Counts; RunId = $RunId
    ReportSha256 = (Get-FileHash -LiteralPath $reportPath).Hash.ToLowerInvariant()
    JsonSha256 = (Get-FileHash -LiteralPath $jsonPath).Hash.ToLowerInvariant()
    JunitSha256 = (Get-FileHash -LiteralPath $JunitPath).Hash.ToLowerInvariant()
  }
}

Export-ModuleMember -Function Get-Maester300AssessmentEvidence, Get-MaesterEvidenceSource, Get-MaesterAssessmentEvidence, Assert-MaesterValidationReceipt
