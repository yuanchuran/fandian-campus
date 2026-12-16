import { env } from 'cloudflare:workers';
import { db,digest } from './operations';
export const BACKUP_PREFIX='fandian-backups/';
function bucket(){if(!env.BUCKET)throw Error('Backup storage unavailable');return env.BUCKET}
type Table={name:string;sql:string;type:'table'|'index'};
export type Backup={format:'fandian-backup-v1';createdAt:string;kind:string;schema:Table[];tables:Record<string,Record<string,unknown>[]>;checksum:string};
export async function createBackup(kind='manual'){
 const schema=await db().prepare("SELECT name,sql,type FROM sqlite_master WHERE type IN ('table','index') AND sql IS NOT NULL AND name NOT LIKE 'sqlite_%' AND name NOT LIKE '_cf_%' ORDER BY name").all<Table>();
 const tables=schema.results.filter(t=>t.type==='table'&&/^[a-zA-Z_][a-zA-Z0-9_]*$/.test(t.name));
 const contents=await db().batch(tables.map(t=>db().prepare('SELECT * FROM "'+t.name+'"')));
 const rows=Object.fromEntries(tables.map((t,i)=>[t.name,t.name==='backup_runs'||t.name==='rate_limits'?[]:contents[i].results]));
 const body={format:'fandian-backup-v1' as const,createdAt:new Date().toISOString(),kind,schema:schema.results,tables:rows};const checksum=await digest(JSON.stringify(body));const snapshot={...body,checksum};
 const key=BACKUP_PREFIX+body.createdAt.replace(/[:.]/g,'-')+'-'+crypto.randomUUID()+'.json';
 await bucket().put(key,JSON.stringify(snapshot),{httpMetadata:{contentType:'application/json'},customMetadata:{createdAt:body.createdAt,kind,checksum,reviews:String(rows.reviews?.length||0),dishes:String(rows.dishes?.length||0)}});
 // Retain the newest 100 snapshots. Backups never have a public object URL.
 const all=await bucket().list({prefix:BACKUP_PREFIX,limit:1000});const old=all.objects.sort((a,b)=>b.key.localeCompare(a.key)).slice(100);if(old.length)await bucket().delete(old.map(o=>o.key));
 return{key,createdAt:body.createdAt,checksum,reviews:rows.reviews?.length||0,dishes:rows.dishes?.length||0};
}
export async function listBackups(){const result=await bucket().list({prefix:BACKUP_PREFIX,limit:1000,include:['customMetadata']} as R2ListOptions & {include:string[]});return result.objects.sort((a,b)=>b.key.localeCompare(a.key)).map(o=>({key:o.key,size:o.size,createdAt:o.customMetadata?.createdAt||o.uploaded.toISOString(),kind:o.customMetadata?.kind||'manual',reviews:Number(o.customMetadata?.reviews||0),dishes:Number(o.customMetadata?.dishes||0)}))}
export async function readBackup(key:string){if(!key.startsWith(BACKUP_PREFIX)||!/^fandian-backups\/[a-zA-Z0-9.-]+\.json$/.test(key))throw Error('备份编号不正确');const result=await bucket().get(key);if(!result)throw Error('备份不存在');const snapshot=await result.json<Backup>();const{checksum,...body}=snapshot;if(snapshot.format!=='fandian-backup-v1'||await digest(JSON.stringify(body))!==checksum)throw Error('备份校验失败');return snapshot}
export async function dailyBackup(){const day=new Intl.DateTimeFormat('en-CA',{timeZone:'Asia/Shanghai'}).format(new Date());const now=Date.now();const id='daily:'+day;const lock=await db().prepare("INSERT INTO backup_runs (id,status,lease_at,error) VALUES (?,'running',?,'') ON CONFLICT(id) DO UPDATE SET status='running',lease_at=excluded.lease_at,error='' WHERE status='failed' OR (status='running' AND lease_at<?) RETURNING id").bind(id,now,now-300000).first();if(!lock)return;try{const saved=await createBackup('daily');await db().prepare("UPDATE backup_runs SET status='succeeded',object_key=? WHERE id=?").bind(saved.key,id).run()}catch(error){await db().prepare("UPDATE backup_runs SET status='failed',error=? WHERE id=?").bind(error instanceof Error?error.message:'备份失败',id).run();throw error}}
