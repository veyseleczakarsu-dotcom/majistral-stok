'use strict';
window.Pages = window.Pages || {};

Pages.sablonlar = {
  title: 'Majistral Şablonları',
  async render(el) {
    App.setActions([{ label: '+ Yeni şablon', cls: 'primary', onClick: () => SablonForm.ac(null, () => App.go('sablonlar')) }]);
    const [, list] = await Promise.all([Store.maddeleriYukle(), API.sablonlar()]);

    const tahmini = s => r2(s.sablon_kalemleri.reduce((t, k) => {
      const m = Store.maddeById(k.madde_id);
      return t + r2(Number(k.miktar) * Number(m?.son_alis_fiyati || 0));
    }, 0) + Number(s.ek_maliyet || 0));

    el.innerHTML = `
      <div class="filters"><label>Ara<input class="in" id="t-ara" placeholder="Şablon adı…"></label></div>
      <div class="card" style="padding:0"><div class="tbl-wrap"><table class="tbl">
        <thead><tr><th>Şablon</th><th>Hazırlanan</th><th>İçerik</th><th class="num">Güncel tahmini maliyet</th><th></th></tr></thead>
        <tbody id="t-body"></tbody></table></div></div>`;

    const ciz = () => {
      const a = lower($('#t-ara', el).value);
      const s = list.filter(x => !a || lower(x.ad).includes(a));
      $('#t-body', el).innerHTML = s.length ? s.map(x => `
        <tr data-id="${x.id}">
          <td><b>${esc(x.ad)}</b>${x.aciklama ? `<div class="small muted">${esc(x.aciklama)}</div>` : ''}</td>
          <td>${x.hazirlanan_miktar ? fmtNum(x.hazirlanan_miktar) + ' ' + esc(x.hazirlanan_birim || '') : '–'}</td>
          <td class="small">${[...x.sablon_kalemleri].sort((p, q) => p.sira - q.sira)
            .map(k => `${esc(k.maddeler?.ad)} ${fmtNum(k.miktar)} ${esc(k.maddeler?.birim)}`).join(' · ')}</td>
          <td class="num">${fmtTL(tahmini(x))}</td>
          <td style="white-space:nowrap;text-align:right">
            <button class="btn sm primary" data-a="yap">Majistral yap</button>
            <button class="btn sm" data-a="duzenle">Düzenle</button>
            <button class="btn sm danger" data-a="sil" ${Yetki.attr()}>Sil</button></td></tr>`).join('')
        : emptyRow(5, list.length ? 'Uyan şablon yok' : 'Henüz şablon yok. "Yeni şablon" ile ya da Majistral Hazırla ekranından kaydedebilirsiniz.');
    };
    $('#t-ara', el).oninput = ciz;
    $('#t-body', el).onclick = async e => {
      const a = e.target.closest('[data-a]')?.dataset.a;
      const id = e.target.closest('[data-id]')?.dataset.id;
      if (!a || !id) return;
      const s = list.find(x => x.id === id);
      if (a === 'yap') App.go('majistral', { sablonId: id });
      if (a === 'duzenle') SablonForm.ac(s, () => App.go('sablonlar'));
      if (a === 'sil' && Yetki.kontrol() && await confirmDialog(`<b>${esc(s.ad)}</b> şablonu silinsin mi? (Geçmiş majistraller etkilenmez.)`, { okLabel: 'Sil', danger: true })) {
        try { await API.sablonSil(id); toast('Şablon silindi'); App.go('sablonlar'); } catch (err) { toast(err.message, 'err'); }
      }
    };
    ciz();
  }
};

const SablonForm = {
  ac(s, onSaved) {
    const v = s || { ad: '', aciklama: '', hazirlanan_miktar: null, hazirlanan_birim: 'g', ek_maliyet: 0, kar_orani: parseNum(Store.ayarlar.kar_orani), sablon_kalemleri: [] };
    let ozet = { toplam: 0, hatalar: [] };
    const body = document.createElement('div');
    body.innerHTML = `
      <div class="form-grid cols-4">
        <label class="span-2">Şablon adı *<input class="in" id="sf-ad" value="${esc(v.ad)}"></label>
        <label>Hazırlanan miktar<div class="input-group"><input class="in num" id="sf-hm" inputmode="decimal" value="${esc(numIn(v.hazirlanan_miktar))}">
          <select id="sf-hb">${BIRIMLER.map(b => `<option ${b === v.hazirlanan_birim ? 'selected' : ''}>${b}</option>`).join('')}</select></div></label>
        <label>Ek maliyet (TL)<input class="in num" id="sf-ek" inputmode="decimal" value="${esc(numIn(v.ek_maliyet, 2))}"></label>
        <label class="span-2">Açıklama<input class="in" id="sf-ac" value="${esc(v.aciklama || '')}"></label>
        <label>Kâr oranı (%)<input class="in num" id="sf-kar" inputmode="decimal" value="${esc(numIn(v.kar_orani, 2))}"></label>
        <div></div>
      </div>
      <div id="sf-kalemler"></div>
      <div class="ozet-satir"><span>Güncel tahmini maliyet</span><b id="sf-toplam"></b></div>
      <div class="hatalar" id="sf-hata"></div>`;

    const guncelle = () => {
      const ek = parseNum($('#sf-ek', body).value) || 0;
      $('#sf-toplam', body).textContent = fmtTL(ozet.toplam + ek);
      $('#sf-hata', body).innerHTML = ozet.hatalar.map(h => `<div>• ${esc(h)}</div>`).join('');
    };
    const editor = KalemEditor({
      stokKontrol: false,
      rows: [...v.sablon_kalemleri].sort((a, b) => a.sira - b.sira).map(k => ({ madde_id: k.madde_id, ad: k.maddeler?.ad, miktar: Number(k.miktar) })),
      onChange: o => { ozet = o; if ($('#sf-toplam', body)) guncelle(); }
    });
    $('#sf-kalemler', body).appendChild(editor.el);
    $('#sf-ek', body).addEventListener('input', guncelle);
    guncelle();

    openModal({
      title: s ? 'Şablonu düzenle' : 'Yeni şablon',
      wide: true,
      body,
      actions: [
        { label: 'Vazgeç', cls: 'ghost' },
        {
          label: 'Kaydet', cls: 'primary', onClick: async () => {
            const rows = editor.getRows();
            const ad = $('#sf-ad', body).value.trim();
            if (!ad) throw new Error('Şablon adını girin');
            if (!rows.length) throw new Error('En az bir madde ekleyin');
            if (ozet.hatalar.length) throw new Error(ozet.hatalar[0]);
            const kar = parseNum($('#sf-kar', body).value);
            await API.sablonKaydet({
              id: s?.id || null, ad,
              aciklama: $('#sf-ac', body).value.trim(),
              hazirlanan_miktar: parseNum($('#sf-hm', body).value) || null,
              hazirlanan_birim: $('#sf-hb', body).value,
              ek_maliyet: parseNum($('#sf-ek', body).value) || 0,
              kar_orani: isNaN(kar) ? null : kar,
              kalemler: rows.map(r => ({ madde_id: r.madde_id, miktar: r.miktar }))
            });
            toast('Şablon kaydedildi');
            if (onSaved) onSaved();
          }
        }
      ]
    });
  }
};
