import {openDatabase} from '../preview/database.mjs';import assert from 'node:assert/strict';import {randomUUID} from 'node:crypto';
const db=await openDatabase();const owner='photo-security-owner',actor='preview-admin';
const photo=async(action,id,who=owner,mime=null,ip='test-ip')=>(await db.query('select public.fd_photo($1,$2,$3,null,$4,$5) r',[action,id,who,mime,ip])).rows[0].r;
const submission=async(method,path,body={},who=owner,admin=null)=>(await db.query('select public.fd_submission_api($1,$2,$3,$4,$5,null) r',[method,path,body,who,admin])).rows[0].r;
try{
 const id=randomUUID();assert(!(await photo('reserve',id,owner,'image/jpeg'))._status);await photo('ready',id);assert.equal((await photo('get',id,'foreign'))._status,404);
 const payload={id:randomUUID(),name:'权限测试菜品',price:10,hall:'一食堂',location:'8楼',category:'米饭',taste:'清淡',role:'student',notes:'',_identity:'unique-security-dish',photoIds:[id]};
 const response=await submission('POST','dishes',payload);assert.equal(response._status,201);const did=response.dish.id-1000;
 assert.equal((await submission('POST','dishes',payload)).dish.id,response.dish.id,'Same request retry retains the original submission and image');
 assert.equal((await submission('PATCH','admin/dishes',{id:did,status:'approved',note:'',coverPhotoId:id}))._status,403);
 assert.equal((await submission('PATCH','admin/dishes',{id:did,status:'approved',note:''},null,actor))._status,400);
 assert.equal((await submission('PATCH','admin/dishes',{id:did,status:'approved',note:'',coverPhotoId:randomUUID()},null,actor))._status,400);
 assert((await submission('PATCH','admin/dishes',{id:did,status:'approved',note:'',coverPhotoId:id},null,actor)).ok);
 assert.equal((await submission('PATCH','admin/dishes',{id:did,status:'rejected',note:'过期操作'},null,actor))._status,409,'A second moderation cannot rewrite a published submission');
 assert(!(await photo('published',id,null))._status);assert.equal((await photo('remove',id))._status,409);
 await db.query('update public.menu_items set available=false where source_dish_id=$1',[did]);assert.equal((await photo('published',id,null))._status,404,'Downlisted covers are no longer public');
 const expired=randomUUID();await photo('reserve',expired,owner,'image/webp');await photo('ready',expired);await db.query('update public.submission_photos set created_at=0 where id=$1',[expired]);
 const before=(await db.query('select count(*)::int n from public.dishes')).rows[0].n;
 assert.equal((await submission('POST','dishes',{...payload,id:randomUUID(),_identity:'expired-dish',photoIds:[expired]}))._status,400);assert.equal((await db.query('select count(*)::int n from public.dishes')).rows[0].n,before,'Invalid images cannot create an image-less submission');
 assert((await photo('expired',null)).photos.some(p=>p.id===expired));assert((await photo('purge',expired)).ok);assert.equal((await photo('purge',id))._status,409,'Cleanup never deletes submitted photos');
 for(let i=0;i<11;i++){const uid=randomUUID();assert(!(await photo('reserve',uid,owner,'image/png'))._status);await photo('remove',uid)}
 assert.equal((await photo('reserve',randomUUID(),owner,'image/png'))._status,429,'Removing files does not reset upload quota');
 const flags=(await db.query("select relrowsecurity,has_table_privilege('anon','public.submission_photos','SELECT') anon,has_table_privilege('authenticated','public.submission_photos','INSERT') member from pg_class where oid='public.submission_photos'::regclass")).rows[0];assert(flags.relrowsecurity&&!flags.anon&&!flags.member);
 const privileges=(await db.query("select count(*)::int n from pg_proc p join pg_namespace ns on ns.oid=p.pronamespace where ns.nspname='public' and p.proname in ('fd_photo','fd_submission_images','fd_submission_api') and (p.prosecdef or has_function_privilege('anon',p.oid,'EXECUTE') or has_function_privilege('authenticated',p.oid,'EXECUTE'))")).rows[0].n;assert.equal(privileges,0);
 assert.equal((await db.query("select public from storage.buckets where id='submission-photos'")).rows[0].public,false);
 console.log('PASS: submission photo ownership, retry, required/foreign covers, stale moderation, downlisting, expired drafts, quota, cleanup, RLS and RPC access.');
}finally{await db.close()}
