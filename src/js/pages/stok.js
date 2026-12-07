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
        <label>Ara<input class="in" id="s-ara" placeholder="Madde adı…"></label>
        <label>Göster<select id="s-filtre">
          <option value="aktif">Aktif maddeler</option>
          <option value="stokta">Stokta olanlar</option>
          <option value="kritik">Kritik seviyedekiler</option>
          <option value="skt">SKT'si yaklaşan / geçmiş</option>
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
      const f = filtre.value;
      const list = Store.maddeler.filter(m => {
        if (a && !lower(m.ad).includes(a)) return false;
        const stok = Number(m.stok);
        switch (f) {
          case 'aktif': return m.aktif;
          case 'stokta': return m.aktif && stok > 0;
          case 'kritik': return m.aktif && m.kritik;
          case 'skt': return m.aktif && stok > 0 && m.en_yakin_skt && daysUntil(m.en_yakin_skt) <= gun;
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
        const gecmis = Number(m.skt_gecmis_stok) > 0 ? `<div class="small txt-err">${fmtNum(m.skt_gecmis_stok)} ${esc(m.birim)} SKT geçmiş</div>` : '';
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
    const m = madde || { ad, birim: 'g', kritik_stok: 0, notlar: '', aktif: true };
    const birimKilit = madde && (Number(madde.stok) > 0 || Number(madde.son_alis_fiyati) > 0);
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
        <label>Notlar<textarea id="mf-not" rows="2">${esc(m.notlar || '')}</textarea></label>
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
              notlar: $('#mf-not').value.trim() || null
            };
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
  }
};

/* Madde detayı: partiler, hareketler, düzeltme */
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
      $('.modal-head h2', modal.el).textContent = m.ad;
      modal.body.innerHTML = `
        <div class="info-grid">
          <div><div class="lbl">Toplam stok</div><div class="val">${fmtNum(m.stok)} ${esc(m.birim)}</div></div>
          <div><div class="lbl">Kullanılabilir (SKT geçerli)</div><div class="val">${fmtNum(m.gecerli_stok)} ${esc(m.birim)}</div></div>
          <div><div class="lbl">Son alış birim maliyeti</div><div class="val">${Number(m.son_alis_fiyati) ? fmtTLd(m.son_alis_fiyati) + ' / ' + esc(m.birim) : '–'}</div>
            <div class="small muted">${m.son_alis_tarihi ? fmtDate(m.son_alis_tarihi) + ' · ' + esc(m.son_tedarikci) : ''}</div></div>
          <div><div class="lbl">Stok değeri</div><div class="val">${fmtTL(m.stok_degeri)}</div></div>
          <div><div class="lbl">Kritik seviye</div><div class="val">${Number(m.kritik_stok) ? fmtNum(m.kritik_stok) + ' ' + esc(m.birim) : '–'}</div></div>
          <div><div class="lbl">En yakın SKT</div><div class="val">${Number(m.stok) > 0 ? sktTag(m.en_yakin_skt, gun) : '–'}</div></div>
          <div><div class="lbl">Durum</div><div class="val">${m.aktif ? 'Aktif' : 'Pasif'}</div></div>
          <div><div class="lbl">Not</div><div class="val small">${esc(m.notlar || '–')}</div></div>
        </div>
        <div class="actions" style="margin-bottom:16px">
          <button class="btn" data-a="duzenle">Düzenle</button>
          <button class="btn" data-a="duzelt" ${Yetki.attr()}>Stok işlemi (fire / imha / iade / sayım)</button>
          <button class="btn ${m.aktif ? 'danger' : ''}" data-a="aktif" ${Yetki.attr()}>${m.aktif ? 'Pasife al' : 'Aktifleştir'}</button>
          ${!partiler.length ? `<button class="btn danger" data-a="sil" ${Yetki.attr()}>Sil</button>` : ''}
        </div>
        <h3>Partiler</h3>
        <div class="tbl-wrap"><table class="tbl">
          <thead><tr><th>Giriş</th><th>Kaynak</th><th>Parti no</th><th>SKT</th><th class="num">Giren</th><th class="num">Kalan</th><th class="num">Birim maliyet</th></tr></thead>
          <tbody>${partiler.length ? partiler.map(p => `
            <tr class="${Number(p.kalan) <= 0 ? 'muted' : ''}">
              <td>${fmtDate(p.giris_tarihi)}</td>
              <td>${p.faturalar ? esc(p.faturalar.tedarikci) + (p.faturalar.fatura_no ? ' · ' + esc(p.faturalar.fatura_no) : '') + (p.faturalar.durum === 'iptal' ? ' <span class="tag err">iptal</span>' : '') : '<span class="muted">Sayım fazlası</span>'}</td>
              <td>${esc(p.parti_no || '–')}</td>
              <td>${Number(p.kalan) > 0 ? sktTag(p.skt, gun) : fmtDate(p.skt)}</td>
              <td class="num">${fmtNum(p.miktar)}</td>
              <td class="num"><b>${fmtNum(p.kalan)}</b></td>
              <td class="num">${fmtTLd(p.birim_maliyet)}</td></tr>`).join('') : emptyRow(7, 'Henüz giriş yok')}
          </tbody></table></div>
        <h3 style="margin-top:16px">Hareketler <span class="muted small">(son ${hareketler.length})</span></h3>
        <div class="tbl-wrap"><table class="tbl">
          <thead><tr><th>Tarih</th><th>İşlem</th><th>Açıklama</th><th>Parti</th><th class="num">Miktar</th><th>Kullanıcı</th></tr></thead>
          <tbody>${hareketler.length ? hareketler.map(h => `
            <tr><td>${fmtDateTime(h.tarih)}</td><td>${HAREKET_TUR[h.tur] || h.tur}</td>
              <td>${h.majistraller ? '#' + h.majistraller.no + ' ' + esc(h.majistraller.ad)
                : h.faturalar ? esc(h.faturalar.tedarikci) + (h.faturalar.fatura_no ? ' · ' + esc(h.faturalar.fatura_no) : '')
                : ''}${h.aciklama && !h.majistraller ? `<div class="small muted">${esc(h.aciklama)}</div>` : h.majistraller && h.tur === 'majistral_iptal' ? `<div class="small muted">${esc(h.aciklama || '')}</div>` : ''}</td>
              <td>${esc(h.partiler?.parti_no || '')}</td>
              <td class="num ${Number(h.miktar) < 0 ? 'txt-err' : 'txt-ok'}">${Number(h.miktar) > 0 ? '+' : ''}${fmtNum(h.miktar)} ${esc(m.birim)}</td>
              <td class="small muted">${esc(h.kullanici || '')}</td></tr>`).join('') : emptyRow(6, 'Hareket yok')}
          </tbody></table></div>`;

      modal.body.onclick = async e => {
        const a = e.target.closest('[data-a]')?.dataset.a;
        if (!a) return;
        if (a !== 'duzenle' && !Yetki.kontrol()) return;
        try {
          if (a === 'duzenle') MaddeForm.ac(m, () => { degisti = true; yenile(); });
          if (a === 'duzelt') StokDuzelt.ac(m, partiler, () => { degisti = true; yenile(); });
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

/* Stok işlemleri (yönetici): fire, imha, tedarikçiye iade, sayım */
const STOK_ISLEM = {
  fire: 'Fire / kırılma / dökülme',
  imha: 'İmha (SKT geçti, bozuldu)',
  iade: 'Tedarikçiye iade',
  sayim: 'Sayım (sayılan miktarı girin)'
};
const StokDuzelt = {
  ac(m, partiler, onSaved) {
    const acik = partiler.filter(p => Number(p.kalan) > 0);
    openModal({
      title: `Stok işlemi — ${m.ad}`,
      body: `
        <label>İşlem<select id="sd-tur">
          ${Object.entries(STOK_ISLEM).map(([k, v]) => `<option value="${k}">${v}</option>`).join('')}
        </select></label>
        <div class="form-grid">
          <label id="sd-miktar-l">Düşülecek miktar (${esc(m.birim)}) *<input class="in num" id="sd-miktar" inputmode="decimal"></label>
          <label id="sd-parti-l">Hangi partiden<select id="sd-parti">
            <option value="">Otomatik (SKT'si en yakın / geçmiş olandan başla)</option>
            ${acik.map(p => `<option value="${p.id}">${esc(p.parti_no || 'Partisiz')} · SKT ${fmtDate(p.skt)} · kalan ${fmtNum(p.kalan)}</option>`).join('')}
          </select></label>
          <label id="sd-say-l" class="hidden">Sayılan miktar (${esc(m.birim)}) *<input class="in num" id="sd-sayilan" inputmode="decimal"></label>
          <label id="sd-pno-l" class="hidden">Fazla çıkarsa parti no<input class="in" id="sd-pno"></label>
          <label id="sd-skt-l" class="hidden">Fazla çıkarsa SKT<input class="in" type="date" id="sd-skt"></label>
        </div>
        <label>Açıklama <span id="sd-zorunlu">*</span><input class="in" id="sd-aciklama" placeholder="Örn. Şişe kırıldı / SKT geçti / Depoya iade"></label>
        <p class="hint">Sistemdeki toplam stok: <b>${fmtNum(m.stok)} ${esc(m.birim)}</b>.
          Sayımda fark otomatik hesaplanır; eksikse SKT'si geçmiş/en yakın partiden düşülür, fazlaysa son alış fiyatıyla yeni parti açılır.</p>`,
      actions: [
        { label: 'Vazgeç', cls: 'ghost' },
        {
          label: 'Kaydet', cls: 'primary', onClick: async () => {
            const tur = $('#sd-tur').value;
            const aciklama = $('#sd-aciklama').value.trim();
            const p = { madde_id: m.id, tur, aciklama };
            if (tur === 'sayim') {
              p.sayilan = sayiAlan($('#sd-sayilan').value, 'Sayılan miktar', { min: 0 });
              p.parti_no = $('#sd-pno').value.trim();
              p.skt = $('#sd-skt').value || null;
              const fark = r3(p.sayilan - Number(m.stok));
              if (fark === 0) { toast('Fark yok, stok zaten doğru.'); return; }
              if (!await confirmDialog(`Sistemde ${fmtNum(m.stok)}, sayılan ${fmtNum(p.sayilan)} ${esc(m.birim)}.<br>Fark: <b>${fark > 0 ? '+' : ''}${fmtNum(fark)} ${esc(m.birim)}</b> işlenecek. Onaylıyor musunuz?`, { okLabel: 'İşle' })) return false;
            } else {
              p.miktar = sayiAlan($('#sd-miktar').value, 'Miktar', { min: 0.001 });
              p.parti_id = $('#sd-parti').value || null;
              if (!aciklama) throw new Error('Açıklama yazın');
            }
            const sonuc = await API.stokIslem(p);
            toast(sonuc || 'Stok güncellendi');
            if (onSaved) onSaved();
          }
        }
      ]
    });
    $('#sd-tur').onchange = e => {
      const say = e.target.value === 'sayim';
      ['#sd-miktar-l', '#sd-parti-l'].forEach(s => $(s).classList.toggle('hidden', say));
      ['#sd-say-l', '#sd-pno-l', '#sd-skt-l'].forEach(s => $(s).classList.toggle('hidden', !say));
      $('#sd-zorunlu').textContent = say ? '(isteğe bağlı)' : '*';
    };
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
