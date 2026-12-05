import {test} from 'node:test';
import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import {PGlite} from '@electric-sql/pglite';
test('reports, configuration concurrency and tenant isolation',async()=>{
const db=new PGlite();try{
await db.exec(`create role anon;create role authenticated;create schema auth;create function auth.uid() returns uuid language sql stable as $$select nullif(current_setting('app.uid',true),'')::uuid$$;
create table auth.users(id uuid primary key,email text,raw_app_meta_data jsonb);create table tenants(id uuid primary key,status text);create table tenant_users(id uuid primary key,tenant_id uuid,auth_user_id uuid,name text,role text,status text,updated_at timestamptz,activated_at timestamptz,email text,mobile_number text);create table tenant_settings(tenant_id uuid,currency text,timezone text);
insert into tenants values('11111111-1111-4111-8111-111111111111','active');insert into tenant_users(id,tenant_id,auth_user_id,name,role,status) values('33333333-3333-4333-8333-333333333333','11111111-1111-4111-8111-111111111111','44444444-4444-4444-8444-444444444444','Owner','Super Admin','active');set app.uid='44444444-4444-4444-8444-444444444444';`);
for(const name of ['202611300005_gym_core.sql','202612020008_staff_management.sql','202612040010_equipment_assets.sql','202612030009_visitor_inquiries.sql','202612050011_reports_settings.sql'])await db.exec(await readFile(new URL('../supabase/migrations/'+name,import.meta.url),'utf8'));
const call=async(fn,a,b={})=>(await db.query(`select ${fn}($1,$2::jsonb) result`,[a,JSON.stringify(b)])).rows[0].result;
const c=await call('gym_staff_read','context');const branch=c.branches[0].id;


const reportNames=['member_growth','membership_sales','membership_expiry','attendance','revenue','expenses','trainer_performance','lead_conversion','branch_performance'];
for(const resource of reportNames){const r=await call('gym_insights_read',resource);assert.equal(r.total,resource==='branch_performance'?1:0);}
assert.equal((await call('gym_insights_read','class_bookings')).available,false);
await assert.rejects(call('gym_insights_read','revenue',{from:'2026-12-31',to:'2026-01-01'}),/date range/);
let settings=await call('gym_insights_read','configuration');assert.equal(settings.version,0);
const config={profile:{name:'Test Gym'},tax:{percent:18,gst:''},notifications:{enabled:true,expiry_days:14},membership_rules:{freeze_days:10},custom_fields:[{key:'occupation',label:'Occupation',type:'text',active:true}]};
assert.equal((await call('gym_insights_write','configuration_save',{version:0,configuration:config})).version,1);
await assert.rejects(call('gym_insights_write','configuration_save',{version:0,configuration:config}),/another session/);
await assert.rejects(call('gym_insights_write','configuration_save',{version:1,configuration:{...config,tax:{percent:101}}}),/Tax percentage/);
assert.equal((await call('gym_insights_read','preferences')).profile.name,'Test Gym');
await db.exec(`insert into gym_members(tenant_id,branch_id,first_name,mobile,joining_date) values('11111111-1111-4111-8111-111111111111','${branch}','Report Member','123456789',current_date);`);
assert.equal((await call('gym_insights_read','member_growth')).total,1);
const growth=await call('gym_insights_read','member_growth');assert.equal(growth.series[0].value,1);
await db.exec(`insert into tenant_users(id,tenant_id,auth_user_id,name,role,status) values('66666666-6666-4666-8666-666666666666','11111111-1111-4111-8111-111111111111','55555555-5555-4555-8555-555555555555','Staff','Receptionist','active');`);
await call('gym_insights_write','access_save',{id:'66666666-6666-4666-8666-666666666666',role:'Branch Manager',status:'active',branches:[branch]});
await assert.rejects(call('gym_insights_write','access_save',{id:'33333333-3333-4333-8333-333333333333',role:'Accountant',status:'inactive',branches:[]}),/Owner/);
await db.exec(`set app.uid='55555555-5555-4555-8555-555555555555';`);
assert.equal((await call('gym_insights_read','member_growth')).total,1);
await assert.rejects(call('gym_insights_read','configuration'),/Only gym owners/);
await db.exec(`delete from gym_branch_access where tenant_user_id='66666666-6666-4666-8666-666666666666';`);
assert.equal((await call('gym_insights_read','member_growth')).total,0);
await db.exec(`set app.uid='44444444-4444-4444-8444-444444444444';`);

await db.exec(`insert into tenants values('99999999-9999-4999-8999-999999999999','active');insert into tenant_users(id,tenant_id,auth_user_id,name,role,status) values('88888888-8888-4888-8888-888888888888','99999999-9999-4999-8999-999999999999','77777777-7777-4777-8777-777777777777','Other','Super Admin','active');set app.uid='77777777-7777-4777-8777-777777777777';`);
assert.equal((await call('gym_insights_read','member_growth')).total,0);
await assert.rejects(call('gym_insights_read','revenue',{branch_id:branch}),/Branch access denied/);
assert.equal((await call('gym_insights_read','configuration')).version,0);
await db.exec(`set app.uid='44444444-4444-4444-8444-444444444444';update tenant_users set role='Receptionist' where id='33333333-3333-4333-8333-333333333333';`);
await assert.rejects(call('gym_insights_read','revenue'),/permission denied/);
await assert.rejects(call('gym_insights_write','configuration_save',{version:1,configuration:config}),/Only gym owners/);
}finally{await db.close();}});
