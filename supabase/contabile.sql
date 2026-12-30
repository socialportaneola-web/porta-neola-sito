-- Contabile del bonifico: chi si iscrive online la carica dal sito, la segreteria la vede nell'area staff.
-- Da eseguire una volta in Supabase: SQL Editor → incolla → Run

-- 1) spazio privato per i file (max 8 MB, solo immagini e PDF)
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('contabili', 'contabili', false, 8388608, array['image/jpeg','image/png','image/webp','image/heic','image/heif','application/pdf'])
on conflict (id) do update set public = false, file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;

-- 2) si può caricare solo nella cartella della propria iscrizione: <id iscrizione>/<codice segreto>/file
create or replace function public._rcpt_ok(p_name text) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.records r
    where r.kind = 'booking' and r.id = split_part(p_name, '/', 1)
      and coalesce(r.token, '') <> '' and r.token = split_part(p_name, '/', 2)
      and r.data->>'status' in ('wait', 'req', 'ok'))
$$;
grant execute on function public._rcpt_ok(text) to anon, authenticated;

drop policy if exists contabili_insert on storage.objects;
create policy contabili_insert on storage.objects for insert to anon, authenticated
  with check (bucket_id = 'contabili' and public._rcpt_ok(name));
drop policy if exists contabili_staff_read on storage.objects;
create policy contabili_staff_read on storage.objects for select to authenticated
  using (bucket_id = 'contabili' and public.is_staff());
drop policy if exists contabili_staff_del on storage.objects;
create policy contabili_staff_del on storage.objects for delete to authenticated
  using (bucket_id = 'contabili' and public.is_staff());

-- 3) codice segreto dell'iscrizione appena fatta (solo nelle prime 2 ore)
create or replace function public.pub_tok(p_id text) returns text
language sql security definer set search_path = public as $$
  select token from public.records where id = p_id and kind = 'booking' and created_at > now() - interval '2 hours'
$$;
revoke execute on function public.pub_tok(text) from public;
grant execute on function public.pub_tok(text) to anon, authenticated;

-- 4) riepilogo per la pagina "Carica la contabile" (link dall'email)
create or replace function public.pub_rcpt_info(p_id text, p_tok text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare r public.records; c jsonb;
begin
  if coalesce(p_tok, '') = '' then raise exception 'LINK'; end if;
  select * into r from public.records where id = p_id and kind = 'booking' and token = p_tok;
  if r.id is null then raise exception 'LINK'; end if;
  c := public._courses()->(r.data->>'c');
  return jsonb_build_object('code', r.data->>'code', 'nome', r.data->>'nome', 'cognome', r.data->>'cognome', 'status', r.data->>'status',
    'pay', r.data->>'pay', 'course', c->>'name', 'date', c->'s'->((r.data->>'i')::int)->>0, 'dep', c->>'dep',
    'has', exists (select 1 from public.records x where x.kind = 'receipt' and x.data->>'bid' = r.id));
end $$;
revoke execute on function public.pub_rcpt_info(text, text) from public;
grant execute on function public.pub_rcpt_info(text, text) to anon, authenticated;

-- 5) registra la contabile caricata (al massimo 5 per iscrizione)
create or replace function public.pub_receipt(p_id text, p_tok text, p_path text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r public.records; nid text;
begin
  if coalesce(p_tok, '') = '' then raise exception 'LINK'; end if;
  select * into r from public.records where id = p_id and kind = 'booking' and token = p_tok;
  if r.id is null then raise exception 'LINK'; end if;
  if split_part(p_path, '/', 1) <> p_id or split_part(p_path, '/', 2) <> p_tok then raise exception 'FILE'; end if;
  if not exists (select 1 from storage.objects o where o.bucket_id = 'contabili' and o.name = p_path) then raise exception 'FILE'; end if;
  if (select count(*) from public.records x where x.kind = 'receipt' and x.data->>'bid' = r.id) >= 5 then raise exception 'TROPPI'; end if;
  insert into public.records(kind, data) values ('receipt', jsonb_build_object('bid', r.id, 'code', r.data->>'code', 'path', p_path,
    'at', (extract(epoch from now())*1000)::bigint, 'nome', r.data->>'nome', 'cognome', r.data->>'cognome')) returning id into nid;
  return jsonb_build_object('id', nid);
end $$;
revoke execute on function public.pub_receipt(text, text, text) from public;
grant execute on function public.pub_receipt(text, text, text) to anon, authenticated;

-- 6) avviso email allo staff anche per le contabili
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
-- Porta Neola · correzione contabili
-- Permette di registrare le contabili caricate (tipo 'receipt').
-- Tiene tutti i tipi già usati nel database: non cancella e non modifica dati.
do $$
declare kinds text;
begin
  select string_agg(quote_literal(k), ',') into kinds from (
    select unnest(array['booking','history','waitlist','voucher','trbooking','settings','cancelled','receipt']) k
    union select distinct kind from public.records
  ) t;
  alter table public.records drop constraint if exists records_kind_check;
  execute 'alter table public.records add constraint records_kind_check check (kind in (' || kinds || '))';
end $$;
