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
