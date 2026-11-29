import {test} from 'node:test';
import assert from 'node:assert/strict';
import {registerWithPassword} from '../worker/password-onboarding.js';
import {gymApi} from '../worker/gym-access.js';
const input={super_email:'owner@example.com',super_name:'Owner',super_password:'Example-pass-123',super_password_confirm:'Example-pass-123',status:'active'};
const env={SUPABASE_SECRET_KEY:'test-secret'};
test('password onboarding creates linked active role and permits login with matching credentials',async()=>{
 let auth,member;const sb=async(e,path,token,options={})=>{
  const body=options.body?JSON.parse(options.body):null;
  if(path==='/auth/v1/admin/users'){auth=body;return {id:'new-user'};}
  if(path.endsWith('/rpc/register_gym')){assert.equal(body.payload.super_password,undefined);assert.equal(body.payload.super_password_confirm,undefined);return {code:'GYM-1'};}
  if(path.includes('tenants?tenant_code'))return [{id:'gym-1'}];
  if(path.includes('tenant_users?')&&options.method==='PATCH'){member={...body,tenant_id:'gym-1',name:'Owner',email:auth.email};return [member];}
  if(path.includes('/token?')){assert.equal(body.email,auth.email);assert.equal(body.password,auth.password);return {access_token:'new-token'};}
  if(path==='/auth/v1/user')return {id:'new-user'};
  if(path.includes('tenant_users?auth_user_id'))return [member];
  if(path.includes('tenants?id'))return [{id:'gym-1',status:'active'}];
  throw Error('Unexpected call '+path);
 };
 const result=await registerWithPassword(env,'admin-token',input,sb);assert.match(result.invitation,/account is active/);
 assert.equal(member.auth_user_id,'new-user');assert.equal(member.status,'active');
 const r=await gymApi(new Request('https://test/api/gym/login',{method:'POST',headers:{origin:'https://test'},body:JSON.stringify({email:input.super_email,password:input.super_password})}),env,sb);
 assert.equal(r.status,200);assert.match(r.headers.get('set-cookie'),/gym_session=new-token/);
});
test('mismatch fails before creating accounts',async()=>{await assert.rejects(registerWithPassword(env,'token',{...input,super_password_confirm:'different'},()=>{throw Error('must not call');}),/do not match/);});
test('registration failure cleans up only newly created auth account',async()=>{
 const calls=[];await assert.rejects(registerWithPassword(env,'token',input,async(e,p,t,o)=>{calls.push([p,o.method]);if(p==='/auth/v1/admin/users')return {id:'new-user'};if(p.endsWith('register_gym'))throw Error('Invalid gym');return null;}),/Invalid gym/);
 assert.deepEqual(calls.at(-1),['/auth/v1/admin/users/new-user','DELETE']);
});
test('duplicate auth email does not register another gym or modify existing credentials',async()=>{let count=0;await assert.rejects(registerWithPassword(env,'token',input,async()=>{count++;throw Error('Already registered');}),/Already registered/);assert.equal(count,1);});
