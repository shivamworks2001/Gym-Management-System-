// Local-only disposable database. Never imported by the production application.
import http from 'node:http';
import {readFile} from 'node:fs/promises';
import {PGlite} from '@electric-sql/pglite';
import {corePage} from '../worker/core-page.js';
const db=new PGlite();
await db.exec(`create role anon;create role authenticated;create schema auth;create function auth.uid() returns uuid language sql stable as $$select '44444444-4444-4444-8444-444444444444'::uuid$$;
create table tenants(id uuid primary key,status text);create table tenant_users(id uuid primary key,tenant_id uuid,auth_user_id uuid,name text,role text,status text);create table tenant_settings(tenant_id uuid,currency text,timezone text);
insert into tenants values('11111111-1111-4111-8111-111111111111','active');insert into tenant_users values('33333333-3333-4333-8333-333333333333','11111111-1111-4111-8111-111111111111','44444444-4444-4444-8444-444444444444','Local test owner','Super Admin','active');`);
await db.exec(await readFile(new URL('../supabase/migrations/202611300005_gym_core.sql',import.meta.url),'utf8'));
http.createServer(async(req,res)=>{try{if(!req.url.startsWith('/api/')){res.setHeader('Content-Type','text/html');res.end(corePage);return;}const url=new URL(req.url,'http://localhost:4173');let fn,args;if(req.method==='POST'){let raw='';for await(const c of req)raw+=c;const data=JSON.parse(raw);fn='gym_core_write';args=[data.operation,JSON.stringify(data.payload)];}else{fn='gym_core_read';args=[url.searchParams.get('resource'),JSON.stringify(Object.fromEntries([...url.searchParams].filter(([k])=>k!=='resource')))];}const result=await db.query('select public.'+fn+'($1,$2::jsonb) as data',args);res.setHeader('Content-Type','application/json');res.end(JSON.stringify(result.rows[0].data));}catch(e){res.writeHead(400,{'Content-Type':'application/json'});res.end(JSON.stringify({error:e.message}));}}).listen(4173,'127.0.0.1',()=>console.log('Disposable database preview: http://localhost:4173/gym'));
