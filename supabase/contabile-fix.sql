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
