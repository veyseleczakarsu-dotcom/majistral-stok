-- =====================================================================
--  Güncelleme 009 — barkodu olmayan maddeye barkod oluşturma (1.5.0)
--  Mağaza içi EAN-13: "29" + 10 haneli sıra + kontrol hanesi (GS1'de mağaza içi
--  kullanıma ayrılmış aralık; gerçek ürün barkodlarıyla çakışmaz).
--  Yalnızca bir kez, 008'den sonra çalıştırılır.
-- =====================================================================

do $$ begin
  if not exists (select 1 from public.sema_surumu where surum = 8) then
    raise exception 'Önce güncelleme 008 uygulanmalı.';
  end if;
  if exists (select 1 from public.sema_surumu where surum >= 9) then
    raise exception 'Güncelleme 009 zaten uygulanmış.';
  end if;
end $$;

create sequence if not exists public.ic_barkod_sira start 1;
revoke all on sequence public.ic_barkod_sira from public, anon, authenticated;

create or replace function public._ean13_kontrol(p12 text) returns text
language sql immutable set search_path = public as $$
  select ((10 - (sum(substr(p12, i, 1)::int * case when i % 2 = 0 then 3 else 1 end) % 10)) % 10)::text
  from generate_series(1, 12) i
$$;

create or replace function public.barkod_olustur(p_madde uuid, p_icerik numeric, p_oturum uuid) returns text
language plpgsql security definer set search_path = public as $$
declare ben public.personel := public._oturum(p_oturum); v12 text; v_kod text;
begin
  if not exists (select 1 from public.maddeler where id = p_madde) then raise exception 'Madde bulunamadı'; end if;
  loop
    v12 := '29' || lpad(nextval('public.ic_barkod_sira')::text, 10, '0');
    v_kod := v12 || public._ean13_kontrol(v12);
    exit when not exists (select 1 from public.madde_barkodlari where barkod = public._barkod_norm(v_kod));
  end loop;
  perform public._barkod_bagla(v_kod, p_madde, public._tutar(p_icerik, 'Ambalaj içeriği', 1e9, 3), ben.ad);
  return v_kod;
end $$;

revoke execute on function public._ean13_kontrol(text) from public, anon, authenticated;
revoke execute on function public.barkod_olustur(uuid, numeric, uuid) from public, anon;
grant execute on function public.barkod_olustur(uuid, numeric, uuid) to authenticated;

insert into public.sema_surumu (surum) values (9);
