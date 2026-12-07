#requires -Version 5.1
<#
Read-only MFA inventory. Requires Microsoft.Graph.Authentication, User.Read.All,
AuditLog.Read.All, an appropriate Entra reader role and P1/P2 reporting access.
Action Needed = enabled account with SMS/Voice as its user-selected MFA default,
or an enabled account missing registration data (manual review required).
System-preferred MFA can override the user preference. This is not a usage report.
Version 2.0.2. Semicolon CSV is saved in the current folder; keep user data private.
#>
$ErrorActionPreference = 'Stop'
Import-Module Microsoft.Graph.Authentication -ErrorAction Stop
Connect-MgGraph -Scopes 'User.Read.All','AuditLog.Read.All' -Environment Global -ContextScope Process -ClientTimeout 60 -NoWelcome | Out-Null

function Get-GraphRows([string]$Path, [string]$Activity) {
    $count = 0; $pageNumber = 0
    do {
        # Validate pagination URLs; relative SDK requests preserve its environment.
        if ($Path -match '^https://') {
            $address = [uri]$Path
            if ($address.Host -ne 'graph.microsoft.com') { throw 'Unexpected pagination host.' }
            $Path = $address.PathAndQuery
        }
        if (-not $Path.StartsWith('/v1.0/')) { throw 'Unexpected Graph API path.' }
        Write-Progress -Id 1 -Activity $Activity -Status "Page $($pageNumber + 1) | $count records received" -PercentComplete -1
        $page = Invoke-MgGraphRequest -Method GET -Uri ([uri]::new($Path, [UriKind]::Relative)) -OutputType PSObject
        $count += @($page.value).Count; $pageNumber++
        $page.value
        $Path = $page.'@odata.nextLink'
    } while ($Path)
}

try {
$users = @(Get-GraphRows '/v1.0/users?$select=id,displayName,userPrincipalName,accountEnabled&$top=999' '1/3 - Reading users')
$mfaById = @{}
Get-GraphRows '/v1.0/reports/authenticationMethods/userRegistrationDetails' '2/3 - Reading MFA registrations' | ForEach-Object { $mfaById[$_.id] = $_ }

$labels = @{
    sms='SMS'; voiceMobile='Voice'; voiceAlternateMobile='Voice'; voiceOffice='Voice'
    push='Microsoft Authenticator'; oath='OATH'; none='none'
    mobilePhone='Mobile phone (SMS/Voice)'; alternateMobilePhone='Alternate phone (SMS/Voice)'; officePhone='Office phone (Voice)'
    microsoftAuthenticatorPush='Microsoft Authenticator'; microsoftAuthenticatorPasswordless='Microsoft Authenticator Passwordless'
    softwareOneTimePasscode='Software OATH'; hardwareOneTimePasscode='Hardware OATH'
    fido2SecurityKey='FIDO2 security key'; windowsHelloForBusiness='WHfB'; email='Email'
    passKeyDeviceBound='Device-bound passkey'; passKeySynced='Synced passkey'
    temporaryAccessPass='Temporary Access Pass'; securityQuestions='Security questions'
}
function Get-Label([string]$Value) { if ($labels.ContainsKey($Value)) { $labels[$Value] } else { $Value } }
function Csv-Text([string]$Value) { if ($Value -match '^[\s\x00-\x1f]*[=+@-]') { "'" + $Value } else { $Value } }

$processed = 0
$report = @($users | ForEach-Object {
    $processed++
    if ($processed % 100 -eq 0 -or $processed -eq 1 -or $processed -eq $users.Count) {
        Write-Progress -Id 1 -Activity '3/3 - Building CSV report' -Status "$processed / $($users.Count) users" -PercentComplete ([int](100 * $processed / [math]::Max(1, $users.Count)))
    }
    $user = $_
    if ($null -eq $user.accountEnabled) { throw 'Missing accountEnabled data. Check User.Read.All consent.' }
    $mfa = $mfaById[$user.id]
    $default = if ($mfa) { [string]$mfa.userPreferredMethodForSecondaryAuthentication } else { '' }
    $methods = if ($mfa) { (@($mfa.methodsRegistered | ForEach-Object { Get-Label $_ } | Sort-Object -Unique) -join ', ') } else { 'Not available' }
    [pscustomobject][ordered]@{
        'User' = Csv-Text $user.displayName
        'UPN' = Csv-Text $user.userPrincipalName
        'Account Enabled' = if ($user.accountEnabled) { 'Yes' } else { 'No' }
        'Default MFA Method' = if ($mfa) { if ($default) { Get-Label $default } else { 'none' } } else { 'Not available' }
        'All Registered Methods' = Csv-Text $methods
        'Action Needed' = [bool]($user.accountEnabled -and (-not $mfa -or $default -in @('sms','voiceMobile','voiceAlternateMobile','voiceOffice')))
    }
} | Sort-Object User)

$file = Join-Path (Get-Location).ProviderPath ('SMS-Voice-Retirement-' + (Get-Date -Format 'yyyyMMdd-HHmmss-fff') + '.csv')
if (Test-Path -LiteralPath $file) { throw 'Report filename already exists. Run again to generate a new timestamp.' }
if ($report.Count) { $report | Export-Csv -LiteralPath $file -Delimiter ';' -NoTypeInformation -Encoding UTF8 }
else { '"User";"UPN";"Account Enabled";"Default MFA Method";"All Registered Methods";"Action Needed"' | Set-Content -LiteralPath $file -Encoding UTF8 }
} finally { Write-Progress -Id 1 -Activity 'SMS/Voice report' -Completed }
Write-Host ('Saved {0} users; Action Needed: {1}. File: {2}' -f $report.Count, @($report | Where-Object 'Action Needed').Count, $file)
