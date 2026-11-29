import {test} from 'node:test';
import assert from 'node:assert/strict';
import portal from '../worker/index.js';
for(const key of ['eyJ.legacy.service-role','sb_secret_test']) test('privileged requests authenticate with '+(key.startsWith('eyJ')?'legacy JWT':'modern secret'),async()=>{
 const original=globalThis.fetch;
 globalThis.fetch=async(url,options)=>{
  if(url.endsWith('/auth/v1/user')){assert.equal(options.headers.Authorization,'Bearer user-token');return Response.json({id:'user-1'});}
  assert.equal(options.headers.apikey,key);
  assert.equal(options.headers.Authorization,key.startsWith('eyJ')?'Bearer '+key:undefined);
  if(url.includes('tenant_users'))return Response.json([{tenant_id:'gym-1',status:'active',name:'Owner'}]);
  return Response.json([{status:'active',name:'Gym'}]);
 };
 try{const response=await portal.fetch(new Request('https://test/api/gym/account',{headers:{cookie:'gym_session=user-token'}}),{SUPABASE_SECRET_KEY:key,SUPABASE_PUBLISHABLE_KEY:'sb_publishable_test'});assert.equal(response.status,200);}finally{globalThis.fetch=original;}
});
