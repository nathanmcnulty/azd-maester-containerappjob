#Requires -Version 7.6
# Local review tool only. No launcher, deployment or publisher imports this module.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$script:ProfilePin = '1fb5c39464cafa2cc9a527c2cb8fb9c0eefb5da385f72d28bef3e8e67735ea79'
$script:Scripts = [IO.Path]::GetFullPath("$PSScriptRoot/../../scripts")
$script:Selected = 'CISA.MS.AAD.5.4','CISA.MS.EXO.17.2','CISA.MS.EXO.2.1'

function Get-CajOwnerRegistry {
  # No approved scope or packet. No trust input from the caller, environment or packet.
  @{}
}

function Get-ByteHash([byte[]]$Bytes) {
  [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData($Bytes))
}

function Read-PinnedFile([string]$Path, $Digest, [int]$Limit = 64KB) {
  $file = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
  if ($file -isnot [IO.FileInfo] -or $file.LinkType -or $file.Length -lt 1 -or $file.Length -gt $Limit) {
    throw 'review.file'
  }
  $bytes = [IO.File]::ReadAllBytes($file.FullName)
  if (-not [object]::Equals((Get-ByteHash $bytes), $Digest)) { throw 'review.digest' }
  return ,$bytes
}

function Read-PinnedJson($Path, $Digest) {
  $bytes = Read-PinnedFile $Path $Digest
  $options = [Text.Json.JsonDocumentOptions]@{ AllowDuplicateProperties = $false; MaxDepth = 6 }
  $doc = [Text.Json.JsonDocument]::Parse([ReadOnlyMemory[byte]]$bytes, $options)
  try {
    if ($doc.RootElement.ValueKind -ne 'Object') { throw 'review.shape' }
    ConvertFrom-Json -InputObject $doc.RootElement.GetRawText() -AsHashtable -DateKind String
  } finally { $doc.Dispose() }
}

function Assert-Record($Value, [string[]]$Strings, [string[]]$Other = @()) {
  $keys = [Collections.Generic.HashSet[string]]::new([string[]]($Strings + $Other), [StringComparer]::Ordinal)
  if ($Value -isnot [Collections.IDictionary] -or -not $keys.SetEquals([string[]]$Value.psbase.Keys)) {
    throw 'review.fields'
  }
  foreach ($key in $Strings) {
    if ($Value[$key] -isnot [string] -or $Value[$key] -cnotmatch '\A[A-Za-z0-9][A-Za-z0-9._-]{0,127}\z') {
      throw 'review.scalar'
    }
  }
}

function New-CajScope($TenantId, $JobResourceId, $DeploymentSha256, $RuntimeSha256, $ExecutionName, $RunId, $Mask, $Profile) {
  $guid = '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}'
  $job = "\A/subscriptions/($guid)/resourceGroups/[A-Za-z0-9_.()-]{1,90}/providers/Microsoft[.]App/jobs/[a-z][a-z0-9-]{0,30}[a-z0-9]\z"
  if ($JobResourceId -cnotmatch $job -or [guid]$Matches[1] -eq [guid]::Empty -or
      $ExecutionName -cnotmatch '\A[a-z0-9][a-z0-9-]{0,127}\z' -or $Mask -isnot [int] -or $Mask -lt 0 -or $Mask -gt 7) {
    throw 'review.job'
  }
  foreach ($id in $TenantId,$RunId) {
    if ($id -cnotmatch "\A$guid\z" -or [guid]$id -eq [guid]::Empty) { throw 'review.id' }
  }
  foreach ($hash in $DeploymentSha256,$RuntimeSha256) {
    if ($hash -cnotmatch '\A[0-9a-f]{64}\z' -or $hash -ceq ('0' * 64)) { throw 'review.pin' }
  }
  [ordered]@{
    host='azd-maester-containerappjob'; revision='a6c5cc6a0bb4238638069c30e4b5d3ad86be2638'
    tenantId=$TenantId; jobResourceId=$JobResourceId; deploymentSha256=$DeploymentSha256
    runtimeSha256=$RuntimeSha256; executionName=$ExecutionName; runId=$RunId; workloadMask=$Mask.ToString()
    profileSha256=$script:ProfilePin; packageSha256=$Profile.packageSha256; catalogSha256=$Profile.catalogSha256
  }
}

function Read-CajDecisions($Directory, $Scope, $ScopeHash, $Controls) {
  $pin = (Get-CajOwnerRegistry)[$ScopeHash]
  if (-not $pin) { throw 'review.unapproved' }
  $packet = Read-PinnedJson "$Directory/decisions.json" $pin.Digest
  Assert-Record $packet schema,owner scope,decisions
  if ($packet.schema -cne 'caj-owner-decisions.v1' -or $packet.owner -cne $pin.Owner -or
      $packet.decisions -isnot [array] -or $packet.decisions.Count -ne $Controls.Count) { throw 'review.packet' }
  Assert-Record $packet.scope @() $Scope.Keys
  foreach ($key in $Scope.Keys) {
    if (-not [object]::Equals($Scope[$key], $packet.scope[$key])) { throw "review.scope/$key" }
  }
  $refs = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
  $decisions = @(for ($i = 0; $i -lt $Controls.Count; $i++) {
    $id = $Controls[$i].id
    $d = $packet.decisions[$i]
    Assert-Record $d id,state,approvalRef,disposition,target,evidenceSha256
    if ($d.id -cne $id -or $d.state -cne 'Approved' -or -not $refs.Add($d.approvalRef) -or
        $d.disposition -cnotin $Controls[$i].allowedDispositions) { throw "review.decision/$id" }
    if ($d.disposition -ceq 'Successor') {
      if ($d.target -ieq 'None' -or $d.target -iin $script:Selected -or
          -not [object]::Equals($d.target,$pin.Successors[$id])) { throw "review.successor/$id" }
    } elseif ($d.target -cne 'None' -or $pin.Successors.ContainsKey($id)) { throw "review.retirement/$id" }

    $record = Read-PinnedJson "$Directory/$id.json" $d.evidenceSha256
    Assert-Record $record schema,scopeSha256,id,disposition,target,assessor,artifactRef,artifactSha256,finding
    if ($record.schema -cne 'caj-manual-evidence.v1' -or $record.scopeSha256 -cne $ScopeHash -or
        $record.id -cne $id -or $record.disposition -cne $d.disposition -or $record.target -cne $d.target -or
        $record.assessor -ieq $packet.owner -or $record.finding -cnotin 'Met','Gap' -or
        -not $refs.Add($record.artifactRef) -or -not $refs.Add($record.artifactSha256)) { throw "review.evidence/$id" }
    $null = Read-PinnedFile "$Directory/$id.proof" $record.artifactSha256 8MB
    [pscustomobject]@{
      Id=$id; Disposition=$d.disposition; Target=$d.target; ApprovalRef=$d.approvalRef; Owner=$packet.owner
      EvidenceSha256=$d.evidenceSha256; Assessor=$record.assessor; Finding=$record.finding
      ArtifactRef=$record.artifactRef; ArtifactSha256=$record.artifactSha256; Executed=$false
    }
  })
  [pscustomobject]@{ PacketSha256=$pin.Digest; Decisions=$decisions }
}

function Resolve-CajPlan($Module, $Catalog, $Excluded, $Context, $RunId) {
  # The locked native planner ends before discovery or any work item.
  $rows = & $Module {
    param($ids, $tenant, $run)
    $config = Resolve-MtRunConfig -Config @{ Metadata = @{ RunId = $run } }
    $selection = Resolve-MtSelection -RunConfig $config -ExcludeTestId $ids
    $defaults = @('Preview','LongRunning','AD')
    Resolve-MtNativePlan -Test @(Get-MtTestCatalog) -RunConfig $config -TenantContext $tenant `
      -Selection $selection -AutoExcludedTag $defaults -ExcludeTag $defaults
  } ([string[]]@($Excluded | Sort-Object)) $Context $RunId
  $map = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
  foreach ($row in $rows) {
    if (-not $row.Test.BuiltIn -or $row.ExactlyNamed) { throw 'review.selection' }
    $map.Add($row.Test.Id, @{
      Source=$row.Test.Source; File=$row.Test.File; InstanceSource=$row.Test.InstanceSource
      ExactlyNamed=$row.ExactlyNamed; Disposition=$row.Disposition; Reason=$row.ReasonCode
    })
  }
  if ($map.Count -ne 914) { throw 'review.catalog' }
  foreach ($test in $Catalog) {
    $item = $map[$test.Id]
    if ($item.Source -cne $test.Source -or $item.File -cne $test.File -or
        [string]$item.InstanceSource -cne [string]$test.InstanceSource) { throw "review.provenance/$($test.Id)" }
    $reason = if ($Excluded.Contains($test.Id)) { 'ExcludedById' }
      elseif ($test.Lifecycle -ceq 'Preview') { 'Preview' }
      elseif ($test.LongRunning) { 'LongRunning' }
    if ($reason) {
      if ($item.Disposition -cne 'NotRun' -or $item.Reason -cne $reason) { throw "review.omission/$($test.Id)" }
    } elseif ($item.Disposition -cne 'Run' -or $item.Reason) {
      throw "review.blocked/$($test.Id)/$($item.Reason)"
    }
  }
  return $map
}

function Get-CajApplicabilityPlan {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string]$Archive,
    [Parameter(Mandatory)][string]$TenantId,
    [Parameter(Mandatory)][string]$JobResourceId,
    [Parameter(Mandatory)][string]$DeploymentSha256,
    [Parameter(Mandatory)][string]$RuntimeSha256,
    [Parameter(Mandatory)][string]$ExecutionName,
    [Parameter(Mandatory)][string]$RunId,
    [Parameter(Mandatory)]$Mask,
    [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$SyntheticLicense,
    [switch]$OptIn,
    [string]$PacketDirectory,
    $Observation
  )
  if (-not $OptIn) { throw 'review.optIn' }
  $profile = Read-PinnedJson "$PSScriptRoot/profile.v1.json" $script:ProfilePin
  $scope = New-CajScope $TenantId $JobResourceId $DeploymentSha256 $RuntimeSha256 $ExecutionName $RunId $Mask $profile
  $scopeHash = Get-ByteHash ([Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $scope -Compress)))
  $controls = @($profile.controls | Where-Object { $_.id -cin $script:Selected })
  $packet = if ($PSBoundParameters.ContainsKey('PacketDirectory')) {
    Read-CajDecisions $PacketDirectory $scope $scopeHash $controls
  }
  if ($PSBoundParameters.ContainsKey('Observation') -and -not $packet) { throw 'review.unapproved' }

  $modules = @(Get-Module Maester)
  if ($modules.Count -ne 1 -or $modules[0].Version.ToString() -cne $profile.maester -or
      (Get-FileHash -LiteralPath $Archive).Hash -ine $profile.packageSha256 -or
      (Get-FileHash -LiteralPath $modules[0].Path).Hash -ine $profile.engineSha256 -or
      (Get-FileHash -LiteralPath "$($modules[0].ModuleBase)/Maester.TestCatalog.json").Hash -ine $profile.catalogSha256) {
    throw 'review.package'
  }
  $gatePath = "$script:Scripts/Maester.AssessmentEvidence.psm1"
  if ((Get-FileHash -LiteralPath $gatePath).Hash -ine '259f97482ad32b95d24ba08a8704b284926f0cc98733c3f3187f5ddb00e4cbb3' -or
      (Get-FileHash -LiteralPath "$script:Scripts/Invoke-MaesterContainerJob.ps1").Hash -ine
        '4752252e54469fed538ab4477ae8579ac9d8bf437a889753c5c31cf5e73eaef3') { throw 'review.host' }
  $gate = Import-Module $gatePath -PassThru -Scope Local -ErrorAction Stop
  $enabled = @(
    if ($Mask -band 1) { 'Azure' }
    if ($Mask -band 2) { 'ExchangeOnline'; 'SecurityCompliance' }
    if ($Mask -band 4) { 'Teams' }
  )
  $hostProfile = & $gate { param($services) Get-Maester300Profile -EnabledWorkloads $services } $enabled
  $catalog = $hostProfile.Tests
  $original = $hostProfile.Excluded
  $context = [pscustomobject]@{
    TenantId=$TenantId; Platform='Linux'
    Services=[pscustomobject]@{
      Graph=$true; ActiveDirectory=$false; AzureDevOps=$false; GitHub=$false; SharePointOnline=$false
      Azure='Azure' -cin $enabled; Teams='Teams' -cin $enabled
      ExchangeOnline='ExchangeOnline' -cin $enabled; SecurityCompliance='SecurityCompliance' -cin $enabled
    }
    Licenses=[pscustomobject]@{ State='Known'; ServicePlanNames=$SyntheticLicense; ServicePlanIds=@(); SkuIds=@() }
  }
  $baseline = Resolve-CajPlan $modules[0] $catalog $original $context $RunId
  $intersection = @(foreach ($control in $profile.controls) {
    $entry = $catalog.Where({ $_.Id -ceq $control.id }, 'First')[0]
    $item = $baseline[$control.id]
    if ($entry.File -cne $control.file -or $entry.FunctionName -cne $control.functionName -or
        $entry.Lifecycle -cne $control.lifecycle -or $item.InstanceSource -or
        $control.bodyBehavior -cne 'UnconditionalCustomSkip') { throw "review.profile/$($control.id)" }
    if ($item.Disposition -ceq 'Run') {
      if ($entry.Service.Count -ne 1 -or $entry.Service[0] -cne 'Graph' -or $entry.Lifecycle -cne 'Deprecated') {
        throw 'review.intersection'
      }
      $control.id
    } elseif ($entry.Service.Count -or $item.Reason -cne 'ExcludedById') { throw 'review.intersection' }
  })
  if (($intersection -join '|') -cne ($script:Selected -join '|')) { throw 'review.intersection' }
  $plan = [pscustomobject]@{
    ReviewOnly=$true; CoverageClaim=$false; Status='PendingOwner'; Scope=$scope; ScopeSha256=$scopeHash
    EnabledWorkloads=$enabled; Selected=$intersection; Baseline=$baseline; BaselineExclusions=@($original | Sort-Object)
    PacketSha256=$null; Decisions=@(); Proposed=$null; ProposedExclusions=$null; NativePolicyFailures=$null
  }
  if (-not $packet) { return $plan }

  $excluded = [Collections.Generic.HashSet[string]]::new($original, [StringComparer]::Ordinal)
  foreach ($id in $intersection) {
    if (-not $excluded.Add($id)) { throw "review.alreadyExcluded/$id" }
  }
  $proposed = Resolve-CajPlan $modules[0] $catalog $excluded $context $RunId
  foreach ($id in $baseline.Keys) {
    foreach ($field in $baseline[$id].Keys) {
      if ($id -cin $intersection -and $field -cin 'Disposition','Reason') { continue }
      if (-not [object]::Equals($baseline[$id][$field],$proposed[$id][$field])) { throw "review.delta/$id" }
    }
  }
  $singletons = @($catalog.Where({ -not $_.InstanceSource -and $proposed[$_.Id].Disposition -ceq 'Run' }))
  foreach ($core in 'MT.1068','MT.1069') {
    if ($core -cnotin $singletons.Id) { throw 'review.core' }
  }
  foreach ($workload in $enabled) {
    if (-not $singletons.Where({ $workload -cin $_.Service }, 'First').Count) { throw 'review.workload' }
  }
  $plan.Status = 'ProposalOnly'
  $plan.PacketSha256 = $packet.PacketSha256
  $plan.Decisions = $packet.Decisions
  $plan.Proposed = $proposed
  $plan.ProposedExclusions = @($excluded | Sort-Object)
  if ($PSBoundParameters.ContainsKey('Observation')) {
    Assert-CajObservation $gate $plan $Observation
    $plan.Status = 'ObservationConsistent'
  }
  return $plan
}

# Rebuild the plan on every public validation. A capture is evidence to compare,
# never input to the exclusion decision. This does not validate NUnit or publication.
function Assert-CajObservation($Gate, $Plan, $Observation) {
  Assert-Record $Observation ScopeSha256,PacketSha256 Capture,PassThru,JsonBytes
  $capture = $Observation.Capture
  Assert-Record $capture RunId Excluded,Controls,Families
  $same = [StringComparer]::Ordinal
  $excluded = [Collections.Generic.HashSet[string]]::new([string[]]$Plan.ProposedExclusions,$same)
  if ($Observation.ScopeSha256 -cne $Plan.ScopeSha256 -or $Observation.PacketSha256 -cne $Plan.PacketSha256 -or
      $capture.RunId -cne $Plan.Scope.runId -or $capture.Excluded -isnot [string[]] -or
      $capture.Excluded.Length -ne $excluded.Count -or -not $excluded.SetEquals($capture.Excluded) -or
      $capture.Controls -isnot [Collections.IDictionary] -or $capture.Controls.psbase.Count -ne $Plan.Proposed.Count -or
      $capture.Families -isnot [Collections.IDictionary]) { throw 'review.capture' }
  foreach ($id in $capture.Controls.psbase.Keys) {
    if (-not $Plan.Proposed.ContainsKey($id)) { throw "review.unknown/$id" }
    $expected = $Plan.Proposed[$id]
    $actual = $capture.Controls[$id]
    Assert-Record $actual @() $expected.Keys
    foreach ($field in $expected.Keys) {
      if (-not [object]::Equals($expected[$field], $actual[$field])) { throw "review.plan/$id/$field" }
    }
  }

  $typed = $Observation.PassThru
  # Use the unchanged CAJ shape, row health and pilot checks on both projections.
  # As in the runner, the JSON must be the exact pinned depth-5 export.
  $json = (ConvertTo-Json -InputObject $typed -Depth 5 -WarningAction SilentlyContinue) + "`n"
  if ($Observation.JsonBytes -isnot [byte[]] -or
      (Get-ByteHash $Observation.JsonBytes) -cne (Get-ByteHash ([Text.Encoding]::UTF8.GetBytes($json)))) { throw 'review.json' }
  $decoded = ConvertFrom-Json -InputObject $json -DateKind Utc
  foreach ($result in $typed,$decoded) {
    & $Gate {
      param($value,$scope)
      $counts = Get-Maester300ResultCounts -Result $value -RunId $scope.runId -ExpectedTenantIds @($scope.tenantId)
      if ($counts.ErrorCount -or $counts.InvestigateCount -or
          ($value.Result -ceq 'Failed') -ne ($counts.FailedCount -gt 0)) { throw 'review.result' }
      $selection = $value.Selection
      if (-not [object]::Equals($selection.BuiltIn,'All') -or $selection.ExcludeTag -isnot [array] -or
          $selection.ExcludeTag.Length -ne 3 -or -not [object]::Equals($selection.ExcludeTag[0],'Preview') -or
          -not [object]::Equals($selection.ExcludeTag[1],'LongRunning') -or
          -not [object]::Equals($selection.ExcludeTag[2],'AD')) {
        throw 'review.filters'
      }
      foreach ($field in 'UnknownIds','Superseded','IncludeTag') {
        if ($selection.$field -isnot [array] -or $selection.$field.Length) { throw 'review.filters' }
      }
      $folder = $value.OutputFiles.OutputFolder
      if ($folder -isnot [string] -or -not $folder.StartsWith('/')) { throw 'review.folder' }
      Assert-Maester300PilotRow -Rows $value.Tests -File "$folder/profile/Custom/Pilot.Tests.ps1"
      Assert-Maester300PilotFile "$folder/profile/Custom/Pilot.Tests.ps1"
      foreach ($row in $value.Tests) { Assert-Maester300RowHealth $row }
    } $result $Plan.Scope
  }

  $pending = [Collections.Generic.Dictionary[string,object]]::new($same)
  foreach ($row in $typed.Tests) {
    if ($row.Format -ceq 'Native') { $pending.Add($row.Id,$row) }
    elseif ($null -ne $row.ReasonCode) { throw 'review.pilot' }
  }
  $families = [Collections.Generic.HashSet[string]]::new([string[]]@($capture.Families.psbase.Keys),$same)
  foreach ($id in $Plan.Proposed.Keys) {
    $item = $Plan.Proposed[$id]
    $ids = @($id)
    $empty = $false
    $parent = if ($item.InstanceSource) { $id }
    if ($parent -and $item.Disposition -ceq 'Run') {
      if (-not $families.Remove($id)) { throw "review.family/$id" }
      $family = $capture.Families[$id]
      Assert-Record $family @() Ids,Empty,Complete
      if (-not [object]::Equals($family.Complete,$true) -or $family.Empty -isnot [bool] -or
          $family.Ids -isnot [string[]] -or $family.Empty -ne ($family.Ids.Length -eq 0)) { throw "review.family/$id" }
      $empty = $family.Empty
      if (-not $empty) {
        $ids = $family.Ids
        foreach ($child in $ids) {
          if (-not $child.StartsWith("$id.", [StringComparison]::Ordinal) -or
              $child.Substring($id.Length + 1) -cnotmatch '\A[A-Za-z0-9][A-Za-z0-9._-]{0,127}\z') {
            throw "review.instance/$id"
          }
        }
      }
    }
    foreach ($key in $ids) {
      $row = $null
      if (-not $pending.Remove($key,[ref]$row)) { throw "review.missing/$key" }
      $instance = if ($parent -and -not $empty -and $item.Disposition -ceq 'Run') { $key }
      if (-not [object]::Equals($row.Source,$item.Source) -or -not [object]::Equals($row.ScriptBlockFile,$item.File) -or
          -not [object]::Equals($row.ParentId,$parent) -or -not [object]::Equals($row.InstanceId,$instance)) {
        throw "review.provenance/$key"
      }
      if ($item.Disposition -ceq 'NotRun') {
        if ($row.Result -cne 'NotRun' -or -not $same.Equals($row.ReasonCode,$item.Reason)) { throw "review.omission/$key" }
      } elseif ($empty) {
        if ($row.Result -cne 'Skipped' -or -not $same.Equals($row.ReasonCode,'NoInstances')) { throw "review.empty/$key" }
      } elseif ($row.Result -cnotin 'Passed','Failed') { throw "review.notExecuted/$key" }
    }
  }
  if ($pending.Count -or $families.Count) { throw 'review.extra' }
  $Plan.NativePolicyFailures = @($typed.Tests | Where-Object Result -CEQ 'Failed' | ForEach-Object Id)
}

Export-ModuleMember -Function Get-CajApplicabilityPlan
