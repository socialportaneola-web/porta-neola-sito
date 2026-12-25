-- Sito online su www.aspnroma.com: i promemoria e il riepilogo notturno chiamano il nuovo indirizzo.
-- Da eseguire una volta in Supabase > SQL Editor.

-- promemoria del giorno prima (ora con il link per disdire)
create or replace function public.cron_reminders() returns int
language plpgsql security definer set search_path = public, extensions as $$
declare ns jsonb; cs jsonb; tomorrow text; items jsonb; n int;
begin
  if extract(hour from (now() at time zone 'Europe/Rome')) <> 9 then return 0; end if;
  select data into ns from public.records where kind = 'settings' and id = 'ns';
  if ns is not null and coalesce((ns->>'rem')::boolean, true) = false then return 0; end if;
  select data into cs from public.content where key = 'courses';
  tomorrow := to_char((now() at time zone 'Europe/Rome')::date + 1, 'YYYY-MM-DD');
  with due as (
    select r.id, r.token, r.data b, cs->(r.data->>'c') c from public.records r
    where r.kind = 'booking' and r.reminded_at is null and r.data->>'status' = 'ok'
      and coalesce(r.data->>'email','') ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'
      and cs->(r.data->>'c')->'s'->((r.data->>'i')::int)->>0 = tomorrow
  ), upd as (update public.records set reminded_at = now() where id in (select id from due) returning id)
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'tok', token, 'b', b, 'c', c)), '[]'::jsonb), count(*) into items, n from due;
  if n > 0 then
    perform net.http_post(
      url := 'https://www.aspnroma.com/api/mail',
      body := jsonb_build_object('cron', (select value from public.app_config where key = 'cron_secret'), 'items', items),
      headers := '{"Content-Type":"application/json"}'::jsonb);
  end if;
  return n;
end $$;
revoke execute on function public.cron_reminders() from public, anon, authenticated;

-- ogni ora controlla se è il momento del riepilogo e chiede al sito di inviarlo (una sola volta al giorno)
create or replace function public.cron_summary() returns text
language plpgsql security definer set search_path = public, extensions as $$
declare ns jsonb; h int; dow int; today text;
begin
  select data into ns from public.records where kind = 'settings' and id = 'ns';
  if ns is null or coalesce(ns->>'to','') = '' or coalesce(ns->>'sum','daily') = 'off' then return 'spento'; end if;
  h := extract(hour from (now() at time zone 'Europe/Rome'));
  dow := extract(isodow from (now() at time zone 'Europe/Rome'));
  if coalesce(ns->>'sum','daily') = 'weekly' then
    if not (dow = 1 and h = 7) then return 'non ora'; end if;
  elsif h <> 23 then return 'non ora'; end if;
  today := to_char((now() at time zone 'Europe/Rome')::date, 'YYYY-MM-DD');
  if exists (select 1 from public.app_config where key = 'summary_last' and value = today) then return 'già inviato'; end if;
  insert into public.app_config(key, value) values ('summary_last', today) on conflict (key) do update set value = excluded.value;
  perform net.http_post(
    url := 'https://www.aspnroma.com/api/mail',
    body := jsonb_build_object('cron', (select value from public.app_config where key = 'cron_secret'), 'summary', coalesce(ns->>'sum','daily')),
    headers := '{"Content-Type":"application/json"}'::jsonb);
  return 'inviato';
end $$;
revoke execute on function public.cron_summary() from public, anon, authenticated;
