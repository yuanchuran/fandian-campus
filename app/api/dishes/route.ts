import { rateLimit } from '../../../lib/abuse';
import { env } from 'cloudflare:workers';
export const dynamic = 'force-dynamic';
const siteOrigin = 'https://fandian-campus-2026.enthusiasticcrane256.chatgpt.site';
function allowed(origin: string) {
  if ([siteOrigin, 'https://luminous-pasca-641fe4.netlify.app', 'http://127.0.0.1:4173'].includes(origin)) return true;
  try { const u = new URL(origin); return u.protocol === 'https:' && /^[a-z0-9-]+-luminous-pasca-641fe4\.netlify\.app$/.test(u.hostname); } catch { return false; }
}
function reply(request: Request, body: unknown, status = 200) {
  const origin = request.headers.get('Origin') || '';
  return new Response(JSON.stringify(body), { status, headers: {
    'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store',
    'Vary': 'Origin', 'X-Content-Type-Options': 'nosniff',
    ...(allowed(origin) ? {'Access-Control-Allow-Origin': origin} : {}),
    'Access-Control-Allow-Methods': 'GET, POST, DELETE, OPTIONS',
    'Access-Control-Allow-Headers': 'Content-Type, X-Fandian-Client',
  }});
}
async function authorHash(request: Request) {
  const key = request.headers.get('X-Fandian-Client') || '';
  if (!/^[a-zA-Z0-9_-]{20,100}$/.test(key)) return null;
  const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(key));
  return [...new Uint8Array(digest)].map(x=>x.toString(16).padStart(2,'0')).join('');
}
function db() { if (!env.DB) throw new Error('Database unavailable'); return env.DB; }
function today(){return new Intl.DateTimeFormat('en-CA',{timeZone:'Asia/Shanghai',year:'numeric',month:'2-digit',day:'2-digit'}).format(new Date())}
function asDish(row:Record<string,unknown>,owner:string|null){return{id:Number(row.id)+1000,name:row.name,price:Number(row.price_cents)/100,hall:row.hall,location:row.location,category:row.category,taste:row.taste,role:row.role,launchedOn:row.launched_on,notes:row.notes,createdAt:row.created_at,status:row.status,reviewNote:owner===row.author_hash?row.review_note:undefined,mine:!!owner&&owner===row.author_hash}}
function identity(name:string,hall:string,location:string){return [name,hall,location].map(s=>s.normalize('NFKC').toLowerCase().replace(/号/g,'').replace(/[^\p{L}\p{N}]/gu,'').replace(/\d+/g,n=>String(Number(n)))).join('|')}
export async function OPTIONS(request:Request){return reply(request,{},allowed(request.headers.get('Origin')||'')?200:403)}
export async function GET(request:Request){
 const origin=request.headers.get('Origin');if(origin&&!allowed(origin))return reply(request,{error:'此来源暂未开放'},403);
 try{const owner=await authorHash(request);const rows=await db().prepare("SELECT * FROM dishes WHERE status='approved' ORDER BY created_at DESC, id DESC LIMIT 5000").all();const own=owner?await db().prepare('SELECT * FROM dishes WHERE author_hash=? ORDER BY created_at DESC,id DESC LIMIT 500').bind(owner).all():{results:[]};return reply(request,{dishes:rows.results.map(r=>asDish(r,owner)),mine:own.results.map(r=>asDish(r,owner)),today:today()})}catch(error){console.error('dishes read',error);return reply(request,{error:'菜品暂时加载失败，请稍后重试'},503)}
}
export async function POST(request:Request){
 if(!allowed(request.headers.get('Origin')||''))return reply(request,{error:'此来源暂未开放'},403);
 try{
  const owner=await authorHash(request);if(!owner)return reply(request,{error:'请刷新后重试'},400);
  const raw=await request.text();if(new TextEncoder().encode(raw).length>65536)return reply(request,{error:'内容过大，请精简后再提交'},413);
  let body;try{body=JSON.parse(raw)}catch{return reply(request,{error:'提交格式不正确'},400)}
  if(typeof body.id!=='string'||!/^[a-zA-Z0-9_-]{20,100}$/.test(body.id)||typeof body.name!=='string'||!body.name.trim()||body.name.length>120||!Number.isFinite(body.price)||body.price<0||body.price>10000||!['一食堂','二食堂','三食堂'].includes(body.hall)||typeof body.location!=='string'||!body.location.trim()||body.location.length>120||!['米饭','面食','清淡','小吃'].includes(body.category)||!['清淡','香辣','酸甜','口味适中'].includes(body.taste)||!['student','staff'].includes(body.role)||typeof body.notes!=='string')return reply(request,{error:'请填写菜名、价格、食堂和窗口位置'},400);
  let launchedOn=body.launchedOn||null;
  if(launchedOn){if(typeof launchedOn!=='string'||!/^\d{4}-\d{2}-\d{2}$/.test(launchedOn)||Number.isNaN(Date.parse(launchedOn))||new Date(launchedOn+'T00:00:00Z').toISOString().slice(0,10)!==launchedOn||launchedOn>today())return reply(request,{error:'上架日期应为今天或之前；不确定可以留空'},400)}
  const name=body.name.trim(),location=body.location.trim(),key=identity(name,body.hall,location);
  const prior=await db().prepare('SELECT * FROM dishes WHERE request_id=? OR identity_key=? ORDER BY id LIMIT 1').bind(body.id,key).first();
  if(prior&&prior.status!=='rejected'){if(prior.author_hash!==owner&&prior.status!=='approved')return reply(request,{error:'这道菜已有人投稿，正在等待审核'},409);return reply(request,{dish:asDish(prior,owner),duplicate:true,today:today()},201)}
  const limited=await rateLimit(request,owner,'dish');if(limited)return limited;
  const previous=await db().prepare('SELECT id FROM dishes WHERE identity_key=? AND author_hash=? AND status=\'rejected\'').bind(key,owner).first();
  if(previous){await db().prepare("UPDATE dishes SET request_id=?,price_cents=?,category=?,taste=?,role=?,launched_on=?,notes=?,status='pending',review_note='',reviewed_at=NULL,reviewed_by=NULL,created_at=? WHERE id=? AND author_hash=? AND status='rejected'").bind(body.id,Math.round(body.price*100),body.category,body.taste,body.role,launchedOn,body.notes.trim(),Date.now(),previous.id,owner).run()}
  await db().prepare('INSERT INTO dishes (request_id,identity_key,name,price_cents,hall,location,category,taste,role,launched_on,notes,author_hash,created_at) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT DO NOTHING').bind(body.id,key,name,Math.round(body.price*100),body.hall,location,body.category,body.taste,body.role,launchedOn,body.notes.trim(),owner,Date.now()).run();
  const row=await db().prepare('SELECT * FROM dishes WHERE request_id = ? OR identity_key = ? ORDER BY id LIMIT 1').bind(body.id,key).first();
  if(!row)return reply(request,{error:'暂时未能收录，请重试'},503);
  if(row.author_hash!==owner&&row.status!=='approved')return reply(request,{error:'这道菜已有人投稿，正在等待审核'},409);
  return reply(request,{dish:asDish(row,owner),duplicate:row.request_id!==body.id,today:today()},201);
 }catch(error){console.error('dishes save',error);return reply(request,{error:'未能提交，内容已保留，请重试'},503)}
}
export async function DELETE(request:Request){
 if(!allowed(request.headers.get('Origin')||''))return reply(request,{error:'此来源暂未开放'},403);
 try{const owner=await authorHash(request);const body=await request.json() as {id?:number};if(!owner||!Number.isInteger(body.id)||Number(body.id)<1001)return reply(request,{error:'请求不正确'},400);const row=await db().prepare("SELECT id FROM dishes WHERE id=? AND author_hash=? AND status!='approved'").bind(Number(body.id)-1000,owner).first();if(!row)return reply(request,{removed:false});await db().batch([db().prepare('DELETE FROM reviews WHERE meal_id=?').bind(body.id),db().prepare('DELETE FROM dishes WHERE id=? AND author_hash=?').bind(Number(body.id)-1000,owner)]);return reply(request,{removed:true})}catch{return reply(request,{error:'未能撤回，请稍后重试'},503)}
}
