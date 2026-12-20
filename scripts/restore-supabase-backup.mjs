// Generate reviewed SQL for a NEW EMPTY database. Never connects to production.
import {readFileSync,writeFileSync} from 'node:fs';import {createHash} from 'node:crypto';import {spawnSync} from 'node:child_process';import path from 'node:path';
const [input,output]=process.argv.slice(2);if(!input||!output)throw Error('Usage: node scripts/restore-supabase-backup.mjs backup.json new-database.sql');
const snapshot=JSON.parse(readFileSync(input,'utf8')), {checksum,...body}=snapshot;
if(!['fandian-postgres-backup-v1','fandian-postgres-backup-v2'].includes(body.format)||createHash('sha256').update(JSON.stringify(body)).digest('hex')!==checksum)throw Error('Backup integrity check failed');
let sql;
if(body.format==='fandian-postgres-backup-v1'){
 const converted={format:'fandian-d1-export-v1',complete:true,sourceProject:'restore:'+checksum,tables:body.tables};const r=spawnSync(process.execPath,[path.join(import.meta.dirname,'import-d1-supabase.mjs'),'-'],{input:JSON.stringify(converted),encoding:'utf8'});if(r.status!==0)throw Error(r.stderr);sql=r.stdout;
}else{
 const fields={dishes:['id','request_id','identity_key','name','price_cents','hall','location','category','taste','role','launched_on','notes','author_hash','created_at','status','review_note','reviewed_at','reviewed_by'],menu_items:['id','identity_key','source_dish_id','name','price_cents','hall','location','category','taste','tags','photo_path','notes','launched_on','walk_minutes','walk_verified','hours','hours_verified','available','version','updated_at'],reviews:['id','meal_id','rating','content','author_hash','created_at','status','moderation_note','moderated_at','moderated_by','user_id','tags','version','updated_at'],reports:['id','review_id','author_hash','reason','created_at'],audit_log:['id','actor','action','target','note','created_at','before_data']};
 for(const [t,cols] of Object.entries({submission_photos:['id','author_hash','ip_hash','object_key','mime','created_at','ready','dish_id'],user_favorites:['user_id','menu_id','active','updated_at'],user_checkins:['user_id','hall_key','visited_at','updated_at'],review_claims:['author_hash','user_id','claimed_at'],review_versions:['id','review_id','actor','action','before_data','created_at']}))if(body.tables?.[t]!==undefined)fields[t]=cols;
 const literal=v=>v===null?'NULL':typeof v==='boolean'?String(v):typeof v==='number'?(Number.isSafeInteger(v)?String(v):(()=>{throw Error('Unsafe number in backup')})()):typeof v==='object'?"'"+JSON.stringify(v).replaceAll("'","''")+"'::jsonb":"'"+String(v).replaceAll("'","''")+"'";
 const parts=['begin;'];for(const table of Object.keys(fields)){const rows=body.tables?.[table];if(!Array.isArray(rows))throw Error('Missing backup table '+table);for(const row of rows){const keys=Object.keys(row);if(keys.some(k=>!fields[table].includes(k)))throw Error('Unknown backup column in '+table);parts.push('insert into public.'+table+' ('+keys.join(',')+') values ('+keys.map(k=>literal(row[k])).join(',')+');')}}
 parts.push("select setval(pg_get_serial_sequence('public.dishes','id'),greatest(coalesce((select max(id) from public.dishes),0)+1,1),false);",'commit;');sql=parts.join('\n');
}
const tables=['reviews','dishes','reports','audit_log',...(body.format.endsWith('v2')?['menu_items','user_favorites','user_checkins','review_claims','review_versions',...(body.tables?.submission_photos?['submission_photos']:[])]:[])];
const guard='do $$ begin if '+tables.map(t=>'exists(select 1 from public.'+t+')').join(' or ')+" then raise exception 'Restore requires an empty database';end if;end $$;\n";
writeFileSync(output,sql.replace('begin;',()=> 'begin;\n'+guard),{flag:'wx',mode:0o600});
console.log('Checksum verified. Wrote SQL for a new empty database. Review schema prerequisites before applying.');
