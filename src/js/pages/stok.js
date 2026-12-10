'use strict';
window.Pages = window.Pages || {};

const BIRIMLER = ['g', 'mg', 'ml', 'L', 'cc', 'IU', 'adet'];
const HAREKET_TUR = { giris: 'Fatura girişi', majistral: 'Majistral', majistral_iptal: 'Majistral iptali (stoğa dönüş)', duzeltme: 'Stok düzeltme',
  fire: 'Fire', imha: 'İmha', iade: 'Tedarikçiye iade', sayim: 'Sayım farkı', fatura_iptal: 'Fatura iptali' };

Pages.stok = {
  title: 'Stok',
  async render(el) {
    let gorunen = [];
    App.setActions([
      { label: 'Excel\'e aktar', onClick: () => stokCsv(gorunen) },
      { label: '+ Yeni madde', cls: 'primary', onClick: () => MaddeForm.ac(null, () => App.go('stok')) }
    ]);
    await Store.maddeleriYukle();
    const gun = Store.sktUyariGun;

    el.innerHTML = `
      <div class="filters">
        <label>Ara<input class="in" id="s-ara" placeholder="Madde adı ya da barkod okutun…"></label>
        <label>Göster<select id="s-filtre">
          <option value="aktif">Aktif maddeler</option>
          <option value="stokta">Stokta olanlar</option>
          <option value="kritik">Kritik seviyedekiler</option>
          <option value="skt">SKT'si yaklaşan / geçmiş / girilmemiş</option>
          <option value="yok">Stokta olmayanlar</option>
          <option value="pasif">Pasif maddeler</option>
          <option value="hepsi">Hepsi</option>
        </select></label>
        <div class="muted small" id="s-ozet" style="margin-left:auto"></div>
      </div>
      <div class="card" style="padding:0">
        <div class="tbl-wrap"><table class="tbl">
          <thead><tr><th>Madde</th><th class="num">Stok</th><th class="num">Son alış birim maliyeti</th>
            <th class="num">Stok değeri</th><th>En yakın SKT</th><th class="num">Kritik seviye</th><th>Durum</th></tr></thead>
          <tbody id="s-body"></tbody>
        </table></div>
      </div>`;

    const ara = $('#s-ara', el), filtre = $('#s-filtre', el);
    const ciz = () => {
      const a = lower(ara.value);
      const bk = barkodGibi(ara.value) ? Store.barkodBul(ara.value) : null;   // okutulan barkodun maddesi
      const f = filtre.value;
      const list = Store.maddeler.filter(m => {
        if (bk) return bk.madde?.id === m.id;
        if (a && !lower(m.ad).includes(a)) return false;
        const stok = Number(m.stok);
        switch (f) {
          case 'aktif': return m.aktif;
          case 'stokta': return m.aktif && stok > 0;
          case 'kritik': return m.aktif && m.kritik;
          case 'skt': return m.aktif && stok > 0 && ((m.en_yakin_skt && daysUntil(m.en_yakin_skt) <= gun) || Number(m.skt_eksik_stok) > 0);
          case 'yok': return m.aktif && stok <= 0;
          case 'pasif': return !m.aktif;
          default: return true;
        }
      });
      gorunen = list;
      const deger = list.reduce((s, m) => s + Number(m.stok_degeri || 0), 0);
      $('#s-ozet', el).textContent = `${list.length} madde · Stok değeri ${fmtTL(deger)}`;
      $('#s-body', el).innerHTML = list.length ? list.map(m => {
        const durum = !m.aktif ? '<span class="tag">Pasif</span>'
          : Number(m.stok) <= 0 ? '<span class="tag err">Stokta yok</span>'
          : m.kritik ? '<span class="tag err">Kritik</span>'
          : '<span class="tag ok">Var</span>';
        const eksik = Number(m.skt_eksik_stok) || 0;
        const gecmisMiktar = Number(m.skt_gecmis_stok) - eksik;
        const gecmis = (gecmisMiktar > 0 ? `<div class="small txt-err">${fmtNum(gecmisMiktar)} ${esc(m.birim)} SKT geçmiş</div>` : '') +
          (eksik > 0 ? `<div class="small txt-err">${fmtNum(eksik)} ${esc(m.birim)} SKT girilmemiş (kullanılamaz)</div>` : '');
        return `<tr class="click" data-id="${m.id}">
          <td><b>${esc(m.ad)}</b></td>
          <td class="num">${fmtNum(m.stok)} ${esc(m.birim)}${gecmis}</td>
          <td class="num">${Number(m.son_alis_fiyati) ? fmtTLd(m.son_alis_fiyati) + ' / ' + esc(m.birim) : '<span class="muted">–</span>'}</td>
          <td class="num">${fmtTL(m.stok_degeri)}</td>
          <td>${Number(m.stok) > 0 ? sktTag(m.en_yakin_skt, gun) : '<span class="muted">–</span>'}</td>
          <td class="num">${Number(m.kritik_stok) ? fmtNum(m.kritik_stok) + ' ' + esc(m.birim) : '<span class="muted">–</span>'}</td>
          <td>${durum}</td></tr>`;
      }).join('') : emptyRow(7, Store.maddeler.length ? 'Aramanıza uyan madde yok' : 'Henüz madde yok. "Yeni madde" ile ekleyin veya fatura girin.');
    };
    ara.oninput = ciz;
    filtre.onchange = ciz;
    $('#s-body', el).onclick = e => {
      const tr = e.target.closest('[data-id]');
      if (tr) StokDetay.ac(tr.dataset.id, async () => { await Store.maddeleriYukle(); ciz(); });
    };
    ciz();
    ara.focus();
  }
};

/* Madde ekle / düzenle */
const MaddeForm = {
  ac(madde, onSaved, { ad = '' } = {}) {
    const m = madde || { ad, birim: 'g', kritik_stok: 0, notlar: '', aktif: true, skt_gerekli: true };
    const birimKilit = madde && (Number(madde.stok) > 0 || Number(madde.son_alis_fiyati) > 0);
    const yon = Yetki.yonetici();
    openModal({
      title: madde ? 'Maddeyi düzenle' : 'Yeni madde',
      body: `
        <label>Madde adı *<input class="in" id="mf-ad" value="${esc(m.ad)}" placeholder="Örn. Salisilik asit"></label>
        <div class="form-grid">
          <label>Stok birimi *<select id="mf-birim" ${birimKilit ? 'disabled' : ''}>
            ${BIRIMLER.map(b => `<option ${b === m.birim ? 'selected' : ''}>${b}</option>`).join('')}</select>
            ${birimKilit ? '<span class="small muted">Stok hareketi olduğu için birim değiştirilemez</span>' : ''}</label>
          <label>Kritik stok seviyesi<input class="in num" id="mf-kritik" inputmode="decimal" value="${esc(numIn(m.kritik_stok))}"></label>
        </div>
        <label class="check"><input type="checkbox" id="mf-skt" ${m.skt_gerekli !== false ? 'checked' : ''} ${yon ? '' : 'disabled'}>
          <span><b>SKT zorunlu</b> — faturada ve sayımda SKT istenir; SKT'si girilmemiş parti majistralde kullanılmaz.
          ${yon ? '' : '<span class="small muted">(yalnızca yönetici değiştirir)</span>'}</span></label>
        <label>Notlar<textarea id="mf-not" rows="2">${esc(m.notlar || '')}</textarea></label>
        ${yon ? `<details ${m.acilis_maliyeti ? 'open' : ''}><summary class="small">Açılış maliyeti (faturası olmayan stok için)</summary>
          <div class="form-grid" style="margin-top:6px">
            <label>Birim maliyet (TL / ${esc(m.birim)})<input class="in num" id="mf-acilis" inputmode="decimal" value="${esc(numIn(m.acilis_maliyeti, 6))}"></label>
            <label>Dayanağı * (belge no / açıklama)<input class="in" id="mf-acilis-not" value="${esc(m.acilis_maliyet_notu || '')}" placeholder="Örn. 2025 son faturası K-123"></label>
          </div>
          <p class="hint">Bu maddenin hiç faturalı alışı yoksa majistral maliyeti bu değerle hesaplanır ve kayıt "maliyet eksik" sayılmaz. Faturalı alış girilince fatura fiyatı kullanılır.</p>
        </details>` : ''}
        <p class="hint">Stok birimi, maddenin stokta tutulacağı ve majistralde kullanılacağı birimdir (katılar için genelde g veya mg, sıvılar için ml, cc veya L, vitamin/hormon gibi etken maddeler için IU, kap/etiket gibi malzemeler için adet).</p>`,
      actions: [
        { label: 'Vazgeç', cls: 'ghost' },
        {
          label: 'Kaydet', cls: 'primary', onClick: async () => {
            const veri = {
              id: madde?.id || null,
              ad: $('#mf-ad').value.trim(),
              birim: $('#mf-birim').value,
              kritik_stok: sayiAlan($('#mf-kritik').value, 'Kritik seviye', { bos: 0, min: 0 }),
              notlar: $('#mf-not').value.trim() || null,
              skt_gerekli: $('#mf-skt').checked
            };
            if (!madde && !yon) delete veri.skt_gerekli;   // personel yeni maddede varsayılanı kullanır
            if (yon) {
              veri.acilis_maliyeti = sayiAlan($('#mf-acilis').value, 'Açılış maliyeti', { bos: null, min: 0, ondalik: 6 });
              veri.acilis_maliyet_notu = $('#mf-acilis-not').value.trim();
              if (veri.acilis_maliyeti && !veri.acilis_maliyet_notu) throw new Error('Açılış maliyetinin dayanağını yazın');
            }
            if (!veri.ad) throw new Error('Madde adını girin');
            if (birimKilit) delete veri.birim;
            const id = await API.maddeKaydet(veri);
            const kayit = { ...veri, id };
            await Store.maddeleriYukle();
            toast(madde ? 'Madde güncellendi' : 'Madde eklendi');
            if (onSaved) onSaved(kayit);
          }
        }
      ]
    });
    $('#mf-birim').onchange = e => { if (!madde) $('#mf-skt').checked = e.target.value !== 'adet'; };
  }
};

/* Madde detayı: partiler, hareketler, stok işlemleri */
const StokDetay = {
  async ac(id, onChanged) {
    let degisti = false;
    const modal = openModal({ title: 'Madde detayı', body: '<div class="loading">Yükleniyor…</div>', wide: true,
      onClose: () => { if (degisti && onChanged) onChanged(); } });

    const yenile = async () => {
      await Store.maddeleriYukle();
      const m = Store.maddeById(id);
      if (!m) { modal.body.innerHTML = '<div class="empty">Madde bulunamadı</div>'; return; }
      const [partiler, hareketler] = await Promise.all([API.partiler(id), API.hareketler(id)]);
      const gun = Store.sktUyariGun;
      const sktHucre = p => p.skt ? (Number(p.kalan) > 0 ? sktTag(p.skt, gun) : fmtDate(p.skt))
        : m.skt_gerekli && Number(p.kalan) > 0
          ? `<span class="tag err">SKT yok</span> ${Yetki.yonetici() ? `<button class="btn sm" data-skt="${p.id}">SKT gir</button>` : ''}` : '–';
      $('.modal-head h2', modal.el).textContent = m.ad;
      modal.body.innerHTML = `
        <div class="info-grid">
          <div><div class="lbl">Toplam stok</div><div class="val">${fmtNum(m.stok)} ${esc(m.birim)}</div></div>
          <div><div class="lbl">Kullanılabilir (SKT geçerli)</div><div class="val">${fmtNum(m.gecerli_stok)} ${esc(m.birim)}</div>
            ${Number(m.skt_eksik_stok) > 0 ? `<div class="small txt-err">${fmtNum(m.skt_eksik_stok)} ${esc(m.birim)} SKT girilmemiş</div>` : ''}</div>
          <div><div class="lbl">Son alış birim maliyeti</div><div class="val">${Number(m.son_alis_fiyati) ? fmtTLd(m.son_alis_fiyati) + ' / ' + esc(m.birim) : '–'}</div>
            <div class="small muted">${m.son_alis_tarihi ? fmtDate(m.son_alis_tarihi) + ' · ' + esc(m.son_tedarikci) : m.acilis_maliyeti ? 'Açılış maliyeti: ' + esc(m.acilis_maliyet_notu || '') : ''}</div></div>
          <div><div class="lbl">Stok değeri</div><div class="val">${fmtTL(m.stok_degeri)}</div></div>
          <div><div class="lbl">Kritik seviye</div><div class="val">${Number(m.kritik_stok) ? fmtNum(m.kritik_stok) + ' ' + esc(m.birim) : '–'}</div></div>
          <div><div class="lbl">En yakın SKT</div><div class="val">${Number(m.stok) > 0 ? sktTag(m.en_yakin_skt, gun) : '–'}</div></div>
          <div><div class="lbl">Durum</div><div class="val">${m.aktif ? 'Aktif' : 'Pasif'} · SKT ${m.skt_gerekli ? 'zorunlu' : 'isteğe bağlı'}</div></div>
          <div><div class="lbl">Not</div><div class="val small">${esc(m.notlar || '–')}</div></div>
        </div>
        <div class="actions" style="margin-bottom:16px">
          <button class="btn" data-a="duzenle">Düzenle</button>
          <button class="btn" data-a="duzelt" ${Yetki.attr()}>Stok işlemi (fire / imha / iade / sayım)</button>
          <button class="btn ${m.aktif ? 'danger' : ''}" data-a="aktif" ${Yetki.attr()}>${m.aktif ? 'Pasife al' : 'Aktifleştir'}</button>
          <button class="btn" data-a="birlestir" ${Yetki.attr()} title="Aynı malzeme için yanlışlıkla açılmış başka bir maddeyi buna kat">Başka maddeyi buna birleştir…</button>
          ${!partiler.length ? `<button class="btn danger" data-a="sil" ${Yetki.attr()}>Sil</button>` : ''}
        </div>
        <h3>Barkodlar</h3>
        <div class="barkod-liste">${Store.maddeBarkodlari(m.id).map(b => `<span class="tag">▮ ${esc(b.barkod.replace(/^0+(?=\d{13}$)/, ''))}${b.ambalaj_icerik ? ' · ' + fmtNum(b.ambalaj_icerik) + ' ' + esc(m.birim) : ''}
            ${ean13Mi(b.barkod.replace(/^0(?=\d{13}$)/, '')) ? `<button class="btn sm ghost" data-etiket="${esc(b.barkod)}" title="Etiket yazdır">🖨 Etiket</button>` : ''}
            ${Yetki.yonetici() ? `<button class="icon-btn" data-bsil="${esc(b.barkod)}" title="Barkodu kaldır">×</button>` : ''}</span>`).join('') || '<span class="muted small">Barkod yok. Faturada okutulan barkod kendiliğinden eklenir.</span>'}</div>
        <div class="form-grid cols-3" style="margin-bottom:16px">
          <label>Barkod ekle<input class="in" id="sd-barkod" autocomplete="off" placeholder="Okutun ya da yazıp Enter"></label>
          <label>Bu ambalajın içeriği (${esc(m.birim)}, isteğe bağlı)<input class="in num" id="sd-bicerik" inputmode="decimal"></label>
          <div style="align-self:end"><button class="btn" data-a="bolustur" title="Ambalajında barkod olmayan malzeme için programın kendi barkodunu üretir">Barkod oluştur</button></div>
        </div>
        <h3>Partiler</h3>
        <div class="tbl-wrap"><table class="tbl">
          <thead><tr><th>Giriş</th><th>Kaynak</th><th>Parti no</th><th>SKT</th><th class="num">Giren</th><th class="num">Kalan</th><th class="num">Birim maliyet</th></tr></thead>
          <tbody>${partiler.length ? partiler.map(p => `
            <tr class="${Number(p.kalan) <= 0 ? 'muted' : ''}">
              <td>${fmtDate(p.giris_tarihi)}</td>
              <td>${p.faturalar ? esc(p.faturalar.tedarikci) + (p.faturalar.fatura_no ? ' · ' + esc(p.faturalar.fatura_no) : '') + (p.faturalar.durum === 'iptal' ? ' <span class="tag err">iptal</span>' : '') : '<span class="muted">Sayım fazlası</span>'}</td>
              <td>${esc(p.parti_no || '–')}</td>
              <td>${sktHucre(p)}</td>
              <td class="num">${fmtNum(p.miktar)}</td>
              <td class="num"><b>${fmtNum(p.kalan)}</b></td>
              <td class="num">${fmtTLd(p.birim_maliyet)}</td></tr>`).join('') : emptyRow(7, 'Henüz giriş yok')}
          </tbody></table></div>
        <h3 style="margin-top:16px">Hareketler <span class="muted small">(son ${hareketler.length}; parti no ve SKT işlem anındaki haliyle)</span></h3>
        <div class="tbl-wrap"><table class="tbl">
          <thead><tr><th>Tarih</th><th>İşlem</th><th>Açıklama</th><th>Parti / SKT</th><th class="num">Miktar</th><th>Kullanıcı</th></tr></thead>
          <tbody>${hareketler.length ? hareketler.map(h => `
            <tr><td>${fmtDateTime(h.tarih)}</td><td>${HAREKET_TUR[h.tur] || h.tur}</td>
              <td>${h.majistraller ? '#' + h.majistraller.no + ' ' + esc(h.majistraller.ad)
                : h.faturalar ? esc(h.faturalar.tedarikci) + (h.faturalar.fatura_no ? ' · ' + esc(h.faturalar.fatura_no) : '')
                : ''}${h.belge_no ? `<div class="small">İade belgesi: <b>${esc(h.belge_no)}</b>${h.tutar !== null ? ' · ' + fmtTL(h.tutar) : ''}</div>` : ''}${h.aciklama && !h.majistraller ? `<div class="small muted">${esc(h.aciklama)}</div>` : h.majistraller && h.tur === 'majistral_iptal' ? `<div class="small muted">${esc(h.aciklama || '')}</div>` : ''}</td>
              <td>${esc(h.parti_no || '')}${h.skt ? `<div class="small muted">${fmtDate(h.skt)}</div>` : ''}</td>
              <td class="num ${Number(h.miktar) < 0 ? 'txt-err' : 'txt-ok'}">${Number(h.miktar) > 0 ? '+' : ''}${fmtNum(h.miktar)} ${esc(m.birim)}</td>
              <td class="small muted">${esc(h.kullanici || '')}</td></tr>`).join('') : emptyRow(6, 'Hareket yok')}
          </tbody></table></div>`;

      $('#sd-barkod', modal.body).addEventListener('keydown', async e => {
        if (e.key !== 'Enter' || !e.target.value.trim()) return;
        e.preventDefault();
        try {
          const c = barkodCoz(e.target.value);
          if (!c) throw new Error('Barkod okunamadı');
          const icerik = sayiAlan($('#sd-bicerik', modal.body).value, 'Ambalaj içeriği', { bos: null, min: 0.001 });
          await API.barkodBagla(c.kod, m.id, icerik);
          toast('Barkod eklendi'); degisti = true; yenile();
        } catch (err) { toast(err.message, 'err'); }
      });
      modal.body.onclick = async e => {
        const etk = e.target.closest('[data-etiket]')?.dataset.etiket;
        if (etk) return EtiketYazdir.ac(m, etk.replace(/^0(?=\d{13}$)/, ''));
        const bsil = e.target.closest('[data-bsil]')?.dataset.bsil;
        if (bsil) {
          if (!Yetki.kontrol()) return;
          try { await API.barkodSil(bsil); toast('Barkod kaldırıldı'); degisti = true; yenile(); } catch (err) { toast(err.message, 'err'); }
          return;
        }
        const skt = e.target.closest('[data-skt]')?.dataset.skt;
        if (skt) return SktGir.ac(m, partiler.find(p => p.id === skt), () => { degisti = true; yenile(); });
        const a = e.target.closest('[data-a]')?.dataset.a;
        if (!a) return;
        if (a !== 'duzenle' && !Yetki.kontrol()) return;
        try {
          if (a === 'duzenle') MaddeForm.ac(m, () => { degisti = true; yenile(); });
          if (a === 'duzelt') await StokDuzelt.ac(m, () => { degisti = true; yenile(); });
          if (a === 'bolustur') {
            const icerik = sayiAlan($('#sd-bicerik', modal.body).value, 'Ambalaj içeriği', { bos: null, min: 0.001 });
            const kod = await API.barkodOlustur(m.id, icerik);
            degisti = true;
            await yenile();
            toast(`Barkod oluşturuldu: ${kod}`);
            EtiketYazdir.ac(Store.maddeById(m.id) || m, kod);
          }
          if (a === 'birlestir') Birlestir.ac(m, () => { degisti = true; yenile(); });
          if (a === 'aktif') {
            await API.maddeDurum(m.id, !m.aktif);
            degisti = true; toast(m.aktif ? 'Madde pasife alındı' : 'Madde aktifleştirildi'); yenile();
          }
          if (a === 'sil' && await confirmDialog(`<b>${esc(m.ad)}</b> silinsin mi?`, { okLabel: 'Sil', danger: true })) {
            await API.maddeSil(m.id);
            degisti = true; toast('Madde silindi'); modal.close();
          }
        } catch (err) { toast(err.message, 'err'); }
      };
    };

    try { await yenile(); } catch (e) { modal.body.innerHTML = `<div class="empty txt-err">${esc(e.message)}</div>`; }
  }
};

/* Barkod etiketi yazdırma */
const EtiketYazdir = {
  ac(m, kod) {
    openModal({
      title: `Etiket yazdır — ${m.ad}`,
      body: `<div style="max-width:260px;margin:0 auto 12px;text-align:center"><div class="small"><b>${esc(m.ad)}</b></div>${ean13Svg(kod)}</div>
        <div class="form-grid">
          <label>Kaç etiket<input class="in num" id="ey-adet" inputmode="numeric" value="1"></label>
          <label>Kâğıt<select id="ey-boyut">
            <option value="a4">A4 kâğıda (sayfada çok etiket)</option>
            <option value="etiket">Etiket yazıcısı (50 × 30 mm, tek tek)</option></select></label>
        </div>
        <label>Etiket alt yazısı (isteğe bağlı)<input class="in" id="ey-alt" placeholder="Örn. 500 g · SKT 05/2028"></label>`,
      actions: [{ label: 'Kapat', cls: 'ghost' }, { label: 'Yazdır', cls: 'primary', onClick: () => {
        const adet = sayiAlan($('#ey-adet').value, 'Etiket adedi', { min: 1, max: 500, ondalik: 0 });
        const e = { ad: m.ad, kod, alt: $('#ey-alt').value.trim() };
        etiketYazdir(Array.from({ length: adet }, () => e), $('#ey-boyut').value);
        try { localStorage.setItem('etiket_boyut', $('#ey-boyut').value); } catch { /* */ }
      } }]
    });
    try { const b = localStorage.getItem('etiket_boyut'); if (b) $('#ey-boyut').value = b; } catch { /* */ }
  }
};

/* Aynı malzeme için açılmış başka bir maddeyi bu maddeye birleştirme (yönetici) */
const Birlestir = {
  ac(hedef, onSaved) {
    const adaylar = Store.maddeler.filter(x => x.id !== hedef.id && x.birim === hedef.birim)
      .sort((a, b) => a.ad.localeCompare(b.ad, 'tr'));
    if (!adaylar.length) return toast(`Birimi ${hedef.birim} olan başka madde yok`, 'err');
    openModal({
      title: `Birleştir → ${hedef.ad}`,
      body: `<p>Seçtiğiniz maddenin <b>tüm partileri, stok hareketleri, faturalardaki ve majistrallerdeki kayıtları, şablon satırları ve barkodları</b>
          <b>${esc(hedef.ad)}</b> maddesine taşınır; seçilen madde silinir. Stok miktarları toplanır. Geri alınamaz.</p>
        <label>Buna katılacak (silinecek) madde<select id="bl-kaynak"><option value="">— Seçin —</option>
          ${adaylar.map(x => `<option value="${x.id}">${esc(x.ad)} · ${fmtNum(x.stok)} ${esc(x.birim)}${x.aktif ? '' : ' (pasif)'}</option>`).join('')}</select></label>
        <p class="hint">Yalnızca aynı birimdeki (${esc(hedef.birim)}) maddeler listelenir. Hangi adın kalacağını seçmek için doğru adlı maddenin detayından birleştirin.</p>`,
      actions: [{ label: 'Vazgeç', cls: 'ghost' }, { label: 'Birleştir', cls: 'danger', onClick: async () => {
        const id = $('#bl-kaynak').value;
        if (!id) throw new Error('Birleştirilecek maddeyi seçin');
        const k = Store.maddeById(id);
        if (!await confirmDialog(`<b>${esc(k.ad)}</b> maddesi <b>${esc(hedef.ad)}</b> içine katılıp silinecek. Emin misiniz?`, { okLabel: 'Birleştir', danger: true })) return false;
        await API.maddeBirlestir(id, hedef.id);
        toast(`"${k.ad}" → "${hedef.ad}" birleştirildi`);
        onSaved();
      } }]
    });
  }
};

/* SKT'si girilmemiş partiye SKT girme (yönetici) */
const SktGir = {
  ac(m, p, onSaved) {
    if (!p || !Yetki.kontrol()) return;
    openModal({
      title: `SKT gir — ${m.ad}`,
      body: `<p>${p.faturalar ? esc(p.faturalar.tedarikci) + (p.faturalar.fatura_no ? ' · ' + esc(p.faturalar.fatura_no) : '') : 'Sayım fazlası'} partisi,
          kalan ${fmtNum(p.kalan)} ${esc(m.birim)}. Ambalajın üzerindeki SKT'yi girin.</p>
        <div class="form-grid"><label>SKT *<input class="in" type="date" id="sg-skt"></label>
          <label>Parti no<input class="in" id="sg-pno" value="${esc(p.parti_no || '')}"></label></div>`,
      actions: [{ label: 'Vazgeç', cls: 'ghost' }, { label: 'Kaydet', cls: 'primary', onClick: async () => {
        const skt = $('#sg-skt').value;
        if (!skt) throw new Error('SKT girin');
        await API.partiSktBelirle(p.id, skt, $('#sg-pno').value.trim());
        toast('SKT kaydedildi');
        onSaved();
      } }]
    });
  }
};

/* Stok işlemleri (yönetici): fire, imha, tedarikçiye iade, sayım */
const STOK_ISLEM = {
  fire: 'Fire / kırılma / dökülme',
  imha: 'İmha (SKT geçti, bozuldu)',
  iade: 'Tedarikçiye iade',
  sayim: 'Sayım (parti parti sayılan miktar)'
};
const StokDuzelt = {
  async ac(m, onSaved) {
    // Sayım karşılaştırması için: önce son hareket numarası, sonra güncel partiler.
    // Kayıt anında arada hareket olduysa sunucu sayımı reddeder.
    const surum = await API.sonHareket(m.id);
    const partiler = await API.partiler(m.id);
    const acik = partiler.filter(p => Number(p.kalan) > 0);
    const iadelik = acik.filter(p => p.faturalar && p.faturalar.durum === 'aktif');
    const pEtiket = p => `${p.faturalar ? esc(p.faturalar.tedarikci) + (p.faturalar.fatura_no ? ' ' + esc(p.faturalar.fatura_no) : '') : 'Sayım fazlası'} · ${esc(p.parti_no || 'partisiz')} · SKT ${fmtDate(p.skt)} · kalan ${fmtNum(p.kalan)}`;
    openModal({
      title: `Stok işlemi — ${m.ad}`,
      wide: true,
      body: `
        <label>İşlem<select id="sd-tur">
          ${Object.entries(STOK_ISLEM).map(([k, v]) => `<option value="${k}">${v}</option>`).join('')}
        </select></label>
        <div id="sd-dus">
          <div class="form-grid">
            <label>Düşülecek miktar (${esc(m.birim)}) *<input class="in num" id="sd-miktar" inputmode="decimal"></label>
            <label><span id="sd-parti-lbl">Hangi partiden</span><select id="sd-parti"></select></label>
          </div>
          <div class="form-grid hidden" id="sd-iade">
            <label>İade belgesi no (iade faturası / irsaliye) *<input class="in" id="sd-belge"></label>
            <label>İade tutarı (TL, KDV dahil)<input class="in num" id="sd-tutar" inputmode="decimal"></label>
          </div>
        </div>
        <div id="sd-say" class="hidden">
          <p class="hint">Her partiyi ayrı sayın ve bulunan miktarı yazın. Sayım ekranı açıkken bu maddede başka işlem (fatura, majistral) yapılırsa sayım reddedilir; yeniden sayılır.</p>
          <table class="tbl"><thead><tr><th>Parti</th><th class="num">Sistemde</th><th>Sayılan (${esc(m.birim)}) *</th></tr></thead>
            <tbody>${acik.map(p => `<tr><td class="small">${pEtiket(p)}</td><td class="num">${fmtNum(p.kalan)}</td>
              <td><input class="in num" data-sayim="${p.id}" inputmode="decimal"></td></tr>`).join('') || emptyRow(3, 'Stokta parti yok')}</tbody></table>
          ${acik.length ? '<button class="btn sm ghost" id="sd-ayni" type="button">Boş olanları sistemdekiyle aynı say</button>' : ''}
          <h4 style="margin:12px 0 4px">Partisi belli olmayan fazla stok (varsa)</h4>
          <div class="form-grid cols-3">
            <label>Miktar (${esc(m.birim)})<input class="in num" id="sd-fazla" inputmode="decimal"></label>
            <label>Parti no<input class="in" id="sd-pno"></label>
            <label>SKT ${m.skt_gerekli ? '*' : ''}<input class="in" type="date" id="sd-skt"></label>
          </div>
        </div>
        <label>Açıklama <span id="sd-zorunlu">*</span><input class="in" id="sd-aciklama" placeholder="Örn. Şişe kırıldı / SKT geçti / Depoya iade"></label>`,
      actions: [
        { label: 'Vazgeç', cls: 'ghost' },
        {
          label: 'Kaydet', cls: 'primary', onClick: async () => {
            const tur = $('#sd-tur').value;
            const aciklama = $('#sd-aciklama').value.trim();
            const p = { madde_id: m.id, tur, aciklama };
            if (tur === 'sayim') {
              p.surum = surum;
              p.partiler = $$('[data-sayim]').map(i => {
                const pa = acik.find(x => x.id === i.dataset.sayim);
                return { parti_id: pa.id, sayilan: sayiAlan(i.value, `${pa.parti_no || 'Partisiz'} (SKT ${fmtDate(pa.skt)}) sayılan`, { min: 0 }), _kalan: Number(pa.kalan), _ad: pEtiket(pa) };
              });
              const fazla = sayiAlan($('#sd-fazla').value, 'Fazla miktar', { bos: 0, min: 0 });
              if (fazla > 0) {
                p.fazla = { miktar: fazla, parti_no: $('#sd-pno').value.trim(), skt: $('#sd-skt').value || null };
                if (m.skt_gerekli && !p.fazla.skt) throw new Error('Fazla stok için SKT girin');
              }
              const farklar = p.partiler.filter(x => r3(x.sayilan - x._kalan) !== 0);
              if (!farklar.length && !p.fazla) { toast('Fark yok, stok zaten doğru.'); return; }
              const ozet = farklar.map(x => `• ${x._ad}: <b>${x.sayilan - x._kalan > 0 ? '+' : ''}${fmtNum(r3(x.sayilan - x._kalan))} ${esc(m.birim)}</b>`).join('<br>') +
                (p.fazla ? `<br>• Yeni parti (kayıtsız fazla): <b>+${fmtNum(fazla)} ${esc(m.birim)}</b>` : '');
              if (!await confirmDialog(`Şu sayım farkları işlenecek:<br>${ozet}<br><br>Onaylıyor musunuz?`, { okLabel: 'İşle' })) return false;
              p.partiler = p.partiler.map(({ parti_id, sayilan }) => ({ parti_id, sayilan }));
            } else {
              p.miktar = sayiAlan($('#sd-miktar').value, 'Miktar', { min: 0.001 });
              p.parti_id = $('#sd-parti').value || null;
              if (!aciklama) throw new Error('Açıklama yazın');
              if (tur === 'iade') {
                if (!p.parti_id) throw new Error('İade edilen partiyi (faturayı) seçin');
                p.belge_no = $('#sd-belge').value.trim();
                if (!p.belge_no) throw new Error('İade belgesi numarasını yazın');
                p.tutar = sayiAlan($('#sd-tutar').value, 'İade tutarı', { bos: null, min: 0, ondalik: 2 });
              }
            }
            try {
              const sonuc = await API.stokIslem(p);
              toast(sonuc || 'Stok güncellendi');
              if (onSaved) onSaved();
            } catch (err) {
              if (err.kod === 'SAYIM') { toast(err.message, 'err'); if (onSaved) onSaved(); return; }
              throw err;
            }
          }
        }
      ]
    });
    const turDegisti = () => {
      const tur = $('#sd-tur').value, say = tur === 'sayim', iade = tur === 'iade';
      $('#sd-dus').classList.toggle('hidden', say);
      $('#sd-say').classList.toggle('hidden', !say);
      $('#sd-iade').classList.toggle('hidden', !iade);
      $('#sd-zorunlu').textContent = say ? '(isteğe bağlı)' : '*';
      $('#sd-parti-lbl').textContent = iade ? 'İade edilen parti (fatura) *' : 'Hangi partiden';
      $('#sd-parti').innerHTML = iade
        ? '<option value="">— Parti seçin —</option>' + iadelik.map(x => `<option value="${x.id}">${pEtiket(x)}</option>`).join('')
        : '<option value="">Otomatik (SKT\'si en yakın / geçmiş olandan başla)</option>' + acik.map(x => `<option value="${x.id}">${pEtiket(x)}</option>`).join('');
    };
    $('#sd-tur').onchange = turDegisti;
    turDegisti();
    const ayni = $('#sd-ayni');
    if (ayni) ayni.onclick = () => $$('[data-sayim]').forEach(i => {
      if (!i.value.trim()) i.value = numIn(acik.find(x => x.id === i.dataset.sayim).kalan);
    });
  }
};

/* Görünen stok listesini Excel'in açtığı CSV olarak indir (Türkçe Excel: ; ayraç, virgüllü sayı) */
function stokCsv(list) {
  if (!list.length) return toast('Aktarılacak madde yok', 'err');
  const sayi = (n, d = 3) => numIn(Number(n) || 0, d);
  const hucre = (v, i) => csvHucre(v, i <= 1 || i === 7 || i === 9);   // metin sütunları formüle karşı korunur
  const satirlar = [
    ['Madde', 'Birim', 'Stok', 'Kullanılabilir (SKT geçerli)', 'SKT geçmiş', 'Son alış birim maliyeti (TL)', 'Stok değeri (TL)', 'En yakın SKT', 'Kritik seviye', 'Durum'],
    ...list.map(m => [m.ad, m.birim, sayi(m.stok), sayi(m.gecerli_stok), sayi(m.skt_gecmis_stok), sayi(m.son_alis_fiyati, 4),
      sayi(m.stok_degeri, 2), m.en_yakin_skt ? fmtDate(m.en_yakin_skt) : '', sayi(m.kritik_stok),
      !m.aktif ? 'Pasif' : Number(m.stok) <= 0 ? 'Stokta yok' : m.kritik ? 'Kritik' : 'Var'])
  ];
  dosyaIndir(`stok-${todayStr()}.csv`, '\ufeff' + satirlar.map(r => r.map((v, i) => hucre(v, i)).join(';')).join('\r\n'), 'text/csv;charset=utf-8');
}
