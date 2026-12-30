-- Disdetta in autonomia, avviso alla lista d'attesa, email a chi compra un buono regalo

-- nuovo tipo di record: iscrizione disdetta
alter table public.records drop constraint if exists records_kind_check;
alter table public.records add constraint records_kind_check check (kind in ('booking','history','waitlist','voucher','trbooking','settings','cancelled'));

-- codice segreto per ogni iscrizione (va nel link "Disdici o cambia data" delle email)
alter table public.records add column if not exists token text;
update public.records set token = replace(gen_random_uuid()::text, '-', '') where token is null;
alter table public.records alter column token set default replace(gen_random_uuid()::text, '-', '');

-- conferma d'iscrizione (ora con il link per disdire)
create or replace function public.mail_customer(p_id text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r public.records; c jsonb;
begin
  select * into r from public.records where id = p_id and kind = 'booking' for update;
  if r.id is null or r.mailed_c_at is not null or r.created_at < now() - interval '15 minutes' then return null; end if;
  if coalesce(r.data->>'email','') !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then return null; end if;
  select data->(r.data->>'c') into c from public.content where key = 'courses';
  update public.records set mailed_c_at = now() where id = r.id;
  return jsonb_build_object('b', r.data, 'c', c, 'id', r.id, 'tok', r.token);
end $$;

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

-- pagina "Disdici": dati dell'iscrizione (solo con il link dell'email)
create or replace function public.pub_cancel_info(p_id text, p_tok text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r public.records; c jsonb; sdate text; days int;
begin
  if coalesce(p_tok,'') = '' then raise exception 'LINK'; end if;
  select * into r from public.records where id = p_id and kind = 'booking' and token = p_tok;
  if r.id is null then
    if exists (select 1 from public.records where kind = 'cancelled' and data->>'orig' = p_id and token = p_tok) then
      return jsonb_build_object('cancelled', true); end if;
    raise exception 'LINK';
  end if;
  c := public._courses()->(r.data->>'c');
  sdate := c->'s'->((r.data->>'i')::int)->>0;
  days := sdate::date - (now() at time zone 'Europe/Rome')::date;
  return jsonb_build_object('code', r.data->>'code', 'nome', r.data->>'nome', 'course', coalesce(c->>'name',''), 'cid', r.data->>'c',
    'date', sdate, 'hours', c->'s'->((r.data->>'i')::int)->>1, 'status', r.data->>'status', 'pay', r.data->>'pay',
    'dep', coalesce((c->>'dep')::numeric, 0), 'days', days, 'early', days >= 7, 'past', days < 0);
end $$;

-- disdetta: libera il posto e conserva una copia per la segreteria (rimborso, statistiche)
create or replace function public.pub_cancel(p_id text, p_tok text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r public.records; c jsonb; sdate text; days int; early boolean; nid text;
begin
  if coalesce(p_tok,'') = '' then raise exception 'LINK'; end if;
  select * into r from public.records where id = p_id and kind = 'booking' and token = p_tok for update;
  if r.id is null then raise exception 'LINK'; end if;
  c := public._courses()->(r.data->>'c');
  sdate := c->'s'->((r.data->>'i')::int)->>0;
  days := sdate::date - (now() at time zone 'Europe/Rome')::date;
  if days < 0 then raise exception 'PASSATO'; end if;
  early := days >= 7;
  perform pg_advisory_xact_lock(hashtext('course:' || (r.data->>'c') || ':' || (r.data->>'i')));
  delete from public.records where id = r.id;
  insert into public.records(kind, data, token)
  values ('cancelled', r.data || jsonb_build_object('orig', r.id, 'date', sdate, 'courseName', c->>'name', 'days', days, 'early', early,
          'cancelledAt', (extract(epoch from now())*1000)::bigint), p_tok)
  returning id into nid;
  -- buono regalo: se la disdetta è in tempo torna valido
  if early and r.data->>'pay' = 'gift' and coalesce(r.data->>'gift','') <> '' then
    update public.records set data = data - 'used' - 'usedAt' where kind = 'voucher' and data->>'code' = r.data->>'gift';
  end if;
  return jsonb_build_object('id', nid, 'early', early, 'days', days);
end $$;

-- una sola email dopo la disdetta: segreteria, cliente e lista d'attesa di quella data
create or replace function public.cancel_claim(p_id text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r public.records; ns jsonb; wl jsonb;
begin
  select * into r from public.records where id = p_id and kind = 'cancelled' for update;
  if r.id is null or r.mailed_at is not null or r.created_at < now() - interval '15 minutes' then return null; end if;
  update public.records set mailed_at = now() where id = r.id;
  select data into ns from public.records where kind = 'settings' and id = 'ns';
  select coalesce(jsonb_agg(jsonb_build_object('nome', w.data->>'nome', 'email', w.data->>'email') order by w.created_at), '[]'::jsonb) into wl
    from public.records w where w.kind = 'waitlist' and w.data->>'c' = r.data->>'c' and (w.data->>'i')::int = (r.data->>'i')::int
      and coalesce(w.data->>'email','') ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$';
  return jsonb_build_object('b', r.data, 'c', public._courses()->(r.data->>'c'), 'staff', ns->>'to', 'waitlist', wl);
end $$;

-- buono regalo: email a chi lo compra con IBAN e causale (una sola volta, nei primi 15 minuti)
create or replace function public.gift_customer(p_id text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r public.records; price numeric; name text; q jsonb := (select data from public.content where key = 'prices');
begin
  select * into r from public.records where id = p_id and kind = 'voucher' for update;
  if r.id is null or r.mailed_c_at is not null or r.created_at < now() - interval '15 minutes' then return null; end if;
  if coalesce(r.data->>'email','') !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then return null; end if;
  if r.data->>'c' = 'soc-ord' then price := (q->>'ord')::numeric; name := 'Iscrizione al club · socio ordinario';
  elsif r.data->>'c' = 'soc-freq' then price := (q->>'freq')::numeric; name := 'Iscrizione al club · socio frequentatore';
  elsif r.data->>'c' = 'soc-donna' then price := coalesce((q->>'donna')::numeric, 120); name := 'Iscrizione al club · socio ordinario donne';
  else price := (public._courses()->(r.data->>'c')->>'price')::numeric; name := public._courses()->(r.data->>'c')->>'name'; end if;
  update public.records set mailed_c_at = now() where id = r.id;
  return jsonb_build_object('g', r.data, 'price', coalesce(price, 0), 'name', coalesce(name, 'Buono regalo'));
end $$;

revoke execute on function public.pub_cancel_info(text,text), public.pub_cancel(text,text), public.cancel_claim(text), public.gift_customer(text) from public;
grant execute on function public.pub_cancel_info(text,text), public.pub_cancel(text,text), public.cancel_claim(text), public.gift_customer(text) to anon, authenticated;
