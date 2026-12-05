begin;
create table public.platform_plans (
 id uuid primary key default gen_random_uuid(),name text not null check(length(trim(name)) between 1 and 100),
 description text not null default '',price numeric(12,2) not null default 0 check(price>=0),currency text not null default 'INR' check(currency ~ '^[A-Z]{3}$'),
 duration_months integer not null default 1 check(duration_months between 1 and 120),features text not null default '',
 status text not null default 'inactive' check(status in ('active','inactive','archived')),version integer not null default 1,
 created_at timestamptz not null default now(),updated_at timestamptz not null default now());
create unique index platform_plans_name on public.platform_plans(lower(name));
alter table public.platform_plans enable row level security;
revoke all on public.platform_plans from anon,authenticated;
-- Preserve legacy plan names without inventing commercial prices.
insert into public.platform_plans(name,status) select distinct on(lower(plan_name)) plan_name,'active' from public.tenants where nullif(trim(plan_name),'') is not null;
alter table public.tenants add column platform_plan_id uuid references public.platform_plans(id);
update public.tenants t set platform_plan_id=p.id from public.platform_plans p where lower(t.plan_name)=lower(p.name);
create index tenants_platform_plan on public.tenants(platform_plan_id);
create function public.resolve_platform_plan() returns trigger language plpgsql security definer set search_path=public as $$
declare p public.platform_plans;
begin
 if TG_OP='UPDATE' and new.plan_name is not distinct from old.plan_name and new.platform_plan_id is not distinct from old.platform_plan_id then return new;end if;
 select * into p from public.platform_plans where lower(name)=lower(new.plan_name) for share;
 if p.id is null or p.status<>'active' then raise exception 'Select an active subscription plan';end if;
 new.platform_plan_id=p.id;new.plan_name=p.name;return new;
end $$;
create trigger resolve_platform_plan before insert or update of plan_name,platform_plan_id on public.tenants for each row execute function public.resolve_platform_plan();
create function public.platform_plans_manage(action text,payload jsonb default '{}') returns jsonb language plpgsql security definer set search_path=public as $$
declare p public.platform_plans;result jsonb;pg integer:=greatest(1,coalesce((payload->>'page')::integer,1));
begin
 if not public.is_platform_admin() then raise exception 'Access denied';end if;
 if action='list' then
 select jsonb_build_object('items',coalesce(jsonb_agg(x),'[]'::jsonb),'total',(select count(*) from public.platform_plans where (coalesce(payload->>'status','')='' or status=payload->>'status') and name ilike '%'||coalesce(payload->>'q','')||'%')) into result from
 (select pp.*,(select count(*) from public.tenants t where t.platform_plan_id=pp.id) assigned_gyms from public.platform_plans pp where (coalesce(payload->>'status','')='' or pp.status=payload->>'status') and pp.name ilike '%'||coalesce(payload->>'q','')||'%' order by pp.created_at desc,pp.id limit 20 offset (pg-1)*20)x;
 return result;
 end if;
 if not exists(select 1 from public.system_users where id=auth.uid() and status='active' and role_id='system-admin') then raise exception 'Only System Admins can manage plans';end if;
 if action not in ('save','archive') then raise exception 'Unknown action';end if;
 if nullif(payload->>'id','') is not null then
 select * into p from public.platform_plans where id=(payload->>'id')::uuid for update;
 if p.id is null then raise exception 'Plan not found';end if;
 if p.version is distinct from (payload->>'version')::integer then raise exception 'Plan changed. Refresh and retry';end if;
 end if;
 if action='archive' then
 if p.id is null then raise exception 'Plan not found';end if;
 update public.platform_plans set status='archived',version=version+1,updated_at=now() where id=p.id returning * into p;
 else
 if length(coalesce(payload->>'description',''))>4000 or length(coalesce(payload->>'features',''))>8000 then raise exception 'Description or features are too long';end if;
 if p.id is null then
 insert into public.platform_plans(name,description,price,currency,duration_months,features,status) values(trim(payload->>'name'),coalesce(payload->>'description',''),(payload->>'price')::numeric,upper(payload->>'currency'),(payload->>'duration_months')::integer,coalesce(payload->>'features',''),payload->>'status') returning * into p;
 else
 if lower(p.name)<>lower(trim(payload->>'name')) and exists(select 1 from public.tenants where platform_plan_id=p.id) then raise exception 'Assigned plan names cannot be changed';end if;
 update public.platform_plans set name=trim(payload->>'name'),description=coalesce(payload->>'description',''),price=(payload->>'price')::numeric,currency=upper(payload->>'currency'),duration_months=(payload->>'duration_months')::integer,features=coalesce(payload->>'features',''),status=payload->>'status',version=version+1,updated_at=now() where id=p.id returning * into p;
 end if;
 end if;
 insert into public.audit_logs(actor_system_user_id,action,description) values(auth.uid(),'PLATFORM_PLAN_'||upper(action),p.name);
 return to_jsonb(p);
end $$;
revoke all on function public.resolve_platform_plan() from public;
revoke all on function public.platform_plans_manage(text,jsonb) from public,anon;
grant execute on function public.platform_plans_manage(text,jsonb) to authenticated;
commit;
