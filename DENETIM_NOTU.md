# Majistral Stok — Denetim Notu (kod incelemesi için)

Bu dosya, programı inceleyecek kişi/yapay zekâ için hazırlanmıştır. Lütfen kodu bu notla birlikte inceleyin ve bulgularınızı **önem derecesine göre** (kritik / yüksek / orta / düşük) sıralayıp her biri için dosya ve satır, somut senaryo ve önerilen düzeltmeyi yazın.

## Program nedir?
Bir eczanenin **majistral (eczanede hazırlanan ilaç) hammadde stok ve maliyet** programı.
- Alış faturası girilir; her kalem parti no + SKT ile stoğa **parti** olarak eklenir. Birim maliyet = iskontolu + KDV dahil satır tutarı / toplam miktar.
- Majistral hazırlanırken kullanılan maddeler girilir; maliyet her maddenin **son alış fiyatından** hesaplanır; stok **SKT'si en yakın partiden** başlayarak (FEFO) düşülür. SKT'si geçmiş partiler majistralde kullanılmaz.
- Majistral iptal edilirse düşülen miktarlar aynı partilere geri eklenir.
- Şablonlar, stok düzeltme (fire/imha/iade/sayım), kritik stok ve SKT uyarıları, yedek (JSON) ve CSV dışa aktarma vardır.
- **Fatura düzeltme (1.2.0):** Yanlış girilen fatura iki yolla düzeltilir (yalnız yönetici, gerekçe zorunlu):
  - *Tam düzeltme* — faturadaki partilerden hiç kullanılmadıysa: eski fatura iptal edilir (stok geri alınır), düzeltilmiş hali yeni fatura olarak kaydedilir (`onceki_fatura_id` ile bağlı). Tek işlemde, `fatura_duzelt()`.
  - *Fiyat / SKT düzeltme* — partilerden kullanılmışsa: madde ve miktar değişmez; yalnızca fiyat, iskonto, KDV, parti no, SKT ve fatura başlığı düzeltilir, birim maliyetler yeniden hesaplanır (`fatura_bilgi_duzelt()`). Geçmiş majistral maliyetleri değişmez.
  - Her düzeltme `fatura_duzeltmeleri` tablosuna eski/yeni değerlerle yazılır ve fatura detayında gösterilir.

## Mimari
- **Masaüstü:** Electron 33 (`main.js`, `preload.js`), arayüz düz HTML/CSS/JS (`src/`), çerçeve yok.
  - `contextIsolation: true`, `nodeIntegration: false`, `sandbox: true`, CSP `index.html` içinde.
  - Paketli sürümde menü kapalı (geliştirici araçları erişilemez).
- **Veritabanı:** Supabase (PostgreSQL 17). Şema: `supabase/schema.sql` (yeni kurulum), sonraki değişiklikler `supabase/guncelleme_00X_*.sql`.
- **Kimlik:** Her bilgisayar **tek bir eczane hesabıyla** (Supabase Auth, e-posta+şifre) bir kez giriş yapar; oturum kalıcıdır. Dışarıdan kayıt (sign up) kapalıdır.
- **Personel:** Programda personel listesi tutulur (`personel` tablosu). Açılışta ve 15 dk işlemsizlikte "Kim çalışıyor?" ekranı gelir. İsteğe bağlı 4-6 haneli PIN (bcrypt ile `pin_hash`; 5 hatalı denemede 5 dk kilit). Kayıtlarda `kullanici` alanına personel adı yazılır.
- **Personel oturumu (1.1.0):** `personel_giris(id, pin)` PIN doğruysa sunucuda bir oturum anahtarı üretir (`personel_oturum`, 2 saat işlemsizlik / 16 saat üst sınır). Tüm yazma RPC'leri bu anahtarı alır; işlemi yapan kişinin adı ve yönetici yetkisi sunucuda `_oturum()` ile belirlenir.
- **Yönetici yetkisi (sunucuda):** fatura iptali, majistral iptali, stok işlemleri (fire/imha/iade/sayım), madde silme/pasife alma, ayarlar, personel yönetimi, yedek.
- **Güncelleme:** GitHub Actions (`.github/workflows/release.yml`) `package.json` sürümü değişince Windows NSIS kurulumunu üretip GitHub Releases'e yükler (electron-updater). Ardından Supabase `surum_bildir()` çağrılır; programlar `uygulama_surum` tablosunu 5 sn'de bir okur, yeni sürümü indirir ve yarım iş yoksa sessizce yükleyip aynı personel/sayfayla yeniden açılır.

## Güvenlik modeli (veritabanı)
- Tüm tablolarda RLS açık; politika: yalnızca `authenticated` rolü. `anon` hiçbir tabloya erişemez.
- **Hiçbir tabloya doğrudan yazma yoktur**; tüm değişiklikler oturum anahtarı isteyen `SECURITY DEFINER` fonksiyonlarla olur (bkz. `guncelleme_005_sunucu_yetki.sql`). İç yardımcılar (`_oturum`, `_stoktan_dus`, `_miktar` vb.) dışarıdan çağrılamaz. `pin_hash` ve deneme sayaçları okunamaz.
- Tekrar gönderilen fatura/majistral `islem_id` ile ikinci kez işlenmez. Miktarlar en fazla 3 ondalık; tarih kontrolleri Türkiye saatiyle. Fatura silinmez, iptal edilir; hareket geçmişi zincirleme silinemez.
- Güncelleme dosyaları `sema_surumu` tablosuyla sıralanır; eski dosyalar yeni veritabanında kendini durdurur.
- `surum_bildir(text)` anon tarafından çağrılabilir (gizli anahtar gerekmesin diye); yalnızca mevcut sürümden yeni **ve** GitHub'da gerçekten yayınlanmış sürümü kabul eder (`http` eklentisiyle kontrol), 10 sn hız sınırı vardır.
- Mükerrer fatura engeli: `(lower(trim(tedarikci)), lower(trim(fatura_no)))` benzersiz.
- Hareketi olan maddenin birimi tetikleyiciyle kilitlidir.
- `src/config.js` içindeki Supabase anahtarı **publishable/anon** türdendir (gizli değildir; repo herkese açıktır).

## Bilinen sınırlar (bilerek kabul edilenler — yine de görüşünüzü yazın)
1. Personel kimliği PIN'e dayanır; PIN'i olmayan personel adına herkes oturum açabilir. Yönetici PIN'i yoksa yönetici yetkisi de korumasızdır (program uyarır).
2. Eczane hesabının şifresini bilen biri tüm tabloları okuyabilir (hasta adları dahil); yazma yalnızca personel oturumu gerektiren RPC'lerle mümkündür.
3. PIN 4-6 hanelidir; kaba kuvvet 5 denemede 5 dk kilitle yavaşlatılır.
4. Kod imzalama sertifikası yoktur (Windows "bilinmeyen yayıncı" uyarısı); otomatik güncelleme yayıncı imzası doğrulamaz, yalnızca GitHub hesabı ve `latest.yml` SHA-512 özetine güvenir.
6. Electron 33 kullanılıyor; desteklenen sürüme yükseltme ayrıca Windows'ta denenerek yapılacak.
5. Supabase ücretsiz plan: otomatik yedek yok → programdaki "Yedek al" kullanılır.

## Önceki denetim
Bu programın önceki sürümü bir kez denetlendi (K1–K4, Y1–Y10, O1–O9, D1–D3 bulguları). Hepsi 1.1.0'da giderildi; yalnızca şunlar bilerek bırakıldı: hasta adlarının tutulması (yedek yalnız yöneticide, uyarılı) ve kod imzalama (ücretli sertifika). Bu turda **özellikle yeni eklenen fatura düzeltme** ile **önceki düzeltmelerin doğru yapılıp yapılmadığı** kontrol edilsin; önceki bulguları tekrar etmeyin, ancak hâlâ geçerliyse "düzeltilmemiş" diye belirtin.

Sürüm geçmişi: 1.1.0 sunucu tarafı yetki ve oturum · 1.2.0 fatura düzeltme · 1.2.1 yayın adımında kurulum dosyası adı düzeltmesi · **1.3.0 ikinci denetim düzeltmeleri** (`guncelleme_007_denetim2.sql`).

## İkinci denetim (1.2.1) bulguları ve 1.3.0'da yapılanlar
- **K1 sayı okuma:** binlik ayırıcı artık hiç kabul edilmiyor; `1.250` gibi iki anlamlı yazımlar reddediliyor (`0.125` gibi tam kısmı 0 olanlar ondalık). Onay pencereleri her kalemin okunan miktarını, birimini ve tutarını tablo halinde gösteriyor.
- **Y1** faturada `revizyon`; düzeltmeler formun açıldığı revizyonu gönderir, satır kilitlendikten sonra karşılaştırılır (`DEGISTI`). Fiyat/SKT modunda yalnızca değişen satırlar gönderilir.
- **Y2** "kullanılmış mı" kararı tek fonksiyonda (`fatura_kullanildi`), ekran da bunu kullanır; sunucu `KULLANILMIS` derse form değerleri korunarak fiyat/SKT moduna geçilir.
- **Y3** stok kartında `skt_gerekli`; fatura, bilgi düzeltme ve sayımda sunucu kontrolü; SKT'si zorunlu olup eksik partiler tüketilmez ve "SKT girilmemiş" olarak gösterilir; yönetici `parti_skt_belirle` ile tamamlar.
- **Y4** ilk yönetici PIN'le birlikte oluşturulur; PIN'siz kişi yönetici yapılamaz; yöneticinin PIN'i kaldırılamaz; yönetici işlemleri PIN'li ve son 20 dakikada kullanılmış oturum ister (program kullanılırken oturum canlı tutulur).
- **Y5** yedek `public` şemasındaki tüm tabloları kendiliğinden içerir (düzeltme geçmişi dahil, PIN özetleri hariç); program zorunlu tablo listesini doğrular; kim aldığı `yedek_kayitlari`'na yazılır.
- **Y6** sayım parti parti girilir ve sayım ekranı açıldığındaki son hareket numarasıyla gönderilir; arada hareket olduysa reddedilir (`SAYIM_DEGISTI`).
- **Y7** `majistraller.hasta` sütunu ortak hesaba kapalı; yalnızca geçerli personel oturumuyla `majistral_hastalar` üzerinden okunur. Yedek AES-256-GCM (PBKDF2-SHA256, 310.000 tur) ile şifrelenir; program içinden açılabilir.
- **Y8** yayın: `latest.yml` YAML olarak okunur, sürüm/dosya/boyut/SHA-512 doğrulanır; yayın işi `yayin` ortamında. Kod imzalama ve Electron ana sürüm yükseltmesi hâlâ açık (bkz. bilinen sınırlar).
- **Orta:** şablon ölçeği değişince ölçeklemeden (ya da gerekçeli "elle değiştirdim" onayı olmadan) kayıt yok, birimler kanonik karşılaştırılır · stoğa geri ekleyen majistral iptali ayrı "hiç hazırlanmadı" onayı ister (sunucuda zorunlu) · hareketler kullanım anındaki parti no/SKT'yi saklar, majistral detayında kullanılan lotlar görünür · düzeltme geçmişi tam önce/sonra özeti, revizyon ve personel kimliği tutar · tüm stok işlemlerinde kilit sırası (madde, parti), kilitlenmede istemci aynı işlem kimliğiyle yeniden dener · kuruş hesabı istemcide kesin ondalıkla (BigInt), fiyat 4 / oran 2 / MF 3 ondalık sunucuda zorunlu · işlem kimliği içerik özetiyle eşleştirilir, sonuç gelene kadar bilgisayarda saklanır ve program yeniden açılınca sunucuya sorulur · maliyeti eksik kayıtlar kâr toplamına katılmaz; yönetici belgeli açılış maliyeti girebilir · iade parti (fatura) + belge no + tutarla kaydedilir ve faturada görünür · fiyat/SKT düzeltmesi yalnızca değişen satırları doğrular.
- **Düşük:** ayar sınırları anahtar başına sunucuda (kâr -100…100000, KDV 0…100, SKT günü 0…3650 tam sayı).

## Özellikle bakılmasını istediğimiz noktalar
- `supabase/*.sql`: yetki/RLS boşlukları, SECURITY DEFINER fonksiyonlarında yetki aşımı veya SQL enjeksiyonu, eşzamanlılık (iki bilgisayar aynı anda aynı partiden düşerse; fatura düzeltilirken aynı anda majistral yapılırsa), stok/maliyet hesabında yanlışlık, `majistral_iptal`, `fatura_iptal`, **`fatura_duzelt` ve `fatura_bilgi_duzelt`** tutarlılığı (`guncelleme_006_fatura_duzeltme.sql`).
- `src/js/*.js`: XSS (innerHTML kullanımları `esc()` ile mi?), sayı okuma (`parseNum`, Türkçe virgül), yuvarlama farkları, hata yönetimi.
- `main.js` / `preload.js`: Electron güvenlik ayarları, otomatik güncelleme akışı, `install-update` IPC'nin kötüye kullanılabilirliği.
- `.github/workflows/release.yml`: tedarik zinciri / yetki riskleri.
- Eczane iş akışı açısından eksik gördüğünüz özellikler (ör. mal fazlası, iade, sayım, raporlar).

## Dosya haritası
```
main.js, preload.js                 Electron ana süreç, IPC, otomatik güncelleme
src/index.html, src/styles.css      Arayüz iskeleti
src/config.js                       Supabase adresi + publishable anahtar
src/js/util.js                      Biçimlendirme, parseNum, modal, PIN penceresi, dosya indirme
src/js/api.js                       Tüm Supabase çağrıları, hata mesajları, Store
src/js/app.js                       Giriş, menü, personel seçimi/PIN, yetki, güncelleme
src/js/kalem-editor.js              Madde+miktar tablosu (maliyet, stok kontrolü)
src/js/pages/*.js                   Ekranlar: pano, stok, faturalar, majistral, gecmis, sablonlar, ayarlar
supabase/schema.sql                 Tam şema (yeni kurulum)
supabase/guncelleme_00X_*.sql       Sırayla uygulanan güncellemeler
.github/workflows/release.yml       Windows kurulum dosyası üretimi ve yayın
```
