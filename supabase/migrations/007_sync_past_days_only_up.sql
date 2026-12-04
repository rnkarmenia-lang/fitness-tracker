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
