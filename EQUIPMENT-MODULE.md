# Equipment & Asset Management

## Deployment
Apply `supabase/migrations/202612040010_equipment_assets.sql` once, then deploy the worker. Requires the existing core and staff migrations. The migration creates equipment categories, assets, maintenance jobs and expense records; existing records are preserved.

## Flow
- Equipment register: add/view/edit assets with generated IDs, category, branch, serial number, brand/model, location and status.
- Purchase: date, cost, vendor, invoice reference and warranty expiry.
- Categories: owners create, edit and deactivate tenant-wide categories. Existing assets retain inactive categories.
- Maintenance & Repairs: schedule a dated job, edit open work, mark in progress, complete with work notes or cancel with a reason. Completed/cancelled history remains immutable. Schedules are individual dated jobs; there is no automatic recurrence.
- Asset profiles show paginated service/repair history and expenses.
- Expenses: record incurred costs, optionally linked to a job using Record work expense. Corrections void an expense with a reason and retain its history. Retrying a submission cannot duplicate the expense.
- Retirement preserves all asset, service and cost history, and is blocked while maintenance is open. Equipment status is explicitly managed independently of job status.
- Dashboard costs separate original purchase value from non-voided maintenance/other expenses. These are records, not payment transfers or depreciation calculations.

## Permissions
Owners/Super Admins manage categories and all tenant assets. Branch managers manage equipment, maintenance and expenses in assigned branches. Accountants record/void expenses in assigned branches. Receptionists have read-only access. Trainers are denied. All reads and writes use the existing gym session and database tenant/branch checks; direct authenticated table access is revoked.

## Validation
Run `npm test`. Equipment database tests cover duplicates, idempotent schedules/expenses, completion history, retirement constraints, void totals, and tenant/branch/role isolation. UI tests cover categorized asset creation and visible server errors. Local disposable database preview is available through `node scripts/preview-core.mjs`.
