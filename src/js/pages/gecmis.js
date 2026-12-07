'use strict';
window.Pages = window.Pages || {};

Pages.gecmis = {
  title: 'Majistral Geçmişi',
  async render(el, params = {}) {
    App.setActions([{ label: '+ Majistral hazırla', cls: 'primary', onClick: () => App.go('majistral') }]);
    el.innerHTML = `
      <div class="filters">
        <label>Başlangıç<input class="in" type="date" id="g-bas" value="${monthStartStr()}"></label>
        <label>Bitiş<input class="in" type="date" id="g-bit" value="${todayStr()}"></label>
        <label>Ara<input class="in" id="g-ara" placeholder="Majistral, hasta, kullanıcı…"></label>
        <label class="check"><input type="checkbox" id="g-iptal"> İptalleri göster</label>
      </div>
      <div class="cards" id="g-ozet"></div>
      <div class="card" style="padding:0"><div class="tbl-wrap"><table class="tbl">
        <thead><tr><th>No</th><th>Tarih</th><th>Majistral</th><th>Hasta</th><th class="num">Malzeme</th><th class="num">Ek</th>
          <th class="num">Toplam maliyet</th><th class="num">Satış</th><th class="num">Kâr</th><th>Hazırlayan</th></tr></thead>
        <tbody id="g-body"><tr><td colspan="10" class="loading">Yükleniyor…</td></tr></tbody></table></div></div>`;

    let list = [];
    const yukle = async () => {
      list = await API.majistraller({ bas: $('#g-bas', el).value, bit: $('#g-bit', el).value });
      ciz();
    };
    const ciz = () => {
      const a = lower($('#g-ara', el).value);
      const iptal = $('#g-iptal', el).checked;
      const s = list.filter(x => (iptal || x.durum === 'aktif') &&
        (!a || [x.ad, x.hasta, x.kullanici, x.aciklama, '#' + x.no].some(v => lower(v).includes(a))));
      const ak = s.filter(x => x.durum === 'aktif');
      const top = f => ak.reduce((t, x) => t + Number(x[f] || 0), 0);
      const maliyet = top('toplam_maliyet'), satis = top('satis_fiyati');
      $('#g-ozet', el).innerHTML = `
        <div class="stat"><div class="lbl">Majistral sayısı</div><div class="val">${ak.length}</div></div>
        <div class="stat"><div class="lbl">Toplam maliyet</div><div class="val">${fmtTL(maliyet)}</div></div>
        <div class="stat"><div class="lbl">Toplam satış</div><div class="val">${fmtTL(satis)}</div></div>
        <div class="stat"><div class="lbl">Toplam kâr</div><div class="val">${fmtTL(satis - maliyet)}</div>
          <div class="small muted">${maliyet > 0 ? 'Maliyete göre ' + fmtPct((satis / maliyet - 1) * 100) : ''}</div></div>`;
      $('#g-body', el).innerHTML = s.length ? s.map(x => `
        <tr class="click ${x.durum === 'iptal' ? 'row-off' : ''}" data-id="${x.id}">
          <td>#${x.no}</td><td>${fmtDateTime(x.tarih)}</td>
          <td><b>${esc(x.ad)}</b>${x.durum === 'iptal' ? ' <span class="tag err">İptal</span>' : ''}</td>
          <td>${esc(x.hasta || '')}</td>
          <td class="num">${fmtTL(x.malzeme_maliyeti)}</td><td class="num">${fmtTL(x.ek_maliyet)}</td>
          <td class="num"><b>${fmtTL(x.toplam_maliyet)}</b></td><td class="num">${fmtTL(x.satis_fiyati)}</td>
          <td class="num">${fmtTL(x.satis_fiyati - x.toplam_maliyet)}</td>
          <td class="small muted">${esc(x.kullanici || '')}</td></tr>`).join('')
        : emptyRow(10, 'Bu aralıkta majistral yok');
    };

    $('#g-bas', el).onchange = yukle;
    $('#g-bit', el).onchange = yukle;
    $('#g-ara', el).oninput = ciz;
    $('#g-iptal', el).onchange = ciz;
    $('#g-body', el).onclick = e => {
      const tr = e.target.closest('[data-id]');
      if (tr) MajistralDetay.ac(tr.dataset.id, yukle);
    };
    await yukle();
    if (params.ac) MajistralDetay.ac(params.ac, yukle);
  }
};

const MajistralDetay = {
  async ac(id, onChanged) {
    const modal = openModal({ title: 'Majistral', body: '<div class="loading">Yükleniyor…</div>', wide: true });
    try {
      const x = await API.majistral(id);
      const kar = Number(x.satis_fiyati) - Number(x.toplam_maliyet);
      $('.modal-head h2', modal.el).textContent = `#${x.no} · ${x.ad}`;
      modal.body.innerHTML = `
        ${x.durum === 'iptal' ? `<p class="txt-err">Bu majistral ${fmtDateTime(x.iptal_tarihi)} tarihinde ${esc(x.iptal_eden || '')} tarafından iptal edildi; stoklar geri eklendi.</p>` : ''}
        <div class="info-grid">
          <div><div class="lbl">Tarih</div><div class="val">${fmtDateTime(x.tarih)}</div></div>
          <div><div class="lbl">Hasta / reçete</div><div class="val">${esc(x.hasta || '–')}</div></div>
          <div><div class="lbl">Hazırlanan</div><div class="val">${x.hazirlanan_miktar ? fmtNum(x.hazirlanan_miktar) + ' ' + esc(x.hazirlanan_birim || '') : '–'}</div></div>
          <div><div class="lbl">Hazırlayan</div><div class="val small">${esc(x.kullanici || '–')}</div></div>
        </div>
        <div class="tbl-wrap"><table class="tbl">
          <thead><tr><th>Madde</th><th class="num">Miktar</th><th class="num">Birim fiyat (o günkü son alış)</th><th class="num">Tutar</th></tr></thead>
          <tbody>${x.majistral_kalemleri.map(k => `
            <tr><td>${esc(k.maddeler.ad)}</td><td class="num">${fmtNum(k.miktar)} ${esc(k.maddeler.birim)}</td>
              <td class="num">${fmtTLd(k.birim_fiyat)}</td><td class="num">${fmtTL(k.tutar)}</td></tr>`).join('')}</tbody>
          <tfoot>
            <tr><td colspan="3">Malzeme maliyeti</td><td class="num">${fmtTL(x.malzeme_maliyeti)}</td></tr>
            <tr><td colspan="3">Ek maliyet</td><td class="num">${fmtTL(x.ek_maliyet)}</td></tr>
            <tr><td colspan="3">Toplam maliyet</td><td class="num">${fmtTL(x.toplam_maliyet)}</td></tr>
            <tr><td colspan="3">Satış fiyatı${x.kar_orani !== null ? ` (kâr oranı ${fmtPct(x.kar_orani)})` : ''}</td><td class="num">${fmtTL(x.satis_fiyati)}</td></tr>
            <tr><td colspan="3">Kâr</td><td class="num ${kar < 0 ? 'txt-err' : 'txt-ok'}">${fmtTL(kar)}</td></tr>
          </tfoot></table></div>
        ${x.hazirlanan_miktar > 0 ? `<p class="hint">1 ${esc(x.hazirlanan_birim || 'birim')} maliyeti: ${fmtTLd(x.toplam_maliyet / x.hazirlanan_miktar)}</p>` : ''}
        ${x.aciklama ? `<p class="hint">Açıklama: ${esc(x.aciklama)}</p>` : ''}`;

      const foot = $('.modal-foot', modal.el);
      const btn = (label, cls, fn) => {
        const b = document.createElement('button');
        b.className = 'btn ' + cls; b.textContent = label; b.onclick = fn; foot.appendChild(b);
      };
      btn('Tekrar hazırla', '', () => { modal.close(); App.go('majistral', { kopya: x }); });
      if (x.durum === 'aktif' && Yetki.yonetici()) {
        btn('Majistrali iptal et', 'danger', async () => {
          if (!await confirmDialog('Majistral iptal edilecek ve kullanılan maddeler stoğa geri eklenecek. Emin misiniz?', { okLabel: 'İptal et', danger: true })) return;
          try {
            await API.majistralIptal(id);
            toast('Majistral iptal edildi, stoklar geri eklendi');
            modal.close();
            if (onChanged) onChanged();
          } catch (e) { toast(e.message, 'err'); }
        });
      }
    } catch (e) {
      modal.body.innerHTML = `<div class="empty txt-err">${esc(e.message)}</div>`;
    }
  }
};
