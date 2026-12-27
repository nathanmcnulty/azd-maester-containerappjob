Set-StrictMode -Version Latest

# Deliberately separate framework health from policy compliance. These are two
# unconditional core tests in the locked Maester 3.0.0 catalog, not a coverage claim.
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
    if ((Get-EvidenceCount $r.SchemaVersion) -ne 2 -or $r.Kind -cne 'MaesterContainerAssessment' -or $r.Runtime.Modules.Maester -cne '3.0.0' -or $r.ExecutionName -cne $ExecutionName) { throw 'identity' }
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
    $expectedJunitTests = $sum - (Get-EvidenceCount $a.Counts.NotRunCount)
    if ($sum -ne (Get-EvidenceCount $a.Counts.TotalCount) -or $sum -eq 0 -or $expectedJunitTests -ne (Get-EvidenceCount $a.JunitTests) -or
        ($a.Counts.PassedCount + $a.Counts.FailedCount) -lt $script:CoreCases.Count) { throw 'counts' }
    foreach ($id in $script:CoreCases.Keys) { if ($a.CoreCases[$id] -cnotin @('Passed','Failed')) { throw 'core' } }
    foreach ($name in 'ReportSha256','JunitSha256') { if ($a[$name] -cnotmatch '^[0-9a-f]{64}\z') { throw 'hash' } }
    if ($r.Publication.Archive -cne 'Published' -or $r.Publication.Latest -cne 'Published' -or $r.Publication.Mail -cne $(if ($ExpectMail) { 'UpstreamUnverified' } else { 'Disabled' }) -or
        $r.Publication.WebApp -cne $(if ($ExpectWebApp) { 'Published' } else { 'Disabled' })) { throw 'publication' }
    $r
  }
  catch { throw 'validation.receiptInvalidOrMismatched' }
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
  if ($file -isnot [IO.FileInfo] -or $file.LinkType -or $file.Length -le 0) { throw 'assessment.v3.invalidReportFile' }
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

  # Return the snapshot separately so the evidence object can be serialized safely.
  if ($null -ne $VerifiedReportBytes) { $VerifiedReportBytes.Value = $htmlBytes }
  [ordered]@{
    Outcome = 'Completed'; Counts = $counts; RunId = $RunId
    ReportSha256 = $htmlHash.ToLowerInvariant(); JsonSha256 = $jsonHash; JunitSha256 = $junitHash; PesterEngineSha256 = $pesterEngineSha256
  }
}

function Assert-DiscoveryJsonKeys($Element) {
  if ($Element.ValueKind -eq 'Object') {
    $keys = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($property in $Element.EnumerateObject()) {
      if (-not $keys.Add($property.Name)) { throw 'ambiguousJson' }
      Assert-DiscoveryJsonKeys $property.Value
    }
  } elseif ($Element.ValueKind -eq 'Array') {
    foreach ($item in $Element.EnumerateArray()) { Assert-DiscoveryJsonKeys $item }
  }
}

function Read-MaesterDiscoveryCollection {
  param([uri]$Endpoint, [string]$Path, [string]$Query, [switch]$FirstPage)
  $uri = [uri]::new($Endpoint, $Path + $Query)
  $pages = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
  do {
    if ($pages.Count -ge 256 -or -not $pages.Add($uri.AbsoluteUri)) { throw 'invalidPagination' }
    $statusCode = $null
    $parameters = @{
      Method = 'GET'; Uri = $uri; Headers = @{ ConsistencyLevel = 'eventual' }
      OutputType = 'HttpResponseMessage'; StatusCodeVariable = 'statusCode'; SkipHttpErrorCheck = $true; ErrorAction = 'Stop'
    }
    try { $response = Invoke-MgGraphRequest @parameters } catch { throw 'requestFailed' }
    try {
      if ($response -is [Net.Http.HttpResponseMessage]) { $statusCode = [int]$response.StatusCode }
      if ($statusCode -is [int] -and $statusCode -ne 200) { throw "http$statusCode" }
      if ($response -isnot [Net.Http.HttpResponseMessage] -or $statusCode -ne 200) { throw 'invalidResponse' }
      $body = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
      $document = [Text.Json.JsonDocument]::Parse($body)
      try {
        Assert-DiscoveryJsonKeys $document.RootElement
        $page = ConvertFrom-Json -InputObject $body -AsHashtable -NoEnumerate -DateKind String
      } finally { $document.Dispose() }
      if ($page -isnot [Collections.IDictionary] -or $page['value'] -isnot [array] -or
          @($page.Keys | Where-Object { $_ -ieq 'error' -or ($_ -ieq '@odata.nextLink' -and $_ -cne '@odata.nextLink') }).Count) {
        throw 'invalidCollection'
      }
      foreach ($entry in $page['value']) {
        if ($entry -isnot [Collections.IDictionary]) { throw 'invalidCollection' }
        $entry
      }
      $next = $null
      if ($page.Contains('@odata.nextLink') -and
          ($page['@odata.nextLink'] -isnot [string] -or
           -not [uri]::TryCreate($page['@odata.nextLink'], [UriKind]::Absolute, [ref]$next) -or
           $next.Scheme -cne 'https' -or $next.Authority -ine $Endpoint.Authority -or
           $next.AbsolutePath -cne $Path -or $next.UserInfo -or $next.Fragment)) {
        throw 'invalidNextLink'
      }
      $uri = $next
    } finally {
      if ($response -is [Net.Http.HttpResponseMessage]) { $response.Dispose() }
    }
  } while ($uri -and -not $FirstPage)
}

function Get-MaesterDiscoveryWitness {
  $context = Get-MgContext -ErrorAction Stop
  $address = (Get-MgEnvironment -Name $context.Environment -ErrorAction Stop).GraphEndpoint
  $endpoint = $null
  if ($address -isnot [string] -or -not [uri]::TryCreate($address, [UriKind]::Absolute, [ref]$endpoint) -or
      $endpoint.Scheme -cne 'https' -or $endpoint.AbsolutePath -cne '/' -or $endpoint.UserInfo -or $endpoint.Query -or $endpoint.Fragment) {
    throw 'assessment.discoveryEndpointInvalid'
  }

  $expected = [ordered]@{}
  $family = 'MT.1024'
  try {
    $recommendations = @(Read-MaesterDiscoveryCollection $endpoint '/beta/directory/recommendations' '?$expand=impactedResources')
    $ids = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $expected[$family] = @(foreach ($entry in $recommendations) {
      if ($entry['id'] -isnot [string] -or [string]::IsNullOrWhiteSpace($entry['id']) -or
          $entry['displayName'] -isnot [string] -or [string]::IsNullOrWhiteSpace($entry['displayName']) -or
          -not $ids.Add($entry['id'])) { throw 'invalidRecommendation' }
      "$family.$($entry['id'] -creplace '^[^_]+_', '')"
    })

    $family = 'MT.1059'
    $issues = @(Read-MaesterDiscoveryCollection $endpoint '/beta/security/identities/healthIssues')
    foreach ($issue in $issues) {
      foreach ($field in 'displayName','status','severity') {
        if ($issue[$field] -isnot [string] -or [string]::IsNullOrWhiteSpace($issue[$field])) { throw 'invalidHealthIssue' }
      }
      if ($issue['status'] -notin 'Open','Closed','Dismissed','Suppressed') { throw 'unrecognizedHealthIssueStatus' }
    }
    $expected[$family] = @(foreach ($group in ($issues | Group-Object -Property displayName)) {
      # This is the upstream result ID encoding, used only to account for rows.
      $hash = [Security.Cryptography.MD5]::HashData([Text.Encoding]::UTF8.GetBytes($group.Name))
      "$family.$([Convert]::ToHexString($hash).ToLowerInvariant())"
    })

    $family = 'MT.1033/1034'
    $members = @(Read-MaesterDiscoveryCollection $endpoint '/beta/users' '?$select=id,userPrincipalName,userType&$filter=userType%20eq%20%27Member%27&$top=5' -FirstPage)
    $policies = @(Read-MaesterDiscoveryCollection $endpoint '/beta/identity/conditionalAccess/policies')
    foreach ($member in $members) {
      if ($member['id'] -isnot [string] -or [string]::IsNullOrWhiteSpace($member['id']) -or
          $member['userPrincipalName'] -isnot [string] -or [string]::IsNullOrWhiteSpace($member['userPrincipalName']) -or
          $member['userType'] -cne 'Member') { throw 'invalidMemberUser' }
    }
    foreach ($policy in $policies) {
      if ($policy['id'] -isnot [string] -or [string]::IsNullOrWhiteSpace($policy['id']) -or
          $policy['conditions'] -isnot [Collections.IDictionary]) { throw 'invalidConditionalAccessPolicy' }
    }
  } catch {
    $reason = $_.Exception.Message
    if ($reason -cnotmatch '^http[0-9]{3}$' -and $reason -cnotin @('ambiguousJson','invalidPagination','requestFailed','invalidCollection','invalidNextLink','invalidRecommendation','invalidHealthIssue','unrecognizedHealthIssueStatus','invalidMemberUser','invalidConditionalAccessPolicy')) {
      $reason = 'invalidResponse'
    }
    throw "assessment.discoveryFailed family=$family reason=$reason"
  }
  $expected
}

function Assert-MaesterDiscoveryWitness {
  param($Witness, [object[]]$Tests)
  foreach ($family in $Witness.Keys) {
    $rows = @($Tests | Where-Object { $_.Id.StartsWith("$family.", [StringComparison]::Ordinal) -and $_.Result -cne 'NotRun' })
    $expected = @($Witness[$family])
    if ($rows.Count -ne $expected.Count -or @($rows | ForEach-Object Id | Sort-Object -Unique).Count -ne $expected.Count -or
        @($rows | Where-Object { $_.Id -cnotin $expected -or $_.Source -cne 'Maester' -or $_.Format -cne 'Native' }).Count) {
      throw "assessment.discoveryCoverageIncomplete family=$family"
    }
  }
}

function Get-MaesterHostedExclusions {
  param(
    [Parameter(Mandatory)][string]$CatalogPath,
    [bool]$IncludeAzure,
    [bool]$IncludeExchange,
    [bool]$IncludeTeams,
    [switch]$IncludeAdditionalGraphChecks,
    [switch]$IncludeApprovedDrift
  )

  $catalog = Get-Content -LiteralPath $CatalogPath -Raw | ConvertFrom-Json -ErrorAction Stop
  if ($catalog.CatalogVersion -cne '3.0.0' -or !$catalog.Tests.Count) { throw 'assessment.catalogInvalid' }
  # Drift requires separately reviewed baseline data. Leave the general run on
  # Maester's built-in selection, including the host's enabled workloads.
  $excluded = @('MT.1060', 'MT.1060.*')
  if (-not $IncludeAdditionalGraphChecks) {
    $excluded += @('CIS.M365.5.3.2', 'CIS.M365.5.3.3') + (1238..1251 | ForEach-Object { "MT.$_" })
  }
  $disabledServices = @(
    if (-not $IncludeAzure) { 'Azure' }
    if (-not $IncludeExchange) { 'ExchangeOnline'; 'SecurityCompliance' }
    if (-not $IncludeTeams) { 'Teams' }
  )
  foreach ($test in $catalog.Tests) {
    if (@($test.Service | Where-Object { $_ -cin $disabledServices }).Count) {
      $excluded += $test.Id
      if ($test.InstanceSource) { $excluded += "$($test.Id).*" }
    }
  }
  if ($IncludeApprovedDrift) { $excluded = @($excluded | Where-Object { $_ -cnotin 'MT.1060','MT.1060.*' }) }
  $excluded | Sort-Object -Unique
}

function Invoke-MaesterHostedAssessment {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string]$OutputDirectory,
    [Parameter(Mandatory)][string]$JUnitPath,
    [bool]$IncludeAzure,
    [bool]$IncludeExchange,
    [bool]$IncludeTeams,
    [switch]$IncludeAdditionalGraphChecks,
    [object]$CustomPackage,
    [object]$ApprovedDrift,
    [string]$CatalogPath
  )

  $ErrorActionPreference = 'Stop'
  $maesterModule = (Get-Command 'Maester\Invoke-Maester' -CommandType Function -ErrorAction Stop).Module
  if (-not $CatalogPath) { $CatalogPath = Join-Path $maesterModule.ModuleBase 'Maester.TestCatalog.json' }
  $coreIds = @('MT.1068', 'MT.1069')
  $excluded = @(Get-MaesterHostedExclusions -CatalogPath $CatalogPath -IncludeAzure $IncludeAzure `
    -IncludeExchange $IncludeExchange -IncludeTeams $IncludeTeams -IncludeAdditionalGraphChecks:$IncludeAdditionalGraphChecks -IncludeApprovedDrift:($null -ne $ApprovedDrift))
  Write-Host "Maester 3.0 built-in assessment. Azure=$IncludeAzure, Exchange=$IncludeExchange, Teams=$IncludeTeams, additional Graph checks=$IncludeAdditionalGraphChecks."

  $output = Get-Item -LiteralPath $OutputDirectory -Force
  if ($output -isnot [IO.DirectoryInfo] -or $output.LinkType -or @(Get-ChildItem -LiteralPath $OutputDirectory -Force).Count) {
    throw 'assessment.outputDirectoryInvalid'
  }
  $OutputDirectory = $output.FullName
  $enginePath = Join-Path $OutputDirectory 'pester-engine.nunit3.xml'
  $testRoot = (New-Item -ItemType Directory -Path (Join-Path $OutputDirectory 'assessment-input')).FullName
  $parameters = @{
    Path = $testRoot
    Config = @{}
    ExcludeTestId = $excluded
    OutputFolder = $OutputDirectory
    OutputFolderFileName = 'assessment'
    PesterConfiguration = @{ TestResult = @{ Enabled = $true; OutputFormat = 'NUnit3'; OutputPath = $enginePath } }
    SkipGraphConnect = $true
    SkipPack = $true
    SkipVersionCheck = $true
    DisableTelemetry = $true
    NonInteractive = $true
    PassThru = $true
    ErrorAction = 'Continue'
  }
  if ($CustomPackage -and $ApprovedDrift) { throw 'assessment.incompatibleApprovalModes' }
  if ($CustomPackage) {
    Import-Module (Join-Path $PSScriptRoot 'Maester.CustomTests.psm1') -ErrorAction Stop
    $inventory = Add-MaesterCustomTests -Package $CustomPackage -TestsPath $testRoot
    Assert-MaesterCustomComposite -TestsPath $testRoot -ExpectedInventory $inventory
  }
  if ($ApprovedDrift) { $parameters.DriftRoot = $ApprovedDrift.StageRoot }
  $discoveryWitness = Get-MaesterDiscoveryWitness
  $previousDriftRoot = [Environment]::GetEnvironmentVariable('MAESTER_FOLDER_DRIFT', 'Process')
  try {
    [Environment]::SetEnvironmentVariable('MAESTER_FOLDER_DRIFT', [Management.Automation.Language.NullString]::Value, 'Process')
    $run = @(Maester\Invoke-Maester @parameters 2>&1)
  } finally {
    $restoredDriftRoot = if ($null -eq $previousDriftRoot) { [Management.Automation.Language.NullString]::Value } else { $previousDriftRoot }
    [Environment]::SetEnvironmentVariable('MAESTER_FOLDER_DRIFT', $restoredDriftRoot, 'Process')
  }
  if ($run.Count -ne 1 -or $run[0] -is [Management.Automation.ErrorRecord]) { throw 'assessment.invocationErrors' }
  $result = $run[0]
  if ([string]$result.CurrentVersion -cne '3.0.0' -or $result.CatalogVersion -cne '3.0.0' -or $result.SchemaVersion -cne '2.1' -or
      $result.EndOfJson -cne 'EndOfJson' -or $result.Selection.DryRun -ne $false) {
    throw 'assessment.resultInvalid'
  }

  # Native-only runs need no raw Pester file. Any Pester discovery must have
  # independent evidence rather than relying on Maester's converted JUnit.
  $rows = @($result.Tests)
  Assert-MaesterDiscoveryWitness -Witness $discoveryWitness -Tests $rows
  if (Test-Path -LiteralPath $enginePath) {
    $witness = Get-Item -LiteralPath $enginePath -Force
    if ($witness -isnot [IO.FileInfo] -or $witness.LinkType -or $witness.Length -gt 20MB) { throw 'assessment.pesterEngineInvalid' }
    $engine = [Xml.XmlDocument]::new()
    $engine.XmlResolver = $null
    $settings = [Xml.XmlReaderSettings]::new()
    $settings.DtdProcessing = [Xml.DtdProcessing]::Prohibit
    $settings.MaxCharactersInDocument = 20MB
    $reader = [Xml.XmlReader]::Create($enginePath, $settings)
    try { $engine.Load($reader) } finally { $reader.Dispose() }
    if ($engine.DocumentElement.LocalName -cne 'test-run' -or
        $engine.SelectSingleNode("//test-suite[failure or @runstate='NotRunnable' or @result='Error'] | //test-case[@result='Error' or @label='Error'] | //error")) {
      throw 'assessment.pesterEngineFailure'
    }
  }
  $counts = [ordered]@{ TotalCount = $rows.Count }
  foreach ($state in 'Passed','Failed','Investigate','Skipped','NotRun','Error') {
    $key = $state + 'Count'
    $counts[$key] = @($rows | Where-Object Result -CEQ $state).Count
    if ($result.$key -ne $counts[$key]) { throw 'assessment.countMismatch' }
  }
  if ($result.TotalCount -ne $rows.Count -or $counts.ErrorCount -or
      ($counts.Values | Measure-Object -Sum).Sum -ne 2 * $rows.Count) {
    throw 'assessment.executionErrors'
  }
  $selectedRows = @($rows | Where-Object Result -CNE 'NotRun')
  if (@($selectedRows | Where-Object Format -CEQ 'Pester').Count -and
      -not (Test-Path -LiteralPath $enginePath -PathType Leaf)) {
    throw 'assessment.pesterEngineMissing'
  }
  $excludedMatchers = @($excluded | ForEach-Object { [WildcardPattern]::new($_, 'IgnoreCase') })
  foreach ($row in $selectedRows) {
    Assert-Maester300RowHealth -Row $row
    if ($row.Result -cin @('Passed', 'Failed', 'Investigate') -and $excludedMatchers.Where({ $_.IsMatch($row.Id) }, 'First').Count) {
      throw 'assessment.selectionMismatch'
    }
  }
  if (($counts.PassedCount + $counts.FailedCount + $counts.InvestigateCount) -le $coreIds.Count) {
    throw 'assessment.coverageIncomplete'
  }
  $core = [ordered]@{}
  foreach ($id in $coreIds) {
    $row = @($selectedRows | Where-Object Id -CEQ $id)
    if ($row.Count -ne 1 -or $row[0].Result -cnotin @('Passed', 'Failed')) { throw 'assessment.coreNotExecuted' }
    $core[$id] = $row[0].Result
  }

  $customEvidence = if ($CustomPackage) {
    Assert-MaesterCustomComposite -TestsPath $testRoot -ExpectedInventory $inventory
    Get-MaesterCustomEvidence -Package $CustomPackage -Output @($result) -TestsPath $testRoot
  }

  $reportPath = Join-Path $OutputDirectory 'assessment.html'
  $file = Get-Item -LiteralPath $reportPath -Force
  if ($result.OutputFiles.OutputHtmlFile -cne $reportPath -or $file -isnot [IO.FileInfo] -or $file.LinkType -or !$file.Length) {
    throw 'assessment.reportOutputInvalid'
  }
  $null = & $maesterModule {
    param($Result, $Path)
    Export-MtTestResultXml -MaesterResults $Result -Path $Path -Format JUnitXml -ErrorAction Stop
  } $result $JUnitPath
  [pscustomobject]@{
    Result = $result
    ReportPath = $reportPath
    CustomEvidence = $customEvidence
    Evidence = [ordered]@{
      Outcome = 'Completed'; Counts = $counts; CoreCases = $core
      JunitErrors = 0; JunitTests = $selectedRows.Count
      ReportSha256 = (Get-FileHash -LiteralPath $reportPath).Hash.ToLowerInvariant()
      JunitSha256 = (Get-FileHash -LiteralPath $JUnitPath).Hash.ToLowerInvariant()
    }
  }
}

Export-ModuleMember -Function Get-MaesterHostedExclusions, Invoke-MaesterHostedAssessment, Get-Maester300AssessmentEvidence, Get-MaesterEvidenceSource, Assert-MaesterValidationReceipt
