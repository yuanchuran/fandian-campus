// Print reviewed SQL for the migration operator. Never commit the input or output.
import {readFileSync} from 'node:fs';
import {createHash} from 'node:crypto';
import assert from 'node:assert/strict';
const file=process.argv[2];assert(file,'Usage: node scripts/import-d1-supabase.mjs private-export.json');
const raw=readFileSync(file==='-'?0:file),s=JSON.parse(raw);
assert(s.format==='fandian-d1-export-v1'&&s.complete===true,'A complete D1 export is required');
const fields={reviews:['id','meal_id','rating','content','author_hash','created_at','status','moderation_note','moderated_at','moderated_by'],dishes:['id','request_id','identity_key','name','price_cents','hall','location','category','taste','role','launched_on','notes','author_hash','created_at','status','review_note','reviewed_at','reviewed_by'],reports:['id','review_id','author_hash','reason','created_at'],audit_log:['id','actor','action','target','note','created_at']};
const defaults={reviews:{status:'visible',moderation_note:'',moderated_at:null,moderated_by:null},dishes:{status:'pending',review_note:'',reviewed_at:null,reviewed_by:null}};
const literal=v=>v===null?'NULL':typeof v==='number'?(assert(Number.isSafeInteger(v),'Unsafe numeric value'),String(v)):"'"+String(v).replaceAll("'","''")+"'";
const sql=['begin;'];const counts={};
for(const table of ['dishes','reviews','reports','audit_log']){
 const source=s.tables[table];if(source===undefined)continue;assert(Array.isArray(source));counts[table]=source.length;
 for(const row of source){const normalized={...defaults[table],...row};const keys=fields[table].filter(k=>k in normalized);assert(keys.length===fields[table].length,'Missing field in '+table);assert(Object.keys(row).every(k=>fields[table].includes(k)),'Unknown source columns must be reviewed');
 sql.push('insert into public.'+table+' ('+keys.join(',')+') values ('+keys.map(k=>literal(normalized[k])).join(',')+') on conflict(id) do nothing;');
 // Compare imported fields too, not just counts. Refuse to overwrite divergent data.
 const predicate=keys.map(k=>k+' is not distinct from '+literal(normalized[k])).join(' and ');
 sql.push('do $$ begin if not exists(select 1 from public.'+table+' where '+predicate+") then raise exception 'Imported row differs: "+table+"';end if;end $$;");
 }
}
if((s.tables.dishes||[]).length)sql.push("select setval(pg_get_serial_sequence('public.dishes','id'),greatest(coalesce((select max(id) from public.dishes),1),1),exists(select 1 from public.dishes));");
sql.push("insert into public.migration_receipts(source,checksum,counts) values ("+literal(s.sourceProject)+','+literal(createHash('sha256').update(raw).digest('hex'))+','+literal(JSON.stringify(counts))+"::jsonb) on conflict(source) do update set checksum=excluded.checksum,counts=excluded.counts,imported_at=now();");
sql.push('commit;');console.log(sql.join('\n'));
