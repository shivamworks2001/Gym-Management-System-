# Staff & Trainer module

## Deployment

Apply `supabase/migrations/202612020008_staff_management.sql` to Supabase before deploying the worker changes. The migration is transactional and is intended to run once. Existing employees are not seeded and no production sample records are created. Existing tenants, members, subscriptions, and platform accounts are preserved.

The new `/api/gym/staff` endpoint uses the existing gym session and same-origin validation. Database functions enforce tenant, branch, and role checks. Direct authenticated table access is revoked. `SUPABASE_SECRET_KEY` is required only for owner-controlled employee login creation; it remains server-side.

## Workflows

- Staff & Trainers > Overview: database counts, distribution, availability and recent staff.
- Directory: search, branch/status/date/designation/specialization filters, pagination, CSV export, add/edit/profile.
- Profile: personal/professional information, member assignments, workout instructions, training sessions, attendance, leave, payroll and documents.
- Owner profile action Manage login access: create a login with matching passwords, assign a role, enable/disable an existing account. Employees use `/gym/login`.
- Trainer accounts see their own staff workspace and assigned members. They cannot use the general member or financial APIs.
- Training: availability is configured as selected weekdays and one daily time window in the employee's time zone. Conflicts and approved leave block new scheduled sessions.
- Attendance: current check-in/out and authorized manual entries, late minutes relative to configured shift start; date-filtered CSV reports.
- Leave: inclusive date selection, pending/approved/rejected history, optional annual paid-day allowance. Approvers cannot approve their own leave.
- Payroll: one monthly record per employee, base salary plus allowances minus deductions, payment recording and printable salary statements. Recording payment does not transfer funds or calculate jurisdiction-specific payroll taxes.
- Delete employee archives it and disables linked login. Paid payroll is immutable. Other deleted records retain database history.

## Validation

`npm test` runs regression, API, UI and disposable PostgreSQL tests. `node scripts/preview-core.mjs` runs a local-only disposable database preview on port 4173. Production account provisioning is intentionally unavailable in that local preview.

## Known boundaries

Documents are limited to PDF/JPEG/PNG and 1 MB each, with a 2 MB total request limit. Profiles show the latest 100 records per history tab; the module reports paginate and export all matching records. Trainer performance currently reports session totals and completed sessions within the displayed latest 100, not business-specific performance scoring. Login setup is a separate profile step after employee creation, so a failed account setup never loses the employee record.
