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
