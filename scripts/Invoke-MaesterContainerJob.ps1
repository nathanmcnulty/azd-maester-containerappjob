#Requires -Version 7.6
# Invoke-MaesterContainerJob.ps1
# Runner script for the Container App Job. Non-ACR execution uses the verified private runtime bundle;
# ACR execution uses the runner packaged under /opt/maester in the image.
# Reads configuration from environment variables set on the Container App Job.

[CmdletBinding()]
param(
  [switch]$ValidateRuntimeOnly,
  [switch]$EnableMaester300Evidence,
  [switch]$EnableCaddyViewerProjection,
  [string]$CaddyViewerTenantId,
  [string]$CaddyViewerEnvironment,
  [switch]$EnableCustomTests,
  [string]$CustomPackageRoot,
  [string]$CustomManifestSha256,
  [switch]$EnableApprovedDrift,
  [string]$DriftInputRoot,
  [string]$DriftExpectedBaselineManifestSha256,
  [string]$DriftExpectedCurrentManifestSha256,
  [string]$DriftExpectedTenantId,
  [string]$DriftEnvironment,
  [string]$DriftRunId,
  [string]$DriftProducerId,
  [string]$DriftProducerRevision,
  [ValidateRange(1, 60)][int]$DriftMaxAgeMinutes = 30
)

# Defense in depth for direct invocation, before modules or Azure authentication.
if (-not $IsLinux -or [System.Runtime.InteropServices.RuntimeInformation]::ProcessArchitecture -ne 'X64' -or [Environment]::Version.Major -ne 10) {
  throw 'The Maester runner requires PowerShell 7.6+ / .NET 10 on Linux x64.'
}

# Use 'Continue' globally so that test framework errors (Pester/Maester) do not
# abort the script. Critical sections use explicit -ErrorAction Stop instead.
$ErrorActionPreference = 'Continue'
$ConfirmPreference = 'None'

if ($EnableCustomTests) {
  if ($ValidateRuntimeOnly -or $EnableApprovedDrift -or -not $CustomPackageRoot -or -not $CustomManifestSha256) {
    throw 'custom.invalidRunnerOptions'
  }
}
elseif ($PSBoundParameters.ContainsKey('CustomPackageRoot') -or $PSBoundParameters.ContainsKey('CustomManifestSha256')) {
  throw 'custom.explicitEnablementRequired'
}

function ConvertTo-BoolOrDefault {
  param(
    [Parameter(Mandatory = $false)]
    [string]$Value,
    [Parameter(Mandatory = $true)]
    [bool]$Default
  )

  if ([string]::IsNullOrWhiteSpace($Value)) {
    return $Default
  }

  switch ($Value.Trim().ToLower()) {
    'true' { return $true }
    'false' { return $false }
    default { return $Default }
  }
}

function Assert-ApprovedDriftCliOptions {
  param(
    [Parameter(Mandatory)][bool]$Enabled,
    [Parameter(Mandatory)][System.Collections.IDictionary]$BoundParameters,
    [string]$InputRoot,
    [string]$ExpectedBaselineManifestSha256,
    [string]$ExpectedCurrentManifestSha256,
    [string]$ExpectedTenantId,
    [string]$Environment,
    [string]$RunId,
    [string]$ProducerId,
    [string]$ProducerRevision,
    [string]$StorageAccountName,
    [string]$MailRecipient,
    [string]$WebAppName
  )
  $driftParameterNames = @(
    'DriftInputRoot', 'DriftExpectedBaselineManifestSha256', 'DriftExpectedCurrentManifestSha256', 'DriftExpectedTenantId',
    'DriftEnvironment', 'DriftRunId', 'DriftProducerId', 'DriftProducerRevision',
    'DriftMaxAgeMinutes'
  )
  if (-not $Enabled) {
    foreach ($name in $driftParameterNames) {
      if ($BoundParameters.ContainsKey($name)) { throw 'drift.optionsRequireEnablement' }
    }
    return
  }
  foreach ($value in @($InputRoot, $ExpectedBaselineManifestSha256, $ExpectedCurrentManifestSha256, $ExpectedTenantId, $Environment, $RunId, $ProducerId, $ProducerRevision)) {
    if ([string]::IsNullOrWhiteSpace($value)) { throw 'drift.optionsIncomplete' }
  }
  if ($ExpectedBaselineManifestSha256 -cnotmatch '^[0-9a-f]{64}\z' -or
      $ExpectedCurrentManifestSha256 -cnotmatch '^[0-9a-f]{64}\z' -or $ProducerRevision -cnotmatch '^[0-9a-f]{40}\z') {
    throw 'drift.optionsInvalid'
  }
  if (-not [string]::IsNullOrWhiteSpace($MailRecipient) -or -not [string]::IsNullOrWhiteSpace($WebAppName)) {
    throw 'drift.publishingAudienceUnsupported'
  }
  if ([string]::IsNullOrWhiteSpace($StorageAccountName)) { throw 'drift.storageDestinationRequired' }
}

function Remove-ApprovedDriftRunRoot {
  if (-not $EnableApprovedDrift -or $null -eq $approvedDriftRun) { return }
  Remove-DriftOwnedDirectory -Path $approvedDriftRun.Root -Parent $approvedDriftRun.Parent -LeafPattern ('^' + [regex]::Escape($approvedDriftRun.Leaf) + '\z')
}

function Get-PlainToken {
  param([Parameter(Mandatory = $true)][string]$ResourceUrl)

  $tokenResponse = Get-AzAccessToken -ResourceUrl $ResourceUrl -AsSecureString
  $ssPtr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($tokenResponse.Token)
  try { return [System.Runtime.InteropServices.Marshal]::PtrToStringBSTR($ssPtr) }
  finally { [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ssPtr) }
}

function New-MaesterMailDispatchClaim {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][ValidatePattern('^[a-z0-9]{3,24}\z')][string]$AccountName,
    [Parameter(Mandatory)][ValidatePattern('^[a-z0-9][a-z0-9-]{0,127}\z')][string]$ExecutionName
  )

  $uri = "https://$AccountName.blob.core.windows.net/latest/mail-dispatch/container-app-job/$ExecutionName.json"
  try {
    $token = Get-PlainToken -ResourceUrl 'https://storage.azure.com/'
    if ($token -isnot [string] -or [string]::IsNullOrWhiteSpace($token)) { throw 'assessment.mailClaimTokenUnavailable' }
    $headers = @{
      'Authorization' = "Bearer $token"
      'If-None-Match' = '*'
      'x-ms-blob-type' = 'BlockBlob'
      'x-ms-version' = '2021-12-02'
      'x-ms-date' = [DateTime]::UtcNow.ToString('R', [Globalization.CultureInfo]::InvariantCulture)
    }
    $response = Invoke-WebRequest -Method Put -Uri $uri -Headers $headers -ContentType 'application/json' `
      -Body '{"schemaVersion":1,"kind":"maester-mail-dispatch-claim"}' -SkipHttpErrorCheck `
      -MaximumRedirection 0 -MaximumRetryCount 0 -ConnectionTimeoutSeconds 30 -OperationTimeoutSeconds 30 -ErrorAction Stop
  } catch {
    throw 'assessment.mailClaimUnverified'
  }
  if ($response.StatusCode -isnot [int]) { throw 'assessment.mailClaimUnverified' }
  if ($response.StatusCode -eq 201) { return }
  $codes = @(if ($response.Headers -is [Collections.IDictionary]) { $response.Headers['x-ms-error-code'] })
  if ($codes.Count -eq 1 -and $codes[0] -is [string] -and (
      ($response.StatusCode -eq 412 -and $codes[0] -cin 'ConditionNotMet','TargetConditionNotMet') -or
      ($response.StatusCode -eq 409 -and $codes[0] -ceq 'BlobAlreadyExists')
  )) {
    throw 'assessment.mailClaimAlreadyExists'
  }
  throw 'assessment.mailClaimUnverified'
}

function Set-BlobContent {
  [CmdletBinding(DefaultParameterSetName = 'File')]
  param(
    [Parameter(Mandatory = $true)][string]$AccountName,
    [Parameter(Mandatory = $true)][string]$Container,
    [Parameter(Mandatory = $true)][string]$BlobName,
    [Parameter(Mandatory, ParameterSetName = 'File')][string]$SourcePath,
    [Parameter(Mandatory, ParameterSetName = 'Bytes')][byte[]]$SourceBytes,
    [Parameter(Mandatory = $true)][string]$StorageToken,
    [Parameter(Mandatory = $true)][string]$ContentType,
    [string]$AccessTier = 'Cool',
    [switch]$CreateOnly,
    [string]$ContentEncoding
  )

  $uri = "https://$AccountName.blob.core.windows.net/$Container/$BlobName"
  $headers = @{
    'Authorization'  = "Bearer $StorageToken"
    'x-ms-version'   = '2021-12-02'
    'x-ms-date'      = [datetime]::UtcNow.ToString('R', [Globalization.CultureInfo]::InvariantCulture)
    'x-ms-blob-type' = 'BlockBlob'
    'x-ms-access-tier' = $AccessTier
  }

  if (-not [string]::IsNullOrWhiteSpace($ContentEncoding)) {
    $headers['x-ms-blob-content-encoding'] = $ContentEncoding
  }

  if ($CreateOnly) { $headers['If-None-Match'] = '*' }

  $content = if ($PSCmdlet.ParameterSetName -eq 'Bytes') { @{ Body = $SourceBytes } } else { @{ InFile = $SourcePath } }
  Invoke-RestMethod -Method Put -Uri $uri -Headers $headers @content -ContentType $ContentType -ErrorAction Stop | Out-Null
}

function Compress-GzipFile {
  [CmdletBinding(DefaultParameterSetName = 'File')]
  param(
    [Parameter(Mandatory, ParameterSetName = 'File')][string]$SourcePath,
    [Parameter(Mandatory, ParameterSetName = 'Bytes')][byte[]]$SourceBytes,
    [Parameter(Mandatory = $true)][string]$OutputPath
  )

  $inputStream = if ($PSCmdlet.ParameterSetName -eq 'Bytes') {
    [System.IO.MemoryStream]::new($SourceBytes, $false)
  } else {
    [System.IO.File]::OpenRead($SourcePath)
  }
  try {
    $outputStream = [System.IO.File]::Create($OutputPath)
    try {
      $gzipStream = [System.IO.Compression.GzipStream]::new($outputStream, [System.IO.Compression.CompressionMode]::Compress)
      try {
        $inputStream.CopyTo($gzipStream)
      }
      finally {
        $gzipStream.Dispose()
      }
    }
    finally {
      $outputStream.Dispose()
    }
  }
  finally {
    $inputStream.Dispose()
  }
}

function Publish-WebAppContent {
  [CmdletBinding(DefaultParameterSetName = 'File')]
  param(
    [Parameter(Mandatory = $true)][string]$AppName,
    [Parameter(Mandatory = $true)][string]$AppResourceGroupName,
    [Parameter(Mandatory, ParameterSetName = 'File')][string]$SourcePath,
    [Parameter(Mandatory, ParameterSetName = 'Bytes')][byte[]]$SourceBytes
  )

  # Use ARM bearer token for Kudu VFS API (works with SCM basic auth disabled)
  $armToken = Get-PlainToken -ResourceUrl 'https://management.azure.com/'
  $kuduHeaders = @{
    'Authorization' = "Bearer $armToken"
    'If-Match'      = '*'
  }

  $kuduUri = "https://$AppName.scm.azurewebsites.net/api/vfs/site/wwwroot/index.html"
  $content = if ($PSCmdlet.ParameterSetName -eq 'Bytes') { @{ Body = $SourceBytes } } else { @{ InFile = $SourcePath } }
  Invoke-RestMethod -Method Put -Uri $kuduUri -Headers $kuduHeaders @content -ContentType 'text/html' -ErrorAction Stop | Out-Null

  Write-Output "Published latest report to Web App '$AppName' as index.html"
}

# ──────────────────────────────────────────────
# Require the exact modules installed from the immutable bundle or ACR image.
# ──────────────────────────────────────────────

Write-Output "Starting Maester container job at $(Get-Date -Format 'u')"

$lockPath = Join-Path $PSScriptRoot 'runtime-packages.lock.json'
$packageLock = Get-Content -LiteralPath $lockPath -Raw -ErrorAction Stop | ConvertFrom-Json
$moduleVersions = @{}
foreach ($package in $packageLock.packages) { $moduleVersions[[string]$package.name] = [string]$package.version }
$requiredModules = @('Az.Accounts', 'Microsoft.Graph.Authentication', 'Pester', 'Maester', 'DnsClient-PS')

if ($EnableMaester300Evidence) {
  if (-not [StringComparer]::Ordinal.Equals($PSVersionTable.PSVersion.ToString(), '7.6.6')) {
    throw 'assessment.v3.candidateEngineRequired'
  }
  if ($EnableCustomTests -or $EnableApprovedDrift -or -not [string]::IsNullOrWhiteSpace($env:MAIL_RECIPIENT)) {
    throw 'assessment.v3.incompatibleOptions'
  }
  $candidatePin = @($packageLock.packages | Where-Object name -CEQ 'Maester')
  if ($candidatePin.Count -ne 1 -or $candidatePin[0].version -isnot [string] -or
      -not [StringComparer]::Ordinal.Equals($candidatePin[0].version, '3.0.0') -or
      $candidatePin[0].sha256 -isnot [string] -or
      -not [StringComparer]::Ordinal.Equals($candidatePin[0].sha256, '56803C2BFE4091DD25F9A3E2BE5B946805DDC8794D08C24C9835B096EF663C10')) {
    throw 'assessment.v3.candidateLockRequired'
  }
}
if ($moduleVersions['Maester'] -cne '3.0.0') { throw 'assessment.maester300Required' }
# Read config from environment variables
$StorageAccountName = $env:STORAGE_ACCOUNT_NAME
$includeExchange = ConvertTo-BoolOrDefault -Value $env:INCLUDE_EXCHANGE -Default $false
$includeTeams = ConvertTo-BoolOrDefault -Value $env:INCLUDE_TEAMS -Default $false
$includeAzure = ConvertTo-BoolOrDefault -Value $env:INCLUDE_AZURE -Default $false
$MailRecipient = $env:MAIL_RECIPIENT
$WebAppName = $env:WEB_APP_NAME
$WebAppResourceGroupName = $env:WEB_APP_RESOURCE_GROUP_NAME
$ExportContainer = 'archive'
$DashboardContainer = 'latest'

if ($EnableCaddyViewerProjection) {
  $viewerTenant = [guid]::Empty
  if ($ValidateRuntimeOnly -or $EnableMaester300Evidence -or $EnableApprovedDrift -or $EnableCustomTests -or
      $WebAppName -or $WebAppResourceGroupName -or $MailRecipient -or
      $StorageAccountName -cnotmatch '\A[a-z0-9]{3,24}\z' -or
      $CaddyViewerEnvironment -cnotmatch '\A[A-Za-z0-9][A-Za-z0-9._-]{0,63}\z' -or
      -not [guid]::TryParseExact($CaddyViewerTenantId, 'D', [ref]$viewerTenant) -or
      $viewerTenant -eq [guid]::Empty -or $CaddyViewerTenantId -cne $viewerTenant.ToString('D')) {
    throw 'viewer.invalidProjectionOptions'
  }
}
elseif ($PSBoundParameters.ContainsKey('CaddyViewerTenantId') -or $PSBoundParameters.ContainsKey('CaddyViewerEnvironment')) {
  throw 'viewer.explicitEnablementRequired'
}

Assert-ApprovedDriftCliOptions `
  -Enabled $EnableApprovedDrift `
  -BoundParameters $PSBoundParameters `
  -InputRoot $DriftInputRoot `
  -ExpectedBaselineManifestSha256 $DriftExpectedBaselineManifestSha256 `
  -ExpectedCurrentManifestSha256 $DriftExpectedCurrentManifestSha256 `
  -ExpectedTenantId $DriftExpectedTenantId `
  -Environment $DriftEnvironment `
  -RunId $DriftRunId `
  -ProducerId $DriftProducerId `
  -ProducerRevision $DriftProducerRevision `
  -StorageAccountName $StorageAccountName `
  -MailRecipient $MailRecipient `
  -WebAppName $WebAppName

if ($includeExchange) {
  $requiredModules += 'ExchangeOnlineManagement'
}
if ($includeTeams) {
  $requiredModules += 'MicrosoftTeams'
}

$missing = @()
foreach ($moduleName in $requiredModules) {
  if (-not $moduleVersions.ContainsKey($moduleName)) { throw "Runtime package lock is missing '$moduleName'." }
  $installed = @(Get-Module -ListAvailable -Name $moduleName -ErrorAction SilentlyContinue |
    Where-Object { $_.Version -eq [version]$moduleVersions[$moduleName] })
  if ($installed.Count -eq 0) { $missing += $moduleName }
}
if ($missing.Count -gt 0) {
  throw "Required locked modules are missing from the immutable runtime: $($missing -join ', ')."
}
foreach ($moduleName in $requiredModules) {
  if (-not @(Get-Module -ListAvailable -Name $moduleName | Where-Object { $_.Version -eq [version]$moduleVersions[$moduleName] }).Count) {
    throw "Required module '$moduleName/$($moduleVersions[$moduleName])' was not installed."
  }
}

# ──────────────────────────────────────────────
# Authenticate and connect
# ──────────────────────────────────────────────

foreach ($moduleName in $requiredModules) {
  Import-Module $moduleName -RequiredVersion $moduleVersions[$moduleName] -Force -ErrorAction Stop
}

if ($ValidateRuntimeOnly) {
  $versions = [ordered]@{}
  foreach ($name in $requiredModules) {
    $loaded = @(Get-Module -Name $name)
    if ($loaded.Count -ne 1 -or $loaded[0].Version -ne [version]$moduleVersions[$name]) { throw "Exact module import failed: $name." }
    $versions[$name] = $loaded[0].Version.ToString()
  }
  [ordered]@{ validation = 'runtime-only'; powerShell = $PSVersionTable.PSVersion.ToString(); dotnet = [Environment]::Version.ToString(); architecture = 'X64'; modules = $versions } | ConvertTo-Json -Depth 5
  return
}

if ($EnableCaddyViewerProjection) {
  $viewerScripts = Join-Path (Split-Path $PSScriptRoot -Parent) 'viewer/vendor/Azd.MaesterCaddyViewer/scripts'
  Import-Module (Join-Path $viewerScripts 'Maester.ViewerProjection.psm1') -Force -ErrorAction Stop
  Import-Module (Join-Path $viewerScripts 'Maester.ViewerContent.psm1') -ErrorAction Stop
  $viewerTemplate = Join-Path (Get-Module Maester).ModuleBase 'assets/ReportTemplate.html'
  $viewerTemplateBytes = [IO.File]::ReadAllBytes($viewerTemplate)
  Assert-MaesterViewerContentTemplate -TemplateBytes $viewerTemplateBytes -ErrorAction Stop
  $viewerRunId = [guid]::NewGuid().ToString('D')
}

Import-Module (Join-Path $PSScriptRoot 'Maester.AssessmentEvidence.psm1') -Force -ErrorAction Stop
$assessmentStartedAt = [datetimeoffset]::UtcNow
$executionName = $env:CONTAINER_APP_JOB_EXECUTION_NAME
if (-not $EnableApprovedDrift -and $executionName -cnotmatch '^[a-z0-9][a-z0-9-]{0,127}\z') { throw 'assessment.executionIdentityMissing' }
$evidenceSource = Get-MaesterEvidenceSource -ScriptsRoot $PSScriptRoot -LockPath $lockPath
$evidenceModules = [ordered]@{}
foreach ($name in $requiredModules) {
  $loaded = @(Get-Module -Name $name)
  if ($loaded.Count -ne 1 -or $loaded[0].Version -ne [version]$moduleVersions[$name]) { throw 'assessment.moduleIdentityMismatch' }
  $evidenceModules[$name] = $loaded[0].Version.ToString()
}

$customPackage = $null
if ($EnableCustomTests) {
  Import-Module (Join-Path $PSScriptRoot 'Maester.CustomTests.psm1') -Force -ErrorAction Stop
  $customPackage = Read-MaesterCustomPackage -PackageRoot $CustomPackageRoot -ManifestSha256 $CustomManifestSha256 -ErrorAction Stop
  if ($customPackage.Manifest.PermissionGaps.Count) { throw 'custom.unresolvedPermissions' }
  if (-not [string]::IsNullOrWhiteSpace($MailRecipient)) { throw 'custom.mailUnsupported' }
  Connect-AzAccount -Identity -Tenant $customPackage.Manifest.TenantId -Subscription $customPackage.Manifest.SubscriptionId -ErrorAction Stop | Out-Null
}
else {
  Connect-AzAccount -Identity -ErrorAction Stop | Out-Null
}
Connect-MgGraph -Identity -NoWelcome -ErrorAction Stop | Out-Null

$tenantId = $null
try {
  $ctx = Get-MgContext
  if ($ctx -and $ctx.TenantId) {
    $tenantId = $ctx.TenantId
  }
}
catch {
}

if ($EnableCaddyViewerProjection) {
  $viewerAzureTenantId = (Get-AzContext -ErrorAction Stop).Tenant.Id
  if ($viewerAzureTenantId -cne $CaddyViewerTenantId -or $tenantId -cne $CaddyViewerTenantId) {
    throw 'viewer.projectionTenantMismatch'
  }
}

if ($EnableMaester300Evidence) {
  $azureTenantId = (Get-AzContext -ErrorAction Stop).Tenant.Id
  $candidateTenantIds = @($tenantId, $azureTenantId, $env:AZURE_TENANT_ID)
}

if ($EnableCustomTests) {
  $azContext = Get-AzContext -ErrorAction Stop
  Assert-MaesterCustomTarget -Package $customPackage -GraphTenantId $tenantId -AzureTenantId $azContext.Tenant.Id `
    -AzureSubscriptionId $azContext.Subscription.Id -ErrorAction Stop
}

$moera = $null
if ($includeExchange) {
  Write-Output 'IncludeExchange enabled. Attempting Exchange Online connection using managed identity.'
  try {
    Import-Module ExchangeOnlineManagement -Force

    # Resolve tenant initial domain (MOERA) for Organization parameter
    try {
      $domains = Invoke-MgGraphRequest -Method GET -Uri 'https://graph.microsoft.com/v1.0/domains'
      if ($domains -and $domains.value) {
        $initial = @($domains.value | Where-Object { $_.isInitial -eq $true }) | Select-Object -First 1
        if ($initial -and $initial.id) {
          $moera = $initial.id
        }
      }
    }
    catch {
      Write-Warning ("Could not resolve tenant initial domain for Exchange. Error: {0}" -f $_.Exception.Message)
    }

    # Retry Exchange connection with backoff to handle permission replication delays.
    # After initial provisioning, Exchange.ManageAsApp and View-Only Configuration
    # role assignments can take 10-30+ minutes to propagate.
    $exoConnected = $false
    $exoMaxAttempts = 3
    $exoRetryDelay = 30
    for ($exoAttempt = 1; $exoAttempt -le $exoMaxAttempts; $exoAttempt++) {
      try {
        try {
          Connect-ExchangeOnline -ManagedIdentity -ShowBanner:$false | Out-Null
        }
        catch {
          if ($moera) {
            Connect-ExchangeOnline -ManagedIdentity -Organization $moera -ShowBanner:$false | Out-Null
          }
          else {
            throw
          }
        }
        $exoConnected = $true
        Write-Output 'Exchange Online connection established.'
        break
      }
      catch {
        if ($exoAttempt -lt $exoMaxAttempts) {
          Write-Warning ("Exchange Online connection attempt {0}/{1} failed: {2}. Retrying in {3}s (permissions may still be replicating)..." -f $exoAttempt, $exoMaxAttempts, $_.Exception.Message, $exoRetryDelay)
          Start-Sleep -Seconds $exoRetryDelay
          $exoRetryDelay = [Math]::Min($exoRetryDelay * 2, 120)
        }
        else {
          Write-Warning ("Exchange Online connection failed after {0} attempts. Exchange-related tests will be skipped. Last error: {1}" -f $exoMaxAttempts, $_.Exception.Message)
        }
      }
    }

    # Connect to Security & Compliance PowerShell (IPPS) using managed identity
    if ($exoConnected) {
      try {
        $ippsConnectionUri = 'https://ps.compliance.protection.outlook.com/powershell-liveid/'
        $ippsConnectArgs = @{
          ManagedIdentity = $true
          ConnectionUri   = $ippsConnectionUri
          ShowBanner      = $false
        }
        if ($moera) {
          $ippsConnectArgs['Organization'] = $moera
        }
        Connect-ExchangeOnline @ippsConnectArgs | Out-Null
        Write-Output 'Security & Compliance (IPPS) connection established.'
      }
      catch {
        Write-Warning ("Security & Compliance (IPPS) connection failed. Compliance-related tests may be skipped. Error: {0}" -f $_.Exception.Message)
      }
    }
  }
  catch {
    Write-Warning ("Exchange Online setup failed. Exchange-related tests will be skipped. Error: {0}" -f $_.Exception.Message)
  }
}

if ($includeTeams) {
  Write-Output 'IncludeTeams enabled. Attempting Microsoft Teams connection using managed identity.'

  # Retry Teams connection with backoff to handle Entra directory role replication delays.
  $teamsConnected = $false
  $teamsMaxAttempts = 3
  $teamsRetryDelay = 30
  for ($teamsAttempt = 1; $teamsAttempt -le $teamsMaxAttempts; $teamsAttempt++) {
    try {
      Import-Module MicrosoftTeams -Force
      try {
        Connect-MicrosoftTeams -Identity | Out-Null
      }
      catch {
        if ($tenantId) {
          Connect-MicrosoftTeams -Identity -TenantId $tenantId | Out-Null
        }
        else {
          throw
        }
      }
      $teamsConnected = $true
      Write-Output 'Microsoft Teams connection established.'
      break
    }
    catch {
      if ($teamsAttempt -lt $teamsMaxAttempts) {
        Write-Warning ("Microsoft Teams connection attempt {0}/{1} failed: {2}. Retrying in {3}s (permissions may still be replicating)..." -f $teamsAttempt, $teamsMaxAttempts, $_.Exception.Message, $teamsRetryDelay)
        Start-Sleep -Seconds $teamsRetryDelay
        $teamsRetryDelay = [Math]::Min($teamsRetryDelay * 2, 120)
      }
      else {
        Write-Warning ("Microsoft Teams connection failed after {0} attempts. Teams-related tests will be skipped. Last error: {1}" -f $teamsMaxAttempts, $_.Exception.Message)
      }
    }
  }
}

if ($includeAzure) {
  Write-Output 'IncludeAzure enabled. Azure connection is already established via Connect-AzAccount -Identity.'
}

# ──────────────────────────────────────────────
# Run Maester tests
# ──────────────────────────────────────────────

$tempBase = if ($env:TEMP) { $env:TEMP } elseif ($env:TMPDIR) { $env:TMPDIR } else { '/tmp' }
$tempRoot = $null
$approvedDriftRun = $null
$approvedDriftPrimaryFailure = $null
try {
if ($EnableMaester300Evidence) {
  $tempRoot = [IO.Directory]::CreateTempSubdirectory('maester-300-').FullName
  $junitPath = Join-Path $tempRoot 'pester-junit.xml'
  $witnessPath = Join-Path $tempRoot 'pester-engine.nunit3.xml'
  $testRoot = (New-Item -ItemType Directory -Path (Join-Path $tempRoot 'no-custom-tests')).FullName
  $candidateRunId = [guid]::NewGuid().ToString('D')
  $pesterInvocationStartedAt = [datetimeoffset]::UtcNow
  $pesterConfig = [PesterConfiguration]@{
    TestResult = @{ Enabled = $true; OutputFormat = 'NUnit3'; OutputPath = $witnessPath; OutputEncoding = 'UTF8' }
    TestRegistry = @{ Enabled = $false }
  }
  $previousDriftRoot = $env:MAESTER_FOLDER_DRIFT
  try {
    $env:MAESTER_FOLDER_DRIFT = $null
    $maesterOutput = @(Invoke-Maester -Path $testRoot -Config @{ Metadata = @{ RunId = $candidateRunId } } `
      -SkipPack -SkipGraphConnect -ExcludeTestId 'MT.1060','MT.1060.*' -SkipVersionCheck -DisableTelemetry `
      -PassThru -NonInteractive -OutputFolder $tempRoot -OutputFolderFileName assessment `
      -PesterConfiguration $pesterConfig 2>&1)
  } finally {
    $env:MAESTER_FOLDER_DRIFT = $previousDriftRoot
  }
  $verifiedReportBytes = $null
  $assessmentEvidence = Get-Maester300AssessmentEvidence -Output $maesterOutput -RunId $candidateRunId `
    -OutputDirectory $tempRoot -JunitPath $junitPath -PesterWitnessPath $witnessPath `
    -PesterInvocationStartedAt $pesterInvocationStartedAt -ExpectedTenantIds $candidateTenantIds `
    -VerifiedReportBytes ([ref]$verifiedReportBytes) -ErrorAction Stop
}
else {
  $hostedOptions = @{
    IncludeAzure = $includeAzure; IncludeExchange = $includeExchange; IncludeTeams = $includeTeams
    IncludeAdditionalGraphChecks = ($env:MAESTER_ENABLE_ADDITIONAL_GRAPH_CHECKS -ieq 'true')
  }
  if ($EnableApprovedDrift) {
    Import-Module (Join-Path $PSScriptRoot 'Maester.DriftInputs.psm1') -Force -ErrorAction Stop
    Import-Module (Join-Path $PSScriptRoot 'Maester.DriftRun.psm1') -Force -ErrorAction Stop
    Assert-MaesterDriftTenantContext -ExpectedTenantId $DriftExpectedTenantId
    $approvedDriftRun = New-MaesterDriftRunRoot
    $tempRoot = $approvedDriftRun.OutputParent
    $receipt = Initialize-MaesterDriftInput -InputRoot $DriftInputRoot -StagingParent $approvedDriftRun.StagingParent `
      -ExpectedBaselineManifestSha256 $DriftExpectedBaselineManifestSha256 `
      -ExpectedCurrentManifestSha256 $DriftExpectedCurrentManifestSha256 -TenantId $DriftExpectedTenantId `
      -Environment $DriftEnvironment -RunId $DriftRunId -ProducerId $DriftProducerId `
      -ProducerRevision $DriftProducerRevision -MaxAgeMinutes $DriftMaxAgeMinutes
    $hostedAssessment = Invoke-MaesterApprovedDrift -Receipt $receipt -RunRoot $approvedDriftRun.Root `
      -OutputParent $tempRoot -Assessment {
        param($inputReceipt, $output)
        if ($inputReceipt.ExpiresAt -lt [datetimeoffset]::UtcNow) { throw 'drift.inputFreshness' }
        Invoke-MaesterHostedAssessment @hostedOptions -OutputDirectory $output -JUnitPath (Join-Path $output 'assessment-junit.xml') `
          -ApprovedDrift $inputReceipt
      }
  }
  else {
    $tempRoot = [IO.Directory]::CreateTempSubdirectory('maester-').FullName
    $hostedAssessment = Invoke-MaesterHostedAssessment @hostedOptions -OutputDirectory $tempRoot `
      -JUnitPath (Join-Path $tempRoot 'assessment-junit.xml') -CustomPackage $customPackage
  }
  $outputHtmlPath = $hostedAssessment.ReportPath
  $assessmentEvidence = $hostedAssessment.Evidence
  $maesterOutput = @($hostedAssessment.Result)
  $customEvidence = $hostedAssessment.CustomEvidence
}

Write-Output "Maester run completed. Report generated successfully."

if ($EnableCaddyViewerProjection) {
  $viewerReport = Get-Item -LiteralPath $outputHtmlPath -ErrorAction Stop
  if ($viewerReport -isnot [IO.FileInfo] -or $viewerReport.LinkType -or $viewerReport.Length -gt 20MB) {
    throw 'viewer.projectionReportInvalid'
  }
  $viewerRawBytes = [IO.File]::ReadAllBytes($viewerReport.FullName)
  $viewerQualified = ConvertTo-MaesterViewerReportProjection -ReportBytes $viewerRawBytes -TemplateBytes $viewerTemplateBytes -ErrorAction Stop
  $viewerTokenProvider = { (Get-AzAccessToken -ResourceUrl 'https://storage.azure.com/' -AsSecureString -ErrorAction Stop).Token }
  $viewerStore = New-MaesterAzureBlobProjectionStore -AccountName $StorageAccountName -ContainerName 'viewer-projection' -TokenProvider $viewerTokenProvider
  $viewerPublication = Publish-MaesterViewerProjection -HtmlBytes $viewerQualified.HtmlBytes -TemplateBytes $viewerTemplateBytes `
    -TenantId $CaddyViewerTenantId -Environment $CaddyViewerEnvironment -RunId $viewerRunId `
    -RunStartedAtUtc $assessmentStartedAt -Store $viewerStore -ErrorAction Stop
  Write-Output "Private Caddy projection result: $($viewerPublication.disposition)"
}

$reportSource = if ($EnableMaester300Evidence) { @{ SourceBytes = $verifiedReportBytes } } else { @{ SourcePath = $outputHtmlPath } }

# ──────────────────────────────────────────────
# Upload results to storage
# ──────────────────────────────────────────────

$publication = [ordered]@{ Archive = 'Disabled'; Latest = 'Disabled'; WebApp = 'Disabled'; Mail = 'Disabled' }
if (-not [string]::IsNullOrWhiteSpace($MailRecipient)) {
  if ($StorageAccountName -cnotmatch '^[a-z0-9]{3,24}\z') { throw 'assessment.mailClaimStorageRequired' }
  # A replica can only send after it creates the logical execution's claim.
  # Retain the claim even when Graph's reply is lost or the process stops.
  New-MaesterMailDispatchClaim -AccountName $StorageAccountName -ExecutionName $executionName -ErrorAction Stop
  $mailResult = $maesterOutput.Where({ $null -ne $_ -and $_.PSObject.Properties['Tests'] }, 'First')[0]
  try {
    $priorMaxRetry = (Get-MgRequestContext -ErrorAction Stop).MaxRetry
    if ($priorMaxRetry -isnot [int] -or $priorMaxRetry -lt 0 -or $priorMaxRetry -gt 10) { throw 'mail.requestContextInvalid' }
    try {
      # This runner owns a dedicated job process. Restore the SDK setting on all exits.
      Set-MgRequestContext -MaxRetry 0 -ErrorAction Stop | Out-Null
      $effectiveMaxRetry = (Get-MgRequestContext -ErrorAction Stop).MaxRetry
      if ($effectiveMaxRetry -isnot [int] -or $effectiveMaxRetry -ne 0) { throw 'mail.requestContextNotApplied' }
      $mailOutput = @(Send-MtMail -MaesterResults $mailResult -Recipient $MailRecipient -UserId $MailRecipient -TestResultsUri '' 2>&1)
      if ($mailOutput.Where({ $_ -is [Management.Automation.ErrorRecord] }, 'First').Count) {
        throw 'mail.errorStream'
      }
    } finally {
      Set-MgRequestContext -MaxRetry $priorMaxRetry -ErrorAction Stop | Out-Null
      $restoredMaxRetry = (Get-MgRequestContext -ErrorAction Stop).MaxRetry
      if ($restoredMaxRetry -isnot [int] -or $restoredMaxRetry -ne $priorMaxRetry) { throw 'mail.requestContextNotRestored' }
    }
  } catch {
    throw 'assessment.mailDispatchUnverified'
  }
  $publication.Mail = 'UpstreamUnverified'
}
if (-not [string]::IsNullOrWhiteSpace($StorageAccountName)) {
  $storageToken = Get-PlainToken -ResourceUrl 'https://storage.azure.com/'
  $timestamp = Get-Date -Format 'yyyy-MM-dd-HHmmss'

  $datedArchiveBlob = if ($EnableApprovedDrift) { "maester-approved-drift-$DriftRunId.html.gz" } else { "maester-report-$timestamp.html.gz" }
  $compressedArchivePath = Join-Path -Path $tempRoot -ChildPath $datedArchiveBlob
  try {
    Compress-GzipFile @reportSource -OutputPath $compressedArchivePath
    Set-BlobContent -AccountName $StorageAccountName -Container $ExportContainer -BlobName $datedArchiveBlob -SourcePath $compressedArchivePath -StorageToken $storageToken -ContentType 'application/gzip' -AccessTier 'Cool' -ContentEncoding 'gzip' -CreateOnly:$EnableApprovedDrift
    $publication.Archive = 'Published'
    Write-Output "Uploaded archived report (gzip): $datedArchiveBlob"
  }
  catch {
    if ($EnableApprovedDrift) { throw 'drift.archivePublicationFailed' }
    $publication.Archive = 'Failed'
    Write-Warning "Archive upload failed: $($_.Exception.Message)"
  }

  if (-not $EnableApprovedDrift) {
  try {
    Set-BlobContent -AccountName $StorageAccountName -Container $DashboardContainer -BlobName 'latest.html' @reportSource -StorageToken $storageToken -ContentType 'text/html' -AccessTier 'Cool'
    $publication.Latest = 'Published'
    Write-Output "Uploaded latest report pointer: latest.html"
  }
  catch {
    throw "Latest report upload failed: $($_.Exception.Message)"
  }
  }
}

# ──────────────────────────────────────────────
# Publish to web app (optional)
# ──────────────────────────────────────────────

if (-not [string]::IsNullOrWhiteSpace($WebAppName) -and -not [string]::IsNullOrWhiteSpace($WebAppResourceGroupName)) {
  Publish-WebAppContent -AppName $WebAppName -AppResourceGroupName $WebAppResourceGroupName @reportSource
  $publication.WebApp = 'Published'
}
elseif (-not [string]::IsNullOrWhiteSpace($WebAppName)) {
  $publication.WebApp = 'Failed'
  Write-Warning "WEB_APP_NAME is set to '$WebAppName' but WEB_APP_RESOURCE_GROUP_NAME is missing. Skipping Web App content publish."
}

# Publish only a sanitized, execution-specific attestation. Detailed reports and
# JUnit remain private; no tests, tenant data, tokens or exception text are logged.
if (-not $EnableApprovedDrift -and -not [string]::IsNullOrWhiteSpace($StorageAccountName)) {
  $validationReceipt = [ordered]@{
    SchemaVersion = 2; Kind = $(if ($EnableMaester300Evidence) { 'MaesterContainer300Assessment' } else { 'MaesterContainerAssessment' }); ExecutionName = $executionName
    StartedAt = $assessmentStartedAt.ToString('o'); CompletedAt = [datetimeoffset]::UtcNow.ToString('o')
    Source = $evidenceSource
    Runtime = [ordered]@{ PowerShell = $PSVersionTable.PSVersion.ToString(); DotNet = [Environment]::Version.ToString(); Edition = $PSVersionTable.PSEdition; OS = 'Linux'; Architecture = 'X64'; Modules = $evidenceModules }
    Assessment = $assessmentEvidence; Publication = $publication
  }
  if ($EnableCustomTests) { $validationReceipt.CustomTests = $customEvidence }
  $receiptPath = Join-Path $tempRoot 'validation-receipt.json'
  $validationReceipt | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $receiptPath -Encoding utf8 -ErrorAction Stop
  Set-BlobContent -AccountName $StorageAccountName -Container $ExportContainer -BlobName "validation-receipts/$executionName.json" -SourcePath $receiptPath -StorageToken $storageToken -ContentType 'application/json' -AccessTier 'Cool'
}
}
catch {
  $approvedDriftPrimaryFailure = $_.Exception
  throw
}
finally {
  if (-not $EnableApprovedDrift -and $tempRoot) {
    Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction Stop
  }
  if ($EnableApprovedDrift -and $null -ne $approvedDriftRun) {
    try { Remove-ApprovedDriftRunRoot }
    catch {
      $failure = [InvalidOperationException]::new('drift.runCleanupFailed')
      $failure.Data['RunRoot'] = $approvedDriftRun.Root
      $failure.Data['CleanupException'] = $_.Exception
      if ($null -ne $approvedDriftPrimaryFailure) { $failure.Data['PrimaryException'] = $approvedDriftPrimaryFailure }
      throw $failure
    }
  }
}

Write-Output "Container job finished at $(Get-Date -Format 'u')"
