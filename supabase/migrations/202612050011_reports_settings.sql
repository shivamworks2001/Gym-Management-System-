begin;
create table public.gym_configuration(tenant_id uuid primary key references public.tenants(id),data jsonb not null default '{}',version int not null default 1,updated_at timestamptz not null default now(),updated_by uuid references public.tenant_users(id));
alter table public.gym_configuration enable row level security;
revoke all on public.gym_configuration from public,anon,authenticated;
create function public.gym_insights_read(resource text,filters jsonb default '{}') returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u public.tenant_users; allowed uuid[]; dt date:=coalesce(nullif(filters->>'from','')::date,date_trunc('month',current_date)::date); until date:=coalesce(nullif(filters->>'to','')::date,current_date); result jsonb; rows_data jsonb; lim int:=least(greatest(coalesce((filters->>'limit')::int,25),1),1000); offst int:=greatest(coalesce((filters->>'offset')::int,0),0); b uuid:=nullif(filters->>'branch_id','')::uuid;
begin
u:=public.gym_actor();
if resource='configuration' then
 if u.role not in('Super Admin','Gym Owner') then raise exception 'Only gym owners can manage settings' using errcode='42501';end if;
 return jsonb_build_object('configuration',coalesce((select data from public.gym_configuration where tenant_id=u.tenant_id),'{}'),'version',coalesce((select version from public.gym_configuration where tenant_id=u.tenant_id),0),'users',(select coalesce(jsonb_agg(jsonb_build_object('id',t.id,'name',t.name,'role',t.role,'status',t.status,'branches',(select coalesce(jsonb_agg(a.branch_id),'[]') from public.gym_branch_access a where a.tenant_user_id=t.id))),'[]') from public.tenant_users t where t.tenant_id=u.tenant_id));
end if;
if resource='preferences' then return coalesce((select data-'business' from public.gym_configuration where tenant_id=u.tenant_id),'{}');end if;
if u.role not in('Super Admin','Gym Owner','Branch Manager','Accountant') then raise exception 'Report permission denied' using errcode='42501';end if;
if dt>until or until-dt>3660 then raise exception 'Choose a date range of up to ten years';end if;
if b is not null and (not exists(select 1 from public.gym_branches where id=b and tenant_id=u.tenant_id) or not public.gym_can_branch(u.tenant_id,b)) then raise exception 'Branch access denied' using errcode='42501';end if;
select coalesce(array_agg(br.id),'{}') into allowed from public.gym_branches br where br.tenant_id=u.tenant_id and public.gym_can_branch(u.tenant_id,br.id) and (b is null or br.id=b);
if resource='class_bookings' then return jsonb_build_object('available',false,'message','Class booking reports will be available when a class booking data source is connected.','rows','[]'::jsonb,'total',0);end if;
if resource='member_growth' then select coalesce(jsonb_agg(to_jsonb(x) order by to_jsonb(x)::text),'[]') into rows_data from (select m.joining_date::text as date,m.code as member_id,m.first_name||' '||m.last_name as member,m.status,b.name as branch from public.gym_members m join public.gym_branches b on b.id=m.branch_id where m.tenant_id=u.tenant_id and m.branch_id=any(allowed) and m.joining_date between dt and until)x;
elsif resource='membership_sales' then select coalesce(jsonb_agg(to_jsonb(x) order by to_jsonb(x)::text),'[]') into rows_data from (select s.created_at::date::text as date,s.code as membership,m.first_name||' '||m.last_name as member,p.name as plan,s.total as sales_amount,case when s.cancelled_at is null then 'valid' else 'cancelled' end as status,b.name as branch from public.gym_subscriptions s join public.gym_members m on m.id=s.member_id join public.gym_plans p on p.id=s.plan_id join public.gym_branches b on b.id=s.branch_id where s.tenant_id=u.tenant_id and s.branch_id=any(allowed) and s.created_at::date between dt and until)x;
elsif resource='membership_expiry' then select coalesce(jsonb_agg(to_jsonb(x) order by to_jsonb(x)::text),'[]') into rows_data from (select s.end_date::text as date,s.code as membership,m.first_name||' '||m.last_name as member,m.mobile,p.name as plan,case when s.end_date<current_date then 'expired' else 'upcoming expiry' end as status,b.name as branch from public.gym_subscriptions s join public.gym_members m on m.id=s.member_id join public.gym_plans p on p.id=s.plan_id join public.gym_branches b on b.id=s.branch_id where s.tenant_id=u.tenant_id and s.branch_id=any(allowed) and s.cancelled_at is null and s.end_date between dt and until)x;
elsif resource='attendance' then select coalesce(jsonb_agg(to_jsonb(x) order by to_jsonb(x)::text),'[]') into rows_data from (select a.check_in::date::text as date,m.code as member_id,m.first_name||' '||m.last_name as member,a.check_in,a.check_out,b.name as branch from public.gym_attendance a join public.gym_members m on m.id=a.member_id join public.gym_branches b on b.id=a.branch_id where a.tenant_id=u.tenant_id and a.branch_id=any(allowed) and a.check_in::date between dt and until)x;
elsif resource='revenue' then select coalesce(jsonb_agg(to_jsonb(x) order by to_jsonb(x)::text),'[]') into rows_data from (select p.payment_date::text as date,p.receipt_code as receipt,m.first_name||' '||m.last_name as member,p.amount,p.method,b.name as branch from public.gym_payments p join public.gym_subscriptions s on s.id=p.subscription_id join public.gym_members m on m.id=s.member_id join public.gym_branches b on b.id=p.branch_id where p.tenant_id=u.tenant_id and p.branch_id=any(allowed) and p.payment_date between dt and until)x;
elsif resource='expenses' then select coalesce(jsonb_agg(to_jsonb(x) order by to_jsonb(x)::text),'[]') into rows_data from (select e.expense_date::text as date,a.name as equipment,e.description,e.amount,e.vendor,b.name as branch from public.gym_equipment_expenses e join public.gym_equipment a on a.id=e.equipment_id join public.gym_branches b on b.id=a.branch_id where e.tenant_id=u.tenant_id and a.branch_id=any(allowed) and not e.voided and e.expense_date between dt and until)x;
elsif resource='trainer_performance' then select coalesce(jsonb_agg(to_jsonb(x) order by to_jsonb(x)::text),'[]') into rows_data from (select e.code as employee_id,e.first_name||' '||e.last_name as trainer,b.name as branch,count(r.id) filter(where r.kind='session') as sessions,count(r.id) filter(where r.kind='session' and r.status='completed') as completed_sessions,count(r.id) filter(where r.kind='session' and r.status='no_show') as no_shows,count(distinct r.member_id) filter(where r.kind='assignment' and r.status='active') as assigned_members from public.gym_staff e join public.gym_branches b on b.id=e.branch_id left join public.gym_staff_records r on r.staff_id=e.id and r.status<>'deleted' and r.branch_id=any(allowed) and coalesce(r.starts_at,r.created_at)::date between dt and until where e.tenant_id=u.tenant_id and e.branch_id=any(allowed) and e.employee_type='Trainer' group by e.id,b.name)x;
elsif resource='lead_conversion' then select coalesce(jsonb_agg(to_jsonb(x) order by to_jsonb(x)::text),'[]') into rows_data from (select i.source,count(*) as leads,count(*) filter(where i.member_id is not null) as converted,round(100.0*count(*) filter(where i.member_id is not null)/nullif(count(*),0),2) as conversion_percent,b.name as branch from public.gym_inquiries i join public.gym_branches b on b.id=i.branch_id where i.tenant_id=u.tenant_id and i.branch_id=any(allowed) and i.created_at::date between dt and until group by i.source,b.name)x;
elsif resource='branch_performance' then select coalesce(jsonb_agg(to_jsonb(x) order by to_jsonb(x)::text),'[]') into rows_data from (select b.name as branch,(select count(*) from public.gym_members m where m.branch_id=b.id and m.joining_date between dt and until) as new_members,(select count(*) from public.gym_subscriptions s where s.branch_id=b.id and s.cancelled_at is null and s.created_at::date between dt and until) as memberships_sold,(select coalesce(sum(p.amount),0) from public.gym_payments p where p.branch_id=b.id and p.payment_date between dt and until) as revenue,(select count(*) from public.gym_attendance a where a.branch_id=b.id and a.check_in::date between dt and until) as check_ins from public.gym_branches b where b.tenant_id=u.tenant_id and b.id=any(allowed))x;
else raise exception 'Unknown report';end if;
return jsonb_build_object('available',true,'total',jsonb_array_length(rows_data),'rows',(select coalesce(jsonb_agg(value),'[]') from (select value from jsonb_array_elements(rows_data) limit lim offset offst)x),'from',dt,'to',until,'series',(select coalesce(jsonb_agg(to_jsonb(z) order by z.day),'[]') from (select value->>'date' as day,case when resource in('revenue','expenses') then sum((value->>'amount')::numeric) else count(*)::numeric end as value from jsonb_array_elements(rows_data) where value ? 'date' group by value->>'date')z));
end $$;
create function public.gym_insights_write(operation text,payload jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare u public.tenant_users; target public.tenant_users; conf jsonb; item jsonb; obj jsonb; b uuid; ver int; role_name text; section text; key text;
begin
u:=public.gym_actor();if u.role not in('Super Admin','Gym Owner') then raise exception 'Only gym owners can change settings' using errcode='42501';end if;
-- Serialize configuration and permission edits per tenant.
perform 1 from public.tenants where id=u.tenant_id for update;
if operation='configuration_save' then
 conf:=payload->'configuration';if jsonb_typeof(conf)<>'object' or length(conf::text)>900000 then raise exception 'Invalid configuration';end if;
 for key in select jsonb_object_keys(conf) loop if key not in('profile','branding','business','tax','notifications','working_hours','membership_rules','custom_fields','gateway') then raise exception 'Unknown setting: %',key;end if;end loop;
 for section in select unnest(array['profile','branding','business','tax','notifications','membership_rules','gateway']) loop if conf ? section and jsonb_typeof(conf->section)<>'object' then raise exception 'Invalid settings section';end if;end loop;
 if length(trim(coalesce(conf#>>'{profile,name}','')))<1 or length(conf#>>'{profile,name}')>150 then raise exception 'Gym display name is required (150 characters maximum)';end if;
 if coalesce(conf#>>'{profile,email}','')<>'' and conf#>>'{profile,email}' !~ '^[^ @]+@[^ @]+[.][^ @]+$' then raise exception 'Enter a valid contact email';end if;
 if coalesce(conf#>>'{branding,logo}','')<>'' and conf#>>'{branding,logo}' !~ '^data:image/(png|jpeg);base64,[A-Za-z0-9+/=]+$' then raise exception 'Use a PNG or JPEG logo';end if;
 if coalesce((conf#>>'{tax,percent}')::numeric,0) not between 0 and 100 then raise exception 'Tax percentage must be between 0 and 100';end if;
 if coalesce(conf#>>'{tax,gst}','')<>'' and conf#>>'{tax,gst}' !~ '^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][0-9A-Z]Z[0-9A-Z]$' then raise exception 'Enter a valid GST number';end if;
 if coalesce(conf#>>'{gateway,status}','unconfigured')<>'unconfigured' then raise exception 'Payment gateway integration is not configured';end if;
 if coalesce((conf#>>'{membership_rules,freeze_days}')::int,0) not between 0 and 365 then raise exception 'Freeze limit must be between 0 and 365';end if;
 if coalesce((conf#>>'{notifications,expiry_days}')::int,7) not between 1 and 90 then raise exception 'Expiry reminder window must be 1 to 90 days';end if;
 if conf ? 'working_hours' then
 if jsonb_typeof(conf->'working_hours')<>'array' or jsonb_array_length(conf->'working_hours')<>7 then raise exception 'Provide seven working days';end if;
 for item in select value from jsonb_array_elements(conf->'working_hours') loop
 if not coalesce((item->>'closed')::boolean,false) and ((item->>'open')::time >= (item->>'close')::time or item->>'open' is null or item->>'close' is null) then raise exception 'Closing time must be after opening time';end if;end loop;end if;
 if conf ? 'custom_fields' then
 if jsonb_typeof(conf->'custom_fields')<>'array' or jsonb_array_length(conf->'custom_fields')>20 then raise exception 'At most 20 custom fields are allowed';end if;
 for item in select value from jsonb_array_elements(conf->'custom_fields') loop
 if coalesce(item->>'key','') !~ '^[a-z][a-z0-9_]{0,39}$' or length(trim(coalesce(item->>'label','')))=0 or length(item->>'label')>80 or coalesce(item->>'type','') not in('text','number','date') then raise exception 'Invalid custom field definition';end if;end loop;
 if (select count(*)<>count(distinct value->>'key') from jsonb_array_elements(conf->'custom_fields')) then raise exception 'Custom field keys must be unique';end if;end if;
 select version into ver from public.gym_configuration where tenant_id=u.tenant_id;
 if coalesce(ver,0)<>coalesce((payload->>'version')::int,-1) then raise exception 'Settings changed in another session. Reload before saving.';end if;
 insert into public.gym_configuration(tenant_id,data,updated_by) values(u.tenant_id,conf,u.id) on conflict(tenant_id) do update set data=excluded.data,version=public.gym_configuration.version+1,updated_at=now(),updated_by=u.id returning version into ver;
elsif operation='access_save' then
 select * into target from public.tenant_users where id=(payload->>'id')::uuid and tenant_id=u.tenant_id for update;
 if not found then raise exception 'User not found';end if;
 if target.id=u.id or target.role in('Super Admin','Gym Owner') then raise exception 'Owner accounts cannot be changed here';end if;
 role_name:=payload->>'role';if coalesce(role_name,'') not in('Branch Manager','Receptionist','Trainer','Accountant') then raise exception 'Invalid role';end if;
 if coalesce(payload->>'status','') not in('active','inactive') then raise exception 'Invalid account status';end if;
 if jsonb_typeof(payload->'branches')<>'array' then raise exception 'Select authorized branches';end if;
 for b in select value::text::uuid from jsonb_array_elements_text(payload->'branches') loop if not exists(select 1 from public.gym_branches where tenant_id=u.tenant_id and id=b and active) then raise exception 'Invalid branch';end if;end loop;
 if payload->>'status'='active' and jsonb_array_length(payload->'branches')=0 then raise exception 'Active staff require at least one authorized branch';end if;
 update public.tenant_users set role=role_name,status=payload->>'status',updated_at=now() where id=target.id;
 update public.gym_staff set login_role=role_name,login_enabled=(payload->>'status'='active'),updated_at=now() where tenant_user_id=target.id and tenant_id=u.tenant_id;
 delete from public.gym_branch_access where tenant_user_id=target.id;
 insert into public.gym_branch_access select target.id,value::uuid from jsonb_array_elements_text(payload->'branches') on conflict do nothing;
else raise exception 'Unknown settings operation';end if;
insert into public.gym_activities(tenant_id,actor_id,action,description) values(u.tenant_id,u.id,operation,case when operation='access_save' then 'Updated access for '||target.name else 'Updated gym configuration' end);
return jsonb_build_object('version',ver,'saved',true);
end $$;
revoke all on function public.gym_insights_read(text,jsonb),public.gym_insights_write(text,jsonb) from public,anon,authenticated;
grant execute on function public.gym_insights_read(text,jsonb),public.gym_insights_write(text,jsonb) to authenticated;
create function public.gym_validate_custom_fields() returns trigger language plpgsql security definer set search_path='' as $$
declare defs jsonb; f jsonb; v text;
begin
select data->'custom_fields' into defs from public.gym_configuration where tenant_id=new.tenant_id;
if new.details ? 'custom_fields' and jsonb_typeof(new.details->'custom_fields')<>'object' then raise exception 'Custom fields must be an object';end if;
for f in select value from jsonb_array_elements(coalesce(defs,'[]')) loop
 v:=new.details->'custom_fields'->>(f->>'key');if v is not null and v<>'' then
 if length(v)>1000 then raise exception 'Custom field value exceeds 1000 characters';end if;
 if f->>'type'='number' then perform v::numeric;elsif f->>'type'='date' then perform v::date;end if;
 end if;
end loop;return new;end$$;
revoke all on function public.gym_validate_custom_fields() from public,anon,authenticated;
create trigger gym_member_custom_fields before insert or update of details on public.gym_members for each row execute function public.gym_validate_custom_fields();
commit;
