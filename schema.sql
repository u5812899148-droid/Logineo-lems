-- LOGINEO.LEMS database setup for Supabase
-- Run the whole file in Supabase Dashboard > SQL Editor.
create extension if not exists pgcrypto;

create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  username text not null unique check (char_length(username) between 3 and 18),
  skin text not null default '🧑‍🚀',
  games_played integer not null default 0,
  wins integer not null default 0,
  created_at timestamptz not null default now()
);
create table if not exists public.wallets (
  user_id uuid primary key references auth.users(id) on delete cascade,
  balance integer not null default 100 check (balance >= 0),
  updated_at timestamptz not null default now()
);
create table if not exists public.shop_items (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  icon text not null,
  price integer not null default 0 check (price >= 0),
  active boolean not null default true
);
create table if not exists public.inventory (
  user_id uuid references auth.users(id) on delete cascade,
  item_id uuid references public.shop_items(id) on delete cascade,
  purchased_at timestamptz not null default now(),
  primary key(user_id,item_id)
);
create table if not exists public.user_roles (
  user_id uuid primary key references auth.users(id) on delete cascade,
  role text not null check (role in ('admin','player')) default 'player'
);
create table if not exists public.bans (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  reason text not null,
  banned_until timestamptz not null,
  created_by uuid not null references auth.users(id),
  created_at timestamptz not null default now()
);
create table if not exists public.site_settings (
  id integer primary key check(id=1),
  maintenance boolean not null default false
);
insert into public.site_settings(id,maintenance) values(1,false) on conflict(id) do nothing;
create table if not exists public.coin_ledger (
  id bigint generated always as identity primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  delta integer not null,
  reason text not null,
  actor uuid references auth.users(id),
  created_at timestamptz not null default now()
);

insert into public.shop_items(name,icon,price) values
('Starter','🧑‍🚀',0),('Fuchs','🦊',80),('Panda','🐼',120),('Robot','🤖',160),
('Frosch','🐸',200),('Einhorn','🦄',250),('Drache','🐲',400)
on conflict do nothing;

create or replace function public.is_admin()
returns boolean language sql stable security definer set search_path=public
as $$ select exists(select 1 from public.user_roles where user_id=auth.uid() and role='admin'); $$;

create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path=public
as $$
declare uname text;
begin
  uname := coalesce(new.raw_user_meta_data->>'username','Spieler');
  insert into public.profiles(id,username) values(new.id,uname);
  insert into public.wallets(user_id,balance) values(new.id,100);
  insert into public.inventory(user_id,item_id)
    select new.id,id from public.shop_items where name='Starter' limit 1;
  insert into public.user_roles(user_id,role) values(new.id,'player');
  insert into public.coin_ledger(user_id,delta,reason) values(new.id,100,'Startguthaben');
  return new;
end; $$;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
for each row execute procedure public.handle_new_user();

alter table public.profiles enable row level security;
alter table public.wallets enable row level security;
alter table public.shop_items enable row level security;
alter table public.inventory enable row level security;
alter table public.user_roles enable row level security;
alter table public.bans enable row level security;
alter table public.site_settings enable row level security;
alter table public.coin_ledger enable row level security;

create policy "Profiles readable to signed in" on public.profiles for select to authenticated using(true);
create policy "Users update own profile" on public.profiles for update to authenticated using(auth.uid()=id) with check(auth.uid()=id);
create policy "Own wallet read" on public.wallets for select to authenticated using(auth.uid()=user_id);
create policy "Active shop items read" on public.shop_items for select to authenticated using(active=true);
create policy "Own inventory read" on public.inventory for select to authenticated using(auth.uid()=user_id);
create policy "Own role read" on public.user_roles for select to authenticated using(auth.uid()=user_id);
create policy "Maintenance read" on public.site_settings for select to authenticated using(true);
create policy "Own ledger read" on public.coin_ledger for select to authenticated using(auth.uid()=user_id);

create or replace function public.purchase_shop_item(p_item_id uuid)
returns void language plpgsql security definer set search_path=public
as $$
declare item public.shop_items%rowtype;
begin
 if auth.uid() is null then raise exception 'Nicht angemeldet'; end if;
 select * into item from public.shop_items where id=p_item_id and active=true;
 if not found then raise exception 'Item nicht gefunden'; end if;
 if exists(select 1 from public.inventory where user_id=auth.uid() and item_id=p_item_id) then raise exception 'Bereits gekauft'; end if;
 update public.wallets set balance=balance-item.price,updated_at=now()
 where user_id=auth.uid() and balance>=item.price;
 if not found then raise exception 'Nicht genug L-Coins'; end if;
 insert into public.inventory(user_id,item_id) values(auth.uid(),p_item_id);
 insert into public.coin_ledger(user_id,delta,reason) values(auth.uid(),-item.price,'Shop: '||item.name);
end; $$;

create or replace function public.equip_shop_item(p_item_id uuid)
returns void language plpgsql security definer set search_path=public
as $$
declare icon_value text;
begin
 select s.icon into icon_value from public.shop_items s join public.inventory i on i.item_id=s.id
 where s.id=p_item_id and i.user_id=auth.uid() and s.active=true;
 if icon_value is null then raise exception 'Item nicht im Inventar'; end if;
 update public.profiles set skin=icon_value where id=auth.uid();
end; $$;

create or replace function public.record_game_result(p_game text,p_score integer)
returns void language plpgsql security definer set search_path=public
as $$
declare reward integer;
begin
 if auth.uid() is null then raise exception 'Nicht angemeldet'; end if;
 -- Fixed capped rewards; client cannot choose an arbitrary coin amount.
 reward := case when p_game='Tic Tac Toe' then 10 when p_game='Memory' then 20 when p_game='Snake' then 5 else 0 end;
 if reward=0 then raise exception 'Unbekanntes Spiel'; end if;
 update public.wallets set balance=balance+reward,updated_at=now() where user_id=auth.uid();
 update public.profiles set games_played=games_played+1 where id=auth.uid();
 insert into public.coin_ledger(user_id,delta,reason) values(auth.uid(),reward,'Spielbelohnung: '||p_game);
end; $$;

create or replace function public.my_active_ban()
returns table(banned_until timestamptz) language sql security definer set search_path=public
as $$ select b.banned_until from public.bans b where b.user_id=auth.uid() and b.banned_until>now() order by b.banned_until desc limit 1; $$;

create or replace function public.admin_ban_user(p_user_id uuid,p_hours integer,p_reason text)
returns void language plpgsql security definer set search_path=public
as $$
begin
 if not public.is_admin() then raise exception 'Keine Berechtigung'; end if;
 if p_hours<1 or p_hours>8760 then raise exception 'Ungültige Dauer'; end if;
 insert into public.bans(user_id,reason,banned_until,created_by)
 values(p_user_id,left(p_reason,500),now()+make_interval(hours=>p_hours),auth.uid());
end; $$;

create or replace function public.admin_adjust_coins(p_user_id uuid,p_delta integer)
returns void language plpgsql security definer set search_path=public
as $$
begin
 if not public.is_admin() then raise exception 'Keine Berechtigung'; end if;
 if p_delta=0 or abs(p_delta)>100000 then raise exception 'Ungültige Änderung'; end if;
 update public.wallets set balance=balance+p_delta,updated_at=now()
 where user_id=p_user_id and balance+p_delta>=0;
 if not found then raise exception 'Spieler nicht gefunden oder Kontostand wäre negativ'; end if;
 insert into public.coin_ledger(user_id,delta,reason,actor) values(p_user_id,p_delta,'Admin-Anpassung',auth.uid());
end; $$;

create or replace function public.admin_toggle_maintenance()
returns boolean language plpgsql security definer set search_path=public
as $$
declare new_value boolean;
begin
 if not public.is_admin() then raise exception 'Keine Berechtigung'; end if;
 update public.site_settings set maintenance=not maintenance where id=1 returning maintenance into new_value;
 return new_value;
end; $$;

revoke all on function public.admin_ban_user(uuid,integer,text) from public;
revoke all on function public.admin_adjust_coins(uuid,integer) from public;
revoke all on function public.admin_toggle_maintenance() from public;
grant execute on function public.purchase_shop_item(uuid) to authenticated;
grant execute on function public.equip_shop_item(uuid) to authenticated;
grant execute on function public.record_game_result(text,integer) to authenticated;
grant execute on function public.my_active_ban() to authenticated;
grant execute on function public.admin_ban_user(uuid,integer,text) to authenticated;
grant execute on function public.admin_adjust_coins(uuid,integer) to authenticated;
grant execute on function public.admin_toggle_maintenance() to authenticated;
