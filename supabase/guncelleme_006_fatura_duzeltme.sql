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
