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
