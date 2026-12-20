begin;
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

create or replace function public.fandian_core(p_method text,p_path text,p_body jsonb default '{}',p_owner text default null,p_actor text default null,p_ip text default null)
returns jsonb language plpgsql security invoker set search_path='' as $$
#variable_conflict use_column
declare r public.reviews; d public.dishes; row_json jsonb; result jsonb; rows_json jsonb; total bigint; n integer; retry integer;
 ms bigint:=floor(extract(epoch from clock_timestamp())*1000)::bigint;
 today text:=to_char(now() at time zone 'Asia/Shanghai','YYYY-MM-DD');
 reason text:=''; ident text; filter text; q text; offst integer; k text; previous integer;
begin
 if p_path like 'admin/%' and p_actor is null then return jsonb_build_object('_status',403,'error','无管理权限');end if;
 if p_path='admin/session' and p_method='GET' then return jsonb_build_object('ok',true);end if;
 if p_path='reviews' and p_method='GET' then
  select coalesce(jsonb_agg(public.fd_review(s,p_owner) order by s.created_at desc,s.id desc),'[]') into rows_json
   from public.reviews s where s.id in (select id from (select t.id,row_number() over(partition by meal_id order by created_at desc,id desc) rn from public.reviews t where status='visible' and (not(p_body ? 'mealId') or meal_id=(p_body->>'mealId')::int) and exists(select 1 from public.menu_items mi where mi.id=t.meal_id and mi.available)) x where rn<=100);
  result:=jsonb_build_object('reviews',rows_json,'stats',(select coalesce(jsonb_agg(to_jsonb(s)),'[]') from (select meal_id,count(*) as count,sum(rating) as rating_sum from public.reviews t where status='visible' and (not(p_body ? 'mealId') or meal_id=(p_body->>'mealId')::int) and exists(select 1 from public.menu_items mi where mi.id=t.meal_id and mi.available) group by meal_id) s),
  'mine',(select coalesce(jsonb_agg(public.fd_review(s,p_owner)),'[]') from (select * from public.reviews where author_hash=p_owner order by created_at desc,id desc limit 500) s),'updatedAt',ms);
  return result;
 elsif p_path='reviews' and p_method='POST' then
  if p_owner is null then return jsonb_build_object('_status',400,'error','请刷新后重试');end if;
  select * into r from public.reviews where id=p_body->>'id';
  if found then
   if r.author_hash<>p_owner then return jsonb_build_object('_status',409,'error','点评编号冲突');end if;
   return jsonb_build_object('_status',201,'review',public.fd_review(r,p_owner));
  end if;
  if not exists(select 1 from public.menu_items where id=(p_body->>'mealId')::int and available) then return jsonb_build_object('_status',404,'error','这道菜暂未收录');end if;
  -- Serialize writes per visitor to close concurrent duplicate/retry races.
  perform pg_advisory_xact_lock(hashtextextended(p_owner,0));
  select * into r from public.reviews where author_hash=p_owner and meal_id=(p_body->>'mealId')::int and rating=(p_body->>'rating')::int and content=btrim(p_body->>'text') and created_at>ms-60000 order by created_at desc limit 1;
  if found then return jsonb_build_object('_status',201,'review',public.fd_review(r,p_owner),'duplicate',true);end if;
  retry:=public.fd_rate(p_owner,p_ip,'review');if retry>0 then return jsonb_build_object('_status',429,'error','提交有些频繁，稍等一会再试。内容已保留。','retryAfter',retry);end if;
  reason:=coalesce(p_body->>'_moderation','');
  insert into public.reviews(id,meal_id,rating,content,author_hash,created_at,status,moderation_note)
   values(p_body->>'id',(p_body->>'mealId')::int,(p_body->>'rating')::int,btrim(p_body->>'text'),p_owner,ms,case when reason='' then 'visible' else 'pending' end,reason) on conflict(id) do nothing returning * into r;
  if not found then select * into r from public.reviews where id=p_body->>'id';end if;
  if r.author_hash<>p_owner then return jsonb_build_object('_status',409,'error','点评编号冲突');end if;
  return jsonb_build_object('_status',201,'review',public.fd_review(r,p_owner));
 elsif p_path='reviews' and p_method='DELETE' then
  delete from public.reviews where id=p_body->>'id' and author_hash=p_owner;get diagnostics n=row_count;
  if n>0 then end if;return jsonb_build_object('removed',n>0);
 elsif p_path='dishes' and p_method='GET' then
  return jsonb_build_object('dishes',(select coalesce(jsonb_agg(public.fd_dish(s,p_owner)),'[]') from (select * from public.dishes where status='approved' order by created_at desc,id desc limit 5000) s),
  'mine',(select coalesce(jsonb_agg(public.fd_dish(s,p_owner)),'[]') from (select * from public.dishes where author_hash=p_owner order by created_at desc,id desc limit 500) s),'today',today);
 elsif p_path='dishes' and p_method='POST' then
  if p_owner is null then return jsonb_build_object('_status',400,'error','请刷新后重试');end if;
  ident:=p_body->>'_identity';perform pg_advisory_xact_lock(hashtextextended(ident,0));
  select * into d from public.dishes where request_id=p_body->>'id' or identity_key=ident order by id limit 1;
  if found and (d.status<>'rejected' or d.request_id=p_body->>'id') then
   if d.author_hash<>p_owner and d.status<>'approved' then return jsonb_build_object('_status',409,'error','这道菜已有人投稿，正在等待审核');end if;
   return jsonb_build_object('_status',201,'dish',public.fd_dish(d,p_owner),'duplicate',true,'today',today);
  end if;
  if d.id is not null and d.author_hash<>p_owner then return jsonb_build_object('_status',409,'error','这道菜已有人投稿，请联系管理员');end if;
  retry:=public.fd_rate(p_owner,p_ip,'dish');if retry>0 then return jsonb_build_object('_status',429,'error','投稿有些频繁，请稍后再试','retryAfter',retry);end if;
  previous:=d.id;
  if previous is not null then
   update public.dishes set request_id=p_body->>'id',price_cents=round((p_body->>'price')::numeric*100),category=p_body->>'category',taste=p_body->>'taste',role=p_body->>'role',launched_on=nullif(p_body->>'launchedOn',''),notes=btrim(p_body->>'notes'),status='pending',review_note='',reviewed_at=null,reviewed_by=null,created_at=ms where id=previous returning * into d;
  else
   insert into public.dishes(request_id,identity_key,name,price_cents,hall,location,category,taste,role,launched_on,notes,author_hash,created_at)
   values(p_body->>'id',ident,btrim(p_body->>'name'),round((p_body->>'price')::numeric*100),p_body->>'hall',btrim(p_body->>'location'),p_body->>'category',p_body->>'taste',p_body->>'role',nullif(p_body->>'launchedOn',''),btrim(p_body->>'notes'),p_owner,ms) returning * into d;
  end if;
  return jsonb_build_object('_status',201,'dish',public.fd_dish(d,p_owner),'today',today);
 elsif p_path='dishes' and p_method='DELETE' then
  delete from public.dishes where id=(p_body->>'id')::int-1000 and author_hash=p_owner and status<>'approved';get diagnostics n=row_count;
  if n>0 then delete from public.reviews where meal_id=(p_body->>'id')::int;end if;
  return jsonb_build_object('removed',n>0);
 elsif p_path='reports' and p_method='POST' then
  select * into r from public.reviews where id=p_body->>'reviewId' and status='visible';
  if not found then return jsonb_build_object('_status',404,'error','这条点评暂时无法举报');end if;
  if r.author_hash=p_owner then return jsonb_build_object('_status',400,'error','不能举报自己的点评');end if;
  if exists(select 1 from public.reports where id=p_body->>'_reportId') then return jsonb_build_object('ok',true,'duplicate',true);end if;
  retry:=public.fd_rate(p_owner,p_ip,'report');if retry>0 then return jsonb_build_object('_status',429,'error','举报有些频繁，请稍后再试','retryAfter',retry);end if;
  insert into public.reports(id,review_id,author_hash,reason,created_at) values(p_body->>'_reportId',r.id,p_owner,p_body->>'reason',ms) on conflict(id) do nothing;
  return jsonb_build_object('_status',201,'ok',true);
 elsif p_path='admin/dishes' and p_method='GET' then
  return jsonb_build_object('dishes',(select coalesce(jsonb_agg(to_jsonb(s)-'author_hash'-'identity_key'-'request_id'),'[]') from (select * from public.dishes order by created_at desc,id desc limit 5000) s));
 elsif p_path='admin/dishes' and p_method='PATCH' then
  update public.dishes set status=p_body->>'status',review_note=btrim(p_body->>'note'),reviewed_at=ms,reviewed_by=p_actor where id=(p_body->>'id')::int and status='pending';get diagnostics n=row_count;
  if n=0 then return jsonb_build_object('_status',409,'error','此投稿已被处理，请刷新列表');end if;
  insert into public.audit_log(actor,action,target,note,created_at) values(p_actor,'dish-'||(p_body->>'status'),p_body->>'id',p_body->>'note',ms);
  return jsonb_build_object('ok',true);
 elsif p_path='admin/reviews' and p_method='GET' then
  filter:=coalesce(p_body->>'status','all');q:=left(coalesce(p_body->>'q',''),200);offst:=greatest(0,least(1000000,coalesce((p_body->>'offset')::int,0)));
  select count(*) into total from public.reviews r where (filter not in ('visible','pending','hidden') or r.status=filter) and (filter<>'reported' or exists(select 1 from public.reports p where p.review_id=r.id)) and (q='' or r.content ilike '%'||q||'%' or r.meal_id::text=q);
  select coalesce(jsonb_agg(to_jsonb(s)),'[]') into rows_json from (select r.id,r.meal_id,r.rating,r.content,r.created_at,r.status,r.moderation_note,(select count(*) from public.reports p where p.review_id=r.id) report_count,(select string_agg(reason,',') from public.reports p where p.review_id=r.id) report_reasons from public.reviews r where (filter not in ('visible','pending','hidden') or r.status=filter) and (filter<>'reported' or exists(select 1 from public.reports p where p.review_id=r.id)) and (q='' or r.content ilike '%'||q||'%' or r.meal_id::text=q) order by r.created_at desc,r.id desc limit 50 offset offst) s;
  return jsonb_build_object('reviews',rows_json,'total',total,'offset',offst);
 elsif p_path='admin/reviews' and p_method='PATCH' then
  select * into r from public.reviews where id=p_body->>'id' for update;
  if not found then return jsonb_build_object('_status',404,'error','点评不存在');end if;
  if r.status=p_body->>'status' then return jsonb_build_object('ok',true);end if;
  
  update public.reviews set status=p_body->>'status',moderation_note=btrim(p_body->>'note'),moderated_at=ms,moderated_by=p_actor where id=r.id;
  insert into public.audit_log(actor,action,target,note,created_at) values(p_actor,case when p_body->>'status'='hidden' then 'hide-review' else 'publish-review' end,r.id,p_body->>'note',ms);
  return jsonb_build_object('ok',true);
 elsif p_path='admin/backups' and p_method='GET' then
  if p_body ? 'key' then if exists(select 1 from public.backups where key=p_body->>'key' and storage_checksum<>encode(sha256(convert_to(snapshot::text,'UTF8')),'hex')) then raise exception 'Backup integrity check failed';end if;select snapshot into row_json from public.backups where key=p_body->>'key';if row_json is null then return jsonb_build_object('_status',404,'error','备份不存在');end if;return jsonb_build_object('_snapshot',row_json);end if;
  return jsonb_build_object('backups',(select coalesce(jsonb_agg(jsonb_build_object('key',key,'createdAt',created_at,'kind',kind,'size',octet_length(snapshot::text),'reviews',jsonb_array_length(snapshot#>'{tables,reviews}'),'dishes',jsonb_array_length(snapshot#>'{tables,dishes}')) order by created_at desc,key desc),'[]') from public.backups),'policy','有内容提交的日期自动备份，保留最近 100 份。可随时手动备份并下载到自己的电脑。');
 elsif p_path='admin/backups' and p_method='POST' then
  if p_body->>'action'='create' then return jsonb_build_object('_status',201,'backup',public.fd_backup('manual'));
  elsif p_body->>'action'='verify' then if exists(select 1 from public.backups where key=p_body->>'key' and storage_checksum<>encode(sha256(convert_to(snapshot::text,'UTF8')),'hex')) then raise exception 'Backup integrity check failed';end if;select snapshot into row_json from public.backups where key=p_body->>'key';if row_json is null then return jsonb_build_object('_status',404,'error','备份不存在');end if;return jsonb_build_object('_verify',row_json);end if;
 end if;
 return jsonb_build_object('_status',404,'error','接口不存在');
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

insert into public.menu_items (id,identity_key,name,price_cents,hall,location,category,taste,tags,photo_path,notes,launched_on,walk_minutes,walk_verified,hours,hours_verified,available) select id,identity_key,name,price_cents,hall,location,category,taste,tags,photo_path,notes,launched_on,walk_minutes,walk_verified,hours,hours_verified,available from jsonb_populate_recordset(null::public.menu_items,'[{"id":1,"name":"招牌鸡肉饭","price_cents":1200,"hall":"一食堂","location":"1 楼 · 03 号窗口","category":"米饭","taste":"口味适中","tags":["分量扎实","清淡"],"photo_path":"/assets/menu/chicken-2356ec44ef54.webp","notes":"午间高峰时段可能需要多等一会。","launched_on":null,"walk_minutes":[4,7,3,11],"walk_verified":false,"hours":[["11:00","13:30"],["17:00","19:30"]],"hours_verified":false,"available":true,"identity_key":"招牌鸡肉饭|一食堂|1楼3窗口"},{"id":2,"name":"豚骨拉面","price_cents":1600,"hall":"二食堂","location":"2 楼 · 06 号窗口","category":"面食","taste":"口味适中","tags":["汤底浓郁","现点现做"],"photo_path":"/assets/menu/ramen-7c531aa26617.webp","notes":"口味偏咸，可向窗口提出少盐需求。","launched_on":null,"walk_minutes":[7,3,8,6],"walk_verified":false,"hours":[["11:00","13:30"],["17:00","19:30"]],"hours_verified":false,"available":true,"identity_key":"豚骨拉面|二食堂|2楼6窗口"},{"id":3,"name":"田园轻食碗","price_cents":1500,"hall":"三食堂","location":"1 楼 · 02 号窗口","category":"清淡","taste":"口味适中","tags":["蔬菜丰富","清淡"],"photo_path":"/assets/menu/salad-80c62e34bbd0.webp","notes":"分量偏轻，饭量大的同学可加一份主食。","launched_on":null,"walk_minutes":[9,5,12,3],"walk_verified":false,"hours":[["11:00","13:30"],["17:00","19:30"]],"hours_verified":false,"available":true,"identity_key":"田园轻食碗|三食堂|1楼2窗口"},{"id":4,"name":"川味香辣拌面","price_cents":1000,"hall":"一食堂","location":"2 楼 · 09 号窗口","category":"面食","taste":"香辣","tags":["香辣","学生价"],"photo_path":"/assets/menu/spicy_noodles-88d42742948a.webp","notes":"含花生，过敏者请先向窗口确认配料。","launched_on":null,"walk_minutes":[4,7,3,11],"walk_verified":false,"hours":[["11:00","13:30"],["17:00","19:30"]],"hours_verified":false,"available":true,"identity_key":"川味香辣拌面|一食堂|2楼9窗口"},{"id":5,"name":"时蔬蛋炒饭","price_cents":900,"hall":"二食堂","location":"1 楼 · 05 号窗口","category":"米饭","taste":"口味适中","tags":["出餐快","清淡"],"photo_path":"/assets/menu/egg_rice-6ada26254036.webp","notes":"含鸡蛋；图片仅为餐食示意。","launched_on":null,"walk_minutes":[7,3,8,6],"walk_verified":false,"hours":[["11:00","13:30"],["17:00","19:30"]],"hours_verified":false,"available":true,"identity_key":"时蔬蛋炒饭|二食堂|1楼5窗口"},{"id":6,"name":"香辣鸡丁盖饭","price_cents":1400,"hall":"三食堂","location":"2 楼 · 11 号窗口","category":"米饭","taste":"香辣","tags":["香辣","下饭"],"photo_path":"/assets/menu/spicy_chicken-a838db0504cd.webp","notes":"现炒出餐较慢，建议预留时间。","launched_on":null,"walk_minutes":[9,5,12,3],"walk_verified":false,"hours":[["11:00","13:30"],["17:00","19:30"]],"hours_verified":false,"available":true,"identity_key":"香辣鸡丁盖饭|三食堂|2楼11窗口"},{"id":7,"name":"菌菇素汤面","price_cents":1100,"hall":"一食堂","location":"1 楼 · 07 号窗口","category":"面食","taste":"口味适中","tags":["清淡","热乎暖胃"],"photo_path":"/assets/menu/mushroom_noodles-bd30f1bc8c7a.webp","notes":"素食或有忌口需求，请现场确认汤底。","launched_on":null,"walk_minutes":[4,7,3,11],"walk_verified":false,"hours":[["11:00","13:30"],["17:00","19:30"]],"hours_verified":false,"available":true,"identity_key":"菌菇素汤面|一食堂|1楼7窗口"},{"id":8,"name":"南瓜谷物沙拉","price_cents":1800,"hall":"三食堂","location":"1 楼 · 02 号窗口","category":"清淡","taste":"口味适中","tags":["清淡","口感丰富"],"photo_path":"/assets/menu/pumpkin_salad-b151d2c1ae50.webp","notes":"评价样本较少，建议结合个人口味选择。","launched_on":null,"walk_minutes":[9,5,12,3],"walk_verified":false,"hours":[["11:00","13:30"],["17:00","19:30"]],"hours_verified":false,"available":true,"identity_key":"南瓜谷物沙拉|三食堂|1楼2窗口"},{"id":9,"name":"麻辣牛肉面","price_cents":1900,"hall":"二食堂","location":"2 楼 · 08 号窗口","category":"面食","taste":"香辣","tags":["香辣","汤浓肉香"],"photo_path":"/assets/menu/beef_noodles-a3c2db1928dd.webp","notes":"辣度较高，且高峰期排队较长。","launched_on":null,"walk_minutes":[7,3,8,6],"walk_verified":false,"hours":[["11:00","13:30"],["17:00","19:30"]],"hours_verified":false,"available":true,"identity_key":"麻辣牛肉面|二食堂|2楼8窗口"},{"id":10,"name":"番茄鸡蛋盖饭","price_cents":1200,"hall":"一食堂","location":"2 楼 · 12 号窗口","category":"米饭","taste":"口味适中","tags":["清淡","酸甜开胃"],"photo_path":"/assets/menu/tomato_egg-114bcdeab9ec.webp","notes":"含鸡蛋；新菜评价较少，可先参考口味标签。","launched_on":"2026-12-14","walk_minutes":[4,7,3,11],"walk_verified":false,"hours":[["11:00","13:30"],["17:00","19:30"]],"hours_verified":false,"available":true,"identity_key":"番茄鸡蛋盖饭|一食堂|2楼12窗口"},{"id":11,"name":"咖喱牛肉饭","price_cents":1800,"hall":"二食堂","location":"1 楼 · 10 号窗口","category":"米饭","taste":"口味适中","tags":["咖喱浓郁","软糯土豆"],"photo_path":"/assets/menu/curry_beef-9edb080a9565.webp","notes":"咖喱有轻微辣味，有忌口请向窗口确认配料。","launched_on":"2026-12-15","walk_minutes":[7,3,8,6],"walk_verified":false,"hours":[["11:00","13:30"],["17:00","19:30"]],"hours_verified":false,"available":true,"identity_key":"咖喱牛肉饭|二食堂|1楼10窗口"},{"id":12,"name":"酸汤水饺","price_cents":1400,"hall":"三食堂","location":"2 楼 · 04 号窗口","category":"面食","taste":"香辣","tags":["香辣","酸爽暖胃"],"photo_path":"/assets/menu/sour_dumplings-403159b64e77.webp","notes":"含小麦及芝麻，馅料请现场确认；可备注少辣。","launched_on":"2026-12-16","walk_minutes":[9,5,12,3],"walk_verified":false,"hours":[["11:00","13:30"],["17:00","19:30"]],"hours_verified":false,"available":true,"identity_key":"酸汤水饺|三食堂|2楼4窗口"}]'::jsonb) on conflict(id) do nothing;
insert into public.menu_items(id,identity_key,source_dish_id,name,price_cents,hall,location,category,taste,tags,notes,launched_on) select id+1000,identity_key,id,name,price_cents,hall,location,category,taste,jsonb_build_array(taste),notes,launched_on from public.dishes where status='approved' on conflict(id) do nothing;
insert into storage.buckets(id,name,public) values ('fandian-backups','fandian-backups',false),('menu-photos','menu-photos',true) on conflict(id) do nothing;
-- Unpublished candidate: private account state, reached only through verified Edge Auth.
create table if not exists public.user_favorites (
 user_id uuid not null, menu_id integer not null references public.menu_items(id),
 active boolean not null default true, updated_at bigint not null,
 primary key(user_id,menu_id)
);
create table if not exists public.user_checkins (
 user_id uuid not null, hall_key text not null check(hall_key in ('first','second','third')),
 visited_at bigint check(visited_at>0), updated_at bigint not null,
 primary key(user_id,hall_key)
);
alter table public.user_favorites enable row level security;
alter table public.user_checkins enable row level security;
revoke all on public.user_favorites,public.user_checkins from public,anon,authenticated;
grant all on public.user_favorites,public.user_checkins to service_role;

create or replace function public.fd_member_state(p_user uuid,p_action text,p_body jsonb default '{}') returns jsonb
language plpgsql security invoker set search_path='' as $$
declare ms bigint:=floor(extract(epoch from clock_timestamp())*1000)::bigint; k text; n integer;item jsonb;mid integer;h text;stamp bigint;begin
 if p_user is null then return jsonb_build_object('_status',401,'error','请先登录');end if;
 if p_action not in ('get','favorite','checkin','merge') then return jsonb_build_object('_status',400,'error','操作不正确');end if;
 -- Serialize only this account; independent item writes never replace another device's list.
 perform pg_advisory_xact_lock(hashtextextended(p_user::text,17));
 if p_action<>'get' then
  k:='member:'||p_user::text;
  insert into public.rate_limits as rl(key,count,expires_at) values(k,1,((ms/60000)+1)*60000)
  on conflict(key) do update set count=case when rl.expires_at<=ms then 1 else rl.count+1 end,expires_at=case when rl.expires_at<=ms then excluded.expires_at else rl.expires_at end returning count into n;
  if n>60 then return jsonb_build_object('_status',429,'error','操作有些频繁，请稍后再试');end if;
 end if;
 if p_action='favorite' then
  if jsonb_typeof(p_body->'menuId') is distinct from 'number' or (p_body->>'menuId')!~'^[0-9]{1,9}$' or jsonb_typeof(p_body->'active') is distinct from 'boolean' then return jsonb_build_object('_status',400,'error','收藏格式不正确');end if;
  mid:=(p_body->>'menuId')::integer;
  if not exists(select 1 from public.menu_items where id=mid) then return jsonb_build_object('_status',404,'error','菜品不存在');end if;
  insert into public.user_favorites(user_id,menu_id,active,updated_at) values(p_user,mid,(p_body->>'active')::boolean,ms)
  on conflict(user_id,menu_id) do update set active=excluded.active,updated_at=excluded.updated_at;
 elsif p_action='checkin' then
  h:=p_body->>'hall';if h is null or h not in ('first','second','third') or jsonb_typeof(p_body->'active') is distinct from 'boolean' then return jsonb_build_object('_status',400,'error','打卡格式不正确');end if;
  insert into public.user_checkins(user_id,hall_key,visited_at,updated_at) values(p_user,h,case when (p_body->>'active')::boolean then ms else null end,ms)
  on conflict(user_id,hall_key) do update set visited_at=case when excluded.visited_at is null then null else coalesce(public.user_checkins.visited_at,excluded.visited_at) end,updated_at=excluded.updated_at;
 elsif p_action='merge' then
  if jsonb_typeof(p_body->'favorites') is distinct from 'array' or jsonb_typeof(p_body->'checkins') is distinct from 'object' then return jsonb_build_object('_status',400,'error','本机记录格式不正确');end if;
  if jsonb_array_length(p_body->'favorites')>500 or (select count(*) from jsonb_object_keys(p_body->'checkins'))>3 then return jsonb_build_object('_status',400,'error','本机记录过多，请分次整理');end if;
  for item in select value from jsonb_array_elements(p_body->'favorites') loop
   if jsonb_typeof(item)='number' and item::text~'^[0-9]{1,9}$' then
    mid:=item::text::integer;
    if exists(select 1 from public.menu_items where id=mid) then
     insert into public.user_favorites values(p_user,mid,true,ms) on conflict(user_id,menu_id) do nothing;
    end if;
   end if;
  end loop;
  for h in select jsonb_object_keys(p_body->'checkins') loop
   if h in ('first','second','third') and jsonb_typeof(p_body->'checkins'->h)='number' and (p_body->'checkins'->>h)~'^[0-9]{1,16}$' then
    stamp:=(p_body->'checkins'->>h)::bigint;
    if stamp>0 and stamp<=ms then insert into public.user_checkins values(p_user,h,stamp,ms) on conflict(user_id,hall_key) do nothing;end if;
   end if;
  end loop;
 end if;
 if p_action<>'get' then
  insert into public.backup_jobs(key) values('daily:'||to_char(now() at time zone 'Asia/Shanghai','YYYY-MM-DD')) on conflict(key) do nothing;
 end if;
 return jsonb_build_object('favorites',coalesce((select jsonb_agg(menu_id order by menu_id) from public.user_favorites where user_id=p_user and active),'[]'),
  'checkins',coalesce((select jsonb_object_agg(hall_key,visited_at) from public.user_checkins where user_id=p_user and visited_at is not null),'{}'),'syncedAt',ms);
end $$;
revoke execute on function public.fd_member_state(uuid,text,jsonb) from public,anon,authenticated;
grant execute on function public.fd_member_state(uuid,text,jsonb) to service_role;

create or replace function public.fd_snapshot() returns jsonb language sql stable security invoker set search_path='' as $$
 select jsonb_build_object('format','fandian-postgres-backup-v2','createdAt',now(),'tables',jsonb_build_object(
 'menu_items',coalesce((select jsonb_agg(to_jsonb(t) order by id) from public.menu_items t),'[]'),
 'reviews',coalesce((select jsonb_agg(to_jsonb(t) order by id) from public.reviews t),'[]'),
 'dishes',coalesce((select jsonb_agg(to_jsonb(t) order by id) from public.dishes t),'[]'),
 'reports',coalesce((select jsonb_agg(to_jsonb(t) order by id) from public.reports t),'[]'),
 'audit_log',coalesce((select jsonb_agg(to_jsonb(t) order by created_at,id) from public.audit_log t),'[]'),
 'user_favorites',coalesce((select jsonb_agg(to_jsonb(t) order by user_id,menu_id) from public.user_favorites t),'[]'),
 'user_checkins',coalesce((select jsonb_agg(to_jsonb(t) order by user_id,hall_key) from public.user_checkins t),'[]')))
$$;
-- Preview only. Additive: original review IDs, text, ratings and dates are retained.
alter table public.reviews add column if not exists user_id uuid;
alter table public.reviews add column if not exists tags jsonb not null default '[]';
alter table public.reviews add column if not exists version integer not null default 1;
alter table public.reviews add column if not exists updated_at bigint;
create index if not exists reviews_user_meal on public.reviews(user_id,meal_id,created_at desc);
create table if not exists public.review_claims(author_hash text primary key,user_id uuid not null,claimed_at bigint not null);
create table if not exists public.review_versions(id uuid primary key default gen_random_uuid(),review_id text not null references public.reviews(id),actor uuid not null,action text not null,before_data jsonb not null,created_at bigint not null);
alter table public.review_claims enable row level security;
alter table public.review_versions enable row level security;
revoke all on public.review_claims,public.review_versions from public,anon,authenticated;
grant all on public.review_claims,public.review_versions to service_role;

create or replace function public.fd_review_view(r public.reviews,p_owner text,p_user uuid) returns jsonb
language sql stable security invoker set search_path='' as $$
 select public.fd_review(r,null)||jsonb_build_object('tags',r.tags,'updatedAt',r.updated_at,
 'mine',coalesce(r.user_id=p_user or(r.user_id is null and r.author_hash=p_owner),false),
 'accountBound',r.user_id is not null)
 ||case when coalesce(r.user_id=p_user or(r.user_id is null and r.author_hash=p_owner),false) then jsonb_build_object('version',r.version,'moderationNote',r.moderation_note) else '{}'::jsonb end
$$;
create or replace function public.fd_stats() returns jsonb language sql stable security invoker set search_path='' as $$
 select coalesce(jsonb_agg(to_jsonb(s) order by s.meal_id),'[]') from(
 select meal_id,count(*) as count,sum(rating) as rating_sum from(
 select r.*,row_number() over(partition by r.meal_id,coalesce(r.user_id::text,'guest:'||r.author_hash) order by r.created_at desc,r.id desc) rn
 from public.reviews r join public.menu_items m on m.id=r.meal_id and m.available where r.status='visible'
 ) latest where rn=1 group by meal_id)s
$$;
create or replace function public.fd_reviews(p_action text,p_body jsonb default '{}',p_owner text default null,p_user uuid default null,p_ip text default null) returns jsonb
language plpgsql security invoker set search_path='' as $$
declare r public.reviews;ms bigint:=floor(extract(epoch from clock_timestamp())*1000)::bigint;mid integer;offst integer;filter text;tag text;rows_json jsonb;mine jsonb;n integer;rate_key text;assigned uuid;reason text;begin
 if p_action='get' then
  mid:=nullif(p_body->>'mealId','')::integer;offst:=coalesce((p_body->>'offset')::integer,0);filter:=coalesce(p_body->>'rating','all');tag:=coalesce(p_body->>'tag','');
  if offst<0 or offst>1000000 or filter not in ('all','good','neutral','bad') or(tag<>'' and tag not in ('味道好','分量足','性价比高','偏油','偏咸','出餐慢')) then return jsonb_build_object('_status',400,'error','筛选条件不正确');end if;
  select coalesce(jsonb_agg(public.fd_review_view(t,p_owner,p_user) order by t.created_at desc,t.id desc),'[]') into mine from(select * from public.reviews where (user_id=p_user or(user_id is null and author_hash=p_owner)) and(mid is null or meal_id=mid) order by created_at desc,id desc limit 500)t;
  if p_body->>'view'='mine' then return jsonb_build_object('mine',mine);end if;
  select coalesce(jsonb_agg(public.fd_review_view(t,p_owner,p_user)||jsonb_build_object('isHistory',exists(select 1 from public.reviews newer where newer.meal_id=t.meal_id and newer.status='visible' and coalesce(newer.user_id::text,'guest:'||newer.author_hash)=coalesce(t.user_id::text,'guest:'||t.author_hash) and(newer.created_at,newer.id)>(t.created_at,t.id))) order by t.created_at desc,t.id desc),'[]') into rows_json from(
   select rv.* from public.reviews rv join public.menu_items m on m.id=rv.meal_id and m.available
   where rv.status='visible' and(mid is null or rv.meal_id=mid) and(filter='all' or(filter='good' and rv.rating>=4)or(filter='neutral' and rv.rating=3)or(filter='bad' and rv.rating<=2)) and(tag='' or rv.tags ? tag)
   order by rv.created_at desc,rv.id desc limit 20 offset offst)t;
  return jsonb_build_object('reviews',rows_json,'mine',mine,'stats',public.fd_stats(),'offset',offst,
   'total',(select count(*) from public.reviews rv join public.menu_items m on m.id=rv.meal_id and m.available where rv.status='visible' and(mid is null or rv.meal_id=mid)and(filter='all' or(filter='good' and rv.rating>=4)or(filter='neutral' and rv.rating=3)or(filter='bad' and rv.rating<=2))and(tag='' or rv.tags ? tag)),
   'counts',(select jsonb_build_object('all',count(*),'good',count(*) filter(where rv.rating>=4),'neutral',count(*) filter(where rv.rating=3),'bad',count(*) filter(where rv.rating<=2)) from public.reviews rv join public.menu_items m on m.id=rv.meal_id and m.available where rv.status='visible' and(mid is null or rv.meal_id=mid)),
   'tagCounts',(select coalesce(jsonb_agg(to_jsonb(s)),'[]') from(select v.tag,count(*) as count from public.reviews rv join public.menu_items m on m.id=rv.meal_id and m.available cross join lateral jsonb_array_elements_text(rv.tags) v(tag) where rv.status='visible' and(mid is null or rv.meal_id=mid) group by v.tag order by count(*) desc,v.tag)s));
 end if;
 if p_action='delete' then
  select * into r from public.reviews where id=p_body->>'id';
  if r.user_id is not null then return jsonb_build_object('_status',405,'error','账号点评请使用修改功能，历史记录会保留');end if;
  return public.fandian_core('DELETE','reviews',p_body,p_owner,null,p_ip);
 end if;
 if p_user is null then return jsonb_build_object('_status',401,'error','登录后即可发布或修改点评');end if;
 perform pg_advisory_xact_lock(hashtextextended('reviews:'||p_user::text,0));
 if p_action='claim' then
  if p_owner is null then return jsonb_build_object('_status',400,'error','本机标识不可用，无法核验旧点评归属');end if;
  perform pg_advisory_xact_lock(hashtextextended('claim:'||p_owner,0));
  select user_id into assigned from public.review_claims where author_hash=p_owner;
  if assigned is not null and assigned<>p_user then return jsonb_build_object('_status',409,'error','这台浏览器的旧点评已绑定其他账号，不能重复认领');end if;
  insert into public.review_claims values(p_owner,p_user,ms) on conflict(author_hash) do nothing;
  insert into public.review_versions(review_id,actor,action,before_data,created_at) select id,p_user,'claim',to_jsonb(rv),ms from public.reviews rv where user_id is null and author_hash=p_owner;
  update public.reviews set user_id=p_user where user_id is null and author_hash=p_owner;get diagnostics n=row_count;
  insert into public.backup_jobs(key) values('daily:'||to_char(now() at time zone 'Asia/Shanghai','YYYY-MM-DD')) on conflict(key) do nothing;
  return jsonb_build_object('claimed',n);
 end if;
 if p_action not in ('post','patch') then return jsonb_build_object('_status',400,'error','操作不正确');end if;
 if jsonb_typeof(p_body->'rating') is distinct from 'number' or (p_body->>'rating')!~'^[1-5]$' or jsonb_typeof(p_body->'text') is distinct from 'string' or length(p_body->>'text')>2000 or jsonb_typeof(p_body->'tags') is distinct from 'array' then return jsonb_build_object('_status',400,'error','请检查评分、文字和标签');end if;
 if jsonb_array_length(p_body->'tags')>5 or exists(select 1 from jsonb_array_elements(p_body->'tags') v where jsonb_typeof(v)<>'string' or(v#>>'{}') not in ('味道好','分量足','性价比高','偏油','偏咸','出餐慢')) or(select count(distinct value) from jsonb_array_elements(p_body->'tags'))<>jsonb_array_length(p_body->'tags') then return jsonb_build_object('_status',400,'error','最多选择五个不重复的点评标签');end if;
 select * into r from public.reviews where id=p_body->>'id' for update;
 if p_action='post' then
  if found then if r.user_id=p_user then if r.rating=(p_body->>'rating')::int and r.content=btrim(p_body->>'text') and r.tags=p_body->'tags' then return jsonb_build_object('review',public.fd_review_view(r,p_owner,p_user));else return jsonb_build_object('_status',409,'error','这次提交已保存过，请刷新后使用修改点评，当前草稿已保留');end if;else return jsonb_build_object('_status',409,'error','点评编号冲突');end if;end if;
  mid:=(p_body->>'mealId')::integer;
  if not exists(select 1 from public.menu_items where id=mid and available) then return jsonb_build_object('_status',404,'error','这道菜暂未供应');end if;
  if exists(select 1 from public.reviews where meal_id=mid and user_id=p_user) then return jsonb_build_object('_status',409,'error','你已点评过这道菜，请修改已有点评');end if;
 else
  if not found or r.user_id is distinct from p_user then return jsonb_build_object('_status',403,'error','只能修改自己账号的点评，请先合并本机旧点评');end if;
  if r.rating=(p_body->>'rating')::int and r.content=btrim(p_body->>'text') and r.tags=p_body->'tags' then return jsonb_build_object('review',public.fd_review_view(r,p_owner,p_user));end if;
  if coalesce((p_body->>'version')::integer,0)<>r.version then return jsonb_build_object('_status',409,'error','点评已在其他设备更新，请刷新后再修改');end if;
 end if;
 rate_key:='review-write:'||p_user::text;
 insert into public.rate_limits as rl(key,count,expires_at) values(rate_key,1,((ms/60000)+1)*60000) on conflict(key) do update set count=case when rl.expires_at<=ms then 1 else rl.count+1 end,expires_at=case when rl.expires_at<=ms then excluded.expires_at else rl.expires_at end returning count into n;
 if n>20 then return jsonb_build_object('_status',429,'error','点评操作频繁，请稍后再试');end if;
 reason:=coalesce(p_body->>'_moderation','');
 if p_action='post' then
  insert into public.reviews(id,meal_id,rating,content,author_hash,created_at,status,moderation_note,user_id,tags,updated_at)
   values(p_body->>'id',mid,(p_body->>'rating')::int,btrim(p_body->>'text'),coalesce(p_owner,'account:'||p_user::text),ms,case when reason='' then 'visible' else 'pending' end,reason,p_user,p_body->'tags',ms) returning * into r;
 else
  insert into public.review_versions(review_id,actor,action,before_data,created_at) values(r.id,p_user,'edit',to_jsonb(r),ms);
  update public.reviews set rating=(p_body->>'rating')::int,content=btrim(p_body->>'text'),tags=p_body->'tags',version=version+1,updated_at=ms,
   status=case when r.status='hidden' then 'hidden' when reason<>'' then 'pending' else 'visible' end,
   moderation_note=case when r.status='hidden' then r.moderation_note else reason end,
   moderated_at=case when r.status='hidden' then r.moderated_at else null end,moderated_by=case when r.status='hidden' then r.moderated_by else null end where id=r.id returning * into r;
 end if;
 insert into public.backup_jobs(key) values('daily:'||to_char(now() at time zone 'Asia/Shanghai','YYYY-MM-DD')) on conflict(key) do nothing;
 return jsonb_build_object('review',public.fd_review_view(r,p_owner,p_user));
end $$;
revoke execute on function public.fd_review_view(public.reviews,text,uuid),public.fd_reviews(text,jsonb,text,uuid,text) from public,anon,authenticated;
grant execute on function public.fd_review_view(public.reviews,text,uuid),public.fd_reviews(text,jsonb,text,uuid,text) to service_role;

create or replace function public.fd_snapshot() returns jsonb language sql stable security invoker set search_path='' as $$
 select jsonb_build_object('format','fandian-postgres-backup-v2','createdAt',now(),'tables',jsonb_build_object(
 'menu_items',coalesce((select jsonb_agg(to_jsonb(t) order by id) from public.menu_items t),'[]'),
 'reviews',coalesce((select jsonb_agg(to_jsonb(t) order by id) from public.reviews t),'[]'),
 'dishes',coalesce((select jsonb_agg(to_jsonb(t) order by id) from public.dishes t),'[]'),
 'reports',coalesce((select jsonb_agg(to_jsonb(t) order by id) from public.reports t),'[]'),
 'audit_log',coalesce((select jsonb_agg(to_jsonb(t) order by created_at,id) from public.audit_log t),'[]'),
 'user_favorites',coalesce((select jsonb_agg(to_jsonb(t) order by user_id,menu_id) from public.user_favorites t),'[]'),
 'user_checkins',coalesce((select jsonb_agg(to_jsonb(t) order by user_id,hall_key) from public.user_checkins t),'[]'),
 'review_claims',coalesce((select jsonb_agg(to_jsonb(t) order by author_hash) from public.review_claims t),'[]'),
 'review_versions',coalesce((select jsonb_agg(to_jsonb(t) order by created_at,id) from public.review_versions t),'[]')))
$$;
-- Additive preview migration; no existing content is rewritten.
create table if not exists public.submission_photos (
 id uuid primary key, author_hash text not null, ip_hash text, object_key text not null unique,
 mime text not null check(mime in ('image/jpeg','image/png','image/webp')),
 created_at bigint not null, ready boolean not null default false,
 dish_id integer references public.dishes(id) on delete set null
);
create index if not exists submission_photos_owner on public.submission_photos(author_hash,created_at);
create index if not exists submission_photos_ip on public.submission_photos(ip_hash,created_at);
create index if not exists submission_photos_dish on public.submission_photos(dish_id);
alter table public.submission_photos enable row level security;
revoke all on public.submission_photos from anon,authenticated;
grant all on public.submission_photos to service_role;
insert into storage.buckets(id,name,public) values('submission-photos','submission-photos',false) on conflict(id) do nothing;

create or replace function public.fd_submission_images(did integer) returns jsonb language sql stable security invoker set search_path='' as $$
 select coalesce(jsonb_agg(jsonb_build_object('id',id,'mime',mime) order by created_at,id),'[]') from public.submission_photos where dish_id=did and ready
$$;
create or replace function public.fd_photo(p_action text,p_id uuid,p_owner text default null,p_actor text default null,p_mime text default null,p_ip text default null) returns jsonb language plpgsql security invoker set search_path='' as $$
declare photo public.submission_photos; ms bigint:=floor(extract(epoch from clock_timestamp())*1000)::bigint;begin
 if p_action='expired' then
  return jsonb_build_object('photos',coalesce((select jsonb_agg(jsonb_build_object('id',id,'key',object_key)) from (select id,object_key from public.submission_photos where dish_id is null and created_at<ms-604800000 order by created_at limit 30) q),'[]'));
 end if;
 if p_action='reserve' then
  if p_owner is null or p_mime not in ('image/jpeg','image/png','image/webp') then return jsonb_build_object('_status',400,'error','图片信息不正确');end if;
  perform pg_advisory_xact_lock(73021954);
  if (select count(*) from public.submission_photos where author_hash=p_owner and created_at>ms-86400000)>=12 or (p_ip is not null and (select count(*) from public.submission_photos where ip_hash=p_ip and created_at>ms-86400000)>=60) then return jsonb_build_object('_status',429,'error','今日图片上传较多，请明天再试');end if;
  insert into public.submission_photos(id,author_hash,ip_hash,object_key,mime,created_at) values(p_id,p_owner,p_ip,p_id::text||case p_mime when 'image/png' then '.png' when 'image/webp' then '.webp' else '.jpg' end,p_mime,ms) returning * into photo;
 else
  select * into photo from public.submission_photos where id=p_id for update;
  if not found then return jsonb_build_object('_status',404,'error','图片不存在或已移除');end if;
  if p_action='purge' then
   if photo.dish_id is not null or photo.created_at>=ms-604800000 then return jsonb_build_object('_status',409,'error','图片仍在使用');end if;
   delete from public.submission_photos where id=p_id;
   return jsonb_build_object('ok',true);
  end if;
  if p_action='published' then
   if not photo.ready or not exists(select 1 from public.menu_items m join public.dishes d on d.id=m.source_dish_id where m.available and d.status='approved' and m.photo_path='/api/dish-cover/'||photo.id::text and d.id=photo.dish_id) then return jsonb_build_object('_status',404,'error','图片暂未公开');end if;
  elsif p_owner is distinct from photo.author_hash and p_actor is null then return jsonb_build_object('_status',404,'error','图片不存在或无权访问');
  end if;
  if p_action='ready' then update public.submission_photos set ready=true where id=p_id;
  elsif p_action='remove' then
   if photo.dish_id is not null then return jsonb_build_object('_status',409,'error','已提交的图片不可删除');end if;
   -- Retain the upload quota record even when an abandoned object is removed.
   update public.submission_photos set ready=false where id=p_id;
  elsif p_action not in ('get','published') then return jsonb_build_object('_status',400,'error','图片操作不支持');
  end if;
  if p_action in ('get','published') and not photo.ready then return jsonb_build_object('_status',404,'error','图片未上传完成');end if;
 end if;
 return jsonb_build_object('id',photo.id,'key',photo.object_key,'mime',photo.mime,'dishId',photo.dish_id);
end $$;

create or replace function public.fd_submission_api(p_method text,p_path text,p_body jsonb default '{}',p_owner text default null,p_actor text default null,p_ip text default null) returns jsonb language plpgsql security invoker set search_path='' as $$
declare result jsonb; did integer; ids jsonb:=coalesce(p_body->'photoIds','[]'); cover text; d public.dishes;begin
 if p_path like 'admin/%' and p_actor is null then return jsonb_build_object('_status',403,'error','无管理权限');end if;
 if p_path='dishes' and p_method='POST' then
  if jsonb_typeof(ids)<>'array' or jsonb_array_length(ids)>3 then return jsonb_build_object('_status',400,'error','最多上传 3 张图片');end if;
  -- Serialize attachment and concurrent removal using row locks.
  perform 1 from public.submission_photos where id::text in(select jsonb_array_elements_text(ids)) order by id for update;
  if (select count(*) from public.submission_photos where id::text in(select jsonb_array_elements_text(ids)) and author_hash=p_owner and ready and ((dish_id is null and created_at>=floor(extract(epoch from clock_timestamp())*1000)::bigint-604800000) or dish_id in(select id from public.dishes where request_id=p_body->>'id' and author_hash=p_owner)))<>jsonb_array_length(ids) then return jsonb_build_object('_status',400,'error','图片已失效或不属于本次投稿，请移除后重新上传');end if;
 end if;
 if p_path='admin/dishes' and p_method='PATCH' then
  select * into d from public.dishes where id=(p_body->>'id')::int for update;
  if not found or d.status<>'pending' then return jsonb_build_object('_status',409,'error','此投稿已被处理，请刷新列表');end if;
  if p_body->>'status'='approved' then
   if p_body->>'coverPhotoId' is not null then
    if not exists(select 1 from public.submission_photos where id::text=p_body->>'coverPhotoId' and dish_id=d.id and ready) then return jsonb_build_object('_status',400,'error','请选择此投稿的图片作为封面');end if;
    cover:='/api/dish-cover/'||(p_body->>'coverPhotoId');
   else cover:=p_body->>'coverPath';
    if cover is null or cover !~ '^/media/menu-photos/[a-zA-Z0-9.-]+\.(jpg|jpeg|png|webp)$' then return jsonb_build_object('_status',400,'error','请先选择或上传菜品封面');end if;
   end if;
  end if;
 end if;
 result:=public.fandian_api(p_method,p_path,p_body,p_owner,p_actor,p_ip);
 if coalesce((result->>'_status')::int,200)>=400 then return result;end if;
 if p_path='dishes' and p_method='POST' and result#>>'{dish,mine}'='true' then
  select id into did from public.dishes where request_id=p_body->>'id' and author_hash=p_owner and status='pending';
  if did is null and jsonb_array_length(ids)>0 then return jsonb_build_object('_status',409,'error','这道菜已有待审投稿，请到我的投稿查看；本次图片尚未提交');end if;
  if did is not null then update public.submission_photos set dish_id=did where id::text in(select jsonb_array_elements_text(ids));end if;
 end if;
 if p_path='admin/dishes' and p_method='PATCH' and p_body->>'status'='approved' then
  update public.menu_items set photo_path=cover where source_dish_id=d.id;
  insert into public.audit_log(actor,action,target,note,created_at) values(p_actor,'select-submission-cover',d.id::text,cover,floor(extract(epoch from clock_timestamp())*1000)::bigint);
 end if;
 if p_path='dishes' and p_method='GET' then
  result:=jsonb_set(result,'{mine}',coalesce((select jsonb_agg(v||jsonb_build_object('photos',public.fd_submission_images(case when (v->>'id')::int>=1001 then (v->>'id')::int-1000 else (v->>'id')::int end))) from jsonb_array_elements(result->'mine') v),'[]'));
 elsif p_path='admin/dishes' and p_method='GET' then
  result:=jsonb_set(result,'{dishes}',coalesce((select jsonb_agg(v||jsonb_build_object('photos',public.fd_submission_images((v->>'id')::int))) from jsonb_array_elements(result->'dishes') v),'[]'));
 end if;
 return result;
end $$;
revoke execute on function public.fd_photo(text,uuid,text,text,text,text),public.fd_submission_images(integer),public.fd_submission_api(text,text,jsonb,text,text,text) from public,anon,authenticated;
grant execute on function public.fd_photo(text,uuid,text,text,text,text),public.fd_submission_images(integer),public.fd_submission_api(text,text,jsonb,text,text,text) to service_role;

create or replace function public.fd_snapshot() returns jsonb language sql stable security invoker set search_path='' as $$
 select jsonb_build_object('format','fandian-postgres-backup-v2','createdAt',now(),'tables',jsonb_build_object(
 'menu_items',coalesce((select jsonb_agg(to_jsonb(t) order by id) from public.menu_items t),'[]'),
 'reviews',coalesce((select jsonb_agg(to_jsonb(t) order by id) from public.reviews t),'[]'),
 'dishes',coalesce((select jsonb_agg(to_jsonb(t) order by id) from public.dishes t),'[]'),
 'reports',coalesce((select jsonb_agg(to_jsonb(t) order by id) from public.reports t),'[]'),
 'audit_log',coalesce((select jsonb_agg(to_jsonb(t) order by created_at,id) from public.audit_log t),'[]'),
 'user_favorites',coalesce((select jsonb_agg(to_jsonb(t) order by user_id,menu_id) from public.user_favorites t),'[]'),
 'user_checkins',coalesce((select jsonb_agg(to_jsonb(t) order by user_id,hall_key) from public.user_checkins t),'[]'),
 'review_claims',coalesce((select jsonb_agg(to_jsonb(t) order by author_hash) from public.review_claims t),'[]'),
 'submission_photos',coalesce((select jsonb_agg(to_jsonb(t) order by id) from public.submission_photos t where ready),'[]'),
 'review_versions',coalesce((select jsonb_agg(to_jsonb(t) order by created_at,id) from public.review_versions t),'[]')))
$$;
-- Preview only: additive review images, no original content is overwritten.
alter table public.reviews add column if not exists photo_ids jsonb not null default '[]' check(jsonb_typeof(photo_ids)='array' and jsonb_array_length(photo_ids)<=6);
-- Additive preview migration; no existing content is rewritten.
create table if not exists public.review_photos (
 id uuid primary key, user_id uuid not null, ip_hash text, object_key text not null unique,
 mime text not null check(mime in ('image/jpeg','image/png','image/webp')),
 created_at bigint not null, ready boolean not null default false,
 review_id text references public.reviews(id) on delete set null
);
create index if not exists review_photos_owner on public.review_photos(user_id,created_at);
create index if not exists review_photos_ip on public.review_photos(ip_hash,created_at);
create index if not exists review_photos_review on public.review_photos(review_id);
alter table public.review_photos enable row level security;
revoke all on public.review_photos from anon,authenticated;
grant all on public.review_photos to service_role;
insert into storage.buckets(id,name,public) values('review-photos','review-photos',false) on conflict(id) do nothing;

create or replace function public.fd_review_images(rid text) returns jsonb language sql stable security invoker set search_path='' as $$
 select coalesce(jsonb_agg(jsonb_build_object('id',id,'mime',mime) order by created_at,id),'[]') from public.review_photos where review_id=rid and ready
$$;
create or replace function public.fd_review_photo(p_action text,p_id uuid,p_user uuid default null,p_actor text default null,p_mime text default null,p_ip text default null) returns jsonb language plpgsql security invoker set search_path='' as $$
declare photo public.review_photos; ms bigint:=floor(extract(epoch from clock_timestamp())*1000)::bigint;begin
 if p_action='expired' then
  return jsonb_build_object('photos',coalesce((select jsonb_agg(jsonb_build_object('id',id,'key',object_key)) from (select id,object_key from public.review_photos where review_id is null and created_at<ms-604800000 order by created_at limit 30) q),'[]'));
 end if;
 if p_action='reserve' then
  if p_user is null or p_mime not in ('image/jpeg','image/png','image/webp') then return jsonb_build_object('_status',400,'error','图片信息不正确');end if;
  perform pg_advisory_xact_lock(73021955);
  if (select count(*) from public.review_photos where user_id=p_user and created_at>ms-86400000)>=30 or (p_ip is not null and (select count(*) from public.review_photos where ip_hash=p_ip and created_at>ms-86400000)>=120) then return jsonb_build_object('_status',429,'error','今日图片上传较多，请明天再试');end if;
  insert into public.review_photos(id,user_id,ip_hash,object_key,mime,created_at) values(p_id,p_user,p_ip,p_id::text||case p_mime when 'image/png' then '.png' when 'image/webp' then '.webp' else '.jpg' end,p_mime,ms) returning * into photo;
 else
  select * into photo from public.review_photos where id=p_id for update;
  if not found then return jsonb_build_object('_status',404,'error','图片不存在或已移除');end if;
  if p_action='purge' then
   if photo.review_id is not null or photo.created_at>=ms-604800000 then return jsonb_build_object('_status',409,'error','图片仍在使用');end if;
   delete from public.review_photos where id=p_id;
   return jsonb_build_object('ok',true);
  end if;
  if p_action='published' then
   if not photo.ready or not exists(select 1 from public.reviews r join public.menu_items m on m.id=r.meal_id where m.available and r.status='visible' and r.id=photo.review_id and r.photo_ids ? photo.id::text) then return jsonb_build_object('_status',404,'error','图片暂未公开');end if;
  elsif p_user is distinct from photo.user_id and p_actor is null then return jsonb_build_object('_status',404,'error','图片不存在或无权访问');
  end if;
  if p_action='ready' then update public.review_photos set ready=true where id=p_id;
  elsif p_action='remove' then
   if photo.review_id is not null then return jsonb_build_object('_status',409,'error','已提交的图片不可删除');end if;
   -- Retain the upload quota record even when an abandoned object is removed.
   update public.review_photos set ready=false where id=p_id;
  elsif p_action not in ('get','published') then return jsonb_build_object('_status',400,'error','图片操作不支持');
  end if;
  if p_action in ('get','published') and not photo.ready then return jsonb_build_object('_status',404,'error','图片未上传完成');end if;
 end if;
 return jsonb_build_object('id',photo.id,'key',photo.object_key,'mime',photo.mime,'reviewId',photo.review_id);
end $$;

create or replace function public.fd_review_view(r public.reviews,p_owner text,p_user uuid) returns jsonb
language sql stable security invoker set search_path='' as $$
 select public.fd_review(r,null)||jsonb_build_object('tags',r.tags,'updatedAt',r.updated_at,
 'mine',coalesce(r.user_id=p_user or(r.user_id is null and r.author_hash=p_owner),false),
 'accountBound',r.user_id is not null,'photos',(select coalesce(jsonb_agg(jsonb_build_object('id',p.id) order by ids.n),'[]') from jsonb_array_elements_text(r.photo_ids) with ordinality ids(id,n) join public.review_photos p on p.id::text=ids.id and p.ready and p.review_id=r.id))
 ||case when coalesce(r.user_id=p_user or(r.user_id is null and r.author_hash=p_owner),false) then jsonb_build_object('version',r.version,'moderationNote',r.moderation_note) else '{}'::jsonb end
$$;
create or replace function public.fd_reviews(p_action text,p_body jsonb default '{}',p_owner text default null,p_user uuid default null,p_ip text default null) returns jsonb
language plpgsql security invoker set search_path='' as $$
declare r public.reviews;ms bigint:=floor(extract(epoch from clock_timestamp())*1000)::bigint;mid integer;offst integer;filter text;tag text;rows_json jsonb;mine jsonb;n integer;rate_key text;assigned uuid;reason text;photos jsonb;begin
 if p_action='get' then
  mid:=nullif(p_body->>'mealId','')::integer;offst:=coalesce((p_body->>'offset')::integer,0);filter:=coalesce(p_body->>'rating','all');tag:=coalesce(p_body->>'tag','');
  if offst<0 or offst>1000000 or filter not in ('all','good','neutral','bad','photos') or(tag<>'' and tag not in ('味道好','分量足','性价比高','偏油','偏咸','出餐慢')) then return jsonb_build_object('_status',400,'error','筛选条件不正确');end if;
  select coalesce(jsonb_agg(public.fd_review_view(t,p_owner,p_user) order by t.created_at desc,t.id desc),'[]') into mine from(select * from public.reviews where (user_id=p_user or(user_id is null and author_hash=p_owner)) and(mid is null or meal_id=mid) order by created_at desc,id desc limit 500)t;
  if p_body->>'view'='mine' then return jsonb_build_object('mine',mine);end if;
  select coalesce(jsonb_agg(public.fd_review_view(t,p_owner,p_user)||jsonb_build_object('isHistory',exists(select 1 from public.reviews newer where newer.meal_id=t.meal_id and newer.status='visible' and coalesce(newer.user_id::text,'guest:'||newer.author_hash)=coalesce(t.user_id::text,'guest:'||t.author_hash) and(newer.created_at,newer.id)>(t.created_at,t.id))) order by t.created_at desc,t.id desc),'[]') into rows_json from(
   select rv.* from public.reviews rv join public.menu_items m on m.id=rv.meal_id and m.available
   where rv.status='visible' and(mid is null or rv.meal_id=mid) and(filter='all' or(filter='good' and rv.rating>=4)or(filter='neutral' and rv.rating=3)or(filter='bad' and rv.rating<=2)or(filter='photos' and jsonb_array_length(rv.photo_ids)>0)) and(tag='' or rv.tags ? tag)
   order by rv.created_at desc,rv.id desc limit 20 offset offst)t;
  return jsonb_build_object('reviews',rows_json,'mine',mine,'stats',public.fd_stats(),'offset',offst,
   'total',(select count(*) from public.reviews rv join public.menu_items m on m.id=rv.meal_id and m.available where rv.status='visible' and(mid is null or rv.meal_id=mid)and(filter='all' or(filter='good' and rv.rating>=4)or(filter='neutral' and rv.rating=3)or(filter='bad' and rv.rating<=2)or(filter='photos' and jsonb_array_length(rv.photo_ids)>0))and(tag='' or rv.tags ? tag)),
   'counts',(select jsonb_build_object('all',count(*),'good',count(*) filter(where rv.rating>=4),'neutral',count(*) filter(where rv.rating=3),'bad',count(*) filter(where rv.rating<=2),'photos',count(*) filter(where jsonb_array_length(rv.photo_ids)>0)) from public.reviews rv join public.menu_items m on m.id=rv.meal_id and m.available where rv.status='visible' and(mid is null or rv.meal_id=mid)),
   'tagCounts',(select coalesce(jsonb_agg(to_jsonb(s)),'[]') from(select v.tag,count(*) as count from public.reviews rv join public.menu_items m on m.id=rv.meal_id and m.available cross join lateral jsonb_array_elements_text(rv.tags) v(tag) where rv.status='visible' and(mid is null or rv.meal_id=mid) group by v.tag order by count(*) desc,v.tag)s));
 end if;
 if p_action='delete' then
  select * into r from public.reviews where id=p_body->>'id';
  if r.user_id is not null then return jsonb_build_object('_status',405,'error','账号点评请使用修改功能，历史记录会保留');end if;
  return public.fandian_core('DELETE','reviews',p_body,p_owner,null,p_ip);
 end if;
 if p_user is null then return jsonb_build_object('_status',401,'error','登录后即可发布或修改点评');end if;
 perform pg_advisory_xact_lock(hashtextextended('reviews:'||p_user::text,0));
 if p_action='claim' then
  if p_owner is null then return jsonb_build_object('_status',400,'error','本机标识不可用，无法核验旧点评归属');end if;
  perform pg_advisory_xact_lock(hashtextextended('claim:'||p_owner,0));
  select user_id into assigned from public.review_claims where author_hash=p_owner;
  if assigned is not null and assigned<>p_user then return jsonb_build_object('_status',409,'error','这台浏览器的旧点评已绑定其他账号，不能重复认领');end if;
  insert into public.review_claims values(p_owner,p_user,ms) on conflict(author_hash) do nothing;
  insert into public.review_versions(review_id,actor,action,before_data,created_at) select id,p_user,'claim',to_jsonb(rv),ms from public.reviews rv where user_id is null and author_hash=p_owner;
  update public.reviews set user_id=p_user where user_id is null and author_hash=p_owner;get diagnostics n=row_count;
  insert into public.backup_jobs(key) values('daily:'||to_char(now() at time zone 'Asia/Shanghai','YYYY-MM-DD')) on conflict(key) do nothing;
  return jsonb_build_object('claimed',n);
 end if;
 if p_action not in ('post','patch') then return jsonb_build_object('_status',400,'error','操作不正确');end if;
 if jsonb_typeof(p_body->'rating') is distinct from 'number' or (p_body->>'rating')!~'^[1-5]$' or jsonb_typeof(p_body->'text') is distinct from 'string' or length(p_body->>'text')>2000 or jsonb_typeof(p_body->'tags') is distinct from 'array' then return jsonb_build_object('_status',400,'error','请检查评分、文字和标签');end if;
 if jsonb_array_length(p_body->'tags')>5 or exists(select 1 from jsonb_array_elements(p_body->'tags') v where jsonb_typeof(v)<>'string' or(v#>>'{}') not in ('味道好','分量足','性价比高','偏油','偏咸','出餐慢')) or(select count(distinct value) from jsonb_array_elements(p_body->'tags'))<>jsonb_array_length(p_body->'tags') then return jsonb_build_object('_status',400,'error','最多选择五个不重复的点评标签');end if;
 select * into r from public.reviews where id=p_body->>'id' for update;
 photos:=coalesce(p_body->'photoIds',case when p_action='patch' then r.photo_ids else '[]'::jsonb end,'[]');
 if jsonb_typeof(photos)<>'array' then return jsonb_build_object('_status',400,'error','图片格式不正确');end if;
 if jsonb_array_length(photos)>6 or(select count(distinct value) from jsonb_array_elements(photos))<>jsonb_array_length(photos) then return jsonb_build_object('_status',400,'error','最多上传六张不同的图片');end if;
 -- Authorize the review before inspecting or locking attachments.
 if p_action='patch' and (r.id is null or r.user_id is distinct from p_user) then return jsonb_build_object('_status',403,'error','只能修改自己账号的点评');end if;
 if p_action='post' and r.id is not null and r.user_id is distinct from p_user then return jsonb_build_object('_status',409,'error','点评编号冲突');end if;
 perform 1 from public.review_photos where id::text in(select jsonb_array_elements_text(photos)) order by id for update;
 if (select count(*) from public.review_photos where id::text in(select jsonb_array_elements_text(photos)) and user_id=p_user and ready and ((review_id is null and created_at>=ms-604800000)or review_id=p_body->>'id'))<>jsonb_array_length(photos) then return jsonb_build_object('_status',400,'error','图片已失效或不属于本次点评，请移除后重新上传');end if;
 if p_action='post' then
  if r.id is not null then if r.user_id=p_user then if r.rating=(p_body->>'rating')::int and r.content=btrim(p_body->>'text') and r.tags=p_body->'tags' and r.photo_ids=photos then return jsonb_build_object('review',public.fd_review_view(r,p_owner,p_user));else return jsonb_build_object('_status',409,'error','这次提交已保存过，请刷新后使用修改点评，当前草稿已保留');end if;else return jsonb_build_object('_status',409,'error','点评编号冲突');end if;end if;
  mid:=(p_body->>'mealId')::integer;
  if not exists(select 1 from public.menu_items where id=mid and available) then return jsonb_build_object('_status',404,'error','这道菜暂未供应');end if;
  if exists(select 1 from public.reviews where meal_id=mid and user_id=p_user) then return jsonb_build_object('_status',409,'error','你已点评过这道菜，请修改已有点评');end if;
 else
  if r.id is null or r.user_id is distinct from p_user then return jsonb_build_object('_status',403,'error','只能修改自己账号的点评，请先合并本机旧点评');end if;
  if r.rating=(p_body->>'rating')::int and r.content=btrim(p_body->>'text') and r.tags=p_body->'tags' and r.photo_ids=photos then return jsonb_build_object('review',public.fd_review_view(r,p_owner,p_user));end if;
  if coalesce((p_body->>'version')::integer,0)<>r.version then return jsonb_build_object('_status',409,'error','点评已在其他设备更新，请刷新后再修改');end if;
 end if;
 rate_key:='review-write:'||p_user::text;
 insert into public.rate_limits as rl(key,count,expires_at) values(rate_key,1,((ms/60000)+1)*60000) on conflict(key) do update set count=case when rl.expires_at<=ms then 1 else rl.count+1 end,expires_at=case when rl.expires_at<=ms then excluded.expires_at else rl.expires_at end returning count into n;
 if n>20 then return jsonb_build_object('_status',429,'error','点评操作频繁，请稍后再试');end if;
 reason:=coalesce(p_body->>'_moderation','');
 if p_action='post' then
  insert into public.reviews(id,meal_id,rating,content,author_hash,created_at,status,moderation_note,user_id,tags,updated_at,photo_ids)
   values(p_body->>'id',mid,(p_body->>'rating')::int,btrim(p_body->>'text'),coalesce(p_owner,'account:'||p_user::text),ms,case when reason='' then 'visible' else 'pending' end,reason,p_user,p_body->'tags',ms,photos) returning * into r;
 else
  insert into public.review_versions(review_id,actor,action,before_data,created_at) values(r.id,p_user,'edit',to_jsonb(r),ms);
  update public.reviews set rating=(p_body->>'rating')::int,content=btrim(p_body->>'text'),tags=p_body->'tags',photo_ids=photos,version=version+1,updated_at=ms,
   status=case when r.status='hidden' then 'hidden' when reason<>'' then 'pending' else 'visible' end,
   moderation_note=case when r.status='hidden' then r.moderation_note else reason end,
   moderated_at=case when r.status='hidden' then r.moderated_at else null end,moderated_by=case when r.status='hidden' then r.moderated_by else null end where id=r.id returning * into r;
 end if;
 insert into public.backup_jobs(key) values('daily:'||to_char(now() at time zone 'Asia/Shanghai','YYYY-MM-DD')) on conflict(key) do nothing;
 update public.review_photos set review_id=r.id where id::text in(select jsonb_array_elements_text(photos));
 return jsonb_build_object('review',public.fd_review_view(r,p_owner,p_user));
end $$;

create or replace function public.fd_review_admin_api(p_method text,p_path text,p_body jsonb default '{}',p_owner text default null,p_actor text default null,p_ip text default null) returns jsonb language plpgsql security invoker set search_path='' as $$
declare result jsonb;begin
 result:=public.fandian_api(p_method,p_path,p_body,p_owner,p_actor,p_ip);
 if p_actor is not null and p_path='admin/reviews' and p_method='GET' and result ? 'reviews' then
  result:=jsonb_set(result,'{reviews}',coalesce((select jsonb_agg(v||jsonb_build_object('photos',(select coalesce(jsonb_agg(jsonb_build_object('id',p.id) order by ids.n),'[]') from public.reviews r cross join lateral jsonb_array_elements_text(r.photo_ids) with ordinality ids(id,n) join public.review_photos p on p.id::text=ids.id and p.ready where r.id=v->>'id'))) from jsonb_array_elements(result->'reviews') v),'[]'));
 end if;return result;
end $$;
revoke execute on function public.fd_review_photo(text,uuid,uuid,text,text,text),public.fd_review_images(text),public.fd_review_admin_api(text,text,jsonb,text,text,text) from public,anon,authenticated;
grant execute on function public.fd_review_photo(text,uuid,uuid,text,text,text),public.fd_review_images(text),public.fd_review_admin_api(text,text,jsonb,text,text,text) to service_role;

create or replace function public.fd_snapshot() returns jsonb language sql stable security invoker set search_path='' as $$
 select jsonb_build_object('format','fandian-postgres-backup-v2','createdAt',now(),'tables',jsonb_build_object(
 'menu_items',coalesce((select jsonb_agg(to_jsonb(t) order by id) from public.menu_items t),'[]'),
 'reviews',coalesce((select jsonb_agg(to_jsonb(t) order by id) from public.reviews t),'[]'),
 'dishes',coalesce((select jsonb_agg(to_jsonb(t) order by id) from public.dishes t),'[]'),
 'reports',coalesce((select jsonb_agg(to_jsonb(t) order by id) from public.reports t),'[]'),
 'audit_log',coalesce((select jsonb_agg(to_jsonb(t) order by created_at,id) from public.audit_log t),'[]'),
 'user_favorites',coalesce((select jsonb_agg(to_jsonb(t) order by user_id,menu_id) from public.user_favorites t),'[]'),
 'user_checkins',coalesce((select jsonb_agg(to_jsonb(t) order by user_id,hall_key) from public.user_checkins t),'[]'),
 'review_claims',coalesce((select jsonb_agg(to_jsonb(t) order by author_hash) from public.review_claims t),'[]'),
 'review_photos',coalesce((select jsonb_agg(to_jsonb(t) order by id) from public.review_photos t where ready),'[]'),
 'submission_photos',coalesce((select jsonb_agg(to_jsonb(t) order by id) from public.submission_photos t where ready),'[]'),
 'review_versions',coalesce((select jsonb_agg(to_jsonb(t) order by created_at,id) from public.review_versions t),'[]')))
$$;
-- Preview only. Existing rows, quotas already consumed and backup records are preserved.

create or replace function public.fd_photo(p_action text,p_id uuid,p_owner text default null,p_actor text default null,p_mime text default null,p_ip text default null) returns jsonb language plpgsql security invoker set search_path='' as $$
declare photo public.submission_photos; ms bigint:=floor(extract(epoch from clock_timestamp())*1000)::bigint;begin
 if p_action='expired' then
  return jsonb_build_object('photos',coalesce((select jsonb_agg(jsonb_build_object('id',id,'key',object_key)) from (select id,object_key from public.submission_photos where dish_id is null and created_at<ms-604800000 order by created_at limit 30) q),'[]'));
 end if;
 if p_action='reserve' then
  if p_owner is null or p_mime not in ('image/jpeg','image/png','image/webp') then return jsonb_build_object('_status',400,'error','图片信息不正确');end if;
  perform pg_advisory_xact_lock(73021954);
  if (select count(*) from public.submission_photos where author_hash=p_owner and created_at>ms-86400000)>=12 then return jsonb_build_object('_status',429,'error','近 24 小时图片上传已达 12 张，请稍后再试');end if;
  if p_ip is not null and (select count(*) from public.submission_photos where ip_hash=p_ip and created_at>ms-3600000)>=120 then return jsonb_build_object('_status',429,'error','当前网络上传较集中，请稍后再试；已填写内容会保留');end if;
  insert into public.submission_photos(id,author_hash,ip_hash,object_key,mime,created_at) values(p_id,p_owner,p_ip,p_id::text||case p_mime when 'image/png' then '.png' when 'image/webp' then '.webp' else '.jpg' end,p_mime,ms) returning * into photo;
 else
  select * into photo from public.submission_photos where id=p_id for update;
  if not found then return jsonb_build_object('_status',404,'error','图片不存在或已移除');end if;
  if p_action='purge' then
   if photo.dish_id is not null or photo.created_at>=ms-604800000 then return jsonb_build_object('_status',409,'error','图片仍在使用');end if;
   delete from public.submission_photos where id=p_id;
   return jsonb_build_object('ok',true);
  end if;
  if p_action='published' then
   if not photo.ready or not exists(select 1 from public.menu_items m join public.dishes d on d.id=m.source_dish_id where m.available and d.status='approved' and m.photo_path='/api/dish-cover/'||photo.id::text and d.id=photo.dish_id) then return jsonb_build_object('_status',404,'error','图片暂未公开');end if;
  elsif p_owner is distinct from photo.author_hash and p_actor is null then return jsonb_build_object('_status',404,'error','图片不存在或无权访问');
  end if;
  if p_action='ready' then update public.submission_photos set ready=true where id=p_id;
  elsif p_action='remove' then
   if photo.dish_id is not null then return jsonb_build_object('_status',409,'error','已提交的图片不可删除');end if;
   -- Retain the upload quota record even when an abandoned object is removed.
   update public.submission_photos set ready=false where id=p_id;
  elsif p_action not in ('get','published') then return jsonb_build_object('_status',400,'error','图片操作不支持');
  end if;
  if p_action in ('get','published') and not photo.ready then return jsonb_build_object('_status',404,'error','图片未上传完成');end if;
 end if;
 return jsonb_build_object('id',photo.id,'key',photo.object_key,'mime',photo.mime,'dishId',photo.dish_id);
end $$;

create or replace function public.fd_review_photo(p_action text,p_id uuid,p_user uuid default null,p_actor text default null,p_mime text default null,p_ip text default null) returns jsonb language plpgsql security invoker set search_path='' as $$
declare photo public.review_photos; ms bigint:=floor(extract(epoch from clock_timestamp())*1000)::bigint;begin
 if p_action='expired' then
  return jsonb_build_object('photos',coalesce((select jsonb_agg(jsonb_build_object('id',id,'key',object_key)) from (select id,object_key from public.review_photos where review_id is null and created_at<ms-604800000 order by created_at limit 30) q),'[]'));
 end if;
 if p_action='reserve' then
  if p_user is null or p_mime not in ('image/jpeg','image/png','image/webp') then return jsonb_build_object('_status',400,'error','图片信息不正确');end if;
  perform pg_advisory_xact_lock(73021955);
  if (select count(*) from public.review_photos where user_id=p_user and created_at>ms-86400000)>=30 then return jsonb_build_object('_status',429,'error','近 24 小时图片上传已达 30 张，请稍后再试');end if;
  if p_ip is not null and (select count(*) from public.review_photos where ip_hash=p_ip and created_at>ms-3600000)>=500 then return jsonb_build_object('_status',429,'error','当前网络上传较集中，请稍后再试；已填写内容会保留');end if;
  insert into public.review_photos(id,user_id,ip_hash,object_key,mime,created_at) values(p_id,p_user,p_ip,p_id::text||case p_mime when 'image/png' then '.png' when 'image/webp' then '.webp' else '.jpg' end,p_mime,ms) returning * into photo;
 else
  select * into photo from public.review_photos where id=p_id for update;
  if not found then return jsonb_build_object('_status',404,'error','图片不存在或已移除');end if;
  if p_action='purge' then
   if photo.review_id is not null or photo.created_at>=ms-604800000 then return jsonb_build_object('_status',409,'error','图片仍在使用');end if;
   delete from public.review_photos where id=p_id;
   return jsonb_build_object('ok',true);
  end if;
  if p_action='published' then
   if not photo.ready or not exists(select 1 from public.reviews r join public.menu_items m on m.id=r.meal_id where m.available and r.status='visible' and r.id=photo.review_id and r.photo_ids ? photo.id::text) then return jsonb_build_object('_status',404,'error','图片暂未公开');end if;
  elsif p_user is distinct from photo.user_id and p_actor is null then return jsonb_build_object('_status',404,'error','图片不存在或无权访问');
  end if;
  if p_action='ready' then update public.review_photos set ready=true where id=p_id;
  elsif p_action='remove' then
   if photo.review_id is not null then return jsonb_build_object('_status',409,'error','已提交的图片不可删除');end if;
   -- Retain the upload quota record even when an abandoned object is removed.
   update public.review_photos set ready=false where id=p_id;
  elsif p_action not in ('get','published') then return jsonb_build_object('_status',400,'error','图片操作不支持');
  end if;
  if p_action in ('get','published') and not photo.ready then return jsonb_build_object('_status',404,'error','图片未上传完成');end if;
 end if;
 return jsonb_build_object('id',photo.id,'key',photo.object_key,'mime',photo.mime,'reviewId',photo.review_id);
end $$;

create or replace function public.fd_photo_usage(p_owner text default null,p_user uuid default null) returns jsonb language sql stable security invoker set search_path='' as $$
 select jsonb_build_object('submission',jsonb_build_object('used',(select count(*) from public.submission_photos where author_hash=p_owner and created_at>floor(extract(epoch from clock_timestamp())*1000)::bigint-86400000),'limit',12),'review',case when p_user is null then null else jsonb_build_object('used',(select count(*) from public.review_photos where user_id=p_user and created_at>floor(extract(epoch from clock_timestamp())*1000)::bigint-86400000),'limit',30) end)
$$;
create or replace function public.fd_storage_usage() returns jsonb language sql stable security invoker set search_path='' as $$
 select jsonb_build_object('buckets',coalesce(jsonb_agg(jsonb_build_object('bucket',bucket_id,'files',files,'bytes',bytes)),'[]'),'bytes',coalesce(sum(bytes),0)) from(select bucket_id,count(*) files,sum(coalesce((metadata->>'size')::bigint,0)) bytes from storage.objects where bucket_id in ('menu-photos','submission-photos','review-photos','fandian-backups') group by bucket_id) t
$$;
revoke execute on function public.fd_photo_usage(text,uuid),public.fd_storage_usage() from public,anon,authenticated;
grant execute on function public.fd_photo_usage(text,uuid),public.fd_storage_usage() to service_role;
commit;
