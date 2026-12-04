-- Fitness Tracker database schema.
-- Run once in Supabase: SQL Editor -> New query -> paste all -> Run.
-- Safe to run again: everything uses "if not exists" / "or replace".

create extension if not exists pgcrypto;

-- ---------- Profile (one row per user) ----------
create table if not exists public.profiles (
  user_id            uuid primary key references auth.users(id) on delete cascade,
  username           text not null,
  email              text,
  sex                text check (sex in ('male','female')),
  birth_date         date,
  height_cm          numeric,
  start_weight_kg    numeric,
  activity_factor    numeric default 1.3,
  target_weight_kg   numeric,
  target_date        date,
  -- Manual overrides; null means "use the suggested value"
  deficit_override   integer,
  kcal_override      integer,
  protein_override   integer,
  fat_override       integer,
  carbs_override     integer,
  fibre_g            integer default 30,
  step_goal          integer default 10000,
  sync_token         text,
  completed          boolean default false,
  updated_at         timestamptz default now()
);
create unique index if not exists profiles_username_lower on public.profiles (lower(username));

-- ---------- Foods (your cache of database foods + your own foods), values per 100 g ----------
create table if not exists public.foods (
  id            uuid primary key default gen_random_uuid(),
  user_id       uuid not null default auth.uid() references auth.users(id) on delete cascade,
  source        text not null check (source in ('off','usda','mfp','mine')),
  source_id     text not null,
  barcode       text,
  name          text not null,
  brand         text,
  serving_name  text,
  serving_g     numeric,
  kcal          numeric,
  protein       numeric,
  carbs         numeric,
  fat           numeric,
  fibre         numeric,
  sugar         numeric,
  sat_fat       numeric,
  sodium_mg     numeric,
  last_used     timestamptz,
  created_at    timestamptz default now(),
  unique (user_id, source, source_id)
);
create index if not exists foods_user_barcode on public.foods (user_id, barcode);
create index if not exists foods_user_last_used on public.foods (user_id, last_used desc);

-- ---------- My meals (recipes) ----------
create table if not exists public.meals (
  id             uuid primary key default gen_random_uuid(),
  user_id        uuid not null default auth.uid() references auth.users(id) on delete cascade,
  name           text not null,
  total_g        numeric,
  portions       numeric default 1,
  created_at     timestamptz default now()
);
create table if not exists public.meal_ingredients (
  id        uuid primary key default gen_random_uuid(),
  user_id   uuid not null default auth.uid() references auth.users(id) on delete cascade,
  meal_id   uuid not null references public.meals(id) on delete cascade,
  food_id   uuid not null references public.foods(id) on delete restrict,
  grams     numeric not null
);

-- ---------- Diary (nutrients copied at the time of logging) ----------
create table if not exists public.diary_entries (
  id            uuid primary key default gen_random_uuid(),
  user_id       uuid not null default auth.uid() references auth.users(id) on delete cascade,
  date          date not null,
  meal          text not null check (meal in ('breakfast','lunch','snacks','dinner')),
  food_id       uuid references public.foods(id) on delete set null,
  meal_id       uuid references public.meals(id) on delete set null,
  name          text not null,
  amount_label  text,
  grams         numeric,
  kcal          numeric default 0,
  protein       numeric default 0,
  carbs         numeric default 0,
  fat           numeric default 0,
  fibre         numeric,
  sugar         numeric,
  sat_fat       numeric,
  sodium_mg     numeric,
  source        text,
  created_at    timestamptz default now()
);
create index if not exists diary_user_date on public.diary_entries (user_id, date);

-- ---------- Activity ----------
create table if not exists public.workouts (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null default auth.uid() references auth.users(id) on delete cascade,
  date        date not null,
  type        text not null,
  minutes     integer not null,
  kcal        integer,
  notes       text,
  created_at  timestamptz default now()
);
create index if not exists workouts_user_date on public.workouts (user_id, date);

create table if not exists public.daily_activity (
  user_id    uuid not null default auth.uid() references auth.users(id) on delete cascade,
  date       date not null,
  steps      integer,
  km         numeric,
  synced_at  timestamptz default now(),
  primary key (user_id, date)
);

-- ---------- Weight ----------
create table if not exists public.weights (
  user_id  uuid not null default auth.uid() references auth.users(id) on delete cascade,
  date     date not null,
  kg       numeric not null,
  note     text,
  primary key (user_id, date)
);

create table if not exists public.photos (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null default auth.uid() references auth.users(id) on delete cascade,
  date        date not null,
  path        text not null,
  created_at  timestamptz default now()
);

create table if not exists public.goal_history (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null default auth.uid() references auth.users(id) on delete cascade,
  date        date not null,
  kcal        integer,
  protein     integer,
  fat         integer,
  carbs       integer,
  fibre       integer,
  reason      text,
  created_at  timestamptz default now()
);

-- ---------- Row-level security: every table is yours only ----------
do $$
declare t text;
begin
  foreach t in array array['profiles','foods','meals','meal_ingredients','diary_entries','workouts','daily_activity','weights','photos','goal_history']
  loop
    execute format('alter table public.%I enable row level security', t);
    execute format('drop policy if exists own_rows on public.%I', t);
    execute format('create policy own_rows on public.%I for all to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid())', t);
    execute format('grant select, insert, update, delete on public.%I to authenticated', t);
  end loop;
end $$;

-- ---------- New sign-ups get a profile row automatically ----------
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.profiles (user_id, username, email)
  values (new.id, coalesce(nullif(new.raw_user_meta_data->>'username',''), split_part(new.email,'@',1)), new.email)
  on conflict (user_id) do nothing;
  return new;
end $$;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();

-- Profile rows for accounts that existed before this script
insert into public.profiles (user_id, username, email)
select id, coalesce(nullif(raw_user_meta_data->>'username',''), split_part(email,'@',1)), email
from auth.users
on conflict (user_id) do nothing;

-- ---------- Added after phase 2: liquids (ml) and pack sizes ----------
alter table public.foods add column if not exists unit text default 'g';
alter table public.foods add column if not exists pack_g numeric;
alter table public.foods add column if not exists pack_name text;

-- ---------- Sign in with username: returns the email for a username ----------
create or replace function public.email_for_username(p_username text) returns text
language sql security definer set search_path = public stable as $$
  select email from public.profiles where lower(username) = lower(p_username) limit 1;
$$;
revoke all on function public.email_for_username(text) from public;
grant execute on function public.email_for_username(text) to anon, authenticated;

-- ---------- Added in phase 4: Apple Watch sync (see migrations/003_activity_sync.sql) ----------
create unique index if not exists profiles_sync_token on public.profiles (sync_token) where sync_token is not null;

create or replace function public.sync_activity(p_token text, p_steps numeric, p_km numeric default null,
                                                p_date date default null, p_tz text default 'Asia/Nicosia')
returns text language plpgsql security definer set search_path = public as $$
declare uid uuid; d date;
begin
  if p_token is null or length(p_token) < 20 then raise exception 'Missing or invalid token'; end if;
  select user_id into uid from public.profiles where sync_token = p_token;
  if uid is null then raise exception 'Unknown token. Make a new one in the app and paste it into the Shortcut.'; end if;
  if p_steps is null or p_steps < 0 or p_steps > 200000 then raise exception 'Steps look wrong: %', p_steps; end if;
  d := coalesce(p_date, (now() at time zone coalesce(nullif(p_tz, ''), 'Asia/Nicosia'))::date);
  insert into public.daily_activity (user_id, date, steps, km, synced_at)
  values (uid, d, round(p_steps)::int, round(p_km, 2), now())
  on conflict (user_id, date) do update
    set steps = excluded.steps, km = coalesce(excluded.km, public.daily_activity.km), synced_at = now();
  return 'Saved ' || round(p_steps)::int || ' steps for ' || d;
end $$;
revoke all on function public.sync_activity(text, numeric, numeric, date, text) from public;
grant execute on function public.sync_activity(text, numeric, numeric, date, text) to anon, authenticated;

-- ---------- Added in phase 5: goal weight + progress photos (see migrations/004_weight_and_photos.sql) ----------
-- Each Profile save records the weight the calorie goals start from.
alter table public.goal_history add column if not exists kg numeric;

-- Private bucket for progress photos. Files live under <your user id>/...
insert into storage.buckets (id, name, public) values ('photos', 'photos', false)
on conflict (id) do nothing;

drop policy if exists "photos own folder" on storage.objects;
create policy "photos own folder" on storage.objects for all to authenticated
  using (bucket_id = 'photos' and (storage.foldername(name))[1] = auth.uid()::text)
  with check (bucket_id = 'photos' and (storage.foldername(name))[1] = auth.uid()::text);

-- Watch sync, two sources: the Shortcut sends the Watch's totals (p_steps, p_km) and the iPhone's
-- (p_steps2, p_km2). The higher of each is saved. Health has both devices' records but the Shortcut
-- can't de-duplicate them, and the Watch sends its records to the iPhone in batches, so either
-- device alone can lag. The higher of the two never double counts and tracks Health's own total.
-- Old Shortcuts that send only p_steps / p_km keep working. Safe to run more than once.
drop function if exists public.sync_activity(text, numeric, numeric, date, text);
drop function if exists public.sync_activity(text, numeric, numeric, date, text, numeric, numeric);

create function public.sync_activity(p_token text, p_steps numeric, p_km numeric default null,
                                     p_date date default null, p_tz text default 'Asia/Nicosia',
                                     p_steps2 numeric default null, p_km2 numeric default null)
returns text language plpgsql security definer set search_path = public as $$
declare uid uuid; d date; st numeric; km numeric;
begin
  if p_token is null or length(p_token) < 20 then raise exception 'Missing or invalid token'; end if;
  select user_id into uid from public.profiles where sync_token = p_token;
  if uid is null then raise exception 'Unknown token. Make a new one in the app and paste it into the Shortcut.'; end if;
  st := greatest(coalesce(p_steps, 0), coalesce(p_steps2, 0));
  km := case when p_km is null and p_km2 is null then null else greatest(coalesce(p_km, 0), coalesce(p_km2, 0)) end;
  if st < 0 or st > 200000 then raise exception 'Steps look wrong: %', st; end if;
  d := coalesce(p_date, (now() at time zone coalesce(nullif(p_tz, ''), 'Asia/Nicosia'))::date);
  insert into public.daily_activity (user_id, date, steps, km, synced_at)
  values (uid, d, round(st)::int, round(km, 2), now())
  on conflict (user_id, date) do update
    set steps = excluded.steps, km = coalesce(excluded.km, public.daily_activity.km), synced_at = now();
  return 'Saved ' || round(st)::int || ' steps for ' || d;
end $$;
revoke all on function public.sync_activity(text, numeric, numeric, date, text, numeric, numeric) from public;
grant execute on function public.sync_activity(text, numeric, numeric, date, text, numeric, numeric) to anon, authenticated;

-- Watch sync: the reply now shows each device's total, e.g. "Saved 6872 steps for 2026-12-03 (Watch 3300, iPhone 6872)",
-- so a wrong source filter in the Shortcut is easy to spot. Also rejects a distance over 150 km, which can only be
-- a step count sent in a km field. Same signature as 005. Safe to run more than once.
create or replace function public.sync_activity(p_token text, p_steps numeric, p_km numeric default null,
                                                p_date date default null, p_tz text default 'Asia/Nicosia',
                                                p_steps2 numeric default null, p_km2 numeric default null)
returns text language plpgsql security definer set search_path = public as $$
declare uid uuid; d date; st numeric; km numeric;
begin
  if p_token is null or length(p_token) < 20 then raise exception 'Missing or invalid token'; end if;
  select user_id into uid from public.profiles where sync_token = p_token;
  if uid is null then raise exception 'Unknown token. Make a new one in the app and paste it into the Shortcut.'; end if;
  st := greatest(coalesce(p_steps, 0), coalesce(p_steps2, 0));
  km := case when p_km is null and p_km2 is null then null else greatest(coalesce(p_km, 0), coalesce(p_km2, 0)) end;
  if st < 0 or st > 200000 then raise exception 'Steps look wrong: %', st; end if;
  if km is not null and (km < 0 or km > 150) then
    raise exception 'Distance looks wrong: % km (Watch %, iPhone %). Check p_km and p_km2 in the Shortcut.', km, p_km, p_km2;
  end if;
  d := coalesce(p_date, (now() at time zone coalesce(nullif(p_tz, ''), 'Asia/Nicosia'))::date);
  insert into public.daily_activity (user_id, date, steps, km, synced_at)
  values (uid, d, round(st)::int, round(km, 2), now())
  on conflict (user_id, date) do update
    set steps = excluded.steps, km = coalesce(excluded.km, public.daily_activity.km), synced_at = now();
  return 'Saved ' || round(st)::int || ' steps for ' || d
      || ' (Watch ' || coalesce(round(p_steps)::int::text, '-') || ', iPhone ' || coalesce(round(p_steps2)::int::text, '-') || ')';
end $$;
revoke all on function public.sync_activity(text, numeric, numeric, date, text, numeric, numeric) from public;
grant execute on function public.sync_activity(text, numeric, numeric, date, text, numeric, numeric) to anon, authenticated;

-- Watch sync: a re-sync of a past day (the morning "Sync Yesterday" Shortcut sends p_date) can only raise
-- that day's steps and km, never lower them, so an empty Health read can't wipe a finished day.
-- Today's syncs replace the value as before. Same signature as 005/006. Safe to run more than once.
create or replace function public.sync_activity(p_token text, p_steps numeric, p_km numeric default null,
                                                p_date date default null, p_tz text default 'Asia/Nicosia',
                                                p_steps2 numeric default null, p_km2 numeric default null)
returns text language plpgsql security definer set search_path = public as $$
declare uid uuid; d date; today date; st numeric; km numeric; past boolean;
begin
  if p_token is null or length(p_token) < 20 then raise exception 'Missing or invalid token'; end if;
  select user_id into uid from public.profiles where sync_token = p_token;
  if uid is null then raise exception 'Unknown token. Make a new one in the app and paste it into the Shortcut.'; end if;
  st := greatest(coalesce(p_steps, 0), coalesce(p_steps2, 0));
  km := case when p_km is null and p_km2 is null then null else greatest(coalesce(p_km, 0), coalesce(p_km2, 0)) end;
  if st < 0 or st > 200000 then raise exception 'Steps look wrong: %', st; end if;
  if km is not null and (km < 0 or km > 150) then
    raise exception 'Distance looks wrong: % km (Watch %, iPhone %). Check p_km and p_km2 in the Shortcut.', km, p_km, p_km2;
  end if;
  today := (now() at time zone coalesce(nullif(p_tz, ''), 'Asia/Nicosia'))::date;
  d := coalesce(p_date, today);
  if d > today then raise exception 'Date is in the future: %', d; end if;
  past := d < today;
  insert into public.daily_activity (user_id, date, steps, km, synced_at)
  values (uid, d, round(st)::int, round(km, 2), now())
  on conflict (user_id, date) do update
    set steps = case when past then greatest(public.daily_activity.steps, excluded.steps) else excluded.steps end,
        km = case when excluded.km is null then public.daily_activity.km
                  when past then greatest(coalesce(public.daily_activity.km, 0), excluded.km)
                  else excluded.km end,
        synced_at = now();
  return 'Saved ' || (select steps from public.daily_activity where user_id = uid and date = d) || ' steps for ' || d
      || ' (Watch ' || coalesce(round(p_steps)::int::text, '-') || ', iPhone ' || coalesce(round(p_steps2)::int::text, '-') || ')';
end $$;
revoke all on function public.sync_activity(text, numeric, numeric, date, text, numeric, numeric) from public;
grant execute on function public.sync_activity(text, numeric, numeric, date, text, numeric, numeric) to anon, authenticated;
