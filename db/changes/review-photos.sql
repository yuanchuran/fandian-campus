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
