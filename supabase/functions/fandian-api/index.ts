import {allowedOrigin,validId,moderationReason,dishIdentity,validate,validMenu,routes} from './validation.mjs';
const base=Deno.env.get('SUPABASE_URL')!;
const serviceKey=Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
const publicKey=Deno.env.get('FANDIAN_PUBLISHABLE_KEY')||'sb_publishable_yZ4IPt9aaibYP7BhZVtrRA_aHUMFqZZ';
const encoder=new TextEncoder();
const hex=(a:ArrayBuffer)=>Array.from(new Uint8Array(a),x=>x.toString(16).padStart(2,'0')).join('');
const sha=async(s:string)=>hex(await crypto.subtle.digest('SHA-256',encoder.encode(s)));
const credentials={apikey:serviceKey,Authorization:'Bearer '+serviceKey};
async function rest(path:string,options:RequestInit={}){const r=await fetch(base+'/rest/v1/'+path,{...options,headers:{...credentials,'Content-Type':'application/json',...(options.headers||{})}});if(!r.ok)throw Error('Database request failed: '+r.status);const text=await r.text();return text.trim()?JSON.parse(text):null}
async function rpc(name:string,args:Record<string,unknown>={}){return rest('rpc/'+name,{method:'POST',body:JSON.stringify(args)})}
async function member(request:Request){
 const auth=request.headers.get('Authorization')||'';if(!/^Bearer [a-zA-Z0-9_.-]+$/.test(auth))return null;
 const r=await fetch(base+'/auth/v1/user',{headers:{apikey:publicKey,Authorization:auth}});if(!r.ok)return null;
 const user=await r.json();return /^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/i.test(user.id||'')&&user.email_confirmed_at&&!user.is_anonymous?user:null;
}
async function administrator(request:Request){
 const auth=request.headers.get('Authorization')||'';if(!/^Bearer [a-zA-Z0-9_.-]+$/.test(auth))return null;
 const r=await fetch(base+'/auth/v1/user',{headers:{apikey:publicKey,Authorization:auth}});if(!r.ok)return null;
 const user=await r.json();if(!user.id||!user.email_confirmed_at||user.is_anonymous||!user.email)return null;
 const rows=await rest('admin_accounts?select=email,user_id,require_mfa&enabled=eq.true&email=eq.'+encodeURIComponent(user.email.toLowerCase()));
 if(rows.length!==1||(rows[0].user_id&&rows[0].user_id!==user.id))return null;
 // Claims are inspected ONLY after Supabase Auth has validated the JWT above.
 const token=auth.slice(7).split('.')[1];let claims;try{claims=JSON.parse(atob(token.replace(/-/g,'+').replace(/_/g,'/')))}catch{return null}
 const enrolled=(user.factors||[]).some((f:any)=>f.status==='verified');
 return {id:user.id,email:user.email,mfaRequired:enrolled&&claims.aal!=='aal2',enrollmentRequired:rows[0].require_mfa&&!enrolled};
}
async function opaqueIp(ip:string){const key=await crypto.subtle.importKey('raw',encoder.encode(serviceKey),{name:'HMAC',hash:'SHA-256'},false,['sign']);return hex(await crypto.subtle.sign('HMAC',key,encoder.encode(ip)))}
async function readBytes(request:Request,limit:number){const reader=request.body?.getReader();const chunks:Uint8Array[]=[];let size=0;if(reader)while(true){const {done,value}=await reader.read();if(done)break;size+=value.length;if(size>limit){await reader.cancel();throw Object.assign(Error('内容过大，请精简或压缩后重试'),{status:413})}chunks.push(value)}const all=new Uint8Array(size);let offset=0;for(const chunk of chunks){all.set(chunk,offset);offset+=chunk.length}return all}
function imageType(bytes:Uint8Array){const text=(a:number,b:number)=>new TextDecoder().decode(bytes.slice(a,b));return bytes[0]===137&&text(1,4)==='PNG'?'image/png':bytes[0]===255&&bytes[1]===216&&bytes[2]===255?'image/jpeg':text(0,4)==='RIFF'&&text(8,12)==='WEBP'?'image/webp':null}
async function cleanUnusedPhotos(){try{for(const [fn,bucket] of [['fd_photo','submission-photos'],['fd_review_photo','review-photos']]){const expired=await rpc(fn,{p_action:'expired',p_id:null});for(const p of expired.photos||[]){if(!/^[0-9a-f-]{36}\.(png|jpg|webp)$/.test(p.key))continue;const r=await fetch(base+'/storage/v1/object/'+bucket+'/'+p.key,{method:'DELETE',headers:credentials});if(r.ok||r.status===404)await rpc(fn,{p_action:'purge',p_id:p.id})}}}catch{console.error('Unused photo cleanup deferred')}}
async function objectRequest(key:string,options:RequestInit={}){const r=await fetch(base+'/storage/v1/object/fandian-backups/'+key,{...options,headers:{...credentials,...(options.headers||{})}});if(!r.ok){const missing=[400,404].includes(r.status)&&(!options.method||options.method==='GET');throw Object.assign(Error('Private backup storage unavailable: '+r.status),missing?{status:409,publicMessage:'备份文件缺失或不可读取，原记录已保留。请重新生成备份并校验完整性。'}:{})}return r}
async function storeBackup(kind='manual'){
 const snapshot=await rpc('fd_snapshot');
 const photoKeys:string[]=[...new Set<string>(snapshot.tables.menu_items.map((m:any)=>m.photo_path).filter((p:any)=>typeof p==='string'&&p.startsWith('/media/menu-photos/')).map((p:string)=>p.slice('/media/menu-photos/'.length)).concat((snapshot.tables.submission_photos||[]).map((p:any)=>'submission/'+p.object_key),(snapshot.tables.review_photos||[]).map((p:any)=>'review/'+p.object_key)))];
 const createdMirrors:string[]=[];
 for(const photo of photoKeys){if(!/^((submission|review)\/)?[a-zA-Z0-9.-]+\.(png|jpg|jpeg|webp)$/.test(photo))throw Error('Invalid photo reference');const mirror=await fetch(base+'/storage/v1/object/fandian-backups/media/'+photo,{method:'HEAD',headers:credentials});if(mirror.status===404){const image=await fetch(base+'/storage/v1/object/'+(photo.startsWith('submission/')?'submission-photos/'+photo.slice(11):photo.startsWith('review/')?'review-photos/'+photo.slice(7):'menu-photos/'+photo),{headers:credentials});if(!image.ok)throw Error('Referenced photo unavailable');const bytes=await image.arrayBuffer();await objectRequest('media/'+photo,{method:'POST',headers:{'Content-Type':image.headers.get('Content-Type')||'application/octet-stream'},body:bytes});createdMirrors.push(photo)}else if(!mirror.ok)throw Error('Photo backup storage unavailable')}
 const checksum=await sha(JSON.stringify(snapshot));const body={...snapshot,checksum};
 const bytes=await new Response(new Blob([JSON.stringify(body)]).stream().pipeThrough(new CompressionStream('gzip'))).arrayBuffer();
 const key=new Date().toISOString().replace(/[:.]/g,'-')+'-'+crypto.randomUUID()+'.json.gz';const objectKey='snapshots/'+key;
 await objectRequest(objectKey,{method:'POST',headers:{'Content-Type':'application/gzip','Cache-Control':'private, no-store'},body:bytes});
 const meta={key,kind,object_key:objectKey,storage_checksum:checksum,size_bytes:bytes.byteLength,reviews_count:snapshot.tables.reviews.length,dishes_count:snapshot.tables.dishes.length,menu_count:snapshot.tables.menu_items.length,photo_keys:photoKeys};
 try{await rest('backups',{method:'POST',headers:{Prefer:'return=minimal'},body:JSON.stringify(meta)})}catch(error){
  // A lost response can follow a committed INSERT. Confirm absence before deleting.
  let knownAbsent=false;let committed=false;
  try{const existing=await rest('backups?select=key,object_key,storage_checksum&key=eq.'+encodeURIComponent(key));committed=existing.some((row:any)=>row.key===key&&row.object_key===objectKey&&row.storage_checksum===checksum);knownAbsent=existing.length===0}catch{console.error('Backup metadata confirmation deferred; uploaded snapshot retained')}
  if(!committed){if(knownAbsent)try{await objectRequest(objectKey,{method:'DELETE'})}catch{console.error('Unreferenced snapshot cleanup deferred')}throw error}
 }
 await loadObject(meta); // Verify the stored bytes before completing the job.
 // Retain legacy database snapshots; prune only new object-backed snapshots.
 try{
 const kept=await rest('backups?select=photo_keys&object_key=not.is.null&order=created_at.desc,key.desc&limit=30');const keepPhotos=new Set(kept.flatMap((x:any)=>x.photo_keys||[]));
 const old=await rest('backups?select=key,object_key,photo_keys&object_key=not.is.null&order=created_at.desc,key.desc&offset=30');
 const removePhotos=new Set<string>();for(const item of old){await objectRequest(item.object_key,{method:'DELETE'});await rest('backups?key=eq.'+encodeURIComponent(item.key),{method:'DELETE'});for(const p of item.photo_keys||[])if(!keepPhotos.has(p))removePhotos.add(p)}
 for(const p of removePhotos)if(/^((submission|review)\/)?[a-zA-Z0-9.-]+\.(png|jpg|jpeg|webp)$/.test(p))await objectRequest('media/'+p,{method:'DELETE'});
 }catch{console.error('Backup retention cleanup deferred; verified new backup remains available')}

 return {key,createdAt:new Date().toISOString(),reviews:meta.reviews_count,dishes:meta.dishes_count,menu:meta.menu_count};
}
async function loadObject(meta:any){if(typeof meta.object_key!=='string'||!/^snapshots\/[a-zA-Z0-9.-]+\.json\.gz$/.test(meta.object_key))throw Error('备份编号不正确');const r=await objectRequest(meta.object_key);const snapshot=await new Response(r.body!.pipeThrough(new DecompressionStream('gzip'))).json();const {checksum,...body}=snapshot;if(checksum!==meta.storage_checksum||await sha(JSON.stringify(body))!==checksum)throw Error('备份完整性校验失败');return snapshot}
async function processBackup(){for(let n=0;n<3;n++){const job=await rpc('fd_claim_backup');if(!job)return;try{await storeBackup(job.startsWith('manual:')?'manual':'daily');await rest('backup_jobs?key=eq.'+encodeURIComponent(job),{method:'PATCH',body:JSON.stringify({state:'done',error:null})})}catch{await rest('backup_jobs?key=eq.'+encodeURIComponent(job),{method:'PATCH',body:JSON.stringify({state:'pending',next_attempt_at:Date.now()+60000,error:'文件备份暂未完成，请检查存储配额和权限，稍后会重试。'})});console.error('Background backup export failed');return}}}

function background(promise:Promise<unknown>){const runtime=(globalThis as unknown as {EdgeRuntime?:{waitUntil:(p:Promise<unknown>)=>void}}).EdgeRuntime;if(runtime)runtime.waitUntil(promise);else promise.catch(()=>{})}
export async function handler(request:Request){
 const origin=request.headers.get('Origin')||'';
 const headers:Record<string,string>={'Content-Type':'application/json; charset=utf-8','Cache-Control':'no-store','X-Content-Type-Options':'nosniff',Vary:'Origin','Access-Control-Allow-Methods':'GET,POST,PUT,PATCH,DELETE,OPTIONS','Access-Control-Allow-Headers':'Content-Type,X-Fandian-Client,Authorization,apikey,If-None-Match','Access-Control-Expose-Headers':'Retry-After,ETag'};
 if(allowedOrigin(origin))headers['Access-Control-Allow-Origin']=origin;
 const reply=(body:unknown,status=200)=>new Response(status===304?null:JSON.stringify(body),{status,headers});
 if(origin&&!allowedOrigin(origin))return reply({error:'此来源暂未开放'},403);
 if(request.method==='OPTIONS')return reply({});
 const url=new URL(request.url),path=url.pathname.replace(/^.*\/fandian-api\/?/,'').replace(/^api\//,'');
 if(request.method==='GET'&&path==='config')return reply({url:base,publishableKey:publicKey});
 if(path==='photo-usage'&&request.method==='GET'){try{const user=await member(request);if(request.headers.has('Authorization')&&!user)return reply({error:'登录已过期，请重新登录'},401);const client=request.headers.get('X-Fandian-Client'),owner=validId(client)?await sha(client!):null;if(!user&&!owner)return reply({error:'请刷新后重试'},400);return reply(await rpc('fd_photo_usage',{p_owner:owner,p_user:user?.id||null}))}catch{return reply({error:'暂时无法读取上传用量'},503)}}
 const photoRoute=['submission-photos','admin/submission-photos','review-photos','admin/review-photos'].includes(path)||/^(dish-cover|review-image)\/[0-9a-f-]{36}$/.test(path);
 if(photoRoute){try{
  const reviewPhoto=path.includes('review-'),published=path.startsWith('dish-cover/')||path.startsWith('review-image/'),admin=path.startsWith('admin/');let actor=null;const user=reviewPhoto&&!published&&!admin?await member(request):null;if(reviewPhoto&&!published&&!admin&&!user)return reply({error:'登录后即可上传或查看自己的点评图片'},401);
  if(admin){actor=await administrator(request);if(!actor||actor.mfaRequired||actor.enrollmentRequired)return reply({error:'请完成管理员登录和双重验证'},403)}
  if((published||admin)&&request.method!=='GET'||!['GET','POST','DELETE'].includes(request.method))return reply({error:'操作不支持'},405);
  const client=request.headers.get('X-Fandian-Client'),owner=validId(client)?await sha(client!):null;
  if(!reviewPhoto&&!published&&!admin&&!owner)return reply({error:'请刷新后重试'},400);
  const id=request.method==='POST'?crypto.randomUUID():published?path.split('/')[1]:url.searchParams.get('id');
  if(!id||!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(id))return reply({error:'图片编号不正确'},400);
  let bytes:Uint8Array|undefined,mime:string|null=null;
  if(request.method==='POST'){bytes=await readBytes(request,2*1024*1024);mime=imageType(bytes);if(!mime)return reply({error:'请选择 JPG、PNG 或 WebP 图片，最大 2 MB'},400)}
  const ip=request.headers.get('x-forwarded-for')?.split(',').at(-1)?.trim();
  const args={p_action:request.method==='POST'?'reserve':request.method==='DELETE'?'remove':published?'published':'get',p_id:id,p_owner:owner,p_actor:actor?.id||null,p_mime:mime,p_ip:ip?await opaqueIp(ip):null};
  const photoRpc=reviewPhoto?'fd_review_photo':'fd_photo';const photoArgs=reviewPhoto?{p_action:args.p_action,p_id:id,p_user:user?.id||null,p_actor:args.p_actor,p_mime:mime,p_ip:args.p_ip}:args;const photo=await rpc(photoRpc,photoArgs);if(photo._status){const status=photo._status;delete photo._status;return reply(photo,status)}
  const storageUrl=base+'/storage/v1/object/'+(reviewPhoto?'review-photos':'submission-photos')+'/'+photo.key;
  if(request.method==='POST'){
   const uploaded=await fetch(storageUrl,{method:'POST',headers:{...credentials,'Content-Type':mime!},body:bytes});if(!uploaded.ok)throw Error('Photo upload failed');
   background(cleanUnusedPhotos());const ready=await rpc(photoRpc,{...photoArgs,p_action:'ready'});if(ready._status)throw Error('Photo finalization failed');let usage=null;try{usage=await rpc('fd_photo_usage',{p_owner:owner,p_user:user?.id||null})}catch{}return reply({id,mime,usage},201);
  }
  if(request.method==='DELETE'){const removed=await fetch(storageUrl,{method:'DELETE',headers:credentials});if(!removed.ok&&removed.status!==404)throw Error('Photo deletion failed');return reply({ok:true})}
  const image=await fetch(storageUrl,{headers:credentials});if(!image.ok)return reply({error:'图片暂时无法加载'},404);
  return new Response(image.body,{headers:{...headers,'Content-Type':photo.mime,'Cache-Control':published&&!reviewPhoto?'public, max-age=60':'private, no-store','Content-Security-Policy':"default-src 'none'; sandbox"}});
 }catch(e){return reply({error:(e as any).status===413?'每张图片最大 2 MB':'图片操作未完成，请稍后重试'},(e as any).status||503)}}
 if(path==='reviews'||path==='reviews/claim'){
  try{
   const actions:Record<string,string>={'GET reviews':'get','POST reviews':'post','PATCH reviews':'patch','DELETE reviews':'delete','POST reviews/claim':'claim'};
   const action=actions[request.method+' '+path];if(!action)return reply({error:'操作不支持'},405);
   const user=await member(request);if(request.headers.has('Authorization')&&!user)return reply({error:'登录已过期，请重新登录'},401);
   if(['post','patch','claim'].includes(action)&&!user)return reply({error:'登录后即可发布或修改点评'},401);
   const client=request.headers.get('X-Fandian-Client'),owner=validId(client)?await sha(client!):null;
   let body:Record<string,any>={};
   if(action==='get'){
    for(const k of ['mealId','view','rating','tag','offset']){const v=url.searchParams.get(k);if(v!==null)body[k]=v}
    for(const k of ['mealId','offset'])if(k in body&&(!/^\d{1,9}$/.test(body[k])||Number(body[k])>(k==='offset'?1000000:2147483647)))return reply({error:'菜品或页码不正确'},400);
   }else{try{body=JSON.parse(new TextDecoder().decode(await readBytes(request,16384)))}catch(e){if((e as any).status===413)throw e;return reply({error:'提交格式不正确'},400)}}
   const allowed:Record<string,string[]>={get:['mealId','view','rating','tag','offset'],post:['id','mealId','rating','text','tags','photoIds'],patch:['id','version','rating','text','tags','photoIds'],claim:[],delete:['id']};
   if(!body||typeof body!=='object'||Array.isArray(body)||Object.keys(body).some(k=>!allowed[action].includes(k)))return reply({error:'提交字段不正确'},400);
   if(['post','patch'].includes(action)){
    if(!validId(body.id)||!Number.isInteger(body.rating)||body.rating<1||body.rating>5||typeof body.text!=='string'||body.text.length>2000||!Array.isArray(body.tags)||body.tags.length>5||new Set(body.tags).size!==body.tags.length||body.tags.some((t:any)=>!['味道好','分量足','性价比高','偏油','偏咸','出餐慢'].includes(t)))return reply({error:'请检查评分、文字和点评标签'},400);
    if(action==='post'&&(!Number.isInteger(body.mealId)||body.mealId<1||body.mealId>2147483647))return reply({error:'菜品编号不正确'},400);
    if(action==='patch'&&(!Number.isInteger(body.version)||body.version<1))return reply({error:'请刷新点评后再修改'},400);
    if(body.photoIds!==undefined&&(!Array.isArray(body.photoIds)||body.photoIds.length>6||new Set(body.photoIds).size!==body.photoIds.length||body.photoIds.some((id:any)=>typeof id!=='string'||!/^[0-9a-f-]{36}$/.test(id))))return reply({error:'最多上传 6 张有效图片'},400);
    body._moderation=moderationReason(body.text);
   }
   if(action==='delete'&&!validId(body.id))return reply({error:'点评编号不正确'},400);
   const ip=request.headers.get('x-forwarded-for')?.split(',').at(-1)?.trim();
   const result=await rpc('fd_reviews',{p_action:action,p_body:body,p_owner:owner,p_user:user?.id||null,p_ip:ip?await opaqueIp(ip):null});const status=result._status||200;delete result._status;
   if(['post','patch','claim'].includes(action)&&status===200)background(processBackup());return reply(result,status);
  }catch(e){console.error('Review request failed',(e as Error).message);return reply({error:'点评服务暂时不可用，草稿已保留，请稍后重试'},(e as any).status||503)}
 }
 if(path.startsWith('me/')){
  try{
   const actions:Record<string,string>={'GET me/state':'get','PUT me/favorite':'favorite','PUT me/checkin':'checkin','POST me/merge':'merge'};
   const action=actions[request.method+' '+path];if(!action)return reply({error:'接口不存在'},404);
   const user=await member(request);if(!user)return reply({error:'请先登录已验证邮箱的账号'},401);
   let body:Record<string,unknown>={};if(action!=='get'){try{body=JSON.parse(new TextDecoder().decode(await readBytes(request,32768)))}catch(e){if((e as any).status===413)throw e;return reply({error:'提交格式不正确'},400)}}
   const fields:Record<string,string[]>={get:[],favorite:['menuId','active'],checkin:['hall','active'],merge:['favorites','checkins']};
   if(!body||Array.isArray(body)||typeof body!=='object'||Object.keys(body).some(k=>!fields[action].includes(k)))return reply({error:'提交字段不正确'},400);
   const result=await rpc('fd_member_state',{p_user:user.id,p_action:action,p_body:body});const status=result._status||200;delete result._status;
   if(action!=='get'&&status===200)background(processBackup());return reply(result,status);
  }catch(e){return reply({error:'账号同步暂时失败，请稍后重试'},(e as any).status||503)}
 }
 const extra=new Set(['GET review-stats','GET queues','POST queues','GET admin/menu','POST admin/menu','PATCH admin/menu','POST admin/photos','GET admin/backup-snapshot','GET admin/storage-usage']);
 if(!routes.has(request.method+' '+path)&&!extra.has(request.method+' '+path))return reply({error:'接口不存在'},404);
 try{
  let actor=null;
  if(path.startsWith('admin/')){actor=await administrator(request);if(!actor)return reply({error:'请使用管理员账号登录'},403);if(path==='admin/session')return reply({ok:true,mfaRequired:actor.mfaRequired,enrollmentRequired:actor.enrollmentRequired});if(actor.enrollmentRequired)return reply({error:'请先绑定双重验证器',code:'mfa_enrollment_required'},403);if(actor.mfaRequired)return reply({error:'请先完成双重验证',code:'mfa_required'},403)}
  if(path==='admin/storage-usage')return reply(await rpc('fd_storage_usage'));
  if(path==='admin/photos'){
   const bytes=await readBytes(request,2*1024*1024);const mime=imageType(bytes);
   if(!mime)return reply({error:'请选择 JPG、PNG 或 WebP 图片，最大 2 MB'},400);
   const key=crypto.randomUUID()+({ 'image/png':'.png','image/jpeg':'.jpg','image/webp':'.webp'}[mime]);
   const uploaded=await fetch(base+'/storage/v1/object/menu-photos/'+key,{method:'POST',headers:{...credentials,'Content-Type':mime},body:bytes});if(!uploaded.ok)throw Error('图片上传失败');return reply({photoPath:'/media/menu-photos/'+key},201);
  }
  let b:Record<string,any>={};
  if(request.method==='GET'){
   for(const key of ['status','q','offset','key','mealId','view']){const value=url.searchParams.get(key);if(value!==null)b[key]=value}
   if('offset'in b&&(!Number.isSafeInteger(Number(b.offset))||Number(b.offset)<0||Number(b.offset)>1000000))return reply({error:'页码不正确'},400);
   if('mealId'in b&&(!Number.isInteger(Number(b.mealId))||Number(b.mealId)<1||Number(b.mealId)>2147483647))return reply({error:'菜品编号不正确'},400);
  }else{
   const bytes=await readBytes(request,path==='reviews'?262144:path==='dishes'||path==='admin/menu'?65536:8192);
   try{b=JSON.parse(new TextDecoder().decode(bytes))}catch{return reply({error:'提交格式不正确'},400)}
   if(path==='admin/menu'){const error=validMenu(b,base);if(error)return reply({error},400);if(request.method==='POST'&&!validId(b.requestId))return reply({error:'请求编号不正确'},400);b._identity=dishIdentity(b.name,b.hall,b.location)}
   else if(path==='queues'){if(!b||!validId(b.id)||!Number.isInteger(b.mealId)||b.mealId<1||!Number.isInteger(b.minutes)||b.minutes<0||b.minutes>120)return reply({error:'请选择正确的排队时间'},400)}
   else{const error=validate(request.method,path,b);if(error)return reply({error},400)}
  }
  const client=request.headers.get('X-Fandian-Client'),owner=validId(client)?await sha(client!):null;
  if(!path.startsWith('admin/')&&request.method!=='GET'&&!owner)return reply({error:'请刷新后重试'},400);
  if(path==='reviews'&&request.method==='POST')b._moderation=moderationReason(b.text);
  if(path==='dishes'&&request.method==='POST'){b._identity=dishIdentity(b.name,b.hall,b.location);b.launchedOn=b.launchedOn||null}
  if(path==='dishes'&&request.method==='POST'&&b.photoIds!==undefined&&(!Array.isArray(b.photoIds)||b.photoIds.length>3||new Set(b.photoIds).size!==b.photoIds.length||b.photoIds.some((id:any)=>typeof id!=='string'||!/^[0-9a-f-]{36}$/.test(id))))return reply({error:'最多选择 3 张有效图片'},400);
  if(path==='admin/dishes'&&request.method==='PATCH'&&b.status==='approved'&&!b.coverPhotoId&&/^\/media\/menu-photos\/[a-zA-Z0-9.-]+\.(png|jpg|jpeg|webp)$/.test(b.coverPath||'')){const r=await fetch(base+'/storage/v1/object/menu-photos/'+b.coverPath.split('/').at(-1),{method:'HEAD',headers:credentials});if(!r.ok)return reply({error:'封面不存在，请重新上传'},400)}
  if(path==='reports'&&request.method==='POST')b._reportId=await sha(b.reviewId+':'+owner);
  const ip=request.headers.get('x-forwarded-for')?.split(',').at(-1)?.trim();
  let data=await rpc(['dishes','admin/dishes'].includes(path)?'fd_submission_api':path==='admin/reviews'?'fd_review_admin_api':'fandian_api',{p_method:request.method,p_path:path,p_body:b,p_owner:owner,p_actor:actor?.id||null,p_ip:ip?await opaqueIp(ip):null});
  if(path==='dishes'&&request.method==='GET')background(processBackup());
  if(path==='admin/backups'&&request.method==='GET'&&data.jobs?.some((j:any)=>j.state==='pending'))background(processBackup());
  if(data._checkBackupJob){delete data._checkBackupJob;background(processBackup())}
  if(data._createBackup){const job='manual:'+crypto.randomUUID();await rest('backup_jobs',{method:'POST',body:JSON.stringify({key:job})});background(processBackup());data={accepted:true,requestId:job,_status:202}}
  if(data._object){const snapshot=await loadObject(data._object);data=data._verifyObject?{ok:true,checksum:snapshot.checksum,reviews:snapshot.tables.reviews.length,dishes:snapshot.tables.dishes.length}:{_download:snapshot}}
  if(data._snapshot||data._export){const body=data._snapshot||data._export;data={_download:{...body,checksum:await sha(JSON.stringify(body))}}}
  if(data._download){headers['Content-Disposition']='attachment; filename="fandian-backup-'+data._download.createdAt.slice(0,10)+'.json"';return reply(data._download)}
  if(data._verify){const body=data._verify;return reply({ok:true,checksum:await sha(JSON.stringify(body)),reviews:body.tables.reviews.length,dishes:body.tables.dishes.length})}
  const status=data._status||200;delete data._status;if(status===429)headers['Retry-After']=String(data.retryAfter||60);
  if(request.method==='GET'&&['review-stats','queues'].includes(path)&&status===200){headers['Cache-Control']='public, max-age=60, s-maxage=60, stale-while-revalidate=120';headers.ETag='"'+await sha(JSON.stringify(data))+'"';if(request.headers.get('If-None-Match')===headers.ETag)return reply(null,304)}
  if(request.method==='GET'&&path==='dishes')headers['Cache-Control']='private, max-age=60';
  return reply(data,status);
 }catch(error){const e=error as Error&{status?:number};console.error('fandian-api failure',e.message);return reply({error:(e as any).publicMessage||(e.status===413?e.message:'服务暂时不可用，请稍后重试。已填写的内容请保留。')},e.status||503)}
}
Deno.serve(handler);
