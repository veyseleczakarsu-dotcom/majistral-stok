-- ESKİ GÜNCELLEME: güncelleme 005 uygulanmış bir veritabanında çalışmaz (sıkılaştırmayı geri almasın diye).
do $$ begin
  if to_regclass('public.sema_surumu') is not null then
    raise exception 'Bu veritabanında daha yeni güncellemeler uygulanmış. Bu eski güncelleme dosyasını tekrar çalıştırmayın.';
  end if;
end $$;

-- Birim listesine L (litre), cc ve IU (uluslararası ünite) ekler.
-- schema.sql'i daha önce çalıştırdıysanız bunu SQL Editor'de bir kez çalıştırın.
alter table public.maddeler drop constraint if exists maddeler_birim_check;
alter table public.maddeler add constraint maddeler_birim_check
  check (birim in ('g','mg','ml','L','cc','IU','adet'));
