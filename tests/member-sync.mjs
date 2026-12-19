import {openDatabase} from '../preview/database.mjs';import assert from 'node:assert/strict';
const db=await openDatabase(),a='22222222-2222-4222-8222-222222222222',b='33333333-3333-4333-8333-333333333333';
const call=async(user,action,body={})=>(await db.query('select public.fd_member_state($1,$2,$3) s',[user,action,body])).rows[0].s;
try{
 assert.equal((await call(null,'get'))._status,401);
 let s=await call(a,'favorite',{menuId:1,active:true});assert.deepEqual(s.favorites,[1]);assert.deepEqual((await call(b,'get')).favorites,[]);
 await call(a,'favorite',{menuId:2,active:true});await call(a,'favorite',{menuId:1,active:false});s=await call(a,'get');assert.deepEqual(s.favorites,[2]);
 s=await call(a,'checkin',{hall:'first',active:true});const first=s.checkins.first;assert(first>0);s=await call(a,'checkin',{hall:'first',active:true});assert.equal(s.checkins.first,first,'Retry preserves original check-in time');
 await call(a,'checkin',{hall:'first',active:false});
 s=await call(a,'merge',{favorites:[1,3,999999999,'bad'],checkins:{first:10,second:20,third:Date.now()+999999999}});
 assert.deepEqual(s.favorites,[2,3],'Merge does not resurrect tombstoned favorite');assert.deepEqual(s.checkins,{second:20},'Merge respects removed check-in and excludes future dates');
 assert.deepEqual((await call(b,'get')).checkins,{});
 assert.equal((await call(a,'favorite',{menuId:'1',active:true}))._status,400);
 assert.equal((await call(a,'checkin',{hall:'unknown',active:true}))._status,400);
 assert.equal((await call(a,'favorite',{menuId:99999999,active:true}))._status,404);
 const snapshot=(await db.query('select public.fd_snapshot() b')).rows[0].b;assert(snapshot.tables.user_favorites.length>=3);assert(snapshot.tables.user_checkins.length===2);
 for(const role of ['anon','authenticated']){
  for(const t of ['user_favorites','user_checkins'])assert.equal((await db.query('select has_table_privilege($1,$2,\'SELECT\') v',[role,'public.'+t])).rows[0].v,false);
  assert.equal((await db.query("select has_function_privilege($1,'public.fd_member_state(uuid,text,jsonb)','EXECUTE') v",[role])).rows[0].v,false);
 }
 assert.equal((await db.query("select count(*)::int n from pg_class where relname in ('user_favorites','user_checkins') and relrowsecurity")).rows[0].n,2);
 console.log('PASS: per-account favorites/check-ins, item mutations, idempotency, merge tombstones, dates/inputs, private RLS/RPC grants and backup inclusion.');
}finally{await db.close()}
