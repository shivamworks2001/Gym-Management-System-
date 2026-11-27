begin;
create or replace function public.record_gym_invitation(member_id uuid,auth_id uuid) returns void language plpgsql security definer set search_path='' as $$
declare m public.tenant_users; a auth.users;
begin
 if not exists(select 1 from public.system_users where id=auth.uid() and status='active' and role_id='system-admin') then raise exception 'Access denied'; end if;
 select * into m from public.tenant_users where id=member_id for update;
 select * into a from auth.users where id=auth_id;
 if m.id is null or a.id is null or lower(m.email)<>lower(a.email) or m.status='active' then raise exception 'Invalid invitation association'; end if;
 if exists(select 1 from public.system_users where id=auth_id) then raise exception 'System accounts cannot become tenant accounts'; end if;
 update public.tenant_users set auth_user_id=auth_id,status='invited',invited_at=now(),updated_at=now() where id=member_id;
 insert into public.audit_logs(actor_system_user_id,tenant_id,action,description) values(auth.uid(),m.tenant_id,'INVITATION_SENT','Super Admin invitation sent');
end $$;
create or replace function public.check_gym_activation() returns void language plpgsql security definer set search_path='' as $$
begin
 if not exists(select 1 from public.tenant_users u join public.tenants t on t.id=u.tenant_id join auth.users a on a.id=u.auth_user_id where u.auth_user_id=auth.uid() and u.status='invited' and lower(u.email)=lower(a.email) and a.email_confirmed_at is not null and t.status not in ('inactive','suspended')) then raise exception 'No eligible invitation or gym access blocked'; end if;
end $$;
create or replace function public.complete_gym_activation() returns void language plpgsql security definer set search_path='' as $$
begin
 perform public.check_gym_activation();
 with activated as (update public.tenant_users set status='active',activated_at=now(),updated_at=now() where auth_user_id=auth.uid() and status='invited' returning tenant_id)
 insert into public.audit_logs(tenant_id,action,description,metadata) select tenant_id,'SUPER_ADMIN_ACTIVATED','Super Admin activated their account',jsonb_build_object('auth_user_id',auth.uid()) from activated;
end $$;
revoke all on function public.record_gym_invitation(uuid,uuid),public.check_gym_activation(),public.complete_gym_activation() from public;
grant execute on function public.record_gym_invitation(uuid,uuid),public.check_gym_activation(),public.complete_gym_activation() to authenticated;
commit;
