param([string]$TestPath, [string]$ResultPath, [int]$MemberCount, [int]$EmergencyCount, [switch]$FilterMemberToOne, [ValidateSet('None','Malformed','Denied')][string]$EmergencyFailure = 'None', [switch]$ProbeStrictPlan)
$ErrorActionPreference = 'Stop'
Import-Module Pester -RequiredVersion 6.2.0 -ErrorAction Stop
$global:whatIfFixtureUsers = @{
  Member = @(for ($i=0; $i -lt $MemberCount; $i++) { @{id="member-$i";userPrincipalName="member-$i@example.invalid"} })
  Admin = @()
  EmergencyAccess = @(for ($i=0; $i -lt $EmergencyCount; $i++) { @{id="emergency-$i";userPrincipalName="emergency-$i@example.invalid"} })
}
if ($FilterMemberToOne) {
  $global:whatIfFixtureUsers.Member = @(@{id='emergency-0';userPrincipalName='emergency-0@example.invalid'}, @{id='member-0';userPrincipalName='member-0@example.invalid'})
}
$global:whatIfFixtureCalls = [Collections.Generic.List[object]]::new()
function global:Get-MtLicenseInformation { param($Product) 'P1' }
$global:whatIfEmergencyFailure = $EmergencyFailure
function global:Get-MtUser {
  [CmdletBinding()]
  param($Count,$UserType)
  if ($UserType -ceq 'EmergencyAccess') {
    if ($global:whatIfEmergencyFailure -ceq 'Malformed') { return @{ userPrincipalName='missing-id@example.invalid' } }
    if ($global:whatIfEmergencyFailure -ceq 'Denied') { Write-Error 'fixture.requiredAccessDenied'; return }
  }
  $global:whatIfFixtureUsers[$UserType]
}
function global:Test-MtCaWIFBlockLegacyAuthentication {
  param($UserId)
  $global:whatIfFixtureCalls.Add(@{operation='legacy';userId=$UserId}); $true
}
function global:Test-MtConditionalAccessWhatIf {
  param($UserId,$IncludeApplications,$ClientAppType)
  $global:whatIfFixtureCalls.Add(@{operation='emergency';userId=$UserId;application=$IncludeApplications;client=$ClientAppType})
}
$strictPlan = $null
if ($ProbeStrictPlan -and $EmergencyFailure -ceq 'None') {
  $tokens = $null; $parseErrors = $null
  $ast = [Management.Automation.Language.Parser]::ParseFile($TestPath, [ref]$tokens, [ref]$parseErrors)
  if ($parseErrors) { throw 'Fixture test could not be parsed.' }
  $beforeDiscovery = $ast.Find({
    param($node)
    $node -is [Management.Automation.Language.CommandAst] -and $node.GetCommandName() -eq 'BeforeDiscovery'
  }, $true).CommandElements[1].ScriptBlock.Extent.Text
  $run = 'Set-StrictMode -Version Latest' + "`n" + $beforeDiscovery.Substring(1, $beforeDiscovery.Length - 2) + "`n" + '$EntraIDPlan'
  $strictPlan = & ([scriptblock]::Create($run))
}
$config=New-PesterConfiguration
$config.Run.Path=$TestPath;$config.Run.PassThru=$true;$config.Output.Verbosity='None'
$result=Invoke-Pester -Configuration $config
@{strictPlan=$strictPlan;passed=$result.PassedCount;failed=$result.FailedCount;skipped=$result.SkippedCount;containerErrors=$result.FailedContainersCount;containerMessages=@($result.Containers.ErrorRecord|ForEach-Object {$_.Exception.Message});blockErrors=$result.FailedBlocksCount;total=$result.TotalCount;names=@($result.Tests|ForEach-Object Name);calls=@($global:whatIfFixtureCalls.ToArray());failures=@($result.Tests|Where-Object Result -eq Failed|ForEach-Object {@{name=$_.Name;messages=@($_.ErrorRecord|ForEach-Object {$_.Exception.Message})}})}|
  ConvertTo-Json -Depth 10|Set-Content -LiteralPath $ResultPath -Encoding utf8NoBOM
