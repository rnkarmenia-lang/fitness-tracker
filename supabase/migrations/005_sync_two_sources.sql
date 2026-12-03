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
