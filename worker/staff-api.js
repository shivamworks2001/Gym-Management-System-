export async function staffApi(request,env,sb){
 const url=new URL(request.url),write=request.method==='POST';
 if(!['GET','POST'].includes(request.method))return Response.json({error:'Method not allowed'},{status:405});
 if(write&&request.headers.get('origin')!==url.origin)return Response.json({error:'Invalid request origin'},{status:403});
 const token=(request.headers.get('cookie')||'').match(/(?:^|;\s*)gym_session=([^;]+)/)?.[1];
 if(!token)return Response.json({error:'Please sign in.'},{status:401});
 try{
 let args;
 if(write){const raw=await request.text();if(raw.length>2000000)return Response.json({error:'Files and form must total less than 2 MB.'},{status:413});args=JSON.parse(raw);if(typeof args.operation!=='string'||!args.payload||typeof args.payload!=='object')throw Error('Invalid request');}
 else args={resource:url.searchParams.get('resource')||'context',filters:Object.fromEntries([...url.searchParams].filter(([k])=>k!=='resource'))};
 if(write&&args.operation==='login_create'){
 const p=args.payload;
 if(typeof p.password!=='string'||p.password.length<12||p.password.length>128||p.password!==p.confirm_password)throw Error('Enter matching passwords between 12 and 128 characters.');
 if(!env.SUPABASE_SECRET_KEY)throw Error('Server account provisioning is not configured.');
 const employee=await sb(env,'/rest/v1/rpc/gym_staff_write',token,{method:'POST',body:JSON.stringify({operation:'access_save',payload:{id:p.id,email:p.email,role:p.role,enabled:true}})});
 if(employee.tenant_user_id)throw Error('This employee already has a login.');
 const privileged={...env,SUPABASE_PUBLISHABLE_KEY:env.SUPABASE_SECRET_KEY};
 const account=await sb(privileged,'/auth/v1/admin/users',null,{method:'POST',body:JSON.stringify({email:employee.login_email,password:p.password,email_confirm:true,app_metadata:{gym_staff_id:employee.id}})});
 const id=account.id||account.user?.id;if(!id)throw Error('Account returned no ID. Contact support before retrying.');
 let linked;
 try{linked=await sb(env,'/rest/v1/rpc/gym_staff_link',token,{method:'POST',body:JSON.stringify({employee_id:employee.id,account_id:id})});}
 catch(error){
 // Reconcile before removing an account: a timed-out link may have committed.
 let state;try{state=await sb(env,'/rest/v1/rpc/gym_staff_read',token,{method:'POST',body:JSON.stringify({resource:'profile',filters:{id:employee.id}})});}catch{throw Error('Account linking needs administrator review. Do not retry yet.');}
 if(state.tenant_user_id)linked=state;
 else{try{await sb(privileged,'/auth/v1/admin/users/'+id,null,{method:'DELETE'});}catch{throw Error('Account cleanup needs administrator review.');}throw error;}
 }
 return Response.json({id:linked.id,message:'Login created. Use /gym/login with the assigned email and password.'},{headers:{'cache-control':'no-store'}});
 }
 const data=await sb(env,'/rest/v1/rpc/gym_staff_'+(write?'write':'read'),token,{method:'POST',body:JSON.stringify(args)});
 return Response.json(data,{headers:{'cache-control':'no-store'}});
 }catch(e){return Response.json({error:e.message},{status:e.status===401?401:e.status===403?403:400,headers:{'cache-control':'no-store'}});}
}
