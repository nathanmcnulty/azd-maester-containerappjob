#Requires -Version 7.6
param([Parameter(Mandatory)][string]$Modules, [Parameter(Mandatory)][string]$Archive, [Parameter(Mandatory)][string]$Workspace)
if ($MyInvocation.InvocationName -eq '.') { throw 'Use a separate PowerShell process.' }
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$env:PSModulePath = "${Modules}:$PSHOME/Modules"
$env:MAESTER_DISABLE_TELEMETRY = '1'
$env:MAESTER_PACK_HOME = "$Workspace/packs"
Import-Module "$Modules/Maester/3.0.0/Maester.psd1"
$review = Import-Module "$PSScriptRoot/Caj.Applicability.psm1" -PassThru
$catalog = (Get-Content "$Modules/Maester/3.0.0/Maester.TestCatalog.json" -Raw | ConvertFrom-Json).Tests
$options = @{
  Archive=$Archive; Mask=0; TenantId='11111111-1111-4111-8111-111111111111'
  JobResourceId='/subscriptions/22222222-2222-4222-8222-222222222222/resourceGroups/rg-offline/providers/Microsoft.App/jobs/caj-example'
  DeploymentSha256=('a' * 64); RuntimeSha256=('b' * 64); ExecutionName='caj-example-offline'
  RunId='33333333-3333-4333-8333-333333333333'
  SyntheticLicense=[string[]]($catalog.License -split '&' | Sort-Object -Unique)
}

$work = (New-Item -ItemType Directory -Path "$Workspace/packet").FullName
# Extract the pinned literal as data. Do not dot-source or run the job.
$caller = Get-Content -LiteralPath "$PSScriptRoot/../../scripts/Invoke-MaesterContainerJob.ps1" -Raw
$pilot = [regex]::Match($caller, "(?s)Describe 'Container Apps Job pilot'.*?\n\}")
$null = New-Item -ItemType Directory "$Workspace/profile/Custom" -Force
[IO.File]::WriteAllText("$Workspace/profile/Custom/Pilot.Tests.ps1",$pilot.Value)
$packetPath = "$work/decisions.json"
$selected = 'CISA.MS.AAD.5.4','CISA.MS.EXO.17.2','CISA.MS.EXO.2.1'
$unselected = 'CISA.MS.EXO.14.4','CISA.MS.EXO.16.2','CISA.MS.EXO.8.3','MT.1060'
$blocked = [Collections.Generic.List[string]]::new()
function Assert-Blocked($Name, [scriptblock]$Action, $Pattern) {
  try { $null = & $Action }
  catch {
    if ($_.Exception.Message -notlike $Pattern) { throw }
    $blocked.Add($Name)
    Write-Output "BLOCKED $Name"
    return
  }
  throw "Accepted $Name"
}

function Write-Record($Path, $Record) {
  [IO.File]::WriteAllText($Path,(ConvertTo-Json -InputObject $Record -Depth 8 -Compress))
  (Get-FileHash -LiteralPath $Path).Hash.ToLowerInvariant()
}

function New-TestPacket($Baseline) {
  $decisions = @(foreach ($id in $selected) {
    $action = if ($id -ceq $selected[2]) { 'Successor' } else { 'Retirement' }
    $target = if ($action -ceq 'Successor') { 'SYNTHETIC.1' } else { 'None' }
    [IO.File]::WriteAllText("$work/$id.proof", "Synthetic proof $id $($Baseline.ScopeSha256)")
    $record = @{
      schema='caj-manual-evidence.v1'; scopeSha256=$Baseline.ScopeSha256; id=$id; disposition=$action
      target=$target; assessor='synthetic-assessor'; artifactRef="proof-$id"
      artifactSha256=(Get-FileHash -LiteralPath "$work/$id.proof").Hash.ToLowerInvariant()
      finding=if ($id -ceq $selected[0]) { 'Gap' } else { 'Met' }
    }
    @{ id=$id; state='Approved'; approvalRef="synthetic-$id"; disposition=$action; target=$target
       evidenceSha256=Write-Record "$work/$id.json" $record }
  })
  # The packet must never mutate the caller's independent expectation.
  $scope = [ordered]@{}
  foreach ($key in $Baseline.Scope.Keys) { $scope[$key] = $Baseline.Scope[$key] }
  @{ schema='caj-owner-decisions.v1'; scope=$scope; owner='synthetic-owner'; decisions=$decisions }
}

function Set-TestPin($Baseline, $Packet) {
  $pins.Clear()
  $pins[$Baseline.ScopeSha256] = @{
    Owner='synthetic-owner'; Digest=Write-Record $packetPath $Packet; Successors=@{ 'CISA.MS.EXO.2.1'='SYNTHETIC.1' }
  }
}

function Sync-Projection($Observation) {
  $value = $Observation.PassThru
  $value.TotalCount = $value.Tests.Count
  foreach ($status in 'Passed','Failed','Skipped','NotRun','Investigate','Error') {
    $value.($status+'Count') = $value.Tests.Where({ $_.Result -ceq $status }).Count
  }
  $Observation.JsonBytes = [Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $value -Depth 5) + "`n")
}

function New-TestObservation($Plan) {
  $capture = @{
    RunId=$Plan.Scope.runId; Excluded=[string[]]$Plan.ProposedExclusions.Clone()
    Controls=[Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    Families=[Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
  }
  $capture.Families['MT.1024'] = @{ Ids=[string[]]@('MT.1024.one','MT.1024.two'); Empty=$false; Complete=$true }
  $capture.Families['MT.1059'] = @{ Ids=[string[]]@(); Empty=$true; Complete=$true }
  $rows = @(foreach ($id in $Plan.Proposed.Keys) {
    $item = $Plan.Proposed[$id]
    $capture.Controls.Add($id,$item.Clone())
    $ids = if ($id -ceq 'MT.1024') { $capture.Families[$id].Ids } else { $id }
    foreach ($key in $ids) {
      $status = if ($item.Disposition -ceq 'NotRun') { 'NotRun' }
        elseif ($id -ceq 'MT.1059') { 'Skipped' }
        elseif ($id -ceq 'MT.1069') { 'Failed' }
        else { 'Passed' }
      [pscustomobject]@{
        Id=$key; Name=$key; Block='synthetic'; Format='Native'; Result=$status; Source=$item.Source
        ScriptBlockFile=$item.File; ErrorRecord=@(); Diagnostics=@(); ReasonDetail=$null
        ParentId=if ($item.InstanceSource) { $id }; InstanceId=if ($key -cne $id) { $key }
        ReasonCode=if ($id -ceq 'MT.1059') { 'NoInstances' } elseif ($status -ceq 'NotRun') { $item.Reason }
      }
    }
  })
  $rows += [pscustomobject]@{
    Id='CAJ.3001'; Name='CAJ.3001: Pinned catalog and report template match Maester 3.0.0'
    Block='synthetic'; Format='Pester'; Result='Passed'; Source='Custom'; ScriptBlockFile="$Workspace/profile/Custom/Pilot.Tests.ps1"
    ParentId=$null; InstanceId=$null; ReasonCode=$null; ReasonDetail=$null; ErrorRecord=@(); Diagnostics=@()
  }
  $services = [ordered]@{ Graph=$true; ActiveDirectory=$false }
  foreach ($service in $Plan.EnabledWorkloads) { $services[$service]=$true }
  $observation = @{
    ScopeSha256=$Plan.ScopeSha256; PacketSha256=$Plan.PacketSha256; Capture=$capture; JsonBytes=$null
    PassThru=[pscustomobject]@{
      SchemaVersion='2.1'; CatalogVersion='3.0.0'; Result='Failed'; EndOfJson='EndOfJson'
      Selection=[pscustomobject]@{
        DryRun=$false; BuiltIn='All'; UnknownIds=@(); Superseded=@()
        IncludeTag=@(); ExcludeTag=@('Preview','LongRunning','AD')
      }
      TenantContext=[pscustomobject]@{ TenantId=$Plan.Scope.tenantId; Services=[pscustomobject]$services }
      PesterConfig=[pscustomobject]@{ Filter=[pscustomobject]@{
        Tag=@(); ExcludeTag=@('Preview','LongRunning','AD'); Line=@(); ExcludeLine=@(); FullName=@()
      } }
      MaesterConfig=[pscustomobject]@{ Selection=[pscustomobject]@{
        BuiltIn='All'; DefaultAction='Run'; IncludePreview=$false; IncludeLongRunning=$false
        Tag=@(); ExcludeTag=@(); TestId=@(); ExcludeTestId=@(); Product=@(); ExcludeProduct=@()
        Feature=@(); Area=@(); Severity=@(); Suite=@(); Pack=@()
      } }
      RunMetadata=[pscustomobject]@{ RunId=$Plan.Scope.runId }
      TenantId=$Plan.Scope.tenantId; ExecutedAt=[datetime]'2026-01-01T00:00:00Z'
      OutputFiles=[pscustomobject]@{ OutputFolder=$Workspace }; Tests=$rows
      TotalCount=0; PassedCount=0; FailedCount=0; ErrorCount=0; SkippedCount=0; NotRunCount=0; InvestigateCount=0
    }
  }
  Sync-Projection $observation
  return $observation
}

Assert-Blocked 'no explicit opt-in' { Get-CajApplicabilityPlan @options } 'review.optIn'
$initial = Get-CajApplicabilityPlan @options -OptIn
$packet = New-TestPacket $initial
$null = Write-Record $packetPath $packet
Assert-Blocked 'self-asserted approval' { Get-CajApplicabilityPlan @options -OptIn -PacketDirectory $work } 'review.unapproved'
# No provider work. Execute just the three audited locked bodies with a local
# result-detail recorder. A real skipped result would still fail the host gate.
& (Get-Module Maester) {
  param($Names)
  function Add-MtTestResultDetail {
    param($SkippedBecause,$SkippedCustomReason)
    if ($SkippedBecause -cne 'Custom' -or $SkippedCustomReason -cnotlike '*deprecated by CISA*') { throw 'Unexpected skip.' }
    $seen.Add($SkippedBecause)
  }
  foreach ($name in $Names) {
    $seen = [Collections.Generic.List[string]]::new()
    $value = & $name
    if ($null -ne $value -or $seen.Count -ne 1) { throw "Unexpected body behavior $name." }
    Write-Output "BODY $name Custom skip and null"
  }
} @($catalog.Where({ $_.Id -cin $selected }).FunctionName)

# Synthetic trust exists only inside this disposable test module instance.
$pins = @{}
& $review {
  param($Table)
  $script:TestRegistry = $Table
  function script:Get-CajOwnerRegistry { $script:TestRegistry }
} $pins

foreach ($mask in 0..7) {
  $options.Mask = $mask
  $base = if ($mask -eq 0) { $initial } else { Get-CajApplicabilityPlan @options -OptIn }
  $expectedExcluded = @(545,524,389,368,523,502,366,345)[$mask]
  $expectedRun = @(313,334,467,488,335,356,490,511)[$mask]
  if ($base.Status -cne 'PendingOwner' -or $base.CoverageClaim -or $null -ne $base.Proposed -or
      $base.BaselineExclusions.Count -ne $expectedExcluded -or ($base.Selected -join ',') -cne ($selected -join ',')) {
    throw 'Unexpected unapproved baseline.'
  }
  $packet = New-TestPacket $base
  Set-TestPin $base $packet
  $plan = Get-CajApplicabilityPlan @options -OptIn -PacketDirectory $work
  $added = @($plan.ProposedExclusions | Where-Object { $_ -cnotin $base.BaselineExclusions })
  if ($added.Count -ne 3 -or $plan.Status -cne 'ProposalOnly' -or $plan.CoverageClaim -or
      $plan.ProposedExclusions.Count -ne $expectedExcluded+3 -or $plan.Decisions.Count -ne 3) { throw 'Proposal mismatch.' }
  foreach ($id in $unselected) {
    if ($base.Baseline[$id].Reason -cne 'ExcludedById' -or $plan.Proposed[$id].Reason -cne 'ExcludedById' -or
        $id -cin $plan.Decisions.Id) { throw "Service-less control changed $id." }
  }
  foreach ($id in $selected) {
    if ($id -cnotin $added -or $plan.Baseline[$id].Disposition -cne 'Run' -or
        $plan.Proposed[$id].Disposition -cne 'NotRun' -or $plan.Proposed[$id].Reason -cne 'ExcludedById') {
      throw "Unexpected change $id."
    }
  }
  foreach ($id in 'EIDSCA.AP08','MT.1038') {
    if ($plan.Proposed[$id].Disposition -cne 'Run') { throw "Conditional control changed $id." }
  }
  if (($plan.Proposed['CIS.M365.8.6.1'].Disposition -ceq 'Run') -ne (($mask -band 6) -eq 6) -or
      ($plan.Proposed['CISA.MS.AAD.4.1'].Disposition -ceq 'Run') -ne [bool]($mask -band 1)) {
    throw 'Unexpected mixed service selection.'
  }
  $runnable = @($plan.Proposed.Values | Where-Object Disposition -CEQ 'Run').Count
  $preview = @($plan.Proposed.Values | Where-Object Reason -CEQ 'Preview').Count
  $long = @($plan.Proposed.Values | Where-Object Reason -CEQ 'LongRunning').Count
  if ($runnable -ne ($expectedRun - 3) -or $preview -ne 40 -or $long -ne $(if ($mask -band 2) { 18 } else { 16 })) {
    throw 'Wrong planner defaults.'
  }
  $obs = New-TestObservation $plan
  $verified = Get-CajApplicabilityPlan @options -OptIn -PacketDirectory $work -Observation $obs
  if ($verified.Status -cne 'ObservationConsistent' -or $verified.CoverageClaim -or
      $verified.Decisions[0].Finding -cne 'Gap' -or ($verified.NativePolicyFailures -join ',') -cne 'MT.1069') {
    throw 'Lost manual gap, policy failure or review boundary.'
  }
  Write-Output "PASS mask=$mask controls=914 excluded=$expectedExcluded->$($plan.ProposedExclusions.Count) Run=$expectedRun->$runnable Preview=$preview LongRunning=$long delta=3 syntheticRows=$($obs.PassThru.TotalCount) CoverageClaim=false"
}
# The last mask has every optional workload, including mixed-service controls.
# Replay against altered caller expectations, without changing the trust table.
$changes = [ordered]@{
  TenantId='44444444-4444-4444-8444-444444444444'
  JobResourceId=$options.JobResourceId.Replace('caj-example','caj-other')
  ExecutionName='caj-example-other'; DeploymentSha256=('d'*64); RuntimeSha256=('e'*64)
  Mask=3; RunId='55555555-5555-4555-8555-555555555555'
}
foreach ($key in $changes.Keys) {
  $changed = $options.Clone()
  $changed[$key] = $changes[$key]
  Assert-Blocked "replay $key" { Get-CajApplicabilityPlan @changed -OptIn -PacketDirectory $work } 'review.unapproved'
}
$changed = $options.Clone()
$changed.SyntheticLicense = @()
Assert-Blocked 'missing license' { Get-CajApplicabilityPlan @changed -OptIn -PacketDirectory $work } 'review.blocked/*/LicenseNotFound'
$changed = $options.Clone()
$changed.Archive = $packetPath
Assert-Blocked 'substitute archive' { Get-CajApplicabilityPlan @changed -OptIn -PacketDirectory $work } 'review.package'
$changed = $options.Clone()
$changed.TenantId = [guid]::Empty.ToString()
Assert-Blocked 'zero tenant' { Get-CajApplicabilityPlan @changed -OptIn } 'review.id'
$changed = $options.Clone()
$changed.JobResourceId = $options.JobResourceId.Replace('Microsoft.App/jobs','Microsoft.Web/sites')
Assert-Blocked 'other host resource' { Get-CajApplicabilityPlan @changed -OptIn } 'review.job'
Assert-Blocked 'untrusted observation' { Get-CajApplicabilityPlan @options -OptIn -Observation $obs } 'review.unapproved'

# Exercise strict record parsing even when the simulated registry pins the
# contradictory packet. A valid digest alone cannot authorize invalid content.
function Test-Packet($Name, [scriptblock]$Edit, $Pattern) {
  $p = New-TestPacket $base
  & $Edit $p
  Set-TestPin $base $p
  Assert-Blocked $Name { Get-CajApplicabilityPlan @options -OptIn -PacketDirectory $work } $Pattern
}
Test-Packet 'wrong owner' { param($p) $p.owner='different-owner' } 'review.packet'
Test-Packet 'Function approval' { param($p) $p.schema='owner-decisions.v1' } 'review.packet'
Test-Packet 'wrong packet scope' { param($p) $p.scope.tenantId=$changes.TenantId } 'review.scope/tenantId'
Test-Packet 'wrong packet mask' { param($p) $p.scope.workloadMask='0' } 'review.scope/workloadMask'
Test-Packet 'wrong packet package' { param($p) $p.scope.packageSha256='a'*64 } 'review.scope/packageSha256'
Test-Packet 'wrong source revision' { param($p) $p.scope.revision='b'*40 } 'review.scope/revision'
Test-Packet 'wrong gate' { param($p) $p.scope.gateSha256='a'*64 } 'review.scope/gateSha256'
Test-Packet 'wrong profile' { param($p) $p.scope.profileSha256='a'*64 } 'review.scope/profileSha256'
Test-Packet 'unknown field' { param($p) $p.trusted=$true } 'review.fields'
Test-Packet 'approval as array' { param($p) $p.decisions[0].state=@('Approved') } 'review.scalar'
Test-Packet 'no explicit decision' { param($p) $p.decisions[0].state='Pending' } 'review.decision/*'
Test-Packet 'missing decision' { param($p) $p.decisions=@($p.decisions[1..2]) } 'review.packet'
Test-Packet 'repeated decision' { param($p) $p.decisions[1]=$p.decisions[0] } 'review.decision/*'
Test-Packet 'service-less substitution' { param($p) $p.decisions[0].id='CISA.MS.EXO.14.4' } 'review.decision/*'
Test-Packet 'conditional substitution' { param($p) $p.decisions[0].id='EIDSCA.AP08' } 'review.decision/*'
Test-Packet 'wildcard' { param($p) $p.decisions[0].id='CISA.*' } 'review.scalar'
Test-Packet 'manual waiver' { param($p) $p.decisions[0].disposition='Manual' } 'review.decision/*'
Test-Packet 'retirement with target' { param($p) $p.decisions[0].target='Bogus' } 'review.retirement/*'
Test-Packet 'unmapped successor' { param($p) $p.decisions[2].target='Other.1' } 'review.successor/*'
Test-Packet 'reused approval' { param($p) $p.decisions[1].approvalRef=$p.decisions[0].approvalRef } 'review.decision/*'
Test-Packet 'digest drift' { param($p) $p.decisions[0].evidenceSha256='0'*64 } 'review.digest'
[IO.File]::AppendAllText($packetPath,' ')
Assert-Blocked 'post-pin change' { Get-CajApplicabilityPlan @options -OptIn -PacketDirectory $work } 'review.digest'
$packet = New-TestPacket $base
Set-TestPin $base $packet
$text = [IO.File]::ReadAllText($packetPath)
[IO.File]::WriteAllText($packetPath,'{"owner":"other",' + $text.Substring(1))
$pins[$base.ScopeSha256].Digest = (Get-FileHash $packetPath).Hash.ToLowerInvariant()
Assert-Blocked 'duplicate packet field' { Get-CajApplicabilityPlan @options -OptIn -PacketDirectory $work } '*duplicate*'

function Test-ManualProof($Name, [scriptblock]$Edit) {
  $p = New-TestPacket $base
  $file = "$work/$($selected[1]).json"
  $record = Get-Content $file -Raw | ConvertFrom-Json -AsHashtable
  & $Edit $record
  $p.decisions[1].evidenceSha256 = Write-Record $file $record
  Set-TestPin $base $p
  Assert-Blocked $Name { Get-CajApplicabilityPlan @options -OptIn -PacketDirectory $work } 'review.evidence/*'
}
Test-ManualProof 'wrong evidence scope' { param($r) $r.scopeSha256='0'*64 }
Test-ManualProof 'wrong evidence target' { param($r) $r.target='Other.1' }
Test-ManualProof 'owner as assessor' { param($r) $r.assessor='SYNTHETIC-OWNER' }
Test-ManualProof 'unknown finding' { param($r) $r.finding='Exempt' }
Test-ManualProof 'reused artifact reference' { param($r) $r.artifactRef="proof-$($selected[0])" }
Test-ManualProof 'reused proof' {
  param($r)
  Copy-Item "$work/$($selected[0]).proof" "$work/$($selected[1]).proof" -Force
  $r.artifactSha256 = (Get-FileHash "$work/$($selected[1]).proof").Hash.ToLowerInvariant()
}
$packet = New-TestPacket $base
Set-TestPin $base $packet
$proof = "$work/$($selected[0]).proof"
[IO.File]::AppendAllText($proof,'wrong')
Assert-Blocked 'altered proof' { Get-CajApplicabilityPlan @options -OptIn -PacketDirectory $work } 'review.digest'
[IO.File]::WriteAllBytes($proof,[byte[]]@())
Assert-Blocked 'empty proof' { Get-CajApplicabilityPlan @options -OptIn -PacketDirectory $work } 'review.file'
Remove-Item -LiteralPath $proof
Assert-Blocked 'missing proof' { Get-CajApplicabilityPlan @options -OptIn -PacketDirectory $work } '*Cannot find path*'
$packet = New-TestPacket $base
Set-TestPin $base $packet

# Use the public entry point for the conditional skip and all positive cases.
$gate = Import-Module "$PSScriptRoot/../../scripts/Maester.AssessmentEvidence.psm1" -PassThru
Assert-Blocked 'runtime rejects proposed ID exclusions' {
  & $gate {
    param($o,$p,$folder)
    $capture = $o.Capture.Clone()
    $capture.RequestedIds = $capture.Excluded
    $capture.Defaults = @{
      Connected=$false; Tags=@('Preview','LongRunning','AD'); Automatic=@('Preview','LongRunning','AD')
      ExcludedIds=$capture.Excluded
    }
    Get-Maester300Coverage $o.PassThru.Tests $p.EnabledWorkloads $capture $p.Scope.runId $folder
  } $obs $plan $Workspace
} 'assessment.nativePlanMismatch'

function Get-Row($Sample,$Id) {
  $match = $Sample.PassThru.Tests.Where({ $_.Id -ceq $Id })
  if ($match.Count -ne 1) { throw "Unexpected fixture $Id" }
  $match[0]
}
$sample = New-TestObservation $plan
$row = Get-Row $sample 'EIDSCA.AP08'
$row.Result = 'Skipped'
$row.ReasonCode = 'TestSkipped'
Sync-Projection $sample
$sample.PacketSha256 = $pins[$base.ScopeSha256].Digest
Assert-Blocked 'conditional consent skip' {
  Get-CajApplicabilityPlan @options -OptIn -PacketDirectory $work -Observation $sample
} 'review.notExecuted/EIDSCA.AP08'

# Reuse the verified mask-7 plan only for focused unit mutations.
function Test-Drift($Name, [scriptblock]$Edit, $Pattern, [switch]$NoSync) {
  $o = New-TestObservation $plan
  & $Edit $o
  if (-not $NoSync) { Sync-Projection $o }
  Assert-Blocked $Name {
    & $review { param($hostGate,$p,$sample) Assert-CajObservation $hostGate $p $sample } $gate $plan $o
  } $Pattern
}
Test-Drift 'wrong capture scope' { param($o) $o.ScopeSha256='0'*64 } 'review.capture'
Test-Drift 'wrong packet pin' { param($o) $o.PacketSha256='0'*64 } 'review.capture'
Test-Drift 'wrong capture run' { param($o) $o.Capture.RunId=$changes.RunId } 'review.capture'
Test-Drift 'extra exclusion' { param($o) $o.Capture.Excluded=[string[]]($o.Capture.Excluded + 'MT.1068') } 'review.capture'
Test-Drift 'control omitted' { param($o) $null=$o.Capture.Controls.Remove('MT.1068') } 'review.capture'
Test-Drift 'exact name override' { param($o) $o.Capture.Controls['MT.1068'].ExactlyNamed=$true } 'review.plan/*'
Test-Drift 'changed plan reason' { param($o) $o.Capture.Controls[$selected[0]].Reason='Disabled' } 'review.plan/*'
Test-Drift 'JSON only drift' { param($o) $o.JsonBytes[0]=0 } 'review.json' -NoSync
Test-Drift 'typed projection drift' { param($o) $o.PassThru.FailedCount=0 } 'review.json' -NoSync
Test-Drift 'wrong tenant' { param($o) $o.PassThru.TenantId=$changes.TenantId } 'assessment.v3.tenantMismatch'
Test-Drift 'wrong run' { param($o) $o.PassThru.RunMetadata.RunId=$changes.RunId } 'assessment.v3.invalidMetadata'
Test-Drift 'dry run' { param($o) $o.PassThru.Selection.DryRun=$true } 'assessment.v3.invalidMetadata'
Test-Drift 'additional filter' { param($o) $o.PassThru.Selection.IncludeTag=@('Azure') } 'assessment.v3.selection'
Test-Drift 'unapproved AD context' { param($o) $o.PassThru.TenantContext.Services.ActiveDirectory=$true } 'assessment.v3.selection'
Test-Drift 'lost defaults' { param($o) $o.PassThru.Selection.ExcludeTag=@() } 'assessment.v3.defaultTags'
Test-Drift 'hidden failure' { param($o) $o.PassThru.Result='Passed' } 'review.result'
Test-Drift 'three Investigate rows' {
  param($o)
  foreach ($id in $selected) { (Get-Row $o $id).Result='Investigate' }
} 'review.result'
Test-Drift 'spoofed pilot' { param($o) (Get-Row $o 'CAJ.3001').Name='Other' } 'assessment.pesterMembershipMismatch'
Test-Drift 'operational error' { param($o) (Get-Row $o 'MT.1069').Diagnostics=@('ERROR: synthetic') } 'assessment.v3.invalidNativeDiagnostics'
Test-Drift 'conditional PS skip' { param($o) (Get-Row $o 'MT.1038').Result='Skipped' } 'review.notExecuted/*'
Test-Drift 'core not run' { param($o) (Get-Row $o 'MT.1068').Result='NotRun' } 'review.notExecuted/*'
Test-Drift 'mixed workload skipped' { param($o) (Get-Row $o 'CIS.M365.8.6.1').Result='Skipped' } 'review.notExecuted/*'
Test-Drift 'invented pass' {
  param($o)
  $row = Get-Row $o $selected[0]
  $row.Result='Passed'
  $row.ReasonCode=$null
} 'review.omission/*'
Test-Drift 'deprecated skip' { param($o) (Get-Row $o $selected[1]).Result='Skipped' } 'review.omission/*'
Test-Drift 'wrong omission' { param($o) (Get-Row $o $selected[2]).ReasonCode='Preview' } 'review.omission/*'
Test-Drift 'wrong file' { param($o) (Get-Row $o 'MT.1068').ScriptBlockFile='other' } 'review.provenance/*'
Test-Drift 'family omitted' { param($o) $null=$o.Capture.Families.Remove('MT.1024') } 'review.family/*'
Test-Drift 'partial family' { param($o) $o.Capture.Families['MT.1024'].Complete=$false } 'review.family/*'
Test-Drift 'unseen child' { param($o) $o.Capture.Families['MT.1024'].Ids=[string[]]@('MT.1024.one','MT.1024.two','MT.1024.three') } 'review.missing/*'
Test-Drift 'unreported expansion' { param($o) $o.Capture.Families['MT.1024'].Ids=[string[]]@('MT.1024.one') } 'review.extra'
Test-Drift 'unrelated child' { param($o) $o.Capture.Families['MT.1024'].Ids[0]='MT.1059.one' } 'review.instance/*'
Test-Drift 'wrong parent' { param($o) (Get-Row $o 'MT.1024.one').ParentId='MT.1059' } 'review.provenance/*'
Test-Drift 'false no instances' { param($o) (Get-Row $o 'MT.1059').ReasonCode='TestSkipped' } 'review.empty/*'
Write-Output "PASS blocked=$($blocked.Count) masks=8 syntheticGap=CISA.MS.AAD.5.4 nativeFailure=MT.1069 CoverageClaim=false"
Write-Output "Selected only $($selected -join ','). No repository approvals."
