begin;
create or replace function public.is_platform_admin() returns boolean language sql stable security definer set search_path='' as $$
 select exists(select 1 from public.system_users where id=auth.uid() and status='active' and role_id in ('system-admin','support-admin'));
$$;
revoke all on function public.is_platform_admin() from public;
grant execute on function public.is_platform_admin() to authenticated;
do $$ declare t text; begin
 foreach t in array array['system_users','tenants','tenant_owners','tenant_users','tenant_settings','audit_logs','platform_settings','system_roles','system_permissions','system_role_permissions'] loop
 execute format('grant select on public.%I to authenticated',t);
 execute format('drop policy if exists platform_read on public.%I',t);
 execute format('create policy platform_read on public.%I for select to authenticated using (public.is_platform_admin())',t);
 end loop;
end $$;
create or replace function public.platform_dashboard() returns jsonb language plpgsql security invoker set search_path='' as $$
begin
 if not public.is_platform_admin() then raise exception 'Access denied'; end if;
 return jsonb_build_object(
 'stats',(select jsonb_build_object('total',count(*),'active',count(*) filter(where status='active'),'inactive',count(*) filter(where status='inactive'),'suspended',count(*) filter(where status='suspended'),'subs',count(*) filter(where subscription_status='active' and subscription_end_date>=current_date),'expiring',count(*) filter(where subscription_end_date between current_date and current_date+30)) from public.tenants),
 'gyms',coalesce((select jsonb_agg(x) from (select * from public.tenants order by created_at desc limit 6)x),'[]'::jsonb),
 'logs',coalesce((select jsonb_agg(x) from (select * from public.audit_logs order by created_at desc limit 8)x),'[]'::jsonb),
 'growth',(select jsonb_agg(n order by m) from (select m,count(t.id) n from generate_series(date_trunc('month',now())-interval '6 months',date_trunc('month',now()),interval '1 month')m left join public.tenants t on date_trunc('month',t.created_at)=m group by m)x));
end $$;
create or replace function public.register_gym(payload jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare g public.tenants; k text;
begin
 if not exists(select 1 from public.system_users where id=auth.uid() and status='active' and role_id='system-admin') then raise exception 'Access denied'; end if;
 foreach k in array array['name','email','contact_number','owner_name','owner_email','owner_mobile','super_name','super_email','plan_name','subscription_start_date','subscription_end_date'] loop
 if nullif(trim(payload->>k),'') is null then raise exception 'Missing required field: %',k; end if;
 end loop;
 insert into public.tenants(name,email,contact_number,address,city,country,plan_name,subscription_start_date,subscription_end_date,subscription_status,status,created_by)
 values(payload->>'name',lower(payload->>'email'),payload->>'contact_number',payload->>'address',payload->>'city',payload->>'country',payload->>'plan_name',(payload->>'subscription_start_date')::date,(payload->>'subscription_end_date')::date,'active',coalesce(payload->>'status','pending_activation'),auth.uid()) returning * into g;
 insert into public.tenant_owners(tenant_id,full_name,email,mobile_number,designation) values(g.id,payload->>'owner_name',payload->>'owner_email',payload->>'owner_mobile',payload->>'designation');
 insert into public.tenant_users(tenant_id,name,email,mobile_number,role,status) values(g.id,payload->>'super_name',lower(payload->>'super_email'),payload->>'super_mobile','Super Admin','inactive');
 insert into public.tenant_settings(tenant_id) values(g.id);
 insert into public.audit_logs(actor_system_user_id,tenant_id,action,description) values(auth.uid(),g.id,'GYM_CREATED','Created '||g.name);
 return jsonb_build_object('ok',true,'code',g.tenant_code);
end $$;
create or replace function public.change_gym_status(gym_id uuid,new_status text,reason text) returns jsonb language plpgsql security definer set search_path='' as $$
begin
 if not exists(select 1 from public.system_users where id=auth.uid() and status='active' and role_id='system-admin') then raise exception 'Access denied'; end if;
 update public.tenants set status=new_status,suspension_reason=case when new_status='suspended' then reason else null end,updated_at=now() where id=gym_id;
 if not found then raise exception 'Gym not found'; end if;
 insert into public.audit_logs(actor_system_user_id,tenant_id,action,description) values(auth.uid(),gym_id,'GYM_STATUS_CHANGED','Status: '||new_status||coalesce('; '||reason,''));
 return jsonb_build_object('ok',true);
end $$;
revoke all on function public.platform_dashboard(),public.register_gym(jsonb),public.change_gym_status(uuid,text,text) from public;
grant execute on function public.platform_dashboard(),public.register_gym(jsonb),public.change_gym_status(uuid,text,text) to authenticated;
commit;
