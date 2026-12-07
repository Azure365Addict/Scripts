#requires -Version 5.1
<#
.SYNOPSIS
Export SMS/voice migration review signals from Microsoft Entra ID.
.DESCRIPTION
Read-only Graph report for the PUBLIC Microsoft cloud. Registration uses v1.0.
Optional sign-in authentication details use BETA and can change. This is a
review queue, not proof of effective policy scope, lockout or migration readiness.
Requires Microsoft.Graph.Authentication, AuditLog.Read.All (admin consent),
an appropriate Entra reader role (for example Reports Reader), and P1/P2 licensing.
No tenant identifiers, application secrets or phone numbers are embedded/exported.
CSV contains user identifiers and must stay private. All Graph requests are GET.
.PARAMETER IncludeSignIns
Opt in to the beta sign-in API. Counts successful SMS/voice authentication steps
within returned interactive sign-in records; it does not count complete sessions
or require the overall sign-in to have succeeded. Not an SSPR usage report.
.PARAMETER Days
Requested lookback, 1-30 days. Retention and ingestion delay can reduce coverage.
.PARAMETER UseExistingConnection
Reuse an existing delegated Graph connection in the Global cloud. Otherwise,
interactive authentication uses process-scoped context and AuditLog.Read.All.
.EXAMPLE
.\EntraID-Get-SmsVoiceRetirementReport.ps1
.EXAMPLE
.\EntraID-Get-SmsVoiceRetirementReport.ps1 -IncludeSignIns -Days 7
.NOTES
Version: 1.1.1. Retirement guidance reviewed 2026-12-07.
Tested with simulated Graph responses; validate against a pilot tenant before use.
No policy, group, user or authentication-method changes are made.
Output files are created directly in the current working directory. Sign-ins
are read in six-hour windows, 100 records per page, with visible progress.
Each request has a 60-second timeout and at most one SDK retry. The previous
Graph request settings are restored after collection, including on failure.
.LINK
https://learn.microsoft.com/entra/identity/authentication/concept-sms-voice-retirement
.LINK
https://learn.microsoft.com/graph/api/authenticationmethodsroot-list-userregistrationdetails
.LINK
https://learn.microsoft.com/graph/api/resources/signin?view=graph-rest-beta
#>
[CmdletBinding()]
param(
    [switch]$IncludeSignIns,
    [ValidateRange(1,30)][int]$Days = 7,
    [switch]$UseExistingConnection
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-ReportProperty($Object, [string]$Name, $Default = $null) {
    if ($null -eq $Object) { return $Default }
    if ($Object -is [Collections.IDictionary]) {
        if ($Object.Contains($Name)) { return $Object[$Name] }
        return $Default
    }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property) { return $Default }
    return $property.Value
}

function Get-ReportGraphPage([string]$Uri, [string]$Activity = 'Registration inventory') {
    $seen = @{}
    $pageNumber = 0
    $received = 0
    $previous = Get-MgRequestContext
    $restore = @{
        ClientTimeout = [int]([timespan]$previous.ClientTimeout).TotalSeconds
        RetryDelay = [int]$previous.RetryDelay
        MaxRetry = [int]$previous.MaxRetry
        RetriesTimeLimit = [int]([timespan]$previous.RetriesTimeLimit).TotalSeconds
    }
    try {
    Set-MgRequestContext -ClientTimeout 60 -MaxRetry 1 -RetryDelay 3 -RetriesTimeLimit 30 | Out-Null
    while ($Uri) {
        $address = $null
        if (-not [uri]::TryCreate($Uri, [UriKind]::Absolute, [ref]$address) -or $address.Scheme -ne 'https' -or $address.Host -ne 'graph.microsoft.com' -or $address.UserInfo) {
            throw 'Unexpected Graph pagination host. Stopped before sending another request.'
        }
        # SDK 2.41.x rewrites its session environment for absolute request URLs.
        # Rebuilding its HTTP client can then fail with Invalid URI. Keep the
        # absolute host validation above, but pass a relative URI to the SDK.
        $sdkRequestUri = [uri]::new($address.PathAndQuery, [UriKind]::Relative)
        if ($seen.ContainsKey($Uri)) { throw 'Repeated Graph nextLink. Report stopped.' }
        $seen[$Uri] = $true
        $pageNumber++
        $status = "$Activity | page $pageNumber | $received records received"
        Write-Progress -Id 1 -Activity 'SMS/Voice report: reading Graph' -Status $status
        Write-Host ('[{0}] {1} - requesting page (timeout 60s, at most one retry)...' -f (Get-Date -Format 'HH:mm:ss'), $status)
        $timer = [Diagnostics.Stopwatch]::StartNew()
        try {
            $page = Invoke-MgGraphRequest -Method GET -Uri $sdkRequestUri -OutputType PSObject -ErrorAction Stop
        } catch {
            throw "Graph request failed in $Activity, page $pageNumber. No completed report was exported. $($_.Exception.Message)"
        } finally { $timer.Stop() }
        $hasCollection = if ($page -is [Collections.IDictionary]) { $page.Contains('value') } else { $null -ne $page.PSObject.Properties['value'] }
        if (-not $hasCollection -or $null -eq $page.value) { throw 'Graph response contains no collection. No completed report was written.' }
        $records = @(Get-ReportProperty $page 'value')
        $received += $records.Count
        Write-Host ('[{0}] Page {1}: {2} records in {3:N1}s; total {4}.' -f (Get-Date -Format 'HH:mm:ss'), $pageNumber, $records.Count, $timer.Elapsed.TotalSeconds, $received)
        foreach ($record in $records) { $record }
        $Uri = [string](Get-ReportProperty $page '@odata.nextLink' '')
    }
    } finally {
        Set-MgRequestContext @restore | Out-Null
        Write-Progress -Id 1 -Activity 'SMS/Voice report: reading Graph' -Completed
    }
}

function ConvertTo-CsvText($Value) {
    $text = [string]$Value
    # Neutralize spreadsheet formulas, including control/whitespace prefixes.
    if ($text -match '^[\s\x00-\x1f]*[=+@-]' -or $text -match '^[\t\r\n]') { return "'" + $text }
    return $text
}

function ConvertTo-ReportBoolean($Value) {
    if ($Value -is [bool]) { return $Value }
    return 'Unknown'
}

$module = Get-Module -ListAvailable Microsoft.Graph.Authentication | Select-Object -First 1
if (-not $module) { throw 'Install the prerequisite first: Install-Module Microsoft.Graph.Authentication -Scope CurrentUser' }
Import-Module Microsoft.Graph.Authentication -ErrorAction Stop
if (-not $UseExistingConnection) {
    Connect-MgGraph -Scopes 'AuditLog.Read.All' -Environment Global -ContextScope Process -NoWelcome -ErrorAction Stop | Out-Null
}
$context = Get-MgContext
if (-not $context -or $context.AuthType -ne 'Delegated' -or $context.Environment -ne 'Global') {
    throw 'A delegated Graph connection in the Global cloud is required. Check the selected account and tenant in the sign-in dialog.'
}
if (@($context.Scopes) -notcontains 'AuditLog.Read.All') { throw 'The connection needs consent for AuditLog.Read.All.' }

$snapshot = [DateTimeOffset]::UtcNow
$windowEnd = $snapshot.ToString('yyyy-MM-ddTHH:mm:ssZ')
$windowStart = $snapshot.AddDays(-$Days).ToString('yyyy-MM-ddTHH:mm:ssZ')
Write-Host '[1/3] Reading authentication method registrations...'
$users = @(Get-ReportGraphPage 'https://graph.microsoft.com/v1.0/reports/authenticationMethods/userRegistrationDetails')
Write-Host ('Registration inventory complete: {0} users.' -f $users.Count)
$usage = @{}
$processedSignIns = 0
$missingDetails = 0
$missingUserId = 0
$nonInteractiveSkipped = 0
$duplicatesSkipped = 0
$seenEventIds = New-Object 'Collections.Generic.HashSet[string]'
$usageStatus = 'NotRequested'
if ($IncludeSignIns) {
    Write-Warning 'Sign-in authentication details use Microsoft Graph BETA. They can change and are not a production-stable API contract.'
    # Use the documented date-range request. The endpoint returns interactive
    # sign-ins by default; do not combine this with $select/isInteractive filters.
    # Full responses stay in memory; only the declared CSV fields are exported.
    $windowCount = $Days * 4
    Write-Host ("[2/3] Reading $Days days of sign-ins in $windowCount six-hour windows. This can take time in a busy tenant; Ctrl+C cancels the run.")
    for ($windowIndex = 0; $windowIndex -lt $windowCount; $windowIndex++) {
    $to = $snapshot.AddHours(-6 * $windowIndex).ToString('yyyy-MM-ddTHH:mm:ssZ')
    $from = $snapshot.AddHours(-6 * ($windowIndex + 1)).ToString('yyyy-MM-ddTHH:mm:ssZ')
    # Inclusive bounds use only documented ge/le operators. De-duplicate IDs at
    # boundaries (and across pages) before counting authentication steps.
    $filter = "createdDateTime ge $from and createdDateTime le $to"
    $uri = 'https://graph.microsoft.com/beta/auditLogs/signIns?$filter=' + [uri]::EscapeDataString($filter) + '&$top=100'
    $activity = 'Usage window {0}/{1}: {2} to {3} UTC' -f ($windowIndex + 1), $windowCount, $from, $to
    Get-ReportGraphPage $uri $activity | ForEach-Object {
        $event = $_
        $eventId = [string](Get-ReportProperty $event 'id' '')
        if (-not $eventId) { throw 'Sign-in record has no ID; cannot de-duplicate the collection safely. No report was exported.' }
        if (-not $seenEventIds.Add($eventId)) { $duplicatesSkipped++; return }
        if ((Get-ReportProperty $event 'isInteractive') -eq $false) {
            $nonInteractiveSkipped++
            return # Skip this ForEach-Object input record, not the remaining pages.
        }
        $processedSignIns++
        $details = @(Get-ReportProperty $event 'authenticationDetails' @())
        if ($details.Count -eq 0) { $missingDetails++ }
        $userId = [string](Get-ReportProperty $event 'userId' '')
        if (-not $userId) { $missingUserId++ }
        else {
            foreach ($step in $details) {
                # Do not infer use from default methods or token-satisfied steps.
                if ((Get-ReportProperty $step 'succeeded') -ne $true) { continue }
                $method = ([string](Get-ReportProperty $step 'authenticationMethod' '')).Trim()
                $kind = switch -Regex ($method) {
                    '^(SMS|Text message)$' { 'Sms'; break }
                    '^(Voice|Phone call)$' { 'Voice'; break }
                    default { '' }
                }
                if (-not $kind) { continue }
                if (-not $usage.ContainsKey($userId)) {
                    $usage[$userId] = @{
                        Sms = 0; Voice = 0; Last = $null
                        UPN = [string](Get-ReportProperty $event 'userPrincipalName' '')
                        Name = [string](Get-ReportProperty $event 'userDisplayName' '')
                    }
                }
                $usage[$userId][$kind]++
                $when = [string](Get-ReportProperty $step 'authenticationStepDateTime' '')
                if (-not $when) { $when = [string](Get-ReportProperty $event 'createdDateTime' '') }
                if ($when) {
                    $date = [DateTimeOffset]::Parse($when, [Globalization.CultureInfo]::InvariantCulture)
                    if ($null -eq $usage[$userId].Last -or $date -gt $usage[$userId].Last) { $usage[$userId].Last = $date }
                }
            }
        }
    }
    Write-Host ('Window complete. Unique interactive records processed: {0}; users with successful phone steps: {1}.' -f $processedSignIns, $usage.Count)
    }
    $usageStatus = 'QueriedAvailableInteractiveLogs_Beta'
}

# Join on object ID, not on UPN; guest UPN formats can differ between reports.
$inventory = @{}
foreach ($user in $users) {
    $id = [string](Get-ReportProperty $user 'id' '')
    if (-not $id) { throw 'Registration record has no user ID. Report stopped.' }
    if ($inventory.ContainsKey($id)) { throw 'Duplicate registration user ID. Report stopped.' }
    $inventory[$id] = $user
}
$allIds = @(@($inventory.Keys) + @($usage.Keys) | Sort-Object -Unique)
$rows = @(
    foreach ($id in $allIds) {
        $registered = $inventory.ContainsKey($id)
        $user = if ($registered) { $inventory[$id] } else { $null }
        $observed = if ($usage.ContainsKey($id)) { $usage[$id] } else { @{ Sms=0; Voice=0; Last=$null; UPN=''; Name='' } }
        $methods = @(Get-ReportProperty $user 'methodsRegistered' @())
        $phone = @($methods | Where-Object { $_ -in @('mobilePhone','alternateMobilePhone','officePhone') }).Count -gt 0
        $preferred = [string](Get-ReportProperty $user 'userPreferredMethodForSecondaryAuthentication' '')
        $systemPreferred = @(Get-ReportProperty $user 'systemPreferredAuthenticationMethods' @())
        $phonePreferred = $preferred -in @('sms','voiceMobile','voiceAlternateMobile','voiceOffice')
        $systemPhone = @($systemPreferred | Where-Object { $_ -in @('sms','voiceMobile','voiceAlternateMobile','voiceOffice') }).Count -gt 0
        $passwordless = ConvertTo-ReportBoolean (Get-ReportProperty $user 'isPasswordlessCapable')
        $recent = ($observed.Sms + $observed.Voice) -gt 0
        $signal = if ($recent) { 'ObservedPhoneStep' } elseif ($phone -or $phonePreferred -or $systemPhone) { 'RegistrationOrPreferenceOnly' } else { 'NoPhoneSignalInAvailableData' }
        $priority = if (-not $registered) { 'Review_MissingRegistrationRecord' }
            elseif ($recent -and $passwordless -eq $false) { '1_ObservedPhone_NoPasswordlessCapabilityReported' }
            elseif (($phone -or $phonePreferred -or $systemPhone) -and $passwordless -eq $false) { '2_PhoneSignal_NoPasswordlessCapabilityReported' }
            elseif ($recent) { '3_ObservedPhone_ReviewAlternatives' }
            elseif ($phone -or $phonePreferred -or $systemPhone) { '4_PhoneSignal_ReviewAlternatives' }
            else { '5_NoPhoneSignal_NotAClearance' }
        [pscustomobject][ordered]@{
            ReviewPriority = $priority
            UserId = ConvertTo-CsvText $id
            UserPrincipalName = ConvertTo-CsvText (Get-ReportProperty $user 'userPrincipalName' $observed.UPN)
            DisplayName = ConvertTo-CsvText (Get-ReportProperty $user 'userDisplayName' $observed.Name)
            RegistrationRecordPresent = $registered
            UserType = ConvertTo-CsvText (Get-ReportProperty $user 'userType' 'Unknown')
            IsAnyAdminReported = ConvertTo-ReportBoolean (Get-ReportProperty $user 'isAdmin')
            MethodsRegistered = ConvertTo-CsvText ($methods -join '; ')
            PhoneMethodRegistered = $phone
            PreferredMfaMethod = ConvertTo-CsvText $preferred
            PreferredMfaIsPhone = $phonePreferred
            SystemPreferredMethods = ConvertTo-CsvText ($systemPreferred -join '; ')
            SystemPreferredIncludesPhone = $systemPhone
            MfaCapableReported = ConvertTo-ReportBoolean (Get-ReportProperty $user 'isMfaCapable')
            PasswordlessCapableReported = $passwordless
            Evidence = $signal
            UsageCoverage = $usageStatus
            SuccessfulSmsSteps = $(if ($IncludeSignIns) { $observed.Sms } else { $null })
            SuccessfulVoiceSteps = $(if ($IncludeSignIns) { $observed.Voice } else { $null })
            LastObservedPhoneStepUtc = $(if ($observed.Last) { $observed.Last.ToUniversalTime().ToString('o') } else { '' })
            RegistrationReportUpdatedUtc = ConvertTo-CsvText (Get-ReportProperty $user 'lastUpdatedDateTime' '')
        }
    }
) | Sort-Object ReviewPriority, UserPrincipalName
$rows = @($rows | Where-Object { $null -ne $_ })
$summary = [ordered]@{
    ScriptVersion = '1.1.1'; GeneratedUtc = $snapshot.ToString('o')
    RegistrationApi = 'v1.0'; SignInApi = $(if ($IncludeSignIns) { 'beta' } else { 'NotRequested' })
    UsageCoverage = $usageStatus; RequestedWindowStartUtc = $windowStart; RequestedWindowEndUtc = $windowEnd
    RegistrationUsers = $users.Count; OutputUsers = $rows.Count
    PhoneRegistrationUsers = @($rows | Where-Object PhoneMethodRegistered).Count
    PhonePreferredUsers = @($rows | Where-Object PreferredMfaIsPhone).Count
    ObservedPhoneUsers = $(if ($IncludeSignIns) { @($rows | Where-Object { $_.Evidence -eq 'ObservedPhoneStep' }).Count } else { $null })
    SignInRecordsProcessed = $processedSignIns; RecordsWithoutAuthenticationDetails = $missingDetails; RecordsWithoutUserId = $missingUserId
    NonInteractiveRecordsSkipped = $nonInteractiveSkipped
    DuplicateSignInRecordsSkipped = $duplicatesSkipped
    RequestTimeoutSeconds = 60; MaximumSdkRetries = 1; SignInPageSize = 100; SignInWindowHours = 6
    Scope = 'Public cloud, available enabled-user registration records and optional interactive sign-in steps. No effective policy, role-exception, SSPR, provider or CA analysis.'
    Limitations = 'No phone signal is not proof of readiness. Passwordless capability is not proof of phishing resistance. Disabled/deleted users can be missing. Retention and reporting delay apply. No per-user retirement deadline is calculated.'
    Validation = 'Tested with synthetic responses only; tenant validation required.'
}

# Write only after every requested Graph page has been retrieved successfully.
Write-Host '[3/3] Writing report files in the current working directory...'
$folder = (Get-Location).ProviderPath
$prefix = 'SmsVoice-' + $snapshot.ToString('yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N').Substring(0,8)
$csvPath = Join-Path $folder ($prefix + '-Users.csv')
if ($rows.Count) { $rows | Export-Csv -LiteralPath $csvPath -NoTypeInformation -Encoding UTF8 }
else { [IO.File]::WriteAllText($csvPath, '"ReviewPriority","UserId","UserPrincipalName"' + [Environment]::NewLine, (New-Object Text.UTF8Encoding($true))) }
$jsonPath = Join-Path $folder ($prefix + '-Summary.json')
[IO.File]::WriteAllText($jsonPath, ($summary | ConvertTo-Json -Depth 5), (New-Object Text.UTF8Encoding($false)))
$encode = { param($Text) [Net.WebUtility]::HtmlEncode([string]$Text) }
$cards = foreach ($key in @('RegistrationUsers','PhoneRegistrationUsers','PhonePreferredUsers','ObservedPhoneUsers')) {
    $cardValue = if ($key -eq 'ObservedPhoneUsers' -and -not $IncludeSignIns) { 'Not queried' } else { $summary[$key] }
    '<div class="card"><strong>' + (& $encode $cardValue) + '</strong><span>' + (& $encode $key) + '</span></div>'
}
$html = @"
<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>SMS and Voice migration review</title>
<style>body{font:16px/1.6 system-ui,sans-serif;background:#f3f6fb;color:#152842;margin:0}main{max-width:1050px;margin:auto;padding:40px 24px}h1{line-height:1.15;font-size:38px}small{color:#53677e}.cards{display:flex;flex-wrap:wrap;gap:14px}.card{background:white;border:1px solid #d6e0ed;border-radius:12px;padding:20px;flex:1;min-width:190px}.card strong{display:block;color:#1264a3;font-size:38px}.card span{font-size:13px;overflow-wrap:anywhere}.note{border-left:4px solid #d78a22;background:#fff7e8;padding:18px}code{overflow-wrap:anywhere}a{color:#1264a3}</style></head><body><main>
<small>AZURE 365 ADDICT / PRIVATE OPERATIONAL REPORT</small><h1>SMS &amp; Voice<br>Migration review</h1>
<p>Generated UTC: $(& $encode $summary.GeneratedUtc)</p><div class="cards">$($cards -join '')</div>
<h2>Coverage</h2><p>Sign-in collection: <strong>$(& $encode $usageStatus)</strong>.<br>Requested UTC window: $windowStart to $windowEnd.<br>Interactive records processed: $processedSignIns. Without authentication details: $missingDetails. Without user ID: $missingUserId. Non-interactive records skipped: $nonInteractiveSkipped. Duplicate records skipped: $duplicatesSkipped.</p>
<p class="note">Review queue only. A registered phone is not proof of SMS/voice use. No observed use is not proof of readiness. Passwordless capability is not a phishing-resistance certificate. The optional usage data comes from Graph beta.</p>
<h2>Use the results</h2><p>Open the matching <code>$prefix-Users.csv</code> locally and start with priorities 1 and 2. Confirm policy scope, working alternatives and each user's applicable deadline before contacting users or changing policy. The matching <code>$prefix-Summary.json</code> records coverage and limitations.</p>
<p>$(& $encode $summary.Scope)</p><p>$(& $encode $summary.Limitations)</p>
<h2>Retirement reference</h2><p>Microsoft-provided SMS/voice delivery: 1 February 2027 for most users; 1 July 2027 for Global Administrators and external users. Internal guests remain in the February group. This report does not determine membership of these exceptions.</p>
<p>Guidance reviewed 7 December 2026. Recheck <a href="https://learn.microsoft.com/entra/identity/authentication/concept-sms-voice-retirement">Microsoft's current retirement guidance</a> before acting.</p>
<p><strong>Keep Users.csv private:</strong> it contains user identifiers. Do not upload tenant output to a public repository. This HTML contains aggregate counts only.</p>
</main></body></html>
"@
$htmlPath = Join-Path $folder ($prefix + '-Overview.html')
[IO.File]::WriteAllText($htmlPath, $html, (New-Object Text.UTF8Encoding($false)))
[pscustomobject]@{ ReportDirectory=$folder; UsersCsv=$csvPath; OverviewHtml=$htmlPath; SummaryJson=$jsonPath; UsageCoverage=$usageStatus }
