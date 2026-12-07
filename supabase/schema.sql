-- =====================================================================
--  MAJİSTRAL STOK — Supabase veritabanı şeması
--  Supabase > SQL Editor > New query: bu dosyanın tamamını yapıştırıp
--  bir kez "Run" ile çalıştırın. Tekrar çalıştırmak güvenlidir.
-- =====================================================================

create extension if not exists pgcrypto;

-- ---------------------------------------------------------------------
-- 1) TABLOLAR
-- ---------------------------------------------------------------------

-- Hammaddeler / ambalaj malzemeleri (stok kartı)
create table if not exists public.maddeler (
  id          uuid primary key default gen_random_uuid(),
  ad          text not null check (length(trim(ad)) > 0),
  birim       text not null default 'g' check (birim in ('g','mg','ml','L','cc','IU','adet')),
  kritik_stok numeric(14,3) not null default 0 check (kritik_stok >= 0),
  notlar      text,
  aktif       boolean not null default true,
  olusturma   timestamptz not null default now()
);
create unique index if not exists maddeler_ad_uniq on public.maddeler (lower(ad));

-- Alış faturaları
create table if not exists public.faturalar (
  id           uuid primary key default gen_random_uuid(),
  fatura_no    text,
  tedarikci    text not null check (length(trim(tedarikci)) > 0),
  tarih        date not null default current_date,
  aciklama     text,
  toplam_tutar numeric(14,2) not null default 0,      -- KDV dahil, iskontolu
  kullanici    text,
  olusturma    timestamptz not null default now()
);

-- Her fatura kalemi bir PARTİ olarak stoğa girer (parti no + SKT + kalan miktar)
-- fatura_id boş olan partiler "stok düzeltme / sayım fazlası" ile girilmiştir.
create table if not exists public.partiler (
  id             uuid primary key default gen_random_uuid(),
  madde_id       uuid not null references public.maddeler(id) on delete restrict,
  fatura_id      uuid references public.faturalar(id) on delete cascade,
  parti_no       text,
  skt            date,
  ambalaj_adedi  numeric(14,3),
  ambalaj_icerik numeric(14,3),
  ambalaj_fiyat  numeric(14,4),                       -- KDV hariç, iskontosuz
  iskonto_orani  numeric(6,2) not null default 0,
  kdv_orani      numeric(6,2) not null default 0,
  miktar         numeric(14,3) not null check (miktar > 0),   -- madde biriminde giren
  kalan          numeric(14,3) not null check (kalan >= 0),
  birim_maliyet  numeric(16,6) not null default 0,    -- 1 birimin maliyeti (KDV dahil, iskontolu)
  satir_tutari   numeric(14,2) not null default 0,
  giris_tarihi   date not null default current_date,
  olusturma      timestamptz not null default now()
);
create index if not exists partiler_madde_idx  on public.partiler (madde_id);
create index if not exists partiler_fatura_idx on public.partiler (fatura_id);

-- Majistral şablonları (sık yapılan formüller)
create table if not exists public.sablonlar (
  id                uuid primary key default gen_random_uuid(),
  ad                text not null check (length(trim(ad)) > 0),
  aciklama          text,
  hazirlanan_miktar numeric(14,3),
  hazirlanan_birim  text,
  ek_maliyet        numeric(14,2) not null default 0,
  kar_orani         numeric(8,2),
  olusturma         timestamptz not null default now()
);
create unique index if not exists sablonlar_ad_uniq on public.sablonlar (lower(ad));

create table if not exists public.sablon_kalemleri (
  id        uuid primary key default gen_random_uuid(),
  sablon_id uuid not null references public.sablonlar(id) on delete cascade,
  madde_id  uuid not null references public.maddeler(id) on delete restrict,
  miktar    numeric(14,3) not null check (miktar > 0),
  sira      int not null default 0
);
create index if not exists sablon_kalemleri_sablon_idx on public.sablon_kalemleri (sablon_id);

-- Hazırlanan majistraller
create table if not exists public.majistraller (
  id                uuid primary key default gen_random_uuid(),
  no                bigint generated always as identity,
  ad                text not null,
  tarih             timestamptz not null default now(),
  hasta             text,
  aciklama          text,
  sablon_id         uuid references public.sablonlar(id) on delete set null,
  hazirlanan_miktar numeric(14,3),
  hazirlanan_birim  text,
  malzeme_maliyeti  numeric(14,2) not null default 0,
  ek_maliyet        numeric(14,2) not null default 0,
  toplam_maliyet    numeric(14,2) not null default 0,
  kar_orani         numeric(8,2),
  satis_fiyati      numeric(14,2),
  durum             text not null default 'aktif' check (durum in ('aktif','iptal')),
  iptal_tarihi      timestamptz,
  iptal_eden        text,
  kullanici         text
);
create index if not exists majistraller_tarih_idx on public.majistraller (tarih desc);

create table if not exists public.majistral_kalemleri (
  id           uuid primary key default gen_random_uuid(),
  majistral_id uuid not null references public.majistraller(id) on delete cascade,
  madde_id     uuid not null references public.maddeler(id) on delete restrict,
  miktar       numeric(14,3) not null,
  birim_fiyat  numeric(16,6) not null default 0,     -- kayıt anındaki son alış fiyatı
  tutar        numeric(14,2) not null default 0
);
create index if not exists majistral_kalemleri_maj_idx on public.majistral_kalemleri (majistral_id);

-- Tüm stok giriş/çıkışlarının izi
create table if not exists public.stok_hareketleri (
  id           bigint generated always as identity primary key,
  tarih        timestamptz not null default now(),
  madde_id     uuid not null references public.maddeler(id) on delete restrict,
  parti_id     uuid references public.partiler(id) on delete cascade,
  tur          text not null check (tur in ('giris','majistral','majistral_iptal','duzeltme')),
  miktar       numeric(14,3) not null,                -- + giriş, - çıkış
  fatura_id    uuid references public.faturalar(id) on delete cascade,
  majistral_id uuid references public.majistraller(id) on delete set null,
  aciklama     text,
  kullanici    text
);
create index if not exists stok_hareketleri_madde_idx on public.stok_hareketleri (madde_id, tarih desc);
create index if not exists stok_hareketleri_maj_idx   on public.stok_hareketleri (majistral_id);

-- Genel ayarlar
create table if not exists public.ayarlar (
  anahtar text primary key,
  deger   text
);
insert into public.ayarlar (anahtar, deger) values
  ('kar_orani', '50'),
  ('kdv_orani', '20'),
  ('skt_uyari_gun', '90')
on conflict (anahtar) do nothing;

-- ---------------------------------------------------------------------
-- 2) GÖRÜNÜMLER
-- ---------------------------------------------------------------------

-- Her maddenin son alış (faturalı) birim maliyeti
create or replace view public.v_son_alis with (security_invoker = true) as
select distinct on (p.madde_id)
       p.madde_id, p.birim_maliyet, f.tarih, f.tedarikci
from public.partiler p
join public.faturalar f on f.id = p.fatura_id
order by p.madde_id, f.tarih desc, p.olusturma desc;

-- Stok özeti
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
       (m.kritik_stok > 0 and coalesce(s.stok, 0) <= m.kritik_stok)  as kritik
from public.maddeler m
left join (
  select madde_id,
         sum(kalan) as stok,
         sum(kalan) filter (where skt is null or skt >= current_date) as gecerli_stok,
         min(skt)   filter (where kalan > 0) as en_yakin_skt
  from public.partiler
  group by madde_id
) s on s.madde_id = m.id
left join public.v_son_alis sa on sa.madde_id = m.id;

-- ---------------------------------------------------------------------
-- 3) FONKSİYONLAR (tüm stok işlemleri tek işlemde, yarım kalmaz)
-- ---------------------------------------------------------------------

create or replace function public._kullanici() returns text
language sql stable as $$
  select coalesce(auth.jwt() ->> 'email', '')
$$;

create or replace function public._fmt(x numeric) returns text
language sql immutable as $$
  select rtrim(rtrim(round(coalesce(x,0), 3)::text, '0'), '.')
$$;

-- Bir maddeden, SKT'si en yakın partiden başlayarak stok düşer.
create or replace function public._stoktan_dus(
  p_madde uuid, p_miktar numeric, p_tur text, p_majistral uuid,
  p_aciklama text, p_sadece_gecerli boolean
) returns void
language plpgsql as $$
declare
  r       record;
  v_kalan numeric := p_miktar;
  v_dus   numeric;
  v_ad    text;
  v_birim text;
begin
  for r in
    select id, kalan from public.partiler
    where madde_id = p_madde and kalan > 0
      and (not p_sadece_gecerli or skt is null or skt >= current_date)
    order by skt nulls last, giris_tarihi, olusturma
    for update
  loop
    exit when v_kalan <= 0;
    v_dus := least(r.kalan, v_kalan);
    update public.partiler set kalan = kalan - v_dus where id = r.id;
    insert into public.stok_hareketleri (madde_id, parti_id, tur, miktar, majistral_id, aciklama, kullanici)
    values (p_madde, r.id, p_tur, -v_dus, p_majistral, p_aciklama, public._kullanici());
    v_kalan := v_kalan - v_dus;
  end loop;

  if v_kalan > 0 then
    select ad, birim into v_ad, v_birim from public.maddeler where id = p_madde;
    raise exception 'Yetersiz stok: % — kullanılabilir % %, gereken % % %',
      v_ad, public._fmt(p_miktar - v_kalan), v_birim, public._fmt(p_miktar), v_birim,
      case when p_sadece_gecerli then '(SKT''si geçmiş partiler kullanılmaz)' else '' end;
  end if;
end $$;

-- FATURA KAYDET
-- p = { tedarikci, fatura_no, tarih, aciklama,
--       kalemler: [{ madde_id, ambalaj_adedi, ambalaj_icerik, ambalaj_fiyat,
--                    iskonto_orani, kdv_orani, parti_no, skt }] }
create or replace function public.fatura_kaydet(p jsonb) returns uuid
language plpgsql as $$
declare
  v_id     uuid;
  v_tarih  date := coalesce(nullif(p->>'tarih','')::date, current_date);
  k        jsonb;
  v_parti  uuid;
  v_adet   numeric; v_icerik numeric; v_fiyat numeric; v_isk numeric; v_kdv numeric;
  v_miktar numeric; v_satir numeric; v_toplam numeric := 0;
begin
  if coalesce(trim(p->>'tedarikci'), '') = '' then
    raise exception 'Tedarikçi boş olamaz';
  end if;
  if jsonb_array_length(coalesce(p->'kalemler', '[]'::jsonb)) = 0 then
    raise exception 'Faturada en az bir kalem olmalı';
  end if;

  insert into public.faturalar (fatura_no, tedarikci, tarih, aciklama, kullanici)
  values (nullif(trim(p->>'fatura_no'),''), trim(p->>'tedarikci'), v_tarih,
          nullif(trim(p->>'aciklama'),''), public._kullanici())
  returning id into v_id;

  for k in select * from jsonb_array_elements(p->'kalemler') loop
    v_adet   := (k->>'ambalaj_adedi')::numeric;
    v_icerik := (k->>'ambalaj_icerik')::numeric;
    v_fiyat  := coalesce((k->>'ambalaj_fiyat')::numeric, 0);
    v_isk    := coalesce((k->>'iskonto_orani')::numeric, 0);
    v_kdv    := coalesce((k->>'kdv_orani')::numeric, 0);
    if v_adet is null or v_adet <= 0 or v_icerik is null or v_icerik <= 0 then
      raise exception 'Kalemlerde ambalaj adedi ve içeriği 0''dan büyük olmalı';
    end if;
    if v_fiyat < 0 or v_isk < 0 or v_isk > 100 or v_kdv < 0 then
      raise exception 'Fiyat, iskonto veya KDV oranı geçersiz';
    end if;

    v_miktar := v_adet * v_icerik;
    v_satir  := v_adet * v_fiyat * (1 - v_isk / 100) * (1 + v_kdv / 100);

    insert into public.partiler (madde_id, fatura_id, parti_no, skt, ambalaj_adedi, ambalaj_icerik,
                                 ambalaj_fiyat, iskonto_orani, kdv_orani, miktar, kalan,
                                 birim_maliyet, satir_tutari, giris_tarihi)
    values ((k->>'madde_id')::uuid, v_id, nullif(trim(k->>'parti_no'),''), nullif(k->>'skt','')::date,
            v_adet, v_icerik, v_fiyat, v_isk, v_kdv, v_miktar, v_miktar,
            round(v_satir / v_miktar, 6), round(v_satir, 2), v_tarih)
    returning id into v_parti;

    insert into public.stok_hareketleri (madde_id, parti_id, tur, miktar, fatura_id, kullanici)
    values ((k->>'madde_id')::uuid, v_parti, 'giris', v_miktar, v_id, public._kullanici());

    v_toplam := v_toplam + round(v_satir, 2);
  end loop;

  update public.faturalar set toplam_tutar = v_toplam where id = v_id;
  return v_id;
end $$;

-- FATURA SİL (yalnızca içindeki ürünlerden hiç kullanılmadıysa)
create or replace function public.fatura_sil(p_id uuid) returns void
language plpgsql as $$
begin
  if exists (select 1 from public.partiler where fatura_id = p_id and kalan <> miktar) then
    raise exception 'Bu faturadaki ürünlerden kullanılmış, fatura silinemez. Önce ilgili majistralleri iptal edin veya stok düzeltmesi yapın.';
  end if;
  delete from public.faturalar where id = p_id;
  if not found then raise exception 'Fatura bulunamadı'; end if;
end $$;

-- MAJİSTRAL KAYDET (maliyeti son alış fiyatından hesaplar, stoktan düşer)
-- p = { ad, hasta, aciklama, sablon_id, hazirlanan_miktar, hazirlanan_birim,
--       ek_maliyet, kar_orani, satis_fiyati, kalemler: [{ madde_id, miktar }] }
create or replace function public.majistral_kaydet(p jsonb) returns uuid
language plpgsql as $$
declare
  v_id      uuid;
  k         jsonb;
  v_madde   uuid;
  v_miktar  numeric;
  v_bf      numeric;
  v_malzeme numeric := 0;
  v_ek      numeric := coalesce(nullif(p->>'ek_maliyet','')::numeric, 0);
  v_kar     numeric := nullif(p->>'kar_orani','')::numeric;
  v_toplam  numeric;
  v_satis   numeric;
begin
  if coalesce(trim(p->>'ad'), '') = '' then
    raise exception 'Majistral adı boş olamaz';
  end if;
  if jsonb_array_length(coalesce(p->'kalemler', '[]'::jsonb)) = 0 then
    raise exception 'En az bir madde girilmeli';
  end if;

  insert into public.majistraller (ad, hasta, aciklama, sablon_id, hazirlanan_miktar,
                                   hazirlanan_birim, ek_maliyet, kar_orani, kullanici)
  values (trim(p->>'ad'), nullif(trim(p->>'hasta'),''), nullif(trim(p->>'aciklama'),''),
          nullif(p->>'sablon_id','')::uuid, nullif(p->>'hazirlanan_miktar','')::numeric,
          nullif(p->>'hazirlanan_birim',''), v_ek, v_kar, public._kullanici())
  returning id into v_id;

  for k in select * from jsonb_array_elements(p->'kalemler') loop
    v_madde  := (k->>'madde_id')::uuid;
    v_miktar := (k->>'miktar')::numeric;
    if v_miktar is null or v_miktar <= 0 then
      raise exception 'Kalem miktarı 0''dan büyük olmalı';
    end if;
    select birim_maliyet into v_bf from public.v_son_alis where madde_id = v_madde;
    v_bf := coalesce(v_bf, 0);

    insert into public.majistral_kalemleri (majistral_id, madde_id, miktar, birim_fiyat, tutar)
    values (v_id, v_madde, v_miktar, v_bf, round(v_miktar * v_bf, 2));
    v_malzeme := v_malzeme + round(v_miktar * v_bf, 2);

    perform public._stoktan_dus(v_madde, v_miktar, 'majistral', v_id, trim(p->>'ad'), true);
  end loop;

  v_toplam := v_malzeme + v_ek;
  v_satis  := coalesce(nullif(p->>'satis_fiyati','')::numeric,
                       round(v_toplam * (1 + coalesce(v_kar, 0) / 100), 2));

  update public.majistraller
     set malzeme_maliyeti = v_malzeme, toplam_maliyet = v_toplam, satis_fiyati = v_satis
   where id = v_id;
  return v_id;
end $$;

-- MAJİSTRAL İPTAL (düşülen miktarlar aynı partilere geri eklenir)
create or replace function public.majistral_iptal(p_id uuid) returns void
language plpgsql as $$
declare h record;
begin
  perform 1 from public.majistraller where id = p_id and durum = 'aktif' for update;
  if not found then raise exception 'Majistral bulunamadı veya zaten iptal edilmiş'; end if;

  for h in select * from public.stok_hareketleri where majistral_id = p_id and tur = 'majistral' loop
    update public.partiler set kalan = kalan - h.miktar where id = h.parti_id;
    insert into public.stok_hareketleri (madde_id, parti_id, tur, miktar, majistral_id, aciklama, kullanici)
    values (h.madde_id, h.parti_id, 'majistral_iptal', -h.miktar, p_id, 'İptal', public._kullanici());
  end loop;

  update public.majistraller
     set durum = 'iptal', iptal_tarihi = now(), iptal_eden = public._kullanici()
   where id = p_id;
end $$;

-- STOK DÜZELT
-- p_miktar > 0 : sayım fazlası (yeni parti açılır, maliyeti son alış fiyatı)
-- p_miktar < 0 : fire / imha / sayım eksiği (p_parti verilirse o partiden,
--                verilmezse SKT'si en yakın partiden başlayarak düşülür)
create or replace function public.stok_duzelt(
  p_madde uuid, p_miktar numeric, p_aciklama text,
  p_parti uuid default null, p_parti_no text default null, p_skt date default null
) returns void
language plpgsql as $$
declare
  v_parti uuid;
  v_bf    numeric;
  v_kalan numeric;
begin
  if p_miktar is null or p_miktar = 0 then raise exception 'Miktar 0 olamaz'; end if;
  if coalesce(trim(p_aciklama), '') = '' then raise exception 'Açıklama (neden) yazılmalı'; end if;

  if p_miktar > 0 then
    select birim_maliyet into v_bf from public.v_son_alis where madde_id = p_madde;
    insert into public.partiler (madde_id, parti_no, skt, miktar, kalan, birim_maliyet, satir_tutari)
    values (p_madde, nullif(trim(p_parti_no),''), p_skt, p_miktar, p_miktar,
            coalesce(v_bf, 0), round(p_miktar * coalesce(v_bf, 0), 2))
    returning id into v_parti;
    insert into public.stok_hareketleri (madde_id, parti_id, tur, miktar, aciklama, kullanici)
    values (p_madde, v_parti, 'duzeltme', p_miktar, trim(p_aciklama), public._kullanici());

  elsif p_parti is not null then
    select kalan into v_kalan from public.partiler
     where id = p_parti and madde_id = p_madde for update;
    if not found then raise exception 'Parti bulunamadı'; end if;
    if v_kalan < -p_miktar then
      raise exception 'Bu partide yalnızca % kaldı', public._fmt(v_kalan);
    end if;
    update public.partiler set kalan = kalan + p_miktar where id = p_parti;
    insert into public.stok_hareketleri (madde_id, parti_id, tur, miktar, aciklama, kullanici)
    values (p_madde, p_parti, 'duzeltme', p_miktar, trim(p_aciklama), public._kullanici());

  else
    perform public._stoktan_dus(p_madde, -p_miktar, 'duzeltme', null, trim(p_aciklama), false);
  end if;
end $$;

-- ŞABLON KAYDET (yeni veya güncelleme)
-- p = { id?, ad, aciklama, hazirlanan_miktar, hazirlanan_birim, ek_maliyet, kar_orani,
--       kalemler: [{ madde_id, miktar }] }
create or replace function public.sablon_kaydet(p jsonb) returns uuid
language plpgsql as $$
declare
  v_id uuid := nullif(p->>'id','')::uuid;
  k    record;
begin
  if coalesce(trim(p->>'ad'), '') = '' then raise exception 'Şablon adı boş olamaz'; end if;
  if jsonb_array_length(coalesce(p->'kalemler', '[]'::jsonb)) = 0 then
    raise exception 'Şablonda en az bir madde olmalı';
  end if;

  if v_id is null then
    insert into public.sablonlar (ad, aciklama, hazirlanan_miktar, hazirlanan_birim, ek_maliyet, kar_orani)
    values (trim(p->>'ad'), nullif(trim(p->>'aciklama'),''), nullif(p->>'hazirlanan_miktar','')::numeric,
            nullif(p->>'hazirlanan_birim',''), coalesce(nullif(p->>'ek_maliyet','')::numeric, 0),
            nullif(p->>'kar_orani','')::numeric)
    returning id into v_id;
  else
    update public.sablonlar
       set ad = trim(p->>'ad'), aciklama = nullif(trim(p->>'aciklama'),''),
           hazirlanan_miktar = nullif(p->>'hazirlanan_miktar','')::numeric,
           hazirlanan_birim = nullif(p->>'hazirlanan_birim',''),
           ek_maliyet = coalesce(nullif(p->>'ek_maliyet','')::numeric, 0),
           kar_orani = nullif(p->>'kar_orani','')::numeric
     where id = v_id;
    if not found then raise exception 'Şablon bulunamadı'; end if;
    delete from public.sablon_kalemleri where sablon_id = v_id;
  end if;

  for k in select value, ordinality from jsonb_array_elements(p->'kalemler') with ordinality loop
    insert into public.sablon_kalemleri (sablon_id, madde_id, miktar, sira)
    values (v_id, (k.value->>'madde_id')::uuid, (k.value->>'miktar')::numeric, k.ordinality);
  end loop;
  return v_id;
end $$;

-- ---------------------------------------------------------------------
-- 4) GÜVENLİK: yalnızca giriş yapmış kullanıcılar (siz ve çalışanlar)
-- ---------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array['maddeler','faturalar','partiler','sablonlar','sablon_kalemleri',
                           'majistraller','majistral_kalemleri','stok_hareketleri','ayarlar']
  loop
    execute format('alter table public.%I enable row level security', t);
    execute format('drop policy if exists "giris_yapanlar" on public.%I', t);
    execute format('create policy "giris_yapanlar" on public.%I for all to authenticated using (true) with check (true)', t);
    execute format('revoke all on public.%I from anon', t);
    execute format('grant select, insert, update, delete on public.%I to authenticated', t);
  end loop;
end $$;

revoke all on public.v_stok, public.v_son_alis from anon;
grant select on public.v_stok, public.v_son_alis to authenticated;

revoke execute on function public._kullanici(), public._fmt(numeric),
  public._stoktan_dus(uuid, numeric, text, uuid, text, boolean),
  public.fatura_kaydet(jsonb), public.fatura_sil(uuid), public.majistral_kaydet(jsonb),
  public.majistral_iptal(uuid), public.stok_duzelt(uuid, numeric, text, uuid, text, date),
  public.sablon_kaydet(jsonb)
from public, anon;

grant execute on function public._kullanici(), public._fmt(numeric),
  public._stoktan_dus(uuid, numeric, text, uuid, text, boolean),
  public.fatura_kaydet(jsonb), public.fatura_sil(uuid), public.majistral_kaydet(jsonb),
  public.majistral_iptal(uuid), public.stok_duzelt(uuid, numeric, text, uuid, text, date),
  public.sablon_kaydet(jsonb)
to authenticated;

-- Fonksiyonların arama yolunu sabitle (Supabase güvenlik önerisi)
alter function public._kullanici() set search_path = public;
alter function public._fmt(numeric) set search_path = public;
alter function public._stoktan_dus(uuid, numeric, text, uuid, text, boolean) set search_path = public;
alter function public.fatura_kaydet(jsonb) set search_path = public;
alter function public.fatura_sil(uuid) set search_path = public;
alter function public.majistral_kaydet(jsonb) set search_path = public;
alter function public.majistral_iptal(uuid) set search_path = public;
alter function public.stok_duzelt(uuid, numeric, text, uuid, text, date) set search_path = public;
alter function public.sablon_kaydet(jsonb) set search_path = public;

-- =====================================================================
-- PERSONEL SİSTEMİ (guncelleme_002_personel.sql ile aynı)
-- =====================================================================
create table if not exists public.personel (
  id        uuid primary key default gen_random_uuid(),
  ad        text not null check (length(trim(ad)) > 0),
  aktif     boolean not null default true,
  olusturma timestamptz not null default now()
);
create unique index if not exists personel_ad_uniq on public.personel (lower(ad)) where aktif;

alter table public.personel enable row level security;
drop policy if exists "giris_yapanlar" on public.personel;
create policy "giris_yapanlar" on public.personel for all to authenticated using (true) with check (true);
revoke all on public.personel from anon;
grant select, insert, update, delete on public.personel to authenticated;

-- İşlemi yapan: gönderilen personel adı, yoksa giriş yapan hesabın e-postası
create or replace function public._personel(p text) returns text
language sql stable set search_path = public as $$
  select coalesce(nullif(trim(p), ''), public._kullanici())
$$;

-- Eski imzaları kaldır (yeni personel parametreli sürümler aşağıda)
drop function if exists public._stoktan_dus(uuid, numeric, text, uuid, text, boolean);
drop function if exists public.majistral_iptal(uuid);
drop function if exists public.stok_duzelt(uuid, numeric, text, uuid, text, date);

create or replace function public._stoktan_dus(
  p_madde uuid, p_miktar numeric, p_tur text, p_majistral uuid,
  p_aciklama text, p_sadece_gecerli boolean, p_kullanici text
) returns void
language plpgsql set search_path = public as $$
declare
  r       record;
  v_kalan numeric := p_miktar;
  v_dus   numeric;
  v_ad    text;
  v_birim text;
begin
  for r in
    select id, kalan from public.partiler
    where madde_id = p_madde and kalan > 0
      and (not p_sadece_gecerli or skt is null or skt >= current_date)
    order by skt nulls last, giris_tarihi, olusturma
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

create or replace function public.fatura_kaydet(p jsonb) returns uuid
language plpgsql set search_path = public as $$
declare
  v_id     uuid;
  v_tarih  date := coalesce(nullif(p->>'tarih','')::date, current_date);
  v_kim    text := public._personel(p->>'personel');
  k        jsonb;
  v_parti  uuid;
  v_adet   numeric; v_icerik numeric; v_fiyat numeric; v_isk numeric; v_kdv numeric;
  v_miktar numeric; v_satir numeric; v_toplam numeric := 0;
begin
  if coalesce(trim(p->>'tedarikci'), '') = '' then
    raise exception 'Tedarikçi boş olamaz';
  end if;
  if jsonb_array_length(coalesce(p->'kalemler', '[]'::jsonb)) = 0 then
    raise exception 'Faturada en az bir kalem olmalı';
  end if;

  insert into public.faturalar (fatura_no, tedarikci, tarih, aciklama, kullanici)
  values (nullif(trim(p->>'fatura_no'),''), trim(p->>'tedarikci'), v_tarih,
          nullif(trim(p->>'aciklama'),''), v_kim)
  returning id into v_id;

  for k in select * from jsonb_array_elements(p->'kalemler') loop
    v_adet   := (k->>'ambalaj_adedi')::numeric;
    v_icerik := (k->>'ambalaj_icerik')::numeric;
    v_fiyat  := coalesce((k->>'ambalaj_fiyat')::numeric, 0);
    v_isk    := coalesce((k->>'iskonto_orani')::numeric, 0);
    v_kdv    := coalesce((k->>'kdv_orani')::numeric, 0);
    if v_adet is null or v_adet <= 0 or v_icerik is null or v_icerik <= 0 then
      raise exception 'Kalemlerde ambalaj adedi ve içeriği 0''dan büyük olmalı';
    end if;
    if v_fiyat < 0 or v_isk < 0 or v_isk > 100 or v_kdv < 0 then
      raise exception 'Fiyat, iskonto veya KDV oranı geçersiz';
    end if;

    v_miktar := v_adet * v_icerik;
    v_satir  := v_adet * v_fiyat * (1 - v_isk / 100) * (1 + v_kdv / 100);

    insert into public.partiler (madde_id, fatura_id, parti_no, skt, ambalaj_adedi, ambalaj_icerik,
                                 ambalaj_fiyat, iskonto_orani, kdv_orani, miktar, kalan,
                                 birim_maliyet, satir_tutari, giris_tarihi)
    values ((k->>'madde_id')::uuid, v_id, nullif(trim(k->>'parti_no'),''), nullif(k->>'skt','')::date,
            v_adet, v_icerik, v_fiyat, v_isk, v_kdv, v_miktar, v_miktar,
            round(v_satir / v_miktar, 6), round(v_satir, 2), v_tarih)
    returning id into v_parti;

    insert into public.stok_hareketleri (madde_id, parti_id, tur, miktar, fatura_id, kullanici)
    values ((k->>'madde_id')::uuid, v_parti, 'giris', v_miktar, v_id, v_kim);

    v_toplam := v_toplam + round(v_satir, 2);
  end loop;

  update public.faturalar set toplam_tutar = v_toplam where id = v_id;
  return v_id;
end $$;

create or replace function public.majistral_kaydet(p jsonb) returns uuid
language plpgsql set search_path = public as $$
declare
  v_id      uuid;
  v_kim     text := public._personel(p->>'personel');
  k         jsonb;
  v_madde   uuid;
  v_miktar  numeric;
  v_bf      numeric;
  v_malzeme numeric := 0;
  v_ek      numeric := coalesce(nullif(p->>'ek_maliyet','')::numeric, 0);
  v_kar     numeric := nullif(p->>'kar_orani','')::numeric;
  v_toplam  numeric;
  v_satis   numeric;
begin
  if coalesce(trim(p->>'ad'), '') = '' then
    raise exception 'Majistral adı boş olamaz';
  end if;
  if jsonb_array_length(coalesce(p->'kalemler', '[]'::jsonb)) = 0 then
    raise exception 'En az bir madde girilmeli';
  end if;

  insert into public.majistraller (ad, hasta, aciklama, sablon_id, hazirlanan_miktar,
                                   hazirlanan_birim, ek_maliyet, kar_orani, kullanici)
  values (trim(p->>'ad'), nullif(trim(p->>'hasta'),''), nullif(trim(p->>'aciklama'),''),
          nullif(p->>'sablon_id','')::uuid, nullif(p->>'hazirlanan_miktar','')::numeric,
          nullif(p->>'hazirlanan_birim',''), v_ek, v_kar, v_kim)
  returning id into v_id;

  for k in select * from jsonb_array_elements(p->'kalemler') loop
    v_madde  := (k->>'madde_id')::uuid;
    v_miktar := (k->>'miktar')::numeric;
    if v_miktar is null or v_miktar <= 0 then
      raise exception 'Kalem miktarı 0''dan büyük olmalı';
    end if;
    select birim_maliyet into v_bf from public.v_son_alis where madde_id = v_madde;
    v_bf := coalesce(v_bf, 0);

    insert into public.majistral_kalemleri (majistral_id, madde_id, miktar, birim_fiyat, tutar)
    values (v_id, v_madde, v_miktar, v_bf, round(v_miktar * v_bf, 2));
    v_malzeme := v_malzeme + round(v_miktar * v_bf, 2);

    perform public._stoktan_dus(v_madde, v_miktar, 'majistral', v_id, trim(p->>'ad'), true, v_kim);
  end loop;

  v_toplam := v_malzeme + v_ek;
  v_satis  := coalesce(nullif(p->>'satis_fiyati','')::numeric,
                       round(v_toplam * (1 + coalesce(v_kar, 0) / 100), 2));

  update public.majistraller
     set malzeme_maliyeti = v_malzeme, toplam_maliyet = v_toplam, satis_fiyati = v_satis
   where id = v_id;
  return v_id;
end $$;

create or replace function public.majistral_iptal(p_id uuid, p_personel text default null) returns void
language plpgsql set search_path = public as $$
declare
  h     record;
  v_kim text := public._personel(p_personel);
begin
  perform 1 from public.majistraller where id = p_id and durum = 'aktif' for update;
  if not found then raise exception 'Majistral bulunamadı veya zaten iptal edilmiş'; end if;

  for h in select * from public.stok_hareketleri where majistral_id = p_id and tur = 'majistral' loop
    update public.partiler set kalan = kalan - h.miktar where id = h.parti_id;
    insert into public.stok_hareketleri (madde_id, parti_id, tur, miktar, majistral_id, aciklama, kullanici)
    values (h.madde_id, h.parti_id, 'majistral_iptal', -h.miktar, p_id, 'İptal', v_kim);
  end loop;

  update public.majistraller
     set durum = 'iptal', iptal_tarihi = now(), iptal_eden = v_kim
   where id = p_id;
end $$;

create or replace function public.stok_duzelt(
  p_madde uuid, p_miktar numeric, p_aciklama text,
  p_parti uuid default null, p_parti_no text default null, p_skt date default null,
  p_personel text default null
) returns void
language plpgsql set search_path = public as $$
declare
  v_parti uuid;
  v_bf    numeric;
  v_kalan numeric;
  v_kim   text := public._personel(p_personel);
begin
  if p_miktar is null or p_miktar = 0 then raise exception 'Miktar 0 olamaz'; end if;
  if coalesce(trim(p_aciklama), '') = '' then raise exception 'Açıklama (neden) yazılmalı'; end if;

  if p_miktar > 0 then
    select birim_maliyet into v_bf from public.v_son_alis where madde_id = p_madde;
    insert into public.partiler (madde_id, parti_no, skt, miktar, kalan, birim_maliyet, satir_tutari)
    values (p_madde, nullif(trim(p_parti_no),''), p_skt, p_miktar, p_miktar,
            coalesce(v_bf, 0), round(p_miktar * coalesce(v_bf, 0), 2))
    returning id into v_parti;
    insert into public.stok_hareketleri (madde_id, parti_id, tur, miktar, aciklama, kullanici)
    values (p_madde, v_parti, 'duzeltme', p_miktar, trim(p_aciklama), v_kim);

  elsif p_parti is not null then
    select kalan into v_kalan from public.partiler
     where id = p_parti and madde_id = p_madde for update;
    if not found then raise exception 'Parti bulunamadı'; end if;
    if v_kalan < -p_miktar then
      raise exception 'Bu partide yalnızca % kaldı', public._fmt(v_kalan);
    end if;
    update public.partiler set kalan = kalan + p_miktar where id = p_parti;
    insert into public.stok_hareketleri (madde_id, parti_id, tur, miktar, aciklama, kullanici)
    values (p_madde, p_parti, 'duzeltme', p_miktar, trim(p_aciklama), v_kim);

  else
    perform public._stoktan_dus(p_madde, -p_miktar, 'duzeltme', null, trim(p_aciklama), false, v_kim);
  end if;
end $$;

revoke execute on function public._personel(text),
  public._stoktan_dus(uuid, numeric, text, uuid, text, boolean, text),
  public.majistral_iptal(uuid, text),
  public.stok_duzelt(uuid, numeric, text, uuid, text, date, text)
from public, anon;
grant execute on function public._personel(text),
  public._stoktan_dus(uuid, numeric, text, uuid, text, boolean, text),
  public.majistral_iptal(uuid, text),
  public.stok_duzelt(uuid, numeric, text, uuid, text, date, text),
  public.fatura_kaydet(jsonb), public.majistral_kaydet(jsonb)
to authenticated;

-- =====================================================================
-- HIZLI GÜNCELLEME BİLDİRİMİ (guncelleme_003_surum_bildirimi.sql ile aynı)
-- =====================================================================
create extension if not exists http with schema extensions;

create table if not exists public.uygulama_surum (
  id         int primary key default 1 check (id = 1),
  surum      text not null,
  guncelleme timestamptz not null default now()
);
insert into public.uygulama_surum (id, surum) values (1, '1.0.2') on conflict (id) do nothing;

alter table public.uygulama_surum enable row level security;
drop policy if exists "okuma" on public.uygulama_surum;
create policy "okuma" on public.uygulama_surum for select to authenticated using (true);
revoke all on public.uygulama_surum from anon, authenticated;
grant select on public.uygulama_surum to authenticated;

create or replace function public.surum_bildir(p_surum text) returns text
language plpgsql security definer set search_path = public, extensions as $$
declare
  v_mevcut text;
  v_durum  int;
begin
  if p_surum !~ '^\d{1,4}\.\d{1,4}\.\d{1,4}$' then
    raise exception 'Geçersiz sürüm';
  end if;
  select surum into v_mevcut from public.uygulama_surum where id = 1;
  if v_mevcut is not null and
     string_to_array(p_surum, '.')::int[] <= string_to_array(v_mevcut, '.')::int[] then
    return 'degisiklik yok';
  end if;

  perform extensions.http_set_curlopt('CURLOPT_TIMEOUT_MS', '10000');
  select status into v_durum
    from extensions.http_get('https://github.com/veyseleczakarsu-dotcom/majistral-stok/releases/tag/v' || p_surum);
  if v_durum is distinct from 200 then
    raise exception 'GitHub''da v% sürümü bulunamadı (durum %)', p_surum, v_durum;
  end if;

  insert into public.uygulama_surum (id, surum, guncelleme) values (1, p_surum, now())
  on conflict (id) do update set surum = excluded.surum, guncelleme = now();
  return 'guncellendi';
end $$;

revoke execute on function public.surum_bildir(text) from public;
grant execute on function public.surum_bildir(text) to anon, authenticated;

-- =====================================================================
-- GÜVENLİK SIKILAŞTIRMASI (guncelleme_004_guvenlik.sql ile aynı)
-- =====================================================================
-- ---------- 1) Doğrudan yazmayı kapat ----------
alter function public.fatura_kaydet(jsonb) security definer;
alter function public.fatura_sil(uuid) security definer;
alter function public.majistral_kaydet(jsonb) security definer;
alter function public.majistral_iptal(uuid, text) security definer;
alter function public.stok_duzelt(uuid, numeric, text, uuid, text, date, text) security definer;
alter function public.sablon_kaydet(jsonb) security definer;
alter function public.fatura_sil(uuid) set search_path = public;
alter function public.sablon_kaydet(jsonb) set search_path = public;

revoke insert, update, delete on
  public.partiler, public.stok_hareketleri, public.faturalar,
  public.majistraller, public.majistral_kalemleri, public.sablon_kalemleri
from authenticated;
revoke insert, update on public.sablonlar from authenticated;
revoke insert, update, delete on public.v_stok, public.v_son_alis from authenticated;

-- Yardımcı fonksiyonlar dışarıdan çağrılamasın (stok fonksiyonları içeriden kullanır)
revoke execute on function
  public._stoktan_dus(uuid, numeric, text, uuid, text, boolean, text),
  public._personel(text), public._kullanici(), public._fmt(numeric)
from authenticated, anon, public;

-- ---------- 2) Mükerrer fatura ----------
create unique index if not exists faturalar_no_uniq
  on public.faturalar (lower(trim(tedarikci)), lower(trim(fatura_no)))
  where fatura_no is not null;

-- ---------- 3) Birim kilidi ----------
create or replace function public._madde_birim_kilit() returns trigger
language plpgsql set search_path = public as $$
begin
  if new.birim is distinct from old.birim and (
       exists (select 1 from public.partiler where madde_id = old.id) or
       exists (select 1 from public.majistral_kalemleri where madde_id = old.id) or
       exists (select 1 from public.sablon_kalemleri where madde_id = old.id)) then
    raise exception 'Bu maddenin stok hareketi var, birimi değiştirilemez';
  end if;
  return new;
end $$;
drop trigger if exists madde_birim_kilit on public.maddeler;
create trigger madde_birim_kilit before update of birim on public.maddeler
  for each row execute function public._madde_birim_kilit();

-- ---------- 4) Kritik stok: geçerli stoka göre ----------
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
       (m.kritik_stok > 0 and coalesce(s.gecerli_stok, 0) <= m.kritik_stok) as kritik
from public.maddeler m
left join (
  select madde_id,
         sum(kalan) as stok,
         sum(kalan) filter (where skt is null or skt >= current_date) as gecerli_stok,
         min(skt)   filter (where kalan > 0) as en_yakin_skt
  from public.partiler
  group by madde_id
) s on s.madde_id = m.id
left join public.v_son_alis sa on sa.madde_id = m.id;

-- ---------- 5) Sürüm bildirimi hız sınırı ----------
alter table public.uygulama_surum add column if not exists son_deneme timestamptz;

create or replace function public.surum_bildir(p_surum text) returns text
language plpgsql security definer set search_path = public, extensions as $$
declare
  v_mevcut text;
  v_son    timestamptz;
  v_durum  int;
begin
  if p_surum !~ '^\d{1,4}\.\d{1,4}\.\d{1,4}$' then
    return 'gecersiz surum';
  end if;
  select surum, son_deneme into v_mevcut, v_son from public.uygulama_surum where id = 1 for update;
  if v_mevcut is not null and
     string_to_array(p_surum, '.')::int[] <= string_to_array(v_mevcut, '.')::int[] then
    return 'degisiklik yok';
  end if;
  if v_son is not null and v_son > now() - interval '10 seconds' then
    return 'cok sik deneme';
  end if;
  update public.uygulama_surum set son_deneme = now() where id = 1;

  perform extensions.http_set_curlopt('CURLOPT_TIMEOUT_MS', '8000');
  select status into v_durum
    from extensions.http_get('https://github.com/veyseleczakarsu-dotcom/majistral-stok/releases/tag/v' || p_surum);
  if v_durum is distinct from 200 then
    return 'bulunamadi';
  end if;

  update public.uygulama_surum set surum = p_surum, guncelleme = now() where id = 1;
  return 'guncellendi';
end $$;
revoke execute on function public.surum_bildir(text) from public;
grant execute on function public.surum_bildir(text) to anon, authenticated;

-- ---------- 6) Personel: yönetici ve PIN ----------
alter table public.personel add column if not exists yonetici boolean not null default false;
alter table public.personel add column if not exists pin_hash text;
alter table public.personel add column if not exists hatali_deneme int not null default 0;
alter table public.personel add column if not exists kilit_bitis timestamptz;
do $$ begin
  alter table public.personel add column pin_var boolean generated always as (pin_hash is not null) stored;
exception when duplicate_column then null; end $$;

-- Hiç yönetici yoksa en eski aktif personel yönetici olur
update public.personel set yonetici = true
 where id = (select id from public.personel where aktif order by olusturma limit 1)
   and not exists (select 1 from public.personel where aktif and yonetici);

-- PIN özeti ve deneme sayaçları programdan okunamaz/yazılamaz
revoke select, insert, update, delete on public.personel from authenticated;
grant select (id, ad, aktif, yonetici, pin_var, olusturma) on public.personel to authenticated;
grant insert (ad) on public.personel to authenticated;
grant update (aktif, yonetici) on public.personel to authenticated;

-- İlk personel otomatik yönetici; son yönetici kaldırılamaz
create or replace function public._personel_yonetici_kontrol() returns trigger
language plpgsql set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    if not exists (select 1 from public.personel where aktif and yonetici) then
      new.yonetici := true;
    end if;
    return new;
  end if;
  if (old.aktif and old.yonetici) and not (new.aktif and new.yonetici) and
     not exists (select 1 from public.personel where aktif and yonetici and id <> old.id) then
    raise exception 'En az bir yönetici kalmalı. Önce başka birini yönetici yapın.';
  end if;
  return new;
end $$;
drop trigger if exists personel_yonetici_kontrol on public.personel;
create trigger personel_yonetici_kontrol before insert or update on public.personel
  for each row execute function public._personel_yonetici_kontrol();

-- PIN doğrula: doğruysa true. 5 hatalı denemede 5 dakika kilit.
create or replace function public.personel_pin_dogrula(p_id uuid, p_pin text) returns boolean
language plpgsql security definer set search_path = public, extensions as $$
declare r record;
begin
  select * into r from public.personel where id = p_id and aktif for update;
  if not found then raise exception 'Personel bulunamadı'; end if;
  if r.pin_hash is null then return true; end if;
  if r.kilit_bitis is not null and r.kilit_bitis > now() then
    raise exception 'Çok fazla hatalı PIN denemesi. % dakika sonra tekrar deneyin.',
      ceil(extract(epoch from (r.kilit_bitis - now())) / 60)::int;
  end if;
  if coalesce(p_pin, '') <> '' and crypt(p_pin, r.pin_hash) = r.pin_hash then
    update public.personel set hatali_deneme = 0, kilit_bitis = null where id = p_id;
    return true;
  end if;
  update public.personel
     set hatali_deneme = case when r.hatali_deneme + 1 >= 5 then 0 else r.hatali_deneme + 1 end,
         kilit_bitis   = case when r.hatali_deneme + 1 >= 5 then now() + interval '5 minutes' else null end
   where id = p_id;
  return false;
end $$;

-- PIN belirle / değiştir / kaldır (p_yeni boşsa kaldırır).
-- Yetki: kişinin kendisi (mevcut PIN'iyle) ya da bir yönetici (kendi PIN'iyle).
create or replace function public.personel_pin_ayarla(
  p_hedef uuid, p_yeni text, p_yetkili uuid, p_yetkili_pin text
) returns text
language plpgsql security definer set search_path = public, extensions as $$
declare
  v_yetkili record;
begin
  if coalesce(p_yeni, '') <> '' and p_yeni !~ '^\d{4,6}$' then
    raise exception 'PIN 4-6 haneli rakam olmalı';
  end if;
  select * into v_yetkili from public.personel where id = p_yetkili and aktif;
  if not found then raise exception 'Yetkili personel bulunamadı'; end if;
  if p_yetkili <> p_hedef and not v_yetkili.yonetici then
    raise exception 'Başkasının PIN''ini yalnızca yönetici değiştirebilir';
  end if;
  if not public.personel_pin_dogrula(p_yetkili, p_yetkili_pin) then
    return 'pin hatali';
  end if;
  update public.personel
     set pin_hash = case when coalesce(p_yeni, '') = '' then null else crypt(p_yeni, gen_salt('bf')) end,
         hatali_deneme = 0, kilit_bitis = null
   where id = p_hedef and aktif;
  if not found then raise exception 'Personel bulunamadı'; end if;
  return 'tamam';
end $$;

revoke execute on function public.personel_pin_dogrula(uuid, text),
  public.personel_pin_ayarla(uuid, text, uuid, text),
  public._madde_birim_kilit(), public._personel_yonetici_kontrol()
from public, anon;
grant execute on function public.personel_pin_dogrula(uuid, text),
  public.personel_pin_ayarla(uuid, text, uuid, text)
to authenticated;
