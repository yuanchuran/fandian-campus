import { env } from 'cloudflare:workers';
export const SITE_ORIGIN='https://fandian-campus-2026.enthusiasticcrane256.chatgpt.site';
export function db(){if(!env.DB)throw Error('Database unavailable');return env.DB}
export function privateReply(body:unknown,status=200){return Response.json(body,{status,headers:{'Cache-Control':'no-store','X-Content-Type-Options':'nosniff'}})}
export function safeMutation(request:Request){return request.headers.get('Origin')===SITE_ORIGIN}
export async function visitorHash(request:Request){const key=request.headers.get('X-Fandian-Client')||'';if(!/^[a-zA-Z0-9_-]{20,100}$/.test(key))return null;return digest(key)}
export async function digest(text:string){const hash=await crypto.subtle.digest('SHA-256',new TextEncoder().encode(text));return [...new Uint8Array(hash)].map(n=>n.toString(16).padStart(2,'0')).join('')}
export async function audit(actor:string,action:string,target:string,note=''){await db().prepare('INSERT INTO audit_log (id,actor,action,target,note,created_at) VALUES (?,?,?,?,?,?)').bind(crypto.randomUUID(),actor,action,target,note,Date.now()).run()}
export function corsAllowed(origin:string){if([SITE_ORIGIN,'https://luminous-pasca-641fe4.netlify.app','http://127.0.0.1:4173'].includes(origin))return true;try{const u=new URL(origin);return u.protocol==='https:'&&/^[a-z0-9-]+-luminous-pasca-641fe4\.netlify\.app$/.test(u.hostname)}catch{return false}}
export function publicReply(request:Request,body:unknown,status=200){const origin=request.headers.get('Origin')||'';return Response.json(body,{status,headers:{'Cache-Control':'no-store','Vary':'Origin','X-Content-Type-Options':'nosniff','Access-Control-Allow-Methods':'GET,POST,DELETE,OPTIONS','Access-Control-Allow-Headers':'Content-Type,X-Fandian-Client','Access-Control-Expose-Headers':'Retry-After',...(corsAllowed(origin)?{'Access-Control-Allow-Origin':origin}:{}),...(status===429?{'Retry-After':String((body as {retryAfter?:number}).retryAfter||60)}:{})}})}
