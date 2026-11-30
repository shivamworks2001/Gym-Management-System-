begin;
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
 elsif operation='plan_save' then
  perform public.gym_require('manage');
  if exists(select 1 from jsonb_array_elements_text(coalesce(payload->'branch_ids','[]')) x where not exists(select 1 from public.gym_branches where tenant_id=u.tenant_id and id=x::uuid)) then raise exception 'Invalid plan branch';end if;
  if obj is not null and not exists(select 1 from public.gym_plans where id=obj and tenant_id=u.tenant_id) then raise exception 'Plan not found';end if;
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


commit;
