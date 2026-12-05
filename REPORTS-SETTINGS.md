# Reports & Settings

Migration: `supabase/migrations/202612050011_reports_settings.sql`. Apply once after migration 010, then deploy the application. Existing data is preserved.

## Reports

Owners, branch managers and accountants can read/export authorized branch records. Reports use database records, date filters and server-side output pagination. Report dates use UTC for timestamp sources. Excel export is SpreadsheetML XML, opened by Excel; PDF uses the browser Print / Save as PDF dialog. Exports are capped at 10,000 rows; narrow filters for larger datasets. An export consists of sequential reads, not a historical snapshot.

- Members: joining dates.
- Sales: subscription creation dates, with cancelled records identified; not cash revenue.
- Expiry: non-cancelled subscription end dates.
- Attendance: existing member check-in source.
- Revenue: actual payment dates and collected amounts.
- Expenses: non-voided equipment service expenses. Purchases and payroll are excluded and explicitly labeled.
- Trainer performance: sessions and assignments recorded in the date range.
- Leads: present conversion status for leads created in the date range.
- Branch performance: scoped registrations, valid sales, payments and attendance.
- Class bookings: explicitly unavailable because the application has no class-booking data source. No synthetic figures are shown.

## Settings

Owner-only configuration writes use optimistic version checks and audit entries. Logo uploads accept PNG/JPEG up to 600 KB. Brand display name and logo appear in the gym workspace. Business details and working hours are stored configuration; operating hours do not block logins. Tax and membership rules are defaults for newly created plans; existing plans and transactions retain their settings. Notification controls apply to in-app expiry alerts, not email or SMS delivery.

Gateway remains unconfigured at the user's request. Credentials are not collected or stored.

Role administration uses existing fixed backend roles and branch grants. It cannot change owner accounts or create arbitrary permissions. Account activation/deactivation affects subsequent authorized API calls. Custom fields target member records, appear in Add/Edit/View, and retain old values when deactivated. Field keys/types are immutable through the UI.

## Verification

`npm test`: 30 passing tests covering previous modules plus configuration conflicts, invalid tax, report filters, tenant isolation, branch isolation, owner protection, role access, settings save and member custom-field rendering. Local browser verified report filters, empty report state, settings tabs and persisted profile save.
