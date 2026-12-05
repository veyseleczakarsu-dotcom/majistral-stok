'use strict';
window.Pages = window.Pages || {};

Pages.ayarlar = {
  title: 'Ayarlar',
  async render(el) {
    Store.ayarlar = { ...Store.ayarlar, ...(await API.ayarlar()) };
    const a = Store.ayarlar;
    el.innerHTML = `
      <div class="card" style="max-width:640px">
        <h3>Varsayılanlar</h3>
        <div class="form-grid">
          <label>Varsayılan kâr oranı (maliyet üzerine %)<input class="in num" id="a-kar" inputmode="decimal" value="${esc(a.kar_orani)}"></label>
          <label>Faturada varsayılan KDV (%)<input class="in num" id="a-kdv" inputmode="decimal" value="${esc(a.kdv_orani)}"></label>
          <label>SKT uyarısı (kaç gün kala)<input class="in num" id="a-skt" inputmode="numeric" value="${esc(a.skt_uyari_gun)}"></label>
        </div>
        <p class="hint">Bu ayarlar tüm kullanıcılar için ortaktır.</p>
        <button class="btn primary" id="a-kaydet">Kaydet</button>
      </div>
      <div class="card" style="max-width:640px">
        <h3>Kullanıcılar / Personel</h3>
        <div class="filters" style="margin-bottom:6px">
          <label style="flex:1">Yeni personel adı<input class="in" id="a-pad" placeholder="Örn. Ayşe"></label>
          <button class="btn primary" id="a-pekle">Ekle</button>
        </div>
        <div id="a-plist"></div>
        <p class="hint" style="margin-top:10px">Program açılışta ve 15 dakika işlem yapılmadığında kimin çalıştığını sorar.
          Faturalar, majistraller ve stok hareketleri seçilen kişinin adıyla kaydedilir. Silinen personelin geçmiş kayıtları korunur.</p>
      </div>
      <div class="card" style="max-width:640px">
        <h3>Eczane hesabı</h3>
        <p>Bu bilgisayar <b>${esc(Store.user?.email || '')}</b> hesabıyla bağlı.</p>
        <p class="hint">Yeni bir bilgisayara kurulumda bu hesabın e-posta ve şifresiyle bir kez giriş yapılır. Sonra yalnızca personel seçilir.</p>
      </div>`;

    const plistCiz = () => {
      const list = Store.personeller;
      $('#a-plist', el).innerHTML = list.length ? list.map(p => `
        <div class="personel-satir"><span>${esc(p.ad)}${p.ad === Store.personel ? ' <span class="tag ok">şu an aktif</span>' : ''}</span>
          <button class="btn sm danger" data-sil="${p.id}" ${list.length <= 1 ? 'disabled title="En az bir personel kalmalı"' : ''}>Sil</button></div>`).join('')
        : '<p class="muted">Henüz personel yok.</p>';
    };
    const pyukle = async () => { await Personel.yukle(); plistCiz(); };
    const pekle = async () => {
      const ad = $('#a-pad', el).value.trim();
      if (!ad) return toast('Personel adını yazın', 'err');
      try { await API.personelEkle(ad); $('#a-pad', el).value = ''; toast(`${ad} eklendi`); await pyukle(); }
      catch (err) { toast(err.message, 'err'); }
    };
    $('#a-pekle', el).onclick = pekle;
    $('#a-pad', el).onkeydown = e => { if (e.key === 'Enter') pekle(); };
    $('#a-plist', el).onclick = async e => {
      const id = e.target.closest('[data-sil]')?.dataset.sil;
      if (!id) return;
      const p = Store.personeller.find(x => x.id === id);
      if (!await confirmDialog(`<b>${esc(p.ad)}</b> personel listesinden silinsin mi? Geçmiş kayıtlardaki adı korunur.`, { okLabel: 'Sil', danger: true })) return;
      try {
        await API.personelSil(id);
        toast('Personel silindi');
        await pyukle();
        if (p.ad === Store.personel) Personel.goster('Aktif personel silindi. Devam etmek için kim olduğunuzu seçin.');
      } catch (err) { toast(err.message, 'err'); }
    };
    await pyukle();

    $('#a-kaydet', el).onclick = async e => {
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
      } catch (err) { toast(err.message, 'err'); } finally { $('#a-kaydet', el).disabled = false; }
    };
  }
};
