begin;
create table public.gym_inquiries(
 id uuid primary key default gen_random_uuid(),tenant_id uuid not null references public.tenants(id),branch_id uuid not null,
 code text not null default ('INQ-'||upper(substr(gen_random_uuid()::text,1,8))),
 first_name text not null check(length(trim(first_name)) between 1 and 100),last_name text not null default '',
 phone text not null check(length(phone) between 6 and 20),email text,
 source text not null default 'Walk-in' check(source in('Walk-in','Phone','Website','Social media','Referral','Other')),
 status text not null default 'new' check(status in('new','contacted','trial','interested','not_interested','converted','archived')),
 interest text not null default '',notes text not null default '',assigned_to uuid references public.tenant_users(id),
 next_followup timestamptz,member_id uuid,created_by uuid not null references public.tenant_users(id),
 created_at timestamptz not null default now(),updated_at timestamptz not null default now(),
 unique(tenant_id,id),unique(tenant_id,code),foreign key(tenant_id,branch_id) references public.gym_branches(tenant_id,id),
 foreign key(tenant_id,member_id) references public.gym_members(tenant_id,id)
);
create unique index gym_inquiry_phone on public.gym_inquiries(tenant_id,phone) where status<>'archived';
create index gym_inquiry_filter on public.gym_inquiries(tenant_id,branch_id,status,created_at desc);
create index gym_inquiry_followup on public.gym_inquiries(tenant_id,branch_id,next_followup) where next_followup is not null;
create table public.gym_inquiry_events(
 id uuid primary key default gen_random_uuid(),tenant_id uuid not null,inquiry_id uuid not null,
 kind text not null check(kind in('visit','followup','note')),occurred_at timestamptz not null default now(),ended_at timestamptz,
 notes text not null default '',outcome text not null default '',actor_id uuid not null references public.tenant_users(id),
 request_id uuid not null,created_at timestamptz not null default now(),updated_at timestamptz not null default now(),
 unique(tenant_id,request_id),foreign key(tenant_id,inquiry_id) references public.gym_inquiries(tenant_id,id),check(ended_at is null or ended_at>=occurred_at)
);
create index gym_inquiry_history on public.gym_inquiry_events(tenant_id,inquiry_id,occurred_at desc);
create unique index gym_inquiry_open_visit on public.gym_inquiry_events(inquiry_id) where kind='visit' and ended_at is null;
alter table public.gym_inquiries enable row level security;
alter table public.gym_inquiry_events enable row level security;
revoke all on public.gym_inquiries,public.gym_inquiry_events from public,anon,authenticated;
create function public.gym_inquiry_require(b uuid default null) returns public.tenant_users language plpgsql stable security definer set search_path='' as $$
declare u public.tenant_users;
begin
 u:=public.gym_actor();
 if u.role not in('Super Admin','Gym Owner','Branch Manager','Receptionist') then raise exception 'Inquiry access is not permitted for your role' using errcode='42501';end if;
 if b is not null and not public.gym_can_branch(u.tenant_id,b) then raise exception 'Branch access denied' using errcode='42501';end if;return u;
end $$;
create function public.gym_inquiry_write(operation text,payload jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare u public.tenant_users;i public.gym_inquiries;ev public.gym_inquiry_events;b uuid;obj uuid;a uuid;rid uuid;st text;ph text;result jsonb;
begin
 u:=public.gym_inquiry_require();if pg_column_size(payload)>100000 then raise exception 'Form is too large';end if;
 obj:=nullif(payload->>'id','')::uuid;
 if obj is not null then select * into i from public.gym_inquiries where id=obj and tenant_id=u.tenant_id for update;if not found then raise exception 'Inquiry not found' using errcode='42501';end if;perform public.gym_inquiry_require(i.branch_id);end if;
 if operation='save' then
  if i.status in('converted','archived') then raise exception 'Converted or archived inquiries are read-only';end if;
  b:=coalesce(nullif(payload->>'branch_id','')::uuid,i.branch_id);perform public.gym_inquiry_require(b);
  if not exists(select 1 from public.gym_branches where id=b and tenant_id=u.tenant_id and active) then raise exception 'Select an active authorized branch';end if;
  if i.id is not null and b<>i.branch_id then raise exception 'Keep the original branch to preserve inquiry history';end if;
  a:=nullif(payload->>'assigned_to','')::uuid;
  if a is not null and not exists(select 1 from public.tenant_users t where t.id=a and t.tenant_id=u.tenant_id and t.status='active' and (t.role in('Super Admin','Gym Owner') or t.role in('Branch Manager','Branch Admin','Gym Manager','Receptionist') and exists(select 1 from public.gym_branch_access ba where ba.tenant_user_id=t.id and ba.branch_id=b))) then raise exception 'Select an authorized inquiry owner';end if;
  st:=coalesce(payload->>'status','new');if st not in('new','contacted','trial','interested','not_interested') then raise exception 'Invalid inquiry status';end if;
  ph:=regexp_replace(coalesce(payload->>'phone',''),'[^0-9+]','','g');
  if nullif(trim(payload->>'first_name'),'') is null or length(ph)<6 then raise exception 'Name and valid phone number required';end if;
  if nullif(payload->>'email','') is not null and payload->>'email' !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$' then raise exception 'Enter a valid email';end if;
  insert into public.gym_inquiries(id,tenant_id,branch_id,first_name,last_name,phone,email,source,status,interest,notes,assigned_to,next_followup,created_by)
  values(coalesce(obj,gen_random_uuid()),u.tenant_id,b,trim(payload->>'first_name'),coalesce(payload->>'last_name',''),ph,nullif(lower(trim(payload->>'email')),''),coalesce(payload->>'source','Walk-in'),st,coalesce(payload->>'interest',''),coalesce(payload->>'notes',''),a,nullif(payload->>'next_followup','')::timestamptz,u.id)
  on conflict(id) do update set first_name=excluded.first_name,last_name=excluded.last_name,phone=excluded.phone,email=excluded.email,source=excluded.source,status=excluded.status,interest=excluded.interest,notes=excluded.notes,assigned_to=excluded.assigned_to,next_followup=excluded.next_followup,updated_at=now() returning * into i;
 elsif operation='archive' then
  if i.id is null then raise exception 'Select an inquiry';end if;
  perform public.gym_require('approve',i.branch_id);
  if exists(select 1 from public.gym_inquiry_events where inquiry_id=i.id and kind='visit' and ended_at is null) then raise exception 'Check out the visitor before archiving';end if;
  update public.gym_inquiries set status='archived',next_followup=null,updated_at=now() where id=i.id returning * into i;
 elsif operation='convert' then
  if i.id is null or i.status='archived' then raise exception 'Select an active inquiry';end if;
  if i.member_id is not null then return to_jsonb(i);end if;
  result:=public.gym_core_write('member_save',jsonb_build_object('first_name',i.first_name,'last_name',i.last_name,'mobile',i.phone,'email',i.email,'branch_id',i.branch_id,'status','active','joining_date',current_date,'details',jsonb_build_object('source',i.source)));
  update public.gym_inquiries set member_id=(result->>'id')::uuid,status='converted',next_followup=null,updated_at=now() where id=i.id returning * into i;
 elsif operation in('event','checkout') then
  if i.id is null or i.status='archived' then raise exception 'Select an active inquiry';end if;
  if operation='checkout' then
   update public.gym_inquiry_events set ended_at=now(),updated_at=now() where id=(payload->>'event_id')::uuid and inquiry_id=i.id and kind='visit' and ended_at is null returning * into ev;
   if ev.id is null then raise exception 'No open visit found';end if;
  else
   rid:=(payload->>'request_id')::uuid;if rid is null then raise exception 'Request ID required';end if;
   select * into ev from public.gym_inquiry_events where tenant_id=u.tenant_id and request_id=rid;
   if found then if ev.inquiry_id<>i.id then raise exception 'Request ID is already used';end if;return to_jsonb(i);end if;
   if payload->>'kind' not in('visit','followup','note') then raise exception 'Invalid activity';end if;
   if payload->>'kind' in('followup','note') and nullif(trim(payload->>'notes'),'') is null then raise exception 'Enter activity notes';end if;
   insert into public.gym_inquiry_events(tenant_id,inquiry_id,kind,notes,outcome,actor_id,request_id) values(u.tenant_id,i.id,payload->>'kind',coalesce(payload->>'notes',''),coalesce(payload->>'outcome',''),u.id,rid) returning * into ev;
   if payload->>'kind'='followup' then
    if i.status='converted' then raise exception 'Converted inquiries do not need follow-ups';end if;
    st:=coalesce(nullif(payload->>'status',''),i.status);if st not in('new','contacted','trial','interested','not_interested') then raise exception 'Invalid inquiry status';end if;
    update public.gym_inquiries set next_followup=nullif(payload->>'next_followup','')::timestamptz,status=st,updated_at=now() where id=i.id returning * into i;
   end if;
  end if;
 else raise exception 'Unknown inquiry operation';end if;
 insert into public.gym_activities(tenant_id,branch_id,actor_id,member_id,action,description) values(u.tenant_id,i.branch_id,u.id,i.member_id,'inquiry_'||operation,i.code||' · '||operation);
 return to_jsonb(i);
end $$;
create function public.gym_inquiry_read(resource text,filters jsonb default '{}') returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u public.tenant_users;i public.gym_inquiries;result jsonb;b uuid;lim int;offst int;
begin
 u:=public.gym_inquiry_require();b:=nullif(filters->>'branch_id','')::uuid;if b is not null then perform public.gym_inquiry_require(b);end if;
 lim:=least(100,greatest(1,coalesce((filters->>'limit')::int,20)));offst:=greatest(0,coalesce((filters->>'offset')::int,0));
 if resource='owners' then
 return jsonb_build_object('rows',(select coalesce(jsonb_agg(jsonb_build_object('id',t.id,'name',t.name)),'[]') from public.tenant_users t where t.tenant_id=u.tenant_id and t.status='active' and (t.role in('Super Admin','Gym Owner') or t.role in('Branch Manager','Branch Admin','Gym Manager','Receptionist') and exists(select 1 from public.gym_branch_access a where a.tenant_user_id=t.id and a.branch_id=b))));
 end if;
 if resource='profile' then
 select * into i from public.gym_inquiries where id=(filters->>'id')::uuid and tenant_id=u.tenant_id;if not found then raise exception 'Inquiry not found' using errcode='42501';end if;perform public.gym_inquiry_require(i.branch_id);
 return to_jsonb(i)||jsonb_build_object('history',(select coalesce(jsonb_agg(x),'[]') from(select e.*,t.name actor_name from public.gym_inquiry_events e join public.tenant_users t on t.id=e.actor_id where e.inquiry_id=i.id order by e.occurred_at desc,e.id limit lim offset offst)x),'history_total',(select count(*) from public.gym_inquiry_events where inquiry_id=i.id));
 end if;
 if resource not in('list','dashboard') then raise exception 'Unknown inquiry resource';end if;
 with visible as(
 select lead.*,br.name branch_name,t.name owner_name from public.gym_inquiries lead join public.gym_branches br on br.id=lead.branch_id left join public.tenant_users t on t.id=lead.assigned_to
 where lead.tenant_id=u.tenant_id and public.gym_can_branch(lead.tenant_id,lead.branch_id) and (b is null or lead.branch_id=b)
 and concat_ws(' ',lead.code,lead.first_name,lead.last_name,lead.phone,lead.email) ilike '%'||coalesce(filters->>'search','')||'%'
 and (nullif(filters->>'status','') is null or lead.status=filters->>'status')
 and (nullif(filters->>'source','') is null or lead.source=filters->>'source')
 and (nullif(filters->>'assigned_to','') is null or lead.assigned_to=(filters->>'assigned_to')::uuid)
 and (nullif(filters->>'from','') is null or lead.created_at>=(filters->>'from')::date)
 and (nullif(filters->>'to','') is null or lead.created_at<(filters->>'to')::date+1)
 and (coalesce(filters->>'engaged','')<>'yes' or lead.status in('interested','trial'))
 and (coalesce(filters->>'due','')<>'yes' or lead.next_followup<=now() and lead.status not in('archived','converted','not_interested'))
 and (coalesce(filters->>'inside','')<>'yes' or exists(select 1 from public.gym_inquiry_events e where e.inquiry_id=lead.id and e.kind='visit' and e.ended_at is null))
 ) select case when resource='dashboard' then jsonb_build_object('total',(select count(*) from visible where status<>'archived'),'new',(select count(*) from visible where status='new'),'interested',(select count(*) from visible where status in('interested','trial')),'converted',(select count(*) from visible where member_id is not null),'due',(select count(*) from visible where next_followup<=now() and status not in('archived','converted','not_interested')),'inside',(select count(*) from public.gym_inquiry_events e join visible v on v.id=e.inquiry_id where e.kind='visit' and e.ended_at is null)) else
 jsonb_build_object('total',(select count(*) from visible),'rows',(select coalesce(jsonb_agg(x),'[]') from(select * from visible order by case when filters->>'sort'='name' then first_name end,case when filters->>'sort'='followup' then next_followup end asc nulls last,created_at desc,id limit lim offset offst)x)) end into result;return result;
end $$;
revoke all on function public.gym_inquiry_require(uuid),public.gym_inquiry_write(text,jsonb),public.gym_inquiry_read(text,jsonb) from public,anon,authenticated;
grant execute on function public.gym_inquiry_write(text,jsonb),public.gym_inquiry_read(text,jsonb) to authenticated;
commit;
