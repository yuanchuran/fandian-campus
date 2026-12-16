import { env } from 'cloudflare:workers';
import { adminUser } from '../../../../lib/admin';
export const dynamic='force-dynamic';
const origin='https://fandian-campus-2026.enthusiasticcrane256.chatgpt.site';
function reply(body:unknown,status=200){return Response.json(body,{status,headers:{'Cache-Control':'no-store','X-Content-Type-Options':'nosniff'}})}
function db(){if(!env.DB)throw Error('Database unavailable');return env.DB}
export async function GET(){
 if(!await adminUser())return reply({error:'请使用管理员账号登录'},403);
 try{const rows=await db().prepare('SELECT id,name,price_cents,hall,location,category,taste,role,launched_on,notes,status,review_note,created_at,reviewed_at FROM dishes ORDER BY created_at DESC,id DESC LIMIT 5000').all();return reply({dishes:rows.results})}catch{return reply({error:'加载失败，请稍后重试'},503)}
}
export async function PATCH(request:Request){
 const user=await adminUser();if(!user)return reply({error:'无管理权限'},403);
 if(request.headers.get('Origin')!==origin)return reply({error:'请求来源不正确'},403);
 try{
 const raw=await request.text();if(raw.length>8192)return reply({error:'内容过长'},413);
 const body=JSON.parse(raw);
 if(!Number.isInteger(body.id)||body.id<1||!['approved','rejected'].includes(body.status)||typeof body.note!=='string')return reply({error:'请检查审核内容'},400);
 if(body.status==='rejected'&&!body.note.trim())return reply({error:'请填写未通过的原因'},400);
 const result=await db().prepare("UPDATE dishes SET status=?,review_note=?,reviewed_at=?,reviewed_by=? WHERE id=? AND status='pending'").bind(body.status,body.note.trim(),Date.now(),user.userId,body.id).run();
 if(!result.meta.changes)return reply({error:'此投稿已被处理，请刷新列表'},409);
 return reply({ok:true});
 }catch{return reply({error:'审核未保存，请稍后重试'},503)}
}
