-- Notifiche push sul telefono (clienti e staff)
create table if not exists public.push_subs (
  endpoint    text primary key,
  p256dh      text not null,
  auth        text not null,
  kind        text not null check (kind in ('pub','staff')),
  codes       text[] not null default '{}',
  news        boolean not null default true,
  staff_email text,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
alter table public.push_subs enable row level security;  -- nessun accesso diretto: solo tramite le funzioni qui sotto

-- cliente: attiva le notifiche (facoltativo: collega un'iscrizione per il promemoria)
create or replace function public.pub_push_sub(p_endpoint text, p_p256dh text, p_auth text, p_code text default null, p_news boolean default true)
returns void language plpgsql security definer set search_path = public as $$
begin
  if p_endpoint !~ '^https://' or length(p_endpoint) > 1000 or length(coalesce(p_p256dh,'')) not between 20 and 200
     or length(coalesce(p_auth,'')) not between 8 and 100 or length(coalesce(p_code,'')) > 60 then
    raise exception 'DATI';
  end if;
  insert into public.push_subs(endpoint, p256dh, auth, kind, codes, news)
  values (p_endpoint, p_p256dh, p_auth, 'pub', case when p_code is null then '{}'::text[] else array[p_code] end, coalesce(p_news, true))
  on conflict (endpoint) do update set
    p256dh = excluded.p256dh, auth = excluded.auth,
    news = public.push_subs.news or excluded.news,
    codes = case when p_code is null or p_code = any(public.push_subs.codes) then public.push_subs.codes
                 else (array_append(public.push_subs.codes, p_code))[greatest(coalesce(array_length(public.push_subs.codes,1),0) - 18, 1):] end,
    updated_at = now()
  where public.push_subs.kind = 'pub';
end $$;

create or replace function public.pub_push_unsub(p_endpoint text) returns void
language sql security definer set search_path = public as $$
  delete from public.push_subs where endpoint = p_endpoint and kind = 'pub';
$$;

-- staff: attiva le notifiche su questo dispositivo
create or replace function public.staff_push_sub(p_endpoint text, p_p256dh text, p_auth text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_staff() then raise exception 'NON_AUTORIZZATO'; end if;
  if p_endpoint !~ '^https://' or length(p_endpoint) > 1000 then raise exception 'DATI'; end if;
  insert into public.push_subs(endpoint, p256dh, auth, kind, staff_email, news)
  values (p_endpoint, p_p256dh, p_auth, 'staff', lower(auth.jwt()->>'email'), false)
  on conflict (endpoint) do update set p256dh = excluded.p256dh, auth = excluded.auth, kind = 'staff',
    staff_email = excluded.staff_email, codes = '{}', news = false, updated_at = now();
end $$;

create or replace function public.staff_push_unsub(p_endpoint text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_staff() then raise exception 'NON_AUTORIZZATO'; end if;
  delete from public.push_subs where endpoint = p_endpoint;
end $$;

create or replace function public.staff_push_count() returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_staff() then raise exception 'NON_AUTORIZZATO'; end if;
  return jsonb_build_object(
    'news',  (select count(*) from public.push_subs where kind = 'pub' and news),
    'pub',   (select count(*) from public.push_subs where kind = 'pub'),
    'staff', (select count(*) from public.push_subs where kind = 'staff'));
end $$;

-- usate solo dal sito (Cloudflare), con la chiave segreta dei promemoria
create or replace function public.push_targets(p_secret text, p_kind text, p_code text default null)
returns table(endpoint text, p256dh text, auth text, staff_email text)
language plpgsql security definer set search_path = public as $$
begin
  if p_secret is null or p_secret <> (select value from public.app_config where key = 'cron_secret') then raise exception 'NON_AUTORIZZATO'; end if;
  return query select s.endpoint, s.p256dh, s.auth, s.staff_email from public.push_subs s
    where (p_kind = 'staff' and s.kind = 'staff')
       or (p_kind = 'news'  and s.kind = 'pub' and s.news)
       or (p_kind = 'code'  and s.kind = 'pub' and p_code = any(s.codes));
end $$;

create or replace function public.push_gone(p_secret text, p_endpoint text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if p_secret is null or p_secret <> (select value from public.app_config where key = 'cron_secret') then raise exception 'NON_AUTORIZZATO'; end if;
  delete from public.push_subs where endpoint = p_endpoint;
end $$;

revoke execute on function public.pub_push_sub(text,text,text,text,boolean), public.pub_push_unsub(text),
  public.staff_push_sub(text,text,text), public.staff_push_unsub(text), public.staff_push_count(),
  public.push_targets(text,text,text), public.push_gone(text,text) from public;
grant execute on function public.pub_push_sub(text,text,text,text,boolean), public.pub_push_unsub(text),
  public.push_targets(text,text,text), public.push_gone(text,text) to anon, authenticated;
grant execute on function public.staff_push_sub(text,text,text), public.staff_push_unsub(text), public.staff_push_count() to authenticated;
