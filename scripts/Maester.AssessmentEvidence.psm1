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

function Get-MaesterTestResultCounts {
  param([Parameter(Mandatory)]$Result)

  $tests = @($Result.Tests)
  foreach ($test in $tests) {
    if ($null -eq $test -or $test.Result -isnot [string]) { throw 'assessment.resultInvalid' }
  }
  $counts = [ordered]@{}
  foreach ($state in 'Passed','Failed','Error','Investigate','Skipped','NotRun') {
    $name = $state + 'Count'
    $counts[$name] = Get-EvidenceCount $Result.$name
    if ($counts[$name] -ne @($tests | Where-Object Result -CEQ $state).Count) { throw 'assessment.countMismatch' }
  }
  $counts.TotalCount = Get-EvidenceCount $Result.TotalCount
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
  $counts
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
  $counts = Get-MaesterTestResultCounts -Result $result
  $tests = @($result.Tests)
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

function ConvertFrom-MaesterEvidenceReceipt {
  param([string]$Json, [switch]$RequireObject)
  if ($Json.Length -gt 16384) { throw 'oversized' }
  # JsonDocument rejects malformed input; enumerate properties to reject
  # duplicate keys rather than allowing last-key-wins coercion.
  $doc = [Text.Json.JsonDocument]::Parse($Json)
  try {
    if ($RequireObject -and $doc.RootElement.ValueKind -ne [Text.Json.JsonValueKind]::Object) {
      throw 'validation.receiptShape'
    }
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
  return ConvertFrom-Json -InputObject $Json -AsHashtable -DateKind String -ErrorAction Stop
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
    $r = ConvertFrom-MaesterEvidenceReceipt $Json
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

function Get-Maester300ReportDigest {
  param([string]$Path, [switch]$Archive, [ref]$Snapshot)
  $file = Get-Item -LiteralPath $Path -ErrorAction Stop
  if ($file -isnot [IO.FileInfo] -or $file.LinkType -or $file.Length -le 0 -or $file.Length -gt 32MB) {
    throw 'assessment.v3.reportReadbackInvalid'
  }
  $stream = $file.OpenRead()
  try {
    # The offline reader parses the exact bytes hashed here, without reopening the file.
    if ($null -ne $Snapshot) {
      if ($Archive) { throw 'assessment.v3.reportReadbackInvalid' }
      $bytes = [byte[]]::new($file.Length)
      $stream.ReadExactly($bytes, 0, $bytes.Length)
      if ($stream.ReadByte() -ne -1) { throw 'assessment.v3.reportReadbackInvalid' }
      $Snapshot.Value = $bytes
      return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
    }
    $first = $stream.ReadByte()
    $second = $stream.ReadByte()
    $stream.Position = 0
    $compressed = $Archive -and $first -eq 31 -and $second -eq 139
    $reader = if ($compressed) {
      [IO.Compression.GZipStream]::new($stream, [IO.Compression.CompressionMode]::Decompress, $true)
    } else { $stream }
    try {
      $hasher = [Security.Cryptography.IncrementalHash]::CreateHash([Security.Cryptography.HashAlgorithmName]::SHA256)
      try {
        $buffer = [byte[]]::new(64KB)
        $total = 0L
        while (($size = $reader.Read($buffer, 0, $buffer.Length)) -gt 0) {
          $total += $size
          if ($total -gt 32MB) { throw 'assessment.v3.reportReadbackInvalid' }
          $hasher.AppendData($buffer, 0, $size)
        }
        if (-not $total) { throw 'assessment.v3.reportReadbackInvalid' }
        return [Convert]::ToHexString($hasher.GetHashAndReset()).ToLowerInvariant()
      } finally { $hasher.Dispose() }
    } finally { if ($compressed) { $reader.Dispose() } }
  } finally { $stream.Dispose() }
}

function Assert-Maester300PilotRow {
  param($Rows, [string]$File)
  $equals = [StringComparer]::Ordinal
  # Require the exact candidate case, including its ID and private file.
  $pester = @($Rows | Where-Object Format -CEQ 'Pester')
  if ($pester.Count -ne 1 -or -not $equals.Equals($pester[0].Source, 'Custom') -or
      -not $equals.Equals($pester[0].Id, 'CAJ.3001') -or
      -not $equals.Equals($pester[0].Name, 'CAJ.3001: Pinned catalog and report template match Maester 3.0.0') -or
      -not $equals.Equals($pester[0].ScriptBlockFile, $file) -or $pester[0].Result -cne 'Passed' -or
      $null -ne $pester[0].ParentId -or $null -ne $pester[0].InstanceId) {
    throw 'assessment.pesterMembershipMismatch'
  }
}

function Get-Maester300OfflinePins {
  # Each digest covers one ordinal-sorted record per native catalog entry.
  # The locked qualification regenerates all eight from the pinned catalog.
  @{
    Template = '7ADAC152B617DEDE727DD268D45A887F13AAA21E410911FEBE2F09C109B05F22'
    'Graph' = '42C928171A63921D5324082D9EC0F73ACC581441F5188A3C8C38D8D1BE08D704'
    'Graph+Azure' = 'EA738B90907962EC247DE21DB60DC25C7BF8E97C89DEE2367C74DB8EB578C4FE'
    'Graph+ExchangeOnline+SecurityCompliance' = '69EC663E0EBA4ED6641744FBD605EACA4FBDB735D90E11369394E571D685A270'
    'Graph+Azure+ExchangeOnline+SecurityCompliance' = 'B2DBF174B51D58343790DED7940A66642985AC2670F70CE95AFCB39A934821EF'
    'Graph+Teams' = '8547EB29B243D2EA851B8ECD5050A768D05CCA68CAE6CF259F9E82B193D8715B'
    'Graph+Azure+Teams' = 'A5B2C008D9974EF5043965A169FAF6BD278DB8F3F3F1D88DAB490057C39A9245'
    'Graph+ExchangeOnline+SecurityCompliance+Teams' = '1C44EBA43D8BA21284765CC453D39A5EB58A9B8FFF58876D587DF309BD8A3B23'
    'Graph+Azure+ExchangeOnline+SecurityCompliance+Teams' = 'F7D28107195CDFA79005C26EC4BA68BB210D19B18331EFE0B2229EA0DD1039EB'
  }
}

# The locked exporter replaces exactly one data element and adds a final LF.
# Restore that element and verify the entire template, including its renderer.
function Read-Maester300OfflineReport {
  param([byte[]]$Bytes, [string]$TemplateHash)
  $utf8 = [Text.UTF8Encoding]::new($false, $true)
  $html = $utf8.GetString($Bytes)
  $open = '<script type="application/octet-stream" id="maester-report-data" data-encoding="gzip+base64">'
  $placeholder = '<script id="maester-report-data" type="application/json">const testResults={EndOfJson:"EndOfJson"}</script>'
  $start = $html.IndexOf($open, [StringComparison]::Ordinal)
  if ($start -lt 0 -or -not $html.EndsWith("`n", [StringComparison]::Ordinal)) { throw 'template' }
  $offset = $start + $open.Length
  $close = '</script>'
  $end = $html.IndexOf($close, $offset, [StringComparison]::Ordinal)
  if ($end -le $offset) { throw 'payload' }
  $template = $html.Remove($html.Length - 1).Remove($start, $end + $close.Length - $start).Insert($start, $placeholder)
  if ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($utf8.GetBytes($template))) -cne $TemplateHash) {
    throw 'template'
  }

  $encoded = $html.Substring($offset, $end - $offset)
  $data = [Convert]::FromBase64String($encoded)
  if ($data.Length -lt 18 -or -not [StringComparer]::Ordinal.Equals($encoded, [Convert]::ToBase64String($data))) {
    throw 'payload'
  }
  $inputStream = [IO.MemoryStream]::new($data, $false)
  $decoded = [IO.MemoryStream]::new()
  try {
    $gzip = [IO.Compression.GZipStream]::new($inputStream, [IO.Compression.CompressionMode]::Decompress)
    try {
      $buffer = [byte[]]::new(64KB)
      while (($n = $gzip.Read($buffer, 0, $buffer.Length)) -gt 0) {
        if ($decoded.Length + $n -gt 32MB) { throw 'oversized' }
        $decoded.Write($buffer, 0, $n)
      }
    } finally { $gzip.Dispose() }
    if ($decoded.Length -ne [BitConverter]::ToUInt32($data, $data.Length - 4)) { throw 'payload' }
    $json = $utf8.GetString($decoded.GetBuffer(), 0, $decoded.Length)
  } finally { $inputStream.Dispose(); $decoded.Dispose() }

  # Reject duplicate names and root arrays before PowerShell can collapse them.
  $options = [Text.Json.JsonDocumentOptions]@{ AllowDuplicateProperties = $false }
  $doc = [Text.Json.JsonDocument]::Parse($json, $options)
  try {
    if ($doc.RootElement.ValueKind -ne [Text.Json.JsonValueKind]::Object) { throw 'payload' }
  } finally { $doc.Dispose() }
  ConvertFrom-Json -InputObject $json -DateKind Utc -ErrorAction Stop
}

# AD is an automatic filter only in a disconnected session. Neither shape
# authorizes another native omission. The 914 decisions are checked separately.
function Assert-Maester300DefaultTags {
  param($Tags, $Connected)
  $expected = @('Preview','LongRunning')
  if (-not $Connected) { $expected += 'AD' }
  if ($Connected -isnot [bool] -or $Tags -isnot [array] -or $Tags.Rank -ne 1 -or
      $Tags.Length -ne $expected.Length) { throw 'assessment.v3.defaultTags' }
  for ($i = 0; $i -lt $expected.Length; $i++) {
    if (-not [object]::Equals($Tags[$i], $expected[$i])) { throw 'assessment.v3.defaultTags' }
  }
}

function Assert-Maester300Selection {
  param($Report, $Connected, [string[]]$Workloads)
  $services = $Report.TenantContext.Services
  $filter = $Report.PesterConfig.Filter
  $config = $Report.MaesterConfig.Selection
  $selection = $Report.Selection
  foreach ($record in $Report.TenantContext,$services,$filter,$config) {
    if ($null -eq $record -or $record.GetType() -ne [System.Management.Automation.PSCustomObject]) { throw 'assessment.v3.selection' }
  }
  if (-not [object]::Equals($services.ActiveDirectory, $Connected) -or
      -not [object]::Equals($selection.BuiltIn, 'All') -or -not [object]::Equals($config.BuiltIn, 'All') -or
      -not [object]::Equals($config.DefaultAction, 'Run') -or
      -not [object]::Equals($config.IncludePreview, $false) -or
      -not [object]::Equals($config.IncludeLongRunning, $false)) { throw 'assessment.v3.selection' }
  foreach ($service in @('Graph') + $Workloads) {
    if (-not [object]::Equals($services.$service, $true)) { throw 'assessment.v3.selection' }
  }
  Assert-Maester300DefaultTags $selection.ExcludeTag $Connected
  Assert-Maester300DefaultTags $filter.ExcludeTag $Connected
  foreach ($field in 'IncludeTag','UnknownIds','Superseded') {
    if ($selection.$field -isnot [array] -or $selection.$field.Length) { throw 'assessment.v3.selection' }
  }
  foreach ($field in 'Tag','Line','ExcludeLine','FullName') {
    if ($filter.$field -isnot [array] -or $filter.$field.Length) { throw 'assessment.v3.selection' }
  }
  # The CAJ caller passes ID exclusions on the command line. The underlying
  # config has no selectors. Never interpret an embedded override as a default.
  foreach ($field in 'Tag','ExcludeTag','TestId','ExcludeTestId','Product','ExcludeProduct','Feature','Area','Severity','Suite','Pack') {
    if ($config.$field -isnot [array] -or $config.$field.Length) { throw 'assessment.v3.selection' }
  }
}

function Assert-Maester300ReportSummary {
  param([byte[]]$Bytes, $Assessment, [string[]]$Workloads, $Runtime, $Started, $Completed, [bool]$ExpectedActiveDirectoryConnected = $false)
  $pins = Get-Maester300OfflinePins
  $report = Read-Maester300OfflineReport $Bytes $pins.Template
  $counts = Get-Maester300ResultCounts -Result $report -RunId $Assessment.RunId
  foreach ($key in $counts.Keys) {
    if ($counts[$key] -ne $Assessment.Counts[$key]) { throw 'counts' }
  }
  $equals = [StringComparer]::Ordinal
  if ($counts.InvestigateCount -or $counts.ErrorCount -or
      ($report.Result -ceq 'Failed') -ne ($counts.FailedCount -gt 0) -or
      [datetimeoffset]$report.ExecutedAt -lt $Started -or [datetimeoffset]$report.ExecutedAt -gt $Completed -or
      -not $equals.Equals($report.PowerShellInfo.Version, $Runtime.PowerShell) -or
      -not $equals.Equals($report.PowerShellInfo.Edition, $Runtime.Edition) -or
      $report.PSObject.Properties['Tenants'] -or $report.PSObject.Properties['Attachments']) { throw 'report' }

  $folder = $report.OutputFiles.OutputFolder
  if ($folder -isnot [string] -or -not $folder.StartsWith('/') -or
      -not $equals.Equals($report.OutputFiles.OutputFolderFileName, 'assessment') -or
      -not $equals.Equals($report.OutputFiles.OutputHtmlFile, "$folder/assessment.html") -or
      -not $equals.Equals($report.OutputFiles.OutputJsonFile, "$folder/assessment.json")) { throw 'report' }
  if (-not $equals.Equals($report.SystemInfo.OSPlatform, $Runtime.OS) -or
      -not $equals.Equals($report.MaesterConfig.ModuleVersion, $Runtime.Modules.Maester) -or
      -not $equals.Equals($report.MaesterConfig.Metadata.RunId, $Assessment.RunId) -or
      $report.LoadedModules -isnot [array]) { throw 'runtime' }
  foreach ($name in $Runtime.Modules.Keys) {
    $loaded = @($report.LoadedModules | Where-Object Name -EQ $name)
    if ($loaded.Count -ne 1 -or -not $equals.Equals($loaded[0].Version, $Runtime.Modules[$name])) { throw 'modules' }
  }
  Assert-Maester300Selection $report $ExpectedActiveDirectoryConnected $Workloads
  $pilot = "$folder/profile/Custom/Pilot.Tests.ps1"
  $paths = $report.PesterConfig.Run.Path
  $witness = $report.PesterConfig.TestResult
  if ($paths -isnot [array] -or $paths.Length -ne 1 -or -not $equals.Equals($paths[0], $pilot) -or
      $witness.Enabled -isnot [bool] -or -not $witness.Enabled -or
      -not $equals.Equals($witness.OutputFormat, 'NUnit3') -or
      -not $equals.Equals($witness.OutputPath, "$folder/pester-engine.nunit3.xml")) { throw 'pester' }
  Assert-Maester300PilotRow -Rows $report.Tests -File $pilot
  Assert-Maester300ReportInventory -Rows $report.Tests -Workloads $Workloads -Coverage $Assessment.Coverage -Pins $pins
}

function Assert-Maester300ReportInventory {
  param($Rows, [string[]]$Workloads, $Coverage, $Pins)
  $equals = [StringComparer]::Ordinal

  # Collapse expanded siblings to one catalog identity. A report can show
  # consistent siblings or an empty marker, but cannot attest to discovery.
  $inventory = [Collections.Generic.Dictionary[string,string]]::new($equals)
  $expanded = [Collections.Generic.HashSet[string]]::new($equals)
  $executed = @{}
  foreach ($name in $Workloads) { $executed[$name] = 0 }
  foreach ($row in $Rows) {
    if ($row.Format -ceq 'Pester') { continue }
    if ($row.Source -isnot [string] -or $row.ScriptBlockFile -isnot [string] -or
        $row.Lifecycle -isnot [string] -or $row.Service -isnot [array] -or $row.Diagnostics -isnot [array]) { throw 'native' }
    foreach ($service in $row.Service) { if ($service -isnot [string]) { throw 'service' } }
    foreach ($diagnostic in $row.Diagnostics) {
      if ($diagnostic -isnot [string] -or $diagnostic.StartsWith('ERROR: ', [StringComparison]::Ordinal)) { throw 'diagnostic' }
    }
    $family = $null -ne $row.ParentId
    $child = $null -ne $row.InstanceId
    $id = if ($family) { $row.ParentId } else { $row.Id }
    if ($family -and $row.ParentId -isnot [string]) { throw 'parent' }
    if ($child) {
      if (-not $family -or -not $equals.Equals($row.Id, $row.InstanceId) -or
          -not $row.Id.StartsWith("$id.", [StringComparison]::Ordinal) -or $row.Id.Length -le $id.Length + 1) { throw 'child' }
    } elseif (-not $equals.Equals($id, $row.Id)) { throw 'parent' }

    $decision = 'Run'
    if ($row.Result -ceq 'NotRun') {
      if ($child -or $row.ReasonCode -cnotin 'ExcludedById','Preview','LongRunning') { throw 'omission' }
      $decision = $row.ReasonCode
    } elseif ($row.Result -ceq 'Skipped') {
      if (-not $family -or $child -or -not $equals.Equals($row.ReasonCode, 'NoInstances')) { throw 'empty' }
    } else {
      if ($family -ne $child -or $null -ne $row.ReasonCode) { throw 'execution' }
      if ($id -cin 'MT.1068','MT.1069' -and $row.Result -cne $Coverage.Core[$id]) { throw 'core' }
      if (-not $family) {
        foreach ($name in $Workloads) { if ($name -cin $row.Service) { $executed[$name]++ } }
      }
    }
    $record = ConvertTo-Json -Compress -InputObject @($id,$row.Source,$row.ScriptBlockFile,$row.Lifecycle,$family,$decision,$row.Service)
    if (-not $inventory.TryAdd($id, $record)) {
      if (-not $child -or -not $expanded.Contains($id) -or -not $equals.Equals($inventory[$id], $record)) { throw 'siblings' }
    }
    if ($child) { [void]$expanded.Add($id) }
  }
  foreach ($name in $Workloads) {
    if ($executed[$name] -ne $Coverage.Workloads[$name]) { throw 'workload' }
  }
  $services = @('Graph') + @($Workloads | Sort-Object -CaseSensitive)
  $expected = $Pins[$services -join '+']
  $records = [string[]]@($inventory.Values)
  [Array]::Sort($records, $equals)
  $bytesToHash = [Text.Encoding]::UTF8.GetBytes($records -join "`n")
  if ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytesToHash)) -cne $expected) { throw 'inventory' }
}


function Assert-Maester300OfflineReceipt {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string]$Json,
    [Parameter(Mandatory)][string]$ReceiptUri,
    [Parameter(Mandatory)][ValidatePattern('\A[a-z0-9][a-z0-9-]{0,127}\z')][string]$ExecutionName,
    [Parameter(Mandatory)][guid]$RunId,
    [Parameter(Mandatory)][datetimeoffset]$NotBefore,
    [datetimeoffset]$Now = [datetimeoffset]::UtcNow,
    [Parameter(Mandatory)][Collections.IDictionary]$ExpectedSource,
    [Parameter(Mandatory)][Collections.IDictionary]$ExpectedModules,
    [Parameter(Mandatory)][ValidatePattern('\A[a-z0-9]{3,24}\z')][string]$StorageAccount,
    [ValidatePattern('\A[a-z0-9][a-z0-9-]{0,58}[a-z0-9]\z')][string]$WebApp,
    [ValidateSet('Azure','ExchangeOnline','SecurityCompliance','Teams',IgnoreCase=$false)][string[]]$ExpectedWorkloads = @(),
    [switch]$ExpectedActiveDirectoryConnected,
    [Parameter(Mandatory)][Collections.IDictionary]$FilesByUri
  )
  $ErrorActionPreference = 'Stop'
  try {
    $r = ConvertFrom-MaesterEvidenceReceipt $Json -RequireObject
    Assert-EvidenceObject $r @('SchemaVersion','Kind','ExecutionName','StartedAt','CompletedAt','Source','Runtime','Assessment','Publication')
    Assert-EvidenceStrings $r @('Kind','ExecutionName','StartedAt','CompletedAt')
    if ((Get-EvidenceCount $r.SchemaVersion) -ne 1 -or $r.Kind -cne 'MaesterContainer300Assessment' -or
        $r.ExecutionName -cne $ExecutionName -or $RunId -eq [guid]::Empty) { throw 'identity' }
    $started = [datetimeoffset]::ParseExact($r.StartedAt, 'o', [Globalization.CultureInfo]::InvariantCulture)
    $completed = [datetimeoffset]::ParseExact($r.CompletedAt, 'o', [Globalization.CultureInfo]::InvariantCulture)
    if ($started -lt $NotBefore -or $completed -lt $started -or $completed -gt $Now) { throw 'time' }

    Assert-EvidenceObject $r.Source @('RunnerSha256','GateSha256','PackageLockSha256')
    Assert-EvidenceStrings $r.Source @($r.Source.Keys)
    foreach ($name in $r.Source.Keys) {
      if ($r.Source[$name] -cnotmatch '\A[a-f0-9]{64}\z' -or $r.Source[$name] -cne $ExpectedSource[$name]) { throw 'source' }
    }
    Assert-EvidenceObject $r.Runtime @('PowerShell','DotNet','Edition','OS','Architecture','Modules')
    Assert-EvidenceStrings $r.Runtime @('PowerShell','DotNet','Edition','OS','Architecture')
    $moduleNames = @('Az.Accounts','Microsoft.Graph.Authentication','Pester','Maester','DnsClient-PS')
    if ('ExchangeOnline' -cin $ExpectedWorkloads -or 'SecurityCompliance' -cin $ExpectedWorkloads) { $moduleNames += 'ExchangeOnlineManagement' }
    if ('Teams' -cin $ExpectedWorkloads) { $moduleNames += 'MicrosoftTeams' }
    Assert-EvidenceObject $ExpectedModules $moduleNames
    Assert-EvidenceStrings $ExpectedModules $moduleNames
    Assert-EvidenceObject $r.Runtime.Modules @($ExpectedModules.Keys)
    Assert-EvidenceStrings $r.Runtime.Modules @($ExpectedModules.Keys)
    if ($r.Runtime.PowerShell -cne '7.6.6' -or ([version]$r.Runtime.DotNet).Major -ne 10 -or
        $r.Runtime.Edition -cne 'Core' -or $r.Runtime.OS -cne 'Linux' -or $r.Runtime.Architecture -cne 'X64' -or
        $r.Runtime.Modules['Maester'] -cne '3.0.0' -or $r.Runtime.Modules['Pester'] -cne '6.2.0') { throw 'runtime' }
    foreach ($name in $ExpectedModules.Keys) {
      if ($r.Runtime.Modules[$name] -cne $ExpectedModules[$name]) { throw 'modules' }
    }

    $a = $r.Assessment
    $hashFields = @('ReportSha256','JsonSha256','JunitSha256','PesterEngineSha256')
    Assert-EvidenceObject $a (@('Outcome','Counts','RunId','Coverage','ReportReadback') + $hashFields)
    Assert-EvidenceStrings $a (@('Outcome','RunId') + $hashFields)
    if ($a.Outcome -cne 'Completed' -or $a.RunId -cne $RunId.ToString('D')) { throw 'run' }
    foreach ($name in $hashFields) {
      if ($a[$name] -cnotmatch '\A[a-f0-9]{64}\z') { throw 'hash' }
    }
    $states = @('PassedCount','FailedCount','ErrorCount','InvestigateCount','SkippedCount','NotRunCount')
    Assert-EvidenceObject $a.Counts ($states + 'TotalCount')
    foreach ($name in $a.Counts.Keys) {
      if ($a.Counts[$name] -isnot [long] -and $a.Counts[$name] -isnot [int]) { throw 'counts' }
      $null = Get-EvidenceCount $a.Counts[$name]
    }
    Assert-EvidenceObject $a.Coverage @('Core','Workloads')
    Assert-EvidenceObject $a.Coverage.Core @('MT.1068','MT.1069')
    Assert-EvidenceStrings $a.Coverage.Core @('MT.1068','MT.1069')
    foreach ($id in $a.Coverage.Core.Keys) {
      if ($a.Coverage.Core[$id] -cnotin @('Passed','Failed')) { throw 'core' }
    }
    Assert-EvidenceObject $a.Coverage.Workloads $ExpectedWorkloads
    foreach ($name in $ExpectedWorkloads) {
      $count = $a.Coverage.Workloads[$name]
      if (($count -isnot [long] -and $count -isnot [int]) -or (Get-EvidenceCount $count) -lt 1) { throw 'workloads' }
    }

    $blobBase = "https://$StorageAccount.blob.core.windows.net"
    $archive = "maester-report-$ExecutionName-$RunId.html.gz"
    $archiveUri = "$blobBase/archive/$archive"
    $latestUri = "$blobBase/latest/latest.html"
    $destinations = @($archiveUri, $latestUri)
    if ($WebApp) { $destinations += "https://$WebApp.scm.azurewebsites.net/api/vfs/site/wwwroot/index.html" }
    Assert-EvidenceObject $r.Publication @('Archive','Latest','WebApp','Mail')
    Assert-EvidenceStrings $r.Publication @('Archive','Latest','WebApp','Mail')
    if ($r.Publication.Archive -cne 'Published' -or $r.Publication.Latest -cne 'Published' -or $r.Publication.Mail -cne 'Disabled' -or
        $r.Publication.WebApp -cne $(if ($WebApp) { 'Published' } else { 'Disabled' })) { throw 'publication' }
    Assert-EvidenceObject $a.ReportReadback @('StorageAccount','ArchiveBlob','LatestBlob','WebApp')
    Assert-EvidenceStrings $a.ReportReadback @('StorageAccount','ArchiveBlob','LatestBlob')
    if ($ReceiptUri -cne "$blobBase/archive/validation-receipts/$ExecutionName.json" -or
        $a.ReportReadback.StorageAccount -cne $StorageAccount -or $a.ReportReadback.ArchiveBlob -cne $archive -or
        $a.ReportReadback.LatestBlob -cne 'latest.html' -or
        $(if ($WebApp) { $a.ReportReadback.WebApp -isnot [string] -or $a.ReportReadback.WebApp -cne $WebApp } else { $null -ne $a.ReportReadback.WebApp })) {
      throw 'destination'
    }
    Assert-EvidenceObject $FilesByUri $destinations
    Assert-EvidenceStrings $FilesByUri $destinations
    $latestBytes = $null
    foreach ($uri in $destinations) {
      $options = if ($uri -ceq $latestUri) { @{ Snapshot = [ref]$latestBytes } } else { @{ Archive = $uri -ceq $archiveUri } }
      $digest = Get-Maester300ReportDigest -Path $FilesByUri[$uri] @options
      if ($digest -cne $a.ReportSha256) { throw 'report' }
    }
    Assert-Maester300ReportSummary -Bytes $latestBytes -Assessment $a -Workloads $ExpectedWorkloads `
      -Runtime $r.Runtime -Started $started -Completed $completed -ExpectedActiveDirectoryConnected $ExpectedActiveDirectoryConnected.IsPresent
    return $r
  } catch { throw 'validation.candidateReceiptInvalidOrMismatched' }
}

function Get-Maester300ResultCounts {
  param($Result, [string]$RunId, [string[]]$ExpectedTenantIds)

  $equals = [StringComparer]::Ordinal
  $objectType = [System.Management.Automation.PSCustomObject]
  if ($null -eq $Result -or $Result.GetType() -ne $objectType -or
      $null -eq $Result.Selection -or $Result.Selection.GetType() -ne $objectType -or
      $null -eq $Result.RunMetadata -or $Result.RunMetadata.GetType() -ne $objectType -or
      $Result.Tests -isnot [array] -or $Result.Tests.Rank -ne 1) {
    throw 'assessment.v3.invalidShape'
  }
  foreach ($field in 'SchemaVersion','CatalogVersion','EndOfJson','Result','TenantId') {
    if ($Result.$field -isnot [string]) { throw 'assessment.v3.invalidMetadata' }
  }
  if (-not $equals.Equals($Result.SchemaVersion, '2.1') -or -not $equals.Equals($Result.CatalogVersion, '3.0.0') -or
      -not $equals.Equals($Result.EndOfJson, 'EndOfJson') -or
      (-not $equals.Equals($Result.Result, 'Passed') -and -not $equals.Equals($Result.Result, 'Failed')) -or
      $Result.Selection.DryRun -isnot [bool] -or
      $Result.Selection.DryRun -or $Result.ExecutedAt -isnot [datetime] -or
      $Result.RunMetadata.RunId -isnot [string] -or -not $equals.Equals($Result.RunMetadata.RunId, $RunId)) {
    throw 'assessment.v3.invalidMetadata'
  }

  $tenantGuid = [guid]::Empty
  $hasTenant = $Result.TenantId.Length -eq 36 -and
    [guid]::TryParseExact($Result.TenantId, 'D', [ref]$tenantGuid) -and $tenantGuid -ne [guid]::Empty
  if (-not $hasTenant -and -not $equals.Equals($Result.TenantId, 'TenantId (not connected to Graph)')) {
    throw 'assessment.v3.invalidTenant'
  }
  $contextTenantIds = foreach ($name in 'MgContext','TenantContext') {
    $context = $Result.PSObject.Properties[$name]
    if ($context -and $null -ne $context.Value) {
      $idProperty = $context.Value.PSObject.Properties['TenantId']
      if ($context.Value.GetType() -ne $objectType -or -not $idProperty) { throw 'assessment.v3.invalidTenant' }
      ,$idProperty.Value
    }
  }
  foreach ($id in @($ExpectedTenantIds) + @($contextTenantIds)) {
    if ($null -eq $id -or $equals.Equals($id, '')) { continue }
    $expectedGuid = [guid]::Empty
    if (-not $hasTenant -or $id -isnot [string] -or $id.Length -ne 36 -or
        -not [guid]::TryParseExact($id, 'D', [ref]$expectedGuid) -or $expectedGuid -ne $tenantGuid) {
      throw 'assessment.v3.tenantMismatch'
    }
  }

  $counts = [ordered]@{ PassedCount = 0; FailedCount = 0; InvestigateCount = 0; SkippedCount = 0; NotRunCount = 0; ErrorCount = 0; TotalCount = $Result.Tests.Length }
  $states = [Collections.Generic.HashSet[string]]::new([string[]]@('Passed','Failed','Investigate','Skipped','NotRun','Error'), $equals)
  $ids = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
  foreach ($row in $Result.Tests) {
    if ($null -eq $row -or $row.GetType() -ne $objectType) { throw 'assessment.v3.invalidShape' }
    foreach ($field in 'Id','Format','Result','Block','Name') {
      if ($row.$field -isnot [string] -or [string]::IsNullOrWhiteSpace($row.$field)) { throw 'assessment.v3.invalidRow' }
    }
    if ((-not $equals.Equals($row.Format, 'Native') -and -not $equals.Equals($row.Format, 'Pester')) -or
        -not $states.Contains($row.Result) -or -not $ids.Add($row.Id)) {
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

  $counts
}

function Assert-Maester300RowHealth {
  param([Parameter(Mandatory)]$Row)
  if (-not $Row.PSObject.Properties['ErrorRecord']) { throw 'assessment.v3.errorRecordsMissing' }
  $records = @($Row.ErrorRecord | Where-Object { $null -ne $_ })
  if ($Row.Format -ceq 'Native') {
    if ($records.Count -ne 0 -or ($Row.Result -cin @('Passed','Failed') -and $null -ne $Row.ReasonCode)) {
      throw 'assessment.v3.unclassifiedFailure'
    }
    if ($Row.Diagnostics -isnot [array]) { throw 'assessment.v3.invalidNativeDiagnostics' }
    foreach ($diagnostic in $Row.Diagnostics) {
      # The locked native result writer distinguishes the engine's error stream
      # with a fixed channel prefix in the structured Diagnostics field.
      if ($diagnostic -isnot [string] -or $diagnostic.StartsWith('ERROR: ', [StringComparison]::Ordinal)) {
        throw 'assessment.v3.invalidNativeDiagnostics'
      }
    }
    return
  }
  # Pester's assertion marker identifies policy findings. Inspect every record:
  # some Maester releases classify an operational error after an assertion as Failed.
  $allowed = switch ($Row.Result) {
    'Failed' { @('PesterAssertionFailed') }
    'Skipped' { @('PesterTestSkipped','PesterTestInconclusive') }
    'Investigate' { @('PesterAssertionFailed','PesterTestSkipped','PesterTestInconclusive') }
    default { @() }
  }
  if ($Row.Result -ceq 'Failed' -and $records.Count -eq 0) { throw 'assessment.v3.unclassifiedFailure' }
  foreach ($record in $records) {
    if ($record.FullyQualifiedErrorId -isnot [string] -or $record.FullyQualifiedErrorId -cnotin $allowed) {
      throw 'assessment.v3.unclassifiedFailure'
    }
  }
}

function Assert-Maester300Artifact {
  param([string]$Path, [string]$ExpectedHash, [string]$Failure)

  $file = Get-Item -LiteralPath $Path
  if ($file -isnot [IO.FileInfo] -or $file.LinkType -or $file.Length -le 0) { throw 'assessment.v3.invalidReportFile' }
  $hash = (Get-FileHash -LiteralPath $Path).Hash
  if (-not [StringComparer]::OrdinalIgnoreCase.Equals($hash, $ExpectedHash)) { throw $Failure }
  $hash.ToLowerInvariant()
}

function Get-MaesterXmlCounts {
  param([Parameter(Mandatory)][Xml.XmlElement]$Root, [string[]]$Attributes)
  $counts = [ordered]@{}
  foreach ($name in $Attributes) {
    $number = 0
    if (-not $Root.HasAttribute($name) -or $Root.GetAttribute($name) -cnotmatch '^(0|[1-9][0-9]*)\z' -or
        -not [int]::TryParse($Root.GetAttribute($name), [ref]$number)) { throw 'assessment.engineEvidenceInvalid' }
    $counts[$name] = $number
  }
  return $counts
}

function Get-MaesterPesterEngineEvidenceHash {
  param(
    [Parameter(Mandatory)][string]$Path,
    [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Rows,
    [Parameter(Mandatory)][datetimeoffset]$InvocationStartedAt,
    [Parameter(Mandatory)][string]$ReportedResult
  )
  $file = Get-Item -LiteralPath $Path -ErrorAction SilentlyContinue
  if ($file -isnot [IO.FileInfo] -or $file.LinkType -or $file.Length -le 0 -or $file.Length -gt 16777216) {
    throw 'assessment.v3.invalidEngineWitness'
  }
  try {
    $bytes = [IO.File]::ReadAllBytes($Path)
    if ($bytes.Length -gt 16777216) { throw 'assessment.v3.oversizedEngineWitness' }
    $inputStream = [IO.MemoryStream]::new($bytes, $false)
    try {
      $settings = [Xml.XmlReaderSettings]::new()
      $settings.DtdProcessing = [Xml.DtdProcessing]::Prohibit
      $settings.XmlResolver = $null
      $settings.MaxCharactersInDocument = 16777216
      $reader = [Xml.XmlReader]::Create($inputStream, $settings)
      try {
        $document = [Xml.XmlDocument]::new()
        $document.XmlResolver = $null
        $document.Load($reader)
        $root = $document.DocumentElement
      } finally { $reader.Dispose() }
    } finally { $inputStream.Dispose() }
    if ($null -eq $root -or $root.get_Name() -cne 'test-run') { throw 'assessment.v3.invalidEngineRoot' }

    $times = [ordered]@{}
    foreach ($name in 'start-time','end-time') {
      $value = $root.GetAttribute($name)
      if ($value -cnotmatch '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{7}Z\z') { throw 'assessment.v3.invalidEngineTime' }
      $times[$name] = [datetimeoffset]::ParseExact($value, 'o', [Globalization.CultureInfo]::InvariantCulture)
    }
  } catch { throw 'assessment.v3.invalidEngineWitness' }
  if ($times['start-time'] -lt $InvocationStartedAt -or $times['end-time'] -lt $times['start-time'] -or
      $times['end-time'] -gt [datetimeoffset]::UtcNow) {
    throw 'assessment.v3.engineWitnessOutsideInvocation'
  }

  # Pester 6.2 records failed discovery on a container and setup/teardown
  # errors on a suite. A regular assertion fails a test case instead.
  if ($root.SelectSingleNode('.//test-suite/failure | .//error')) { throw 'assessment.pesterEngineFailure' }
  $counts = Get-MaesterXmlCounts -Root $root -Attributes 'total','passed','failed','skipped','inconclusive'
  # The locked XML omits NotRun tests. Match each visible case by its
  # assembly file and the expanded test name Maester uses for its result.
  $pending = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
  foreach ($row in $Rows) {
    if ($row.Format -cne 'Pester' -or $row.Result -ceq 'NotRun') { continue }
    if ($row.ScriptBlockFile -isnot [string] -or -not [IO.Path]::IsPathFullyQualified($row.ScriptBlockFile)) {
      throw 'assessment.pesterEngineMembershipMismatch'
    }
    $key = $row.ScriptBlockFile + [char]0 + $row.Name
    $assertions = @($row.ErrorRecord | Where-Object { $null -ne $_ })
    $expectedResult = $row.Result
    if ($row.Result -ceq 'Investigate') {
      $expectedResult = if ($assertions.Count) {
        switch -CaseSensitive ($assertions[0].FullyQualifiedErrorId) {
          'PesterAssertionFailed' { 'Failed' }
          'PesterTestSkipped' { 'Skipped' }
          'PesterTestInconclusive' { 'Inconclusive' }
          default { throw 'assessment.pesterEngineMembershipMismatch' }
        }
      } else { 'Passed' }
    }
    if ($expectedResult -ceq 'Failed' -and ($assertions.Count -eq 0 -or
        @($assertions | Where-Object { $_.FullyQualifiedErrorId -cne 'PesterAssertionFailed' }).Count)) {
      throw 'assessment.pesterEngineMembershipMismatch'
    }
    if (-not $pending.TryAdd($key, $expectedResult)) { throw 'assessment.pesterEngineMembershipMismatch' }
  }
  $actual = [ordered]@{ passed = 0; failed = 0; skipped = 0; inconclusive = 0; total = 0 }
  foreach ($case in $root.SelectNodes('.//test-case')) {
    $assembly = $case.SelectSingleNode("ancestor::test-suite[@type='Assembly'][1]")
    $parentSuite = $case.SelectSingleNode('parent::test-suite')
    if ($null -eq $assembly -or $null -eq $parentSuite) { throw 'assessment.pesterEngineMembershipMismatch' }
    $prefix = $parentSuite.GetAttribute('fullname') + '.'
    $fullName = $case.GetAttribute('fullname')
    if (-not $fullName.StartsWith($prefix, [StringComparison]::Ordinal) -or $case.GetAttribute('site') -eq 'Parent') {
      throw 'assessment.pesterEngineMembershipMismatch'
    }
    $name = $fullName.Substring($prefix.Length)
    $helpIndex = $name.IndexOf('See https', [StringComparison]::Ordinal)
    if ($helpIndex -gt 0) { $name = $name.Substring(0, $helpIndex).Trim() }
    $key = $assembly.GetAttribute('fullname') + [char]0 + $name
    $expectedResult = ''
    $result = $case.GetAttribute('result')
    if (-not $pending.Remove($key, [ref]$expectedResult) -or
        ($result -cne $expectedResult -and -not ($expectedResult -ceq 'Skipped' -and $result -ceq 'Inconclusive'))) {
      throw 'assessment.pesterEngineMembershipMismatch'
    }
    $actual[$result.ToLowerInvariant()]++
    $actual.total++
  }
  if ($pending.Count) { throw 'assessment.pesterEngineMembershipMismatch' }
  foreach ($name in $actual.Keys) {
    if ($actual[$name] -ne $counts[$name]) { throw 'assessment.pesterEngineCountMismatch' }
  }
  if (($actual.passed + $actual.failed) -eq 0) { throw 'assessment.pesterEngineNoExecutedCases' }
  if ($ReportedResult -ceq 'Passed' -and $actual.failed -gt 0) { throw 'assessment.v3.resultContradiction' }
  [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
}

# The 3.0 manual profile includes Graph and only explicitly enabled CAJ services.
# Exclude every control that depends on even one other service. Positive TestId
# selection would override Maester's Preview and LongRunning defaults.
function Get-Maester300Profile {
  param([string[]]$EnabledWorkloads)
  $modules = @(Get-Module Maester)
  if ($modules.Count -ne 1 -or $modules[0].Version -ne [version]'3.0.0') { throw 'assessment.v3.invalidModule' }
  $catalogPath = Join-Path $modules[0].ModuleBase 'Maester.TestCatalog.json'
  $catalogBytes = [IO.File]::ReadAllBytes($catalogPath)
  if ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($catalogBytes)) -cne
      'DC4546EECD832CA249893D7FF64211AA89FFCF7DB6FEF7194CB0300964AAED0A') {
    throw 'assessment.coverageCatalogMismatch'
  }
  $catalog = [Text.Encoding]::UTF8.GetString($catalogBytes).TrimStart([char]0xFEFF) | ConvertFrom-Json -ErrorAction Stop
  $services = @('Graph') + $EnabledWorkloads
  $excluded = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
  foreach ($entry in $catalog.Tests) {
    if ($entry.Format -cne 'Native') { throw 'assessment.coverageCatalogMismatch' }
    if ($entry.Id -ceq 'MT.1060' -or -not $entry.Service.Count -or
        @($entry.Service | Where-Object { $_ -cnotin $services }).Count) {
      [void]$excluded.Add($entry.Id)
    }
  }
  [pscustomobject]@{ Tests = $catalog.Tests; Excluded = $excluded }
}

function Assert-Maester300PilotFile {
  param([string]$Path)
  $file = Get-Item -LiteralPath $Path -ErrorAction Stop
  if ($file -isnot [IO.FileInfo] -or $file.LinkType -or
      (Get-FileHash -LiteralPath $Path -Algorithm SHA256 -ErrorAction Stop).Hash -cne
        '616EF93E4F5BE810E4734623CAA51EFD1C660AD387F8EF316CE951F6D514D9EF') {
    throw 'assessment.pesterMembershipMismatch'
  }
}

# Adapted from azd-maester-azuredevops eabe204993a57b65f1fd0c222ca6853764681a5a.
# Observe the pinned engine in child scope. Do not rerun discovery or retain
# tenant payloads. Duplicate native decisions and duplicate expansions fail.
function Invoke-Maester300WithPlan {
  [CmdletBinding()]
  param([hashtable]$Parameters, [ref]$NativePlan)
  $NativePlan.Value = $null
  Assert-Maester300PilotFile (Join-Path $Parameters.Path 'Custom/Pilot.Tests.ps1')
  $capture = @{
    RequestedIds = $Parameters.ExcludeTestId.Clone()
    RunId = $Parameters.Config.Metadata.RunId
    Controls = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    Families = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
  }
  $module = Get-Module Maester
  $output = @(& $module {
    param($capture, $options)
    $resolvePlan = (Get-Command Resolve-MtNativePlan -CommandType Function).ScriptBlock
    function Resolve-MtNativePlan {
      param($Test,$Selection,$RunConfig,$TenantContext,$IncludeTag,$ExcludeTag,$AutoExcludedTag,[switch]$DryRun)
      if ($capture.ContainsKey('Defaults') -or $DryRun -or $IncludeTag.Count -or $Selection.ExcludeTag.Count) {
        throw 'assessment.nativePlanMismatch'
      }
      $capture.Defaults = @{
        Connected = $TenantContext.Services.ActiveDirectory
        Tags = $ExcludeTag.Clone()
        Automatic = $AutoExcludedTag.Clone()
        ExcludedIds = $Selection.ExcludeTestId.Clone()
      }
      & $resolvePlan @PSBoundParameters
    }
    $invokePlan = (Get-Command Invoke-MtNativePlan -CommandType Function).ScriptBlock
    $expandFamily = (Get-Command Expand-MtTestFamily -CommandType Function).ScriptBlock
    function Invoke-MtNativePlan {
      param($Plan, $RunConfig, $Selection, $Verbosity)
      foreach ($item in $Plan) {
        if (-not $item.Test.BuiltIn) { throw 'assessment.nativePlanMismatch' }
        $capture.Controls.Add($item.Test.Id, @{
          Disposition = $item.Disposition; Reason = $item.ReasonCode; ExactlyNamed = $item.ExactlyNamed
          InstanceSource = $item.Test.InstanceSource; Source = $item.Test.Source; File = $item.Test.File
        })
      }
      & $invokePlan @PSBoundParameters
    }
    function Expand-MtTestFamily {
      param($PlanRow, $Module, $RunConfig, $Selection)
      $expanded = & $expandFamily @PSBoundParameters
      $parent = $PlanRow.Test.Id
      $ids = [string[]]@(foreach ($instance in $expanded.Instances) { "$parent.$($instance.Id)" })
      $empty = $ids.Count -eq 0 -and $expanded.Rows.Count -eq 1 -and
        $expanded.Rows[0].Id -ceq $parent -and $expanded.Rows[0].Result -ceq 'Skipped' -and
        $expanded.Rows[0].ReasonCode -ceq 'NoInstances'
      $capture.Families.Add($parent, @{
        Ids = $ids; Empty = $empty
        Complete = $empty -or ($ids.Count -gt 0 -and $expanded.Rows.Count -eq 0)
      })
      $expanded
    }
    Invoke-Maester @options
  } $capture $Parameters 2>&1)
  $NativePlan.Value = $capture
  $output
}

function Get-Maester300Coverage {
  param($Rows, [string[]]$EnabledWorkloads, $NativePlan, $RunId, $OutputDirectory)

  $equals = [StringComparer]::Ordinal
  $profile = Get-Maester300Profile -EnabledWorkloads $EnabledWorkloads
  if (-not $NativePlan -or -not $equals.Equals($RunId, $NativePlan.RunId) -or
      $NativePlan.Controls.Count -ne $profile.Tests.Count) { throw 'assessment.nativePlanMismatch' }
  # Require both the original ID list (before engine deduplication) and
  # the resolved list to equal the host's exact set for this workload.
  $defaults = $NativePlan.Defaults
  foreach ($ids in $NativePlan.RequestedIds,$defaults.ExcludedIds) {
    if ($ids -isnot [array] -or $ids.Length -ne $profile.Excluded.Count -or
        -not $profile.Excluded.SetEquals([string[]]$ids)) { throw 'assessment.nativePlanMismatch' }
  }
  Assert-Maester300DefaultTags $defaults.Tags $defaults.Connected
  Assert-Maester300DefaultTags $defaults.Automatic $defaults.Connected
  $file = Join-Path $OutputDirectory 'profile/Custom/Pilot.Tests.ps1'
  Assert-Maester300PilotRow -Rows $Rows -File $file
  Assert-Maester300PilotFile $file

  $pending = [Collections.Generic.Dictionary[string,object]]::new($equals)
  foreach ($row in $Rows) {
    if ($row.Format -ceq 'Native') { $pending.Add($row.Id, $row) }
  }
  $core = [ordered]@{}
  $workloads = [ordered]@{}
  foreach ($workload in $EnabledWorkloads) { $workloads[$workload] = 0 }
  $families = 0
  foreach ($entry in $profile.Tests) {
    $decision = $null
    if (-not $NativePlan.Controls.TryGetValue($entry.Id, [ref]$decision) -or $decision.ExactlyNamed -or
        -not $equals.Equals($entry.Source, $decision.Source) -or -not $equals.Equals($entry.File, $decision.File) -or
        -not $equals.Equals([string]$entry.InstanceSource, [string]$decision.InstanceSource)) {
      throw 'assessment.nativePlanMismatch'
    }
    $omission = if ($profile.Excluded.Contains($entry.Id)) { 'ExcludedById' }
      elseif ($entry.Lifecycle -ceq 'Preview') { 'Preview' }
      elseif ($entry.LongRunning) { 'LongRunning' }
    $ids = @($entry.Id)
    $empty = $false
    if ($omission) {
      if ($decision.Disposition -cne 'NotRun' -or $decision.Reason -cne $omission) { throw 'assessment.nativePlanMismatch' }
    } else {
      if ($decision.Disposition -cne 'Run' -or $decision.Reason) { throw 'assessment.nativeControlNotRunnable' }
      if ($entry.InstanceSource) {
        $families++
        $family = $null
        if (-not $NativePlan.Families.TryGetValue($entry.Id, [ref]$family) -or -not $family.Complete) {
          throw 'assessment.familyExpansionInvalid'
        }
        $empty = $family.Empty
        if ($empty -ne ($family.Ids.Count -eq 0)) { throw 'assessment.familyExpansionInvalid' }
        if (-not $empty) { $ids = $family.Ids }
      }
    }
    foreach ($id in $ids) {
      $row = $null
      if (-not $pending.Remove($id, [ref]$row)) { throw 'assessment.nativeMembershipMismatch' }
      if (-not $equals.Equals($row.Source, $entry.Source) -or -not $equals.Equals($row.ScriptBlockFile, $entry.File)) {
        throw 'assessment.coverageProvenanceMismatch'
      }
      $parent = if ($entry.InstanceSource) { $entry.Id }
      $instance = if ($entry.InstanceSource -and -not $empty -and -not $omission) { $id }
      if (($null -eq $parent) -ne ($null -eq $row.ParentId) -or
          ($null -eq $instance) -ne ($null -eq $row.InstanceId) -or
          -not $equals.Equals($row.ParentId, $parent) -or -not $equals.Equals($row.InstanceId, $instance)) {
        throw 'assessment.familyMembershipMismatch'
      }
      if ($omission) {
        if ($row.Result -cne 'NotRun' -or $row.ReasonCode -isnot [string] -or -not $equals.Equals($row.ReasonCode, $omission)) { throw 'assessment.nativePlanMismatch' }
        continue
      }
      if ($empty) {
        if ($row.Result -cne 'Skipped' -or $row.ReasonCode -isnot [string] -or -not $equals.Equals($row.ReasonCode, 'NoInstances')) {
          throw 'assessment.familyMembershipMismatch'
        }
        continue
      }
      if ($row.Result -cnotin 'Passed','Failed') { throw 'assessment.nativeControlNotExecuted' }
      if ($entry.InstanceSource) { continue }
      if ($id -cin 'MT.1068','MT.1069') { $core[$id] = $row.Result }
      foreach ($workload in $EnabledWorkloads) {
        if ($workload -cin $entry.Service) { $workloads[$workload]++ }
      }
    }
  }
  if ($pending.Count -or $families -ne $NativePlan.Families.Count) { throw 'assessment.nativeMembershipMismatch' }
  if ($core.Count -ne 2) { throw 'assessment.coreCoverageMissing' }
  foreach ($workload in $EnabledWorkloads) {
    if ($workloads[$workload] -eq 0) { throw "assessment.workloadCoverageMissing:$workload" }
  }
  [pscustomobject]@{ Core = $core; Workloads = $workloads }
}

function Get-Maester300AssessmentEvidence {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Output,
    [Parameter(Mandatory)][string]$RunId,
    [Parameter(Mandatory)][string]$OutputDirectory,
    [Parameter(Mandatory)][string]$JunitPath,
    [Parameter(Mandatory)][string]$PesterWitnessPath,
    [Parameter(Mandatory)][datetimeoffset]$PesterInvocationStartedAt,
    [string[]]$ExpectedTenantIds,
    [string[]]$EnabledWorkloads = @(),
    $NativePlan,
    [ref]$VerifiedReportBytes
  )
  $ErrorActionPreference = 'Stop'
  if ($Output.Count -ne 1 -or $Output[0] -is [Management.Automation.ErrorRecord]) { throw 'assessment.v3.unexpectedOutput' }
  # Check typed shape before binding the exact JSON export to this result.
  $result = $Output[0]
  $counts = Get-Maester300ResultCounts $result $RunId $ExpectedTenantIds
  $jsonPath = Join-Path $OutputDirectory 'assessment.json'
  $reportPath = Join-Path $OutputDirectory 'assessment.html'
  $equals = [StringComparer]::Ordinal
  $outputFiles = $result.PSObject.Properties['OutputFiles']
  if (-not $outputFiles -or $null -eq $outputFiles.Value -or $outputFiles.Value.GetType() -ne [System.Management.Automation.PSCustomObject] -or
      $result.PSObject.Properties['Tenants'] -or $result.PSObject.Properties['Attachments']) {
    throw 'assessment.v3.invalidReportIdentity'
  }
  $expectedFiles = @{
    OutputFolder = $OutputDirectory; OutputFolderFileName = 'assessment'
    OutputJsonFile = $jsonPath; OutputHtmlFile = $reportPath
  }
  foreach ($name in $expectedFiles.Keys) {
    $field = $outputFiles.Value.PSObject.Properties[$name]
    if (-not $field -or $field.Value -isnot [string] -or -not $equals.Equals($field.Value, $expectedFiles[$name])) {
      throw 'assessment.v3.invalidReportIdentity'
    }
  }

  # Bind the exact exports to the typed run. Maester 3.0.0 writes UTF-8 without a BOM and
  # appends one newline via Out-File. Its unredacted JSON uses ConvertTo-Json at depth 5.
  $json = ConvertTo-Json -InputObject $result -Depth 5 -WarningAction SilentlyContinue
  $jsonHash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData(
      [Text.Encoding]::UTF8.GetBytes($json + [Environment]::NewLine)))
  $jsonHash = Assert-Maester300Artifact $jsonPath $jsonHash 'assessment.v3.jsonMismatch'

  # Conflicting exports fail before interpreting operational evidence. Byte
  # equality binds both projections, so validating the typed rows covers JSON.
  if ($counts.ErrorCount) { throw 'assessment.v3.executionErrors' }
  if (($counts.PassedCount + $counts.FailedCount + $counts.InvestigateCount) -eq 0) {
    throw 'assessment.v3.noExecutedControls'
  }
  foreach ($row in $result.Tests) { Assert-Maester300RowHealth $row }
  if ($result.Result -ceq 'Passed' -and $counts.FailedCount -gt 0) { throw 'assessment.v3.resultContradiction' }
  if ($PesterWitnessPath -cne (Join-Path $OutputDirectory 'pester-engine.nunit3.xml')) { throw 'assessment.v3.invalidEngineWitness' }
  $pesterEngineSha256 = Get-MaesterPesterEngineEvidenceHash -Path $PesterWitnessPath -Rows $result.Tests -InvocationStartedAt $PesterInvocationStartedAt -ReportedResult $result.Result

  # The pinned template has one report-data element, in the body after #root. The renderer
  # reads that element with getElementById and textContent. The package replaces only that
  # element and its Base64 payload cannot open or close a tag. Exact byte agreement with the
  # trusted rendering rules out other elements, attributes, encodings and parser contexts.
  $maester = Get-Module -Name Maester
  if (@($maester).Count -ne 1 -or $maester.Version -ne [version]'3.0.0' -or
      (Get-FileHash -LiteralPath (Join-Path $maester.ModuleBase 'assets/ReportTemplate.html')).Hash -cne
      '7ADAC152B617DEDE727DD268D45A887F13AAA21E410911FEBE2F09C109B05F22') {
    throw 'assessment.v3.invalidReportTemplate'
  }
  $html = Maester\Get-MtHtmlReport -MaesterResults $result -RedactUserIdentity None
  $expectedHtmlHash = [Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($html + [Environment]::NewLine))
  $file = Get-Item -LiteralPath $reportPath
  if ($file -isnot [IO.FileInfo] -or $file.LinkType -or $file.Length -le 0 -or $file.Length -gt 32MB) { throw 'assessment.v3.invalidReportFile' }
  $htmlBytes = [IO.File]::ReadAllBytes($reportPath)
  $htmlHash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($htmlBytes))
  if ($htmlHash -cne [Convert]::ToHexString($expectedHtmlHash)) { throw 'assessment.v3.htmlMismatch' }

  # The legacy receipt also binds the combined report export. Generate it
  # only after confirming the independent engine witness.
  if (Test-Path -LiteralPath $JunitPath) { throw 'assessment.v3.junitAlreadyExists' }
  & $maester {
    param($Result, $Path)
    Export-MtTestResultXml -MaesterResults $Result -Path $Path -Format JUnitXml -ErrorAction Stop
  } $result $JunitPath
  $junitHash = (Get-FileHash -LiteralPath $JunitPath).Hash.ToLowerInvariant()

  $coverage = Get-Maester300Coverage -Rows $result.Tests -EnabledWorkloads $EnabledWorkloads -NativePlan $NativePlan -RunId $RunId -OutputDirectory $OutputDirectory

  Assert-Maester300Selection $result $NativePlan.Defaults.Connected $EnabledWorkloads

  # Return the snapshot separately so the evidence object can be serialized safely.
  if ($null -ne $VerifiedReportBytes) { $VerifiedReportBytes.Value = $htmlBytes }
  [ordered]@{
    Outcome = 'Completed'; Counts = $counts; RunId = $RunId; Coverage = $coverage
    ReportSha256 = $htmlHash.ToLowerInvariant(); JsonSha256 = $jsonHash; JunitSha256 = $junitHash; PesterEngineSha256 = $pesterEngineSha256
  }
}

function Assert-Maester230EntitlementReads {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string]$TestsPath,
    [AllowNull()][AllowEmptyCollection()][object[]]$InvocationErrors
  )

  if (-not $InvocationErrors) { return }
  $module = Get-Module Maester
  if ($null -eq $module -or $module.Version -ne [version]'2.3.0') { return }
  $suitePath = [IO.Path]::GetFullPath((Join-Path $TestsPath 'Maester/Entra'))
  $modulePath = [regex]::Escape((Join-Path ($module.ModuleBase) 'Maester.psm1'))
  $suitePrefix = [regex]::Escape($suitePath + [IO.Path]::DirectorySeparatorChar)
  $pathOptions = if ($IsWindows) { '(?im)' } else { '(?m)' }
  $testName = 'Test-MtEntitlementManagement(?:ValidResourceRoles|DeletedGroups|InactivePolicies|OrphanedResources|ValidApprovers)'
  $wrapperFrame = "$pathOptions^at <ScriptBlock>, $suitePrefix(?<test>$testName)\.Tests\.ps1: line 3\r?$"
  $requestFrame = "$pathOptions^at (?:Invoke-MtGraphRequestCache|Invoke-MtGraphRequest), ${modulePath}: line \d+\r?$"
  $pagingFrame = "$pathOptions^at Complete-Result, ${modulePath}: line \d+\r?$"
  # These exact Maester 2.3.0 lines read a single object the test can report
  # as missing. A missing collection or continuation is incomplete evidence.
  $missingObjectLines = @{
    'Test-MtEntitlementManagementValidResourceRoles' = @(67036, 67115)
    'Test-MtEntitlementManagementDeletedGroups' = @(65830, 65883, 65890, 65951, 65957)
    'Test-MtEntitlementManagementValidApprovers' = @(66713, 66767)
  }

  foreach ($record in $InvocationErrors) {
    if ($record -isnot [Management.Automation.ErrorRecord] -or $record.ScriptStackTrace -cnotmatch $requestFrame) { continue }
    $wrapper = [regex]::Match($record.ScriptStackTrace, $wrapperFrame)
    if (-not $wrapper.Success) { continue }
    $test = $wrapper.Groups['test'].Value
    $exception = $record.Exception
    $status = if ($exception -is [Net.Http.HttpRequestException]) { $exception.StatusCode }
    if ($null -eq $status -and $exception.GetType().FullName -ceq 'Microsoft.Graph.PowerShell.Authentication.Helpers.HttpResponseException') {
      $status = $exception.Response?.StatusCode
    }
    if ($status -eq [Net.HttpStatusCode]::NotFound -and $missingObjectLines.ContainsKey($test) -and
        $record.ScriptStackTrace -cnotmatch $pagingFrame -and
        $record.ScriptStackTrace -cmatch "$pathOptions^at ${test}, ${modulePath}: line (?<line>\d+)\r?$" -and
        [int]$Matches.line -in $missingObjectLines[$test]) { continue }
    throw 'assessment.entitlementReadIncomplete'
  }
}

Export-ModuleMember -Function Get-Maester300Profile, Invoke-Maester300WithPlan, Assert-Maester230EntitlementReads, Get-MaesterTestResultCounts, Get-Maester300AssessmentEvidence, Assert-Maester300OfflineReceipt, Get-Maester300ReportDigest, Get-MaesterEvidenceSource, Get-MaesterAssessmentEvidence, Assert-MaesterValidationReceipt
