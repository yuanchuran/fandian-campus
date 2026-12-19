-- Preview candidate. Never apply to production until the owner approves release.
create table public.menu_items (
 id integer primary key,identity_key text not null unique,source_dish_id integer unique references public.dishes(id),
 name text not null,price_cents integer not null check(price_cents between 0 and 1000000),
 hall text not null,location text not null,category text not null,taste text not null,
 tags jsonb not null default '[]',photo_path text,notes text not null default '',launched_on text,
 walk_minutes jsonb not null default '[null,null,null,null]',walk_verified boolean not null default false,
 hours jsonb not null default '[["11:00","13:30"],["17:00","19:30"]]',hours_verified boolean not null default false,
 available boolean not null default true,version integer not null default 1,
 updated_at bigint not null default (extract(epoch from clock_timestamp())*1000)::bigint
);
create table public.queue_reports (
 id text primary key,menu_id integer not null references public.menu_items(id),author_hash text not null,
 minutes integer not null check(minutes between 0 and 120),created_at bigint not null,
 unique(menu_id,author_hash)
);
create index queue_reports_recent on public.queue_reports(created_at,menu_id);
create table public.backup_jobs(key text primary key,state text not null default 'pending',attempts integer not null default 0,lease_at bigint,next_attempt_at bigint not null default 0,error text);
alter table public.audit_log add column before_data jsonb;
alter table public.admin_accounts add column require_mfa boolean not null default true;
alter table public.backups alter column snapshot drop not null;
alter table public.backups add column object_key text unique;
alter table public.backups add column size_bytes bigint;
alter table public.backups add column reviews_count integer;
alter table public.backups add column dishes_count integer;
alter table public.backups add column menu_count integer;
alter table public.backups add column photo_keys jsonb not null default '[]';
alter table public.backups add constraint backups_payload check (snapshot is not null or object_key is not null);
do $$declare t text;begin foreach t in array array['menu_items','queue_reports','backup_jobs'] loop
 execute format('alter table public.%I enable row level security',t);
 execute format('revoke all on public.%I from anon,authenticated',t);
 execute format('grant all on public.%I to service_role',t);
end loop;end $$;
-- Safe, exact cleanup: preserve the historic functional test, exclude from public ratings.
insert into public.audit_log(actor,action,target,note,created_at,before_data)
select 'system:operations-upgrade','hide-test-review',id,'历史功能测试记录，保留但不公开',floor(extract(epoch from now())*1000)::bigint,to_jsonb(r)
from public.reviews r where id='fada6ebb-0637-41a0-96dd-f2cdeaa4d754' and content='共享点评功能测试' and status='visible';
update public.reviews set status='hidden',moderation_note='历史功能测试记录，保留但不公开'
where id='fada6ebb-0637-41a0-96dd-f2cdeaa4d754' and content='共享点评功能测试';

create or replace function public.fd_review(r public.reviews,owner text) returns jsonb
language sql stable security invoker set search_path='' as $$
 select jsonb_build_object('id',r.id,'mealId',r.meal_id,'rating',r.rating,'text',r.content,'createdAt',r.created_at,'status',r.status,'mine',coalesce(owner=r.author_hash,false),
 'mealName',(select name from public.menu_items where id=r.meal_id),'mealHall',(select hall from public.menu_items where id=r.meal_id),'mealLocation',(select location from public.menu_items where id=r.meal_id))
 ||case when owner=r.author_hash then jsonb_build_object('moderationNote',r.moderation_note) else '{}'::jsonb end
$$;
create function public.fd_stats() returns jsonb language sql stable security invoker set search_path='' as $$
 select coalesce(jsonb_agg(to_jsonb(s) order by s.meal_id),'[]') from (
  select meal_id,count(*) as count,sum(rating) as rating_sum from (
   select r.*,row_number() over(partition by r.meal_id,r.author_hash order by r.created_at desc,r.id desc) rn
   from public.reviews r join public.menu_items m on m.id=r.meal_id and m.available where r.status='visible'
  ) latest where rn=1 group by meal_id
 ) s
$$;
create function public.fd_menu(m public.menu_items) returns jsonb language sql stable security invoker set search_path='' as $$
 select jsonb_build_object('id',m.id,'name',m.name,'price',m.price_cents/100.0,'hall',m.hall,'location',m.location,
 'category',m.category,'taste',m.taste,'tags',m.tags,'photoPath',m.photo_path,'notes',m.notes,
 'launchedOn',m.launched_on,'walkMinutes',m.walk_minutes,'walkVerified',m.walk_verified,
 'hours',m.hours,'hoursVerified',m.hours_verified,'createdAt',m.updated_at,'status','approved',
 'role',case when m.source_dish_id is null then 'editor' else (select d.role from public.dishes d where d.id=m.source_dish_id) end)
$$;
create function public.fd_snapshot() returns jsonb language sql stable security invoker set search_path='' as $$
 select jsonb_build_object('format','fandian-postgres-backup-v2','createdAt',now(),'tables',jsonb_build_object(
 'menu_items',coalesce((select jsonb_agg(to_jsonb(t) order by id) from public.menu_items t),'[]'),
 'reviews',coalesce((select jsonb_agg(to_jsonb(t) order by id) from public.reviews t),'[]'),
 'dishes',coalesce((select jsonb_agg(to_jsonb(t) order by id) from public.dishes t),'[]'),
 'reports',coalesce((select jsonb_agg(to_jsonb(t) order by id) from public.reports t),'[]'),
 'audit_log',coalesce((select jsonb_agg(to_jsonb(t) order by created_at,id) from public.audit_log t),'[]')))
$$;
create function public.fd_claim_backup() returns text language plpgsql security invoker set search_path='' as $$
declare k text;ms bigint:=floor(extract(epoch from clock_timestamp())*1000)::bigint;begin
 perform pg_advisory_xact_lock(73021951);
 if exists(select 1 from public.backup_jobs where state='running' and lease_at>=ms-600000) then return null;end if;
 select key into k from public.backup_jobs where (state='pending' and next_attempt_at<=ms) or(state='running' and lease_at<ms-600000) order by key for update skip locked limit 1;
 if k is null then return null;end if;
 update public.backup_jobs set state='running',lease_at=ms,attempts=attempts+1 where key=k;
 return k;
end $$;
create or replace function public.fandian_api(p_method text,p_path text,p_body jsonb default '{}',p_owner text default null,p_actor text default null,p_ip text default null)
returns jsonb language plpgsql security invoker set search_path='' as $$
#variable_conflict use_column
declare result jsonb; rows_json jsonb; m public.menu_items; d public.dishes; ms bigint:=floor(extract(epoch from clock_timestamp())*1000)::bigint;retry integer;begin
 if p_path like 'admin/%' and p_actor is null then return jsonb_build_object('_status',403,'error','无管理权限');end if;
 if p_method='GET' and p_path='reviews' and p_body->>'view'='mine' then
  return jsonb_build_object('mine',(select coalesce(jsonb_agg(public.fd_review(t,p_owner)),'[]') from(select * from public.reviews where author_hash=p_owner order by created_at desc,id desc limit 500)t));
 end if;
 if p_method='GET' and p_path='review-stats' then return jsonb_build_object('stats',public.fd_stats());end if;
 if p_method='GET' and p_path='dishes' then
  result:=public.fandian_core('GET','dishes',p_body,p_owner,p_actor,p_ip);
  return result||jsonb_build_object('dishes',(select coalesce(jsonb_agg(public.fd_menu(t) order by t.id),'[]') from public.menu_items t where t.available));
 end if;
 if p_path='dishes' and p_method='POST' and exists(select 1 from public.menu_items where identity_key=p_body->>'_identity') then return jsonb_build_object('_status',409,'error','这道菜已收录，可在网站中搜索查看');end if;
 if p_path='admin/menu' and p_method='GET' then
  return jsonb_build_object('items',(select coalesce(jsonb_agg(to_jsonb(t) order by id),'[]') from public.menu_items t));
 elsif p_path='admin/menu' and p_method in ('POST','PATCH') then
  if p_method='POST' then
   select * into d from public.dishes where request_id=p_body->>'requestId';
   if not found then
    insert into public.dishes(request_id,identity_key,name,price_cents,hall,location,category,taste,role,launched_on,notes,author_hash,created_at,status,review_note,reviewed_at,reviewed_by)
    values(p_body->>'requestId',p_body->>'_identity',btrim(p_body->>'name'),round((p_body->>'price')::numeric*100),p_body->>'hall',btrim(p_body->>'location'),p_body->>'category',p_body->>'taste','staff',nullif(p_body->>'launchedOn',''),btrim(p_body->>'notes'),'staff:'||p_actor,ms,'approved','管理员新增',ms,p_actor) returning * into d;
   end if;
   insert into public.menu_items(id,identity_key,source_dish_id,name,price_cents,hall,location,category,taste,tags,notes,launched_on)
    values(d.id+1000,d.identity_key,d.id,d.name,d.price_cents,d.hall,d.location,d.category,d.taste,jsonb_build_array(d.taste),d.notes,d.launched_on) on conflict(id) do nothing;
   p_body:=p_body||jsonb_build_object('id',d.id+1000,'version',1);
  end if;
  select * into m from public.menu_items where id=(p_body->>'id')::int for update;
  if not found then return jsonb_build_object('_status',404,'error','菜品不存在');end if;
  if m.version<>(p_body->>'version')::int then return jsonb_build_object('_status',409,'error','菜品已被其他管理员修改，请刷新后重试');end if;
  if exists(select 1 from public.menu_items where id<>m.id and name=btrim(p_body->>'name') and hall=p_body->>'hall' and location=btrim(p_body->>'location')) then return jsonb_build_object('_status',409,'error','同一窗口已存在这道菜');end if;
  update public.menu_items set identity_key=p_body->>'_identity',name=btrim(p_body->>'name'),price_cents=round((p_body->>'price')::numeric*100),hall=p_body->>'hall',location=btrim(p_body->>'location'),category=p_body->>'category',taste=p_body->>'taste',tags=p_body->'tags',photo_path=nullif(p_body->>'photoPath',''),notes=btrim(p_body->>'notes'),launched_on=nullif(p_body->>'launchedOn',''),walk_minutes=p_body->'walkMinutes',walk_verified=(p_body->>'walkVerified')::boolean,hours=p_body->'hours',hours_verified=(p_body->>'hoursVerified')::boolean,available=(p_body->>'available')::boolean,version=version+1,updated_at=ms where id=m.id;
  insert into public.audit_log(actor,action,target,note,created_at,before_data) values(p_actor,'edit-menu',m.id::text,'更新菜品和供应信息',ms,to_jsonb(m));
  result:=jsonb_build_object('ok',true,'id',m.id);
 elsif p_path='queues' and p_method='GET' then
  select coalesce(jsonb_agg(to_jsonb(t)),'[]') into rows_json from(
   select q.menu_id,round(percentile_cont(0.5) within group(order by q.minutes))::integer as minutes,count(*) as samples,max(q.created_at) as updated_at
   from public.queue_reports q join public.menu_items m on m.id=q.menu_id and m.available where q.created_at>ms-600000 group by q.menu_id
  )t;
  return jsonb_build_object('queues',rows_json,'expiresAfterSeconds',600);
 elsif p_path='queues' and p_method='POST' then
  if p_owner is null then return jsonb_build_object('_status',400,'error','请刷新后重试');end if;
  select * into m from public.menu_items where id=(p_body->>'mealId')::int and available;
  if not found then return jsonb_build_object('_status',404,'error','这道菜暂未供应');end if;
  if m.hours_verified and not exists(select 1 from jsonb_array_elements(m.hours) h where to_char(now() at time zone 'Asia/Shanghai','HH24:MI')>=h->>0 and to_char(now() at time zone 'Asia/Shanghai','HH24:MI')<h->>1) then return jsonb_build_object('_status',409,'error','当前窗口未营业，实际到店时再反馈');end if;

  retry:=public.fd_rate(p_owner,p_ip,'queue');if retry>0 then return jsonb_build_object('_status',429,'error','反馈有些频繁，请稍后再试','retryAfter',retry);end if;
  insert into public.queue_reports(id,menu_id,author_hash,minutes,created_at) values(p_body->>'id',m.id,p_owner,(p_body->>'minutes')::int,ms)
  on conflict(menu_id,author_hash) do update set minutes=excluded.minutes,created_at=excluded.created_at;
  delete from public.queue_reports where created_at<ms-7200000;
  return jsonb_build_object('ok',true);
 elsif p_path='admin/backup-snapshot' and p_method='GET' then return jsonb_build_object('_export',public.fd_snapshot());
 elsif p_path='admin/backups' and p_method='GET' then
  if p_body ? 'key' then
   select to_jsonb(b) into result from public.backups b where key=p_body->>'key';
   if result is null then return jsonb_build_object('_status',404,'error','备份不存在');end if;
   if result->>'object_key' is not null then return jsonb_build_object('_object',result);end if;
  else
   return jsonb_build_object('backups',(select coalesce(jsonb_agg(jsonb_build_object('key',key,'createdAt',created_at,'kind',kind,'size',coalesce(size_bytes,octet_length(snapshot::text)),'reviews',coalesce(reviews_count,jsonb_array_length(snapshot#>'{tables,reviews}')),'dishes',coalesce(dishes_count,jsonb_array_length(snapshot#>'{tables,dishes}')),'menu',menu_count,'storage',case when object_key is null then '历史数据库备份' else '私有文件存储' end) order by created_at desc),'[]') from public.backups),
   'jobs',(select coalesce(jsonb_agg(jsonb_build_object('key',key,'state',state,'attempts',attempts,'error',error,'nextAttemptAt',next_attempt_at)),'[]') from public.backup_jobs where state in ('pending','running')),'policy','每天首次成功写入后在后台导出一份完整备份到私有文件存储，保留最近 30 份文件备份。历史备份保留。建议定期下载到独立存储。');
  end if;
 elsif p_path='admin/backups' and p_method='POST' then
  if p_body->>'action'='create' then return jsonb_build_object('_createBackup',true);end if;
  select to_jsonb(b) into result from public.backups b where key=p_body->>'key';
  if result->>'object_key' is not null then return jsonb_build_object('_object',result,'_verifyObject',true);end if;
 end if;
 if result is null then
  if p_path='admin/reviews' and p_method='PATCH' then
   insert into public.audit_log(actor,action,target,note,created_at,before_data) select p_actor,'before-review-moderation',id,'操作前的原始点评',ms,to_jsonb(r) from public.reviews r where id=p_body->>'id';
  end if;
  result:=public.fandian_core(p_method,p_path,p_body,p_owner,p_actor,p_ip);
 end if;
 if p_path='reviews' and p_method='GET' then
  result:=result||jsonb_build_object('stats',public.fd_stats());
  if p_body->>'view'='mine' then result:=jsonb_build_object('mine',result->'mine');end if;
 end if;
 if p_path='admin/dishes' and p_method='PATCH' and result->>'ok'='true' and p_body->>'status'='approved' then
  select * into d from public.dishes where id=(p_body->>'id')::int;
  insert into public.menu_items(id,identity_key,source_dish_id,name,price_cents,hall,location,category,taste,tags,notes,launched_on)
   values(d.id+1000,d.identity_key,d.id,d.name,d.price_cents,d.hall,d.location,d.category,d.taste,jsonb_build_array(d.taste),d.notes,d.launched_on) on conflict(id) do nothing;
 end if;
 if p_method in ('POST','PATCH','DELETE') and coalesce((result->>'_status')::int,200)<300 then
  insert into public.backup_jobs(key) values('daily:'||to_char(now() at time zone 'Asia/Shanghai','YYYY-MM-DD')) on conflict(key) do nothing;
  result:=result||jsonb_build_object('_checkBackupJob',true);
 end if;
 return result;
exception when unique_violation then return jsonb_build_object('_status',409,'error','这道菜已经存在，请刷新列表核对');
end $$;
revoke execute on function public.fd_stats(),public.fd_menu(public.menu_items),public.fd_snapshot(),public.fd_claim_backup(),public.fandian_core(text,text,jsonb,text,text,text),public.fandian_api(text,text,jsonb,text,text,text) from public,anon,authenticated;
grant execute on function public.fd_stats(),public.fd_menu(public.menu_items),public.fd_snapshot(),public.fd_claim_backup(),public.fandian_core(text,text,jsonb,text,text,text),public.fandian_api(text,text,jsonb,text,text,text) to service_role;
