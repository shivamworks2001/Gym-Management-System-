begin;
create table public.platform_leads(
 id uuid primary key default gen_random_uuid(),code text not null unique default ('LEAD-'||upper(substr(gen_random_uuid()::text,1,8))),
 gym_name text not null check(length(trim(gym_name)) between 1 and 150),contact_name text not null check(length(trim(contact_name)) between 1 and 150),
 email text not null check(email ~ '^[^ @]+@[^ @]+[.][^ @]+$'),phone text not null check(length(trim(phone)) between 5 and 30),city text not null default '',
 source text not null default 'direct' check(source in('direct','website','referral','social','phone','other')),
 status text not null default 'new' check(status in('new','contacted','demo_scheduled','qualified','converted','lost')),
 priority text not null default 'normal' check(priority in('low','normal','high')),
 owner_id uuid references public.system_users(id),plan_id uuid references public.platform_plans(id),tenant_id uuid references public.tenants(id),
 next_follow_up date,notes text not null default '' check(length(notes)<=8000),lost_reason text not null default '',
 archived boolean not null default false,version integer not null default 1,created_by uuid references public.system_users(id),
 created_at timestamptz not null default now(),updated_at timestamptz not null default now(),
 check((status='converted')=(tenant_id is not null)),check(status<>'lost' or length(trim(lost_reason))>0));
create unique index platform_leads_duplicate on public.platform_leads(lower(trim(gym_name)),lower(trim(email))) where not archived;
create index platform_leads_followup on public.platform_leads(next_follow_up) where not archived;
create index platform_leads_status on public.platform_leads(status,created_at desc);
create table public.platform_lead_activity(id uuid primary key default gen_random_uuid(),lead_id uuid not null references public.platform_leads(id),actor_id uuid references public.system_users(id),kind text not null,description text not null,created_at timestamptz not null default now());
create index platform_lead_activity_lead on public.platform_lead_activity(lead_id,created_at desc);
alter table public.platform_leads enable row level security;
alter table public.platform_lead_activity enable row level security;
revoke all on public.platform_leads,public.platform_lead_activity from anon,authenticated;
create function public.platform_leads_manage(action text,payload jsonb default '{}') returns jsonb language plpgsql security definer set search_path=public as $$
declare lead public.platform_leads;result jsonb;event text;pg int:=least(100000,greatest(1,coalesce((payload->>'page')::int,1)));new_owner uuid;new_plan uuid;new_tenant uuid;
begin
 if not public.is_platform_admin() then raise exception 'Access denied';end if;
 if action='context' then return jsonb_build_object('owners',(select coalesce(jsonb_agg(x),'[]') from (select id,name from public.system_users where status='active' and role_id in('system-admin','support-admin') order by name)x),'plans',(select coalesce(jsonb_agg(x),'[]') from (select id,name from public.platform_plans where status='active' order by name)x));end if;
 if action='list' then
 with filtered as (select l.*,u.name owner_name from public.platform_leads l left join public.system_users u on u.id=l.owner_id where l.archived=coalesce((payload->>'archived')::boolean,false)
 and (coalesce(payload->>'status','')='' or l.status=payload->>'status') and (coalesce(payload->>'source','')='' or l.source=payload->>'source')
 and (coalesce(payload->>'owner_id','')='' or l.owner_id=(payload->>'owner_id')::uuid)
 and (coalesce(payload->>'due','')<>'true' or (l.next_follow_up<=current_date and l.status not in('lost','converted')))
 and (coalesce(payload->>'from','')='' or l.created_at::date>=(payload->>'from')::date) and (coalesce(payload->>'to','')='' or l.created_at::date<=(payload->>'to')::date)
 and concat_ws(' ',l.code,l.gym_name,l.contact_name,l.email,l.phone) ilike '%'||left(coalesce(payload->>'q',''),150)||'%')
 select jsonb_build_object('items',coalesce((select jsonb_agg(x) from (select * from filtered order by created_at desc,id limit 20 offset (pg-1)*20)x),'[]'),'total',(select count(*) from filtered),
 'stats',(select jsonb_build_object('total',count(*),'new',count(*) filter(where status='new'),'demo',count(*) filter(where status='demo_scheduled'),'due',count(*) filter(where next_follow_up<=current_date and status not in('converted','lost')),'converted',count(*) filter(where status='converted')) from public.platform_leads where not archived)) into result;return result;
 end if;
 if action='detail' then return (select jsonb_build_object('lead',to_jsonb(l),'history',coalesce((select jsonb_agg(x) from(select a.*,u.name actor_name from public.platform_lead_activity a left join public.system_users u on u.id=a.actor_id where a.lead_id=l.id order by a.created_at desc limit 100)x),'[]')) from public.platform_leads l where l.id=(payload->>'id')::uuid);end if;
 if action not in('save','followup','convert','archive','restore') then raise exception 'Unknown lead operation';end if;
 if nullif(payload->>'id','') is not null then
 select * into lead from public.platform_leads where id=(payload->>'id')::uuid for update;
 if lead.id is null then raise exception 'Enquiry not found';end if;
 if lead.version is distinct from (payload->>'version')::int then raise exception 'Enquiry changed. Refresh and retry';end if;
 elsif action<>'save' then raise exception 'Enquiry ID required';end if;
 if lead.archived and action<>'restore' then raise exception 'Restore this enquiry before editing';end if;
 if action='save' then
 if coalesce(payload->>'status','new') not in('new','contacted','demo_scheduled','qualified','lost') then raise exception 'Use Link registered gym to convert a lead';end if;
 if lead.status='converted' then raise exception 'Converted enquiries are read-only';end if;
 new_owner=nullif(payload->>'owner_id','')::uuid;new_plan=nullif(payload->>'plan_id','')::uuid;
 if new_owner is not null and not exists(select 1 from public.system_users where id=new_owner and status='active' and role_id in('system-admin','support-admin')) then raise exception 'Select an active platform administrator';end if;
 if new_plan is not null and not exists(select 1 from public.platform_plans where id=new_plan and status='active') then raise exception 'Select an active platform plan';end if;
 if lead.id is null then
 insert into public.platform_leads(gym_name,contact_name,email,phone,city,source,status,priority,owner_id,plan_id,next_follow_up,notes,lost_reason,created_by)
 values(trim(payload->>'gym_name'),trim(payload->>'contact_name'),lower(trim(payload->>'email')),trim(payload->>'phone'),left(coalesce(payload->>'city',''),150),coalesce(payload->>'source','direct'),coalesce(payload->>'status','new'),coalesce(payload->>'priority','normal'),new_owner,new_plan,nullif(payload->>'next_follow_up','')::date,coalesce(payload->>'notes',''),left(coalesce(payload->>'lost_reason',''),1000),auth.uid()) returning * into lead;event='Enquiry created';
 else
 update public.platform_leads set gym_name=trim(payload->>'gym_name'),contact_name=trim(payload->>'contact_name'),email=lower(trim(payload->>'email')),phone=trim(payload->>'phone'),city=left(coalesce(payload->>'city',''),150),source=payload->>'source',status=payload->>'status',priority=payload->>'priority',owner_id=new_owner,plan_id=new_plan,next_follow_up=nullif(payload->>'next_follow_up','')::date,notes=coalesce(payload->>'notes',''),lost_reason=left(coalesce(payload->>'lost_reason',''),1000) where id=lead.id returning * into lead;event='Enquiry updated; status: '||lead.status;
 end if;
 elsif action='followup' then
 if lead.status in('lost','converted') then raise exception 'This enquiry is closed';end if;
 if length(trim(coalesce(payload->>'note',''))) not between 1 and 4000 then raise exception 'Enter a follow-up note (1–4000 characters)';end if;
 update public.platform_leads set next_follow_up=nullif(payload->>'next_follow_up','')::date where id=lead.id;event=payload->>'note';
 elsif action='convert' then
 if not exists(select 1 from public.system_users where id=auth.uid() and role_id='system-admin' and status='active') then raise exception 'Only System Admins can link a registered gym';end if;
 if lead.status in('lost','converted') then raise exception 'This enquiry is closed';end if;
 select id into new_tenant from public.tenants where tenant_code=trim(payload->>'tenant_code');
 if new_tenant is null then raise exception 'Gym ID not found. Register the gym first';end if;
 if exists(select 1 from public.platform_leads where tenant_id=new_tenant) then raise exception 'Gym already linked to an enquiry';end if;
 update public.platform_leads set status='converted',tenant_id=new_tenant,next_follow_up=null where id=lead.id;event='Linked registered gym '||(payload->>'tenant_code');
 else
 update public.platform_leads set archived=(action='archive') where id=lead.id;event=initcap(action)||' enquiry';
 end if;
 update public.platform_leads set version=version+1,updated_at=now() where id=lead.id returning * into lead;
 insert into public.platform_lead_activity(lead_id,actor_id,kind,description) values(lead.id,auth.uid(),action,event);
 insert into public.audit_logs(actor_system_user_id,action,description) values(auth.uid(),'PLATFORM_LEAD_'||upper(action),lead.code||': '||event);
 return to_jsonb(lead);
end $$;
create unique index platform_lead_tenant on public.platform_leads(tenant_id) where tenant_id is not null;
revoke all on function public.platform_leads_manage(text,jsonb) from public,anon;
grant execute on function public.platform_leads_manage(text,jsonb) to authenticated;
commit;
