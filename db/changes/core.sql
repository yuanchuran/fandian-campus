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
