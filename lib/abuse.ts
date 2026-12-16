import { env } from 'cloudflare:workers';
import { db,publicReply } from './operations';
type Window={scope:string;seconds:number;limit:number};
async function opaque(text:string){const secret=(env as unknown as {RATE_LIMIT_SECRET?:string}).RATE_LIMIT_SECRET;if(!secret)throw Error('Rate limiter not configured');const key=await crypto.subtle.importKey('raw',new TextEncoder().encode(secret),{name:'HMAC',hash:'SHA-256'},false,['sign']);const hash=await crypto.subtle.sign('HMAC',key,new TextEncoder().encode(text));return [...new Uint8Array(hash)].map(n=>n.toString(16).padStart(2,'0')).join('')}
export async function rateLimit(request:Request,owner:string,kind:'review'|'dish'|'report'){
 const now=Date.now();const ip=request.headers.get('CF-Connecting-IP');
 const rules:Window[]=kind==='review'?[{scope:owner,seconds:15,limit:1},{scope:owner,seconds:3600,limit:20}]:kind==='dish'?[{scope:owner,seconds:60,limit:1},{scope:owner,seconds:86400,limit:10}]:[{scope:owner,seconds:60,limit:3},{scope:owner,seconds:86400,limit:20}];
 if(ip)rules.push({scope:'ip:'+await opaque(ip),seconds:60,limit:kind==='review'?60:20},{scope:'ip:'+await opaque(ip),seconds:3600,limit:kind==='review'?1000:200});
 for(const rule of rules){const start=Math.floor(now/(rule.seconds*1000))*rule.seconds*1000;const expires=start+rule.seconds*1000;const key=[kind,rule.scope,rule.seconds,start].join(':');const result=await db().prepare('INSERT INTO rate_limits (key,count,expires_at) VALUES (?,1,?) ON CONFLICT(key) DO UPDATE SET count=count+1 WHERE count < ? RETURNING count').bind(key,expires,rule.limit).first();if(!result){const retryAfter=Math.max(1,Math.ceil((expires-now)/1000));return publicReply(request,{error:'提交有些频繁，稍等一会再试。内容已保留。',retryAfter},429)}}
 await db().prepare('DELETE FROM rate_limits WHERE expires_at < ?').bind(now-86400000).run();return null;
}
export function moderationReason(text:string){const links=(text.match(/https?:\/\//gi)||[]).length;if(links>=3)return '包含多个外部链接';if(/(.)\1{19,}/u.test(text))return '大量重复内容';if(/微信|加群|QQ/i.test(text)&&/返利|刷单|赚钱|代刷/.test(text))return '疑似推广广告';return ''}
