#requires -Version 5.1
<#
Read-only MFA inventory. Requires Microsoft.Graph.Authentication, User.Read.All,
AuditLog.Read.All, an appropriate Entra reader role and P1/P2 reporting access.
Action Needed = enabled account with SMS/Voice as its user-selected MFA default,
or an enabled account missing registration data (manual review required).
System-preferred MFA can override the user preference. This is not a usage report.
Version 2.0.0. CSV is saved in the current folder; keep user data private.
#>
$ErrorActionPreference = 'Stop'
Import-Module Microsoft.Graph.Authentication -ErrorAction Stop
Connect-MgGraph -Scopes 'User.Read.All','AuditLog.Read.All' -Environment Global -ContextScope Process -ClientTimeout 60 -NoWelcome | Out-Null

function Get-GraphRows([string]$Path) {
    do {
        # Validate pagination URLs; relative SDK requests preserve its environment.
        if ($Path -match '^https://') {
            $address = [uri]$Path
            if ($address.Host -ne 'graph.microsoft.com') { throw 'Unexpected pagination host.' }
            $Path = $address.PathAndQuery
        }
        if (-not $Path.StartsWith('/v1.0/')) { throw 'Unexpected Graph API path.' }
        $page = Invoke-MgGraphRequest -Method GET -Uri ([uri]::new($Path, [UriKind]::Relative)) -OutputType PSObject
        Write-Host ('Read {0} records...' -f @($page.value).Count)
        $page.value
        $Path = $page.'@odata.nextLink'
    } while ($Path)
}

Write-Host 'Reading users...'
$users = @(Get-GraphRows '/v1.0/users?$select=id,displayName,userPrincipalName,accountEnabled&$top=999')
Write-Host 'Reading MFA registrations...'
$mfaById = @{}
Get-GraphRows '/v1.0/reports/authenticationMethods/userRegistrationDetails' | ForEach-Object { $mfaById[$_.id] = $_ }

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

$report = @($users | ForEach-Object {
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
if ($report.Count) { $report | Export-Csv -LiteralPath $file -NoTypeInformation -Encoding UTF8 }
else { '"User","UPN","Account Enabled","Default MFA Method","All Registered Methods","Action Needed"' | Set-Content -LiteralPath $file -Encoding UTF8 }
Write-Host ('Saved {0} users; Action Needed: {1}. File: {2}' -f $report.Count, @($report | Where-Object 'Action Needed').Count, $file)
