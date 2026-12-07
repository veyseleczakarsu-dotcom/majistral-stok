-- ESKİ GÜNCELLEME: güncelleme 005 uygulanmış bir veritabanında çalışmaz (sıkılaştırmayı geri almasın diye).
do $$ begin
  if to_regclass('public.sema_surumu') is not null then
    raise exception 'Bu veritabanında daha yeni güncellemeler uygulanmış. Bu eski güncelleme dosyasını tekrar çalıştırmayın.';
  end if;
end $$;

-- =====================================================================
--  Personel sistemi (veresiye programındaki gibi)
--  Bilgisayar eczane hesabıyla giriş yapar; personel isimleri programdan
--  eklenir ve işlemler seçili personelin adıyla kaydedilir.
--  Tekrar çalıştırmak güvenlidir.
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
