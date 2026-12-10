-- Pagella dopo il corso avanzato: linee di dinamico, Bronzo, gare di club (compilata dalla segreteria nello storico allievi)

-- per il Bronzo: 'si' = via libera, 'no' = avanzato fatto ma Bronzo non ancora (o pagella da compilare), 'none' = avanzato non in archivio
create or replace function public.pub_pagella(p_cf text) returns text
language sql stable security definer set search_path = public as $$
  select case
    when exists (select 1 from public.records where kind = 'history' and data->>'cf' = upper(p_cf) and data->'pag'->>'bronzo' = 'si') then 'si'
    when exists (select 1 from public.records where kind = 'history' and data->>'cf' = upper(p_cf) and data->>'course' = 'avanzato-pistola' and data->>'esito' = 'ok') then 'no'
    else 'none' end $$;
revoke execute on function public.pub_pagella(text) from public;
grant execute on function public.pub_pagella(text) to anon, authenticated;

create or replace function public.pub_book(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  cs jsonb := public._courses();
  cid text := p->>'c'; i int := (p->>'i')::int;
  course jsonb; sess jsonb; sdate text; cap int; taken int;
  pre text; pst text; st text; g record; gift text := nullif(upper(btrim(coalesce(p->>'gift',''))), '');
  rent jsonb := null; rr jsonb; rid text := nullif(p->'rent'->>'id','');
  code text; d jsonb; rid_out text; pg text; cf text := upper(regexp_replace(coalesce(p->>'cf',''), '\s', '', 'g'));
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

  -- Bronzo: serve il via libera nella pagella dell'avanzato
  pg := null;
  if cid = 'bronzo' then
    pg := public.pub_pagella(cf);
    if pg = 'no' then raise exception 'PAGELLA'; end if;
  end if;

  st := case when (pre is not null and pst <> 'ok') or pg = 'none' then 'req' when gift is not null then 'ok' else 'wait' end;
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

revoke execute on function public.pub_book(jsonb) from public;
grant execute on function public.pub_book(jsonb) to anon, authenticated;
