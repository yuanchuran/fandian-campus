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
