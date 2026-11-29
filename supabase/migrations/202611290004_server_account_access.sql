begin;
-- Server-only permissions. Anonymous and authenticated grants and RLS remain unchanged.
grant usage on schema public to service_role;
grant select on public.tenants, public.tenant_users to service_role;
grant update (auth_user_id, status, activated_at) on public.tenant_users to service_role;
commit;
