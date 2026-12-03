begin;
create table public.gym_staff (
 id uuid primary key default gen_random_uuid(),tenant_id uuid not null references public.tenants(id),branch_id uuid not null,
 code text not null default ('EMP-'||upper(substr(gen_random_uuid()::text,1,8))),first_name text not null,last_name text not null default '',
 employee_type text not null check(employee_type in('Staff','Trainer')),designation text not null,phone text not null,email text not null,
 joining_date date not null,status text not null check(status in('active','inactive','archived')),
 details jsonb not null default '{}',salary numeric(12,2) not null default 0 check(salary>=0),
 tenant_user_id uuid references public.tenant_users(id),login_email text,login_role text,login_enabled boolean not null default false,
 created_at timestamptz not null default now(),updated_at timestamptz not null default now(),unique(tenant_id,id),unique(tenant_id,code),
 foreign key(tenant_id,branch_id) references public.gym_branches(tenant_id,id),check(length(trim(first_name)) between 1 and 100),check(length(trim(phone)) between 6 and 30)
);
create unique index gym_staff_email on public.gym_staff(tenant_id,lower(email));
create unique index gym_staff_user on public.gym_staff(tenant_user_id) where tenant_user_id is not null;
create index gym_staff_filter on public.gym_staff(tenant_id,branch_id,status,employee_type);
create table public.gym_staff_records (
 id uuid primary key default gen_random_uuid(),tenant_id uuid not null,branch_id uuid not null,staff_id uuid not null,member_id uuid,
 kind text not null check(kind in('assignment','workout','session','attendance','leave','payroll','document')),
 starts_at timestamptz,ends_at timestamptz,status text not null default 'active',data jsonb not null default '{}',
 request_id uuid not null,created_by uuid not null references public.tenant_users(id),created_at timestamptz not null default now(),updated_at timestamptz not null default now(),
 foreign key(tenant_id,staff_id) references public.gym_staff(tenant_id,id),foreign key(tenant_id,branch_id) references public.gym_branches(tenant_id,id),
 foreign key(tenant_id,member_id) references public.gym_members(tenant_id,id),unique(tenant_id,request_id),check(ends_at is null or ends_at>=starts_at)
);
create index gym_staff_record_filter on public.gym_staff_records(tenant_id,branch_id,kind,starts_at);
create index gym_staff_record_employee on public.gym_staff_records(tenant_id,staff_id,kind);
create unique index gym_staff_assignment on public.gym_staff_records(tenant_id,staff_id,member_id) where kind='assignment' and status='active';
create unique index gym_staff_open_attendance on public.gym_staff_records(tenant_id,staff_id) where kind='attendance' and ends_at is null and status<>'deleted';
create unique index gym_staff_pay_month on public.gym_staff_records(tenant_id,staff_id,(data->>'month')) where kind='payroll' and status<>'deleted';
alter table public.gym_staff enable row level security;
alter table public.gym_staff_records enable row level security;
revoke all on public.gym_staff,public.gym_staff_records from public,anon,authenticated;

create function public.gym_staff_actor() returns public.tenant_users language plpgsql stable security definer set search_path='' as $$
declare u public.tenant_users;
begin
 if (select count(*) from public.tenant_users where auth_user_id=auth.uid() and status='active')<>1 then raise exception 'Active gym account required' using errcode='42501';end if;
 select * into u from public.tenant_users where auth_user_id=auth.uid() and status='active';
 if u.role not in('Super Admin','Gym Owner','Branch Admin','Gym Manager','Branch Manager','Receptionist','Trainer','Accountant') or not exists(select 1 from public.tenants where id=u.tenant_id and status in('active','trial')) then raise exception 'Gym access blocked' using errcode='42501';end if;
 if exists(select 1 from public.gym_staff where tenant_user_id=u.id and (status<>'active' or not login_enabled)) then raise exception 'Staff account disabled' using errcode='42501';end if;
 return u;
end $$;
create function public.gym_staff_access(action text,employee_id uuid default null) returns public.tenant_users language plpgsql stable security definer set search_path='' as $$
declare u public.tenant_users;e public.gym_staff;own boolean;manager boolean;
begin
 u:=public.gym_staff_actor();manager:=u.role in('Super Admin','Gym Owner','Branch Admin','Gym Manager','Branch Manager');
 if employee_id is not null then
  select * into e from public.gym_staff where id=employee_id and tenant_id=u.tenant_id;
  if e.id is null then raise exception 'Employee not found' using errcode='42501';end if;
  own:=coalesce(e.tenant_user_id=u.id,false);
  if u.role not in('Super Admin','Gym Owner') and not exists(select 1 from public.gym_branch_access a where a.tenant_user_id=u.id and a.branch_id=e.branch_id) then raise exception 'Branch access denied' using errcode='42501';end if;
 else own:=false;end if;
 if action='context' then return u;end if;
 if action='login' and u.role in('Super Admin','Gym Owner') then return u;end if;
 if action in('read','export') and (manager or u.role in('Receptionist','Accountant') or own) then return u;end if;
 if action='manage' and manager then return u;end if;
 if action='salary' and (u.role in('Super Admin','Gym Owner','Accountant') or own) then return u;end if;
 if action='payroll' and u.role in('Super Admin','Gym Owner','Accountant') then return u;end if;
 if action in('training','attendance','leave') and (manager or own or action in('training','attendance') and u.role='Receptionist') then return u;end if;
 if action='approve' and manager and not own then return u;end if;
 raise exception 'Role permission denied' using errcode='42501';
end $$;

create function public.gym_staff_write(operation text,payload jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare u public.tenant_users;e public.gym_staff;old_e public.gym_staff;r public.gym_staff_records;old_r public.gym_staff_records;obj uuid;emp uuid;br uuid;mem uuid;rid uuid;k text;st text;dt timestamptz;ed timestamptz;body jsonb;res jsonb;sal numeric;days int;used int;bal int;
begin
 u:=public.gym_staff_actor();obj:=nullif(payload->>'id','')::uuid;
 if pg_column_size(payload)>2000000 then raise exception 'Files and form must total less than 2 MB';end if;
 if operation in('staff_save','staff_archive') then
  perform public.gym_staff_access('manage',obj);
  if obj is not null then select * into old_e from public.gym_staff where id=obj and tenant_id=u.tenant_id for update;end if;
  if operation='staff_archive' then
   update public.gym_staff set status='archived',login_enabled=false,updated_at=now() where id=obj returning * into e;
   if e.tenant_user_id=u.id then raise exception 'You cannot archive your own login account';end if;
   update public.tenant_users set status='inactive',updated_at=now() where id=e.tenant_user_id;
  else
   br:=(payload->>'branch_id')::uuid;
   if not exists(select 1 from public.gym_branches where id=br and tenant_id=u.tenant_id and active) or (u.role not in('Super Admin','Gym Owner') and not exists(select 1 from public.gym_branch_access where branch_id=br and tenant_user_id=u.id)) then raise exception 'Select an authorized active branch';end if;
   if old_e.employee_type='Trainer' and payload->>'employee_type'='Staff' and exists(select 1 from public.gym_staff_records where staff_id=obj and kind in('assignment','session') and status in('active','scheduled')) then raise exception 'End trainer assignments and sessions before changing employee type';end if;
   if old_e.id is not null and br<>old_e.branch_id and exists(select 1 from public.gym_staff_records where staff_id=obj and status not in('deleted','cancelled')) then raise exception 'Branch cannot change after employee history is recorded';end if;
   if coalesce(payload->>'email','') !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$' or nullif(trim(payload->>'designation'),'') is null then raise exception 'Valid email and designation required';end if;
   body:=coalesce(payload->'details','{}');
   if nullif(body->>'dob','')::date>current_date or coalesce(nullif(body->>'experience','')::numeric,0)<0 or coalesce(nullif(body->>'pt_charges','')::numeric,0)<0 then raise exception 'Invalid birth date, experience or training charge';end if;
   if body->>'photo' is not null and body->>'photo' !~ '^data:image/(png|jpeg);base64,[A-Za-z0-9+/=]+$' then raise exception 'Invalid profile image';end if;
   if coalesce(body->>'employment_type','') not in('Full-time','Part-time','Contract') then raise exception 'Select employment type';end if;
   if nullif(body->>'available_from','') is not null and (body->>'available_from')::time >= (body->>'available_to')::time then raise exception 'Availability end must follow start';end if;
   if jsonb_typeof(coalesce(body->'available_days','[]'))<>'array' or exists(select 1 from jsonb_array_elements_text(coalesce(body->'available_days','[]')) d where d not in('0','1','2','3','4','5','6')) then raise exception 'Invalid availability days';end if;
   sal:=coalesce((payload->>'salary')::numeric,old_e.salary,0);
   if u.role not in('Super Admin','Gym Owner','Accountant') then sal:=coalesce(old_e.salary,0);end if;
   if coalesce((body->>'annual_leave_days')::int,0)<0 then raise exception 'Leave balance cannot be negative';end if;
   insert into public.gym_staff(id,tenant_id,branch_id,first_name,last_name,employee_type,designation,phone,email,joining_date,status,details,salary)
   values(coalesce(obj,gen_random_uuid()),u.tenant_id,br,trim(payload->>'first_name'),coalesce(payload->>'last_name',''),payload->>'employee_type',trim(payload->>'designation'),trim(payload->>'phone'),lower(trim(payload->>'email')),(payload->>'joining_date')::date,payload->>'status',body,sal)
   on conflict(id) do update set branch_id=excluded.branch_id,first_name=excluded.first_name,last_name=excluded.last_name,employee_type=excluded.employee_type,designation=excluded.designation,phone=excluded.phone,email=excluded.email,joining_date=excluded.joining_date,status=excluded.status,details=excluded.details,salary=excluded.salary,updated_at=now() returning * into e;
   if e.tenant_user_id=u.id and e.status<>'active' then raise exception 'You cannot deactivate your own login account';end if;
   if e.tenant_user_id is not null and e.branch_id is distinct from old_e.branch_id then delete from public.gym_branch_access where tenant_user_id=e.tenant_user_id;insert into public.gym_branch_access values(e.tenant_user_id,e.branch_id);end if;
   if e.status<>'active' then update public.tenant_users set status='inactive',updated_at=now() where id=e.tenant_user_id;end if;
  end if;
  res:=to_jsonb(e);if u.role not in('Super Admin','Gym Owner','Accountant') then res:=res-'salary';end if;
 elsif operation='access_save' then
  u:=public.gym_staff_access('login',obj);select * into e from public.gym_staff where id=obj for update;
  if e.tenant_user_id=u.id then raise exception 'You cannot change your own access here';end if;
  if coalesce(payload->>'role','') not in('Branch Admin','Gym Manager','Receptionist','Trainer','Accountant') then raise exception 'Select a staff role';end if;
  if coalesce(payload->>'email','') !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$' then raise exception 'Valid login email required';end if;
  if e.tenant_user_id is not null and lower(payload->>'email')<>e.login_email then raise exception 'Login email cannot change after invitation';end if;
  if (payload->>'enabled')::boolean and e.status<>'active' then raise exception 'Activate employment before enabling login';end if;
  update public.gym_staff set login_email=lower(trim(payload->>'email')),login_role=payload->>'role',login_enabled=(payload->>'enabled')::boolean,updated_at=now() where id=obj returning * into e;
  update public.tenant_users set role=e.login_role,status=case when not e.login_enabled then 'inactive' when activated_at is null then 'invited' else 'active' end,updated_at=now() where id=e.tenant_user_id;
  res:=to_jsonb(e)-'salary';
 elsif operation in('record_save','record_delete','leave_decide','checkout','payroll_pay') then
  if obj is not null then select * into old_r from public.gym_staff_records where id=obj and tenant_id=u.tenant_id for update;if not found then raise exception 'Record not found';end if;emp:=old_r.staff_id;k:=old_r.kind;
  else emp:=(payload->>'staff_id')::uuid;k:=payload->>'kind';end if;
  u:=public.gym_staff_access(case when k='payroll' then 'payroll' when k='leave' then 'leave' when k='attendance' then 'attendance' when k='document' then 'manage' else 'training' end,emp);
  select * into e from public.gym_staff where id=emp for update;
  if e.status='archived' then raise exception 'Archived employees are read-only';end if;
  if old_r.status='deleted' then raise exception 'Record already deleted';end if;
  if operation='leave_decide' then
   perform public.gym_staff_access('approve',emp);
   if k<>'leave' or old_r.status<>'pending' or payload->>'status' not in('approved','rejected') then raise exception 'Only pending leave can be approved or rejected';end if;
   if payload->>'status'='approved' then
    if exists(select 1 from public.gym_staff_records x where x.staff_id=emp and x.kind='session' and x.status='scheduled' and x.starts_at<old_r.ends_at and x.ends_at>old_r.starts_at) then raise exception 'Reschedule training sessions before approving leave';end if;
    bal:=nullif(e.details->>'annual_leave_days','')::int;
    if bal is not null and old_r.data->>'leave_type'<>'Unpaid' then
     select coalesce(sum((data->>'days')::int),0) into used from public.gym_staff_records where staff_id=emp and kind='leave' and status='approved' and data->>'leave_type'<>'Unpaid' and extract(year from starts_at)=extract(year from old_r.starts_at);
     if used+(old_r.data->>'days')::int>bal then raise exception 'Insufficient configured leave balance';end if;
    end if;
   end if;
   update public.gym_staff_records set status=payload->>'status',data=data||jsonb_build_object('approved_by',u.name,'decision_reason',coalesce(payload->>'reason',''),'decided_at',now()),updated_at=now() where id=obj returning * into r;
  elsif operation='checkout' then
   if k<>'attendance' or old_r.ends_at is not null then raise exception 'No open check-in';end if;
   update public.gym_staff_records set ends_at=now(),updated_at=now() where id=obj returning * into r;
  elsif operation='payroll_pay' then
   if k<>'payroll' or old_r.status<>'unpaid' then raise exception 'Payroll is already paid or unavailable';end if;
   update public.gym_staff_records set status='paid',data=data||jsonb_build_object('paid_on',current_date,'payment_reference',coalesce(payload->>'reference',''),'paid_by',u.name),updated_at=now() where id=obj returning * into r;
  elsif operation='record_delete' then
   if k='attendance' and u.role not in('Super Admin','Gym Owner','Branch Admin','Gym Manager','Branch Manager','Receptionist') then raise exception 'Only managers can delete attendance';end if;
   if k='payroll' and old_r.status='paid' then raise exception 'Paid payroll history cannot be deleted';end if;
   if k='leave' and old_r.status='approved' then perform public.gym_staff_access('approve',emp);end if;
   update public.gym_staff_records set status='deleted',updated_at=now() where id=obj returning * into r;
  else
   if k not in('assignment','workout','session','attendance','leave','payroll','document') then raise exception 'Invalid record type';end if;
   if old_r.status in('paid','approved','rejected') then raise exception 'Finalized records cannot be edited';end if;
   rid:=(payload->>'request_id')::uuid;if rid is null then raise exception 'Request ID required';end if;
   select * into r from public.gym_staff_records where tenant_id=u.tenant_id and request_id=rid;
   if found and (obj is null or r.id<>obj) then if r.staff_id<>emp or r.kind<>k then raise exception 'Request ID already used';end if;return to_jsonb(r);end if;
   dt:=nullif(payload->>'starts_at','')::timestamptz;ed:=nullif(payload->>'ends_at','')::timestamptz;body:=coalesce(payload->'data','{}');mem:=nullif(payload->>'member_id','')::uuid;st:=coalesce(payload->>'status','active');
   if mem is not null then perform 1 from public.gym_members where id=mem and tenant_id=u.tenant_id for update;end if;
   if mem is not null and not exists(select 1 from public.gym_members where id=mem and tenant_id=e.tenant_id and branch_id=e.branch_id and status='active') then raise exception 'Select an active member in the employee branch';end if;
   if k in('assignment','workout','session') and (e.employee_type<>'Trainer' or e.status<>'active') then raise exception 'Select an active trainer';end if;
   if k in('assignment','workout') and mem is null then raise exception 'Select member';end if;
   if k in('workout','session') and mem is not null and not exists(select 1 from public.gym_staff_records where staff_id=emp and member_id=mem and kind='assignment' and status='active') then raise exception 'Assign the member to this trainer first';end if;
   if k='assignment' then
    if u.role='Trainer' then raise exception 'A manager must assign members';end if;
    if st not in('active','inactive') then raise exception 'Invalid assignment status';end if;
   elsif k='workout' then
    if nullif(trim(body->>'title'),'') is null or nullif(trim(body->>'instructions'),'') is null then raise exception 'Workout title and instructions required';end if;
    if st not in('active','inactive') then raise exception 'Invalid workout status';end if;
   elsif k='session' then
    if dt is null or ed is null or ed<=dt or ed-dt>interval '12 hours' then raise exception 'Valid session start and end required (maximum 12 hours)';end if;
    if st not in('scheduled','completed','cancelled','no_show') then raise exception 'Invalid session status';end if;
    if st in('completed','no_show') and dt>now() then raise exception 'Future sessions cannot be completed or marked no-show';end if;
    if st='scheduled' then
     if not (coalesce(e.details->'available_days','[]') ? extract(dow from dt at time zone coalesce(e.details->>'timezone','UTC'))::int::text) or nullif(e.details->>'available_from','') is null or nullif(e.details->>'available_to','') is null then raise exception 'Configure trainer availability for this day first';end if;
     if (dt at time zone coalesce(e.details->>'timezone','UTC'))::date<>(ed at time zone coalesce(e.details->>'timezone','UTC'))::date or (dt at time zone coalesce(e.details->>'timezone','UTC'))::time<(e.details->>'available_from')::time or (ed at time zone coalesce(e.details->>'timezone','UTC'))::time>(e.details->>'available_to')::time then raise exception 'Session falls outside trainer availability';end if;
     if exists(select 1 from public.gym_staff_records x where x.tenant_id=u.tenant_id and x.id is distinct from obj and x.kind='session' and x.status='scheduled' and (x.staff_id=emp or mem is not null and x.member_id=mem) and x.starts_at<ed and x.ends_at>dt) then raise exception 'Trainer or member already booked';end if;
     if exists(select 1 from public.gym_staff_records where staff_id=emp and kind='leave' and status='approved' and starts_at<ed and ends_at>dt) then raise exception 'Trainer is on approved leave';end if;
    end if;
   elsif k='attendance' then
    if (payload->>'checkin_now')::boolean then dt:=now();ed:=null;end if;
    if dt is null or dt>now() or ed>now() or ed is not null and ed<=dt then raise exception 'Attendance dates must be valid and not in the future';end if;
    if u.role not in('Super Admin','Gym Owner','Branch Admin','Gym Manager','Branch Manager','Receptionist') and (obj is not null or not coalesce((payload->>'checkin_now')::boolean,false)) then raise exception 'Only managers can enter or edit manual attendance';end if;
    if exists(select 1 from public.gym_staff_records x where x.staff_id=emp and x.kind='attendance' and x.status<>'deleted' and x.id is distinct from obj and x.starts_at<coalesce(ed,'infinity') and coalesce(x.ends_at,'infinity')>dt) then raise exception 'Attendance overlaps an existing entry';end if;
    st:='recorded';body:=body||jsonb_build_object('late_minutes',case when nullif(e.details->>'shift_start','') is null then 0 else greatest(0,floor(extract(epoch from ((dt at time zone coalesce(e.details->>'timezone','UTC'))::time-(e.details->>'shift_start')::time))/60)::int) end);
   elsif k='leave' then
    if dt is null or ed is null or ed<=dt or ed-dt>interval '366 days' or extract(year from dt)<>extract(year from ed-interval '1 second') then raise exception 'Leave must be within one calendar year';end if;
    if coalesce(body->>'leave_type','') not in('Casual','Sick','Paid','Unpaid') or nullif(trim(body->>'reason'),'') is null then raise exception 'Leave type and reason required';end if;
    if exists(select 1 from public.gym_staff_records x where x.staff_id=emp and x.kind='leave' and x.status in('pending','approved') and x.id is distinct from obj and x.starts_at<ed and x.ends_at>dt) then raise exception 'Leave dates overlap';end if;
    st:='pending';body:=body||jsonb_build_object('days',ceil(extract(epoch from ed-dt)/86400)::int);
   elsif k='payroll' then
    if coalesce(body->>'month','') !~ '^\d{4}-(0[1-9]|1[0-2])$' then raise exception 'Select payroll month';end if;
    sal:=coalesce(nullif(body->>'base','')::numeric,e.salary);if sal<0 or coalesce((body->>'allowances')::numeric,0)<0 or coalesce((body->>'deductions')::numeric,0)<0 or coalesce((body->>'deductions')::numeric,0)>sal+coalesce((body->>'allowances')::numeric,0) then raise exception 'Invalid salary, allowances or deductions';end if;
    st:='unpaid';dt:=(body->>'month'||'-01')::date;ed:=null;body:=body||jsonb_build_object('base',sal,'net',round(sal+coalesce((body->>'allowances')::numeric,0)-coalesce((body->>'deductions')::numeric,0),2));
   elsif k='document' then
    if nullif(body->>'title','') is null or coalesce(body->>'file','') !~ '^data:(application/pdf|image/png|image/jpeg);base64,[A-Za-z0-9+/=]+$' then raise exception 'Upload a PDF or image document';end if;st:='active';
   end if;
   insert into public.gym_staff_records(id,tenant_id,branch_id,staff_id,member_id,kind,starts_at,ends_at,status,data,request_id,created_by)
   values(coalesce(obj,gen_random_uuid()),u.tenant_id,e.branch_id,emp,mem,k,dt,ed,st,body,rid,u.id)
   on conflict(id) do update set member_id=excluded.member_id,starts_at=excluded.starts_at,ends_at=excluded.ends_at,status=excluded.status,data=excluded.data,updated_at=now() returning * into r;
  end if;res:=to_jsonb(r);
 else raise exception 'Unknown staff operation';end if;
 insert into public.gym_activities(tenant_id,branch_id,actor_id,action,description) values(u.tenant_id,e.branch_id,u.id,operation,'Staff: '||operation||' · '||e.code);
 return res;
end $$;
create function public.gym_staff_read(resource text,filters jsonb default '{}') returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u public.tenant_users;result jsonb;obj uuid;b uuid;lim int;offst int;k text;
begin
 u:=public.gym_staff_actor();obj:=nullif(filters->>'id','')::uuid;b:=nullif(filters->>'branch_id','')::uuid;
 lim:=least(100,greatest(1,coalesce((filters->>'limit')::int,20)));offst:=greatest(0,coalesce((filters->>'offset')::int,0));
 if resource='context' then
 return jsonb_build_object('user',jsonb_build_object('id',u.id,'name',u.name,'role',u.role),'branches',(select coalesce(jsonb_agg(jsonb_build_object('id',br.id,'name',br.name)),'[]') from public.gym_branches br where br.tenant_id=u.tenant_id and br.active and (u.role in('Super Admin','Gym Owner') or exists(select 1 from public.gym_branch_access a where a.branch_id=br.id and a.tenant_user_id=u.id))),'settings',(select to_jsonb(s) from public.tenant_settings s where s.tenant_id=u.tenant_id),'employee_id',(select id from public.gym_staff where tenant_user_id=u.id));
 end if;
 if resource='profile' then
 perform public.gym_staff_access('read',obj);
 select to_jsonb(e)||jsonb_build_object('branch_name',br.name) into result from public.gym_staff e join public.gym_branches br on br.id=e.branch_id where e.id=obj;
 if u.role not in('Super Admin','Gym Owner','Accountant') and (result->>'tenant_user_id')::uuid is distinct from u.id then result:=result-'salary';end if;
 if u.role in('Receptionist','Accountant') and (result->>'tenant_user_id')::uuid is distinct from u.id then result:=result||jsonb_build_object('details',jsonb_build_object('specialization',result#>>'{details,specialization}','available_days',result#>'{details,available_days}','available_from',result#>>'{details,available_from}','available_to',result#>>'{details,available_to}'));end if;
 return result;
 end if;
 if resource='members' then
 perform public.gym_staff_access('training',obj);
 return jsonb_build_object('rows',(select coalesce(jsonb_agg(x),'[]') from(select m.id,m.code,m.first_name,m.last_name from public.gym_members m join public.gym_staff e on e.id=obj and e.tenant_id=m.tenant_id and e.branch_id=m.branch_id where m.status='active' and (u.role<>'Trainer' or exists(select 1 from public.gym_staff_records a where a.staff_id=obj and a.member_id=m.id and a.kind='assignment' and a.status='active')) and concat_ws(' ',m.first_name,m.last_name,m.code) ilike '%'||coalesce(filters->>'search','')||'%' order by m.first_name,m.id limit lim offset offst)x));
 end if;
 if resource='records' then
 k:=filters->>'kind';
 if obj is not null then perform public.gym_staff_access(case when k='payroll' then 'salary' else 'read' end,obj);end if;
 with visible as (
 select r.*,e.code,e.first_name||' '||e.last_name employee_name,m.first_name||' '||m.last_name member_name
 from public.gym_staff_records r join public.gym_staff e on e.id=r.staff_id left join public.gym_members m on m.id=r.member_id
 where r.tenant_id=u.tenant_id and r.status<>'deleted' and r.kind=k and (obj is null or r.staff_id=obj) and (b is null or r.branch_id=b)
 and (u.role in('Super Admin','Gym Owner') or exists(select 1 from public.gym_branch_access a where a.tenant_user_id=u.id and a.branch_id=r.branch_id))
 and (u.role<>'Trainer' or e.tenant_user_id=u.id)
 and (k<>'payroll' or u.role in('Super Admin','Gym Owner','Accountant') or e.tenant_user_id=u.id)
 and (k not in('document','leave') or u.role in('Super Admin','Gym Owner','Branch Admin','Gym Manager','Branch Manager') or e.tenant_user_id=u.id)
 and (nullif(filters->>'status','') is null or r.status=filters->>'status')
 and (nullif(filters->>'from','') is null or r.starts_at >= (filters->>'from')::date)
 and (nullif(filters->>'to','') is null or r.starts_at < (filters->>'to')::date+1)
 and concat_ws(' ',e.code,e.first_name,e.last_name,m.first_name,m.last_name) ilike '%'||coalesce(filters->>'search','')||'%'
 ) select jsonb_build_object('total',(select count(*) from visible),'rows',(select coalesce(jsonb_agg(x),'[]') from(select * from visible order by starts_at desc nulls last,created_at desc,id limit lim offset offst)x)) into result;
 return result;
 end if;
 if resource not in('staff','dashboard') then raise exception 'Unknown staff resource';end if;
 with visible as (
 select e.id,e.code,e.first_name,e.last_name,e.employee_type,e.designation,e.phone,e.email,e.joining_date,e.status,e.branch_id,br.name branch_name,e.created_at,e.tenant_user_id,
 jsonb_build_object('photo',e.details->'photo','specialization',e.details->'specialization','available_days',e.details->'available_days','available_from',e.details->'available_from','available_to',e.details->'available_to') details
 from public.gym_staff e join public.gym_branches br on br.id=e.branch_id
 where e.tenant_id=u.tenant_id and (b is null or e.branch_id=b)
 and (u.role in('Super Admin','Gym Owner') or exists(select 1 from public.gym_branch_access a where a.tenant_user_id=u.id and a.branch_id=e.branch_id))
 and (u.role<>'Trainer' or e.tenant_user_id=u.id)
 and concat_ws(' ',e.code,e.first_name,e.last_name,e.email,e.phone) ilike '%'||coalesce(filters->>'search','')||'%'
 and (nullif(filters->>'status','') is null or e.status=filters->>'status')
 and (nullif(filters->>'employee_type','') is null or e.employee_type=filters->>'employee_type')
 and (nullif(filters->>'designation','') is null or e.designation ilike '%'||(filters->>'designation')||'%')
 and (nullif(filters->>'specialization','') is null or e.details->>'specialization' ilike '%'||(filters->>'specialization')||'%')
 and (nullif(filters->>'from','') is null or e.joining_date >= (filters->>'from')::date)
 and (nullif(filters->>'to','') is null or e.joining_date <= (filters->>'to')::date)
 ), paged as(select * from visible order by case when filters->>'sort'='name' then first_name end,created_at desc,id limit lim offset offst)
 select case when resource='staff' then jsonb_build_object('total',(select count(*) from visible),'rows',(select coalesce(jsonb_agg(paged),'[]') from paged)) else
 jsonb_build_object('total_staff',(select count(*) from visible where status<>'archived'),'active_staff',(select count(*) from visible where status='active'),'total_trainers',(select count(*) from visible where employee_type='Trainer' and status<>'archived'),'active_trainers',(select count(*) from visible where employee_type='Trainer' and status='active'),
 'on_leave',(select count(distinct r.staff_id) from public.gym_staff_records r join visible v on v.id=r.staff_id where r.kind='leave' and r.status='approved' and now()>=r.starts_at and now()<r.ends_at),
 'attendance',(select count(distinct r.staff_id) from public.gym_staff_records r join visible v on v.id=r.staff_id where r.kind='attendance' and r.status<>'deleted' and r.starts_at::date=current_date),
 'recent',(select coalesce(jsonb_agg(x),'[]') from(select * from visible order by created_at desc limit 6)x),
 'distribution',(select coalesce(jsonb_agg(x),'[]') from(select designation,count(*) value from visible where status<>'archived' group by designation)x),
 'trainers',(select coalesce(jsonb_agg(x),'[]') from(select * from visible where employee_type='Trainer' and status='active' order by first_name limit 20)x)) end into result;
 return result;
end $$;
revoke all on function public.gym_staff_actor(),public.gym_staff_access(text,uuid),public.gym_staff_write(text,jsonb),public.gym_staff_read(text,jsonb) from public,anon,authenticated;
grant execute on function public.gym_staff_write(text,jsonb),public.gym_staff_read(text,jsonb) to authenticated;

create function public.gym_staff_link(employee_id uuid,account_id uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare u public.tenant_users;e public.gym_staff;t uuid;
begin
 u:=public.gym_staff_access('login',employee_id);select * into e from public.gym_staff where id=employee_id for update;
 if e.status<>'active' or not e.login_enabled then raise exception 'Employee login is disabled';end if;
 if e.tenant_user_id is not null then
 if exists(select 1 from public.tenant_users where id=e.tenant_user_id and auth_user_id=account_id) then return to_jsonb(e);end if;
 raise exception 'Employee already has a login';end if;
 if not exists(select 1 from auth.users where id=account_id and lower(email)=e.login_email and raw_app_meta_data->>'gym_staff_id'=employee_id::text) or exists(select 1 from public.tenant_users where auth_user_id=account_id) then raise exception 'Invalid employee account';end if;
 insert into public.tenant_users(id,tenant_id,auth_user_id,name,email,mobile_number,role,status,activated_at) values(gen_random_uuid(),e.tenant_id,account_id,e.first_name||' '||e.last_name,e.login_email,e.phone,e.login_role,'active',now()) returning id into t;
 insert into public.gym_branch_access(tenant_user_id,branch_id) values(t,e.branch_id);
 update public.gym_staff set tenant_user_id=t,updated_at=now() where id=employee_id returning * into e;
 insert into public.gym_activities(tenant_id,branch_id,actor_id,action,description) values(e.tenant_id,e.branch_id,u.id,'staff_login_created','Login enabled for '||e.code);
 return to_jsonb(e)-'salary';
end $$;
revoke all on function public.gym_staff_link(uuid,uuid) from public,anon;
grant execute on function public.gym_staff_link(uuid,uuid) to authenticated;
create or replace function public.gym_actor() returns public.tenant_users language plpgsql stable security definer set search_path='' as $$
declare u public.tenant_users;
begin
 u:=public.gym_staff_actor();
 if u.role='Trainer' then raise exception 'Use your trainer workspace' using errcode='42501';end if;
 if u.role in('Branch Admin','Gym Manager') then u.role:='Branch Manager';end if;
 return u;
end $$;
commit;
