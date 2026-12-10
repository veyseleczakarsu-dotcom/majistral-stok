'use strict';
/**
 * Madde + miktar satırlarından oluşan tablo (majistral ve şablon ekranlarında).
 * Her satırda son alış fiyatına göre tutar, istenirse kullanılabilir stok gösterilir.
 * onChange({ toplam, hatalar }) her değişiklikte çağrılır.
 */
function KalemEditor({ rows = [], onChange = () => {}, stokKontrol = true } = {}) {
  const wrap = document.createElement('div');
  wrap.innerHTML = `
    <div class="tbl-wrap"><table class="tbl kalem-tbl">
      <thead><tr>
        <th style="width:36%">Madde</th><th style="width:120px">Miktar</th><th>Birim</th>
        ${stokKontrol ? '<th class="num">Kullanılabilir stok</th>' : ''}
        <th class="num">Birim maliyet</th><th class="num">Tutar</th><th></th>
      </tr></thead>
      <tbody></tbody>
    </table></div>
    <button type="button" class="btn ghost sm" data-add style="margin-top:8px">+ Satır ekle</button>`;
  const tbody = $('tbody', wrap);

  function addRow(r = {}) {
    const m = r.madde_id ? Store.maddeById(r.madde_id) : null;
    const ad = m ? m.ad : (r.ad || '');
    const tr = document.createElement('tr');
    tr.innerHTML = `
      <td><input class="in" list="dl-maddeler" data-f="ad" placeholder="Madde adı yazın…" value="${esc(ad)}"></td>
      <td><input class="in num" data-f="miktar" inputmode="decimal" value="${esc(numIn(r.miktar))}"></td>
      <td data-c="birim"></td>
      ${stokKontrol ? '<td class="num" data-c="stok"></td>' : ''}
      <td class="num" data-c="bf"></td>
      <td class="num" data-c="tutar"></td>
      <td><button type="button" class="icon-btn" data-del title="Satırı sil">×</button></td>`;
    tbody.appendChild(tr);
    return tr;
  }

  function readRows() {
    return $$('tr', tbody).map(tr => {
      const ad = $('[data-f=ad]', tr).value;
      const ham = $('[data-f=miktar]', tr).value;
      return { tr, ad, madde: Store.maddeBul(ad), miktar: parseNum(ham), belirsiz: sayiBelirsiz(ham), ham };
    });
  }

  function update() {
    let toplam = 0;
    const hatalar = [];
    const kullanilan = {}; // aynı madde birden fazla satırdaysa toplamını kontrol et

    readRows().forEach(({ tr, ad, madde, miktar, belirsiz, ham }) => {
      const set = (c, h) => { const x = $(`[data-c=${c}]`, tr); if (x) x.innerHTML = h; };
      tr.classList.remove('row-err');
      if (!ad.trim()) { ['birim', 'stok', 'bf', 'tutar'].forEach(c => set(c, '')); return; }

      if (!madde) {
        set('birim', '<span class="tag err">Bulunamadı</span>');
        ['stok', 'bf', 'tutar'].forEach(c => set(c, ''));
        tr.classList.add('row-err');
        hatalar.push(`"${ad.trim()}" adında madde yok (Stok sayfasından ekleyin)`);
        return;
      }
      if (!madde.aktif) hatalar.push(`${madde.ad} pasif durumda`);

      set('birim', esc(madde.birim));
      const gecerli = isNaN(miktar) || miktar <= 0;
      if (belirsiz) { hatalar.push(`${madde.ad}: "${ham}" belirsiz — binlik ayırıcı kullanmayın; ondalık için virgül yazın (ör. ${ham.replace('.', ',')})`); tr.classList.add('row-err'); }
      else if (gecerli) hatalar.push(`${madde.ad}: miktar girin (ondalık için virgül, ör. 2,5)`);
      else if (r3(miktar) !== miktar) { hatalar.push(`${madde.ad}: en fazla 3 ondalık (daha küçük miktar için mg kullanın)`); tr.classList.add('row-err'); }

      if (stokKontrol) {
        kullanilan[madde.id] = (kullanilan[madde.id] || 0) + (gecerli ? 0 : miktar);
        const gs = Number(madde.gecerli_stok) || 0;
        const yetmez = kullanilan[madde.id] > gs + 1e-9;
        const gecmis = Number(madde.skt_gecmis_stok) || 0;
        set('stok', `<span class="${yetmez ? 'txt-err' : ''}">${fmtNum(gs)} ${esc(madde.birim)}</span>` +
          (gecmis > 0 ? `<div class="small muted">+${fmtNum(gecmis)} SKT geçmiş</div>` : ''));
        if (yetmez) { tr.classList.add('row-err'); hatalar.push(`${madde.ad}: stok yetersiz`); }
      }

      const bf = Number(madde.son_alis_fiyati) || 0;
      set('bf', madde.fiyat_var ? `${fmtTLd(bf)} / ${esc(madde.birim)}` : '<span class="tag warn" title="Faturalı alış yok; maliyet eksik hesaplanır">Fiyat yok</span>');
      const t = gecerli ? 0 : carpYuvarla(2, miktar, bf);   // sunucuyla aynı kesin yuvarlama
      set('tutar', gecerli ? '' : fmtTL(t));
      toplam += t;
    });

    onChange({ toplam: r2(toplam), hatalar: [...new Set(hatalar)] });
  }

  tbody.addEventListener('input', update);
  tbody.addEventListener('change', update);
  tbody.addEventListener('click', e => {
    if (e.target.closest('[data-del]')) {
      e.target.closest('tr').remove();
      if (!tbody.children.length) addRow();
      update();
    }
  });
  // Madde alanına barkod okutulursa maddenin adı yazılır
  tbody.addEventListener('keydown', e => {
    if (e.key !== 'Enter' || !e.target.matches('[data-f=ad]') || !barkodGibi(e.target.value)) return;
    e.preventDefault();
    const b = Store.barkodBul(e.target.value);
    if (b?.madde) { e.target.value = b.madde.ad; update(); $('[data-f=miktar]', e.target.closest('tr'))?.focus(); }
    else toast('Bu barkod hiçbir maddeye kayıtlı değil', 'err');
  });
  // Son satırın miktarında Enter → yeni satır
  tbody.addEventListener('keydown', e => {
    if (e.key === 'Enter' && e.target.matches('[data-f=miktar]') && e.target.closest('tr') === tbody.lastElementChild) {
      e.preventDefault();
      $('[data-f=ad]', addRow()).focus();
    }
  });
  $('[data-add]', wrap).onclick = () => { $('[data-f=ad]', addRow()).focus(); update(); };

  function setRows(rs) {
    tbody.innerHTML = '';
    (rs.length ? rs : [{}]).forEach(addRow);
    update();
  }
  setRows(rows);

  return {
    el: wrap,
    update,
    setRows,
    getRows: () => readRows().filter(r => r.ad.trim())
      .map(r => ({ madde_id: r.madde?.id || null, ad: r.ad.trim(), miktar: r.miktar, madde: r.madde, tr: r.tr }))
  };
}
