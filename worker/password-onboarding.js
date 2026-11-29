export async function registerWithPassword(env, token, input, sb) {
  const {super_password:password,super_password_confirm:confirmation,...payload}=input;
  if(typeof password!=='string'||password.length<12||password.length>128) throw Error('Use a Super Admin password between 12 and 128 characters.');
  if(password!==confirmation) throw Error('Super Admin passwords do not match.');
  if(!env.SUPABASE_SECRET_KEY) throw Error('Configure SUPABASE_SECRET_KEY before creating password accounts.');
  if(typeof payload.super_email!=='string'||!payload.super_email.trim()) throw Error('Enter the Super Admin email.');
  payload.super_email=payload.super_email.trim().toLowerCase();
  if(!['active','trial','pending_activation'].includes(payload.status)) throw Error('Invalid gym status.');
  // Explicit password onboarding makes the new gym ready to sign in.
  if(payload.status==='pending_activation') payload.status='active';
  const privileged={...env,SUPABASE_PUBLISHABLE_KEY:env.SUPABASE_SECRET_KEY};
  const account=await sb(privileged,'/auth/v1/admin/users',null,{method:'POST',body:JSON.stringify({email:payload.super_email,password,email_confirm:true,user_metadata:{name:payload.super_name}})});
  const id=account.id||account.user?.id;
  if(!id) throw Error('Account creation returned no user ID. Contact support before retrying.');
  let result;
  try {
    result=await sb(env,'/rest/v1/rpc/register_gym',token,{method:'POST',body:JSON.stringify({payload})});
  } catch(error) {
    try { await sb(privileged,'/auth/v1/admin/users/'+id,null,{method:'DELETE'}); }
    catch { throw Error('Gym registration failed and account cleanup needs administrator attention. Do not retry with this email yet.'); }
    throw error;
  }
  try {
    const gyms=await sb(env,'/rest/v1/tenants?tenant_code=eq.'+encodeURIComponent(result.code)+'&select=id',token);
    if(gyms.length!==1) throw Error('Gym lookup failed');
    const members=await sb(privileged,'/rest/v1/tenant_users?tenant_id=eq.'+encodeURIComponent(gyms[0].id)+'&role=eq.Super%20Admin&email=eq.'+encodeURIComponent(payload.super_email),null,{method:'PATCH',headers:{Prefer:'return=representation'},body:JSON.stringify({auth_user_id:id,status:'active',activated_at:new Date().toISOString()})});
    if(members.length!==1) throw Error('Account association failed');
    result.invitation='Super Admin account is active. Sign in at /gym/login using the email and password you entered.';
  } catch {
    result.invitation='Gym saved, but Super Admin account linking needs administrator attention. Do not register this gym again.';
  }
  return result;
}
