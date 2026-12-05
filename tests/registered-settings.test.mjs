import {test} from 'node:test';
import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import {PGlite} from '@electric-sql/pglite';
test('registered gym details remain immutable through settings',async()=>{
const db=new PGlite();try{
await db.exec(`create role anon;create role authenticated;create schema auth;create function auth.uid() returns uuid language sql stable as $$select nullif(current_setting('app.uid',true),'')::uuid$$;
create table auth.users(id uuid primary key,email text,raw_app_meta_data jsonb);create table tenants(id uuid primary key,status text);create table tenant_users(id uuid primary key,tenant_id uuid,auth_user_id uuid,name text,role text,status text,updated_at timestamptz,activated_at timestamptz,email text,mobile_number text);create table tenant_settings(tenant_id uuid,currency text,timezone text);
insert into tenants values('11111111-1111-4111-8111-111111111111','active');insert into tenant_users(id,tenant_id,auth_user_id,name,role,status) values('33333333-3333-4333-8333-333333333333','11111111-1111-4111-8111-111111111111','44444444-4444-4444-8444-444444444444','Owner','Super Admin','active');set app.uid='44444444-4444-4444-8444-444444444444';`);
for(const name of ['202611300005_gym_core.sql','202612020008_staff_management.sql','202612040010_equipment_assets.sql','202612030009_visitor_inquiries.sql','202612050011_reports_settings.sql'])await db.exec(await readFile(new URL('../supabase/migrations/'+name,import.meta.url),'utf8'));
const call=async(fn,a,b={})=>(await db.query(`select ${fn}($1,$2::jsonb) result`,[a,JSON.stringify(b)])).rows[0].result;
const c=await call('gym_staff_read','context');const branch=c.branches[0].id;



await db.exec(`alter table tenants add column name text default 'Registered Gym';alter table tenants add column email text default 'gym@example.com';`);
await db.exec(await readFile(new URL('../supabase/migrations/202612050012_lock_registered_gym_details.sql',import.meta.url),'utf8'));
let data=await call('gym_insights_read','configuration');assert.equal(data.configuration.profile.name,'Registered Gym');
const conf=data.configuration;
await assert.rejects(call('gym_insights_write','configuration_save',{version:0,configuration:{...conf,profile:{...conf.profile,name:'Tampered'}}}),/read-only/);
await assert.rejects(call('gym_insights_write','configuration_save',{version:0,configuration:{...conf,tax:{gst:'Tampered'}}}),/read-only/);
await call('gym_insights_write','configuration_save',{version:0,configuration:{...conf,tax:{gst:'',percent:18}}});
assert.equal((await call('gym_insights_read','configuration')).configuration.tax.percent,18);
await db.exec(`update tenants set name='Platform updated name' where id='11111111-1111-4111-8111-111111111111';`);
assert.equal((await call('gym_insights_read','preferences')).profile.name,'Platform updated name');
}finally{await db.close();}});
