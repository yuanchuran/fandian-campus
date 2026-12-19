begin;
set local role service_role;
do $$
declare result jsonb; rid text:='migration-test-review-0000001'; owner text:='migration-test-visitor-00001'; did integer; payload jsonb; before_count integer; backup_key text; integrity_rejected boolean:=false; begin
 select count(*) into before_count from public.reviews;
 result:=public.fandian_api('GET','admin/dishes');assert (result->>'_status')::int=403,'Unauthenticated admin must be rejected';
 payload:=jsonb_build_object('id',rid,'mealId',1,'rating',5,'text','迁移事务测试','_moderation','');
 result:=public.fandian_api('POST','reviews',payload,owner);assert result->'review'->>'status'='visible','Review create';
 assert (select count(*) from public.reviews)=before_count+1,'Review stored';
 result:=public.fandian_api('POST','reviews',payload,owner);assert (result->>'_status')::int=201,'Retry idempotency';
 result:=public.fandian_api('POST','reviews',payload,'another-owner');assert (result->>'_status')::int=409,'ID ownership';
 result:=public.fandian_api('POST','reviews',payload||'{"id":"migration-test-review-0000002"}',owner);assert result->>'duplicate'='true','Duplicate vote suppression';
 result:=public.fandian_api('POST','reviews',payload||'{"id":"migration-test-review-0000003","text":"连续提交"}',owner);assert (result->>'_status')::int=429,'Server-side rate limit';
 result:=public.fandian_api('POST','reviews',payload||'{"id":"migration-test-review-0000004","text":"待审核内容","_moderation":"疑似推广"}','pending-owner');assert result->'review'->>'status'='pending','Moderation routing';
 result:=public.fandian_api('GET','reviews','{}','unrelated-owner');assert not exists(select 1 from jsonb_array_elements(result->'reviews') v where v->>'id'='migration-test-review-0000004'),'Pending must not be public';
 assert not exists(select 1 from jsonb_array_elements(result->'reviews') v where v ? 'author_hash' or v ? 'moderationNote'),'Public privacy';
 result:=public.fandian_api('DELETE','reviews',jsonb_build_object('id',rid),'wrong-owner');assert result->>'removed'='false','Delete ownership';
 payload:=jsonb_build_object('reviewId',rid,'reason','spam','_reportId','migration-test-report');
 result:=public.fandian_api('POST','reports',payload,owner);assert (result->>'_status')::int=400,'Self report rejected';
 result:=public.fandian_api('POST','reports',payload,'report-owner');assert result->>'ok'='true','Report saved';
 result:=public.fandian_api('POST','reports',payload,'report-owner');assert result->>'duplicate'='true','Report idempotency';
 result:=public.fandian_api('GET','admin/reviews','{"status":"reported"}',null,'test-admin');assert exists(select 1 from jsonb_array_elements(result->'reviews') v where v->>'id'=rid and (v->>'report_count')::int=1),'Reported filter';
 result:=public.fandian_api('PATCH','admin/reviews',jsonb_build_object('id',rid,'status','hidden','note','测试隐藏'),null,'test-admin');assert result->>'ok'='true','Hide review';
 result:=public.fandian_api('GET','reviews','{}','unrelated-owner');assert not exists(select 1 from jsonb_array_elements(result->'reviews') v where v->>'id'=rid),'Hidden not public';
 result:=public.fandian_api('PATCH','admin/reviews',jsonb_build_object('id',rid,'status','visible','note','测试恢复'),null,'test-admin');assert result->>'ok'='true','Restore review';
 payload:=jsonb_build_object('id','migration-test-dish-00000001','_identity','migration-test-dish','name','测试菜品','price',12.5,'hall','一食堂','location','1楼99窗口','category','米饭','taste','清淡','role','student','launchedOn','','notes','迁移测试');
 result:=public.fandian_api('POST','dishes',payload,owner);assert result->'dish'->>'status'='pending','Dish starts pending';did:=(result->'dish'->>'id')::int-1000;
 result:=public.fandian_api('GET','dishes','{}','unrelated-owner');assert not exists(select 1 from jsonb_array_elements(result->'dishes') v where (v->>'id')::int=did+1000),'Pending dishes not public';
 result:=public.fandian_api('PATCH','admin/dishes',jsonb_build_object('id',did,'status','approved','note','核对完成'),null,'test-admin');assert result->>'ok'='true','Approve dish';
 result:=public.fandian_api('GET','dishes','{}','unrelated-owner');assert exists(select 1 from jsonb_array_elements(result->'dishes') v where (v->>'id')::int=did+1000 and (v->>'price')::numeric=12.5),'Published dish and cents conversion';
 result:=public.fandian_api('DELETE','dishes',jsonb_build_object('id',did+1000),owner);assert result->>'removed'='false','Cannot withdraw published dish';
 result:=public.fandian_api('POST','admin/backups','{"action":"create"}',null,'test-admin');assert result->'backup' ? 'key','Backup create';
 backup_key:=result->'backup'->>'key';
 result:=public.fandian_api('GET','admin/backups',jsonb_build_object('key',backup_key),null,'test-admin');assert result->'_snapshot'->>'format'='fandian-postgres-backup-v1','Backup readable';
 result:=public.fandian_api('POST','admin/backups',jsonb_build_object('action','verify','key',backup_key),null,'test-admin');assert result ? '_verify','Stored backup integrity';
 update public.backups set snapshot=jsonb_set(snapshot,'{kind}','"corrupted"') where key=backup_key;
 begin
  perform public.fandian_api('POST','admin/backups',jsonb_build_object('action','verify','key',backup_key),null,'test-admin');
 exception when raise_exception then integrity_rejected:=true;end;
 assert integrity_rejected,'Modified stored backup must fail verification';
 assert exists(select 1 from public.audit_log where actor='test-admin'),'Audit trail';
end $$;
rollback;
-- No production or test data is committed by the test transaction.
select 'PASS: ownership, idempotency, rate limits, moderation, reports, dishes, audit and backups' as result;
