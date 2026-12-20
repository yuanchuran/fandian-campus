import {PGlite} from '@electric-sql/pglite';
import {readFileSync,existsSync,mkdirSync} from 'node:fs';
import path from 'node:path';
const root=path.resolve(import.meta.dirname,'..');
export async function openDatabase(directory){
 if(directory)mkdirSync(directory,{recursive:true,mode:0o700});
 const db=new PGlite(directory?path.join(directory,'postgres'):undefined);
 const exists=(await db.query("select to_regclass('public.menu_items') is not null as ready")).rows[0].ready;
 if(!exists){
  await db.exec('create role anon;create role authenticated;create role service_role bypassrls;create schema storage;create table storage.buckets(id text primary key,name text,public boolean);create table storage.objects(bucket_id text,name text,metadata jsonb,primary key(bucket_id,name));');
  await db.exec(readFileSync(path.join(root,'db/supabase-schema.sql'),'utf8'));
  const source=directory&&existsSync(path.join(directory,'source.json'))?JSON.parse(readFileSync(path.join(directory,'source.json'),'utf8')):{reviews:[],dishes:[],reports:[],audit_log:[]};
  for(const table of ['dishes','reviews','reports','audit_log'])for(const row of source[table]||[]){const names=Object.keys(row);await db.query(`insert into public.${table} (${names.map(x=>'"'+x+'"').join(',')}) values (${names.map((_,i)=>'$'+(i+1)).join(',')})`,names.map(n=>row[n]))}
  await db.exec(readFileSync(path.join(root,'db/changes/release-candidate.sql'),'utf8'));
  await db.exec("select setval(pg_get_serial_sequence('public.dishes','id'),greatest(coalesce((select max(id) from public.dishes),0)+1,1),false);insert into public.admin_accounts(email,user_id,require_mfa) values ('preview-admin@example.invalid','11111111-1111-4111-8111-111111111111',"+(process.env.FANDIAN_PREVIEW_REQUIRE_MFA==='1'?'true':'false')+");");
 }
 await db.exec("create table if not exists storage.objects(bucket_id text,name text,metadata jsonb,primary key(bucket_id,name));");
 await db.exec(readFileSync(path.join(root,'db/changes/member-sync.sql'),'utf8'));
 await db.exec(readFileSync(path.join(root,'db/changes/review-experience.sql'),'utf8'));
 await db.exec(readFileSync(path.join(root,'db/changes/submission-photos.sql'),'utf8'));
 await db.exec(readFileSync(path.join(root,'db/changes/review-photos.sql'),'utf8'));
 await db.exec(readFileSync(path.join(root,'db/changes/stability-and-recovery.sql'),'utf8'));
 return db;
}
