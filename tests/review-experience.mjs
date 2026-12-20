import {openDatabase} from '../preview/database.mjs';import assert from 'node:assert/strict';
const db=await openDatabase(),a='22222222-2222-4222-8222-222222222222',b='33333333-3333-4333-8333-333333333333',owner='legacy-device-owner';
const call=async(action,body={},user=a,device=owner)=>(await db.query('select public.fd_reviews($1,$2,$3,$4,null) r',[action,body,device,user])).rows[0].r;
try{
 const old={id:'legacy-review-for-preview-001',meal_id:1,rating:4,content:'旧点评原文',author_hash:owner,created_at:10,status:'visible'};
 await db.query('insert into public.reviews(id,meal_id,rating,content,author_hash,created_at,status) values($1,$2,$3,$4,$5,$6,$7)',Object.values(old));
 const anon=await call('get',{mealId:1},null);assert.equal(anon.reviews[0].text,old.content);assert.equal(anon.reviews[0].mine,true);assert.equal(anon.reviews[0].accountBound,false);assert(!('user_id'in anon.reviews[0]));assert(!('author_hash'in anon.reviews[0]));
 assert.equal((await call('post',{id:'new-review-unauthenticated-01',mealId:2,rating:5,text:'',tags:[]},null))._status,401);
 assert.equal((await call('patch',{id:old.id,version:1,rating:1,text:'越权',tags:[]},b))._status,403);
 assert.equal((await call('claim')).claimed,1);assert.equal((await call('claim')).claimed,0);assert.equal((await call('claim',{},b))._status,409);
 const actual=(await db.query('select * from public.reviews where id=$1',[old.id])).rows[0];for(const [k,v]of Object.entries(old))assert.equal(actual[k],v,'Retain original '+k);
 assert.equal((await call('get',{view:'mine'},a,'another-device')).mine[0].id,old.id);assert.equal((await call('get',{view:'mine'},b,owner)).mine.length,0,'Bound rows are not owned by another account on same browser');
 let edited=(await call('patch',{id:old.id,version:1,rating:2,text:'修改后的感受',tags:['偏油','偏咸']})).review;assert.equal(edited.version,2);assert.equal(edited.createdAt,10);assert.equal(edited.text,'修改后的感受');assert.equal((await db.query('select count(*)::int n from public.review_versions')).rows[0].n,2,'Claim and edit archives');
 assert.equal((await call('patch',{id:old.id,version:1,rating:5,text:'过期覆盖',tags:[]}))._status,409);
 assert.equal((await call('post',{id:'duplicate-meal-review-000001',mealId:1,rating:5,text:'',tags:[]}))._status,409);
 const posted=(await call('post',{id:'new-account-review-00000001',mealId:2,rating:5,text:'',tags:['分量足']})).review;assert.equal(posted.rating,5);assert.deepEqual(posted.tags,['分量足']);assert.equal((await call('post',{id:posted.id,mealId:2,rating:5,text:'',tags:['分量足']})).review.id,posted.id);
 assert.equal((await call('post',{id:posted.id,mealId:2,rating:1,text:'不同的重试内容',tags:[]}))._status,409);
 let bad=await call('get',{mealId:1,rating:'bad'});assert.equal(bad.reviews.length,1);assert.equal(bad.counts.bad,1);assert.equal((await call('get',{mealId:1,rating:'good'})).reviews.length,0);assert.equal((await call('get',{mealId:1,tag:'偏油'})).total,1);
 assert.equal((await call('patch',{id:old.id,version:2,rating:5,text:'',tags:['bad-tag']}))._status,400);
 await db.query("update public.reviews set status='hidden',moderation_note='管理员隐藏' where id=$1",[old.id]);edited=(await call('patch',{id:old.id,version:2,rating:5,text:'仍需审核',tags:[]})).review;assert.equal(edited.status,'hidden');assert.equal(edited.moderationNote,'管理员隐藏');assert.equal((await call('get',{mealId:1},b)).total,0);
 assert.equal((await call('delete',{id:old.id},null))._status,405);
 // Claiming multiple historic reviews keeps all rows, but counts one latest visible rating.
 await db.query("insert into public.reviews(id,meal_id,rating,content,author_hash,created_at,user_id) values('history-review-000000001',2,1,'历史','other-device',1,$1)",[a]);
 const stats=(await db.query('select public.fd_stats() s')).rows[0].s;assert.equal(stats.find(x=>x.meal_id===2).count,1);assert.equal(stats.find(x=>x.meal_id===2).rating_sum,5);
 const history=await call('get',{mealId:2});assert.equal(history.total,2);assert(history.reviews.find(x=>x.id==='history-review-000000001').isHistory);
 for(let i=0;i<24;i++)await db.query('insert into public.reviews(id,meal_id,rating,content,author_hash,created_at) values($1,3,3,$2,$3,$4)',['pagination-review-number-'+String(i).padStart(3,'0'),'分页'+i,'guest'+i,i+100]);
 const page1=await call('get',{mealId:3}),page2=await call('get',{mealId:3,offset:20});assert.equal(page1.reviews.length,20);assert.equal(page2.reviews.length,4);assert.equal(new Set([...page1.reviews,...page2.reviews].map(x=>x.id)).size,24);
 const snapshot=(await db.query('select public.fd_snapshot() s')).rows[0].s;assert(snapshot.tables.review_versions.length>=3);assert.equal(snapshot.tables.review_claims.length,1);
 for(const role of ['anon','authenticated']){assert.equal((await db.query("select has_function_privilege($1,'public.fd_reviews(text,jsonb,text,uuid,text)','EXECUTE') v",[role])).rows[0].v,false);for(const table of ['review_claims','review_versions'])assert.equal((await db.query("select has_table_privilege($1,$2,'SELECT') v",[role,'public.'+table])).rows[0].v,false)}
 console.log('PASS: legacy preservation, ownership claim and anti-theft, account cross-device reads, edits/archive/version conflicts, hidden-state retention, filters/pagination, unique score, backup and private permissions.');
}finally{await db.close()}
