-- Contatore della web app (solo numeri, nessun dato personale)
create table if not exists public.app_stats (
  day   date not null,
  event text not null,
  n     integer not null default 0,
  primary key (day, event)
);
alter table public.app_stats enable row level security;
drop policy if exists app_stats_staff_read on public.app_stats;
create policy app_stats_staff_read on public.app_stats for select to authenticated using (public.is_staff());
grant select on public.app_stats to authenticated;

create or replace function public.pub_stat(p_event text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if p_event not in ('pub_shown','pub_later','install_click','installed','first_open','app_open','inapp_shown','done_shown','link_click') then
    return;
  end if;
  insert into public.app_stats(day, event, n)
  values ((now() at time zone 'Europe/Rome')::date, p_event, 1)
  on conflict (day, event) do update set n = public.app_stats.n + 1;
end $$;
revoke execute on function public.pub_stat(text) from public;
grant execute on function public.pub_stat(text) to anon, authenticated;
