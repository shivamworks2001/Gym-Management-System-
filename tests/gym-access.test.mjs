import { test } from 'node:test';
import assert from 'node:assert/strict';
import { gymApi, landingPage, gymPage } from '../worker/gym-access.js';
import { JSDOM } from 'jsdom';

const env={SUPABASE_SECRET_KEY:'test-secret'};
function stub({memberStatus='active',gymStatus='active',members=true}={}) {
  const calls=[];
  const sb=async(e,path,token)=>{
    calls.push({e,path,token});
    if(path.startsWith('/auth/v1/token')) return {access_token:'verified-session'};
    if(path==='/auth/v1/user') {assert.equal(token,'verified-session');return {id:'verified-user'};}
    if(path.startsWith('/rest/v1/tenant_users')) return members?[{tenant_id:'own-gym',name:'Gym Owner',email:'owner@example.com',status:memberStatus}]:[];
    if(path.startsWith('/rest/v1/tenants')) return [{name:'Own Gym',tenant_code:'GYM-OWN',status:gymStatus}];
    throw Error('Unexpected request '+path);
  };return {sb,calls};
}
const login=()=>new Request('https://portal.test/api/gym/login',{method:'POST',headers:{origin:'https://portal.test','Content-Type':'application/json'},body:JSON.stringify({email:'owner@example.com',password:'test-password'})});
test('activated Super Admin signs in with a separate secure cookie and scoped data',async()=>{
  const {sb,calls}=stub();const response=await gymApi(login(),env,sb);
  assert.equal(response.status,200);assert.match(response.headers.get('set-cookie'),/^gym_session=.*HttpOnly; Secure; SameSite=Strict/);
  assert.equal((await response.json()).gym.name,'Own Gym');
  assert.ok(calls.find(c=>c.path.includes('auth_user_id=eq.verified-user')));
  assert.ok(calls.find(c=>c.path.includes('tenants?id=eq.own-gym')));
});
for(const config of [{memberStatus:'invited'},{memberStatus:'inactive'},{gymStatus:'suspended'},{gymStatus:'inactive'},{gymStatus:'pending_activation'},{members:false}]) test('blocks access '+JSON.stringify(config),async()=>{
  const response=await gymApi(login(),env,stub(config).sb);assert.equal(response.status,403);assert.equal(response.headers.get('set-cookie'),null);
});
test('existing gym sessions recheck status on every account read',async()=>{
  const request=new Request('https://portal.test/api/gym/account',{headers:{cookie:'gym_session=verified-session'}});
  assert.equal((await gymApi(request,env,stub({gymStatus:'suspended'}).sb)).status,403);
});
test('platform cookie cannot authenticate a gym account',async()=>{
  const response=await gymApi(new Request('https://portal.test/api/gym/account',{headers:{cookie:'forge_session=verified-session'}}),env,stub().sb);
  assert.equal(response.status,401);
});
test('rejects cross-origin login before contacting Supabase',async()=>{
  const request=new Request('https://portal.test/api/gym/login',{method:'POST',headers:{origin:'https://other.test'}});
  assert.equal((await gymApi(request,env,()=>{throw Error('Must not call');})).status,403);
});
test('landing links point to distinct login routes and gym login displays server errors',async()=>{
  const landing=new JSDOM(landingPage);
  assert.ok(landing.window.document.querySelector('a[href="/admin"]'));
  assert.ok(landing.window.document.querySelector('a[href="/gym/login"]'));
  landing.window.close();
  const dom=new JSDOM(gymPage,{url:'https://portal.test/gym/login',runScripts:'dangerously',beforeParse(w){w.AbortSignal=AbortSignal;w.fetch=async()=>({ok:false,json:async()=>({error:'Gym access is unavailable.'})});}});
  const d=dom.window.document;d.querySelector('#email').value='owner@example.com';d.querySelector('#password').value='test-password';d.querySelector('#toggle-password').click();assert.equal(d.querySelector('#password').type,'text');d.querySelector('#toggle-password').click();assert.equal(d.querySelector('#password').type,'password');d.querySelector('button[type=submit]').click();
  await new Promise(resolve=>setImmediate(resolve));assert.match(d.querySelector('#message').textContent,/Gym access is unavailable/);assert.equal(d.querySelector('button').disabled,false);dom.window.close();
});
