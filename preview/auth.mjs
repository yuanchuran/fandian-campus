import {randomUUID} from 'node:crypto';
export function previewAuth(){
 const sessions=new Map();const members=new Map([['campus-a@example.invalid',{id:'22222222-2222-4222-8222-222222222222',email:'campus-a@example.invalid',password:'PreviewCampus2026',email_confirmed_at:'2026-01-01T00:00:00Z',is_anonymous:false}],['campus-b@example.invalid',{id:'33333333-3333-4333-8333-333333333333',email:'campus-b@example.invalid',password:'PreviewCampus2026',email_confirmed_at:'2026-01-01T00:00:00Z',is_anonymous:false}]]);const publicMember=m=>{const {password,...u}=m;return u};let password='preview-only-not-a-production-password';let factors=[];let lastRecovery=null;
 const userId='11111111-1111-4111-8111-111111111111';
 const user=()=>({id:userId,email:'preview-admin@example.invalid',email_confirmed_at:new Date().toISOString(),factors,is_anonymous:false});
 function issue(aal='aal1',member=null){const access='preview.'+Buffer.from(JSON.stringify({sub:member?.id||userId,aal,exp:Math.floor(Date.now()/1000)+3600})).toString('base64url')+'.'+randomUUID().replaceAll('-','');const session={access_token:access,refresh_token:randomUUID(),expires_in:3600,user:member?publicMember(member):user()};sessions.set(access,{aal,session,member});return session}
 const json=(b,status=200)=>Response.json(b,{status});
 async function handle(request){const url=new URL(request.url),path=url.pathname.replace(/^\/auth\/v1\//,'');const raw=request.headers.get('Authorization')?.replace(/^Bearer /,'');const current=sessions.get(raw);let body={};if(['POST','PUT'].includes(request.method))try{body=await request.json()}catch{}
  if(path==='preview-member'&&request.method==='POST'){const m=members.get(body.account==='b'?'campus-b@example.invalid':'campus-a@example.invalid');return json(issue('aal1',m))}
  if(path==='signup'&&request.method==='POST'){const email=String(body.email||'').toLowerCase();if(members.has(email))return json({msg:'预览邮箱已注册'},400);if(!email.includes('@')||typeof body.password!=='string'||body.password.length<12)return json({msg:'请输入邮箱及至少 12 位测试密码'},400);const m={id:randomUUID(),email,password:body.password,email_confirmed_at:new Date().toISOString(),is_anonymous:false};members.set(email,m);return json(issue('aal1',m))}
  if(path==='preview'&&request.method==='POST')return json(issue());
  if(path==='token'&&url.searchParams.get('grant_type')==='refresh_token'){const hit=[...sessions.values()].find(s=>s.session.refresh_token===body.refresh_token);return hit?json(issue(hit.aal,hit.member)):json({msg:'会话已过期'},401)}
  if(path==='token'&&members.has(String(body.email||'').toLowerCase())){const m=members.get(body.email.toLowerCase());return m.password===body.password?json(issue('aal1',m)):json({msg:'邮箱或密码不正确'},400)}
  if(path==='token'){return body.email==='preview-admin@example.invalid'&&body.password===password?json(issue()):json({msg:'请使用预览登录按钮，不要输入真实密码'},400)}
  if(path==='resend')return json({preview:true});
  if(path==='recover'){const member=members.get(String(body.email||'').toLowerCase());if(!member&&body.email!=='preview-admin@example.invalid')return json({preview:true});lastRecovery=issue('aal1',member||null);return json({preview:true,recovery:{access_token:lastRecovery.access_token,refresh_token:lastRecovery.refresh_token,type:'recovery'}})}
  if(!current)return json({msg:'请登录预览账号'},401);
  if(path==='user'&&request.method==='GET')return json(current.member?publicMember(current.member):user());
  if(path==='user'&&request.method==='PUT'){if(typeof body.password!=='string'||body.password.length<12)return json({msg:'密码至少 12 位'},400);if(current.member)current.member.password=body.password;else password=body.password;return json(current.member?publicMember(current.member):user())}
  if(path==='logout'){sessions.delete(raw);return new Response(null,{status:204})}
  if(path==='factors'&&request.method==='POST'){const factor={id:randomUUID(),status:'unverified',factor_type:'totp',friendly_name:body.friendly_name||'预览验证器'};factors.push(factor);return json({...factor,totp:{qr_code:'<svg xmlns="http://www.w3.org/2000/svg" width="160" height="160"><rect width="160" height="160" fill="#edf5ef"/><text x="10" y="80" font-size="14">预览验证码 202020</text></svg>',secret:'PREVIEW-ONLY-NOT-A-REAL-SECRET'}})}
  const match=path.match(/^factors\/([^/]+)(?:\/(challenge|verify))?$/);if(match){const factor=factors.find(f=>f.id===match[1]);if(!factor)return json({msg:'验证方式不存在'},404);if(request.method==='DELETE'){if(factor.status==='verified'&&current.aal!=='aal2')return json({msg:'请先完成双重验证'},403);factors=factors.filter(f=>f.id!==factor.id);return json({id:factor.id})}if(match[2]==='challenge')return json({id:'preview-challenge',expires_at:Math.floor(Date.now()/1000)+300});if(match[2]==='verify'){if(body.code!=='202020')return json({msg:'预览验证码为 202020'},400);factor.status='verified';return json(issue('aal2'))}}
  return json({msg:'预览登录接口不存在'},404);
 }
 return {handle,adminId:userId};
}
