-- ESKİ GÜNCELLEME: güncelleme 005 uygulanmış bir veritabanında çalışmaz (sıkılaştırmayı geri almasın diye).
do $$ begin
  if to_regclass('public.sema_surumu') is not null then
    raise exception 'Bu veritabanında daha yeni güncellemeler uygulanmış. Bu eski güncelleme dosyasını tekrar çalıştırmayın.';
  end if;
end $$;

-- =====================================================================
--  Güvenlik ve tutarlılık sıkılaştırması
--  1) Stok tablolarına doğrudan yazma kapatıldı; stok yalnızca kontrollü
--     fonksiyonlarla değişir (fatura, majistral, iptal, düzeltme).
--  2) Aynı tedarikçiden aynı numaralı fatura iki kez girilemez.
--  3) Hareketi olan maddenin birimi değiştirilemez.
--  4) Kritik stok uyarısı SKT'si geçmemiş stoka göre hesaplanır.
--  5) surum_bildir() 10 saniyede bir denemeyle sınırlandı.
--  6) Personel: yönetici yetkisi ve isteğe bağlı PIN (şifreli saklanır,
--     5 hatalı denemede 5 dakika kilit).
--  Tekrar çalıştırmak güvenlidir.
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
