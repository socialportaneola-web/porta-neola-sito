-- =====================================================================
--  Campo di Tiro Porta Neola · database del sito (Supabase)
--  Da incollare UNA VOLTA in Supabase → SQL Editor → Run.
--  Si può rieseguire: non cancella i dati già salvati.
-- =====================================================================

-- ---------- TABELLE ----------
create table if not exists public.staff (
  email      text primary key check (email = lower(email)),
  name       text not null,
  role       text not null check (role in ('admin','seg')),
  status     text not null default 'invited' check (status in ('invited','active','off')),
  created_at timestamptz not null default now()
);

-- contenuti pubblici del sito (corsi e date, eventi, istruttori, orari, prezzi…)
create table if not exists public.content (
  key        text primary key,
  data       jsonb not null,
  updated_at timestamptz not null default now(),
  updated_by text
);

-- dati riservati: iscrizioni, storico allievi, lista d'attesa, buoni, prenotazioni allenamenti, impostazioni
create table if not exists public.records (
  id         text primary key default gen_random_uuid()::text,
  kind       text not null check (kind in ('booking','history','waitlist','voucher','trbooking','settings','cancelled','receipt')),
  data       jsonb not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists records_kind_idx on public.records(kind);

create or replace function public.touch_updated() returns trigger language plpgsql as $$
begin new.updated_at := now(); return new; end $$;
drop trigger if exists records_touch on public.records;
create trigger records_touch before update on public.records for each row execute function public.touch_updated();
drop trigger if exists content_touch on public.content;
create trigger content_touch before update on public.content for each row execute function public.touch_updated();

-- ---------- RUOLI ----------
-- ruolo di chi è collegato (null = nessun accesso). Gli amministratori devono aver fatto la verifica in due passaggi.
create or replace function public.my_role() returns text
language sql stable security definer set search_path = public as $$
  select s.role from public.staff s
  where s.email = lower(coalesce(auth.jwt()->>'email',''))
    and s.status <> 'off'
    and (s.role <> 'admin' or coalesce(auth.jwt()->>'aal','') = 'aal2')
$$;
create or replace function public.is_staff() returns boolean language sql stable as $$ select public.my_role() is not null $$;
create or replace function public.is_admin() returns boolean language sql stable as $$ select public.my_role() = 'admin' $$;

-- chi sono (serve al sito subito dopo il login, anche prima della verifica in due passaggi)
create or replace function public.whoami() returns jsonb
language plpgsql security definer set search_path = public as $$
declare r public.staff;
begin
  select * into r from public.staff where email = lower(coalesce(auth.jwt()->>'email',''));
  if r.email is null or r.status = 'off' then return null; end if;
  if r.status = 'invited' then update public.staff set status = 'active' where email = r.email; r.status := 'active'; end if;
  return to_jsonb(r);
end $$;

-- ---------- SICUREZZA (RLS) ----------
alter table public.staff   enable row level security;
alter table public.content enable row level security;
alter table public.records enable row level security;

drop policy if exists staff_read  on public.staff;
drop policy if exists staff_admin on public.staff;
create policy staff_read  on public.staff for select to authenticated
  using (public.is_admin() or email = lower(coalesce(auth.jwt()->>'email','')));
create policy staff_admin on public.staff for all to authenticated
  using (public.is_admin()) with check (public.is_admin());

drop policy if exists content_read  on public.content;
drop policy if exists content_write on public.content;
create policy content_read  on public.content for select to anon, authenticated using (true);
create policy content_write on public.content for all to authenticated
  using (public.is_staff()) with check (public.is_staff());

drop policy if exists records_staff on public.records;
create policy records_staff on public.records for all to authenticated
  using (public.is_staff()) with check (public.is_staff());

-- permessi sulle tabelle (i progetti Supabase recenti non li danno in automatico)
grant usage on schema public to anon, authenticated;
grant select on public.content to anon, authenticated;
grant insert, update, delete on public.content to authenticated;
grant select, insert, update, delete on public.records, public.staff to authenticated;
revoke all on public.records from anon;
revoke all on public.staff   from anon;

-- ---------- FUNZIONI PUBBLICHE (sito) ----------
create or replace function public._today() returns text language sql stable as $$
  select to_char((now() at time zone 'Europe/Rome')::date, 'YYYY-MM-DD') $$;
create or replace function public._s(v text, n int default 120) returns text language sql immutable as $$
  select left(btrim(coalesce(v,'')), n) $$;
create or replace function public._courses() returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce((select data from public.content where key = 'courses'), '{}'::jsonb) $$;

-- posti occupati, senza dati personali
create or replace function public.pub_slots() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'b',  coalesce((select jsonb_agg(jsonb_build_object('c', data->>'c', 'i', (data->>'i')::int, 'r', data->'rent'->>'id', 's', data->>'status'))
                    from public.records where kind = 'booking'), '[]'::jsonb),
    'tb', coalesce((select jsonb_agg(data->>'slot') from public.records where kind = 'trbooking'), '[]'::jsonb)
  ) $$;

-- esito del corso basico per un codice fiscale: 'ok' | 'ko' | 'none'
create or replace function public.pub_prereq(p_cf text, p_course text) returns text
language sql stable security definer set search_path = public as $$
  select case
    when exists (select 1 from public.records where kind='history' and data->>'cf' = upper(p_cf) and data->>'course' = p_course and data->>'esito' = 'ok') then 'ok'
    when exists (select 1 from public.records where kind='history' and data->>'cf' = upper(p_cf) and data->>'course' = p_course and data->>'esito' = 'ko') then 'ko'
    else 'none' end $$;

-- controllo di un buono regalo (solo i campi necessari)
create or replace function public.pub_gift_check(p_code text) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('code', data->>'code', 'c', data->>'c', 'status', data->>'status',
                            'used', case when coalesce(data->>'used','') <> '' then 'si' end, 'exp', data->'exp')
  from public.records where kind = 'voucher' and data->>'code' = upper(btrim(p_code)) limit 1 $$;

create or replace function public._uniq_code(p_kind text, p_base text) returns text
language plpgsql stable security definer set search_path = public as $$
declare c text := p_base; k int := 2;
begin
  while exists (select 1 from public.records where kind = p_kind and data->>'code' = c) loop
    c := p_base || '-' || k; k := k + 1;
  end loop;
  return c;
end $$;

-- iscrizione a un corso dal sito
create or replace function public.pub_book(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  cs jsonb := public._courses();
  cid text := p->>'c'; i int := (p->>'i')::int;
  course jsonb; sess jsonb; sdate text; cap int; taken int;
  pre text; pst text; st text; g record; gift text := nullif(upper(btrim(coalesce(p->>'gift',''))), '');
  rent jsonb := null; rr jsonb; rid text := nullif(p->'rent'->>'id','');
  code text; d jsonb; rid_out text; cf text := upper(regexp_replace(coalesce(p->>'cf',''), '\s', '', 'g'));
begin
  course := cs->cid;
  if course is null or coalesce((course->>'visible')::boolean, false) = false then raise exception 'CORSO'; end if;
  sess := course->'s'->i;
  if sess is null then raise exception 'DATA'; end if;
  sdate := sess->>0;
  if sdate < public._today() then raise exception 'DATA'; end if;
  if cf !~ '^[A-Z0-9]{16}$' then raise exception 'CF'; end if;
  if public._s(p->>'nome') = '' or public._s(p->>'cognome') = '' or public._s(p->>'tel') = '' then raise exception 'DATI'; end if;

  perform pg_advisory_xact_lock(hashtext('course:' || cid || ':' || i));
  cap := (sess->>2)::int;
  select count(*) into taken from public.records where kind = 'booking' and data->>'c' = cid and (data->>'i')::int = i;
  if taken >= cap then raise exception 'PIENO'; end if;

  if rid is not null then
    select x into rr from jsonb_array_elements(coalesce((select data from public.content where key='rentals'),'[]'::jsonb)) x where x->>'id' = rid;
    if rr is null or not (coalesce(rr->'courses','[]'::jsonb) ? cid) then raise exception 'NOLEGGIO'; end if;
    if coalesce(rr->'block','[]'::jsonb) ? sdate then raise exception 'NOLEGGIO'; end if;
    perform pg_advisory_xact_lock(hashtext('rent:' || rid || ':' || sdate));
    if (select count(*) from public.records b where b.kind='booking' and b.data->'rent'->>'id' = rid
          and (cs->(b.data->>'c')->'s'->((b.data->>'i')::int)->>0) = sdate) >= coalesce((rr->>'qty')::int,0) then
      raise exception 'NOLEGGIO'; end if;
    rent := jsonb_build_object('id', rr->>'id', 'name', rr->>'name', 'price', (rr->>'price')::numeric);
  end if;

  pre := nullif(course->>'pre','');
  if pre is not null and (pre = cid or cs->pre is null) then pre := null; end if;
  if pre is not null then
    pst := public.pub_prereq(cf, pre);
    if pst = 'ko' then raise exception 'PREREQ'; end if;
  end if;

  if gift is not null then
    select id, data into g from public.records where kind='voucher' and data->>'code' = gift for update;
    if g.id is null or g.data->>'status' <> 'ok' or coalesce(g.data->>'used','') <> '' or g.data->>'c' <> cid
       or (g.data->>'exp' is not null and (g.data->>'exp')::bigint < (extract(epoch from now())*1000)::bigint) then
      raise exception 'BUONO'; end if;
  end if;

  st := case when pre is not null and pst <> 'ok' then 'req' when gift is not null then 'ok' else 'wait' end;
  code := public._uniq_code('booking', coalesce(nullif(regexp_replace(upper(public._s(p->>'code',60)), '[^A-Z0-9.\-]', '', 'g'),''), 'ALLIEVO'));
  d := jsonb_build_object(
    'code', code, 'c', cid, 'i', i,
    'nome', public._s(p->>'nome'), 'cognome', public._s(p->>'cognome'), 'tel', public._s(p->>'tel',40),
    'email', public._s(p->>'email'), 'cf', cf, 'status', st,
    'at', (extract(epoch from now())*1000)::bigint,
    'when', case when st = 'req' then public._s(p->>'when',300) else '' end,
    'pay', case when gift is not null then 'gift' else 'bank' end,
    'gift', gift, 'fresh', true, 'rent', rent);
  insert into public.records(kind, data) values ('booking', d) returning id into rid_out;
  if gift is not null then
    update public.records set data = data || jsonb_build_object('used', code, 'usedAt', (extract(epoch from now())*1000)::bigint) where id = g.id;
  end if;
  return jsonb_build_object('id', rid_out, 'data', d);
end $$;

-- lista d'attesa
create or replace function public.pub_wait(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare cs jsonb := public._courses(); cid text := p->>'c'; i int := (p->>'i')::int; d jsonb; nid text; pos int;
begin
  if cs->cid->'s'->i is null then raise exception 'DATA'; end if;
  if public._s(p->>'nome') = '' or public._s(p->>'tel') = '' then raise exception 'DATI'; end if;
  d := jsonb_build_object('id', gen_random_uuid()::text, 'cf', upper(public._s(p->>'cf',16)), 'c', cid, 'i', i,
        'nome', public._s(p->>'nome'), 'cognome', public._s(p->>'cognome'), 'tel', public._s(p->>'tel',40),
        'email', public._s(p->>'email'), 'ts', public._today());
  insert into public.records(kind, data) values ('waitlist', d) returning id into nid;
  select count(*) into pos from public.records where kind='waitlist' and data->>'c' = cid and (data->>'i')::int = i;
  return jsonb_build_object('id', nid, 'data', d, 'pos', pos);
end $$;

-- prenotazione allenamento
create or replace function public.pub_train(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare sl jsonb; sid text := p->>'slot'; n int; code text; d jsonb; nid text;
begin
  select x into sl from jsonb_array_elements(coalesce((select data from public.content where key='trainings'),'[]'::jsonb)) x where x->>'id' = sid;
  if sl is null or sl->>'date' < public._today() then raise exception 'TURNO'; end if;
  if public._s(p->>'nome') = '' or public._s(p->>'tel') = '' then raise exception 'DATI'; end if;
  perform pg_advisory_xact_lock(hashtext('train:' || sid));
  select count(*) into n from public.records where kind='trbooking' and data->>'slot' = sid;
  if n >= coalesce((sl->>'cap')::int, 0) then raise exception 'PIENO'; end if;
  loop
    code := 'AL-' || upper(substr(md5(random()::text), 1, 4));
    exit when not exists (select 1 from public.records where kind='trbooking' and data->>'code' = code);
  end loop;
  d := jsonb_build_object('code', code, 'slot', sid, 'nome', public._s(p->>'nome'), 'cognome', public._s(p->>'cognome'),
        'tel', public._s(p->>'tel',40), 'email', '', 'disc', public._s(p->>'disc',20), 'card', public._s(p->>'card',40), 'fresh', true);
  insert into public.records(kind, data) values ('trbooking', d) returning id into nid;
  return jsonb_build_object('id', nid, 'data', d);
end $$;

-- richiesta di buono regalo
create or replace function public.pub_gift(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare cs jsonb := public._courses(); cid text := p->>'c'; code text; d jsonb; nid text; q jsonb := (select data from public.content where key = 'prices');
begin
  if cid = 'soc-donna' and not (coalesce((q->>'donna')::numeric, 120) > 0 and coalesce(nullif(q->>'donnaTo',''), '2027-12-31') >= to_char(now() at time zone 'Europe/Rome', 'YYYY-MM-DD')) then raise exception 'CORSO'; end if;
  if cid not in ('soc-ord','soc-freq','soc-donna') and (cs->cid is null or coalesce((cs->cid->>'visible')::boolean,false) = false) then raise exception 'CORSO'; end if;
  if public._s(p->>'nome') = '' or public._s(p->>'email') = '' or public._s(p->>'dest') = '' then raise exception 'DATI'; end if;
  code := public._uniq_code('voucher', coalesce(nullif(regexp_replace(upper(public._s(p->>'code',60)), '[^A-Z0-9.\-]', '', 'g'),''), 'REGALO'));
  d := jsonb_build_object('code', code, 'c', cid,
        'dest', public._s(p->>'dest'), 'destCog', public._s(p->>'destCog'), 'firma', public._s(p->>'firma'), 'msg', public._s(p->>'msg',160),
        'nome', public._s(p->>'nome'), 'cognome', public._s(p->>'cognome'), 'email', public._s(p->>'email'), 'tel', public._s(p->>'tel',40),
        'to', case when p->>'to' = 'dest' then 'dest' else 'me' end, 'destMail', public._s(p->>'destMail'),
        'status', 'req', 'at', (extract(epoch from now())*1000)::bigint, 'pay', 'bank');
  insert into public.records(kind, data) values ('voucher', d) returning id into nid;
  return jsonb_build_object('id', nid, 'data', d);
end $$;

-- ---------- PERMESSI SULLE FUNZIONI ----------
revoke execute on all functions in schema public from public, anon;
grant execute on function public.pub_slots(), public.pub_prereq(text,text), public.pub_gift_check(text),
  public.pub_book(jsonb), public.pub_wait(jsonb), public.pub_train(jsonb), public.pub_gift(jsonb)
  to anon, authenticated;
grant execute on function public.whoami(), public.my_role(), public.is_staff(), public.is_admin() to authenticated;

-- ---------- PRIMO AMMINISTRATORE ----------
insert into public.staff(email, name, role, status)
values ('socialportaneola@gmail.com', 'Dania', 'admin', 'invited')
on conflict (email) do nothing;
-- ---------- EMAIL (Resend) ----------
alter table public.records add column if not exists mailed_at timestamptz;

-- una sola notifica per ogni nuova iscrizione/prenotazione/richiesta, solo nei primi 15 minuti,
-- e solo agli indirizzi dello staff salvati nelle impostazioni (mai a indirizzi scelti da chi chiama)
create or replace function public.mail_claim(p_id text) returns text
language plpgsql security definer set search_path = public as $$
declare r public.records; ns jsonb; flag text;
begin
  select * into r from public.records where id = p_id for update;
  if r.id is null or r.mailed_at is not null or r.created_at < now() - interval '15 minutes' then return null; end if;
  if r.kind not in ('booking','trbooking','voucher','receipt') then return null; end if;
  select data into ns from public.records where kind = 'settings' and id = 'ns';
  if ns is null or coalesce(ns->>'to','') = '' then return null; end if;
  flag := case r.kind when 'booking' then 'course' when 'trbooking' then 'train' when 'receipt' then 'course' else null end;
  if flag is not null and coalesce((ns->>flag)::boolean, true) = false then return null; end if;
  update public.records set mailed_at = now() where id = r.id;
  return ns->>'to';
end $$;
revoke execute on function public.mail_claim(text) from public;
grant execute on function public.mail_claim(text) to anon, authenticated;

-- ---------- EMAIL AI CLIENTI ----------
alter table public.records add column if not exists mailed_c_at timestamptz;
alter table public.records add column if not exists reminded_at timestamptz;

-- impostazioni riservate (nessuno le legge dal sito: solo le funzioni del database)
create table if not exists public.app_config (key text primary key, value text not null);
alter table public.app_config enable row level security;
revoke all on public.app_config from anon, authenticated;
insert into public.app_config(key, value) values ('cron_secret', replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', ''))
on conflict (key) do nothing;

-- conferma d'iscrizione: una sola volta, nei primi 15 minuti, all'email scritta nell'iscrizione
create or replace function public.mail_customer(p_id text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r public.records; c jsonb;
begin
  select * into r from public.records where id = p_id and kind = 'booking' for update;
  if r.id is null or r.mailed_c_at is not null or r.created_at < now() - interval '15 minutes' then return null; end if;
  if coalesce(r.data->>'email','') !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then return null; end if;
  select data->(r.data->>'c') into c from public.content where key = 'courses';
  update public.records set mailed_c_at = now() where id = r.id;
  return jsonb_build_object('b', r.data, 'c', c);
end $$;
revoke execute on function public.mail_customer(text) from public;
grant execute on function public.mail_customer(text) to anon, authenticated;

-- promemoria del giorno prima: ogni ora controlla se a Roma sono le 9 e manda i promemoria per i corsi di domani
create extension if not exists pg_net;
create extension if not exists pg_cron;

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
    select r.id, r.data b, cs->(r.data->>'c') c from public.records r
    where r.kind = 'booking' and r.reminded_at is null and r.data->>'status' = 'ok'
      and coalesce(r.data->>'email','') ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'
      and cs->(r.data->>'c')->'s'->((r.data->>'i')::int)->>0 = tomorrow
  ), upd as (update public.records set reminded_at = now() where id in (select id from due) returning id)
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'b', b, 'c', c)), '[]'::jsonb), count(*) into items, n from due;
  if n > 0 then
    perform net.http_post(
      url := 'https://www.aspnroma.com/api/mail',
      body := jsonb_build_object('cron', (select value from public.app_config where key = 'cron_secret'), 'items', items),
      headers := '{"Content-Type":"application/json"}'::jsonb);
  end if;
  return n;
end $$;
revoke execute on function public.cron_reminders() from public, anon, authenticated;

select cron.unschedule('promemoria-corsi') where exists (select 1 from cron.job where jobname = 'promemoria-corsi');
select cron.schedule('promemoria-corsi', '0 * * * *', 'select public.cron_reminders()');
-- l'amministratore può dare una nuova password provvisoria a un account dello staff
create extension if not exists pgcrypto with schema extensions;
create or replace function public.admin_set_password(p_email text, p_password text) returns boolean
language plpgsql security definer set search_path = public, extensions as $$
begin
  if not public.is_admin() then raise exception 'NON_AUTORIZZATO'; end if;
  if length(coalesce(p_password, '')) < 8 then raise exception 'PASSWORD_CORTA'; end if;
  if not exists (select 1 from public.staff where email = lower(p_email)) then raise exception 'NON_STAFF'; end if;
  update auth.users set encrypted_password = extensions.crypt(p_password, extensions.gen_salt('bf')), updated_at = now()
  where lower(email) = lower(p_email);
  return found;
end $$;
revoke execute on function public.admin_set_password(text, text) from public, anon;
grant execute on function public.admin_set_password(text, text) to authenticated;
