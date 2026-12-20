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
