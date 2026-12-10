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
