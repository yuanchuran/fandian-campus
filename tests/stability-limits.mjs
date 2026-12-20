import assert from 'node:assert/strict';import {openDatabase} from '../preview/database.mjs';import {randomUUID} from 'node:crypto';
const db=await openDatabase(),user='22222222-2222-4222-8222-222222222222';
try{
 await db.exec("insert into public.submission_photos(id,author_hash,ip_hash,object_key,mime,created_at) select gen_random_uuid(),'other-'||g,'campus-ip','past-'||g,'image/webp',floor(extract(epoch from clock_timestamp())*1000)::bigint-7200000 from generate_series(1,100) g;");
 let result=(await db.query("select public.fd_photo('reserve',$1,'new-campus-owner',null,'image/webp','campus-ip') r",[randomUUID()])).rows[0].r;assert(!result._status,'A shared campus IP is not blocked all day by earlier uploads');
 await db.exec("insert into public.submission_photos(id,author_hash,ip_hash,object_key,mime,created_at) select gen_random_uuid(),'busy-'||g,'busy-ip','busy-'||g,'image/webp',floor(extract(epoch from clock_timestamp())*1000)::bigint from generate_series(1,120) g;");
 result=(await db.query("select public.fd_photo('reserve',$1,'new-campus-owner',null,'image/webp','busy-ip') r",[randomUUID()])).rows[0].r;assert.equal(result._status,429);assert(result.error.includes('当前网络'));
 result=(await db.query("select public.fd_review_photo('reserve',$1,$2,null,'image/webp','campus-ip') r",[randomUUID(),user])).rows[0].r;assert(!result._status);
 const usage=(await db.query('select public.fd_photo_usage($1,$2) r',['new-campus-owner',user])).rows[0].r;assert.deepEqual(usage.submission,{used:1,limit:12});assert.deepEqual(usage.review,{used:1,limit:30});
 await db.exec("insert into storage.objects values('review-photos','x.webp','{\"size\":1024}'),('fandian-backups','x.json.gz','{\"size\":512}')");const storage=(await db.query('select public.fd_storage_usage() r')).rows[0].r;assert.equal(storage.bytes,1536);assert.equal(storage.buckets.length,2);
 const locked=(await db.query("select has_function_privilege('anon','public.fd_photo_usage(text,uuid)','EXECUTE') a,has_function_privilege('authenticated','public.fd_storage_usage()','EXECUTE') b")).rows[0];assert(!locked.a&&!locked.b);
 console.log('PASS: account-first upload usage, bounded shared-campus-IP burst protection, storage totals and private RPC grants.');
}finally{await db.close()}
