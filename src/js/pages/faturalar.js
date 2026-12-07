'use strict';
window.Pages = window.Pages || {};

Pages.faturalar = {
  title: 'Alış Faturaları',
  async render(el) {
    App.setActions([{ label: '+ Yeni fatura', cls: 'primary', onClick: () => App.go('faturaYeni') }]);
    const list = await API.faturalar();
    el.innerHTML = `
      <div class="filters">
        <label>Ara<input class="in" id="f-ara" placeholder="Tedarikçi veya fatura no…"></label>
        <label>Başlangıç<input class="in" type="date" id="f-bas"></label>
        <label>Bitiş<input class="in" type="date" id="f-bit"></label>
        <label class="check"><input type="checkbox" id="f-iptal"> İptalleri göster</label>
        <div class="muted small" id="f-ozet" style="margin-left:auto"></div>
      </div>
      <div class="card" style="padding:0"><div class="tbl-wrap"><table class="tbl">
        <thead><tr><th>Tarih</th><th>Fatura no</th><th>Tedarikçi</th><th class="num">Kalem</th>
          <th class="num">Toplam (KDV dahil)</th><th>Giren</th></tr></thead>
        <tbody id="f-body"></tbody></table></div></div>`;

    const ciz = () => {
      const a = lower($('#f-ara', el).value), bas = $('#f-bas', el).value, bit = $('#f-bit', el).value;
      const iptal = $('#f-iptal', el).checked;
      const s = list.filter(f => (iptal || f.durum !== 'iptal') &&
        (!a || lower(f.tedarikci).includes(a) || lower(f.fatura_no).includes(a)) &&
        (!bas || f.tarih >= bas) && (!bit || f.tarih <= bit));
      const aktif = s.filter(f => f.durum !== 'iptal');
      $('#f-ozet', el).textContent = `${aktif.length} fatura · Toplam ${fmtTL(aktif.reduce((t, f) => t + Number(f.toplam_tutar), 0))}`;
      $('#f-body', el).innerHTML = s.length ? s.map(f => `
        <tr class="click ${f.durum === 'iptal' ? 'row-off' : ''}" data-id="${f.id}"><td>${fmtDate(f.tarih)}</td><td>${esc(f.fatura_no || '–')}</td>
          <td><b>${esc(f.tedarikci)}</b>${f.durum === 'iptal' ? ' <span class="tag err">İptal</span>' : ''}${f.aciklama ? `<div class="small muted">${esc(f.aciklama)}</div>` : ''}</td>
          <td class="num">${f.partiler?.[0]?.count ?? ''}</td><td class="num">${fmtTL(f.toplam_tutar)}</td>
          <td class="small muted">${esc(f.kullanici || '')}</td></tr>`).join('')
        : emptyRow(6, list.length ? 'Uyan fatura yok' : 'Henüz fatura girilmedi');
    };
    ['#f-ara', '#f-bas', '#f-bit'].forEach(s => { $(s, el).oninput = ciz; });
    $('#f-iptal', el).onchange = ciz;
    $('#f-body', el).onclick = e => {
      const tr = e.target.closest('[data-id]');
      if (tr) FaturaDetay.ac(tr.dataset.id, () => App.go('faturalar'));
    };
    ciz();
  }
};

const FaturaDetay = {
  async ac(id, onChanged) {
    const modal = openModal({ title: 'Fatura', body: '<div class="loading">Yükleniyor…</div>', wide: true });
    try {
      const f = await API.fatura(id);
      const kullanilmis = f.partiler.some(p => Number(p.kalan) !== Number(p.miktar));
      const iptal = f.durum === 'iptal';
      $('.modal-head h2', modal.el).textContent = `${f.tedarikci}${f.fatura_no ? ' · ' + f.fatura_no : ''}`;
      modal.body.innerHTML = `
        ${iptal ? `<p class="txt-err">Bu fatura ${fmtDateTime(f.iptal_tarihi)} tarihinde ${esc(f.iptal_eden || '')} tarafından iptal edildi${f.iptal_nedeni ? ': ' + esc(f.iptal_nedeni) : ''}. Stoğa eklenen miktarlar geri alındı.</p>` : ''}
        <div class="info-grid">
          <div><div class="lbl">Tarih</div><div class="val">${fmtDate(f.tarih)}</div></div>
          <div><div class="lbl">Toplam (KDV dahil)</div><div class="val">${fmtTL(f.toplam_tutar)}</div></div>
          <div><div class="lbl">Giren</div><div class="val small">${esc(f.kullanici || '–')}</div></div>
          <div><div class="lbl">Açıklama</div><div class="val small">${esc(f.aciklama || '–')}</div></div>
        </div>
        <div class="tbl-wrap"><table class="tbl">
          <thead><tr><th>Madde</th><th>Parti</th><th>SKT</th><th class="num">Ambalaj</th><th class="num">Ambalaj fiyatı</th>
            <th class="num">İsk.</th><th class="num">KDV</th><th class="num">Giren</th><th class="num">Kalan</th>
            <th class="num">Birim maliyet</th><th class="num">Tutar</th></tr></thead>
          <tbody>${f.partiler.map(p => `
            <tr><td><b>${esc(p.maddeler.ad)}</b></td><td>${esc(p.parti_no || '–')}</td><td>${fmtDate(p.skt)}</td>
              <td class="num">${fmtNum(p.ambalaj_adedi)}${Number(p.mf_adedi) > 0 ? ` + ${fmtNum(p.mf_adedi)} MF` : ''} × ${fmtNum(p.ambalaj_icerik)} ${esc(p.maddeler.birim)}</td>
              <td class="num">${fmtTLd(p.ambalaj_fiyat)}</td><td class="num">${fmtPct(p.iskonto_orani)}</td>
              <td class="num">${fmtPct(p.kdv_orani)}</td>
              <td class="num">${fmtNum(p.miktar)} ${esc(p.maddeler.birim)}</td><td class="num">${fmtNum(p.kalan)}</td>
              <td class="num">${fmtTLd(p.birim_maliyet)}</td><td class="num">${fmtTL(p.satir_tutari)}</td></tr>`).join('')}
          </tbody></table></div>
        ${iptal ? '' : kullanilmis ? '<p class="hint">Bu faturadaki ürünlerden kullanıldığı için fatura iptal edilemez. Gerekirse Stok ekranından "Tedarikçiye iade" işlemi yapın.</p>'
          : !Yetki.yonetici() ? '<p class="hint">Faturayı yalnızca yönetici iptal edebilir.</p>' : ''}`;

      const foot = $('.modal-foot', modal.el);
      if (!iptal && !kullanilmis && Yetki.yonetici()) {
        const b = document.createElement('button');
        b.className = 'btn danger';
        b.textContent = 'Faturayı iptal et';
        b.onclick = () => openModal({
          title: 'Faturayı iptal et',
          body: `<p>Fatura iptal edilecek ve stoğa eklediği miktarlar geri alınacak. Fatura ve hareketleri geçmişte "iptal" olarak kalır.</p>
            <label>İptal nedeni *<input class="in" id="fi-neden" placeholder="Örn. Yanlış girildi, tekrar girilecek"></label>`,
          actions: [
            { label: 'Vazgeç', cls: 'ghost' },
            { label: 'İptal et', cls: 'danger', onClick: async () => {
              const neden = $('#fi-neden').value.trim();
              if (!neden) throw new Error('İptal nedenini yazın');
              await API.faturaIptal(id, neden);
              toast('Fatura iptal edildi');
              modal.close();
              if (onChanged) onChanged();
            } }
          ]
        });
        foot.appendChild(b);
      }
    } catch (e) {
      modal.body.innerHTML = `<div class="empty txt-err">${esc(e.message)}</div>`;
    }
  }
};

/* ------------------------- YENİ FATURA ------------------------- */
// Satır hesabı (sunucudakiyle aynı kural): net ve KDV ayrı ayrı kuruşa yuvarlanır
function faturaSatir({ adet, mf, icerik, fiyat, isk, kdv }) {
  const net = r2(adet * fiyat * (1 - isk / 100));
  const kdvT = r2(net * kdv / 100);
  const tutar = r2(net + kdvT);
  const miktar = r3((adet + mf) * icerik);
  return { net, kdvT, tutar, miktar, bm: miktar > 0 ? tutar / miktar : 0 };
}

Pages.faturaYeni = {
  title: 'Yeni Alış Faturası',
  nav: 'faturalar',
  async render(el) {
    await Store.maddeleriYukle();
    Store.tedarikcileriYukle();
    const kdvVars = parseNum(Store.ayarlar.kdv_orani);
    const islemId = yeniIslemId();   // aynı fatura tekrar gönderilirse sunucu ikinci kez kaydetmez
    let kirli = false;
    App.isDirty = () => kirli;
    App.guard = async () => !kirli || confirmDialog('Kaydedilmemiş fatura bilgileri kaybolacak. Çıkmak istiyor musunuz?', { okLabel: 'Çık', danger: true });

    el.innerHTML = `
      <div class="card">
        <div class="form-grid cols-4">
          <label>Tedarikçi *<input class="in" id="fy-ted" list="dl-tedarikciler" placeholder="Depo / firma adı"></label>
          <label>Fatura no<input class="in" id="fy-no"></label>
          <label>Fatura tarihi *<input class="in" type="date" id="fy-tarih" value="${todayStr()}" max="${todayStr()}"></label>
          <label>Açıklama<input class="in" id="fy-aciklama"></label>
        </div>
      </div>
      <div class="card">
        <h3>Kalemler</h3>
        <p class="hint">Faturadaki her satırı girin. <b>Ambalaj içeriği</b>: bir kutu/şişede kaç g, ml veya adet olduğu (ör. 500 g'lık 2 kavanoz → adet 2, içerik 500).
          <b>MF</b>: bedelsiz gelen (mal fazlası) ambalaj adedi; maliyet ücretli + bedelsiz toplam miktara dağıtılır.
          <b>Ambalaj fiyatı</b>: bir ambalajın KDV hariç fiyatı. Sayılarda ondalık için virgül kullanın (2,5); nokta binlik ayırıcıdır (1.250 = bin iki yüz elli).
          Adet birimi dışındaki maddelerde <b>SKT zorunludur</b>. Listede olmayan bir madde yazarsanız birimini seçip yeni madde olarak eklenir.</p>
        <div class="tbl-wrap"><table class="tbl kalem-tbl fatura-tbl">
          <thead><tr><th>Madde</th><th>Birim</th><th>Ambalaj adedi</th><th>MF</th><th>Ambalaj içeriği</th><th>Ambalaj fiyatı (KDV hariç)</th>
            <th>İsk. %</th><th>KDV %</th><th>Parti no</th><th>SKT</th>
            <th class="num">Stoğa giren</th><th class="num">Birim maliyet</th><th class="num">Tutar</th><th></th></tr></thead>
          <tbody id="fy-body"></tbody>
          <tfoot><tr><td colspan="14" style="border:0;padding-top:8px"><button class="btn ghost sm" id="fy-ekle">+ Satır ekle</button></td></tr></tfoot>
        </table></div>
      </div>
      <div class="card" style="display:flex;justify-content:space-between;align-items:center;gap:20px">
        <div id="fy-toplam" class="muted"></div>
        <div class="actions">
          <button class="btn ghost" id="fy-iptal">Vazgeç</button>
          <button class="btn primary" id="fy-kaydet">Faturayı kaydet ve stoğa ekle</button>
        </div>
      </div>`;

    const tbody = $('#fy-body', el);
    const satirEkle = () => {
      const tr = document.createElement('tr');
      tr.innerHTML = `
        <td><input class="in" data-f="ad" list="dl-maddeler" placeholder="Madde adı…"></td>
        <td data-c="birim"></td>
        <td><input class="in num" data-f="adet" inputmode="decimal" value="1"></td>
        <td><input class="in num" data-f="mf" inputmode="decimal" value="0" style="min-width:50px"></td>
        <td><input class="in num" data-f="icerik" inputmode="decimal"></td>
        <td><input class="in num" data-f="fiyat" inputmode="decimal"></td>
        <td><input class="in num" data-f="isk" inputmode="decimal" value="0" style="min-width:55px"></td>
        <td><input class="in num" data-f="kdv" inputmode="decimal" value="${esc(numIn(isNaN(kdvVars) ? 20 : kdvVars))}" style="min-width:55px"></td>
        <td><input class="in" data-f="parti"></td>
        <td><input class="in" type="date" data-f="skt"></td>
        <td class="num" data-c="miktar"></td><td class="num" data-c="bm"></td><td class="num" data-c="tutar"></td>
        <td><button class="icon-btn" data-del title="Satırı sil">×</button></td>`;
      tbody.appendChild(tr);
      return tr;
    };

    const ham = tr => {
      const v = f => $(`[data-f=${f}]`, tr).value;
      const ad = v('ad').trim();
      const madde = Store.maddeBul(ad);
      return { tr, ad, madde, yeniBirim: $('[data-f=birim]', tr)?.value || 'g', v };
    };

    // Doğrulanmış satır (hata varsa açık mesajla fırlatır)
    const dogrula = (r, n) => {
      const ad = `${n}. satır (${r.ad})`;
      const s = {
        adet: sayiAlan(r.v('adet'), `${ad} ambalaj adedi`, { min: 0.001 }),
        mf: sayiAlan(r.v('mf'), `${ad} MF`, { bos: 0, min: 0 }),
        icerik: sayiAlan(r.v('icerik'), `${ad} ambalaj içeriği`, { min: 0.001 }),
        fiyat: sayiAlan(r.v('fiyat'), `${ad} ambalaj fiyatı`, { min: 0, ondalik: 4 }),
        isk: sayiAlan(r.v('isk'), `${ad} iskonto`, { bos: 0, min: 0, max: 100, ondalik: 2 }),
        kdv: sayiAlan(r.v('kdv'), `${ad} KDV`, { bos: 0, min: 0, max: 100, ondalik: 2 }),
        parti: r.v('parti').trim(), skt: r.v('skt')
      };
      const birim = r.madde ? r.madde.birim : r.yeniBirim;
      if (!s.skt && birim !== 'adet') throw new Error(`${ad}: SKT girin (adet birimli malzemeler hariç zorunlu)`);
      if (r.madde && !r.madde.aktif) throw new Error(`${ad}: madde pasif durumda`);
      return s;
    };

    const hesapla = () => {
      let net = 0, kdv = 0;
      $$('tr', tbody).forEach(tr => {
        const r = ham(tr);
        const birimTd = $('[data-c=birim]', tr);
        if (!r.ad) birimTd.innerHTML = '';
        else if (r.madde) birimTd.innerHTML = `<b>${esc(r.madde.birim)}</b>`;
        else if (!$('[data-f=birim]', birimTd)) {
          birimTd.innerHTML = `<span class="tag warn">Yeni</span><select data-f="birim" style="margin-top:4px;width:70px">
            ${BIRIMLER.map(b => `<option>${b}</option>`).join('')}</select>`;
        }
        const birim = r.madde ? r.madde.birim : r.yeniBirim;
        const p = k => parseNum(r.v(k));
        const adet = p('adet'), icerik = p('icerik'), fiyat = p('fiyat');
        const mf = r.v('mf').trim() === '' ? 0 : p('mf');
        const isk = r.v('isk').trim() === '' ? 0 : p('isk');
        const kd = r.v('kdv').trim() === '' ? 0 : p('kdv');
        const set = (c, t) => { $(`[data-c=${c}]`, tr).textContent = t; };
        if (adet > 0 && icerik > 0 && fiyat >= 0 && mf >= 0 && isk >= 0 && isk <= 100 && kd >= 0) {
          const h = faturaSatir({ adet, mf, icerik, fiyat, isk, kdv: kd });
          net += h.net; kdv += h.kdvT;
          set('miktar', `${fmtNum(h.miktar)} ${birim}`);
          set('bm', fmtTLd(h.bm));
          set('tutar', fmtTL(h.tutar));
        } else {
          ['miktar', 'bm', 'tutar'].forEach(c => set(c, ''));
        }
      });
      $('#fy-toplam', el).innerHTML = `Ara toplam (iskontolu, KDV hariç): <b>${fmtTL(net)}</b> &nbsp;·&nbsp; KDV: <b>${fmtTL(kdv)}</b>
        &nbsp;·&nbsp; <span style="color:var(--text);font-size:16px">Genel toplam: <b>${fmtTL(r2(net + kdv))}</b></span>`;
    };

    tbody.addEventListener('input', () => { kirli = true; hesapla(); });
    tbody.addEventListener('change', hesapla);
    tbody.addEventListener('click', e => {
      if (e.target.closest('[data-del]')) { e.target.closest('tr').remove(); if (!tbody.children.length) satirEkle(); hesapla(); }
    });
    $$('.card input', el).forEach(i => i.addEventListener('input', () => { kirli = true; }));
    $('#fy-ekle', el).onclick = () => { $('[data-f=ad]', satirEkle()).focus(); };
    $('#fy-iptal', el).onclick = () => App.go('faturalar');
    satirEkle(); satirEkle(); satirEkle();
    hesapla();

    let kaydediliyor = false;
    $('#fy-kaydet', el).onclick = async e => {
      if (kaydediliyor) return;
      const btn = e.currentTarget;
      kaydediliyor = true;
      btn.disabled = true;   // çift tıklamada iki kayıt olmasın
      try {
        const tedarikci = $('#fy-ted', el).value.trim();
        const tarih = $('#fy-tarih', el).value;
        if (!tedarikci) throw new Error('Tedarikçiyi girin');
        if (!tarih) throw new Error('Fatura tarihini girin');
        if (tarih > todayStr()) throw new Error('Fatura tarihi ileri bir tarih olamaz');
        const rows = $$('tr', tbody).map(ham).filter(r => r.ad);
        if (!rows.length) throw new Error('En az bir kalem girin');
        const kalemler = rows.map((r, i) => ({ r, s: dogrula(r, i + 1) }));

        // Aynı yeni madde farklı birimlerle yazılmasın
        const yeniBirimler = new Map();   // küçük harf ad → { ad, birim }
        for (const { r } of kalemler.filter(k => !k.r.madde)) {
          const k = lower(r.ad);
          const onceki = yeniBirimler.get(k);
          if (onceki && onceki.birim !== r.yeniBirim) {
            throw new Error(`"${r.ad}" yeni maddesi farklı satırlarda farklı birimle (${onceki.birim} / ${r.yeniBirim}) seçilmiş`);
          }
          yeniBirimler.set(k, { ad: r.ad, birim: r.yeniBirim });
        }

        const yeniler = [...yeniBirimler.values()];
        const bedelsiz = kalemler.filter(k => k.s.fiyat === 0).map(k => k.r.ad);
        const mesaj = `<b>${esc(tedarikci)}</b> faturası (${rows.length} kalem) kaydedilecek ve stoğa eklenecek.` +
          (yeniler.length ? `<br><br>Şu maddeler yeni olarak oluşturulacak:<br>${yeniler.map(y => `• ${esc(y.ad)} (${esc(y.birim)})`).join('<br>')}` : '') +
          (bedelsiz.length ? `<br><br><span class="txt-err">Fiyatı 0 olan satırlar bedelsiz kabul edilecek ve son alış fiyatını değiştirmeyecek: ${bedelsiz.map(esc).join(', ')}. Mal fazlası ise satırdaki MF alanını kullanmanız önerilir.</span>` : '');
        if (!await confirmDialog(mesaj, { okLabel: 'Kaydet' })) return;

        await API.faturaKaydet({
          islem_id: islemId,
          tedarikci, tarih,
          fatura_no: $('#fy-no', el).value.trim(),
          aciklama: $('#fy-aciklama', el).value.trim(),
          kalemler: kalemler.map(({ r, s }) => ({
            ...(r.madde ? { madde_id: r.madde.id } : { yeni_ad: r.ad, yeni_birim: r.yeniBirim }),
            ambalaj_adedi: s.adet, mf_adedi: s.mf, ambalaj_icerik: s.icerik, ambalaj_fiyat: s.fiyat,
            iskonto_orani: s.isk, kdv_orani: s.kdv,
            parti_no: s.parti, skt: s.skt || null
          }))
        });
        kirli = false;
        toast('Fatura kaydedildi, stoklar güncellendi');
        Store.tedarikcileriYukle();
        App.go('faturalar');
      } catch (err) {
        toast(err.message, 'err');
      } finally {
        kaydediliyor = false;
        btn.disabled = false;
      }
    };
    $('#fy-ted', el).focus();
  }
};
