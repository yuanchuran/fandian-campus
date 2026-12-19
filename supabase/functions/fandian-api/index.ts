import {allowedOrigin,validId,moderationReason,dishIdentity,validate,routes} from './validation.mjs';
const base=Deno.env.get('SUPABASE_URL')!;
// Built-in runtime credential: never returned to browsers, source, or logs.
const serviceKey=Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
const publicKey='sb_publishable_yZ4IPt9aaibYP7BhZVtrRA_aHUMFqZZ';
const encoder=new TextEncoder();
const hex=(a:ArrayBuffer)=>Array.from(new Uint8Array(a),x=>x.toString(16).padStart(2,'0')).join('');
async function sha(s:string){return hex(await crypto.subtle.digest('SHA-256',encoder.encode(s)))}
async function opaqueIp(ip:string){const key=await crypto.subtle.importKey('raw',encoder.encode(serviceKey),{name:'HMAC',hash:'SHA-256'},false,['sign']);return hex(await crypto.subtle.sign('HMAC',key,encoder.encode(ip)))}
async function rest(path:string,options:RequestInit={}){
 const response=await fetch(base+'/rest/v1/'+path,{...options,headers:{apikey:serviceKey,Authorization:'Bearer '+serviceKey,'Content-Type':'application/json',...(options.headers||{})}});
 if(!response.ok)throw new Error('Database request failed: '+response.status);
 return response.status===204?null:await response.json();
}
async function administrator(request:Request){
 const auth=request.headers.get('Authorization')||'';
 if(!/^Bearer [a-zA-Z0-9_.-]+$/.test(auth))return null;
 const response=await fetch(base+'/auth/v1/user',{headers:{apikey:publicKey,Authorization:auth}});
 if(!response.ok)return null;
 const user=await response.json();
 if(!user.id||!user.email_confirmed_at||user.is_anonymous||!user.email)return null;
 const rows=await rest('admin_accounts?select=email,user_id&enabled=eq.true&email=eq.'+encodeURIComponent(user.email.toLowerCase()));
 if(rows.length!==1||(rows[0].user_id&&rows[0].user_id!==user.id))return null;
 return user.id;
}
export async function handler(request:Request){
 const origin=request.headers.get('Origin')||'';
 const headers:Record<string,string>={'Content-Type':'application/json; charset=utf-8','Cache-Control':'no-store','X-Content-Type-Options':'nosniff',Vary:'Origin','Access-Control-Allow-Methods':'GET,POST,PATCH,DELETE,OPTIONS','Access-Control-Allow-Headers':'Content-Type,X-Fandian-Client,Authorization,apikey','Access-Control-Expose-Headers':'Retry-After'};
 if(allowedOrigin(origin))headers['Access-Control-Allow-Origin']=origin;
 const reply=(body:unknown,status=200)=>new Response(JSON.stringify(body),{status,headers});
 if(origin&&!allowedOrigin(origin))return reply({error:'此来源暂未开放'},403);
 if(request.method==='OPTIONS')return reply({});
 const url=new URL(request.url);
 const path=url.pathname.replace(/^.*\/fandian-api\/?/,'').replace(/^api\//,'');
 if(request.method==='GET'&&path==='config')return reply({url:base,publishableKey:publicKey});
 if(!routes.has(request.method+' '+path))return reply({error:'接口不存在'},404);
 let actor:string|null=null;
 try{
  if(path.startsWith('admin/')){actor=await administrator(request);if(!actor)return reply({error:'请使用管理员账号登录'},403)}
  let b:Record<string,any>={};
  if(request.method==='GET'){
   for(const k of ['status','q','offset','key']){const value=url.searchParams.get(k);if(value!==null)b[k]=value}
   if('offset' in b){const n=Number(b.offset);if(!Number.isSafeInteger(n)||n<0||n>1000000)return reply({error:'页码不正确'},400)}
  }else{
   // Read with a byte limit even when the client omits or falsifies Content-Length.
   const limit=path==='reviews'?262144:path==='dishes'?65536:8192;
   const reader=request.body?.getReader();let size=0;const chunks:Uint8Array[]=[];
   if(reader){while(true){const {done,value}=await reader.read();if(done)break;size+=value.length;if(size>limit){await reader.cancel();return reply({error:'内容过大，请精简后再提交'},413)}chunks.push(value)}}
   const all=new Uint8Array(size);let pos=0;for(const chunk of chunks){all.set(chunk,pos);pos+=chunk.length}
   try{b=JSON.parse(new TextDecoder().decode(all))}catch{return reply({error:'提交格式不正确'},400)}
   const error=validate(request.method,path,b);if(error)return reply({error},400);
  }
  const client=request.headers.get('X-Fandian-Client');const owner=validId(client)?await sha(client!):null;
  if(!path.startsWith('admin/')&&request.method!=='GET'&&!owner)return reply({error:'请刷新后重试'},400);
  // Server-side values always replace client-supplied fields.
  if(path==='reviews'&&request.method==='POST')b._moderation=moderationReason(b.text);
  if(path==='dishes'&&request.method==='POST'){b._identity=dishIdentity(b.name,b.hall,b.location);b.launchedOn=b.launchedOn||null}
  if(path==='reports'&&request.method==='POST')b._reportId=await sha(b.reviewId+':'+owner);
  // Gateway appends its observed address; treat this only as an extra abuse limit.
  const ip=request.headers.get('x-forwarded-for')?.split(',').at(-1)?.trim();
  const data=await rest('rpc/fandian_api',{method:'POST',body:JSON.stringify({p_method:request.method,p_path:path,p_body:b,p_owner:owner,p_actor:actor,p_ip:ip?await opaqueIp(ip):null})});
  if(data._snapshot){const body=data._snapshot;const snapshot={...body,checksum:await sha(JSON.stringify(body))};headers['Content-Disposition']='attachment; filename="fandian-backup-'+body.createdAt.slice(0,10)+'.json"';return reply(snapshot)}
  if(data._verify){const body=data._verify;return reply({ok:true,checksum:await sha(JSON.stringify(body)),reviews:body.tables.reviews.length,dishes:body.tables.dishes.length})}
  const status=data._status||200;delete data._status;
  if(status===429)headers['Retry-After']=String(data.retryAfter||60);
  return reply(data,status);
 }catch(error){console.error('fandian-api failure',error instanceof Error?error.message:'unknown');return reply({error:'服务暂时不可用，请稍后重试。已填写的内容请保留。'},503)}
}
Deno.serve(handler);
