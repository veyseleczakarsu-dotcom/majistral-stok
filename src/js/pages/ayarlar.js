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
        Bu durumda herkes yönetici olarak girip fatura silebilir, ayarları değiştirebilir. Yöneticiye PIN belirleyin.</div>` : ''}

      <div class="card" style="max-width:640px">
        <h3>Kendi PIN'im</h3>
        <p class="hint">Giriş: <b>${esc(Store.personel)}</b>${ben?.yonetici ? ' (yönetici)' : ''} · PIN: <b>${ben?.pin_var ? 'var' : 'yok'}</b>.
          PIN belirlerseniz programa girerken ve 15 dakikalık kilitten sonra sorulur.</p>
        <div class="actions">
          <button class="btn" id="a-pinim">${ben?.pin_var ? 'PIN\'imi değiştir' : 'PIN belirle'}</button>
          ${ben?.pin_var ? '<button class="btn danger" id="a-pinim-kaldir">PIN\'imi kaldır</button>' : ''}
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
          <b>Yönetici</b>: fatura silme, majistral iptali, stok düzeltme, madde silme/pasife alma, ayarlar ve personel yönetimi yapabilir.</p>
      </div>

      <div class="card" style="max-width:640px">
        <h3>Yedek</h3>
        <p class="hint">Tüm verileri (maddeler, faturalar, partiler, majistraller, şablonlar, hareketler) tek bir dosya olarak bilgisayara kaydeder.
          Ayda bir yedek alıp güvenli bir yerde saklamanız önerilir.</p>
        <button class="btn" id="a-yedek" ${Yetki.attr()}>Yedek al</button>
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
        await API.pinAyarla(Store.personelId, yeni);
        Store.pin = yeni;
        toast('PIN kaydedildi');
        App.go('ayarlar');
      } catch (e) { toast(e.message, 'err'); }
    };
    const kaldir = $('#a-pinim-kaldir', el);
    if (kaldir) kaldir.onclick = async () => {
      if (!await confirmDialog('PIN\'iniz kaldırılsın mı? Adınıza herkes giriş yapabilir.', { okLabel: 'Kaldır', danger: true })) return;
      try { await API.pinAyarla(Store.personelId, ''); Store.pin = null; toast('PIN kaldırıldı'); App.go('ayarlar'); }
      catch (e) { toast(e.message, 'err'); }
    };

    // --- Varsayılanlar ---
    const kaydet = $('#a-kaydet', el);
    if (kaydet) kaydet.onclick = async e => {
      const kar = parseNum($('#a-kar', el).value);
      const kdv = parseNum($('#a-kdv', el).value);
      const skt = parseNum($('#a-skt', el).value);
      if (isNaN(kar) || kar < 0) return toast('Geçerli bir kâr oranı girin', 'err');
      if (isNaN(kdv) || kdv < 0) return toast('Geçerli bir KDV oranı girin', 'err');
      if (!(skt >= 0)) return toast('Geçerli bir gün sayısı girin', 'err');
      e.currentTarget.disabled = true;
      try {
        await Promise.all([API.ayarKaydet('kar_orani', kar), API.ayarKaydet('kdv_orani', kdv), API.ayarKaydet('skt_uyari_gun', Math.round(skt))]);
        Store.ayarlar = { ...Store.ayarlar, kar_orani: String(kar), kdv_orani: String(kdv), skt_uyari_gun: String(Math.round(skt)) };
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
            <button class="btn sm" data-a="yonetici" ${p.yonetici && yoneticiSayisi <= 1 ? 'disabled title="En az bir yönetici kalmalı"' : ''}>${p.yonetici ? 'Yöneticiliği kaldır' : 'Yönetici yap'}</button>
            <button class="btn sm" data-a="pin">${p.pin_var ? 'PIN değiştir' : 'PIN belirle'}</button>
            ${p.pin_var ? '<button class="btn sm" data-a="pinkaldir">PIN kaldır</button>' : ''}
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
          await API.personelYonetici(id, !p.yonetici);
          toast(p.yonetici ? `${p.ad} artık yönetici değil` : `${p.ad} yönetici yapıldı`);
        }
        if (islem === 'pin') {
          const yeni = await pinSor({ title: `${p.ad} için PIN`, mesaj: '4-6 haneli yeni PIN girin' });
          if (yeni === null) return;
          await API.pinAyarla(id, yeni);
          if (id === Store.personelId) Store.pin = yeni;
          toast(`${p.ad} için PIN kaydedildi`);
        }
        if (islem === 'pinkaldir') {
          if (!await confirmDialog(`<b>${esc(p.ad)}</b> için PIN kaldırılsın mı?`, { okLabel: 'Kaldır', danger: true })) return;
          await API.pinAyarla(id, '');
          if (id === Store.personelId) Store.pin = null;
          toast('PIN kaldırıldı');
        }
        if (islem === 'sil') {
          if (!await confirmDialog(`<b>${esc(p.ad)}</b> personel listesinden silinsin mi? Geçmiş kayıtlardaki adı korunur.`, { okLabel: 'Sil', danger: true })) return;
          await API.personelSil(id);
          toast('Personel silindi');
        }
        if (id === Store.personelId && islem === 'yonetici') {
          // Kendi yöneticiliğini kaldırdıysa yetkiler hemen düşsün
          await Personel.yukle();
          Personel.sec(Store.personeller.find(x => x.id === id), Store.pin);
          return;
        }
        App.go('ayarlar');
      } catch (err) { toast(err.message, 'err'); }
    };

    // --- Yedek ---
    $('#a-yedek', el).onclick = async e => {
      if (!Yetki.kontrol()) return;
      const btn = e.currentTarget;
      btn.disabled = true;
      btn.textContent = 'Yedek hazırlanıyor…';
      try {
        const tablolar = ['maddeler', 'faturalar', 'partiler', 'stok_hareketleri', 'majistraller',
          'majistral_kalemleri', 'sablonlar', 'sablon_kalemleri', 'ayarlar'];
        const veri = {};
        for (const t of tablolar) veri[t] = await API.tumunuOku(t);
        veri.personel = await API.tumunuOku('personel', PERSONEL_ALANLARI);
        const yedek = { program: 'Majistral Stok', surum: Guncelleme.surum, tarih: new Date().toISOString(), alan: Store.personel, tablolar: veri };
        dosyaIndir(`majistral-yedek-${todayStr()}.json`, JSON.stringify(yedek, null, 1), 'application/json');
        const toplam = Object.values(veri).reduce((s, x) => s + x.length, 0);
        toast(`Yedek hazır (${toplam} kayıt). Kaydedileceği yeri seçin.`);
      } catch (err) { toast(err.message, 'err'); }
      finally { btn.disabled = false; btn.textContent = 'Yedek al'; }
    };
  }
};
