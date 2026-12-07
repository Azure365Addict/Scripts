#requires -Version 5.1
# Offline tests only. Fake Graph commands avoid module installation and sign-in.
[CmdletBinding()]
param([string]$ReportScript)
$ErrorActionPreference = 'Stop'
if (-not $ReportScript) { $ReportScript = Join-Path $PSScriptRoot '../EntraID-Get-SmsVoiceRetirementReport.ps1' }
$report = (Resolve-Path -LiteralPath $ReportScript).ProviderPath
$output = Join-Path $PSScriptRoot 'offline-output'
function Assert($Condition, [string]$Message) { if (-not $Condition) { throw "FAIL: $Message" } }
function Test-User($Id, $Methods, $Passwordless, $Preferred = 'push') {
    [pscustomobject]@{
        id=$Id; userPrincipalName=($Id + '@example.invalid'); userDisplayName=$Id
        methodsRegistered=@($Methods); isPasswordlessCapable=$Passwordless
        isMfaCapable=$true; isAdmin=$false; userType='member'
        userPreferredMethodForSecondaryAuthentication=$Preferred
        systemPreferredAuthenticationMethods=@('push'); lastUpdatedDateTime='2026-12-01T10:00:00Z'
    }
}
function Test-Step($Method, [bool]$Succeeded = $true) {
    [pscustomobject]@{ authenticationMethod=$Method; succeeded=$Succeeded; authenticationStepDateTime='2026-12-06T10:00:00Z' }
}
function Test-SignIn($Id, $UserId, $Steps) {
    [pscustomobject]@{
        id=$Id; userId=$UserId; userPrincipalName=($UserId + '@example.invalid'); userDisplayName=$UserId
        createdDateTime='2026-12-06T10:00:00Z'; isInteractive=$true; authenticationDetails=@($Steps)
    }
}
$global:SmsVoiceTest = @{ Requests=@(); Mode='Normal'; Page=0; BadNextLink=$false }
function global:Get-Module { param($ListAvailable, $Name) [pscustomobject]@{ Name='Microsoft.Graph.Authentication' } }
function global:Import-Module { param($Name, $ErrorAction) }
function global:Get-MgContext { [pscustomobject]@{ AuthType='Delegated'; Environment='Global'; Scopes=@('AuditLog.Read.All') } }
function global:Invoke-MgGraphRequest {
    param($Method, $Uri, $OutputType, $ErrorAction)
    Assert ($Method -ceq 'GET') 'Every Graph operation is GET'
    $global:SmsVoiceTest.Requests += $Uri
    if ($global:SmsVoiceTest.Mode -eq 'Fail') { throw 'Simulated permission failure' }
    if ($Uri -like '*userRegistrationDetails*') {
        if ($global:SmsVoiceTest.Mode -eq 'Empty') { return [pscustomobject]@{ value=@() } }
        if ($global:SmsVoiceTest.BadNextLink) {
            return [pscustomobject]@{ value=@(); '@odata.nextLink'='https://untrusted.example.invalid/next' }
        }
        if ($Uri -like '*page=2') {
            $unknown = Test-User 'unknown' @('futureMethod') $null
            $unknown.PSObject.Properties.Remove('isPasswordlessCapable')
            $formula = Test-User 'formula' @('email') $false
            $formula.userDisplayName='=HYPERLINK("https://example.invalid","click")'
            return [pscustomobject]@{ value=@((Test-User 'sms-known' @('mobilePhone','fido2SecurityKey') $true 'sms'),$unknown,$formula) }
        }
        return [pscustomobject]@{
            value=@((Test-User 'phone-only-signal' @('mobilePhone','email') $false 'sms'),(Test-User 'voice-used' @('officePhone') $false 'voiceOffice'))
            '@odata.nextLink'='https://graph.microsoft.com/v1.0/reports/authenticationMethods/userRegistrationDetails?page=2'
        }
    }
    if ($Uri -like '*beta/auditLogs/signIns*') {
        if ($Uri -notlike '*page=2') {
            # Reproduce the server rejection from the first tenant pilot, rather
            # than letting the fake Graph accept every possible query string.
            $query = [uri]::UnescapeDataString(([uri]$Uri).Query)
            if ($query.Contains('$select=') -or $query -match 'isInteractive\s+eq') {
                throw 'Unsupported Query: use the documented time-range request without projection or an isInteractive filter.'
            }
            Assert ($query -match '\$filter=createdDateTime ge \d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z and createdDateTime le \d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z(?:&|$)') 'Date-bounded sign-in request'
        }
        if ($Uri -like '*page=2') {
            $nonInteractive = Test-SignIn 'event7' 'voice-used' @((Test-Step 'SMS'))
            $nonInteractive.isInteractive = $false
            return [pscustomobject]@{ value=@(
                $nonInteractive,
                (Test-SignIn 'event4' 'outside' @((Test-Step 'SMS'))),
                (Test-SignIn 'event5' 'unknown' @()),
                (Test-SignIn 'event6' '' @((Test-Step 'SMS')))
            ) }
        }
        return [pscustomobject]@{
            value=@(
                (Test-SignIn 'event1' 'voice-used' @((Test-Step 'Voice'),(Test-Step 'SMS' $false))),
                (Test-SignIn 'event2' 'sms-known' @((Test-Step 'Text message'),(Test-Step 'Satisfied by token'))),
                (Test-SignIn 'event3' 'phone-only-signal' @((Test-Step 'Phone call' $false)))
            )
            '@odata.nextLink'='https://graph.microsoft.com/beta/auditLogs/signIns?page=2'
        }
    }
    throw "Unexpected test request: $Uri"
}
try {
    $first = & $report -UseExistingConnection -OutputDirectory $output
    $csv = @(Import-Csv -LiteralPath $first.UsersCsv)
    $summary = Get-Content -LiteralPath $first.SummaryJson -Raw | ConvertFrom-Json
    Assert ($csv.Count -eq 5) 'All registration pages included'
    Assert ($global:SmsVoiceTest.Requests.Count -eq 2) 'Default mode avoids beta and sign-in logs'
    Assert ($summary.UsageCoverage -eq 'NotRequested' -and $null -eq $summary.ObservedPhoneUsers) 'Unqueried usage stays unknown'
    Assert (($csv | Where-Object UserId -eq 'unknown').PasswordlessCapableReported -eq 'Unknown') 'Missing booleans remain unknown'
    Assert (($csv | Where-Object UserId -eq 'formula').DisplayName.StartsWith("'=")) 'CSV formula neutralized'
    Assert ((Get-Content -LiteralPath $first.OverviewHtml -Raw) -notmatch 'phone-only-signal@example') 'HTML contains no user identities'
    Write-Output 'PASS: pagination, registration-only coverage, missing values, CSV safety, aggregate HTML'

    $withUsage = & $report -UseExistingConnection -OutputDirectory $output -IncludeSignIns -Days 7
    $csv = @(Import-Csv -LiteralPath $withUsage.UsersCsv)
    $summary = Get-Content -LiteralPath $withUsage.SummaryJson -Raw | ConvertFrom-Json
    Assert ($csv.Count -eq 6) 'Usage-only users retained'
    Assert (($csv | Where-Object UserId -eq 'voice-used').SuccessfulVoiceSteps -eq '1') 'Successful voice step counted'
    Assert (($csv | Where-Object UserId -eq 'voice-used').SuccessfulSmsSteps -eq '0') 'Failed SMS step excluded'
    Assert (($csv | Where-Object UserId -eq 'sms-known').SuccessfulSmsSteps -eq '1') 'SMS alias counted'
    Assert (($csv | Where-Object UserId -eq 'phone-only-signal').Evidence -eq 'RegistrationOrPreferenceOnly') 'Registered phone does not imply use'
    Assert (($csv | Where-Object UserId -eq 'outside').ReviewPriority -eq 'Review_MissingRegistrationRecord') 'Missing registration row is explicit'
    Assert ($summary.ObservedPhoneUsers -eq 3) 'Three users have observed phone steps'
    Assert ($summary.RecordsWithoutAuthenticationDetails -eq 1 -and $summary.RecordsWithoutUserId -eq 1) 'Coverage gaps counted'
    Assert ($summary.NonInteractiveRecordsSkipped -eq 1 -and $summary.SignInRecordsProcessed -eq 6) 'Non-interactive results excluded defensively'
    Write-Output 'PASS: supported query regression, beta opt-in, pagination, interactive-only usage, joins and coverage'

    $global:SmsVoiceTest.Mode='Empty'
    $empty = & $report -UseExistingConnection -OutputDirectory $output
    $summary = Get-Content -LiteralPath $empty.SummaryJson -Raw | ConvertFrom-Json
    Assert ($summary.OutputUsers -eq 0 -and $summary.RegistrationUsers -eq 0) 'Empty tenant report is valid'
    Write-Output 'PASS: empty collection'

    $global:SmsVoiceTest.Mode='Fail'
    $before=@(Get-ChildItem -LiteralPath $output -Directory).Count
    $failed=$false
    try { & $report -UseExistingConnection -OutputDirectory $output | Out-Null } catch { $failed=$true }
    Assert ($failed -and @(Get-ChildItem -LiteralPath $output -Directory).Count -eq $before) 'API failures do not produce completed reports'

    $global:SmsVoiceTest.Mode='Normal'; $global:SmsVoiceTest.BadNextLink=$true
    $failed=$false
    try { & $report -UseExistingConnection -OutputDirectory $output | Out-Null } catch { $failed=$_.Exception.Message -like '*pagination host*' }
    Assert $failed 'Untrusted pagination host rejected'
    Write-Output 'PASS: permission errors and untrusted pagination fail closed'
    Write-Output ('ALL OFFLINE TESTS PASSED. Example output: ' + $withUsage.OverviewHtml)
} finally {
    foreach ($name in @('Get-Module','Import-Module','Get-MgContext','Invoke-MgGraphRequest')) { Remove-Item -LiteralPath ('Function:\' + $name) -ErrorAction SilentlyContinue }
    Remove-Variable SmsVoiceTest -Scope Global -ErrorAction SilentlyContinue
}
