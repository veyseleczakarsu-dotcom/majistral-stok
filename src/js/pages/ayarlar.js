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
        <h3>Hesap</h3>
        <p>Giriş yapan: <b>${esc(Store.user?.email || '')}</b></p>
        <p class="hint">Yeni çalışan eklemek için: Supabase panelinde <b>Authentication → Users → Add user</b> ile e-posta ve şifre oluşturun
          ("Auto Confirm User" işaretli olsun). Çalışan bu bilgilerle programa giriş yapabilir.</p>
      </div>`;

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
