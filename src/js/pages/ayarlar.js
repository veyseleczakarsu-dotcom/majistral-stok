'use strict';
window.Pages = window.Pages || {};

Pages.ayarlar = {
  title: 'Ayarlar',
  async render(el) {
    Store.ayarlar = { ...Store.ayarlar, ...(await API.ayarlar()) };
    await Personel.yukle();
    const a = Store.ayarlar;
    const yon = Yetki.yonetici();
    const ben = Store.personeller.find(p => p.id === Store.personelId);
    const pinsizYonetici = Store.personeller.filter(p => p.yonetici && !p.pin_var);

    el.innerHTML = `
      ${yon && pinsizYonetici.length ? `<div class="uyari" style="max-width:640px">⚠️ PIN'i olmayan yönetici var (${pinsizYonetici.map(p => esc(p.ad)).join(', ')}).
        PIN'siz yönetici, yönetici işlemlerini yapamaz; PIN belirlenene kadar yalnızca personel yetkisiyle çalışır.</div>` : ''}

      <div class="card" style="max-width:640px">
        <h3>Kendi PIN'im</h3>
        <p class="hint">Giriş: <b>${esc(Store.personel)}</b>${ben?.yonetici ? ' (yönetici)' : ''} · PIN: <b>${ben?.pin_var ? 'var' : 'yok'}</b>.
          PIN belirlerseniz programa girerken ve 15 dakikalık kilitten sonra sorulur.</p>
        <div class="actions">
          <button class="btn" id="a-pinim">${ben?.pin_var ? 'PIN\'imi değiştir' : 'PIN belirle'}</button>
          ${ben?.pin_var && !ben?.yonetici ? '<button class="btn danger" id="a-pinim-kaldir">PIN\'imi kaldır</button>' : ''}
        </div>
      </div>

      <div class="card" style="max-width:640px">
        <h3>Varsayılanlar</h3>
        <div class="form-grid">
          <label>Varsayılan kâr oranı (maliyet üzerine %)<input class="in num" id="a-kar" inputmode="decimal" value="${esc(a.kar_orani)}" ${yon ? '' : 'disabled'}></label>
          <label>Faturada varsayılan KDV (%)<input class="in num" id="a-kdv" inputmode="decimal" value="${esc(a.kdv_orani)}" ${yon ? '' : 'disabled'}></label>
          <label>SKT uyarısı (kaç gün kala)<input class="in num" id="a-skt" inputmode="numeric" value="${esc(a.skt_uyari_gun)}" ${yon ? '' : 'disabled'}></label>
        </div>
        ${yon ? '<button class="btn primary" id="a-kaydet">Kaydet</button>' : '<p class="hint">Varsayılanları yalnızca yönetici değiştirebilir.</p>'}
      </div>

      <div class="card" style="max-width:640px">
        <h3>Personel</h3>
        ${yon ? `<div class="filters" style="margin-bottom:6px">
          <label style="flex:1">Yeni personel adı<input class="in" id="a-pad" placeholder="Örn. Ayşe"></label>
          <button class="btn primary" id="a-pekle">Ekle</button>
        </div>` : '<p class="hint">Personeli yalnızca yönetici ekleyip düzenleyebilir.</p>'}
        <div id="a-plist"></div>
        <p class="hint" style="margin-top:10px">Program açılışta ve 15 dakika işlem yapılmadığında kimin çalıştığını sorar; kayıtlar seçilen kişinin adıyla tutulur.
          <b>Yönetici</b> (PIN zorunlu): fatura düzeltme/iptali, majistral iptali, stok düzeltme, madde silme/pasife alma, ayarlar ve personel yönetimi yapabilir.</p>
      </div>

      <div class="card" style="max-width:640px">
        <h3>Yedek</h3>
        <p class="hint">Tüm verileri (maddeler, faturalar, partiler, majistraller, şablonlar, hareketler, düzeltme geçmişi) sunucuda tek anda alınmış tutarlı bir dosya olarak kaydeder.
          Dosyada hasta adları bulunduğu için yedek <b>belirlediğiniz bir şifreyle şifrelenir</b> (AES-256). Şifreyi unutursanız yedek açılamaz; güvenli bir yere not edin.
          Yedeği kimin aldığı kaydedilir. Ayda bir yedek önerilir.</p>
        <div class="actions">
          <button class="btn" id="a-yedek" ${Yetki.attr()}>Yedek al</button>
          <button class="btn ghost" id="a-yedek-ac" ${Yetki.attr()}>Şifreli yedeği aç…</button>
          <input type="file" id="a-yedek-dosya" accept=".majyedek,.json" class="hidden">
        </div>
      </div>

      <div class="card" style="max-width:640px">
        <h3>Eczane hesabı</h3>
        <p>Bu bilgisayar <b>${esc(Store.user?.email || '')}</b> hesabıyla bağlı.</p>
        <p class="hint">Yeni bir bilgisayara kurulumda bu hesabın e-posta ve şifresiyle bir kez giriş yapılır. Sonra yalnızca personel seçilir.</p>
      </div>`;

    // --- Kendi PIN'im ---
    $('#a-pinim', el).onclick = async () => {
      const yeni = await pinSor({ title: 'Yeni PIN', mesaj: '4-6 haneli yeni PIN girin' });
      if (yeni === null) return;
      const tekrar = await pinSor({ title: 'Yeni PIN', mesaj: 'Yeni PIN\'i tekrar girin' });
      if (tekrar === null) return;
      if (yeni !== tekrar) return toast('PIN\'ler aynı değil', 'err');
      try {
        await API.pinBelirle(Store.personelId, yeni);
        toast('PIN kaydedildi');
        App.go('ayarlar');
      } catch (e) { toast(e.message, 'err'); }
    };
    const kaldir = $('#a-pinim-kaldir', el);
    if (kaldir) kaldir.onclick = async () => {
      if (!await confirmDialog('PIN\'iniz kaldırılsın mı? Adınıza herkes giriş yapabilir.', { okLabel: 'Kaldır', danger: true })) return;
      try { await API.pinBelirle(Store.personelId, ''); toast('PIN kaldırıldı'); App.go('ayarlar'); }
      catch (e) { toast(e.message, 'err'); }
    };

    // --- Varsayılanlar ---
    const kaydet = $('#a-kaydet', el);
    if (kaydet) kaydet.onclick = async e => {
      let kar, kdv, skt;
      try {
        kar = sayiAlan($('#a-kar', el).value, 'Kâr oranı', { min: -100, max: 100000, ondalik: 2 });
        kdv = sayiAlan($('#a-kdv', el).value, 'KDV', { min: 0, max: 100, ondalik: 2 });
        skt = sayiAlan($('#a-skt', el).value, 'SKT uyarı günü', { min: 0, max: 3650, ondalik: 0 });
      } catch (err) { return toast(err.message, 'err'); }
      e.currentTarget.disabled = true;
      try {
        await API.ayarKaydet({ kar_orani: kar, kdv_orani: kdv, skt_uyari_gun: skt });
        Store.ayarlar = { ...Store.ayarlar, kar_orani: String(kar), kdv_orani: String(kdv), skt_uyari_gun: String(skt) };
        toast('Ayarlar kaydedildi');
      } catch (err) { toast(err.message, 'err'); } finally { kaydet.disabled = false; }
    };

    // --- Personel listesi ---
    const plistCiz = () => {
      const list = Store.personeller;
      const yoneticiSayisi = list.filter(p => p.yonetici).length;
      $('#a-plist', el).innerHTML = list.map(p => `
        <div class="personel-satir" data-id="${p.id}">
          <span><b>${esc(p.ad)}</b>
            ${p.yonetici ? '<span class="tag ok">Yönetici</span>' : ''}
            ${p.pin_var ? '<span class="tag">PIN var</span>' : '<span class="tag warn">PIN yok</span>'}
            ${p.id === Store.personelId ? '<span class="tag ok">şu an aktif</span>' : ''}</span>
          ${yon ? `<span class="actions">
            <button class="btn sm" data-a="yonetici" ${p.yonetici && yoneticiSayisi <= 1 ? 'disabled title="En az bir yönetici kalmalı"'
              : !p.yonetici && !p.pin_var ? 'disabled title="Yönetici yapmadan önce PIN belirleyin"' : ''}>${p.yonetici ? 'Yöneticiliği kaldır' : 'Yönetici yap'}</button>
            <button class="btn sm" data-a="pin">${p.pin_var ? 'PIN değiştir' : 'PIN belirle'}</button>
            ${p.pin_var && !p.yonetici ? '<button class="btn sm" data-a="pinkaldir">PIN kaldır</button>' : ''}
            <button class="btn sm danger" data-a="sil" ${p.id === Store.personelId || (p.yonetici && yoneticiSayisi <= 1) ? 'disabled title="Kendinizi ya da son yöneticiyi silemezsiniz"' : ''}>Sil</button>
          </span>` : ''}
        </div>`).join('') || '<p class="muted">Henüz personel yok.</p>';
    };
    plistCiz();

    if (yon) {
      const pekle = async () => {
        const ad = $('#a-pad', el).value.trim();
        if (!ad) return toast('Personel adını yazın', 'err');
        try { await API.personelEkle(ad); $('#a-pad', el).value = ''; toast(`${ad} eklendi`); await Personel.yukle(); plistCiz(); }
        catch (err) { toast(err.message, 'err'); }
      };
      $('#a-pekle', el).onclick = pekle;
      $('#a-pad', el).onkeydown = e => { if (e.key === 'Enter') pekle(); };
    }

    $('#a-plist', el).onclick = async e => {
      const islem = e.target.closest('[data-a]')?.dataset.a;
      const id = e.target.closest('[data-id]')?.dataset.id;
      if (!islem || !id || !Yetki.kontrol()) return;
      const p = Store.personeller.find(x => x.id === id);
      try {
        if (islem === 'yonetici') {
          await API.personelGuncelle(id, { yonetici: !p.yonetici });
          toast(p.yonetici ? `${p.ad} artık yönetici değil` : `${p.ad} yönetici yapıldı`);
        }
        if (islem === 'pin') {
          const yeni = await pinSor({ title: `${p.ad} için PIN`, mesaj: '4-6 haneli yeni PIN girin' });
          if (yeni === null) return;
          await API.pinBelirle(id, yeni);
          toast(`${p.ad} için PIN kaydedildi`);
        }
        if (islem === 'pinkaldir') {
          if (!await confirmDialog(`<b>${esc(p.ad)}</b> için PIN kaldırılsın mı?`, { okLabel: 'Kaldır', danger: true })) return;
          await API.pinBelirle(id, '');
          toast('PIN kaldırıldı');
        }
        if (islem === 'sil') {
          if (!await confirmDialog(`<b>${esc(p.ad)}</b> personel listesinden silinsin mi? Geçmiş kayıtlardaki adı korunur.`, { okLabel: 'Sil', danger: true })) return;
          await API.personelGuncelle(id, { aktif: false });
          toast('Personel silindi');
        }
        if (id === Store.personelId && islem === 'yonetici') {
          // Kendi yöneticiliğini kaldırdıysa yetkiler hemen düşsün
          await Personel.yukle();
          Personel.sec(Store.personeller.find(x => x.id === id), Store.oturum);
          return;
        }
        App.go('ayarlar');
      } catch (err) { toast(err.message, 'err'); }
    };

    // --- Yedek: şifreli ---
    $('#a-yedek', el).onclick = async e => {
      if (!Yetki.kontrol()) return;
      const btn = e.currentTarget;
      const sifre = await yedekSifreSor(true);
      if (!sifre) return;
      btn.disabled = true;
      btn.textContent = 'Yedek hazırlanıyor…';
      try {
        const veri = await API.yedekAl();
        const eksik = YEDEK_TABLOLARI.filter(t => !Array.isArray(veri.tablolar?.[t]));
        if (eksik.length) throw new Error('Yedek eksik geldi (' + eksik.join(', ') + '). Yedek kaydedilmedi; tekrar deneyin.');
        const yedek = { program: 'Majistral Stok', program_surum: Guncelleme.surum, ...veri };
        const sifreli = await yedekSifrele(JSON.stringify(yedek), sifre);
        dosyaIndir(`majistral-yedek-${todayStr()}.majyedek`, JSON.stringify(sifreli), 'application/octet-stream');
        const toplam = Object.values(veri.tablolar || {}).reduce((s, x) => s + x.length, 0);
        toast(`Şifreli yedek hazır (${toplam} kayıt). Kaydedileceği yeri seçin; şifreyi güvenli bir yere not edin.`);
      } catch (err) { toast(err.message, 'err'); }
      finally { btn.disabled = false; btn.textContent = 'Yedek al'; }
    };
    $('#a-yedek-ac', el).onclick = () => { if (Yetki.kontrol()) $('#a-yedek-dosya', el).click(); };
    $('#a-yedek-dosya', el).onchange = async e => {
      const dosya = e.target.files[0];
      e.target.value = '';
      if (!dosya) return;
      try {
        const kap = JSON.parse(await dosya.text());
        if (kap.bicim !== 'majistral-yedek-sifreli') throw new Error('Bu dosya şifreli bir Majistral Stok yedeği değil');
        const sifre = await yedekSifreSor(false);
        if (!sifre) return;
        const acik = await yedekCoz(kap, sifre);
        const v = JSON.parse(acik);
        const ozet = Object.entries(v.tablolar || {}).map(([t, x]) => `${t}: ${x.length}`).join(', ');
        if (!await confirmDialog(`Yedek açıldı: ${fmtDateTime(v.tarih)} · alan: ${esc(v.alan || '')} · şema ${v.sema_surumu}.<br><small>${esc(ozet)}</small><br><br>
            Açık (şifresiz) JSON olarak kaydedilsin mi? Dosyada hasta adları bulunur; işiniz bitince silin.`, { okLabel: 'Şifresiz kaydet' })) return;
        dosyaIndir(dosya.name.replace(/\.majyedek$/i, '') + '-acik.json', acik, 'application/json');
      } catch (err) { toast(err.name === 'OperationError' ? 'Şifre yanlış ya da dosya bozuk' : err.message, 'err'); }
    };
  }
};

// Yedekte bulunması gereken tablolar (şema 7)
const YEDEK_TABLOLARI = ['maddeler', 'faturalar', 'partiler', 'stok_hareketleri', 'majistraller', 'majistral_kalemleri',
  'sablonlar', 'sablon_kalemleri', 'ayarlar', 'personel', 'fatura_duzeltmeleri', 'sema_surumu'];

function yedekSifreSor(yeni) {
  return new Promise(resolve => {
    let sonuc = null;
    openModal({
      title: yeni ? 'Yedek şifresi' : 'Yedeğin şifresi',
      body: `<p class="hint">${yeni ? 'Yedek bu şifreyle şifrelenecek (en az 8 karakter). Şifre olmadan yedek açılamaz.' : 'Yedeği alırken belirlenen şifreyi girin.'}</p>
        <label>Şifre<input class="in" type="password" id="ys-1" autocomplete="new-password"></label>
        ${yeni ? '<label>Şifre (tekrar)<input class="in" type="password" id="ys-2" autocomplete="new-password"></label>' : ''}`,
      onClose: () => resolve(sonuc),
      actions: [{ label: 'Vazgeç', cls: 'ghost' }, { label: 'Tamam', cls: 'primary', onClick: () => {
        const a = $('#ys-1').value;
        if (yeni && a.length < 8) throw new Error('Şifre en az 8 karakter olmalı');
        if (yeni && a !== $('#ys-2').value) throw new Error('Şifreler aynı değil');
        if (!a) throw new Error('Şifreyi girin');
        sonuc = a;
      } }]
    });
  });
}

const _b64 = buf => btoa(String.fromCharCode(...new Uint8Array(buf)));
const _b64c = s => Uint8Array.from(atob(s), c => c.charCodeAt(0));
async function _yedekAnahtar(sifre, tuz, tekrar) {
  const ham = await crypto.subtle.importKey('raw', new TextEncoder().encode(sifre), 'PBKDF2', false, ['deriveKey']);
  return crypto.subtle.deriveKey({ name: 'PBKDF2', salt: tuz, iterations: tekrar, hash: 'SHA-256' }, ham,
    { name: 'AES-GCM', length: 256 }, false, ['encrypt', 'decrypt']);
}
async function yedekSifrele(metin, sifre) {
  const tuz = crypto.getRandomValues(new Uint8Array(16)), iv = crypto.getRandomValues(new Uint8Array(12)), tekrar = 310000;
  const anahtar = await _yedekAnahtar(sifre, tuz, tekrar);
  const veri = new Uint8Array(await crypto.subtle.encrypt({ name: 'AES-GCM', iv }, anahtar, new TextEncoder().encode(metin)));
  let ikili = '';
  for (let i = 0; i < veri.length; i += 0x8000) ikili += String.fromCharCode(...veri.subarray(i, i + 0x8000));
  return { bicim: 'majistral-yedek-sifreli', surum: 1, kdf: 'PBKDF2-SHA256', tekrar, tuz: _b64(tuz), iv: _b64(iv), veri: btoa(ikili) };
}
async function yedekCoz(kap, sifre) {
  const anahtar = await _yedekAnahtar(sifre, _b64c(kap.tuz), kap.tekrar);
  const acik = await crypto.subtle.decrypt({ name: 'AES-GCM', iv: _b64c(kap.iv) }, anahtar, _b64c(kap.veri));
  return new TextDecoder().decode(acik);
}
