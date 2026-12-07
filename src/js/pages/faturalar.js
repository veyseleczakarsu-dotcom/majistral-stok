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
        <div class="muted small" id="f-ozet" style="margin-left:auto"></div>
      </div>
      <div class="card" style="padding:0"><div class="tbl-wrap"><table class="tbl">
        <thead><tr><th>Tarih</th><th>Fatura no</th><th>Tedarikçi</th><th class="num">Kalem</th>
          <th class="num">Toplam (KDV dahil)</th><th>Giren</th></tr></thead>
        <tbody id="f-body"></tbody></table></div></div>`;

    const ciz = () => {
      const a = lower($('#f-ara', el).value), bas = $('#f-bas', el).value, bit = $('#f-bit', el).value;
      const s = list.filter(f =>
        (!a || lower(f.tedarikci).includes(a) || lower(f.fatura_no).includes(a)) &&
        (!bas || f.tarih >= bas) && (!bit || f.tarih <= bit));
      $('#f-ozet', el).textContent = `${s.length} fatura · Toplam ${fmtTL(s.reduce((t, f) => t + Number(f.toplam_tutar), 0))}`;
      $('#f-body', el).innerHTML = s.length ? s.map(f => `
        <tr class="click" data-id="${f.id}"><td>${fmtDate(f.tarih)}</td><td>${esc(f.fatura_no || '–')}</td>
          <td><b>${esc(f.tedarikci)}</b>${f.aciklama ? `<div class="small muted">${esc(f.aciklama)}</div>` : ''}</td>
          <td class="num">${f.partiler?.[0]?.count ?? ''}</td><td class="num">${fmtTL(f.toplam_tutar)}</td>
          <td class="small muted">${esc(f.kullanici || '')}</td></tr>`).join('')
        : emptyRow(6, list.length ? 'Uyan fatura yok' : 'Henüz fatura girilmedi');
    };
    ['#f-ara', '#f-bas', '#f-bit'].forEach(s => { $(s, el).oninput = ciz; });
    $('#f-body', el).onclick = e => {
      const tr = e.target.closest('[data-id]');
      if (tr) FaturaDetay.ac(tr.dataset.id, () => App.go('faturalar'));
    };
    ciz();
  }
};

const FaturaDetay = {
  async ac(id, onDeleted) {
    const modal = openModal({ title: 'Fatura', body: '<div class="loading">Yükleniyor…</div>', wide: true });
    try {
      const f = await API.fatura(id);
      const kullanilmis = f.partiler.some(p => Number(p.kalan) !== Number(p.miktar));
      $('.modal-head h2', modal.el).textContent = `${f.tedarikci}${f.fatura_no ? ' · ' + f.fatura_no : ''}`;
      modal.body.innerHTML = `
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
              <td class="num">${fmtNum(p.ambalaj_adedi)} × ${fmtNum(p.ambalaj_icerik)} ${esc(p.maddeler.birim)}</td>
              <td class="num">${fmtTLd(p.ambalaj_fiyat)}</td><td class="num">${fmtPct(p.iskonto_orani)}</td>
              <td class="num">${fmtPct(p.kdv_orani)}</td>
              <td class="num">${fmtNum(p.miktar)} ${esc(p.maddeler.birim)}</td><td class="num">${fmtNum(p.kalan)}</td>
              <td class="num">${fmtTLd(p.birim_maliyet)}</td><td class="num">${fmtTL(p.satir_tutari)}</td></tr>`).join('')}
          </tbody></table></div>
        ${kullanilmis ? '<p class="hint">Bu faturadaki ürünlerden kullanıldığı için fatura silinemez.</p>'
          : !Yetki.yonetici() ? '<p class="hint">Faturayı yalnızca yönetici silebilir.</p>' : ''}`;

      const foot = $('.modal-foot', modal.el);
      if (!kullanilmis && Yetki.yonetici()) {
        const b = document.createElement('button');
        b.className = 'btn danger';
        b.textContent = 'Faturayı sil';
        b.onclick = async () => {
          if (!await confirmDialog('Fatura ve stoğa eklediği tüm miktarlar silinecek. Emin misiniz?', { okLabel: 'Sil', danger: true })) return;
          try {
            await API.faturaSil(id);
            toast('Fatura silindi');
            modal.close();
            if (onDeleted) onDeleted();
          } catch (e) { toast(e.message, 'err'); }
        };
        foot.appendChild(b);
      }
    } catch (e) {
      modal.body.innerHTML = `<div class="empty txt-err">${esc(e.message)}</div>`;
    }
  }
};

/* ------------------------- YENİ FATURA ------------------------- */
Pages.faturaYeni = {
  title: 'Yeni Alış Faturası',
  nav: 'faturalar',
  async render(el) {
    await Store.maddeleriYukle();
    Store.tedarikcileriYukle();
    const kdvVars = parseNum(Store.ayarlar.kdv_orani);
    let kirli = false;
    App.isDirty = () => kirli;
    App.guard = async () => !kirli || confirmDialog('Kaydedilmemiş fatura bilgileri kaybolacak. Çıkmak istiyor musunuz?', { okLabel: 'Çık', danger: true });

    el.innerHTML = `
      <div class="card">
        <div class="form-grid cols-4">
          <label>Tedarikçi *<input class="in" id="fy-ted" list="dl-tedarikciler" placeholder="Depo / firma adı"></label>
          <label>Fatura no<input class="in" id="fy-no"></label>
          <label>Fatura tarihi *<input class="in" type="date" id="fy-tarih" value="${todayStr()}"></label>
          <label>Açıklama<input class="in" id="fy-aciklama"></label>
        </div>
      </div>
      <div class="card">
        <h3>Kalemler</h3>
        <p class="hint">Faturadaki her satırı girin. <b>Ambalaj içeriği</b>: bir kutu/şişede kaç g, ml veya adet olduğu (ör. 500 g'lık 2 kavanoz → adet 2, içerik 500).
          <b>Ambalaj fiyatı</b>: bir ambalajın KDV hariç fiyatı. Listede olmayan bir madde yazarsanız birimini seçip yeni madde olarak eklenir.</p>
        <div class="tbl-wrap"><table class="tbl kalem-tbl fatura-tbl">
          <thead><tr><th>Madde</th><th>Birim</th><th>Ambalaj adedi</th><th>Ambalaj içeriği</th><th>Ambalaj fiyatı (KDV hariç)</th>
            <th>İsk. %</th><th>KDV %</th><th>Parti no</th><th>SKT</th>
            <th class="num">Stoğa giren</th><th class="num">Birim maliyet</th><th class="num">Tutar</th><th></th></tr></thead>
          <tbody id="fy-body"></tbody>
          <tfoot><tr><td colspan="13" style="border:0;padding-top:8px"><button class="btn ghost sm" id="fy-ekle">+ Satır ekle</button></td></tr></tfoot>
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

    const oku = tr => {
      const v = f => $(`[data-f=${f}]`, tr).value;
      const ad = v('ad').trim();
      return {
        tr, ad, madde: Store.maddeBul(ad),
        yeniBirim: $('[data-f=birim]', tr)?.value,
        adet: parseNum(v('adet')), icerik: parseNum(v('icerik')), fiyat: parseNum(v('fiyat')),
        isk: parseNum(v('isk')) || 0, kdv: parseNum(v('kdv')) || 0,
        parti: v('parti').trim(), skt: v('skt')
      };
    };

    const hesapla = () => {
      let net = 0, kdv = 0;
      $$('tr', tbody).forEach(tr => {
        const r = oku(tr);
        const birimTd = $('[data-c=birim]', tr);
        if (!r.ad) birimTd.innerHTML = '';
        else if (r.madde) birimTd.innerHTML = `<b>${esc(r.madde.birim)}</b>`;
        else if (!$('[data-f=birim]', birimTd)) {
          birimTd.innerHTML = `<span class="tag warn">Yeni</span><select data-f="birim" style="margin-top:4px;width:70px">
            ${BIRIMLER.map(b => `<option>${b}</option>`).join('')}</select>`;
        }
        const birim = r.madde ? r.madde.birim : (r.yeniBirim || $('[data-f=birim]', tr)?.value || '');
        const ok = r.adet > 0 && r.icerik > 0 && r.fiyat >= 0;
        if (ok) {
          const n = r.adet * r.fiyat * (1 - r.isk / 100);
          const k = n * r.kdv / 100;
          const miktar = r.adet * r.icerik;
          net += n; kdv += k;
          $('[data-c=miktar]', tr).textContent = `${fmtNum(miktar)} ${birim}`;
          $('[data-c=bm]', tr).textContent = fmtTLd((n + k) / miktar);
          $('[data-c=tutar]', tr).textContent = fmtTL(n + k);
        } else {
          ['miktar', 'bm', 'tutar'].forEach(c => { $(`[data-c=${c}]`, tr).textContent = ''; });
        }
      });
      $('#fy-toplam', el).innerHTML = `Ara toplam (iskontolu, KDV hariç): <b>${fmtTL(net)}</b> &nbsp;·&nbsp; KDV: <b>${fmtTL(kdv)}</b>
        &nbsp;·&nbsp; <span style="color:var(--text);font-size:16px">Genel toplam: <b>${fmtTL(net + kdv)}</b></span>`;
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

    $('#fy-kaydet', el).onclick = async e => {
      const btn = e.currentTarget;
      try {
        const tedarikci = $('#fy-ted', el).value.trim();
        const tarih = $('#fy-tarih', el).value;
        if (!tedarikci) throw new Error('Tedarikçiyi girin');
        if (!tarih) throw new Error('Fatura tarihini girin');
        const rows = $$('tr', tbody).map(oku).filter(r => r.ad);
        if (!rows.length) throw new Error('En az bir kalem girin');
        rows.forEach((r, i) => {
          const n = `${i + 1}. satır (${r.ad})`;
          if (!(r.adet > 0)) throw new Error(`${n}: ambalaj adedi girin`);
          if (!(r.icerik > 0)) throw new Error(`${n}: ambalaj içeriği girin`);
          if (isNaN(r.fiyat) || r.fiyat < 0) throw new Error(`${n}: ambalaj fiyatı girin`);
          if (r.isk < 0 || r.isk > 100) throw new Error(`${n}: iskonto 0–100 arası olmalı`);
          if (r.madde && !r.madde.aktif) throw new Error(`${n}: madde pasif durumda`);
        });

        const yeniler = [...new Map(rows.filter(r => !r.madde).map(r => [lower(r.ad), r])).values()];
        const mesaj = `<b>${esc(tedarikci)}</b> faturası (${rows.length} kalem) kaydedilecek ve stoğa eklenecek.` +
          (yeniler.length ? `<br><br>Şu maddeler yeni olarak oluşturulacak:<br>${yeniler.map(r => `• ${esc(r.ad)} (${esc(r.yeniBirim)})`).join('<br>')}` : '');
        if (!await confirmDialog(mesaj, { okLabel: 'Kaydet' })) return;

        btn.disabled = true;
        for (const r of yeniler) await API.maddeEkle({ ad: r.ad, birim: r.yeniBirim || 'g' });
        if (yeniler.length) await Store.maddeleriYukle();

        await API.faturaKaydet({
          tedarikci, tarih,
          fatura_no: $('#fy-no', el).value.trim(),
          aciklama: $('#fy-aciklama', el).value.trim(),
          kalemler: rows.map(r => ({
            madde_id: Store.maddeBul(r.ad).id,
            ambalaj_adedi: r.adet, ambalaj_icerik: r.icerik, ambalaj_fiyat: r.fiyat,
            iskonto_orani: r.isk, kdv_orani: r.kdv,
            parti_no: r.parti, skt: r.skt || null
          }))
        });
        kirli = false;
        toast('Fatura kaydedildi, stoklar güncellendi');
        Store.tedarikcileriYukle();
        App.go('faturalar');
      } catch (err) {
        toast(err.message, 'err');
      } finally {
        btn.disabled = false;
      }
    };
    $('#fy-ted', el).focus();
  }
};
