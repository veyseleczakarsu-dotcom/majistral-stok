-- Birim listesine L (litre), cc ve IU (uluslararası ünite) ekler.
-- schema.sql'i daha önce çalıştırdıysanız bunu SQL Editor'de bir kez çalıştırın.
alter table public.maddeler drop constraint if exists maddeler_birim_check;
alter table public.maddeler add constraint maddeler_birim_check
  check (birim in ('g','mg','ml','L','cc','IU','adet'));
