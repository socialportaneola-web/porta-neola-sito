-- Riepilogo con copia dei dati (backup) via email: ogni notte alle 23 o ogni lunedì alle 7 (Area staff → Contenuti → Notifiche email)

-- tutti i dati per il riepilogo, letti solo dal sito con la chiave segreta
create or replace function public.cron_dump(p_secret text) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if p_secret is null or p_secret <> (select value from public.app_config where key = 'cron_secret') then raise exception 'NON_AUTORIZZATO'; end if;
  return jsonb_build_object(
    'ns',        (select data from public.records where kind = 'settings' and id = 'ns'),
    'courses',   (select data from public.content where key = 'courses'),
    'trainings', (select data from public.content where key = 'trainings'),
    'records',   (select coalesce(jsonb_agg(jsonb_build_object('kind', kind, 'data', data, 'created_at', created_at) order by created_at), '[]'::jsonb)
                  from public.records where kind in ('booking','trbooking','waitlist','history','voucher')));
end $$;
revoke execute on function public.cron_dump(text) from public;
grant execute on function public.cron_dump(text) to anon, authenticated;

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
    url := 'https://porta-neola-sito.pages.dev/api/mail',
    body := jsonb_build_object('cron', (select value from public.app_config where key = 'cron_secret'), 'summary', coalesce(ns->>'sum','daily')),
    headers := '{"Content-Type":"application/json"}'::jsonb);
  return 'inviato';
end $$;
revoke execute on function public.cron_summary() from public, anon, authenticated;

select cron.unschedule('riepilogo-backup') where exists (select 1 from cron.job where jobname = 'riepilogo-backup');
select cron.schedule('riepilogo-backup', '5 * * * *', 'select public.cron_summary()');
