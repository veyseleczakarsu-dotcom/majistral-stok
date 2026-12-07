# Majistral Stok

Eczane için majistral hammadde stok ve maliyet programı (Electron + Supabase).

- **Faturalar:** Alış faturası girilir. Her kalem; parti no ve SKT ile birlikte stoğa **parti** olarak eklenir. Birim maliyet (iskonto ve KDV dahil) otomatik hesaplanır.
- **Majistral Hazırla:** Kullandığınız maddeleri ve miktarlarını girersiniz. Maliyet, her maddenin **son alış fiyatından** anında hesaplanır. Kaydettiğinizde miktarlar SKT'si en yakın partiden başlayarak stoktan düşülür. SKT'si geçmiş partiler majistralde kullanılmaz.
- **Satış fiyatı ve kâr:** Kâr oranı girerseniz satış fiyatı hesaplanır. Satış fiyatını elle yazarsanız kâr oranı ona göre güncellenir.
- **Şablonlar:** Sık yaptığınız formülleri kaydedip tek tıkla yüklersiniz. Farklı miktar hazırlayacaksanız "Miktarları ölçekle" ile oranlar korunur.
- **Stok:** Elinizde ne kadar olduğu, son alış fiyatı, stok değeri, en yakın SKT, kritik seviye uyarısı. Madde detayında partiler ve tüm hareketler (kim, ne zaman) görünür.
- **Stok düzeltme:** Fire, imha, kırılma, sayım eksiği veya sayım fazlası.
- **İptal:** Yanlış girilen majistral iptal edilirse düşülen miktarlar aynı partilere geri eklenir.
- **Sunucu tarafı yetki (1.1.0):** Personel PIN ile seçilince sunucu bir oturum anahtarı verir; tüm kayıtlar bu anahtarla yapılır. İşlemi yapan kişi ve yönetici yetkisi sunucuda doğrulanır, tablolara doğrudan yazma kapalıdır.
- **Fatura iptali ve düzeltme:** Faturalar silinmez; kullanılmamışsa yönetici iptal eder ya da **Düzelt** ile tamamen düzeltir (eski fatura "düzeltildi" olarak iptal edilir, yenisi bağlanır). Ürünleri kullanılmış faturada yalnızca fiyat, iskonto, KDV, parti no, SKT ve başlık düzeltilir. Tüm düzeltmeler eski/yeni değerleriyle kayıtlıdır.
- **Majistral iptali:** "Kayıt hatası" (malzeme stoğa döner) ya da "Hazırlandı ama verilmedi" (dönmez) seçilir.
- **Stok işlemleri:** Fire, imha, tedarikçiye iade ve sayım (sayılan miktar girilir, fark otomatik işlenir) ayrı kaydedilir. Faturada mal fazlası (MF) alanı vardır.
- **Yetki ve PIN:** İlk eklenen personel yöneticidir. Fatura silme, majistral iptali, stok düzeltme, madde silme/pasife alma, ayarlar ve personel yönetimi yalnızca yöneticiye açıktır. Her personel isteğe bağlı 4-6 haneli PIN belirleyebilir (şifreli saklanır, 5 hatalı denemede 5 dk kilit).
- **Yedek ve Excel:** Ayarlar → Yedek al ile tüm veriler tek dosyaya kaydedilir; Stok ekranındaki "Excel'e aktar" listeyi CSV olarak verir.
- **Personel:** Bilgisayar eczane hesabıyla bir kez giriş yapar. Personel isimleri programın Ayarlar ekranından eklenir; program açılışta ve 15 dakika işlem yapılmadığında kimin çalıştığını sorar. Her kayıt seçilen kişinin adıyla tutulur.

---

## Kurulum (bir kez)

### 1) Supabase projesi
1. https://supabase.com → **New project** (veresiye programından ayrı, yeni bir proje önerilir).
2. Sol menü **SQL Editor → New query** → `supabase/schema.sql` dosyasının tamamını yapıştırın → **Run** (yalnızca boş projede). Kurulu bir veritabanında yalnızca henüz uygulanmamış en yeni `guncelleme_*.sql` dosyasını çalıştırın; eski güncellemeler tekrar çalıştırılırsa kendini durdurur.
3. **Authentication → Sign In / Providers**: Email açık kalsın, **"Allow new users to sign up" kapatın.** Böylece yalnızca sizin eklediğiniz kişiler girebilir.
4. **Authentication → Users → Add user → Create new user**: eczane için tek bir hesap oluşturun (**Auto Confirm User** işaretli olsun). Çalışanlar ayrı hesap açmaz; programın Ayarlar ekranından personel olarak eklenir.

### 2) Bağlantı bilgileri
**Project Settings → API** (veya **Data API**) sayfasından:
- Project URL
- `anon` `public` anahtarı

Bu bilgileri `src/config.js` dosyasına yazın.

### 3) Çalıştırma
Bilgisayarda Node.js kurulu olmalı. Proje klasöründe:
```
npm install
npm start
```

### 4) Kurulum dosyası (.exe) üretme
```
npm run dist
```
`dist` klasöründe `Majistral Stok Setup x.x.x.exe` oluşur. Bunu eczanedeki diğer bilgisayarlara kurabilirsiniz.

### 5) Otomatik güncelleme
Kod GitHub'da: https://github.com/veyseleczakarsu-dotcom/majistral-stok
1. Kurulum dosyasını **Releases** sayfasından indirip kurun (`Majistral Stok Setup x.x.x.exe`).
2. Yeni sürüm için `package.json` içindeki `version` artırılıp main dalına gönderilir.
   GitHub, Windows kurulum dosyasını kendisi üretip Releases'e koyar.
3. Yayın biter bitmez GitHub, Supabase'teki `uygulama_surum` tablosunu günceller. Kurulu programlar bu tabloyu 5 saniyede bir okur, yeni sürümü arka planda indirir ve yarım kalmış iş yoksa hemen yükleyip aynı personel ve sayfayla yeniden açılır. Kimseye soru sorulmaz, dosya indirmek gerekmez.

---

## Kullanım ipuçları

- **Birimler:** Her maddenin bir stok birimi vardır (g, mg, ml, adet). Majistralde miktarı bu birimle girersiniz.
- **Faturada ambalaj:** 500 g'lık 2 kavanoz → *Ambalaj adedi* 2, *Ambalaj içeriği* 500. Program 1000 g stoğa ekler ve 1 g maliyetini hesaplar.
- **Ondalık:** Virgül veya nokta kullanabilirsiniz (2,5 veya 2.5).
- **Kap, etiket:** Stokta tutmak istiyorsanız "adet" birimli madde olarak ekleyin ve majistrale satır olarak girin. Tutmuyorsanız "Ek maliyet" alanına yazın.
- **Fatura silme:** İçindeki ürünlerden hiç kullanılmadıysa silinebilir. Kullanıldıysa önce ilgili majistralleri iptal edin veya stok düzeltmesi yapın.
- **Madde silme:** Hareketi olan madde silinemez, "Pasife al" kullanılır. Pasif maddeler listelerde ve seçimlerde çıkmaz.

## Klasör yapısı
```
main.js / preload.js     Electron ana süreç, otomatik güncelleme
src/index.html           Arayüz
src/styles.css
src/config.js            Supabase bağlantı bilgileri
src/js/util.js           Biçimlendirme, pencereler
src/js/api.js            Veritabanı işlemleri
src/js/kalem-editor.js   Madde + miktar tablosu
src/js/pages/*.js        Ekranlar
supabase/schema.sql      Veritabanı şeması
```
