-- YENİ KURULUM İÇİNDİR: boş bir Supabase projesinde bir kez çalıştırılır.
do $$ begin
  if to_regclass('public.maddeler') is not null then
    raise exception 'Bu veritabanı zaten kurulu. schema.sql yalnızca boş projede çalıştırılır; mevcut veritabanında sadece yeni guncelleme_*.sql dosyalarını uygulayın.';
  end if;
end $$;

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

-- =====================================================================
-- SUNUCU TARAFI YETKİ (guncelleme_005_sunucu_yetki.sql ile aynı)
-- =====================================================================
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

-- =====================================================================
-- FATURA DÜZELTME (guncelleme_006_fatura_duzeltme.sql ile aynı)
-- =====================================================================
-- =====================================================================
--  Güncelleme 006 — fatura düzeltme (1.2.0)
--  * fatura_duzelt: ürünleri hiç kullanılmamış faturayı tamamen düzeltir.
--    Eski fatura "Düzeltildi" nedeniyle iptal edilir, yenisi aynı işlemde girilir
--    ve eskisine bağlanır (onceki_fatura_id).
--  * fatura_bilgi_duzelt: ürünleri kullanılmış faturada yalnızca fiyat, iskonto,
--    KDV, parti no, SKT ve başlık bilgilerini düzeltir (miktarlar değişmez).
--  * Her düzeltme fatura_duzeltmeleri tablosuna eski/yeni değerleriyle yazılır.
--  * Yalnızca yönetici. Yalnızca bir kez, 005'ten sonra çalıştırılır.
-- =====================================================================

do $$ begin
  if not exists (select 1 from public.sema_surumu where surum = 5) then
    raise exception 'Önce güncelleme 005 uygulanmalı.';
  end if;
  if exists (select 1 from public.sema_surumu where surum >= 6) then
    raise exception 'Güncelleme 006 zaten uygulanmış.';
  end if;
end $$;

alter table public.faturalar add column if not exists onceki_fatura_id uuid references public.faturalar(id) on delete restrict;

create table if not exists public.fatura_duzeltmeleri (
  id         bigint generated always as identity primary key,
  tarih      timestamptz not null default now(),
  fatura_id  uuid not null references public.faturalar(id) on delete restrict,
  parti_id   uuid references public.partiler(id) on delete restrict,
  tur        text not null check (tur in ('tam', 'bilgi')),
  neden      text not null,
  eski       jsonb,
  yeni       jsonb,
  kullanici  text
);
create index if not exists fatura_duzeltmeleri_fatura_idx on public.fatura_duzeltmeleri (fatura_id, tarih);
alter table public.fatura_duzeltmeleri enable row level security;
drop policy if exists "okuma" on public.fatura_duzeltmeleri;
create policy "okuma" on public.fatura_duzeltmeleri for select to authenticated using (true);
revoke all on public.fatura_duzeltmeleri from anon, authenticated;
grant select on public.fatura_duzeltmeleri to authenticated;

-- ---------- İç: fatura oluştur (oturum kontrolü çağırandadır) ----------
create or replace function public._fatura_olustur(p jsonb, p_kullanici text, p_onceki uuid) returns uuid
language plpgsql set search_path = public as $$
declare
  v_islem  uuid := public._uuid(p->>'islem_id');
  v_id     uuid;
  v_tarih  date := coalesce(nullif(p->>'tarih','')::date, public._bugun());
  k        jsonb;
  v_madde  uuid;
  v_parti  uuid;
  v_adet   numeric; v_mf numeric; v_icerik numeric; v_fiyat numeric; v_isk numeric; v_kdv numeric;
  v_miktar numeric; v_net numeric; v_satir numeric; v_toplam numeric := 0;
begin
  if coalesce(trim(p->>'tedarikci'), '') = '' then raise exception 'Tedarikçi boş olamaz'; end if;
  if jsonb_array_length(coalesce(p->'kalemler', '[]'::jsonb)) = 0 then
    raise exception 'Faturada en az bir kalem olmalı';
  end if;
  if v_tarih > public._bugun() + 1 then raise exception 'Fatura tarihi ileri bir tarih olamaz'; end if;

  insert into public.faturalar (fatura_no, tedarikci, tarih, aciklama, kullanici, islem_id, onceki_fatura_id)
  values (nullif(trim(p->>'fatura_no'),''), trim(p->>'tedarikci'), v_tarih,
          nullif(trim(p->>'aciklama'),''), p_kullanici, v_islem, p_onceki)
  returning id into v_id;

  for k in select * from jsonb_array_elements(p->'kalemler') loop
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
    values (v_madde, v_parti, 'giris', v_miktar, v_id, p_kullanici);
    v_toplam := v_toplam + v_satir;
  end loop;

  update public.faturalar set toplam_tutar = v_toplam where id = v_id;
  return v_id;
end $$;

-- ---------- İç: fatura iptal (oturum kontrolü çağırandadır) ----------
create or replace function public._fatura_iptal(p_id uuid, p_neden text, p_kullanici text) returns void
language plpgsql set search_path = public as $$
declare r record;
begin
  if coalesce(trim(p_neden), '') = '' then raise exception 'İptal nedenini yazın'; end if;
  perform 1 from public.faturalar where id = p_id and durum = 'aktif' for update;
  if not found then raise exception 'Fatura bulunamadı ya da zaten iptal edilmiş'; end if;
  perform 1 from public.partiler where fatura_id = p_id order by id for update;
  if exists (select 1 from public.partiler where fatura_id = p_id and kalan <> miktar)
     or exists (select 1 from public.stok_hareketleri h join public.partiler pa on pa.id = h.parti_id
                where pa.fatura_id = p_id and h.tur <> 'giris') then
    raise exception 'KULLANILMIS: Bu faturadaki ürünler kullanılmış ya da üzerinde işlem yapılmış. Yalnızca fiyat, iskonto, KDV, parti no ve SKT düzeltilebilir.';
  end if;
  for r in select * from public.partiler where fatura_id = p_id order by id loop
    update public.partiler set kalan = 0 where id = r.id;
    insert into public.stok_hareketleri (madde_id, parti_id, tur, miktar, fatura_id, aciklama, kullanici)
    values (r.madde_id, r.id, 'fatura_iptal', -r.miktar, p_id, trim(p_neden), p_kullanici);
  end loop;
  update public.faturalar
     set durum = 'iptal', iptal_tarihi = now(), iptal_eden = p_kullanici, iptal_nedeni = trim(p_neden)
   where id = p_id;
end $$;

-- ---------- Dışa açık fonksiyonlar (aynı imzalar, iç fonksiyonları kullanır) ----------
create or replace function public.fatura_kaydet(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  ben     public.personel := public._oturum(public._uuid(p->>'oturum'));
  v_islem uuid := public._uuid(p->>'islem_id');
  v_id    uuid;
begin
  if v_islem is not null then
    select id into v_id from public.faturalar where islem_id = v_islem;
    if found then return v_id; end if;   -- aynı kayıt tekrar gönderildi
  end if;
  return public._fatura_olustur(p, ben.ad, null);
end $$;

create or replace function public.fatura_iptal(p_id uuid, p_neden text, p_oturum uuid) returns void
language plpgsql security definer set search_path = public as $$
declare ben public.personel := public._oturum(p_oturum, true);
begin
  perform public._fatura_iptal(p_id, p_neden, ben.ad);
end $$;

-- Tam düzeltme: eski fatura iptal + yeni fatura (tek işlem)
-- p = fatura_kaydet ile aynı alanlar + { eski_id, neden }
create or replace function public.fatura_duzelt(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  ben     public.personel := public._oturum(public._uuid(p->>'oturum'), true);
  v_eski  uuid := public._uuid(p->>'eski_id');
  v_neden text := nullif(trim(p->>'neden'), '');
  v_islem uuid := public._uuid(p->>'islem_id');
  v_id    uuid;
  v_eski_ozet jsonb;
begin
  if v_islem is not null then
    select id into v_id from public.faturalar where islem_id = v_islem;
    if found then return v_id; end if;
  end if;
  if v_eski is null then raise exception 'Düzeltilecek fatura belirtilmedi'; end if;
  if v_neden is null then raise exception 'Düzeltme nedenini yazın'; end if;

  select jsonb_build_object('tedarikci', f.tedarikci, 'fatura_no', f.fatura_no, 'tarih', f.tarih, 'toplam', f.toplam_tutar,
           'kalemler', (select jsonb_agg(jsonb_build_object('madde', m.ad, 'adet', pa.ambalaj_adedi, 'mf', pa.mf_adedi,
                         'icerik', pa.ambalaj_icerik, 'fiyat', pa.ambalaj_fiyat, 'iskonto', pa.iskonto_orani, 'kdv', pa.kdv_orani,
                         'parti_no', pa.parti_no, 'skt', pa.skt) order by pa.olusturma, pa.id)
                        from public.partiler pa join public.maddeler m on m.id = pa.madde_id where pa.fatura_id = f.id))
    into v_eski_ozet from public.faturalar f where f.id = v_eski;

  perform public._fatura_iptal(v_eski, 'Düzeltildi: ' || v_neden, ben.ad);
  v_id := public._fatura_olustur(p, ben.ad, v_eski);

  insert into public.fatura_duzeltmeleri (fatura_id, tur, neden, eski, yeni, kullanici)
  values (v_id, 'tam', v_neden, v_eski_ozet, jsonb_build_object('onceki_fatura_id', v_eski), ben.ad);
  return v_id;
end $$;

-- Bilgi düzeltme (kullanılmış fatura): miktarlar değişmez
-- p = { oturum, fatura_id, neden, tedarikci, fatura_no, tarih, aciklama,
--       kalemler: [{ parti_id, ambalaj_fiyat, iskonto_orani, kdv_orani, parti_no, skt }] }
create or replace function public.fatura_bilgi_duzelt(p jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare
  ben     public.personel := public._oturum(public._uuid(p->>'oturum'), true);
  v_id    uuid := public._uuid(p->>'fatura_id');
  v_neden text := nullif(trim(p->>'neden'), '');
  f       record;
  k       jsonb;
  pa      record;
  v_fiyat numeric; v_isk numeric; v_kdv numeric; v_net numeric; v_satir numeric;
  v_tarih date;
  v_eski  jsonb; v_yeni jsonb;
begin
  if v_neden is null then raise exception 'Düzeltme nedenini yazın'; end if;
  select * into f from public.faturalar where id = v_id and durum = 'aktif' for update;
  if not found then raise exception 'Fatura bulunamadı ya da iptal edilmiş'; end if;

  -- Başlık
  if coalesce(trim(p->>'tedarikci'), '') = '' then raise exception 'Tedarikçi boş olamaz'; end if;
  v_tarih := coalesce(nullif(p->>'tarih','')::date, f.tarih);
  if v_tarih > public._bugun() + 1 then raise exception 'Fatura tarihi ileri bir tarih olamaz'; end if;
  v_eski := jsonb_build_object('tedarikci', f.tedarikci, 'fatura_no', f.fatura_no, 'tarih', f.tarih, 'aciklama', f.aciklama);
  v_yeni := jsonb_build_object('tedarikci', trim(p->>'tedarikci'), 'fatura_no', nullif(trim(p->>'fatura_no'),''),
                               'tarih', v_tarih, 'aciklama', nullif(trim(p->>'aciklama'),''));
  if v_eski is distinct from v_yeni then
    update public.faturalar
       set tedarikci = trim(p->>'tedarikci'), fatura_no = nullif(trim(p->>'fatura_no'),''),
           tarih = v_tarih, aciklama = nullif(trim(p->>'aciklama'),'')
     where id = v_id;
    insert into public.fatura_duzeltmeleri (fatura_id, tur, neden, eski, yeni, kullanici)
    values (v_id, 'bilgi', v_neden, v_eski, v_yeni, ben.ad);
  end if;

  -- Kalemler (sabit sırada kilitlenir)
  for k in select e from jsonb_array_elements(coalesce(p->'kalemler', '[]'::jsonb)) e
           order by public._uuid(e->>'parti_id') loop
    select * into pa from public.partiler where id = public._uuid(k->>'parti_id') and fatura_id = v_id for update;
    if not found then raise exception 'Kalem bu faturaya ait değil'; end if;
    v_fiyat := coalesce(public._tutar(nullif(k->>'ambalaj_fiyat','')::numeric, 'Ambalaj fiyatı'), 0);
    v_isk   := coalesce(public._tutar(nullif(k->>'iskonto_orani','')::numeric, 'İskonto', 100), 0);
    v_kdv   := coalesce(public._tutar(nullif(k->>'kdv_orani','')::numeric, 'KDV', 100), 0);
    v_net   := round(pa.ambalaj_adedi * v_fiyat * (1 - v_isk / 100), 2);
    v_satir := v_net + round(v_net * v_kdv / 100, 2);

    v_eski := jsonb_build_object('fiyat', pa.ambalaj_fiyat, 'iskonto', pa.iskonto_orani, 'kdv', pa.kdv_orani,
                                 'parti_no', pa.parti_no, 'skt', pa.skt, 'birim_maliyet', pa.birim_maliyet);
    v_yeni := jsonb_build_object('fiyat', v_fiyat, 'iskonto', v_isk, 'kdv', v_kdv,
                                 'parti_no', nullif(trim(k->>'parti_no'),''), 'skt', nullif(k->>'skt','')::date,
                                 'birim_maliyet', round(v_satir / pa.miktar, 6));
    if v_eski is distinct from v_yeni then
      update public.partiler
         set ambalaj_fiyat = v_fiyat, iskonto_orani = v_isk, kdv_orani = v_kdv,
             parti_no = nullif(trim(k->>'parti_no'),''), skt = nullif(k->>'skt','')::date,
             satir_tutari = v_satir, birim_maliyet = round(v_satir / pa.miktar, 6)
       where id = pa.id;
      insert into public.fatura_duzeltmeleri (fatura_id, parti_id, tur, neden, eski, yeni, kullanici)
      values (v_id, pa.id, 'bilgi', v_neden, v_eski, v_yeni, ben.ad);
    end if;
  end loop;

  update public.faturalar
     set toplam_tutar = (select coalesce(sum(satir_tutari), 0) from public.partiler where fatura_id = v_id)
   where id = v_id;
end $$;

-- ---------- İzinler ----------
revoke execute on function public._fatura_olustur(jsonb, text, uuid), public._fatura_iptal(uuid, text, text)
from public, anon, authenticated;
revoke execute on function public.fatura_duzelt(jsonb), public.fatura_bilgi_duzelt(jsonb) from public, anon;
grant execute on function public.fatura_duzelt(jsonb), public.fatura_bilgi_duzelt(jsonb),
  public.fatura_kaydet(jsonb), public.fatura_iptal(uuid, text, uuid) to authenticated;

insert into public.sema_surumu (surum) values (6);

-- =====================================================================
-- İKİNCİ DENETİM DÜZELTMELERİ (guncelleme_007_denetim2.sql ile aynı)
-- =====================================================================
-- =====================================================================
--  Güncelleme 007 — ikinci denetim düzeltmeleri (1.3.0)
--  * Fatura revizyon numarası: eski formdan gönderilen düzeltme, araya giren
--    başka bir düzeltmeyi ezemez (DEGISTI).
--  * "Kullanılmış fatura" kararı tek yerde (fatura_kullanildi) — ekran da bunu kullanır.
--  * Stok kartında "SKT zorunlu" bilgisi; SKT'si zorunlu olup eksik partiler
--    tüketilmez; SKT'si eksik partiye sonradan SKT girilebilir.
--  * PIN'siz yönetici olamaz; yönetici işlemleri 20 dk içinde kullanılmış oturum ister.
--  * Yedek tüm tabloları (düzeltme geçmişi dahil) kendiliğinden içerir; kim aldığı kaydedilir.
--  * Sayım parti bazında ve sayım açıldığından beri hareket olmadıysa işlenir.
--  * Hasta adı yalnızca personel oturumuyla okunur (ortak hesap şifresi yetmez).
--  * Hareketlerde kullanım anındaki parti no / SKT saklanır.
--  * Düzeltme geçmişi tam önce/sonra özeti ve personel kimliğini tutar.
--  * Tüm stok işlemlerinde aynı kilit sırası (madde, parti).
--  * İşlem kimliği içerikle eşleştirilir; fiyat/SKT düzeltmesinde de işlem kimliği.
--  * Açılış maliyeti (faturası olmayan stok için belgeli maliyet).
--  * Tedarikçi iadesi parti, belge no ve tutarla kaydedilir.
--  * Hazırlanmış majistralde "stoğa geri ekle" iptali ayrı onay ister.
--  * Ayar sınırları anahtar başına; fiyat/oran hassasiyeti sunucuda.
--  Yalnızca bir kez, 006'dan sonra çalıştırılır.
-- =====================================================================

do $$ begin
  if not exists (select 1 from public.sema_surumu where surum = 6) then
    raise exception 'Önce güncelleme 006 uygulanmalı.';
  end if;
  if exists (select 1 from public.sema_surumu where surum >= 7) then
    raise exception 'Güncelleme 007 zaten uygulanmış.';
  end if;
end $$;

-- ---------- Tablo değişiklikleri ----------
alter table public.faturalar add column if not exists revizyon int not null default 0;
alter table public.faturalar add column if not exists islem_ozet text;
alter table public.majistraller add column if not exists islem_ozet text;

alter table public.maddeler add column if not exists skt_gerekli boolean;
update public.maddeler set skt_gerekli = (birim <> 'adet') where skt_gerekli is null;
alter table public.maddeler alter column skt_gerekli set default true;
alter table public.maddeler alter column skt_gerekli set not null;
alter table public.maddeler add column if not exists acilis_maliyeti numeric(16,6) check (acilis_maliyeti is null or acilis_maliyeti > 0);
alter table public.maddeler add column if not exists acilis_maliyet_notu text;

alter table public.stok_hareketleri add column if not exists parti_no text;
alter table public.stok_hareketleri add column if not exists skt date;
alter table public.stok_hareketleri add column if not exists belge_no text;
alter table public.stok_hareketleri add column if not exists tutar numeric(14,2);

alter table public.fatura_duzeltmeleri add column if not exists personel_id uuid references public.personel(id) on delete set null;
alter table public.fatura_duzeltmeleri add column if not exists islem_id uuid;
alter table public.fatura_duzeltmeleri add column if not exists revizyon int;
create index if not exists fatura_duzeltmeleri_islem_idx on public.fatura_duzeltmeleri (islem_id) where islem_id is not null;

create table if not exists public.yedek_kayitlari (
  id          bigint generated always as identity primary key,
  tarih       timestamptz not null default now(),
  personel_id uuid references public.personel(id) on delete set null,
  personel_ad text
);
alter table public.yedek_kayitlari enable row level security;
drop policy if exists "okuma" on public.yedek_kayitlari;
create policy "okuma" on public.yedek_kayitlari for select to authenticated using (true);
revoke all on public.yedek_kayitlari from anon, authenticated;
grant select on public.yedek_kayitlari to authenticated;

-- ---------- Hareketlerde kullanım anındaki parti no / SKT ----------
create or replace function public._hareket_parti_bilgisi() returns trigger
language plpgsql set search_path = public as $$
begin
  if new.parti_id is not null and new.parti_no is null and new.skt is null then
    select parti_no, skt into new.parti_no, new.skt from public.partiler where id = new.parti_id;
  end if;
  return new;
end $$;
drop trigger if exists hareket_parti_bilgisi on public.stok_hareketleri;
create trigger hareket_parti_bilgisi before insert on public.stok_hareketleri
  for each row execute function public._hareket_parti_bilgisi();

-- Mevcut hareketler: sonradan düzeltilmişse düzeltmeden önceki değer, değilse güncel değer
update public.stok_hareketleri h
   set parti_no = x.pn, skt = x.st
  from (select h2.id,
               case when d.id is not null then d.eski->>'parti_no' else p.parti_no end as pn,
               case when d.id is not null then nullif(d.eski->>'skt','')::date else p.skt end as st
          from public.stok_hareketleri h2
          join public.partiler p on p.id = h2.parti_id
          left join lateral (select dz.id, dz.eski from public.fatura_duzeltmeleri dz
                             where dz.parti_id = p.id and dz.tarih > h2.tarih and dz.eski ? 'skt'
                             order by dz.tarih, dz.id limit 1) d on true
         where h2.parti_no is null and h2.skt is null) x
 where x.id = h.id;

-- ---------- Yardımcılar ----------
-- Tutar/oran: ondalık basamak sınırıyla
create or replace function public._tutar(x numeric, alan text, ust numeric default 1e9, ondalik int default null) returns numeric
language plpgsql immutable set search_path = public as $$
begin
  if x is null then return null; end if;
  if x = 'NaN'::numeric or x < 0 or x > ust then
    raise exception '% geçersiz', alan;
  end if;
  if ondalik is not null and x <> round(x, ondalik) then
    raise exception '% en fazla % ondalık basamak olabilir', alan, ondalik;
  end if;
  return x;
end $$;
drop function if exists public._tutar(numeric, text, numeric);

-- Oturum: yönetici işlemleri PIN'li yönetici ve son 20 dakikada kullanılmış oturum ister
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
  if p_yonetici then
    if not p.yonetici then raise exception 'Bu işlem için yönetici yetkisi gerekir.'; end if;
    if p.pin_hash is null then
      raise exception 'Yönetici işlemleri için önce Ayarlar''dan kendinize PIN belirleyin.';
    end if;
    if o.son_kullanim < now() - interval '20 minutes' then
      raise exception 'Personel oturumu sona erdi. Lütfen yeniden personel seçin.';
    end if;
  end if;
  update public.personel_oturum set son_kullanim = now() where token = p_token;
  return p;
end $$;

-- Oturumu canlı tut (program kullanılırken birkaç dakikada bir; PIN gerekmez)
create or replace function public.personel_oturum_yenile(p_token uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform public._oturum(p_token, false);
end $$;

-- ---------- Personel: PIN'siz yönetici olmaz ----------
drop function if exists public.personel_ilk_ekle(text);
create or replace function public.personel_ilk_ekle(p_ad text, p_pin text) returns uuid
language plpgsql security definer set search_path = public, extensions as $$
declare v_id uuid;
begin
  lock table public.personel in share row exclusive mode;
  if exists (select 1 from public.personel where aktif) then
    raise exception 'Personel zaten tanımlı. Yeni personeli yönetici Ayarlar ekranından ekler.';
  end if;
  if coalesce(trim(p_ad), '') = '' then raise exception 'Personel adı boş olamaz'; end if;
  if coalesce(p_pin, '') !~ '^\d{4,6}$' then raise exception 'Yönetici için 4-6 haneli PIN belirleyin'; end if;
  insert into public.personel (ad, yonetici, pin_hash) values (trim(p_ad), true, crypt(p_pin, gen_salt('bf')))
  returning id into v_id;
  return v_id;
end $$;

create or replace function public.personel_guncelle(p_id uuid, p_aktif boolean, p_yonetici boolean, p_oturum uuid)
returns void
language plpgsql security definer set search_path = public as $$
declare ben public.personel; h public.personel;
begin
  ben := public._oturum(p_oturum, true);
  if p_id = ben.id and p_aktif is false then raise exception 'Kendinizi silemezsiniz'; end if;
  select * into h from public.personel where id = p_id for update;
  if not found then raise exception 'Personel bulunamadı'; end if;
  if p_yonetici is true and not h.yonetici and h.pin_hash is null then
    raise exception 'Yönetici yapmadan önce % için PIN belirleyin', h.ad;
  end if;
  update public.personel
     set aktif = coalesce(p_aktif, aktif), yonetici = coalesce(p_yonetici, yonetici)
   where id = p_id;
  if p_aktif is false then delete from public.personel_oturum where personel_id = p_id; end if;
end $$;

create or replace function public.personel_pin_belirle(p_hedef uuid, p_yeni text, p_oturum uuid) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare ben public.personel; h public.personel;
begin
  ben := public._oturum(p_oturum, false);
  if p_hedef <> ben.id then
    perform public._oturum(p_oturum, true);   -- başkasının PIN'i: PIN'li, yakın zamanda doğrulanmış yönetici
  end if;
  if coalesce(p_yeni, '') <> '' and p_yeni !~ '^\d{4,6}$' then
    raise exception 'PIN 4-6 haneli rakam olmalı';
  end if;
  select * into h from public.personel where id = p_hedef and aktif for update;
  if not found then raise exception 'Personel bulunamadı'; end if;
  if coalesce(p_yeni, '') = '' and h.yonetici then
    raise exception 'Yöneticinin PIN''i kaldırılamaz. Önce yöneticiliğini kaldırın.';
  end if;
  update public.personel
     set pin_hash = case when coalesce(p_yeni, '') = '' then null else crypt(p_yeni, gen_salt('bf')) end,
         hatali_deneme = 0, kilit_bitis = null
   where id = p_hedef;
  delete from public.personel_oturum where personel_id = p_hedef and token <> p_oturum;
end $$;

-- ---------- Görünümler ----------
-- Son alış: faturalı alış yoksa maddenin belgeli açılış maliyeti
create or replace view public.v_son_alis with (security_invoker = true) as
select a.madde_id, a.birim_maliyet, a.tarih, a.tedarikci from (
  select distinct on (p.madde_id) p.madde_id, p.birim_maliyet, f.tarih, f.tedarikci
  from public.partiler p
  join public.faturalar f on f.id = p.fatura_id
  where f.durum = 'aktif' and p.birim_maliyet > 0
  order by p.madde_id, f.tarih desc, f.olusturma desc, p.olusturma desc, p.id desc
) a
union all
select m.id, m.acilis_maliyeti, null::date, 'Açılış maliyeti'::text
from public.maddeler m
where m.acilis_maliyeti is not null
  and not exists (select 1 from public.partiler p join public.faturalar f on f.id = p.fatura_id
                  where p.madde_id = m.id and f.durum = 'aktif' and p.birim_maliyet > 0);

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
       (sa.birim_maliyet is not null)                         as fiyat_var,
       m.skt_gerekli,
       coalesce(s.skt_eksik_stok, 0)                          as skt_eksik_stok,
       m.acilis_maliyeti,
       m.acilis_maliyet_notu
from public.maddeler m
left join (
  select p.madde_id,
         sum(p.kalan) as stok,
         sum(p.kalan) filter (where p.skt >= public._bugun() or (p.skt is null and not mm.skt_gerekli)) as gecerli_stok,
         sum(p.kalan) filter (where p.skt is null and mm.skt_gerekli) as skt_eksik_stok,
         min(p.skt)   filter (where p.kalan > 0) as en_yakin_skt
  from public.partiler p join public.maddeler mm on mm.id = p.madde_id
  group by p.madde_id
) s on s.madde_id = m.id
left join public.v_son_alis sa on sa.madde_id = m.id;

-- ---------- Kullanılmış fatura kararı (tek yerde) ----------
create or replace function public.fatura_kullanildi(p_id uuid) returns boolean
language sql stable set search_path = public as $$
  select exists (select 1 from public.partiler where fatura_id = p_id and kalan <> miktar)
      or exists (select 1 from public.stok_hareketleri h join public.partiler pa on pa.id = h.parti_id
                 where pa.fatura_id = p_id and h.tur <> 'giris')
$$;

-- Fatura özeti (düzeltme geçmişi için önce/sonra)
create or replace function public._fatura_ozet(p_id uuid) returns jsonb
language sql stable set search_path = public as $$
  select jsonb_build_object('fatura_id', f.id, 'tedarikci', f.tedarikci, 'fatura_no', f.fatura_no, 'tarih', f.tarih,
           'aciklama', f.aciklama, 'toplam', f.toplam_tutar, 'revizyon', f.revizyon,
           'kalemler', (select coalesce(jsonb_agg(jsonb_build_object('madde', m.ad, 'birim', m.birim, 'adet', pa.ambalaj_adedi,
                         'mf', pa.mf_adedi, 'icerik', pa.ambalaj_icerik, 'miktar', pa.miktar, 'fiyat', pa.ambalaj_fiyat,
                         'iskonto', pa.iskonto_orani, 'kdv', pa.kdv_orani, 'parti_no', pa.parti_no, 'skt', pa.skt,
                         'birim_maliyet', pa.birim_maliyet, 'tutar', pa.satir_tutari) order by pa.olusturma, pa.id), '[]'::jsonb)
                        from public.partiler pa join public.maddeler m on m.id = pa.madde_id where pa.fatura_id = f.id))
  from public.faturalar f where f.id = p_id
$$;

-- ---------- Stoktan düşme: önce maddenin partileri id sırasıyla kilitlenir, sonra FEFO ----------
create or replace function public._stoktan_dus(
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
  v_gerekli boolean;
begin
  select ad, birim, skt_gerekli into v_ad, v_birim, v_gerekli from public.maddeler where id = p_madde;
  perform 1 from public.partiler where madde_id = p_madde and kalan > 0 order by id for update;
  for r in
    select id, kalan from public.partiler
    where madde_id = p_madde and kalan > 0
      and (not p_sadece_gecerli or skt >= public._bugun() or (skt is null and not v_gerekli))
    order by skt nulls last, giris_tarihi, olusturma, id
  loop
    exit when v_kalan <= 0;
    v_dus := least(r.kalan, v_kalan);
    update public.partiler set kalan = kalan - v_dus where id = r.id;
    insert into public.stok_hareketleri (madde_id, parti_id, tur, miktar, majistral_id, aciklama, kullanici)
    values (p_madde, r.id, p_tur, -v_dus, p_majistral, p_aciklama, p_kullanici);
    v_kalan := v_kalan - v_dus;
  end loop;

  if v_kalan > 0 then
    raise exception 'Yetersiz stok: % — kullanılabilir % %, gereken % % %',
      v_ad, public._fmt(p_miktar - v_kalan), v_birim, public._fmt(p_miktar), v_birim,
      case when p_sadece_gecerli then '(SKT''si geçmiş ya da SKT''si girilmemiş partiler kullanılmaz)' else '' end;
  end if;
end $$;

-- ---------- Maddeler ----------
create or replace function public.madde_kaydet(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  ben  public.personel := public._oturum(public._uuid(p->>'oturum'));
  v_id uuid := public._uuid(p->>'id');
  v_kritik numeric := coalesce(public._tutar(nullif(p->>'kritik_stok','')::numeric, 'Kritik seviye', 1e9, 3), 0);
  v_acilis numeric := nullif(public._tutar(nullif(p->>'acilis_maliyeti','')::numeric, 'Açılış maliyeti', 1e9, 6), 0);
  v_not    text := nullif(trim(p->>'acilis_maliyet_notu'), '');
  v_gerekli boolean;
  m public.maddeler;
begin
  if coalesce(trim(p->>'ad'), '') = '' then raise exception 'Madde adı boş olamaz'; end if;
  if v_acilis is not null and v_not is null then
    raise exception 'Açılış maliyetinin dayanağını (belge no / açıklama) not olarak yazın';
  end if;
  if v_id is null then
    v_gerekli := coalesce((p->>'skt_gerekli')::boolean, coalesce(p->>'birim', 'g') <> 'adet');
    -- Varsayılandan farklı SKT kuralı ve açılış maliyeti yönetici işidir
    if v_acilis is not null or v_gerekli <> (coalesce(p->>'birim', 'g') <> 'adet') then
      perform public._oturum(public._uuid(p->>'oturum'), true);
    end if;
    insert into public.maddeler (ad, birim, kritik_stok, notlar, skt_gerekli, acilis_maliyeti, acilis_maliyet_notu)
    values (trim(p->>'ad'), coalesce(p->>'birim', 'g'), v_kritik, nullif(trim(p->>'notlar'), ''), v_gerekli,
            v_acilis, case when v_acilis is not null then v_not end)
    returning id into v_id;
  else
    select * into m from public.maddeler where id = v_id for update;
    if not found then raise exception 'Madde bulunamadı'; end if;
    v_gerekli := coalesce((p->>'skt_gerekli')::boolean, m.skt_gerekli);
    if v_gerekli is distinct from m.skt_gerekli
       or (p ? 'acilis_maliyeti' and (v_acilis is distinct from m.acilis_maliyeti or v_not is distinct from m.acilis_maliyet_notu)) then
      perform public._oturum(public._uuid(p->>'oturum'), true);
    end if;
    update public.maddeler
       set ad = trim(p->>'ad'), birim = coalesce(p->>'birim', birim),
           kritik_stok = v_kritik, notlar = nullif(trim(p->>'notlar'), ''),
           skt_gerekli = v_gerekli,
           acilis_maliyeti = case when p ? 'acilis_maliyeti' then v_acilis else acilis_maliyeti end,
           acilis_maliyet_notu = case when p ? 'acilis_maliyeti' then case when v_acilis is not null then v_not end
                                      else acilis_maliyet_notu end
     where id = v_id;
  end if;
  return v_id;
end $$;

-- SKT'si girilmemiş partiye SKT girme (yönetici). Faturalı partide düzeltme geçmişine yazılır.
create or replace function public.parti_skt_belirle(p_parti uuid, p_skt date, p_parti_no text, p_oturum uuid) returns void
language plpgsql security definer set search_path = public as $$
declare ben public.personel := public._oturum(p_oturum, true); pa record;
begin
  if p_skt is null then raise exception 'SKT girin'; end if;
  select * into pa from public.partiler where id = p_parti for update;
  if not found then raise exception 'Parti bulunamadı'; end if;
  if pa.skt is not null then raise exception 'Bu partinin SKT''si zaten var; faturadan "Düzelt" ile değiştirin.'; end if;
  update public.partiler set skt = p_skt, parti_no = coalesce(nullif(trim(p_parti_no), ''), parti_no) where id = p_parti;
  if pa.fatura_id is not null then
    insert into public.fatura_duzeltmeleri (fatura_id, parti_id, tur, neden, eski, yeni, kullanici, personel_id)
    values (pa.fatura_id, pa.id, 'bilgi', 'Eksik SKT girildi',
            jsonb_build_object('skt', null, 'parti_no', pa.parti_no),
            jsonb_build_object('skt', p_skt, 'parti_no', coalesce(nullif(trim(p_parti_no), ''), pa.parti_no)), ben.ad, ben.id);
    update public.faturalar set revizyon = revizyon + 1 where id = pa.fatura_id;
  end if;
  insert into public.stok_hareketleri (madde_id, parti_id, tur, miktar, aciklama, kullanici, parti_no, skt)
  values (pa.madde_id, pa.id, 'duzeltme', 0, 'Eksik SKT girildi: ' || to_char(p_skt, 'DD.MM.YYYY'), ben.ad,
          coalesce(nullif(trim(p_parti_no), ''), pa.parti_no), p_skt);
end $$;

-- ---------- Ayarlar: anahtar başına sınır ----------
create or replace function public.ayar_kaydet(p jsonb, p_oturum uuid) returns void
language plpgsql security definer set search_path = public as $$
declare k text; v numeric;
begin
  perform public._oturum(p_oturum, true);
  for k in select jsonb_object_keys(p) loop
    v := (p->>k)::numeric;
    if k = 'kar_orani' then
      if v is null or v < -100 or v > 100000 or v <> round(v, 2) then raise exception 'Kâr oranı -100 ile 100000 arasında, en fazla 2 ondalık olmalı'; end if;
    elsif k = 'kdv_orani' then
      if v is null or v < 0 or v > 100 or v <> round(v, 2) then raise exception 'KDV 0-100 arasında, en fazla 2 ondalık olmalı'; end if;
    elsif k = 'skt_uyari_gun' then
      if v is null or v < 0 or v > 3650 or v <> trunc(v) then raise exception 'SKT uyarı günü 0-3650 arasında tam sayı olmalı'; end if;
    else
      raise exception 'Bilinmeyen ayar: %', k;
    end if;
    insert into public.ayarlar (anahtar, deger) values (k, v::text)
    on conflict (anahtar) do update set deger = excluded.deger;
  end loop;
end $$;

-- ---------- Faturalar ----------
create or replace function public._fatura_olustur(p jsonb, p_kullanici text, p_onceki uuid) returns uuid
language plpgsql set search_path = public as $$
declare
  v_islem  uuid := public._uuid(p->>'islem_id');
  v_id     uuid;
  v_tarih  date := coalesce(nullif(p->>'tarih','')::date, public._bugun());
  k        jsonb;
  m        public.maddeler;
  v_madde  uuid;
  v_parti  uuid;
  v_skt    date;
  v_adet   numeric; v_mf numeric; v_icerik numeric; v_fiyat numeric; v_isk numeric; v_kdv numeric;
  v_miktar numeric; v_net numeric; v_satir numeric; v_toplam numeric := 0;
begin
  if coalesce(trim(p->>'tedarikci'), '') = '' then raise exception 'Tedarikçi boş olamaz'; end if;
  if jsonb_array_length(coalesce(p->'kalemler', '[]'::jsonb)) = 0 then
    raise exception 'Faturada en az bir kalem olmalı';
  end if;
  if v_tarih > public._bugun() + 1 then raise exception 'Fatura tarihi ileri bir tarih olamaz'; end if;

  insert into public.faturalar (fatura_no, tedarikci, tarih, aciklama, kullanici, islem_id, onceki_fatura_id, islem_ozet)
  values (nullif(trim(p->>'fatura_no'),''), trim(p->>'tedarikci'), v_tarih,
          nullif(trim(p->>'aciklama'),''), p_kullanici, v_islem, p_onceki, public._islem_ozet(p))
  returning id into v_id;

  for k in select * from jsonb_array_elements(p->'kalemler') loop
    v_madde := public._uuid(k->>'madde_id');
    if v_madde is null then
      if coalesce(trim(k->>'yeni_ad'), '') = '' then raise exception 'Kalemde madde seçilmemiş'; end if;
      select id into v_madde from public.maddeler where lower(ad) = lower(trim(k->>'yeni_ad'));
      if v_madde is null then
        insert into public.maddeler (ad, birim, skt_gerekli)
        values (trim(k->>'yeni_ad'), coalesce(k->>'yeni_birim', 'g'), coalesce(k->>'yeni_birim', 'g') <> 'adet')
        returning id into v_madde;
      elsif (select birim from public.maddeler where id = v_madde) <> coalesce(k->>'yeni_birim', 'g') then
        raise exception '"%" maddesi zaten % biriminde kayıtlı', trim(k->>'yeni_ad'), (select birim from public.maddeler where id = v_madde);
      end if;
    end if;
    select * into m from public.maddeler where id = v_madde and aktif;
    if not found then raise exception 'Kalemdeki madde bulunamadı ya da pasif'; end if;

    v_skt    := nullif(k->>'skt','')::date;
    if v_skt is null and m.skt_gerekli then raise exception '%: SKT zorunlu', m.ad; end if;
    v_adet   := public._miktar((k->>'ambalaj_adedi')::numeric, 'Ambalaj adedi');
    v_mf     := coalesce(public._tutar(nullif(k->>'mf_adedi','')::numeric, 'MF adedi', 1e9, 3), 0);
    v_icerik := public._miktar((k->>'ambalaj_icerik')::numeric, 'Ambalaj içeriği');
    v_fiyat  := coalesce(public._tutar(nullif(k->>'ambalaj_fiyat','')::numeric, 'Ambalaj fiyatı', 1e9, 4), 0);
    v_isk    := coalesce(public._tutar(nullif(k->>'iskonto_orani','')::numeric, 'İskonto', 100, 2), 0);
    v_kdv    := coalesce(public._tutar(nullif(k->>'kdv_orani','')::numeric, 'KDV', 100, 2), 0);

    v_miktar := public._miktar((v_adet + v_mf) * v_icerik, 'Toplam miktar');
    v_net    := round(v_adet * v_fiyat * (1 - v_isk / 100), 2);
    v_satir  := v_net + round(v_net * v_kdv / 100, 2);

    insert into public.partiler (madde_id, fatura_id, parti_no, skt, ambalaj_adedi, mf_adedi, ambalaj_icerik,
                                 ambalaj_fiyat, iskonto_orani, kdv_orani, miktar, kalan,
                                 birim_maliyet, satir_tutari, giris_tarihi)
    values (v_madde, v_id, nullif(trim(k->>'parti_no'),''), v_skt,
            v_adet, v_mf, v_icerik, v_fiyat, v_isk, v_kdv, v_miktar, v_miktar,
            round(v_satir / v_miktar, 6), v_satir, v_tarih)
    returning id into v_parti;

    insert into public.stok_hareketleri (madde_id, parti_id, tur, miktar, fatura_id, kullanici)
    values (v_madde, v_parti, 'giris', v_miktar, v_id, p_kullanici);
    v_toplam := v_toplam + v_satir;
  end loop;

  update public.faturalar set toplam_tutar = v_toplam where id = v_id;
  return v_id;
end $$;

-- İşlem içeriğinin özeti: aynı işlem kimliği farklı içerikle gelirse reddedilir
create or replace function public._islem_ozet(p jsonb) returns text
language sql immutable set search_path = public as $$
  select md5(coalesce(p->'kalemler', 'null'::jsonb)::text || '|' || coalesce(trim(p->>'tedarikci'), trim(p->>'ad'), ''))
$$;

create or replace function public._fatura_iptal(p_id uuid, p_neden text, p_kullanici text) returns void
language plpgsql set search_path = public as $$
declare r record;
begin
  if coalesce(trim(p_neden), '') = '' then raise exception 'İptal nedenini yazın'; end if;
  perform 1 from public.faturalar where id = p_id and durum = 'aktif' for update;
  if not found then raise exception 'Fatura bulunamadı ya da zaten iptal edilmiş'; end if;
  perform 1 from public.partiler where fatura_id = p_id order by madde_id, id for update;
  if public.fatura_kullanildi(p_id) then
    raise exception 'KULLANILMIS: Bu faturadaki ürünler kullanılmış ya da üzerinde işlem yapılmış. Yalnızca fiyat, iskonto, KDV, parti no ve SKT düzeltilebilir.';
  end if;
  for r in select * from public.partiler where fatura_id = p_id order by madde_id, id loop
    update public.partiler set kalan = 0 where id = r.id;
    insert into public.stok_hareketleri (madde_id, parti_id, tur, miktar, fatura_id, aciklama, kullanici)
    values (r.madde_id, r.id, 'fatura_iptal', -r.miktar, p_id, trim(p_neden), p_kullanici);
  end loop;
  update public.faturalar
     set durum = 'iptal', iptal_tarihi = now(), iptal_eden = p_kullanici, iptal_nedeni = trim(p_neden),
         revizyon = revizyon + 1
   where id = p_id;
end $$;

create or replace function public.fatura_kaydet(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  ben     public.personel := public._oturum(public._uuid(p->>'oturum'));
  v_islem uuid := public._uuid(p->>'islem_id');
  f       record;
begin
  if v_islem is not null then
    select id, islem_ozet into f from public.faturalar where islem_id = v_islem;
    if found then
      if f.islem_ozet is not null and f.islem_ozet <> public._islem_ozet(p) then
        raise exception 'Bu işlem kimliği farklı içerikli bir kayıt için kullanılmış. Formu yeniden açıp tekrar girin.';
      end if;
      return f.id;   -- aynı kayıt tekrar gönderildi
    end if;
  end if;
  return public._fatura_olustur(p, ben.ad, null);
end $$;

-- Tam düzeltme: p = fatura alanları + { eski_id, neden, revizyon }
create or replace function public.fatura_duzelt(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  ben     public.personel := public._oturum(public._uuid(p->>'oturum'), true);
  v_eski  uuid := public._uuid(p->>'eski_id');
  v_neden text := nullif(trim(p->>'neden'), '');
  v_islem uuid := public._uuid(p->>'islem_id');
  v_rev   int  := nullif(p->>'revizyon','')::int;
  v_id    uuid;
  f       record;
  v_eski_ozet jsonb;
begin
  if v_islem is not null then
    select id, islem_ozet into f from public.faturalar where islem_id = v_islem;
    if found then
      if f.islem_ozet is not null and f.islem_ozet <> public._islem_ozet(p) then
        raise exception 'Bu işlem kimliği farklı içerikli bir kayıt için kullanılmış. Formu yeniden açıp tekrar girin.';
      end if;
      return f.id;
    end if;
  end if;
  if v_eski is null then raise exception 'Düzeltilecek fatura belirtilmedi'; end if;
  if v_neden is null then raise exception 'Düzeltme nedenini yazın'; end if;
  select * into f from public.faturalar where id = v_eski for update;
  if not found or f.durum <> 'aktif' then raise exception 'DEGISTI: Fatura bulunamadı ya da bu arada iptal / düzeltme yapılmış. Faturayı yeniden açın.'; end if;
  if v_rev is null or v_rev <> f.revizyon then
    raise exception 'DEGISTI: Bu fatura siz formu açtıktan sonra başka biri tarafından değiştirildi. Faturayı yeniden açıp değişiklikleri kontrol edin.';
  end if;

  v_eski_ozet := public._fatura_ozet(v_eski);
  perform public._fatura_iptal(v_eski, 'Düzeltildi: ' || v_neden, ben.ad);
  v_id := public._fatura_olustur(p, ben.ad, v_eski);

  insert into public.fatura_duzeltmeleri (fatura_id, tur, neden, eski, yeni, kullanici, personel_id, islem_id, revizyon)
  values (v_id, 'tam', v_neden, v_eski_ozet, public._fatura_ozet(v_id), ben.ad, ben.id, v_islem, f.revizyon);
  return v_id;
end $$;

-- Bilgi düzeltme (kullanılmış fatura): miktarlar değişmez.
-- p = { oturum, islem_id, revizyon, fatura_id, neden, tedarikci, fatura_no, tarih, aciklama,
--       kalemler: [ yalnızca değişen kalemler: { parti_id, ambalaj_fiyat, iskonto_orani, kdv_orani, parti_no, skt } ] }
create or replace function public.fatura_bilgi_duzelt(p jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare
  ben     public.personel := public._oturum(public._uuid(p->>'oturum'), true);
  v_id    uuid := public._uuid(p->>'fatura_id');
  v_neden text := nullif(trim(p->>'neden'), '');
  v_islem uuid := public._uuid(p->>'islem_id');
  v_rev   int  := nullif(p->>'revizyon','')::int;
  f       record;
  k       jsonb;
  pa      record;
  v_fiyat numeric; v_isk numeric; v_kdv numeric; v_net numeric; v_satir numeric; v_skt date;
  v_tarih date;
  v_eski  jsonb; v_yeni jsonb;
  v_degisti boolean := false;
begin
  if v_neden is null then raise exception 'Düzeltme nedenini yazın'; end if;
  select * into f from public.faturalar where id = v_id for update;
  if not found then raise exception 'Fatura bulunamadı'; end if;
  -- Aynı düzeltme tekrar gönderildiyse (yanıt kaybolduysa) ikinci kez işleme
  if v_islem is not null and exists (select 1 from public.fatura_duzeltmeleri where islem_id = v_islem) then return; end if;
  if f.durum <> 'aktif' then raise exception 'DEGISTI: Fatura bu arada iptal edilmiş. Faturayı yeniden açın.'; end if;
  if v_rev is null or v_rev <> f.revizyon then
    raise exception 'DEGISTI: Bu fatura siz formu açtıktan sonra başka biri tarafından değiştirildi. Faturayı yeniden açıp değişiklikleri kontrol edin.';
  end if;
  -- Partiler madde + id sırasıyla kilitlenir (diğer stok işlemleriyle aynı sıra)
  perform 1 from public.partiler where fatura_id = v_id order by madde_id, id for update;

  -- Başlık
  if coalesce(trim(p->>'tedarikci'), '') = '' then raise exception 'Tedarikçi boş olamaz'; end if;
  v_tarih := coalesce(nullif(p->>'tarih','')::date, f.tarih);
  if v_tarih > public._bugun() + 1 then raise exception 'Fatura tarihi ileri bir tarih olamaz'; end if;
  v_eski := jsonb_build_object('tedarikci', f.tedarikci, 'fatura_no', f.fatura_no, 'tarih', f.tarih, 'aciklama', f.aciklama);
  v_yeni := jsonb_build_object('tedarikci', trim(p->>'tedarikci'), 'fatura_no', nullif(trim(p->>'fatura_no'),''),
                               'tarih', v_tarih, 'aciklama', nullif(trim(p->>'aciklama'),''));
  if v_eski is distinct from v_yeni then
    update public.faturalar
       set tedarikci = trim(p->>'tedarikci'), fatura_no = nullif(trim(p->>'fatura_no'),''),
           tarih = v_tarih, aciklama = nullif(trim(p->>'aciklama'),'')
     where id = v_id;
    insert into public.fatura_duzeltmeleri (fatura_id, tur, neden, eski, yeni, kullanici, personel_id, islem_id, revizyon)
    values (v_id, 'bilgi', v_neden, v_eski, v_yeni, ben.ad, ben.id, v_islem, f.revizyon);
    v_degisti := true;
  end if;

  for k in select e from jsonb_array_elements(coalesce(p->'kalemler', '[]'::jsonb)) e loop
    select pa2.*, m.ad as madde_ad, m.skt_gerekli into pa
      from public.partiler pa2 join public.maddeler m on m.id = pa2.madde_id
     where pa2.id = public._uuid(k->>'parti_id') and pa2.fatura_id = v_id;
    if not found then raise exception 'Kalem bu faturaya ait değil'; end if;
    v_fiyat := coalesce(public._tutar(nullif(k->>'ambalaj_fiyat','')::numeric, 'Ambalaj fiyatı', 1e9, 4), 0);
    v_isk   := coalesce(public._tutar(nullif(k->>'iskonto_orani','')::numeric, 'İskonto', 100, 2), 0);
    v_kdv   := coalesce(public._tutar(nullif(k->>'kdv_orani','')::numeric, 'KDV', 100, 2), 0);
    v_skt   := nullif(k->>'skt','')::date;
    if v_skt is null and pa.skt is not null and pa.skt_gerekli then
      raise exception '%: SKT silinemez (bu madde için SKT zorunlu)', pa.madde_ad;
    end if;
    v_net   := round(pa.ambalaj_adedi * v_fiyat * (1 - v_isk / 100), 2);
    v_satir := v_net + round(v_net * v_kdv / 100, 2);

    v_eski := jsonb_build_object('fiyat', pa.ambalaj_fiyat, 'iskonto', pa.iskonto_orani, 'kdv', pa.kdv_orani,
                                 'parti_no', pa.parti_no, 'skt', pa.skt, 'birim_maliyet', pa.birim_maliyet, 'tutar', pa.satir_tutari);
    v_yeni := jsonb_build_object('fiyat', v_fiyat, 'iskonto', v_isk, 'kdv', v_kdv,
                                 'parti_no', nullif(trim(k->>'parti_no'),''), 'skt', v_skt,
                                 'birim_maliyet', round(v_satir / pa.miktar, 6), 'tutar', v_satir);
    if v_eski is distinct from v_yeni then
      update public.partiler
         set ambalaj_fiyat = v_fiyat, iskonto_orani = v_isk, kdv_orani = v_kdv,
             parti_no = nullif(trim(k->>'parti_no'),''), skt = v_skt,
             satir_tutari = v_satir, birim_maliyet = round(v_satir / pa.miktar, 6)
       where id = pa.id;
      insert into public.fatura_duzeltmeleri (fatura_id, parti_id, tur, neden, eski, yeni, kullanici, personel_id, islem_id, revizyon)
      values (v_id, pa.id, 'bilgi', v_neden, v_eski, v_yeni, ben.ad, ben.id, v_islem, f.revizyon);
      v_degisti := true;
    end if;
  end loop;

  if v_degisti then
    update public.faturalar
       set toplam_tutar = (select coalesce(sum(satir_tutari), 0) from public.partiler where fatura_id = v_id),
           revizyon = revizyon + 1
     where id = v_id;
  end if;
end $$;

-- ---------- Majistral ----------
create or replace function public.majistral_kaydet(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  ben       public.personel := public._oturum(public._uuid(p->>'oturum'));
  v_islem   uuid := public._uuid(p->>'islem_id');
  v_id      uuid;
  f         record;
  k         record;
  v_bf      numeric;
  v_eksik   boolean := false;
  v_malzeme numeric := 0;
  v_ek      numeric := coalesce(public._tutar(nullif(p->>'ek_maliyet','')::numeric, 'Ek maliyet', 1e9, 2), 0);
  v_kar     numeric := public._kar(nullif(p->>'kar_orani','')::numeric);
  v_satis   numeric := public._tutar(nullif(p->>'satis_fiyati','')::numeric, 'Satış fiyatı', 1e9, 2);
  v_bek     numeric := nullif(p->>'beklenen_maliyet','')::numeric;
  v_toplam  numeric;
begin
  if v_islem is not null then
    select id, islem_ozet into f from public.majistraller where islem_id = v_islem;
    if found then
      if f.islem_ozet is not null and f.islem_ozet <> public._islem_ozet(p) then
        raise exception 'Bu işlem kimliği farklı içerikli bir kayıt için kullanılmış. Formu yeniden açıp tekrar girin.';
      end if;
      return f.id;   -- aynı kayıt tekrar gönderildi
    end if;
  end if;
  if coalesce(trim(p->>'ad'), '') = '' then raise exception 'Majistral adı boş olamaz'; end if;
  if jsonb_array_length(coalesce(p->'kalemler', '[]'::jsonb)) = 0 then
    raise exception 'En az bir madde girilmeli';
  end if;

  insert into public.majistraller (ad, hasta, aciklama, sablon_id, hazirlanan_miktar,
                                   hazirlanan_birim, ek_maliyet, kar_orani, kullanici, islem_id, islem_ozet)
  values (trim(p->>'ad'), nullif(trim(p->>'hasta'),''), nullif(trim(p->>'aciklama'),''),
          public._uuid(p->>'sablon_id'), public._tutar(nullif(p->>'hazirlanan_miktar','')::numeric, 'Hazırlanan miktar', 1e9, 3),
          nullif(p->>'hazirlanan_birim',''), v_ek, v_kar, ben.ad, v_islem, public._islem_ozet(p))
  returning id into v_id;

  -- Kilit sırası: madde, sonra parti (tüm stok işlemlerinde aynı)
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

-- İptal. Malzemeyi stoğa geri eklemek (kayıt hatası) ayrıca "hazırlanmadı" onayı ister.
drop function if exists public.majistral_iptal(uuid, boolean, text, uuid);
create or replace function public.majistral_iptal(p_id uuid, p_iade boolean, p_neden text, p_oturum uuid,
                                                  p_hazirlanmadi_onay boolean default false) returns void
language plpgsql security definer set search_path = public as $$
declare
  ben public.personel := public._oturum(p_oturum, true);
  h   record;
begin
  if p_iade is null then raise exception 'Malzemelerin stoğa dönüp dönmeyeceğini seçin'; end if;
  if coalesce(trim(p_neden), '') = '' then raise exception 'İptal nedenini yazın'; end if;
  if p_iade and not coalesce(p_hazirlanmadi_onay, false) then
    raise exception 'HAZIRLANDI_ONAY: Malzemeyi stoğa geri eklemek için majistralin hiç hazırlanmadığını ayrıca onaylayın.';
  end if;
  perform 1 from public.majistraller where id = p_id and durum = 'aktif' for update;
  if not found then raise exception 'Majistral bulunamadı veya zaten iptal edilmiş'; end if;

  if p_iade then
    perform 1 from public.partiler where id in (select parti_id from public.stok_hareketleri where majistral_id = p_id and tur = 'majistral')
      order by madde_id, id for update;
    for h in select sh.* from public.stok_hareketleri sh where sh.majistral_id = p_id and sh.tur = 'majistral'
             order by sh.madde_id, sh.parti_id loop
      update public.partiler set kalan = kalan - h.miktar where id = h.parti_id;
      insert into public.stok_hareketleri (madde_id, parti_id, tur, miktar, majistral_id, aciklama, kullanici)
      values (h.madde_id, h.parti_id, 'majistral_iptal', -h.miktar, p_id, trim(p_neden), ben.ad);
    end loop;
  end if;

  update public.majistraller
     set durum = 'iptal', iptal_tarihi = now(), iptal_eden = ben.ad, iptal_iade = p_iade, iptal_nedeni = trim(p_neden)
   where id = p_id;
end $$;

-- Hasta adları: yalnızca geçerli personel oturumuyla
create or replace function public.majistral_hastalar(p_ids uuid[], p_oturum uuid)
returns table (id uuid, hasta text)
language plpgsql security definer set search_path = public as $$
begin
  perform public._oturum(p_oturum, false);
  return query select m.id, m.hasta from public.majistraller m where m.id = any(p_ids) and m.hasta is not null;
end $$;

-- ---------- Stok işlemleri ----------
-- Fire / imha: miktar (+ isteğe bağlı parti).
-- İade: parti zorunlu, belge no zorunlu, tutar isteğe bağlı.
-- Sayım: { surum: sayım açıldığındaki son hareket no, partiler: [{ parti_id, sayilan }],
--          fazla: { miktar, parti_no, skt } } — arada hareket olduysa reddedilir.
drop function if exists public.stok_islem(jsonb);
create or replace function public.stok_islem(p jsonb) returns text
language plpgsql security definer set search_path = public as $$
declare
  ben      public.personel := public._oturum(public._uuid(p->>'oturum'), true);
  v_madde  uuid := public._uuid(p->>'madde_id');
  v_tur    text := p->>'tur';
  v_parti  uuid := public._uuid(p->>'parti_id');
  v_acik   text := nullif(trim(p->>'aciklama'), '');
  m        public.maddeler;
  pa       record;
  k        jsonb;
  v_miktar numeric;
  v_say    numeric;
  v_fark   numeric;
  v_son    bigint;
  v_bf     numeric;
  v_yeni   uuid;
  v_skt    date;
  v_arti   numeric := 0;
  v_eksi   numeric := 0;
  v_tutar  numeric;
begin
  if v_tur not in ('fire', 'imha', 'iade', 'sayim') then raise exception 'Geçersiz işlem türü'; end if;
  select * into m from public.maddeler where id = v_madde;
  if not found then raise exception 'Madde bulunamadı'; end if;
  perform 1 from public.partiler where madde_id = v_madde order by id for update;

  if v_tur = 'sayim' then
    if p->>'surum' is null or jsonb_typeof(p->'partiler') is distinct from 'array' then
      raise exception 'Sayım parti bazında girilmeli. Programı güncelleyin.';
    end if;
    select coalesce(max(id), 0) into v_son from public.stok_hareketleri where madde_id = v_madde;
    if v_son <> (p->>'surum')::bigint then
      raise exception 'SAYIM_DEGISTI: Sayım ekranı açıldıktan sonra bu maddede stok hareketi oldu (fatura, majistral vb.). Sayılan değerler artık karşılaştırılamaz; ekranı yeniden açıp sayımı tekrar girin.';
    end if;
    for k in select * from jsonb_array_elements(p->'partiler') loop
      select * into pa from public.partiler where id = public._uuid(k->>'parti_id') and madde_id = v_madde;
      if not found then raise exception 'Sayımdaki parti bu maddeye ait değil'; end if;
      v_say := public._tutar((k->>'sayilan')::numeric, 'Sayılan miktar', 1e9, 3);
      if v_say is null then raise exception 'Sayılan miktar girin'; end if;
      v_fark := v_say - pa.kalan;
      continue when v_fark = 0;
      update public.partiler set kalan = v_say where id = pa.id;
      insert into public.stok_hareketleri (madde_id, parti_id, tur, miktar, aciklama, kullanici)
      values (v_madde, pa.id, 'sayim', v_fark,
              'Sayım: sistemde ' || public._fmt(pa.kalan) || ', sayılan ' || public._fmt(v_say) || ' ' || m.birim || coalesce(' — ' || v_acik, ''),
              ben.ad);
      if v_fark > 0 then v_arti := v_arti + v_fark; else v_eksi := v_eksi - v_fark; end if;
    end loop;
    if p->'fazla' is not null and jsonb_typeof(p->'fazla') = 'object' then
      v_fark := public._miktar((p->'fazla'->>'miktar')::numeric, 'Kayıtsız (fazla) miktar');
      v_skt := nullif(p->'fazla'->>'skt','')::date;
      if v_skt is null and m.skt_gerekli then raise exception 'Fazla çıkan stok için SKT girin (bu madde için zorunlu)'; end if;
      select birim_maliyet into v_bf from public.v_son_alis where madde_id = v_madde;
      insert into public.partiler (madde_id, parti_no, skt, miktar, kalan, birim_maliyet, satir_tutari, giris_tarihi)
      values (v_madde, nullif(trim(p->'fazla'->>'parti_no'),''), v_skt, v_fark, v_fark,
              coalesce(v_bf, 0), round(v_fark * coalesce(v_bf, 0), 2), public._bugun())
      returning id into v_yeni;
      insert into public.stok_hareketleri (madde_id, parti_id, tur, miktar, aciklama, kullanici)
      values (v_madde, v_yeni, 'sayim', v_fark, 'Sayım: kayıtsız fazla stok' || coalesce(' — ' || v_acik, ''), ben.ad);
      v_arti := v_arti + v_fark;
    end if;
    if v_arti = 0 and v_eksi = 0 then return 'Fark yok, stok zaten doğru.'; end if;
    return 'Sayım işlendi: +' || public._fmt(v_arti) || ' / -' || public._fmt(v_eksi) || ' ' || m.birim;
  end if;

  if v_acik is null then raise exception 'Açıklama (neden) yazılmalı'; end if;
  v_miktar := public._miktar((p->>'miktar')::numeric, 'Miktar');

  if v_tur = 'iade' then
    if v_parti is null then raise exception 'İade edilen partiyi (faturayı) seçin'; end if;
    if coalesce(trim(p->>'belge_no'), '') = '' then raise exception 'İade belgesi (iade faturası / irsaliye) numarasını yazın'; end if;
    v_tutar := public._tutar(nullif(p->>'tutar','')::numeric, 'İade tutarı', 1e9, 2);
  end if;

  if v_parti is not null then
    select * into pa from public.partiler where id = v_parti and madde_id = v_madde;
    if not found then raise exception 'Parti bulunamadı'; end if;
    if v_tur = 'iade' and pa.fatura_id is null then raise exception 'Sayımla girilmiş parti tedarikçiye iade edilemez'; end if;
    if pa.kalan < v_miktar then raise exception 'Bu partide yalnızca % % kaldı', public._fmt(pa.kalan), m.birim; end if;
    update public.partiler set kalan = kalan - v_miktar where id = v_parti;
    insert into public.stok_hareketleri (madde_id, parti_id, tur, miktar, aciklama, kullanici, fatura_id, belge_no, tutar)
    values (v_madde, v_parti, v_tur, -v_miktar, v_acik, ben.ad,
            case when v_tur = 'iade' then pa.fatura_id end,
            case when v_tur = 'iade' then trim(p->>'belge_no') end, v_tutar);
  else
    perform public._stoktan_dus(v_madde, v_miktar, v_tur, null, v_acik, false, ben.ad);
  end if;
  return 'Stoktan düşüldü: ' || public._fmt(v_miktar) || ' ' || m.birim;
end $$;

-- Sayım için maddenin son hareket numarası
create or replace function public.madde_son_hareket(p_madde uuid) returns bigint
language sql stable set search_path = public as $$
  select coalesce(max(id), 0) from public.stok_hareketleri where madde_id = p_madde
$$;

-- ---------- Yedek: tüm tablolar, kim aldığı kaydedilir ----------
create or replace function public.yedek_al(p_oturum uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  ben public.personel := public._oturum(p_oturum, true);
  t   text;
  v   jsonb := '{}'::jsonb;
  d   jsonb;
begin
  insert into public.yedek_kayitlari (personel_id, personel_ad) values (ben.id, ben.ad);
  for t in select c.relname from pg_class c
           where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p')
             and c.relname not in ('personel', 'personel_oturum', 'uygulama_surum')
           order by c.relname loop
    execute format('select coalesce(jsonb_agg(to_jsonb(x)), ''[]''::jsonb) from (select * from public.%I order by 1) x', t) into d;
    v := v || jsonb_build_object(t, d);
  end loop;
  v := v || jsonb_build_object('personel', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'ad', ad, 'aktif', aktif,
         'yonetici', yonetici, 'olusturma', olusturma) order by id) from public.personel), '[]'));
  return jsonb_build_object(
    'sema_surumu', (select max(surum) from public.sema_surumu),
    'alan', ben.ad,
    'tarih', now(),
    'tablolar', v);
end $$;

-- ---------- Hasta adı: ortak hesapla doğrudan okunamaz ----------
revoke select on public.majistraller from authenticated;
grant select (id, no, ad, tarih, aciklama, sablon_id, hazirlanan_miktar, hazirlanan_birim, malzeme_maliyeti,
              ek_maliyet, toplam_maliyet, kar_orani, satis_fiyati, durum, iptal_tarihi, iptal_eden, kullanici,
              islem_id, iptal_iade, iptal_nedeni, maliyet_eksik)
  on public.majistraller to authenticated;

-- ---------- İzinler ----------
revoke execute on function public._hareket_parti_bilgisi(), public._fatura_ozet(uuid), public._islem_ozet(jsonb),
  public._tutar(numeric, text, numeric, int), public._fatura_olustur(jsonb, text, uuid), public._fatura_iptal(uuid, text, text),
  public._oturum(uuid, boolean), public._stoktan_dus(uuid, numeric, text, uuid, text, boolean, text)
from public, anon, authenticated;
revoke execute on function public.personel_oturum_yenile(uuid), public.personel_ilk_ekle(text, text),
  public.parti_skt_belirle(uuid, date, text, uuid), public.fatura_kullanildi(uuid),
  public.majistral_iptal(uuid, boolean, text, uuid, boolean), public.majistral_hastalar(uuid[], uuid),
  public.stok_islem(jsonb), public.madde_son_hareket(uuid)
from public, anon;
grant execute on function public.personel_oturum_yenile(uuid), public.personel_ilk_ekle(text, text),
  public.parti_skt_belirle(uuid, date, text, uuid), public.fatura_kullanildi(uuid),
  public.majistral_iptal(uuid, boolean, text, uuid, boolean), public.majistral_hastalar(uuid[], uuid),
  public.stok_islem(jsonb), public.madde_son_hareket(uuid)
to authenticated;

insert into public.sema_surumu (surum) values (7);

-- =====================================================================
-- BARKOD VE MADDE BİRLEŞTİRME (guncelleme_008_barkod.sql ile aynı)
-- =====================================================================
-- =====================================================================
--  Güncelleme 008 — barkod ve madde birleştirme (1.4.0)
--  * Maddelere birden çok barkod bağlanabilir (farklı ambalaj / tedarikçi).
--    Faturada okutulan barkod maddeye bağlanır; sonraki faturada madde barkoddan bulunur.
--  * Yeni madde adı büyük/küçük harf ve boşluk farkı gözetilmeden eşleştirilir.
--  * Aynı malzeme için yanlışlıkla açılmış maddeler birleştirilebilir (yönetici).
--  Yalnızca bir kez, 007'den sonra çalıştırılır.
-- =====================================================================

do $$ begin
  if not exists (select 1 from public.sema_surumu where surum = 7) then
    raise exception 'Önce güncelleme 007 uygulanmalı.';
  end if;
  if exists (select 1 from public.sema_surumu where surum >= 8) then
    raise exception 'Güncelleme 008 zaten uygulanmış.';
  end if;
end $$;

-- Barkod biçimi: rakamlardan oluşan EAN/UPC/GTIN 14 haneye tamamlanır (0 ile), diğerleri olduğu gibi
create or replace function public._barkod_norm(p text) returns text
language sql immutable set search_path = public as $$
  select case
    when b ~ '^[0-9]+$' and length(b) in (8, 12, 13, 14) then lpad(b, 14, '0')
    else b end
  from (select upper(regexp_replace(coalesce(p, ''), '\s', '', 'g')) as b) x
$$;

create or replace function public._ad_norm(p text) returns text
language sql immutable set search_path = public as $$
  select regexp_replace(upper(translate(trim(coalesce(p, '')), 'iı', 'İI')), '\s+', ' ', 'g')
$$;

create table if not exists public.madde_barkodlari (
  barkod         text primary key check (barkod ~ '^[0-9A-Z\-\.]{4,48}$'),
  madde_id       uuid not null references public.maddeler(id) on delete cascade,
  ambalaj_icerik numeric(14,3) check (ambalaj_icerik is null or ambalaj_icerik > 0),
  olusturma      timestamptz not null default now(),
  ekleyen        text
);
create index if not exists madde_barkodlari_madde_idx on public.madde_barkodlari (madde_id);
alter table public.madde_barkodlari enable row level security;
drop policy if exists "okuma" on public.madde_barkodlari;
create policy "okuma" on public.madde_barkodlari for select to authenticated using (true);
revoke all on public.madde_barkodlari from anon, authenticated;
grant select on public.madde_barkodlari to authenticated;

create or replace function public._barkod_bagla(p_barkod text, p_madde uuid, p_icerik numeric, p_kullanici text) returns void
language plpgsql set search_path = public as $$
declare v_kod text := public._barkod_norm(p_barkod); v_mevcut uuid;
begin
  if v_kod !~ '^[0-9A-Z\-\.]{4,48}$' then raise exception 'Geçersiz barkod: %', p_barkod; end if;
  select madde_id into v_mevcut from public.madde_barkodlari where barkod = v_kod for update;
  if found then
    if v_mevcut <> p_madde then
      raise exception 'Bu barkod (%) zaten "%" maddesine kayıtlı. Yanlışsa önce o maddeden barkodu kaldırın.',
        p_barkod, (select ad from public.maddeler where id = v_mevcut);
    end if;
    update public.madde_barkodlari set ambalaj_icerik = coalesce(ambalaj_icerik, p_icerik) where barkod = v_kod;
  else
    insert into public.madde_barkodlari (barkod, madde_id, ambalaj_icerik, ekleyen) values (v_kod, p_madde, p_icerik, p_kullanici);
  end if;
end $$;

create or replace function public.barkod_bagla(p_barkod text, p_madde uuid, p_icerik numeric, p_oturum uuid) returns void
language plpgsql security definer set search_path = public as $$
declare ben public.personel := public._oturum(p_oturum);
begin
  if not exists (select 1 from public.maddeler where id = p_madde) then raise exception 'Madde bulunamadı'; end if;
  perform public._barkod_bagla(p_barkod, p_madde, public._tutar(p_icerik, 'Ambalaj içeriği', 1e9, 3), ben.ad);
end $$;

create or replace function public.barkod_sil(p_barkod text, p_oturum uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform public._oturum(p_oturum, true);
  delete from public.madde_barkodlari where barkod = public._barkod_norm(p_barkod);
  if not found then raise exception 'Barkod bulunamadı'; end if;
end $$;

-- Aynı malzeme için açılmış iki maddeyi birleştirir: kaynaktaki her şey hedefe taşınır, kaynak silinir.
create or replace function public.madde_birlestir(p_kaynak uuid, p_hedef uuid, p_oturum uuid) returns void
language plpgsql security definer set search_path = public as $$
declare ben public.personel := public._oturum(p_oturum, true); k public.maddeler; h public.maddeler;
begin
  if p_kaynak = p_hedef then raise exception 'Aynı madde seçildi'; end if;
  -- İki madde id sırasıyla kilitlenir; partiler de (madde, parti) sırasıyla
  perform 1 from public.maddeler where id in (p_kaynak, p_hedef) order by id for update;
  select * into k from public.maddeler where id = p_kaynak;
  select * into h from public.maddeler where id = p_hedef;
  if k.id is null or h.id is null then raise exception 'Madde bulunamadı'; end if;
  if k.birim <> h.birim then
    raise exception 'Birimler farklı (% / %); farklı birimdeki maddeler birleştirilemez', k.birim, h.birim;
  end if;
  perform 1 from public.partiler where madde_id in (p_kaynak, p_hedef) order by madde_id, id for update;

  update public.partiler          set madde_id = p_hedef where madde_id = p_kaynak;
  update public.stok_hareketleri  set madde_id = p_hedef where madde_id = p_kaynak;
  update public.majistral_kalemleri set madde_id = p_hedef where madde_id = p_kaynak;
  update public.sablon_kalemleri  set madde_id = p_hedef where madde_id = p_kaynak;
  update public.madde_barkodlari  set madde_id = p_hedef where madde_id = p_kaynak;
  update public.maddeler
     set kritik_stok = greatest(kritik_stok, k.kritik_stok),
         notlar = nullif(concat_ws(' / ', notlar, k.notlar), ''),
         skt_gerekli = skt_gerekli or k.skt_gerekli,
         aktif = true,
         acilis_maliyeti = coalesce(acilis_maliyeti, k.acilis_maliyeti),
         acilis_maliyet_notu = case when acilis_maliyeti is null then k.acilis_maliyet_notu else acilis_maliyet_notu end
   where id = p_hedef;
  insert into public.stok_hareketleri (madde_id, tur, miktar, aciklama, kullanici)
  values (p_hedef, 'duzeltme', 0, '"' || k.ad || '" maddesi bu maddeyle birleştirildi', ben.ad);
  delete from public.maddeler where id = p_kaynak;
end $$;

create or replace function public._fatura_olustur(p jsonb, p_kullanici text, p_onceki uuid) returns uuid
language plpgsql set search_path = public as $$
declare
  v_islem  uuid := public._uuid(p->>'islem_id');
  v_id     uuid;
  v_tarih  date := coalesce(nullif(p->>'tarih','')::date, public._bugun());
  k        jsonb;
  m        public.maddeler;
  v_madde  uuid;
  v_parti  uuid;
  v_skt    date;
  v_adet   numeric; v_mf numeric; v_icerik numeric; v_fiyat numeric; v_isk numeric; v_kdv numeric;
  v_miktar numeric; v_net numeric; v_satir numeric; v_toplam numeric := 0;
begin
  if coalesce(trim(p->>'tedarikci'), '') = '' then raise exception 'Tedarikçi boş olamaz'; end if;
  if jsonb_array_length(coalesce(p->'kalemler', '[]'::jsonb)) = 0 then
    raise exception 'Faturada en az bir kalem olmalı';
  end if;
  if v_tarih > public._bugun() + 1 then raise exception 'Fatura tarihi ileri bir tarih olamaz'; end if;

  insert into public.faturalar (fatura_no, tedarikci, tarih, aciklama, kullanici, islem_id, onceki_fatura_id, islem_ozet)
  values (nullif(trim(p->>'fatura_no'),''), trim(p->>'tedarikci'), v_tarih,
          nullif(trim(p->>'aciklama'),''), p_kullanici, v_islem, p_onceki, public._islem_ozet(p))
  returning id into v_id;

  for k in select * from jsonb_array_elements(p->'kalemler') loop
    v_madde := public._uuid(k->>'madde_id');
    if v_madde is null then
      if coalesce(trim(k->>'yeni_ad'), '') = '' then raise exception 'Kalemde madde seçilmemiş'; end if;
      -- Aynı ad (büyük/küçük harf ve fazla boşluk farkı gözetmeden) varsa o madde kullanılır
      select id into v_madde from public.maddeler where public._ad_norm(ad) = public._ad_norm(k->>'yeni_ad') limit 1;
      if v_madde is null then
        insert into public.maddeler (ad, birim, skt_gerekli)
        values (regexp_replace(trim(k->>'yeni_ad'), '\s+', ' ', 'g'), coalesce(k->>'yeni_birim', 'g'), coalesce(k->>'yeni_birim', 'g') <> 'adet')
        returning id into v_madde;
      elsif (select birim from public.maddeler where id = v_madde) <> coalesce(k->>'yeni_birim', 'g') then
        raise exception '"%" maddesi zaten % biriminde kayıtlı', trim(k->>'yeni_ad'), (select birim from public.maddeler where id = v_madde);
      end if;
    end if;
    select * into m from public.maddeler where id = v_madde and aktif;
    if not found then raise exception 'Kalemdeki madde bulunamadı ya da pasif'; end if;

    v_skt    := nullif(k->>'skt','')::date;
    if v_skt is null and m.skt_gerekli then raise exception '%: SKT zorunlu', m.ad; end if;
    v_adet   := public._miktar((k->>'ambalaj_adedi')::numeric, 'Ambalaj adedi');
    v_mf     := coalesce(public._tutar(nullif(k->>'mf_adedi','')::numeric, 'MF adedi', 1e9, 3), 0);
    v_icerik := public._miktar((k->>'ambalaj_icerik')::numeric, 'Ambalaj içeriği');
    v_fiyat  := coalesce(public._tutar(nullif(k->>'ambalaj_fiyat','')::numeric, 'Ambalaj fiyatı', 1e9, 4), 0);
    v_isk    := coalesce(public._tutar(nullif(k->>'iskonto_orani','')::numeric, 'İskonto', 100, 2), 0);
    v_kdv    := coalesce(public._tutar(nullif(k->>'kdv_orani','')::numeric, 'KDV', 100, 2), 0);

    v_miktar := public._miktar((v_adet + v_mf) * v_icerik, 'Toplam miktar');
    -- Okutulan barkod bu maddeye bağlanır (sonraki faturalarda madde barkoddan bulunur)
    if coalesce(trim(k->>'barkod'), '') <> '' then
      perform public._barkod_bagla(k->>'barkod', v_madde, v_icerik, p_kullanici);
    end if;
    v_net    := round(v_adet * v_fiyat * (1 - v_isk / 100), 2);
    v_satir  := v_net + round(v_net * v_kdv / 100, 2);

    insert into public.partiler (madde_id, fatura_id, parti_no, skt, ambalaj_adedi, mf_adedi, ambalaj_icerik,
                                 ambalaj_fiyat, iskonto_orani, kdv_orani, miktar, kalan,
                                 birim_maliyet, satir_tutari, giris_tarihi)
    values (v_madde, v_id, nullif(trim(k->>'parti_no'),''), v_skt,
            v_adet, v_mf, v_icerik, v_fiyat, v_isk, v_kdv, v_miktar, v_miktar,
            round(v_satir / v_miktar, 6), v_satir, v_tarih)
    returning id into v_parti;

    insert into public.stok_hareketleri (madde_id, parti_id, tur, miktar, fatura_id, kullanici)
    values (v_madde, v_parti, 'giris', v_miktar, v_id, p_kullanici);
    v_toplam := v_toplam + v_satir;
  end loop;

  update public.faturalar set toplam_tutar = v_toplam where id = v_id;
  return v_id;
end $$;

-- İşlem içeriğinin özeti: aynı işlem kimliği farklı içerikle gelirse reddedilir
create or replace function public._islem_ozet(p jsonb) returns text
language sql immutable set search_path = public as $$
  select md5(coalesce(p->'kalemler', 'null'::jsonb)::text || '|' || coalesce(trim(p->>'tedarikci'), trim(p->>'ad'), ''))
$$;


revoke execute on function public._barkod_bagla(text, uuid, numeric, text), public._fatura_olustur(jsonb, text, uuid)
  from public, anon, authenticated;
revoke execute on function public.barkod_bagla(text, uuid, numeric, uuid), public.barkod_sil(text, uuid),
  public.madde_birlestir(uuid, uuid, uuid) from public, anon;
grant execute on function public.barkod_bagla(text, uuid, numeric, uuid), public.barkod_sil(text, uuid),
  public.madde_birlestir(uuid, uuid, uuid), public._barkod_norm(text), public._ad_norm(text) to authenticated;

insert into public.sema_surumu (surum) values (8);

-- =====================================================================
-- BARKOD OLUŞTURMA (guncelleme_009_barkod_olustur.sql ile aynı)
-- =====================================================================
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
