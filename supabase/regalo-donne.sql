-- Buono regalo "Socio ordinario donne" (quota scontata)
-- Da eseguire una volta in Supabase: SQL Editor → incolla → Run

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

revoke execute on function public.gift_customer(text) from public;
grant execute on function public.pub_gift(jsonb), public.gift_customer(text) to anon, authenticated;
