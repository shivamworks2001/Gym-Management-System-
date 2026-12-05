export async function equipmentApi(request,env,sb){
 const url=new URL(request.url),write=request.method==='POST';
 if(!['GET','POST'].includes(request.method))return Response.json({error:'Method not allowed'},{status:405});
 if(write&&request.headers.get('origin')!==url.origin)return Response.json({error:'Invalid request origin'},{status:403});
 const token=(request.headers.get('cookie')||'').match(/(?:^|;\s*)gym_session=([^;]+)/)?.[1];
 if(!token)return Response.json({error:'Please sign in to your gym account.'},{status:401});
 try{
 let args;
 if(write){const raw=await request.text();if(raw.length>2000000)return Response.json({error:'Files and form must total less than 2 MB.'},{status:413});args=JSON.parse(raw);if(typeof args.operation!=='string'||!args.payload||typeof args.payload!=='object')return Response.json({error:'Invalid operation payload'},{status:400});}
 else args={resource:url.searchParams.get('resource')||'list',filters:Object.fromEntries([...url.searchParams].filter(([k])=>k!=='resource'))};
 const data=await sb(env,'/rest/v1/rpc/gym_equipment_'+(write?'write':'read'),token,{method:'POST',body:JSON.stringify(args)});return Response.json(data,{headers:{'cache-control':'no-store'}});}
 catch(error){return Response.json({error:error.message},{status:error.status===401?401:error.status===403?403:400,headers:{'cache-control':'no-store'}});}
}
