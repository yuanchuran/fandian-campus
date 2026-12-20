import {PGlite} from '@electric-sql/pglite';import {openDatabase} from '../preview/database.mjs';import {readFileSync,writeFileSync,mkdtempSync,mkdirSync} from 'node:fs';import {createHash} from 'node:crypto';import {spawnSync} from 'node:child_process';import path from 'node:path';import assert from 'node:assert/strict';
mkdirSync('work',{recursive:true});const folder=mkdtempSync('work/restore-v2-'),source=await openDatabase();let target;
try{
 await source.query("update public.menu_items set notes=$1 where id=1",["保留引号 '、美元 $$ 与中文"]);
 await source.query("insert into public.reviews(id,meal_id,rating,content,author_hash,created_at,status) values ('restore-test-review-000001',1,4,$1,'restore-owner',10,'hidden')",["<b>原始点评 '$$' 不应作为 SQL 执行</b>"]);
 await source.query("select public.fd_member_state('22222222-2222-4222-8222-222222222222','favorite','{\"menuId\":1,\"active\":true}')");
 await source.query("select public.fd_member_state('22222222-2222-4222-8222-222222222222','checkin','{\"hall\":\"first\",\"active\":true}')");
 await source.query("select public.fd_reviews('claim','{}','restore-owner','22222222-2222-4222-8222-222222222222',null)");
 await source.query("select public.fd_reviews('patch',$1,'restore-owner','22222222-2222-4222-8222-222222222222',null)",[{id:'restore-test-review-000001',version:1,rating:4,text:"<b>原始点评 '$$' 不应作为 SQL 执行</b>",tags:['偏油']}]);
 await source.query("insert into public.submission_photos(id,author_hash,object_key,mime,created_at,ready) values ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','photo-owner','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa.webp','image/webp',10,true)");
 await source.exec("insert into public.review_photos(id,user_id,object_key,mime,created_at,ready,review_id) values ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','22222222-2222-4222-8222-222222222222','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb.webp','image/webp',10,true,'restore-test-review-000001');update public.reviews set photo_ids='[\"bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb\"]' where id='restore-test-review-000001';");
 const snapshot=(await source.query('select public.fd_snapshot() as b')).rows[0].b;const checksum=createHash('sha256').update(JSON.stringify(snapshot)).digest('hex'),file=path.join(folder,'backup.json'),output=path.join(folder,'restore.sql');writeFileSync(file,JSON.stringify({...snapshot,checksum}));
 const run=spawnSync(process.execPath,['scripts/restore-supabase-backup.mjs',file,output],{encoding:'utf8'});assert.equal(run.status,0,run.stderr);
 target=new PGlite();await target.exec('create role anon;create role authenticated;create role service_role bypassrls;create schema storage;create table storage.buckets(id text primary key,name text,public boolean);create table storage.objects(bucket_id text,name text,metadata jsonb,primary key(bucket_id,name));');await target.exec(readFileSync('db/supabase-schema.sql','utf8'));await target.exec(readFileSync('db/changes/schema-only.sql','utf8'));await target.exec(readFileSync(output,'utf8'));
 assert.equal((await target.query('select count(*)::int n from public.review_photos')).rows[0].n,1);
 assert.deepEqual((await target.query('select photo_ids from public.reviews')).rows[0].photo_ids,['bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb']);
 assert.equal((await target.query('select count(*)::int n from public.submission_photos')).rows[0].n,1);
 assert.equal((await target.query('select count(*)::int n from public.user_favorites where active')).rows[0].n,1);
 assert.equal((await target.query('select count(*)::int n from public.user_checkins where visited_at is not null')).rows[0].n,1);
 assert.equal((await target.query('select count(*)::int n from public.menu_items')).rows[0].n,12);
 assert.equal((await target.query('select notes from public.menu_items where id=1')).rows[0].notes,"保留引号 '、美元 $$ 与中文");
 assert.equal((await target.query('select status from public.reviews')).rows[0].status,'hidden');
 assert.equal((await target.query('select count(*)::int n from public.review_versions')).rows[0].n,2);
 assert.equal((await target.query('select count(*)::int n from public.review_claims')).rows[0].n,1);
 await assert.rejects(()=>target.exec(readFileSync(output,'utf8')),/empty database/);
 const repeat=spawnSync(process.execPath,['scripts/restore-supabase-backup.mjs',file,output],{encoding:'utf8'});assert.notEqual(repeat.status,0,'Never overwrite existing output');
 const altered=JSON.parse(readFileSync(file));altered.tables.reviews[0].rating=1;writeFileSync(file,JSON.stringify(altered));assert.notEqual(spawnSync(process.execPath,['scripts/restore-supabase-backup.mjs',file,path.join(folder,'bad.sql')]).status,0,'Reject modified backup');
 console.log('PASS: v2 snapshot checksum, actual PostgreSQL restore of catalog/history, literal quoting, empty-target guard, no overwrite and modification rejection.');
}finally{await source.close();if(target)await target.close()}
