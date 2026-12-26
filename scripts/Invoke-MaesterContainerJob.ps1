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

function Initialize-MaesterAssessmentTests {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string]$SourcePath,
    [Parameter(Mandatory)][string]$DestinationPath,
    [switch]$Drift
  )
  $ErrorActionPreference = 'Stop'
  Set-StrictMode -Version Latest
  # Function packages may be mounted read-only and shared by warm invocations.
  # Repair a private copy; never modify the verified module or its package.
  $source = Get-Item -LiteralPath $SourcePath -Force -ErrorAction Stop
  if (-not $source.PSIsContainer -or ($source.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'assessment.whatIfSourceInvalid' }
  if (@(Get-ChildItem -LiteralPath $SourcePath -Recurse -Force | Where-Object { $_.Attributes -band [IO.FileAttributes]::ReparsePoint }).Count) { throw 'assessment.whatIfSourceInvalid' }
  $destination = [IO.Path]::GetFullPath($DestinationPath)
  $sourceFull = [IO.Path]::GetFullPath($SourcePath).TrimEnd([IO.Path]::DirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
  if ($destination.StartsWith($sourceFull, [StringComparison]::OrdinalIgnoreCase) -or (Test-Path -LiteralPath $destination)) { throw 'assessment.whatIfDestinationInvalid' }
  $parent = Get-Item -LiteralPath (Split-Path $destination -Parent) -Force -ErrorAction Stop
  if (-not $parent.PSIsContainer -or ($parent.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'assessment.whatIfDestinationInvalid' }
  Copy-Item -LiteralPath $SourcePath -Destination $destination -Recurse -ErrorAction Stop
  $receipt = $null
  if (-not $Drift) {
    $copiedTarget = Get-Item -LiteralPath (Join-Path $destination 'Maester/Entra/Test-ConditionalAccessWhatIf.Tests.ps1') -ErrorAction Stop
    if ($copiedTarget.IsReadOnly) { $copiedTarget.IsReadOnly = $false }
    $receipt = Repair-MaesterWhatIfDiscovery -TestsPath $destination
    Repair-MaesterRecommendationDiscovery -TestsPath $destination
  }
  if (Test-Path -LiteralPath (Join-Path $destination 'Maester/Defender/Test-MtMdiHealthIssues.Tests.ps1')) {
    Repair-Maester230MdiDiscovery -TestsPath $destination
  }
  [pscustomobject]@{ TestsPath = $destination; Compatibility = $receipt }
}

function Repair-Maester230MdiDiscovery {
  param([Parameter(Mandatory)][string]$TestsPath)
  $ErrorActionPreference = 'Stop'
  # Patch only the reviewed Maester 2.3.0 test in the invocation-owned copy.
  $mdi = 'Maester/Defender/Test-MtMdiHealthIssues.Tests.ps1'
  $original = '06af99bfdced6f7f04528d40100e30da2a098ad249b51a22543ab6abde4fc21d'
  $effective = 'b5cd27af5c1c21287c9d09747922859b663bd115e0b996aea17ab3a96ba24137'
  $mdiPath = Join-Path $TestsPath $mdi
  $file = Get-Item -LiteralPath $mdiPath
  if ($file -isnot [IO.FileInfo] -or $file.LinkType -or $file.Length -gt 1MB) { throw 'assessment.mdiSourceInvalid' }
  $bytes = [IO.File]::ReadAllBytes($mdiPath)
  if ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)) -ine $original) {
    throw 'assessment.mdiSourceUnrecognized'
  }
  $encoding = [Text.UTF8Encoding]::new($false)
  $mdiSource = $encoding.GetString($bytes)

  # Invoke-MtGraphRequest enumerates value, so its output cannot distinguish a
  # successful empty collection from an absent response. Read the same Graph
  # resource as HTTP, keeping paging and the populated test body.
  $mdiDiscovery = @'
BeforeDiscovery {
    function Stop-MdiDiscovery([string]$Reason) {
        Write-Host "custom.mdiDiagnostic reason=$Reason"
        throw "custom.mdi.$Reason"
    }

    function Assert-MdiJsonKeys([System.Text.Json.JsonElement]$Element) {
        if ($Element.ValueKind -eq [System.Text.Json.JsonValueKind]::Object) {
            $keys = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
            foreach ($property in $Element.EnumerateObject()) {
                if (-not $keys.Add($property.Name)) { throw 'ambiguousObject' }
                Assert-MdiJsonKeys $property.Value
            }
        } elseif ($Element.ValueKind -eq [System.Text.Json.JsonValueKind]::Array) {
            foreach ($member in $Element.EnumerateArray()) { Assert-MdiJsonKeys $member }
        }
    }

    try {
        $environment = (Get-MgContext -ErrorAction Stop).Environment
        if ($environment -isnot [string] -or [string]::IsNullOrWhiteSpace($environment)) { throw 'invalidGraphEnvironment' }
        $graphEndpoint = (Get-MgEnvironment -Name $environment -ErrorAction Stop).GraphEndpoint
        $endpoint = $null
        if ($graphEndpoint -isnot [string] -or -not [uri]::TryCreate($graphEndpoint, [UriKind]::Absolute, [ref]$endpoint) -or
            $endpoint.Scheme -cne 'https' -or $endpoint.UserInfo -or $endpoint.Query -or
            $endpoint.Fragment -or $endpoint.AbsolutePath -cne '/') { throw 'invalidGraphEndpoint' }
        $path = '/beta/security/identities/healthIssues'
        $uri = [uri]::new($endpoint, $path)
    } catch {
        Stop-MdiDiscovery 'graphContext'
    }
    $seen = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $MdiAllHealthIssues = [System.Collections.Generic.List[object]]::new()
    do {
        if ($seen.Count -ge 256) { Stop-MdiDiscovery 'pageLimit' }
        if (-not $seen.Add($uri.AbsoluteUri)) { Stop-MdiDiscovery 'invalidNextLink' }
        $httpStatus = $null
        try {
            $response = Invoke-MgGraphRequest -Method GET -Uri $uri -Headers @{ ConsistencyLevel = 'eventual' } `
                -OutputType HttpResponseMessage -StatusCodeVariable httpStatus -SkipHttpErrorCheck -Verbose:$false -Debug:$false -ErrorAction Stop
        } catch [System.Net.Http.HttpRequestException], [System.OperationCanceledException], [System.TimeoutException] {
            Stop-MdiDiscovery 'transport'
        } catch {
            if ($_.CategoryInfo.Category -eq 'AuthenticationError') { Stop-MdiDiscovery 'sdkAuthentication' }
            Stop-MdiDiscovery 'request'
        }
        try {
            # The SDK can return a string for text/plain even in raw response mode.
            if ($response -is [System.Net.Http.HttpResponseMessage]) { $httpStatus = [int]$response.StatusCode }
            $reason = switch ($httpStatus) {
                200 { $null }
                401 { 'http401' }
                403 { 'http403' }
                404 { 'http404' }
                429 { 'http429' }
                { $_ -ge 500 -and $_ -le 599 } { 'http5xx' }
                $null { 'missingResponse' }
                default { 'httpUnexpected' }
            }
            if ($reason) { Stop-MdiDiscovery $reason }
            if ($response -isnot [System.Net.Http.HttpResponseMessage]) { Stop-MdiDiscovery 'invalidResponseType' }
            try { $body = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult() }
            catch { Stop-MdiDiscovery 'responseRead' }
            $document = $null
            try {
                $document = [System.Text.Json.JsonDocument]::Parse($body)
                Assert-MdiJsonKeys $document.RootElement
                $page = ConvertFrom-Json -InputObject $body -AsHashtable -NoEnumerate -ErrorAction Stop
            } catch { Stop-MdiDiscovery 'invalidJson' }
            finally { if ($document) { $document.Dispose() } }
        } finally {
            if ($response -is [System.Net.Http.HttpResponseMessage]) { $response.Dispose() }
        }
        if ($page -isnot [System.Collections.IDictionary] -or $page['value'] -isnot [array]) {
            Stop-MdiDiscovery 'invalidCollection'
        }
        foreach ($property in $page.GetEnumerator()) {
            $key = $property.Key
            if ([string]::Equals($key, 'error', [StringComparison]::OrdinalIgnoreCase) -or
                ([string]::Equals($key, '@odata.nextLink', [StringComparison]::OrdinalIgnoreCase) -and
                 -not [string]::Equals($key, '@odata.nextLink', [StringComparison]::Ordinal))) {
                Stop-MdiDiscovery 'invalidCollection'
            }
        }
        foreach ($issue in $page['value']) {
            if ($issue -isnot [System.Collections.IDictionary] -or
                $issue['displayName'] -isnot [string] -or [string]::IsNullOrWhiteSpace($issue['displayName']) -or
                $issue['status'] -isnot [string] -or [string]::IsNullOrWhiteSpace($issue['status']) -or
                $issue['severity'] -isnot [string] -or [string]::IsNullOrWhiteSpace($issue['severity'])) {
                Stop-MdiDiscovery 'invalidIssue'
            }
            $MdiAllHealthIssues.Add($issue)
        }
        $next = $null
        if ($page.Contains('@odata.nextLink') -and
            ($page['@odata.nextLink'] -isnot [string] -or
             -not [uri]::TryCreate($page['@odata.nextLink'], [UriKind]::Absolute, [ref]$next) -or
             $next.Scheme -cne 'https' -or $next.Authority -ine $endpoint.Authority -or
             $next.AbsolutePath -cne $path -or $next.UserInfo -or $next.Fragment)) {
            Stop-MdiDiscovery 'invalidNextLink'
        }
        $uri = $next
    } while ($uri)

'@
  $mdiEmpty = @'
if ($MdiAllHealthIssues.Count -eq 0) {
    Write-Host 'custom.mdiDiagnostic reason=confirmedEmpty'
    Describe "Defender for Identity health issues" -Tag "Maester", "Defender", "MDI", "MT.1059" {
        It "MT.1059: MDI Health Issues - empty collection" -Tag "MT.1059" {
            Add-MtTestResultDetail -SkippedBecause Custom -SkippedCustomReason 'Microsoft Graph returned an empty Defender for Identity health issues collection.'
        }
    }
}
'@
  $bodyStart = $mdiSource.IndexOf('    $MdiHealthIssues =', [StringComparison]::Ordinal)
  $crlf = "`r`n"
  $mdiBody = $mdiSource.Substring($bodyStart).Replace('-ForEach $MdiHealthIssuesGrouped {',
    '-ForEach $MdiHealthIssuesGrouped -AllowNullOrEmptyForEach:($MdiAllHealthIssues.Count -eq 0) {')
  $resultStart = '        #region Add detailed test description'
  $unknownStatus = @'
        # Graph can return a future status. Preserve a genuine open finding, but
        # do not report an issue resolved when its only unresolved state is unknown.
        if ('Open' -notin $_.Group.status -and
            @($_.Group.status | Where-Object { $_ -notin @('Open', 'Closed', 'Dismissed', 'Suppressed') }).Count -gt 0) {
            Add-MtTestResultDetail -SkippedBecause Custom -SkippedCustomReason 'Microsoft Graph returned an unrecognized Defender for Identity health issue status.'
            return
        }

'@
  $mdiBody = $mdiBody.Replace($resultStart, $unknownStatus.Replace("`r`n", "`n").Replace("`n", $crlf) + $crlf + $resultStart)
  $mdiSource = $mdiDiscovery.Replace("`r`n", "`n").Replace("`n", $crlf) + $crlf + $mdiBody +
    $crlf + $mdiEmpty.Replace("`r`n", "`n").Replace("`n", $crlf) + $crlf

  $patched = $encoding.GetBytes($mdiSource)
  if ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($patched)) -ine $effective) {
    throw 'assessment.mdiPatchInvalid'
  }
  if ($file.IsReadOnly) { $file.IsReadOnly = $false }
  [IO.File]::WriteAllBytes($mdiPath, $patched)
}

function Repair-MaesterWhatIfDiscovery {
  param([Parameter(Mandatory)][string]$TestsPath)
  $ErrorActionPreference = 'Stop'
  Set-StrictMode -Version Latest
  # Maester 2.3.0 emits a scalar for a single user. Its bundled CA What-If
  # discovery calls IndexOf on those results. Keep every test and API call;
  # Normalize the five collection assignments in this exact locked file. Pester
  # 6.2 must also explicitly allow empty data on these two contexts; other
  # discovery failures and all real user cases remain enabled.
  $path = Join-Path $TestsPath 'Maester/Entra/Test-ConditionalAccessWhatIf.Tests.ps1'
  $file = Get-Item -LiteralPath $path -ErrorAction Stop
  if ($file -isnot [IO.FileInfo] -or $file.LinkType) { throw 'assessment.whatIfSourceInvalid' }
  $source = [IO.File]::ReadAllText($path).TrimStart([char]0xFEFF).Replace("`r`n", "`n")
  $originalHash = '4EAFA3104AA711BB186E0633AC1EF8BA9074F9160AF8573D35570559B03BA384'
  $collectionHash = '957AC886DF9FFFBEB75BA5F27CE0735057142F8BEDEA383D80FFE4858D138939'
  $patchedHash = '9F0C92B4718C7402B36779E1CC0F5DB42664CF89F4C9AC8E34F94EBBA0C45D7F'
  $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($source)))
  if ($hash -cne $originalHash -and $hash -cne $collectionHash -and $hash -cne $patchedHash) { throw 'assessment.whatIfSourceUnrecognized' }
  $changed = $hash -cne $patchedHash
  if ($hash -ceq $originalHash) {
    $replacements = @(
      @('$RegularUsers = Get-MtUser -Count 5 -UserType ''Member''', '$RegularUsers = @(Get-MtUser -Count 5 -UserType ''Member'')'),
      @('$AdminUsers = Get-MtUser -Count 5 -UserType ''Admin''', '$AdminUsers = @(Get-MtUser -Count 5 -UserType ''Admin'')'),
      @('$EmergencyAccessUsers = Get-MtUser -Count 5 -UserType ''EmergencyAccess''', '$EmergencyAccessUsers = @(Get-MtUser -Count 5 -UserType ''EmergencyAccess'')'),
      @('$RegularUsers = $RegularUsers | Where-Object { $_.id -notin $EmergencyAccessUsers.id }', '$RegularUsers = @($RegularUsers | Where-Object { $_.id -notin $EmergencyAccessUsers.id })'),
      @('$AdminUsers = $AdminUsers | Where-Object { $_.id -notin $EmergencyAccessUsers.id }', '$AdminUsers = @($AdminUsers | Where-Object { $_.id -notin $EmergencyAccessUsers.id })'),
      @('-ForEach @( $RegularUsers ) {', '-ForEach @( $RegularUsers ) -AllowNullOrEmptyForEach {'),
      @('-ForEach @( $EmergencyAccessUsers ) {', '-ForEach @( $EmergencyAccessUsers ) -AllowNullOrEmptyForEach {')
    )
    foreach ($pair in $replacements) {
      if ([regex]::Matches($source, [regex]::Escape($pair[0])).Count -ne 1) { throw 'assessment.whatIfSourceUnrecognized' }
      $source = $source.Replace($pair[0], $pair[1])
    }
    $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($source)))
    if ($hash -cne $collectionHash) { throw 'assessment.whatIfPatchInvalid' }
  }
  if ($changed) {
    # Explicitly enumerate IDs so a legitimate empty array stays empty under strict mode.
    # Discovery errors must reach Pester instead of masquerading as empty results.
    $emergencyQuery = @'
$EmergencyAccessUsers = @(Get-MtUser -Count 5 -UserType 'EmergencyAccess' -ErrorAction Stop)
        $EmergencyAccessIds = @(foreach ($user in $EmergencyAccessUsers) {
            if ($null -eq $user -or $user.id -isnot [string] -or [string]::IsNullOrWhiteSpace($user.id)) {
                throw 'assessment.whatIfEmergencyUserInvalid'
            }
            $user.id
        })
'@
    $replacements = @(
      @('$RegularUsers = @(Get-MtUser -Count 5 -UserType ''Member'')', '$RegularUsers = @(Get-MtUser -Count 5 -UserType ''Member'' -ErrorAction Stop)'),
      @('$AdminUsers = @(Get-MtUser -Count 5 -UserType ''Admin'')', '$AdminUsers = @(Get-MtUser -Count 5 -UserType ''Admin'' -ErrorAction Stop)'),
      @('$EmergencyAccessUsers = @(Get-MtUser -Count 5 -UserType ''EmergencyAccess'')', $emergencyQuery),
      @('$EmergencyAccessUsers.id', '$EmergencyAccessIds', 2),
      @('$($RegularUsers.id)', '$($RegularUsers | ForEach-Object { $_.id })'),
      @('$($AdminUsers.id)', '$($AdminUsers | ForEach-Object { $_.id })'),
      @('$EntraIDPlan = "NotConnected"', 'throw')
    )
    foreach ($replacement in $replacements) {
      $expected = if ($replacement.Count -eq 3) { $replacement[2] } else { 1 }
      if ([regex]::Matches($source, [regex]::Escape($replacement[0])).Count -ne $expected) { throw 'assessment.whatIfSourceUnrecognized' }
      $source = $source.Replace($replacement[0], $replacement[1])
    }
    $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($source)))
    if ($hash -cne $patchedHash) { throw 'assessment.whatIfPatchInvalid' }
    [IO.File]::WriteAllText($path, $source, [Text.UTF8Encoding]::new($false))
  }
  [pscustomobject]@{ Kind = 'Maester.WhatIfCollectionCompatibility'; SchemaVersion = 1; OriginalSha256 = $originalHash; EffectiveSha256 = $patchedHash; Changed = $changed }
}

function Repair-MaesterRecommendationDiscovery {
  param([Parameter(Mandatory)][string]$TestsPath)
  $ErrorActionPreference = 'Stop'
  # The locked suite swallows denied discovery and can also lose flattened Graph results.
  # Patch only the private copy and verify the complete source before and after.
  $path = Join-Path $TestsPath 'Maester/Entra/Test-EntraRecommendations.Tests.ps1'
  $file = Get-Item -LiteralPath $path
  if ($file -isnot [IO.FileInfo] -or $file.LinkType) { throw 'assessment.recommendationSourceInvalid' }
  $source = [IO.File]::ReadAllText($path).TrimStart([char]0xFEFF).Replace("`r`n", "`n")
  $encoding = [Text.UTF8Encoding]::new($false)
  $originalHash = '7F02120565265DBAF99C00D818DF890A48526456F3978A57554E4CF71A371969'
  $patchedHash = '5740B15546122A8640836C85F4DC36A9CB5E6BBF885B284309DAD4A883178470'
  $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($encoding.GetBytes($source)))
  if ($hash -ceq $patchedHash) { return }
  if ($hash -cne $originalHash) { throw 'assessment.recommendationSourceUnrecognized' }
  $beforeDiscovery = @'
BeforeDiscovery {
    try {
        $EntraRecommendationsResponse = Invoke-MtGraphRequest -DisableCache -ApiVersion beta -RelativeUri 'directory/recommendations?$expand=impactedResources' -OutputType Hashtable
        $EntraRecommendations = @($EntraRecommendationsResponse.value)
        Write-Verbose "Found $($EntraRecommendations.Count) Entra recommendations"
    } catch {
        Write-Verbose 'Authentication needed. Please call Connect-MgGraph.'
    }
}
'@
  $afterDiscovery = @'
BeforeDiscovery {
    $graph = [uri](Get-MgEnvironment -Name (Get-MgContext).Environment -ErrorAction Stop).GraphEndpoint
    if (-not $graph.IsAbsoluteUri -or $graph.Scheme -cne 'https') {
        throw 'assessment.recommendationEndpointInvalid'
    }
    $path = '/beta/directory/recommendations'
    $uri = [uri]::new($graph, $path + '?$expand=impactedResources')
    $seenPages = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $seenIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $EntraRecommendations = @(
        do {
            if (-not $seenPages.Add($uri.AbsoluteUri)) { throw 'assessment.recommendationPageRepeated' }
            $page = Invoke-MgGraphRequest -Method GET -Uri $uri -OutputType Hashtable -ErrorAction Stop
            if ($page -isnot [Collections.IDictionary] -or $page['value'] -isnot [array]) {
                throw 'assessment.recommendationResponseInvalid'
            }
            foreach ($recommendation in $page['value']) {
                if ($recommendation -isnot [Collections.IDictionary] -or
                    $recommendation['id'] -isnot [string] -or
                    [string]::IsNullOrWhiteSpace($recommendation['id']) -or
                    -not $seenIds.Add($recommendation['id']) -or
                    $recommendation['displayName'] -isnot [string] -or
                    [string]::IsNullOrWhiteSpace($recommendation['displayName']) -or
                    $recommendation['status'] -isnot [string] -or
                    [string]::IsNullOrWhiteSpace($recommendation['status'])) {
                    throw 'assessment.recommendationRecordInvalid'
                }
                $recommendation
            }
            $next = $page['@odata.nextLink']
            $uri = $null
            if ($page.Contains('@odata.nextLink') -and
                ($next -isnot [string] -or -not [uri]::TryCreate($next, [UriKind]::Absolute, [ref]$uri) -or
                 $uri.Scheme -cne 'https' -or $uri.Authority -ine $graph.Authority -or
                 $uri.UserInfo -or $uri.Fragment -or $uri.AbsolutePath -cne $path)) {
                throw 'assessment.recommendationContinuationInvalid'
            }
        } while ($uri)
    )
}
'@
  # Preserve a configured-account lookup failure instead of classifying the
  # recommendation using an empty exclusion list.
  $unresolvedAccountFallback = @'
            try {
                # Pipe instead of using member access so that no configured accounts yields an empty list, not @($null).
                $breakGlassObjectId = @(Get-MtEmergencyAccessAccount | ForEach-Object { $_.ObjectId } | Where-Object { $_ })
            } catch {
                # A break-glass account that cannot be resolved must not become a false pass. Leave the
                # list empty so the exclusion does not apply and the recommendation is evaluated as-is.
                $breakGlassObjectId = @()
                Write-Verbose "MT.1024: could not resolve emergency access accounts, evaluating recommendation without break-glass exclusion. $($_.Exception.Message)"
            }
'@
  $resolveAccounts = '            $breakGlassObjectId = @(Get-MtEmergencyAccessAccount | ForEach-Object { $_.ObjectId } | Where-Object { $_ })'
  $source = $source.Replace($beforeDiscovery, $afterDiscovery).Replace($unresolvedAccountFallback, $resolveAccounts).Replace(
    '-ForEach $EntraRecommendations {', '-ForEach $EntraRecommendations -AllowNullOrEmptyForEach {')
  if ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($encoding.GetBytes($source))) -cne $patchedHash) {
    throw 'assessment.recommendationPatchInvalid'
  }
  if ($file.IsReadOnly) { $file.IsReadOnly = $false }
  [IO.File]::WriteAllText($path, $source, $encoding)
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
    'DriftInputRoot', 'DriftExpectedBaselineManifestSha256', 'DriftExpectedTenantId',
    'DriftEnvironment', 'DriftRunId', 'DriftProducerId', 'DriftProducerRevision',
    'DriftMaxAgeMinutes'
  )
  if (-not $Enabled) {
    foreach ($name in $driftParameterNames) {
      if ($BoundParameters.ContainsKey($name)) { throw 'drift.optionsRequireEnablement' }
    }
    return
  }
  foreach ($value in @($InputRoot, $ExpectedBaselineManifestSha256, $ExpectedTenantId, $Environment, $RunId, $ProducerId, $ProducerRevision)) {
    if ([string]::IsNullOrWhiteSpace($value)) { throw 'drift.optionsIncomplete' }
  }
  if ($ExpectedBaselineManifestSha256 -cnotmatch '^[0-9a-f]{64}\z' -or $ProducerRevision -cnotmatch '^[0-9a-f]{40}\z') {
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

function Assert-Maester300PublishedReport {
  param([uri]$Uri, [hashtable]$Headers, [string]$Path, [string]$ExpectedSha256, [switch]$Archive)
  $null = Invoke-WebRequest -Method Get -Uri $Uri -Headers $Headers -OutFile $Path -MaximumRedirection 0 -ErrorAction Stop
  if ((Get-Maester300ReportDigest -Path $Path -Archive:$Archive) -cne $ExpectedSha256) {
    throw 'assessment.v3.reportReadbackMismatch'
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
elseif ($moduleVersions['Maester'] -eq '3.0.0') {
  throw 'assessment.v3.explicitEnablementRequired'
}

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

if ($EnableMaester300Evidence -and -not $ValidateRuntimeOnly -and ($StorageAccountName -cnotmatch '^[a-z0-9]{3,24}\z' -or
    ($WebAppName -and ($WebAppName -cnotmatch '^[a-z0-9][a-z0-9-]{0,58}[a-z0-9]\z' -or -not $WebAppResourceGroupName)))) {
  throw 'assessment.v3.reportDestinationInvalid'
}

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
$approvedDriftReceipt = $null
if ($EnableMaester300Evidence) {
  $tempRoot = [IO.Directory]::CreateTempSubdirectory('maester-300-').FullName
}
elseif (-not $EnableApprovedDrift -and -not $EnableCustomTests) {
  $tempRoot = Join-Path -Path $tempBase -ChildPath ("maester-{0}-{1}" -f (Get-Date -Format 'yyyyMMddHHmmss'), [guid]::NewGuid().ToString('N'))
  New-Item -Path $tempRoot -ItemType Directory -Force | Out-Null
}

$approvedDriftRun = $null
try {
if ($EnableMaester300Evidence) {
  $enabledWorkloads = @(
    if ($includeAzure) { 'Azure' }
    if ($includeExchange) { 'ExchangeOnline'; 'SecurityCompliance' }
    if ($includeTeams) { 'Teams' }
  )
  $profile = Get-Maester300Profile -EnabledWorkloads $enabledWorkloads
  # Fixed repository control, independent of user-supplied custom suites.
  $testsPath = Join-Path $tempRoot 'profile'
  $custom = New-Item -ItemType Directory -Path (Join-Path $testsPath 'Custom') -Force -ErrorAction Stop
  $case = @'
Describe 'Container Apps Job pilot' {
  It 'CAJ.3001: Pinned catalog and report template match Maester 3.0.0' {
    $modules = @(Get-Module Maester)
    $modules.Count | Should -Be 1
    $modules[0].Version | Should -Be ([version]'3.0.0')
    (Get-FileHash -LiteralPath (Join-Path $modules[0].ModuleBase 'Maester.TestCatalog.json') -Algorithm SHA256).Hash |
      Should -BeExactly 'DC4546EECD832CA249893D7FF64211AA89FFCF7DB6FEF7194CB0300964AAED0A'
    (Get-FileHash -LiteralPath (Join-Path $modules[0].ModuleBase 'assets/ReportTemplate.html') -Algorithm SHA256).Hash |
      Should -BeExactly '7ADAC152B617DEDE727DD268D45A887F13AAA21E410911FEBE2F09C109B05F22'
  }
}
'@
  $casePath = Join-Path $custom.FullName 'Pilot.Tests.ps1'
  [IO.File]::WriteAllText($casePath, $case.Replace("`r`n", "`n"))
}
else {
  $maesterModule = if ($EnableCustomTests) { Get-Module -Name Maester } else { Get-Module -Name Maester -ListAvailable }
  $maesterModule = $maesterModule |
    Where-Object { $_.Version -eq [version]'2.3.0' } |
    Select-Object -First 1
  if (-not $maesterModule) {
    throw 'Maester module version 2.3.0 was not found after import.'
  }

  $moduleRoot = Split-Path -Path $maesterModule.Path -Parent
  $testsCandidates = @(
    (Join-Path -Path $moduleRoot -ChildPath 'maester-tests')
    (Join-Path -Path $moduleRoot -ChildPath 'tests')
  )

  $testsPath = $null
  foreach ($candidate in $testsCandidates) {
    if (-not (Test-Path -Path $candidate -PathType Container)) {
      continue
    }

    $testFile = Get-ChildItem -Path $candidate -Recurse -Filter '*.Tests.ps1' -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($testFile) {
      $testsPath = $candidate
      break
    }
  }

  if (-not $testsPath) {
    throw "Could not locate Maester test files under module path '$moduleRoot'."
  }

  Write-Output "Using Maester test path: $testsPath"
}
if ($EnableApprovedDrift) {
  Import-Module (Join-Path $PSScriptRoot 'Maester.DriftInputs.psm1') -Force -ErrorAction Stop
  Import-Module (Join-Path $PSScriptRoot 'Maester.DriftRun.psm1') -Force -ErrorAction Stop
  Assert-MaesterDriftTenantContext -ExpectedTenantId $DriftExpectedTenantId
  $approvedDriftRun = New-MaesterDriftRunRoot
  $tempRoot = $approvedDriftRun.OutputParent
  try {
    $approvedDriftReceipt = Initialize-MaesterDriftInput `
      -InputRoot $DriftInputRoot `
      -StagingParent $approvedDriftRun.StagingParent `
      -ExpectedBaselineManifestSha256 $DriftExpectedBaselineManifestSha256 `
      -TenantId $DriftExpectedTenantId `
      -Environment $DriftEnvironment `
      -RunId $DriftRunId `
      -ProducerId $DriftProducerId `
      -ProducerRevision $DriftProducerRevision `
      -MaxAgeMinutes $DriftMaxAgeMinutes
  }
  catch {
    $preparationException = $_.Exception
    $failure = [InvalidOperationException]::new('drift.inputPreparationFailed')
    $failure.Data['PreparationException'] = $preparationException
    throw $failure
  }
}

if ($EnableCustomTests) {
  $tempRoot = [IO.Directory]::CreateTempSubdirectory('maester-custom-').FullName
}

# BEGIN What-If test preparation
if (-not $EnableMaester300Evidence) {
  $preparedTests = Initialize-MaesterAssessmentTests -SourcePath $testsPath -DestinationPath (Join-Path $tempRoot 'maester-tests') -Drift:$EnableApprovedDrift -ErrorAction Stop
  $testsPath = $preparedTests.TestsPath
  if (-not $EnableApprovedDrift) {
    Write-Output ('MAESTER_TEST_COMPATIBILITY_V1:' + ($preparedTests.Compatibility | ConvertTo-Json -Depth 3 -Compress))
  }
}
# END What-If test preparation

if ($EnableCustomTests) {
  $customInventory = Add-MaesterCustomTests -Package $customPackage -TestsPath $testsPath -ErrorAction Stop
}

$junitPath = Join-Path $tempRoot 'pester-junit.xml'
$pesterConfig = [PesterConfiguration]@{
  Run = @{
    # Exclude ambient drift before discovery. The explicit approved adapter
    # removes only this exclusion after validating and privately staging inputs.
    ExcludePath = @((Join-Path $testsPath 'Maester/Drift/MT1060Drift.tests.ps1'))
  }
  TestResult = @{ Enabled = $true; OutputFormat = 'JUnitXml'; OutputPath = $junitPath; OutputEncoding = 'UTF8' }
  TestRegistry = @{
    Enabled = $false
  }
}

$maesterInvokeParameters = @{
  Path                = $testsPath
  OutputFolder        = $tempRoot
  NonInteractive      = $true
  PassThru            = $true
  OutputFolderFileName = 'assessment'
  DisableTelemetry    = $true
  SkipVersionCheck    = $true
  PesterConfiguration = $pesterConfig
}

Write-Output "Running Invoke-Maester from test path '$testsPath'"
$previousDriftRoot = [Environment]::GetEnvironmentVariable('MAESTER_FOLDER_DRIFT', 'Process')
try {
  if ($EnableApprovedDrift) {
    [Environment]::SetEnvironmentVariable('MAESTER_FOLDER_DRIFT', $approvedDriftReceipt.StageRoot, 'Process')
    $approvedDriftRunResult = Invoke-MaesterApprovedDrift `
      -Receipt $approvedDriftReceipt `
      -RunRoot $approvedDriftRun.Root `
      -OutputParent $approvedDriftRun.OutputParent `
      -TestsPath $testsPath `
      -SuitePath (Join-Path $testsPath 'Maester/Drift/MT1060Drift.tests.ps1') `
      -MaesterInvokeParameters $maesterInvokeParameters
  }
  else {
    [Environment]::SetEnvironmentVariable('MAESTER_FOLDER_DRIFT', [System.Management.Automation.Language.NullString]::Value, 'Process')
    if ($EnableMaester300Evidence) {
      $candidateRunId = [guid]::NewGuid().ToString('D')
      $maesterInvokeParameters.Config = @{ Metadata = @{ RunId = $candidateRunId } }
      $maesterInvokeParameters.SkipPack = $true
      $maesterInvokeParameters.SkipGraphConnect = $true
      $maesterInvokeParameters.ExcludeTestId = @($profile.Excluded | Sort-Object)
      $pesterWitnessPath = Join-Path $tempRoot 'pester-engine.nunit3.xml'
      if (Test-Path -LiteralPath $pesterWitnessPath) { throw 'assessment.v3.engineWitnessAlreadyExists' }
      # Maester 3.0.0 replaces JUnit XML with its converted rows. NUnit3
      # remains owned by Pester 6.2.0 and records failed discovery and setup.
      $pesterConfig.TestResult.OutputFormat = 'NUnit3'
      $pesterConfig.TestResult.OutputPath = $pesterWitnessPath
      $pesterInvocationStartedAt = [datetimeoffset]::UtcNow
      $nativePlan = $null
      $maesterOutput = @(Invoke-Maester300WithPlan -Parameters $maesterInvokeParameters -NativePlan ([ref]$nativePlan) 2>&1)
    }
    elseif ($EnableCustomTests) {
      Assert-MaesterCustomComposite -TestsPath $testsPath -ExpectedInventory $customInventory -ErrorAction Stop
      $assessmentInvocationErrors = @()
      $maesterOutput = @(Invoke-Maester @maesterInvokeParameters -ErrorVariable assessmentInvocationErrors 2>&1)
      Assert-Maester230EntitlementReads -TestsPath $testsPath -InvocationErrors $assessmentInvocationErrors
      if (@($maesterOutput | Where-Object { $_ -is [Management.Automation.ErrorRecord] }).Count) {
        throw 'custom.maesterInvocationErrors'
      }
    }
    else {
      $assessmentInvocationErrors = @()
      $maesterOutput = @(Invoke-Maester @maesterInvokeParameters -ErrorVariable assessmentInvocationErrors 2>&1)
      Assert-Maester230EntitlementReads -TestsPath $testsPath -InvocationErrors $assessmentInvocationErrors
      if ($maesterOutput.Where({ $_ -is [System.Management.Automation.ErrorRecord] }, 'First').Count) {
        throw 'assessment.errorStream'
      }
    }
  }
}
catch {
  $invocationException = $_.Exception
  if ($EnableApprovedDrift) {
    $failure = [InvalidOperationException]::new('drift.runFailed')
    $failure.Data['InvocationException'] = $invocationException
    throw $failure
  }
  if ($EnableCustomTests) { throw 'custom.invocationFailed' }
  throw "Invoke-Maester failed: $($invocationException.Message)"
}
finally {
  $restoreDriftRoot = if ($null -eq $previousDriftRoot) { [System.Management.Automation.Language.NullString]::Value } else { $previousDriftRoot }
  [Environment]::SetEnvironmentVariable('MAESTER_FOLDER_DRIFT', $restoreDriftRoot, 'Process')
}
Write-Output 'Invoke-Maester execution completed.'

# ──────────────────────────────────────────────
# Locate generated report
# ──────────────────────────────────────────────

if ($EnableApprovedDrift) {
  $outputHtmlPath = $approvedDriftRunResult.OutputHtmlPath
  if (-not (Test-Path -LiteralPath $outputHtmlPath -PathType Leaf)) { throw 'Invoke-Maester did not generate a nonempty HTML report.' }
  Write-Output "Using generated HTML report: $outputHtmlPath"
}
elseif ($EnableMaester300Evidence) {
  $verifiedReportBytes = $null
  $assessmentEvidence = Get-Maester300AssessmentEvidence -Output $maesterOutput -RunId $candidateRunId `
    -OutputDirectory $tempRoot -JunitPath $junitPath -PesterWitnessPath $pesterWitnessPath -PesterInvocationStartedAt $pesterInvocationStartedAt -ExpectedTenantIds $candidateTenantIds `
    -EnabledWorkloads $enabledWorkloads -NativePlan $nativePlan -VerifiedReportBytes ([ref]$verifiedReportBytes) -ErrorAction Stop
}
else {
  $outputHtmlPath = Join-Path $tempRoot 'assessment.html'
  $assessmentEvidence = Get-MaesterAssessmentEvidence -Output $maesterOutput -JunitPath $junitPath -TestsPath $testsPath -ReportPath $outputHtmlPath -ErrorAction Stop
}

if ($EnableCustomTests) {
  $customEvidence = Get-MaesterCustomEvidence -Package $customPackage -Output $maesterOutput -TestsPath $testsPath -ErrorAction Stop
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

  $datedArchiveBlob = if ($EnableMaester300Evidence) { "maester-report-$executionName-$candidateRunId.html.gz" } else { "maester-report-$timestamp.html.gz" }
  $compressedArchivePath = Join-Path -Path $tempRoot -ChildPath $datedArchiveBlob
  try {
    Compress-GzipFile @reportSource -OutputPath $compressedArchivePath
    Set-BlobContent -AccountName $StorageAccountName -Container $ExportContainer -BlobName $datedArchiveBlob -SourcePath $compressedArchivePath -StorageToken $storageToken -ContentType 'application/gzip' -AccessTier 'Cool' -ContentEncoding 'gzip'
    $publication.Archive = 'Published'
    Write-Output "Uploaded archived report (gzip): $datedArchiveBlob"
  }
  catch {
    if ($EnableMaester300Evidence) { throw 'assessment.v3.archivePublicationFailed' }
    $publication.Archive = 'Failed'
    Write-Warning "Archive upload failed: $($_.Exception.Message)"
  }

  try {
    Set-BlobContent -AccountName $StorageAccountName -Container $DashboardContainer -BlobName 'latest.html' @reportSource -StorageToken $storageToken -ContentType 'text/html' -AccessTier 'Cool'
    $publication.Latest = 'Published'
    Write-Output "Uploaded latest report pointer: latest.html"
  }
  catch {
    throw "Latest report upload failed: $($_.Exception.Message)"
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

if ($EnableMaester300Evidence) {
  $readbackPath = Join-Path $tempRoot 'report-readback'
  $blobHeaders = @{ Authorization = "Bearer $storageToken"; 'x-ms-version' = '2021-12-02' }
  $blobBase = "https://$StorageAccountName.blob.core.windows.net"
  $expected = @{ Path = $readbackPath; ExpectedSha256 = $assessmentEvidence.ReportSha256 }
  Assert-Maester300PublishedReport @expected -Uri "$blobBase/archive/$datedArchiveBlob" -Headers $blobHeaders -Archive
  Assert-Maester300PublishedReport @expected -Uri "$blobBase/latest/latest.html" -Headers $blobHeaders
  $assessmentEvidence.ReportReadback = [ordered]@{ StorageAccount = $StorageAccountName; ArchiveBlob = $datedArchiveBlob; LatestBlob = 'latest.html'; WebApp = $null }
  if ($WebAppName) {
    $webHeaders = @{ Authorization = "Bearer $(Get-PlainToken -ResourceUrl 'https://management.azure.com/')" }
    Assert-Maester300PublishedReport @expected -Uri "https://$WebAppName.scm.azurewebsites.net/api/vfs/site/wwwroot/index.html" -Headers $webHeaders
    $assessmentEvidence.ReportReadback.WebApp = $WebAppName
  }
}

# Publish only a sanitized, execution-specific attestation. Detailed reports and
# JUnit remain private; no tests, tenant data, tokens or exception text are logged.
if (-not $EnableApprovedDrift -and -not [string]::IsNullOrWhiteSpace($StorageAccountName)) {
  $validationReceipt = [ordered]@{
    SchemaVersion = 1; Kind = $(if ($EnableMaester300Evidence) { 'MaesterContainer300Assessment' } else { 'MaesterContainerAssessment' }); ExecutionName = $executionName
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
  if ($EnableCustomTests -and $tempRoot) {
    Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction Stop
  }
  if ($EnableMaester300Evidence) {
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
