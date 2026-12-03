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
