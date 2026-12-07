-- ESKİ GÜNCELLEME: güncelleme 005 uygulanmış bir veritabanında çalışmaz (sıkılaştırmayı geri almasın diye).
do $$ begin
  if to_regclass('public.sema_surumu') is not null then
    raise exception 'Bu veritabanında daha yeni güncellemeler uygulanmış. Bu eski güncelleme dosyasını tekrar çalıştırmayın.';
  end if;
end $$;

-- =====================================================================
--  Hızlı güncelleme bildirimi
--  GitHub yeni sürümü yayınlayınca surum_bildir() çağrılır; programlar
--  bu tabloyu 5 saniyede bir okuyup yeni sürümü hemen indirir.
--  surum_bildir yalnızca GitHub'da gerçekten yayınlanmış ve mevcut
--  sürümden yeni olan bir sürümü kabul eder (gizli anahtar gerekmez).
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
