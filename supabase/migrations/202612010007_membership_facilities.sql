begin;
create table public.gym_membership_facilities (
 id uuid primary key default gen_random_uuid(), tenant_id uuid not null references public.tenants(id),
 name text not null check(length(trim(name)) between 1 and 100), description text not null default '', active boolean not null default true,
 created_at timestamptz not null default now(),updated_at timestamptz not null default now(),unique(tenant_id,id)
);
create unique index gym_facility_name_unique on public.gym_membership_facilities(tenant_id,lower(trim(name)));
alter table public.gym_membership_facilities enable row level security;
revoke all on public.gym_membership_facilities from anon,authenticated;
-- Preserve existing free-text benefits by importing them into each gym's master list.
insert into public.gym_membership_facilities(tenant_id,name)
select distinct p.tenant_id,trim(line) from public.gym_plans p cross join lateral regexp_split_to_table(coalesce(p.details->>'benefits',''),E'\n') line
where length(trim(line)) between 1 and 100 on conflict do nothing;
update public.gym_plans p set details=p.details||jsonb_build_object('facility_ids',coalesce((select jsonb_agg(fac.id order by fac.name) from public.gym_membership_facilities fac where fac.tenant_id=p.tenant_id and exists(select 1 from regexp_split_to_table(coalesce(p.details->>'benefits',''),E'\n') line where lower(trim(line))=lower(fac.name))),'[]'::jsonb));
create or replace function public.gym_core_write(operation text,payload jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare u public.tenant_users;m public.gym_members;p public.gym_plans;s public.gym_subscriptions;old_s public.gym_subscriptions;f public.gym_freezes;pay public.gym_payments;
 b uuid;obj uuid;rid uuid;dt date;ed date;amount numeric;paid numeric;total numeric;discount numeric;days int;result jsonb;
begin
 u:=public.gym_actor();obj:=nullif(payload->>'id','')::uuid;
 if pg_column_size(payload)>2000000 then raise exception 'Payload too large';end if;
 if operation in('payment','assign','renew','change') and nullif(payload->>'payment_date','')::date>current_date then raise exception 'Payment date cannot be in the future';end if;
 if operation='member_save' then
  if nullif(payload->>'email','') is not null and payload->>'email' !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$' then raise exception 'Invalid email';end if;
  if nullif(payload->'details'->>'dob','')::date>current_date then raise exception 'Birth date cannot be in the future';end if;
  if payload->'details'->>'photo' is not null and payload->'details'->>'photo' !~ '^data:image/(png|jpeg);base64,[A-Za-z0-9+/=]+$' then raise exception 'Invalid photo format';end if;
  if exists(select 1 from jsonb_array_elements(coalesce(payload->'details'->'documents','[]')) doc where doc->>'data' !~ '^data:(application/pdf|image/png|image/jpeg);base64,[A-Za-z0-9+/=]+$' or length(doc->>'name')>255) then raise exception 'Invalid document format';end if;
 end if;
 if operation in('member_save','member_archive') then
  if obj is not null then select * into m from public.gym_members where id=obj and tenant_id=u.tenant_id for update;if not found then raise exception 'Member not found';end if;perform public.gym_require('member',m.branch_id);end if;
  b:=coalesce(nullif(payload->>'branch_id','')::uuid,m.branch_id);perform public.gym_require(case when operation='member_archive' then 'approve' else 'member' end,b);
  if payload->>'status' in ('archived','suspended') or m.status in ('archived','suspended') then perform public.gym_require('approve',b);end if;
  if not exists(select 1 from public.gym_branches where id=b and tenant_id=u.tenant_id and active) then raise exception 'Select an active authorized branch';end if;
  if operation='member_archive' then update public.gym_members set status='archived',updated_at=now() where id=m.id returning * into m;
  else
   if nullif(trim(payload->>'first_name'),'') is null or length(trim(payload->>'mobile'))<6 then raise exception 'Name and valid mobile are required';end if;
   if obj is null then
    insert into public.gym_members(tenant_id,branch_id,first_name,last_name,mobile,email,status,joining_date,details) values(u.tenant_id,b,trim(payload->>'first_name'),coalesce(payload->>'last_name',''),trim(payload->>'mobile'),nullif(lower(trim(payload->>'email')),''),coalesce(payload->>'status','active'),coalesce(nullif(payload->>'joining_date','')::date,current_date),coalesce(payload->'details','{}')) returning * into m;
   else
    update public.gym_members set branch_id=b,first_name=trim(payload->>'first_name'),last_name=coalesce(payload->>'last_name',''),mobile=trim(payload->>'mobile'),email=nullif(lower(trim(payload->>'email')),''),status=payload->>'status',joining_date=(payload->>'joining_date')::date,details=coalesce(payload->'details','{}'),updated_at=now() where id=m.id returning * into m;
   end if;
  end if; result:=to_jsonb(m);
 elsif operation='facility_save' then
  perform public.gym_require('manage');
  if length(trim(coalesce(payload->>'name',''))) not between 1 and 100 then raise exception 'Facility name must contain 1 to 100 characters';end if;
  if obj is not null and not exists(select 1 from public.gym_membership_facilities where id=obj and tenant_id=u.tenant_id) then raise exception 'Facility not found';end if;
  insert into public.gym_membership_facilities(id,tenant_id,name,description,active)
  values(coalesce(obj,gen_random_uuid()),u.tenant_id,trim(payload->>'name'),coalesce(payload->>'description',''),coalesce((payload->>'active')::boolean,true))
  on conflict(id) do update set name=excluded.name,description=excluded.description,active=excluded.active,updated_at=now() returning to_jsonb(gym_membership_facilities.*) into result;
 elsif operation='plan_save' then
  perform public.gym_require('manage');
  if exists(select 1 from jsonb_array_elements_text(coalesce(payload->'branch_ids','[]')) x where not exists(select 1 from public.gym_branches where tenant_id=u.tenant_id and id=x::uuid)) then raise exception 'Invalid plan branch';end if;
  if obj is not null and not exists(select 1 from public.gym_plans where id=obj and tenant_id=u.tenant_id) then raise exception 'Plan not found';end if;
  if payload->'details' ? 'facility_ids' then
   if jsonb_typeof(payload->'details'->'facility_ids')<>'array' then raise exception 'Select valid membership facilities';end if;
   if exists(select 1 from jsonb_array_elements_text(payload->'details'->'facility_ids') x where not exists(select 1 from public.gym_membership_facilities fac where fac.id=x::uuid and fac.tenant_id=u.tenant_id and (fac.active or exists(select 1 from public.gym_plans gp where gp.id=obj and gp.tenant_id=u.tenant_id and gp.details->'facility_ids' ? x)))) then raise exception 'Facility unavailable for this gym';end if;
   payload:=jsonb_set(payload,'{details,benefits}',to_jsonb(coalesce((select string_agg(fac.name,E'\n' order by fac.name) from public.gym_membership_facilities fac where fac.tenant_id=u.tenant_id and payload->'details'->'facility_ids' ? fac.id::text),'')));
  end if;
  insert into public.gym_plans(id,tenant_id,name,code,description,status,duration_type,duration_value,price,registration_fee,discount_type,discount_value,tax_percent,max_freeze_days,allow_renewal,allow_upgrade,branch_ids,details)
  values(coalesce(obj,gen_random_uuid()),u.tenant_id,payload->>'name',upper(payload->>'code'),coalesce(payload->>'description',''),coalesce(payload->>'status','active'),payload->>'duration_type',(payload->>'duration_value')::int,(payload->>'price')::numeric,coalesce((payload->>'registration_fee')::numeric,0),coalesce(payload->>'discount_type','fixed'),coalesce((payload->>'discount_value')::numeric,0),coalesce((payload->>'tax_percent')::numeric,0),coalesce((payload->>'max_freeze_days')::int,0),coalesce((payload->>'allow_renewal')::boolean,true),coalesce((payload->>'allow_upgrade')::boolean,true),array(select value::uuid from jsonb_array_elements_text(coalesce(payload->'branch_ids','[]'))),coalesce(payload->'details','{}'))
  on conflict(id) do update set name=excluded.name,code=excluded.code,description=excluded.description,status=excluded.status,duration_type=excluded.duration_type,duration_value=excluded.duration_value,price=excluded.price,registration_fee=excluded.registration_fee,discount_type=excluded.discount_type,discount_value=excluded.discount_value,tax_percent=excluded.tax_percent,max_freeze_days=excluded.max_freeze_days,allow_renewal=excluded.allow_renewal,allow_upgrade=excluded.allow_upgrade,branch_ids=excluded.branch_ids,details=excluded.details,updated_at=now() returning * into p;result:=to_jsonb(p);
 elsif operation in('assign','renew','change') then
  rid:=(payload->>'request_id')::uuid;if rid is null then raise exception 'Request ID required';end if;
  select * into m from public.gym_members where id=(payload->>'member_id')::uuid and tenant_id=u.tenant_id for update;
  if not found or m.status<>'active' then raise exception 'Select an active member';end if;
  b:=m.branch_id;perform public.gym_require('subscription',b);
  select * into s from public.gym_subscriptions where tenant_id=u.tenant_id and request_id=rid;
  if found then if s.member_id<>m.id then raise exception 'Request ID already used';end if;perform public.gym_require('subscription',s.branch_id);return to_jsonb(s);end if;
  select * into p from public.gym_plans where id=(payload->>'plan_id')::uuid and tenant_id=u.tenant_id and status='active';
  if not found or (cardinality(p.branch_ids)>0 and not b=any(p.branch_ids)) then raise exception 'Plan unavailable for this branch';end if;
  dt:=(payload->>'start_date')::date;if dt is null then raise exception 'Start date required';end if;
  if operation in('renew','change') then
   select * into old_s from public.gym_subscriptions where id=(payload->>'previous_id')::uuid and member_id=m.id and tenant_id=u.tenant_id for update;
   if not found or old_s.cancelled_at is not null then raise exception 'Previous membership not found or cancelled';end if;
   if operation='renew' then
    if not coalesce((old_s.plan_snapshot->>'allow_renewal')::boolean,false) then raise exception 'Renewal not allowed';end if;
    dt:=greatest(dt,old_s.end_date+1);
   else
    perform public.gym_require('approve',b);
    if not coalesce((old_s.plan_snapshot->>'allow_upgrade')::boolean,false) or nullif(trim(payload->>'reason'),'') is null then raise exception 'Plan change not allowed or reason missing';end if;
    if dt<>current_date then raise exception 'Plan changes take effect today';end if;
    update public.gym_subscriptions set cancelled_at=now(),updated_at=now() where id=old_s.id;
   end if;
  end if;
  ed:=(dt+make_interval(days=>case when p.duration_type='days' then p.duration_value when p.duration_type='weeks' then 7*p.duration_value else 0 end,months=>case when p.duration_type='months' then p.duration_value when p.duration_type='years' then 12*p.duration_value else 0 end))::date-1;
  if nullif(payload->>'end_date','') is not null then perform public.gym_require('approve',b);ed:=(payload->>'end_date')::date;end if;
  if ed<dt then raise exception 'End date precedes start date';end if;
  if exists(select 1 from public.gym_subscriptions where tenant_id=u.tenant_id and member_id=m.id and cancelled_at is null and start_date<=ed and end_date>=dt) then raise exception 'Membership dates overlap an existing subscription';end if;
  discount:=case when p.discount_type='percent' then p.price*least(p.discount_value,100)/100 else least(p.price,p.discount_value) end;
  total:=round((p.price+p.registration_fee-discount)*(1+p.tax_percent/100),2);
  if nullif(payload->>'adjustment','') is not null and (payload->>'adjustment')::numeric<>0 then perform public.gym_require('approve',b);if nullif(trim(payload->>'reason'),'') is null then raise exception 'Adjustment reason required';end if;total:=total+(payload->>'adjustment')::numeric;end if;
  amount:=coalesce((payload->>'amount_paid')::numeric,0);if total<0 or amount<0 or amount>total then raise exception 'Invalid payment or adjustment amount';end if;
  insert into public.gym_subscriptions(tenant_id,branch_id,member_id,plan_id,start_date,end_date,plan_snapshot,total,previous_id,change_reason,request_id) values(u.tenant_id,b,m.id,p.id,dt,ed,to_jsonb(p),total,old_s.id,payload->>'reason',rid) returning * into s;
  if amount>0 then
   insert into public.gym_payments(tenant_id,subscription_id,branch_id,amount,method,reference,payment_date,request_id,created_by) values(u.tenant_id,s.id,b,amount,payload->>'method',payload->>'reference',coalesce(nullif(payload->>'payment_date','')::date,current_date),rid,u.id) returning * into pay;
  end if;result:=to_jsonb(s)||jsonb_build_object('receipt',to_jsonb(pay));
 elsif operation in('payment','freeze','resume','cancel') then
  select * into s from public.gym_subscriptions where id=obj and tenant_id=u.tenant_id for update;if not found then raise exception 'Membership not found';end if;
  b:=s.branch_id;perform public.gym_require(case when operation='payment' then 'payment' else 'approve' end,b);
  select * into m from public.gym_members where id=s.member_id;
  if operation='payment' then
   rid:=(payload->>'request_id')::uuid;if rid is null then raise exception 'Request ID required';end if;
   select * into pay from public.gym_payments where tenant_id=u.tenant_id and request_id=rid;if found then if pay.subscription_id<>s.id then raise exception 'Request ID already used';end if;return to_jsonb(pay);end if;
   select coalesce(sum(gp.amount),0) into paid from public.gym_payments gp where gp.subscription_id=s.id;
   amount:=(payload->>'amount')::numeric;if amount is null or amount<=0 or amount>s.total-paid then raise exception 'Payment must not exceed outstanding balance';end if;
   insert into public.gym_payments(tenant_id,subscription_id,branch_id,amount,method,reference,payment_date,request_id,created_by) values(u.tenant_id,s.id,b,amount,payload->>'method',payload->>'reference',coalesce(nullif(payload->>'payment_date','')::date,current_date),rid,u.id) returning * into pay;result:=to_jsonb(pay);
  elsif operation='freeze' then
   dt:=(payload->>'start_date')::date;ed:=(payload->>'end_date')::date;days:=ed-dt+1;
   if s.cancelled_at is not null or dt<greatest(s.start_date,current_date) or dt>s.end_date or days is null or days<=0 then raise exception 'Invalid freeze dates';end if;
   if days+coalesce((select sum(case when resumed_on is null then end_date-start_date+1 else resumed_on-start_date end) from public.gym_freezes where subscription_id=s.id),0)>coalesce((s.plan_snapshot->>'max_freeze_days')::int,0) then raise exception 'Plan freeze limit exceeded';end if;
   if exists(select 1 from public.gym_freezes where subscription_id=s.id and start_date<=ed and coalesce(resumed_on-1,end_date)>=dt) then raise exception 'Freeze periods overlap';end if;
   if exists(select 1 from public.gym_subscriptions where member_id=s.member_id and id<>s.id and cancelled_at is null and start_date<=s.end_date+days and end_date>=s.start_date) then raise exception 'Freeze extension overlaps another membership';end if;
   insert into public.gym_freezes(tenant_id,subscription_id,start_date,end_date,reason,approved_by) values(u.tenant_id,s.id,dt,ed,payload->>'reason',u.id) returning * into f;
   update public.gym_subscriptions set end_date=end_date+days,updated_at=now() where id=s.id;result:=to_jsonb(f);
  elsif operation='resume' then
   select * into f from public.gym_freezes where subscription_id=s.id and resumed_on is null and current_date between start_date and end_date for update;
   if not found then raise exception 'No current freeze to resume';end if;
   days:=f.end_date-current_date+1;
   update public.gym_freezes set resumed_on=current_date where id=f.id;
   update public.gym_subscriptions set end_date=end_date-days,updated_at=now() where id=s.id;result:=jsonb_build_object('resumed',true);
  else
   if nullif(trim(payload->>'reason'),'') is null then raise exception 'Cancellation reason required';end if;
   update public.gym_subscriptions set cancelled_at=now(),change_reason=payload->>'reason',updated_at=now() where id=s.id;result:=jsonb_build_object('cancelled',true);
  end if;
 else raise exception 'Unknown operation';end if;
 insert into public.gym_activities(tenant_id,branch_id,member_id,actor_id,action,description) values(u.tenant_id,b,m.id,u.id,operation,replace(operation,'_',' '));
 return result;
end $$;

create or replace function public.gym_core_read(resource text,filters jsonb default '{}') returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u public.tenant_users;result jsonb;rows jsonb;num bigint;lim int;offst int;q text;b uuid;obj uuid;from_date date;to_date date;
begin
 u:=public.gym_require(case when coalesce((filters->>'export')::boolean,false) then 'export' else 'view' end);
 b:=nullif(filters->>'branch_id','')::uuid;if b is not null then perform public.gym_require('view',b);end if;
 obj:=nullif(filters->>'id','')::uuid;q:='%'||coalesce(filters->>'q','')||'%';lim:=least(100,greatest(1,coalesce((filters->>'limit')::int,20)));offst:=greatest(0,coalesce((filters->>'offset')::int,0));
 from_date:=coalesce(nullif(filters->>'from','')::date,date_trunc('month',current_date)::date);to_date:=coalesce(nullif(filters->>'to','')::date,current_date);
 if to_date<from_date or to_date-from_date>3660 then raise exception 'Invalid date range (maximum 10 years)';end if;
 if resource='context' then
  return jsonb_build_object('user',jsonb_build_object('name',u.name,'role',u.role),'branches',(select coalesce(jsonb_agg(to_jsonb(br)),'[]') from public.gym_branches br where br.tenant_id=u.tenant_id and public.gym_can_branch(br.tenant_id,br.id)),'settings',(select to_jsonb(ts) from public.tenant_settings ts where ts.tenant_id=u.tenant_id));
 elsif resource='members' then
  with filtered as(select m.*,br.name as branch_name,(select jsonb_build_object('name',s.plan_snapshot->>'name','end_date',s.end_date,'status',public.gym_subscription_state(s)) from public.gym_subscriptions s where s.member_id=m.id and s.tenant_id=u.tenant_id and public.gym_can_branch(s.tenant_id,s.branch_id) and s.cancelled_at is null order by (s.start_date<=current_date and s.end_date>=current_date) desc,s.end_date desc limit 1) as membership
  from public.gym_members m join public.gym_branches br on br.id=m.branch_id where m.tenant_id=u.tenant_id and public.gym_can_branch(m.tenant_id,m.branch_id) and (b is null or m.branch_id=b)
  and (m.first_name||' '||m.last_name||' '||m.code||' '||m.mobile||' '||coalesce(m.email,'')) ilike q
  and (nullif(filters->>'status','') is null or m.status=filters->>'status') and (nullif(filters->>'from','') is null or m.joining_date>=from_date) and (nullif(filters->>'to','') is null or m.joining_date<=to_date)
  and (nullif(filters->>'membership_status','') is null or exists(select 1 from public.gym_subscriptions s where s.member_id=m.id and s.tenant_id=m.tenant_id and public.gym_can_branch(s.tenant_id,s.branch_id) and public.gym_subscription_state(s)=filters->>'membership_status'))),
  page as(select * from filtered order by case when filters->>'sort'='name' then first_name end asc,created_at desc,id limit lim offset offst)
  select jsonb_build_object('rows',(select coalesce(jsonb_agg(to_jsonb(page)),'[]') from page),'total',(select count(*) from filtered)) into result;
 elsif resource='facilities' then
  select jsonb_build_object('rows',coalesce(jsonb_agg(to_jsonb(fac) order by lower(fac.name)),'[]')) into result from public.gym_membership_facilities fac where fac.tenant_id=u.tenant_id;
 elsif resource='plans' then
  select jsonb_build_object('rows',coalesce(jsonb_agg(to_jsonb(p)||jsonb_build_object('assigned_members',(select count(distinct member_id) from public.gym_subscriptions s where s.plan_id=p.id and public.gym_can_branch(s.tenant_id,s.branch_id)))),'[]')) into result from public.gym_plans p where p.tenant_id=u.tenant_id and (cardinality(p.branch_ids)=0 or exists(select 1 from unnest(p.branch_ids) x where public.gym_can_branch(p.tenant_id,x)));
 elsif resource='subscriptions' then
  with filtered as(select s.*,m.first_name||' '||m.last_name as member_name,m.code as member_code,m.mobile,m.email,public.gym_subscription_state(s) as status,coalesce((select sum(amount) from public.gym_payments where subscription_id=s.id),0) as paid
  from public.gym_subscriptions s join public.gym_members m on m.id=s.member_id where s.tenant_id=u.tenant_id and public.gym_can_branch(s.tenant_id,s.branch_id) and (b is null or s.branch_id=b)
  and (m.first_name||' '||m.last_name||' '||s.code||' '||m.code) ilike q
  and (nullif(filters->>'status','') is null or public.gym_subscription_state(s)=filters->>'status')
  and (nullif(filters->>'days','') is null or (s.cancelled_at is null and s.end_date between current_date and current_date+(filters->>'days')::int))
  and (not coalesce((filters->>'pending')::boolean,false) or s.total>coalesce((select sum(amount) from public.gym_payments where subscription_id=s.id),0))),
  page as(select * from filtered order by end_date,id limit lim offset offst)
  select jsonb_build_object('rows',(select coalesce(jsonb_agg(to_jsonb(page)),'[]') from page),'total',(select count(*) from filtered)) into result;
 elsif resource='profile' then
  if not exists(select 1 from public.gym_members where id=obj and tenant_id=u.tenant_id and public.gym_can_branch(tenant_id,branch_id)) then raise exception 'Member not found' using errcode='42501';end if;
  select jsonb_build_object('member',to_jsonb(m),'subscriptions',(select coalesce(jsonb_agg(to_jsonb(s)||jsonb_build_object('status',public.gym_subscription_state(s),'paid',(select coalesce(sum(amount),0) from public.gym_payments where subscription_id=s.id)) order by s.start_date desc),'[]') from public.gym_subscriptions s where s.member_id=obj and public.gym_can_branch(s.tenant_id,s.branch_id)),
  'payments',(select coalesce(jsonb_agg(to_jsonb(p) order by p.payment_date desc),'[]') from public.gym_payments p join public.gym_subscriptions s on s.id=p.subscription_id where s.member_id=obj and public.gym_can_branch(p.tenant_id,p.branch_id)),
  'attendance',(select coalesce(jsonb_agg(to_jsonb(a)),'[]') from public.gym_attendance a where a.member_id=obj and public.gym_can_branch(a.tenant_id,a.branch_id)),
  'activities',(select coalesce(jsonb_agg(to_jsonb(a) order by a.created_at desc),'[]') from public.gym_activities a where a.member_id=obj and public.gym_can_branch(a.tenant_id,a.branch_id))) into result from public.gym_members m where id=obj;
 elsif resource='dashboard' then
  with members as(select * from public.gym_members where tenant_id=u.tenant_id and public.gym_can_branch(tenant_id,branch_id) and (b is null or branch_id=b)),
  subs as(select s.*,public.gym_subscription_state(s) as state from public.gym_subscriptions s where tenant_id=u.tenant_id and public.gym_can_branch(tenant_id,branch_id) and (b is null or branch_id=b)),
  payments as(select * from public.gym_payments where tenant_id=u.tenant_id and public.gym_can_branch(tenant_id,branch_id) and (b is null or branch_id=b)),
  attendance as(select * from public.gym_attendance where tenant_id=u.tenant_id and public.gym_can_branch(tenant_id,branch_id) and (b is null or branch_id=b))
  select jsonb_build_object('stats',jsonb_build_object('total_members',(select count(*) from members),'active_members',(select count(*) from members where status='active'),'inactive_members',(select count(*) from members where status='inactive'),'new_members',(select count(*) from members where joining_date between from_date and to_date),'active_memberships',(select count(*) from subs where state='active'),'expired_memberships',(select count(*) from subs where state='expired'),'attendance_today',(select count(*) from attendance where check_in::date=current_date),'revenue',(select coalesce(sum(amount),0) from payments where payment_date between from_date and to_date),'pending',(select coalesce(sum(total),0) from subs)-(select coalesce(sum(amount),0) from payments),'upcoming_expirations',(select count(*) from subs where cancelled_at is null and end_date between current_date and current_date+7)),
  'previous_revenue',(select coalesce(sum(amount),0) from payments where payment_date between from_date-(to_date-from_date+1) and from_date-1),
  'growth',(select coalesce(jsonb_agg(x),'[]') from (select joining_date as day,count(*) as value from members where joining_date between from_date and to_date group by joining_date order by joining_date)x),
  'revenue',(select coalesce(jsonb_agg(x),'[]') from (select payment_date as day,sum(amount) as value from payments where payment_date between from_date and to_date group by payment_date order by payment_date)x),
  'attendance',(select coalesce(jsonb_agg(x),'[]') from (select check_in::date as day,count(*) as value from attendance where check_in::date between from_date and to_date group by check_in::date order by check_in::date)x),
  'distribution',(select coalesce(jsonb_agg(x),'[]') from(select plan_snapshot->>'name' as day,count(*) as value from subs where state='active' group by plan_snapshot->>'name')x),
  'recent_members',(select coalesce(jsonb_agg(x),'[]') from(select id,first_name,last_name,joining_date from members order by created_at desc limit 5)x),
  'expirations',(select coalesce(jsonb_agg(x),'[]') from(select s.id,s.member_id,m.first_name||' '||m.last_name as name,s.end_date from subs s join members m on m.id=s.member_id where s.cancelled_at is null and s.end_date between current_date and current_date+15 order by s.end_date limit 10)x),
  'payments',(select coalesce(jsonb_agg(x),'[]') from(select * from payments order by created_at desc limit 5)x),
  'activities',(select coalesce(jsonb_agg(x),'[]') from(select action,description,created_at from public.gym_activities where tenant_id=u.tenant_id and (branch_id is null and u.role in('Super Admin','Gym Owner') or public.gym_can_branch(tenant_id,branch_id)) and (b is null or branch_id=b) order by created_at desc limit 8)x)) into result;
 else raise exception 'Unknown resource';end if;
 return result;
end $$;

commit;
