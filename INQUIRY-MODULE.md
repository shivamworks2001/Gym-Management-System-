# Visitor & Inquiry Management

Apply `supabase/migrations/202612030009_visitor_inquiries.sql` once before deploying this module. It creates inquiry and activity tables, indexes, constraints, RLS, and database functions. Existing records are preserved.

The `/api/gym/inquiries` endpoint uses the gym session cookie, same-origin write checks, and user-authenticated RPC calls. Owners and Super Admins can access their tenant; managers and receptionists are restricted to their authorized branches. Trainers and accountants cannot access inquiries. Archiving requires owner/manager approval permission.

Features: dashboard metrics; registration and editing; source/status/branch/date/search filters; sorting; server pagination; CSV export; assignment to an authorized staff account; follow-up notes and next follow-up time; visitor check-in/out; paginated activity history; archive; atomic conversion to a member. Existing phone duplicates prevent creation/conversion rather than silently linking a different person. Conversion retries return the existing member link. Follow-ups are internal records: no automatic email/SMS is sent.

Validation: database tests cover normalization and duplicates, visit idempotency, check-out, follow-up updates, conversion retries and rollback, unauthorized branches, forbidden roles, and cross-tenant writes. UI tests cover registration and visible server errors. Browser preview verified registration and conversion against a disposable local database. Run `npm test` for regression coverage.
