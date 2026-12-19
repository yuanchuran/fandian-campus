// Prepare SQL for a NEW, EMPTY Supabase database. Does not connect to production.
import {readFileSync,writeFileSync} from 'node:fs';
import {createHash} from 'node:crypto';
import {spawnSync} from 'node:child_process';
import path from 'node:path';
const [input,output]=process.argv.slice(2);if(!input||!output)throw Error('Usage: node scripts/restore-supabase-backup.mjs backup.json new-database.sql');
const snapshot=JSON.parse(readFileSync(input,'utf8'));const {checksum,...body}=snapshot;
if(body.format!=='fandian-postgres-backup-v1'||createHash('sha256').update(JSON.stringify(body)).digest('hex')!==checksum)throw Error('Backup integrity check failed');
const converted={format:'fandian-d1-export-v1',complete:true,sourceProject:'restore:'+checksum,tables:body.tables};
// Feed through file descriptor 0. No data temp files.
const result=spawnSync(process.execPath,[path.join(import.meta.dirname,'import-d1-supabase.mjs'),'-'],{input:JSON.stringify(converted),encoding:'utf8'});
if(result.status!==0)throw Error(result.stderr);
const guard="do $$ begin if exists(select 1 from public.reviews) or exists(select 1 from public.dishes) or exists(select 1 from public.reports) or exists(select 1 from public.audit_log) then raise exception 'Restore requires an empty database';end if;end $$;\n";
const sql=result.stdout.replace('begin;','begin;\n'+guard);
writeFileSync(output,sql,{flag:'wx',mode:0o600});
console.log('Checksum verified; wrote SQL for a new empty database. Apply db/supabase-schema.sql there first.');
