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
    let sonIstek = 0;
    const yukle = async () => {
      const no = ++sonIstek;   // yalnızca en son istenen aralığın sonucu ekrana yazılır
      $('#g-body', el).innerHTML = '<tr><td colspan="10" class="loading">Yükleniyor…</td></tr>';
      try {
        const sonuc = await API.majistraller({ bas: $('#g-bas', el).value, bit: $('#g-bit', el).value });
        if (no !== sonIstek) return;
        list = sonuc;
        ciz();
      } catch (e) {
        if (no !== sonIstek) return;
        $('#g-body', el).innerHTML = `<tr><td colspan="10" class="empty txt-err">${esc(e.message)}</td></tr>`;
      }
    };
    const ciz = () => {
      const a = lower($('#g-ara', el).value);
      const iptal = $('#g-iptal', el).checked;
      const s = list.filter(x => (iptal || x.durum === 'aktif') &&
        (!a || [x.ad, x.hasta, x.kullanici, x.aciklama, '#' + x.no].some(v => lower(v).includes(a))));
      const ak = s.filter(x => x.durum === 'aktif');
      // Maliyeti eksik kayıtlar kâr toplamına katılmaz (kârı olduğundan yüksek gösterirler)
      const tam = ak.filter(x => !x.maliyet_eksik), eksik = ak.length - tam.length;
      const top = (f, l) => r2(l.reduce((t, x) => t + Number(x[f] || 0), 0));
      const maliyet = top('toplam_maliyet', tam), satis = top('satis_fiyati', tam);
      $('#g-ozet', el).innerHTML = `
        <div class="stat"><div class="lbl">Majistral sayısı</div><div class="val">${ak.length}</div></div>
        <div class="stat"><div class="lbl">Toplam maliyet</div><div class="val">${fmtTL(maliyet)}</div></div>
        <div class="stat"><div class="lbl">Toplam satış</div><div class="val">${fmtTL(top('satis_fiyati', ak))}</div></div>
        <div class="stat ${eksik ? 'warn' : ''}"><div class="lbl">Toplam kâr</div><div class="val">${fmtTL(satis - maliyet)}</div>
          <div class="small muted">${maliyet > 0 ? 'Maliyete göre ' + fmtPct((satis / maliyet - 1) * 100) : ''}
            ${eksik ? `<br>${eksik} maliyeti eksik kayıt kâra katılmadı` : ''}</div></div>`;
      $('#g-body', el).innerHTML = s.length ? s.map(x => `
        <tr class="click ${x.durum === 'iptal' ? 'row-off' : ''}" data-id="${x.id}">
          <td>#${x.no}</td><td>${fmtDateTime(x.tarih)}</td>
          <td><b>${esc(x.ad)}</b>${x.durum === 'iptal' ? ` <span class="tag err">İptal${x.iptal_iade === false ? ' (malzeme kullanıldı)' : ''}</span>` : ''}${x.maliyet_eksik ? ' <span class="tag warn" title="Bazı maddelerin alış fiyatı yoktu; maliyet eksik hesaplandı">maliyet eksik</span>' : ''}</td>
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
      const [x, kullanilan] = await Promise.all([API.majistral(id), API.majistralPartileri(id)]);
      const lotlar = maddeId => kullanilan.filter(h => h.madde_id === maddeId && h.tur === 'majistral')
        .map(h => `${esc(h.parti_no || 'partisiz')} · SKT ${fmtDate(h.skt)} · ${fmtNum(-h.miktar)}`).join('<br>');
      const kar = Number(x.satis_fiyati) - Number(x.toplam_maliyet);
      $('.modal-head h2', modal.el).textContent = `#${x.no} · ${x.ad}`;
      modal.body.innerHTML = `
        ${x.durum === 'iptal' ? `<p class="txt-err">Bu majistral ${fmtDateTime(x.iptal_tarihi)} tarihinde ${esc(x.iptal_eden || '')} tarafından iptal edildi
          (${x.iptal_iade === false ? 'hazırlanmıştı, malzemeler stoğa dönmedi' : 'kayıt hatası, malzemeler stoğa geri eklendi'})${x.iptal_nedeni ? ': ' + esc(x.iptal_nedeni) : ''}.</p>` : ''}
        ${x.maliyet_eksik ? '<p class="uyari">Bazı maddelerin alış fiyatı bilinmediği için maliyet eksik hesaplandı (o maddeler 0 TL sayıldı).</p>' : ''}
        <div class="info-grid">
          <div><div class="lbl">Tarih</div><div class="val">${fmtDateTime(x.tarih)}</div></div>
          <div><div class="lbl">Hasta / reçete</div><div class="val">${esc(x.hasta || '–')}</div></div>
          <div><div class="lbl">Hazırlanan</div><div class="val">${x.hazirlanan_miktar ? fmtNum(x.hazirlanan_miktar) + ' ' + esc(x.hazirlanan_birim || '') : '–'}</div></div>
          <div><div class="lbl">Hazırlayan</div><div class="val small">${esc(x.kullanici || '–')}</div></div>
        </div>
        <div class="tbl-wrap"><table class="tbl">
          <thead><tr><th>Madde</th><th>Kullanılan parti (kullanım anındaki no / SKT)</th><th class="num">Miktar</th><th class="num">Birim fiyat (o günkü son alış)</th><th class="num">Tutar</th></tr></thead>
          <tbody>${x.majistral_kalemleri.map(k => `
            <tr><td>${esc(k.maddeler.ad)}</td><td class="small">${lotlar(k.madde_id) || '–'}</td><td class="num">${fmtNum(k.miktar)} ${esc(k.maddeler.birim)}</td>
              <td class="num">${fmtTLd(k.birim_fiyat)}</td><td class="num">${fmtTL(k.tutar)}</td></tr>`).join('')}</tbody>
          <tfoot>
            <tr><td colspan="4">Malzeme maliyeti</td><td class="num">${fmtTL(x.malzeme_maliyeti)}</td></tr>
            <tr><td colspan="4">Ek maliyet</td><td class="num">${fmtTL(x.ek_maliyet)}</td></tr>
            <tr><td colspan="4">Toplam maliyet</td><td class="num">${fmtTL(x.toplam_maliyet)}</td></tr>
            <tr><td colspan="4">Satış fiyatı${x.kar_orani !== null ? ` (kâr oranı ${fmtPct(x.kar_orani)})` : ''}</td><td class="num">${fmtTL(x.satis_fiyati)}</td></tr>
            <tr><td colspan="4">Kâr</td><td class="num ${kar < 0 ? 'txt-err' : 'txt-ok'}">${fmtTL(kar)}</td></tr>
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
        btn('Majistrali iptal et', 'danger', () => MajistralIptal.ac(x, () => { modal.close(); if (onChanged) onChanged(); }));
      }
    } catch (e) {
      modal.body.innerHTML = `<div class="empty txt-err">${esc(e.message)}</div>`;
    }
  }
};

/* İptal: kayıt hatası mı (malzeme stoğa döner), hazırlandı ama verilmedi mi (dönmez)? */
const MajistralIptal = {
  ac(x, onDone) {
    openModal({
      title: `#${x.no} · ${x.ad} — iptal`,
      body: `
        <label class="check"><input type="radio" name="mi-tur" value="hata"> <span><b>Kayıt hatası</b> — majistral aslında hazırlanmadı / yanlış girildi. Kullanılan maddeler <b>stoğa geri eklenir</b>.</span></label>
        <label class="check"><input type="radio" name="mi-tur" value="hazir"> <span><b>Hazırlandı ama verilmedi</b> — malzemeler karıştırıldı, kullanılamaz. Maddeler <b>stoğa dönmez</b>; satış iptal edilir.</span></label>
        <label>İptal nedeni *<input class="in" id="mi-neden" placeholder="Örn. Hasta almadı / yanlış madde seçilmiş"></label>`,
      actions: [
        { label: 'Vazgeç', cls: 'ghost' },
        { label: 'İptal et', cls: 'danger', onClick: async () => {
          const tur = $('input[name=mi-tur]:checked')?.value;
          const neden = $('#mi-neden').value.trim();
          if (!tur) throw new Error('Kayıt hatası mı, hazırlanmış mı seçin');
          if (!neden) throw new Error('İptal nedenini yazın');
          // Stoğa geri ekleme ayrıca onaylanır: hazırlanmış ürünün malzemesi yanlışlıkla stoğa dönmesin
          if (tur === 'hata' && !await confirmDialog(`<b>#${x.no} ${esc(x.ad)}</b> için kullanılan malzemeler stoğa <b>geri eklenecek</b>.<br><br>
              Bu majistral <b>hiç hazırlanmadı</b> mı (malzemeler kaplarından alınmadı / karıştırılmadı)? Hazırlandıysa "Vazgeç" deyip
              "Hazırlandı ama verilmedi"yi seçin.`, { okLabel: 'Evet, hiç hazırlanmadı', danger: true, title: 'Stoğa geri ekleme onayı' })) return false;
          await API.majistralIptal(x.id, tur === 'hata', neden, tur === 'hata');
          toast(tur === 'hata' ? 'Majistral iptal edildi, malzemeler stoğa geri eklendi' : 'Majistral iptal edildi (malzemeler stoğa dönmedi)');
          onDone();
        } }
      ]
    });
  }
};
