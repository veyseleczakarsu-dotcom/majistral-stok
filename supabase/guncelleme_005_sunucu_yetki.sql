-- =====================================================================
--  Güncelleme 005 — sunucu tarafı yetki ve denetim düzeltmeleri (1.1.0)
--  * Personel PIN ile girince sunucu bir oturum anahtarı verir; tüm yazma
--    işlemleri bu anahtarla yapılır. İşlemi yapan kişi ve yönetici yetkisi
--    sunucuda doğrulanır. Tablolara doğrudan yazma tamamen kapalıdır.
--  * Fatura silinmez, iptal edilir (ters hareketle; geçmiş korunur).
--  * Majistral iptalinde malzemenin stoğa dönüp dönmeyeceği seçilir.
--  * Tekrar gönderilen kayıt ikinci kez işlenmez (islem_id).
--  * Miktarlar en fazla 3 ondalık; tarih Türkiye saatine göre.
--  * Mal fazlası (MF), fire / imha / iade / sayım ayrı işlemler.
--  * Tutarlı yedek sunucuda tek anda alınır.
--  Yalnızca bir kez, 004'ten sonra çalıştırılır.
-- =====================================================================

-- ---------- Güncelleme sürüm kaydı ----------
create table if not exists public.sema_surumu (
  surum     int primary key,
  uygulama  timestamptz not null default now()
);
alter table public.sema_surumu enable row level security;
revoke all on public.sema_surumu from anon, authenticated;

do $$ begin
  if exists (select 1 from public.sema_surumu where surum >= 5) then
    raise exception 'Güncelleme 005 zaten uygulanmış. Eski güncelleme dosyalarını tekrar çalıştırmayın.';
  end if;
end $$;
insert into public.sema_surumu (surum) values (1), (2), (3), (4) on conflict do nothing;

-- ---------- Yardımcılar ----------
create or replace function public._bugun() returns date
language sql stable set search_path = public as $$
  select (now() at time zone 'Europe/Istanbul')::date
$$;

-- Miktar: pozitif, sonlu, en fazla 3 ondalık
create or replace function public._miktar(x numeric, alan text) returns numeric
language plpgsql immutable set search_path = public as $$
begin
  if x is null or x = 'NaN'::numeric or x <= 0 or x > 1e9 then
    raise exception '% geçersiz (0''dan büyük bir sayı olmalı)', alan;
  end if;
  if x <> round(x, 3) then
    raise exception '% en fazla 3 ondalık basamak olabilir (daha küçük miktarlar için mg birimini kullanın)', alan;
  end if;
  return x;
end $$;

-- Kâr oranı: maliyetin altında satış olabilir (-100'e kadar)
create or replace function public._kar(x numeric) returns numeric
language plpgsql immutable set search_path = public as $$
begin
  if x is null then return null; end if;
  if x = 'NaN'::numeric or x < -100 or x > 100000 then raise exception 'Kâr oranı geçersiz'; end if;
  return x;
end $$;

-- Tutar / oran: sonlu, 0 veya pozitif, üst sınır
create or replace function public._tutar(x numeric, alan text, ust numeric default 1e9) returns numeric
language plpgsql immutable set search_path = public as $$
begin
  if x is null then return null; end if;
  if x = 'NaN'::numeric or x < 0 or x > ust then
    raise exception '% geçersiz', alan;
  end if;
  return x;
end $$;

create or replace function public._uuid(s text) returns uuid
language plpgsql immutable set search_path = public as $$
begin
  return nullif(s, '')::uuid;
exception when others then
  raise exception 'Geçersiz kimlik';
end $$;

-- ---------- Personel oturumları ----------
create table if not exists public.personel_oturum (
  token        uuid primary key default gen_random_uuid(),
  personel_id  uuid not null references public.personel(id) on delete cascade,
  olusturma    timestamptz not null default now(),
  son_kullanim timestamptz not null default now()
);
alter table public.personel_oturum enable row level security;
revoke all on public.personel_oturum from anon, authenticated;

-- Oturumu doğrula: geçerliyse personel kaydını döndürür
create or replace function public._oturum(p_token uuid, p_yonetici boolean default false)
returns public.personel
language plpgsql security definer set search_path = public as $$
declare
  o record;
  p public.personel;
begin
  select * into o from public.personel_oturum where token = p_token;
  if not found or o.son_kullanim < now() - interval '2 hours' or o.olusturma < now() - interval '16 hours' then
    raise exception 'Personel oturumu sona erdi. Lütfen yeniden personel seçin.';
  end if;
  select * into p from public.personel where id = o.personel_id;
  if not found or not p.aktif then
    raise exception 'Personel oturumu sona erdi. Lütfen yeniden personel seçin.';
  end if;
  if p_yonetici and not p.yonetici then
    raise exception 'Bu işlem için yönetici yetkisi gerekir.';
  end if;
  update public.personel_oturum set son_kullanim = now() where token = p_token;
  return p;
end $$;

-- Personel girişi: PIN doğruysa (ya da PIN yoksa) oturum anahtarı döndürür; yanlışsa null
create or replace function public.personel_giris(p_id uuid, p_pin text) returns uuid
language plpgsql security definer set search_path = public, extensions as $$
declare
  r public.personel;
  v_token uuid;
begin
  delete from public.personel_oturum where son_kullanim < now() - interval '1 day';
  select * into r from public.personel where id = p_id and aktif for update;
  if not found then raise exception 'Personel bulunamadı'; end if;
  if r.pin_hash is not null then
    if r.kilit_bitis is not null and r.kilit_bitis > now() then
      raise exception 'Çok fazla hatalı PIN denemesi. % dakika sonra tekrar deneyin.',
        ceil(extract(epoch from (r.kilit_bitis - now())) / 60)::int;
    end if;
    if coalesce(p_pin, '') = '' or crypt(p_pin, r.pin_hash) <> r.pin_hash then
      update public.personel
         set hatali_deneme = case when r.hatali_deneme + 1 >= 5 then 0 else r.hatali_deneme + 1 end,
             kilit_bitis   = case when r.hatali_deneme + 1 >= 5 then now() + interval '5 minutes' else null end
       where id = p_id;
      return null;
    end if;
    update public.personel set hatali_deneme = 0, kilit_bitis = null where id = p_id;
  end if;
  insert into public.personel_oturum (personel_id) values (p_id) returning token into v_token;
  return v_token;
end $$;

create or replace function public.personel_cikis(p_token uuid) returns void
language sql security definer set search_path = public as $$
  delete from public.personel_oturum where token = p_token
$$;

-- İlk personel (hiç personel yokken): yönetici olarak eklenir
create or replace function public.personel_ilk_ekle(p_ad text) returns uuid
language plpgsql security definer set search_path = public as $$
declare v_id uuid;
begin
  lock table public.personel in share row exclusive mode;
  if exists (select 1 from public.personel where aktif) then
    raise exception 'Personel zaten tanımlı. Yeni personeli yönetici Ayarlar ekranından ekler.';
  end if;
  if coalesce(trim(p_ad), '') = '' then raise exception 'Personel adı boş olamaz'; end if;
  insert into public.personel (ad, yonetici) values (trim(p_ad), true) returning id into v_id;
  return v_id;
end $$;

create or replace function public.personel_ekle(p_ad text, p_oturum uuid) returns uuid
language plpgsql security definer set search_path = public as $$
declare v_id uuid;
begin
  perform public._oturum(p_oturum, true);
  if coalesce(trim(p_ad), '') = '' then raise exception 'Personel adı boş olamaz'; end if;
  insert into public.personel (ad) values (trim(p_ad)) returning id into v_id;
  return v_id;
end $$;

create or replace function public.personel_guncelle(p_id uuid, p_aktif boolean, p_yonetici boolean, p_oturum uuid)
returns void
language plpgsql security definer set search_path = public as $$
declare ben public.personel;
begin
  ben := public._oturum(p_oturum, true);
  if p_id = ben.id and p_aktif is false then
    raise exception 'Kendinizi silemezsiniz';
  end if;
  update public.personel
     set aktif = coalesce(p_aktif, aktif), yonetici = coalesce(p_yonetici, yonetici)
   where id = p_id;
  if not found then raise exception 'Personel bulunamadı'; end if;
  if p_aktif is false then
    delete from public.personel_oturum where personel_id = p_id;
  end if;
end $$;

-- PIN belirle/değiştir/kaldır: kişinin kendisi ya da yönetici
create or replace function public.personel_pin_belirle(p_hedef uuid, p_yeni text, p_oturum uuid) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare ben public.personel;
begin
  ben := public._oturum(p_oturum, false);
  if p_hedef <> ben.id and not ben.yonetici then
    raise exception 'Başkasının PIN''ini yalnızca yönetici değiştirebilir';
  end if;
  if coalesce(p_yeni, '') <> '' and p_yeni !~ '^\d{4,6}$' then
    raise exception 'PIN 4-6 haneli rakam olmalı';
  end if;
  update public.personel
     set pin_hash = case when coalesce(p_yeni, '') = '' then null else crypt(p_yeni, gen_salt('bf')) end,
         hatali_deneme = 0, kilit_bitis = null
   where id = p_hedef and aktif;
  if not found then raise exception 'Personel bulunamadı'; end if;
  -- PIN değişince o kişinin diğer oturumları kapanır
  delete from public.personel_oturum where personel_id = p_hedef and token <> p_oturum;
end $$;

-- ---------- Tablo değişiklikleri ----------
alter table public.faturalar add column if not exists durum text not null default 'aktif';
alter table public.faturalar add column if not exists iptal_tarihi timestamptz;
alter table public.faturalar add column if not exists iptal_eden text;
alter table public.faturalar add column if not exists iptal_nedeni text;
alter table public.faturalar add column if not exists islem_id uuid;
do $$ begin
  alter table public.faturalar add constraint faturalar_durum_check check (durum in ('aktif','iptal'));
exception when duplicate_object then null; end $$;
create unique index if not exists faturalar_islem_uniq on public.faturalar (islem_id) where islem_id is not null;
drop index if exists public.faturalar_no_uniq;
create unique index faturalar_no_uniq
  on public.faturalar (lower(trim(tedarikci)), lower(trim(fatura_no)))
  where fatura_no is not null and durum = 'aktif';

alter table public.partiler add column if not exists mf_adedi numeric(14,3) not null default 0;

alter table public.majistraller add column if not exists islem_id uuid;
alter table public.majistraller add column if not exists iptal_iade boolean;
alter table public.majistraller add column if not exists iptal_nedeni text;
alter table public.majistraller add column if not exists maliyet_eksik boolean not null default false;
create unique index if not exists majistraller_islem_uniq on public.majistraller (islem_id) where islem_id is not null;

alter table public.stok_hareketleri drop constraint if exists stok_hareketleri_tur_check;
alter table public.stok_hareketleri add constraint stok_hareketleri_tur_check
  check (tur in ('giris','majistral','majistral_iptal','duzeltme','fire','imha','iade','sayim','fatura_iptal'));

-- Geçmiş silinmesin: fatura/parti silinince hareketler zincirleme silinmez
alter table public.stok_hareketleri drop constraint if exists stok_hareketleri_parti_id_fkey;
alter table public.stok_hareketleri add constraint stok_hareketleri_parti_id_fkey
  foreign key (parti_id) references public.partiler(id) on delete restrict;
alter table public.stok_hareketleri drop constraint if exists stok_hareketleri_fatura_id_fkey;
alter table public.stok_hareketleri add constraint stok_hareketleri_fatura_id_fkey
  foreign key (fatura_id) references public.faturalar(id) on delete restrict;
alter table public.partiler drop constraint if exists partiler_fatura_id_fkey;
alter table public.partiler add constraint partiler_fatura_id_fkey
  foreign key (fatura_id) references public.faturalar(id) on delete restrict;

-- ---------- Görünümler ----------
-- Son alış: iptal edilmiş faturalar ve tamamen bedelsiz satırlar hariç; eşitlikte kesin sıra
create or replace view public.v_son_alis with (security_invoker = true) as
select distinct on (p.madde_id)
       p.madde_id, p.birim_maliyet, f.tarih, f.tedarikci
from public.partiler p
join public.faturalar f on f.id = p.fatura_id
where f.durum = 'aktif' and p.birim_maliyet > 0
order by p.madde_id, f.tarih desc, f.olusturma desc, p.olusturma desc, p.id desc;

create or replace view public.v_stok with (security_invoker = true) as
select m.id, m.ad, m.birim, m.kritik_stok, m.notlar, m.aktif, m.olusturma,
       coalesce(s.stok, 0)                                    as stok,
       coalesce(s.gecerli_stok, 0)                            as gecerli_stok,
       coalesce(s.stok, 0) - coalesce(s.gecerli_stok, 0)      as skt_gecmis_stok,
       s.en_yakin_skt,
       coalesce(sa.birim_maliyet, 0)                          as son_alis_fiyati,
       sa.tarih                                               as son_alis_tarihi,
       sa.tedarikci                                           as son_tedarikci,
       round(coalesce(s.stok, 0) * coalesce(sa.birim_maliyet, 0), 2) as stok_degeri,
       (m.kritik_stok > 0 and coalesce(s.gecerli_stok, 0) <= m.kritik_stok) as kritik,
       (sa.birim_maliyet is not null)                         as fiyat_var
from public.maddeler m
left join (
  select madde_id,
         sum(kalan) as stok,
         sum(kalan) filter (where skt is null or skt >= public._bugun()) as gecerli_stok,
         min(skt)   filter (where kalan > 0) as en_yakin_skt
  from public.partiler
  group by madde_id
) s on s.madde_id = m.id
left join public.v_son_alis sa on sa.madde_id = m.id;

-- ---------- Stoktan düşme (iç) ----------
drop function if exists public._stoktan_dus(uuid, numeric, text, uuid, text, boolean, text);
create function public._stoktan_dus(
  p_madde uuid, p_miktar numeric, p_tur text, p_majistral uuid,
  p_aciklama text, p_sadece_gecerli boolean, p_kullanici text
) returns void
language plpgsql set search_path = public as $$
declare
  r       record;
  v_kalan numeric := public._miktar(p_miktar, 'Miktar');
  v_dus   numeric;
  v_ad    text;
  v_birim text;
begin
  for r in
    select id, kalan from public.partiler
    where madde_id = p_madde and kalan > 0
      and (not p_sadece_gecerli or skt is null or skt >= public._bugun())
    order by skt nulls last, giris_tarihi, olusturma, id
    for update
  loop
    exit when v_kalan <= 0;
    v_dus := least(r.kalan, v_kalan);
    update public.partiler set kalan = kalan - v_dus where id = r.id;
    insert into public.stok_hareketleri (madde_id, parti_id, tur, miktar, majistral_id, aciklama, kullanici)
    values (p_madde, r.id, p_tur, -v_dus, p_majistral, p_aciklama, p_kullanici);
    v_kalan := v_kalan - v_dus;
  end loop;

  if v_kalan > 0 then
    select ad, birim into v_ad, v_birim from public.maddeler where id = p_madde;
    raise exception 'Yetersiz stok: % — kullanılabilir % %, gereken % % %',
      v_ad, public._fmt(p_miktar - v_kalan), v_birim, public._fmt(p_miktar), v_birim,
      case when p_sadece_gecerli then '(SKT''si geçmiş partiler kullanılmaz)' else '' end;
  end if;
end $$;

-- ---------- Maddeler ----------
create or replace function public.madde_kaydet(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  ben  public.personel := public._oturum(public._uuid(p->>'oturum'));
  v_id uuid := public._uuid(p->>'id');
  v_kritik numeric := coalesce(public._tutar(nullif(p->>'kritik_stok','')::numeric, 'Kritik seviye'), 0);
begin
  if coalesce(trim(p->>'ad'), '') = '' then raise exception 'Madde adı boş olamaz'; end if;
  if v_id is null then
    insert into public.maddeler (ad, birim, kritik_stok, notlar)
    values (trim(p->>'ad'), coalesce(p->>'birim', 'g'), v_kritik, nullif(trim(p->>'notlar'), ''))
    returning id into v_id;
  else
    update public.maddeler
       set ad = trim(p->>'ad'), birim = coalesce(p->>'birim', birim),
           kritik_stok = v_kritik, notlar = nullif(trim(p->>'notlar'), '')
     where id = v_id;
    if not found then raise exception 'Madde bulunamadı'; end if;
  end if;
  return v_id;
end $$;

create or replace function public.madde_durum(p_id uuid, p_aktif boolean, p_oturum uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform public._oturum(p_oturum, true);
  update public.maddeler set aktif = p_aktif where id = p_id;
  if not found then raise exception 'Madde bulunamadı'; end if;
end $$;

create or replace function public.madde_sil(p_id uuid, p_oturum uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform public._oturum(p_oturum, true);
  if exists (select 1 from public.partiler where madde_id = p_id)
     or exists (select 1 from public.majistral_kalemleri where madde_id = p_id)
     or exists (select 1 from public.sablon_kalemleri where madde_id = p_id) then
    raise exception 'Bu madde kullanılmış; silinemez, pasife alabilirsiniz.';
  end if;
  delete from public.maddeler where id = p_id;
end $$;

-- ---------- Ayarlar ----------
create or replace function public.ayar_kaydet(p jsonb, p_oturum uuid) returns void
language plpgsql security definer set search_path = public as $$
declare k text; v numeric;
begin
  perform public._oturum(p_oturum, true);
  for k in select jsonb_object_keys(p) loop
    if k not in ('kar_orani', 'kdv_orani', 'skt_uyari_gun') then
      raise exception 'Bilinmeyen ayar: %', k;
    end if;
    v := public._tutar((p->>k)::numeric, k, 100000);
    insert into public.ayarlar (anahtar, deger) values (k, v::text)
    on conflict (anahtar) do update set deger = excluded.deger;
  end loop;
end $$;

-- ---------- Faturalar ----------
-- p = { oturum, islem_id, tedarikci, fatura_no, tarih, aciklama,
--       kalemler: [{ madde_id | yeni_ad+yeni_birim, ambalaj_adedi, mf_adedi, ambalaj_icerik,
--                    ambalaj_fiyat, iskonto_orani, kdv_orani, parti_no, skt }] }
drop function if exists public.fatura_kaydet(jsonb);
create function public.fatura_kaydet(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  ben      public.personel := public._oturum(public._uuid(p->>'oturum'));
  v_islem  uuid := public._uuid(p->>'islem_id');
  v_id     uuid;
  v_tarih  date := coalesce(nullif(p->>'tarih','')::date, public._bugun());
  k        jsonb;
  v_madde  uuid;
  v_parti  uuid;
  v_adet   numeric; v_mf numeric; v_icerik numeric; v_fiyat numeric; v_isk numeric; v_kdv numeric;
  v_miktar numeric; v_net numeric; v_satir numeric; v_toplam numeric := 0;
begin
  if v_islem is not null then
    select id into v_id from public.faturalar where islem_id = v_islem;
    if found then return v_id; end if;   -- aynı kayıt tekrar gönderildi
  end if;
  if coalesce(trim(p->>'tedarikci'), '') = '' then raise exception 'Tedarikçi boş olamaz'; end if;
  if jsonb_array_length(coalesce(p->'kalemler', '[]'::jsonb)) = 0 then
    raise exception 'Faturada en az bir kalem olmalı';
  end if;
  if v_tarih > public._bugun() + 1 then raise exception 'Fatura tarihi ileri bir tarih olamaz'; end if;

  insert into public.faturalar (fatura_no, tedarikci, tarih, aciklama, kullanici, islem_id)
  values (nullif(trim(p->>'fatura_no'),''), trim(p->>'tedarikci'), v_tarih,
          nullif(trim(p->>'aciklama'),''), ben.ad, v_islem)
  returning id into v_id;

  for k in select * from jsonb_array_elements(p->'kalemler') loop
    -- Madde: mevcut ya da aynı işlemde yeni
    v_madde := public._uuid(k->>'madde_id');
    if v_madde is null then
      if coalesce(trim(k->>'yeni_ad'), '') = '' then raise exception 'Kalemde madde seçilmemiş'; end if;
      select id into v_madde from public.maddeler where lower(ad) = lower(trim(k->>'yeni_ad'));
      if v_madde is null then
        insert into public.maddeler (ad, birim) values (trim(k->>'yeni_ad'), coalesce(k->>'yeni_birim', 'g'))
        returning id into v_madde;
      elsif (select birim from public.maddeler where id = v_madde) <> coalesce(k->>'yeni_birim', 'g') then
        raise exception '"%" maddesi zaten % biriminde kayıtlı', trim(k->>'yeni_ad'), (select birim from public.maddeler where id = v_madde);
      end if;
    end if;
    if not exists (select 1 from public.maddeler where id = v_madde and aktif) then
      raise exception 'Kalemdeki madde bulunamadı ya da pasif';
    end if;

    v_adet   := public._miktar((k->>'ambalaj_adedi')::numeric, 'Ambalaj adedi');
    v_mf     := coalesce(public._tutar(nullif(k->>'mf_adedi','')::numeric, 'MF adedi'), 0);
    v_icerik := public._miktar((k->>'ambalaj_icerik')::numeric, 'Ambalaj içeriği');
    v_fiyat  := coalesce(public._tutar(nullif(k->>'ambalaj_fiyat','')::numeric, 'Ambalaj fiyatı'), 0);
    v_isk    := coalesce(public._tutar(nullif(k->>'iskonto_orani','')::numeric, 'İskonto', 100), 0);
    v_kdv    := coalesce(public._tutar(nullif(k->>'kdv_orani','')::numeric, 'KDV', 100), 0);

    v_miktar := public._miktar((v_adet + v_mf) * v_icerik, 'Toplam miktar');
    -- Yuvarlama kuralı (programla aynı): net ve KDV ayrı ayrı kuruşa yuvarlanır
    v_net    := round(v_adet * v_fiyat * (1 - v_isk / 100), 2);
    v_satir  := v_net + round(v_net * v_kdv / 100, 2);

    insert into public.partiler (madde_id, fatura_id, parti_no, skt, ambalaj_adedi, mf_adedi, ambalaj_icerik,
                                 ambalaj_fiyat, iskonto_orani, kdv_orani, miktar, kalan,
                                 birim_maliyet, satir_tutari, giris_tarihi)
    values (v_madde, v_id, nullif(trim(k->>'parti_no'),''), nullif(k->>'skt','')::date,
            v_adet, v_mf, v_icerik, v_fiyat, v_isk, v_kdv, v_miktar, v_miktar,
            round(v_satir / v_miktar, 6), v_satir, v_tarih)
    returning id into v_parti;

    insert into public.stok_hareketleri (madde_id, parti_id, tur, miktar, fatura_id, kullanici)
    values (v_madde, v_parti, 'giris', v_miktar, v_id, ben.ad);
    v_toplam := v_toplam + v_satir;
  end loop;

  update public.faturalar set toplam_tutar = v_toplam where id = v_id;
  return v_id;
end $$;

-- Fatura iptali (silme yerine): ürünlerden hiç kullanılmadıysa, ters hareketle
drop function if exists public.fatura_sil(uuid);
create or replace function public.fatura_iptal(p_id uuid, p_neden text, p_oturum uuid) returns void
language plpgsql security definer set search_path = public as $$
declare
  ben public.personel := public._oturum(p_oturum, true);
  r   record;
begin
  if coalesce(trim(p_neden), '') = '' then raise exception 'İptal nedenini yazın'; end if;
  perform 1 from public.faturalar where id = p_id and durum = 'aktif' for update;
  if not found then raise exception 'Fatura bulunamadı ya da zaten iptal edilmiş'; end if;
  -- Partileri sabit sırada kilitle (aynı anda kullanılmasın)
  perform 1 from public.partiler where fatura_id = p_id order by id for update;
  if exists (select 1 from public.partiler where fatura_id = p_id and kalan <> miktar)
     or exists (select 1 from public.stok_hareketleri h join public.partiler pa on pa.id = h.parti_id
                where pa.fatura_id = p_id and h.tur <> 'giris') then
    raise exception 'Bu faturadaki ürünler kullanılmış ya da üzerinde işlem yapılmış; fatura iptal edilemez. Gerekirse stok işlemiyle (iade) düzeltin.';
  end if;
  for r in select * from public.partiler where fatura_id = p_id order by id loop
    update public.partiler set kalan = 0 where id = r.id;
    insert into public.stok_hareketleri (madde_id, parti_id, tur, miktar, fatura_id, aciklama, kullanici)
    values (r.madde_id, r.id, 'fatura_iptal', -r.miktar, p_id, trim(p_neden), ben.ad);
  end loop;
  update public.faturalar
     set durum = 'iptal', iptal_tarihi = now(), iptal_eden = ben.ad, iptal_nedeni = trim(p_neden)
   where id = p_id;
end $$;

-- ---------- Majistral ----------
-- p = { oturum, islem_id, ad, hasta, aciklama, sablon_id, hazirlanan_miktar, hazirlanan_birim,
--       ek_maliyet, kar_orani, satis_fiyati, beklenen_maliyet, kalemler: [{ madde_id, miktar }] }
drop function if exists public.majistral_kaydet(jsonb);
create function public.majistral_kaydet(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  ben       public.personel := public._oturum(public._uuid(p->>'oturum'));
  v_islem   uuid := public._uuid(p->>'islem_id');
  v_id      uuid;
  k         record;
  v_bf      numeric;
  v_eksik   boolean := false;
  v_malzeme numeric := 0;
  v_ek      numeric := coalesce(public._tutar(nullif(p->>'ek_maliyet','')::numeric, 'Ek maliyet'), 0);
  v_kar     numeric := public._kar(nullif(p->>'kar_orani','')::numeric);
  v_satis   numeric := public._tutar(nullif(p->>'satis_fiyati','')::numeric, 'Satış fiyatı');
  v_bek     numeric := nullif(p->>'beklenen_maliyet','')::numeric;
  v_toplam  numeric;
begin
  if v_islem is not null then
    select id into v_id from public.majistraller where islem_id = v_islem;
    if found then return v_id; end if;   -- aynı kayıt tekrar gönderildi
  end if;
  if coalesce(trim(p->>'ad'), '') = '' then raise exception 'Majistral adı boş olamaz'; end if;
  if jsonb_array_length(coalesce(p->'kalemler', '[]'::jsonb)) = 0 then
    raise exception 'En az bir madde girilmeli';
  end if;

  insert into public.majistraller (ad, hasta, aciklama, sablon_id, hazirlanan_miktar,
                                   hazirlanan_birim, ek_maliyet, kar_orani, kullanici, islem_id)
  values (trim(p->>'ad'), nullif(trim(p->>'hasta'),''), nullif(trim(p->>'aciklama'),''),
          public._uuid(p->>'sablon_id'), public._tutar(nullif(p->>'hazirlanan_miktar','')::numeric, 'Hazırlanan miktar'),
          nullif(p->>'hazirlanan_birim',''), v_ek, v_kar, ben.ad, v_islem)
  returning id into v_id;

  -- Kilitlenme olmasın diye maddeler her zaman aynı sırada (madde_id) işlenir
  for k in
    select (e->>'madde_id')::uuid as madde_id, public._miktar((e->>'miktar')::numeric, 'Kalem miktarı') as miktar
    from jsonb_array_elements(p->'kalemler') e
    order by (e->>'madde_id')::uuid
  loop
    if not exists (select 1 from public.maddeler where id = k.madde_id and aktif) then
      raise exception 'Kalemdeki madde bulunamadı ya da pasif';
    end if;
    select birim_maliyet into v_bf from public.v_son_alis where madde_id = k.madde_id;
    if v_bf is null then v_eksik := true; v_bf := 0; end if;
    insert into public.majistral_kalemleri (majistral_id, madde_id, miktar, birim_fiyat, tutar)
    values (v_id, k.madde_id, k.miktar, v_bf, round(k.miktar * v_bf, 2));
    v_malzeme := v_malzeme + round(k.miktar * v_bf, 2);
    perform public._stoktan_dus(k.madde_id, k.miktar, 'majistral', v_id, trim(p->>'ad'), true, ben.ad);
  end loop;

  v_toplam := v_malzeme + v_ek;
  -- Ekrandaki maliyet ile sunucudaki aynı değilse (bu arada yeni fatura girildiyse) dur
  if v_bek is not null and abs(v_bek - v_toplam) > 0.009 then
    raise exception 'MALIYET_DEGISTI: Maliyet ekranda % TL görünüyordu, güncel fiyatlarla % TL. Bu arada yeni fatura girilmiş olabilir; ekranı kontrol edip tekrar kaydedin.',
      public._fmt(v_bek), public._fmt(v_toplam);
  end if;
  if v_satis is null then v_satis := round(v_toplam * (1 + coalesce(v_kar, 0) / 100), 2); end if;

  update public.majistraller
     set malzeme_maliyeti = v_malzeme, toplam_maliyet = v_toplam, satis_fiyati = v_satis, maliyet_eksik = v_eksik
   where id = v_id;
  return v_id;
end $$;

-- İptal: p_iade = true → kayıt hatası, malzeme stoğa döner; false → hazırlandı ama verilmedi, malzeme dönmez
drop function if exists public.majistral_iptal(uuid, text);
create or replace function public.majistral_iptal(p_id uuid, p_iade boolean, p_neden text, p_oturum uuid) returns void
language plpgsql security definer set search_path = public as $$
declare
  ben public.personel := public._oturum(p_oturum, true);
  h   record;
begin
  if p_iade is null then raise exception 'Malzemelerin stoğa dönüp dönmeyeceğini seçin'; end if;
  if coalesce(trim(p_neden), '') = '' then raise exception 'İptal nedenini yazın'; end if;
  perform 1 from public.majistraller where id = p_id and durum = 'aktif' for update;
  if not found then raise exception 'Majistral bulunamadı veya zaten iptal edilmiş'; end if;

  if p_iade then
    for h in select * from public.stok_hareketleri where majistral_id = p_id and tur = 'majistral' order by parti_id loop
      perform 1 from public.partiler where id = h.parti_id for update;
      update public.partiler set kalan = kalan - h.miktar where id = h.parti_id;
      insert into public.stok_hareketleri (madde_id, parti_id, tur, miktar, majistral_id, aciklama, kullanici)
      values (h.madde_id, h.parti_id, 'majistral_iptal', -h.miktar, p_id, trim(p_neden), ben.ad);
    end loop;
  end if;

  update public.majistraller
     set durum = 'iptal', iptal_tarihi = now(), iptal_eden = ben.ad, iptal_iade = p_iade, iptal_nedeni = trim(p_neden)
   where id = p_id;
end $$;

-- ---------- Stok işlemleri (yönetici): fire, imha, iade, sayım ----------
-- p = { oturum, madde_id, tur: fire|imha|iade|sayim, miktar (fire/imha/iade), sayilan (sayim),
--       parti_id (isteğe bağlı), parti_no, skt (sayım fazlası için), aciklama }
drop function if exists public.stok_duzelt(uuid, numeric, text, uuid, text, date, text);
create or replace function public.stok_islem(p jsonb) returns text
language plpgsql security definer set search_path = public as $$
declare
  ben      public.personel := public._oturum(public._uuid(p->>'oturum'), true);
  v_madde  uuid := public._uuid(p->>'madde_id');
  v_tur    text := p->>'tur';
  v_parti  uuid := public._uuid(p->>'parti_id');
  v_acik   text := nullif(trim(p->>'aciklama'), '');
  v_miktar numeric;
  v_sistem numeric;
  v_say    numeric;
  v_fark   numeric;
  v_kalan  numeric;
  v_bf     numeric;
  v_yeni   uuid;
  v_birim  text;
begin
  if v_tur not in ('fire', 'imha', 'iade', 'sayim') then raise exception 'Geçersiz işlem türü'; end if;
  select birim into v_birim from public.maddeler where id = v_madde;
  if not found then raise exception 'Madde bulunamadı'; end if;
  -- Maddenin tüm partilerini kilitle (sayım sırasında başka işlem olmasın)
  perform 1 from public.partiler where madde_id = v_madde order by id for update;

  if v_tur = 'sayim' then
    v_say := public._tutar((p->>'sayilan')::numeric, 'Sayılan miktar');
    if v_say is null or v_say <> round(v_say, 3) then raise exception 'Sayılan miktar geçersiz (en fazla 3 ondalık)'; end if;
    select coalesce(sum(kalan), 0) into v_sistem from public.partiler where madde_id = v_madde;
    v_fark := v_say - v_sistem;
    if v_fark = 0 then return 'Fark yok, stok zaten doğru.'; end if;
    v_acik := 'Sayım: sistemde ' || public._fmt(v_sistem) || ' ' || v_birim || ', sayılan ' || public._fmt(v_say) || ' ' || v_birim
              || coalesce(' — ' || v_acik, '');
    if v_fark < 0 then
      perform public._stoktan_dus(v_madde, -v_fark, 'sayim', null, v_acik, false, ben.ad);
    else
      select birim_maliyet into v_bf from public.v_son_alis where madde_id = v_madde;
      insert into public.partiler (madde_id, parti_no, skt, miktar, kalan, birim_maliyet, satir_tutari, giris_tarihi)
      values (v_madde, nullif(trim(p->>'parti_no'),''), nullif(p->>'skt','')::date, v_fark, v_fark,
              coalesce(v_bf, 0), round(v_fark * coalesce(v_bf, 0), 2), public._bugun())
      returning id into v_yeni;
      insert into public.stok_hareketleri (madde_id, parti_id, tur, miktar, aciklama, kullanici)
      values (v_madde, v_yeni, 'sayim', v_fark, v_acik, ben.ad);
    end if;
    return 'Sayım farkı işlendi: ' || case when v_fark > 0 then '+' else '' end || public._fmt(v_fark) || ' ' || v_birim;
  end if;

  if v_acik is null then raise exception 'Açıklama (neden) yazılmalı'; end if;
  v_miktar := public._miktar((p->>'miktar')::numeric, 'Miktar');
  if v_parti is not null then
    select kalan into v_kalan from public.partiler where id = v_parti and madde_id = v_madde;
    if not found then raise exception 'Parti bulunamadı'; end if;
    if v_kalan < v_miktar then raise exception 'Bu partide yalnızca % % kaldı', public._fmt(v_kalan), v_birim; end if;
    update public.partiler set kalan = kalan - v_miktar where id = v_parti;
    insert into public.stok_hareketleri (madde_id, parti_id, tur, miktar, aciklama, kullanici)
    values (v_madde, v_parti, v_tur, -v_miktar, v_acik, ben.ad);
  else
    perform public._stoktan_dus(v_madde, v_miktar, v_tur, null, v_acik, false, ben.ad);
  end if;
  return 'Stoktan düşüldü: ' || public._fmt(v_miktar) || ' ' || v_birim;
end $$;

-- ---------- Şablonlar ----------
drop function if exists public.sablon_kaydet(jsonb);
create function public.sablon_kaydet(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  ben  public.personel := public._oturum(public._uuid(p->>'oturum'));
  v_id uuid := public._uuid(p->>'id');
  k    record;
begin
  if coalesce(trim(p->>'ad'), '') = '' then raise exception 'Şablon adı boş olamaz'; end if;
  if jsonb_array_length(coalesce(p->'kalemler', '[]'::jsonb)) = 0 then
    raise exception 'Şablonda en az bir madde olmalı';
  end if;
  if v_id is null then
    insert into public.sablonlar (ad, aciklama, hazirlanan_miktar, hazirlanan_birim, ek_maliyet, kar_orani)
    values (trim(p->>'ad'), nullif(trim(p->>'aciklama'),''),
            public._tutar(nullif(p->>'hazirlanan_miktar','')::numeric, 'Hazırlanan miktar'),
            nullif(p->>'hazirlanan_birim',''),
            coalesce(public._tutar(nullif(p->>'ek_maliyet','')::numeric, 'Ek maliyet'), 0),
            public._kar(nullif(p->>'kar_orani','')::numeric))
    returning id into v_id;
  else
    update public.sablonlar
       set ad = trim(p->>'ad'), aciklama = nullif(trim(p->>'aciklama'),''),
           hazirlanan_miktar = public._tutar(nullif(p->>'hazirlanan_miktar','')::numeric, 'Hazırlanan miktar'),
           hazirlanan_birim = nullif(p->>'hazirlanan_birim',''),
           ek_maliyet = coalesce(public._tutar(nullif(p->>'ek_maliyet','')::numeric, 'Ek maliyet'), 0),
           kar_orani = public._kar(nullif(p->>'kar_orani','')::numeric)
     where id = v_id;
    if not found then raise exception 'Şablon bulunamadı'; end if;
    delete from public.sablon_kalemleri where sablon_id = v_id;
  end if;
  for k in select value, ordinality from jsonb_array_elements(p->'kalemler') with ordinality loop
    insert into public.sablon_kalemleri (sablon_id, madde_id, miktar, sira)
    values (v_id, public._uuid(k.value->>'madde_id'), public._miktar((k.value->>'miktar')::numeric, 'Kalem miktarı'), k.ordinality);
  end loop;
  return v_id;
end $$;

create or replace function public.sablon_sil(p_id uuid, p_oturum uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform public._oturum(p_oturum, true);
  delete from public.sablonlar where id = p_id;
end $$;

-- ---------- Yedek: tek anda tutarlı görüntü (yönetici) ----------
create or replace function public.yedek_al(p_oturum uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare ben public.personel := public._oturum(p_oturum, true);
begin
  return jsonb_build_object(
    'sema_surumu', (select max(surum) from public.sema_surumu),
    'alan', ben.ad,
    'tarih', now(),
    'tablolar', jsonb_build_object(
      'maddeler',            coalesce((select jsonb_agg(t order by t.id) from public.maddeler t), '[]'),
      'faturalar',           coalesce((select jsonb_agg(t order by t.id) from public.faturalar t), '[]'),
      'partiler',            coalesce((select jsonb_agg(t order by t.id) from public.partiler t), '[]'),
      'stok_hareketleri',    coalesce((select jsonb_agg(t order by t.id) from public.stok_hareketleri t), '[]'),
      'majistraller',        coalesce((select jsonb_agg(t order by t.id) from public.majistraller t), '[]'),
      'majistral_kalemleri', coalesce((select jsonb_agg(t order by t.id) from public.majistral_kalemleri t), '[]'),
      'sablonlar',           coalesce((select jsonb_agg(t order by t.id) from public.sablonlar t), '[]'),
      'sablon_kalemleri',    coalesce((select jsonb_agg(t order by t.id) from public.sablon_kalemleri t), '[]'),
      'ayarlar',             coalesce((select jsonb_agg(t order by t.anahtar) from public.ayarlar t), '[]'),
      'personel',            coalesce((select jsonb_agg(jsonb_build_object('id', id, 'ad', ad, 'aktif', aktif, 'yonetici', yonetici, 'olusturma', olusturma) order by id) from public.personel), '[]')
    ));
end $$;

-- ---------- Sürüm bildirimi: kilitlemeden, hızlı ret ----------
create or replace function public.surum_bildir(p_surum text) returns text
language plpgsql security definer set search_path = public, extensions as $$
declare
  v_mevcut text;
  v_son    timestamptz;
  v_durum  int;
begin
  if p_surum !~ '^\d{1,4}\.\d{1,4}\.\d{1,4}$' then return 'gecersiz surum'; end if;
  if not pg_try_advisory_xact_lock(724001) then return 'mesgul'; end if;
  select surum, son_deneme into v_mevcut, v_son from public.uygulama_surum where id = 1;
  if v_mevcut is not null and
     string_to_array(p_surum, '.')::int[] <= string_to_array(v_mevcut, '.')::int[] then
    return 'degisiklik yok';
  end if;
  if v_son is not null and v_son > now() - interval '10 seconds' then return 'cok sik deneme'; end if;
  update public.uygulama_surum set son_deneme = now() where id = 1;
  perform extensions.http_set_curlopt('CURLOPT_TIMEOUT_MS', '8000');
  select status into v_durum
    from extensions.http_get('https://github.com/veyseleczakarsu-dotcom/majistral-stok/releases/tag/v' || p_surum);
  if v_durum is distinct from 200 then return 'bulunamadi'; end if;
  update public.uygulama_surum set surum = p_surum, guncelleme = now() where id = 1;
  return 'guncellendi';
end $$;

-- ---------- Eski fonksiyonları kaldır ----------
drop function if exists public.personel_pin_dogrula(uuid, text);
drop function if exists public.personel_pin_ayarla(uuid, text, uuid, text);
drop function if exists public._personel(text);

-- ---------- İzinler: programdan doğrudan yazma YOK ----------
revoke insert, update, delete on
  public.maddeler, public.ayarlar, public.sablonlar, public.personel,
  public.partiler, public.stok_hareketleri, public.faturalar,
  public.majistraller, public.majistral_kalemleri, public.sablon_kalemleri
from authenticated;
revoke insert (ad) on public.personel from authenticated;
revoke update (aktif, yonetici) on public.personel from authenticated;
grant select on public.maddeler, public.ayarlar, public.sablonlar, public.partiler, public.stok_hareketleri,
  public.faturalar, public.majistraller, public.majistral_kalemleri, public.sablon_kalemleri,
  public.v_stok, public.v_son_alis, public.uygulama_surum to authenticated;

-- Tüm fonksiyonlar önce herkese kapatılır, sonra yalnızca programın kullandıkları açılır
do $$
declare f record;
begin
  for f in select p.oid::regprocedure as sig from pg_proc p
           where p.pronamespace = 'public'::regnamespace and p.prokind = 'f'
             and p.proname in ('_bugun','_miktar','_tutar','_kar','_uuid','_oturum','_stoktan_dus','_fmt','_kullanici',
                               'personel_giris','personel_cikis','personel_ilk_ekle','personel_ekle','personel_guncelle',
                               'personel_pin_belirle','madde_kaydet','madde_durum','madde_sil','ayar_kaydet',
                               'fatura_kaydet','fatura_iptal','majistral_kaydet','majistral_iptal','stok_islem',
                               'sablon_kaydet','sablon_sil','yedek_al','surum_bildir')
  loop
    execute format('revoke execute on function %s from public, anon, authenticated', f.sig);
  end loop;
end $$;
grant execute on function
  public.personel_giris(uuid, text), public.personel_cikis(uuid), public.personel_ilk_ekle(text),
  public.personel_ekle(text, uuid), public.personel_guncelle(uuid, boolean, boolean, uuid),
  public.personel_pin_belirle(uuid, text, uuid),
  public.madde_kaydet(jsonb), public.madde_durum(uuid, boolean, uuid), public.madde_sil(uuid, uuid),
  public.ayar_kaydet(jsonb, uuid),
  public.fatura_kaydet(jsonb), public.fatura_iptal(uuid, text, uuid),
  public.majistral_kaydet(jsonb), public.majistral_iptal(uuid, boolean, text, uuid),
  public.stok_islem(jsonb), public.sablon_kaydet(jsonb), public.sablon_sil(uuid, uuid),
  public.yedek_al(uuid), public.surum_bildir(text)
to authenticated;
grant execute on function public.surum_bildir(text) to anon;
-- v_stok görünümü çağıranın yetkisiyle çalışır ve tarih için _bugun() kullanır
grant execute on function public._bugun() to authenticated;

insert into public.sema_surumu (surum) values (5);
