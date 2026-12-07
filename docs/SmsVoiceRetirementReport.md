# Entra ID SMS and Voice migration report

Version 1.0.1. Guidance reviewed 7 December 2026.

The script produces a migration **review queue**, combining registered phone
methods, phone MFA preferences and optional observed successful phone steps.
It does not certify retirement readiness or calculate per-user deadlines.

## Requirements

- Windows PowerShell 5.1 or PowerShell 7; public Microsoft cloud only.
- `Microsoft.Graph.Authentication` module.
- Delegated `AuditLog.Read.All`, with administrator consent, and an appropriate
  Entra role such as Reports Reader. Both permission and role are required.
- Entra ID P1/P2 for these reporting features and sign-in log downloads.
- Interactive sign-in; no client secret, client ID or tenant ID is embedded.

```powershell
Install-Module Microsoft.Graph.Authentication -Scope CurrentUser
.\EntraID-Get-SmsVoiceRetirementReport.ps1 -OutputDirectory .\PrivateReports
```

The default collects registration data from Graph v1.0 only. Usage columns are
blank and marked `NotRequested`; no log evidence has been gathered in that mode.

To opt into Graph **beta** for authentication details:

```powershell
.\EntraID-Get-SmsVoiceRetirementReport.ps1 -IncludeSignIns -Days 7 -OutputDirectory .\PrivateReports
```

If reusing an existing delegated Global-cloud Graph connection with the required
scope, add `-UseExistingConnection`. Otherwise the script opens interactive
authentication using process-scoped context. Verify the account/tenant there.
It does not log off a connection you already had or install modules automatically.

## Output

Each completed run gets a new directory containing:

- `Users.csv`: review priority, user IDs/names, registered methods, MFA
  preferences, reported capability and optional successful SMS/voice step counts.
- `Overview.html`: aggregate-only summary and coverage notes, no user table.
- `Summary.json`: collection metadata, API versions and limitations.

User identifiers in CSV are personal data. Keep exports outside public Git
repositories and restrict access. No phone numbers or authentication secrets are
exported. Text that could be interpreted as a spreadsheet formula is prefixed
with an apostrophe in CSV; this is deliberate.

Start with priorities 1 and 2, then review the remaining phone signals and
`Review_MissingRegistrationRecord` rows. The labels are operational sorting
rules, not Microsoft risk scores or a prediction of account lockout.

## Interpretation limits

- A registered phone or preferred phone method is not proof of actual SMS or
  voice use, or proof that policy permits it.
- `isPasswordlessCapable` includes passwordless Authenticator; it does not prove
  that a phishing-resistant passkey is registered and usable.
- Missing boolean fields remain `Unknown`. No phone signal is never a clearance.
- Registration reports can lag; disabled/deleted users can be absent.
- Optional sign-in data uses beta, is restricted to available interactive logs
  in the requested UTC window, and is subject to retention and ingestion delays.
- Counts are successful authentication **steps**, even if the overall sign-in
  later failed. They are not unique sessions or an SSPR usage inventory.
- Users found only in phone-step logs remain in the output with an explicit
  missing-registration flag. Join keys are object IDs, not user principal names.
- The script does not read effective SMS/voice policy/group scope, Conditional
  Access, Global Administrator assignments, external-user classification,
  legacy policy migration state, or customer-managed provider configuration.
- It makes GET requests only. Failed requested API pages stop the report instead
  of silently producing a completed file with incomplete data. SDK-managed
  transient retries may occur. All requested data is collected before exports.
- Do not use this as a bulk-disable list. Validate a pilot cohort first.

## Retirement context

The current Microsoft guidance retires **Microsoft-provided telephony delivery**
from 1 February 2027 for most users and from 1 July 2027 for Global Administrators
and external users. Internal guests remain in the February group. This report
does not determine which deadline applies to an individual. Microsoft supports
a customer-managed provider path for organizations that must retain telephony.
Review current guidance before acting; this is not a universal ban on every
SMS/voice use case or a statement that all other MFA methods are being removed.

## Validation

Offline tests passed in Windows PowerShell 5.1 and PowerShell 7. They cover
pagination, empty data, missing fields, registration versus observed use,
failed/token-satisfied steps, ID-based joins, CSV formula protection, private
aggregate HTML, API failures, rejected pagination hosts and the date-only sign-in
query contract. A non-interactive record injected between pages is excluded.

Version 1.0.1 fixes the first tenant pilot's `Unsupported Query` response by
using the documented date-range request without `$select` or an `isInteractive`
server-side filter. The API returns interactive sign-ins by default; an explicit
false `isInteractive` value is also excluded locally. The source of this API
contract is https://learn.microsoft.com/graph/api/signin-list?view=graph-rest-beta.
The corrected request still needs confirmation against a live tenant.

```powershell
.\tests\Test-SmsVoiceRetirementReport.ps1
```

The tests simulate Graph. No live tenant validation has been performed. No
generated CSV or tenant data is included in the repository. The example HTML is
explicitly synthetic.

## Sources

- https://learn.microsoft.com/entra/identity/authentication/concept-sms-voice-retirement
- https://learn.microsoft.com/entra/identity/authentication/concept-sms-voice-retirement-faq
- https://learn.microsoft.com/graph/api/authenticationmethodsroot-list-userregistrationdetails
- https://learn.microsoft.com/graph/api/resources/userregistrationdetails
- https://learn.microsoft.com/graph/api/resources/signin?view=graph-rest-beta
- https://learn.microsoft.com/graph/api/resources/authenticationdetail?view=graph-rest-beta
- https://learn.microsoft.com/entra/identity/authentication/howto-authentication-methods-activity
- https://learn.microsoft.com/entra/identity/monitoring-health/reference-reports-data-retention
- https://github.com/microsoft/entra-sms-voice-usage-analyzer
