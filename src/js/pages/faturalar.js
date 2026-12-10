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
      // "Kullanılmış mı" kararı sunucudaki iptal kontrolüyle aynı yerden gelir
      const [f, duzeltmeler, sonraki, kullanilmis, iadeler] = await Promise.all([
        API.fatura(id), API.faturaDuzeltmeleri(id), API.faturaSonraki(id), API.faturaKullanildi(id), API.faturaIadeleri(id)]);
      const iptal = f.durum === 'iptal';
      const ALAN = { fiyat: 'Ambalaj fiyatı', iskonto: 'İskonto %', kdv: 'KDV %', parti_no: 'Parti no', skt: 'SKT', tutar: 'Satır tutarı',
        tedarikci: 'Tedarikçi', fatura_no: 'Fatura no', tarih: 'Tarih', aciklama: 'Açıklama' };
      const degisiklik = d => d.tur === 'tam'
        ? `Fatura yeniden girildi (önceki fatura iptal edildi). Önce: ${d.eski?.kalemler?.length ?? '?'} kalem, ${fmtTL(d.eski?.toplam)}
           → Sonra: ${d.yeni?.kalemler?.length ?? '?'} kalem, ${fmtTL(d.yeni?.toplam)}`
        : Object.keys(d.yeni || {}).filter(k => ALAN[k] && JSON.stringify(d.eski?.[k] ?? null) !== JSON.stringify(d.yeni[k] ?? null))
          .map(k => `${ALAN[k]}: ${esc(d.eski?.[k] ?? '–')} → ${esc(d.yeni[k] ?? '–')}`).join(' · ');
      $('.modal-head h2', modal.el).textContent = `${f.tedarikci}${f.fatura_no ? ' · ' + f.fatura_no : ''}`;
      const sktEksik = f.partiler.filter(p => !p.skt && p.maddeler.skt_gerekli && Number(p.kalan) > 0);
      modal.body.innerHTML = `
        ${iptal ? `<p class="txt-err">Bu fatura ${fmtDateTime(f.iptal_tarihi)} tarihinde ${esc(f.iptal_eden || '')} tarafından iptal edildi${f.iptal_nedeni ? ': ' + esc(f.iptal_nedeni) : ''}. Stoğa eklenen miktarlar geri alındı.
          ${sonraki ? '<button class="btn sm" data-ac="' + sonraki + '">Düzeltilmiş faturayı aç</button>' : ''}</p>` : ''}
        ${f.onceki_fatura_id ? `<p class="hint">Bu fatura, önceki bir faturanın düzeltilmiş halidir. <button class="btn sm" data-ac="${f.onceki_fatura_id}">Önceki (iptal edilen) faturayı aç</button></p>` : ''}
        ${sktEksik.length ? `<p class="uyari">SKT'si girilmemiş ${sktEksik.length} kalem var; bu partiler SKT girilene kadar majistralde kullanılmaz. <b>Düzelt</b> ile SKT girin.</p>` : ''}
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
            <tr><td><b>${esc(p.maddeler.ad)}</b></td><td>${esc(p.parti_no || '–')}</td>
              <td>${p.skt ? fmtDate(p.skt) : p.maddeler.skt_gerekli ? '<span class="tag err">SKT eksik</span>' : '–'}</td>
              <td class="num">${fmtNum(p.ambalaj_adedi)}${Number(p.mf_adedi) > 0 ? ` + ${fmtNum(p.mf_adedi)} MF` : ''} × ${fmtNum(p.ambalaj_icerik)} ${esc(p.maddeler.birim)}</td>
              <td class="num">${fmtTLd(p.ambalaj_fiyat)}</td><td class="num">${fmtPct(p.iskonto_orani)}</td>
              <td class="num">${fmtPct(p.kdv_orani)}</td>
              <td class="num">${fmtNum(p.miktar)} ${esc(p.maddeler.birim)}</td><td class="num">${fmtNum(p.kalan)}</td>
              <td class="num">${fmtTLd(p.birim_maliyet)}</td><td class="num">${fmtTL(p.satir_tutari)}</td></tr>`).join('')}
          </tbody></table></div>
        ${iadeler.length ? `<h3 style="margin-top:14px">Tedarikçiye iadeler</h3>
          <table class="tbl"><thead><tr><th>Tarih</th><th>Madde</th><th class="num">Miktar</th><th>İade belgesi</th><th class="num">Tutar</th><th>Açıklama</th><th>Yapan</th></tr></thead><tbody>
          ${iadeler.map(h => `<tr><td>${fmtDateTime(h.tarih)}</td><td>${esc(h.maddeler?.ad || '')}${h.parti_no ? ' · ' + esc(h.parti_no) : ''}</td>
            <td class="num">${fmtNum(-h.miktar)} ${esc(h.maddeler?.birim || '')}</td><td>${esc(h.belge_no || '–')}</td>
            <td class="num">${h.tutar !== null ? fmtTL(h.tutar) : '–'}</td><td class="small">${esc(h.aciklama || '')}</td><td class="small muted">${esc(h.kullanici || '')}</td></tr>`).join('')}
          </tbody></table>` : ''}
        ${duzeltmeler.length ? `<h3 style="margin-top:14px">Düzeltme geçmişi</h3>
          <table class="tbl"><thead><tr><th>Tarih</th><th>Yapan</th><th>Neden</th><th>Değişiklik</th></tr></thead><tbody>
          ${duzeltmeler.map(d => `<tr><td>${fmtDateTime(d.tarih)}</td><td class="small">${esc(d.kullanici || '')}</td><td>${esc(d.neden)}</td>
            <td class="small">${d.parti_id ? '<b>' + esc(f.partiler.find(p => p.id === d.parti_id)?.maddeler.ad || '') + '</b>: ' : ''}${degisiklik(d)}</td></tr>`).join('')}
          </tbody></table>` : ''}
        ${iptal ? '' : kullanilmis ? '<p class="hint">Bu faturadaki ürünlerden kullanıldığı ya da üzerinde işlem (iade, sayım vb.) yapıldığı için fatura iptal edilemez; <b>Düzelt</b> ile yalnızca fiyat, iskonto, KDV, parti no, SKT ve başlık bilgileri düzeltilebilir.</p>'
          : !Yetki.yonetici() ? '<p class="hint">Faturayı yalnızca yönetici düzeltebilir veya iptal edebilir.</p>' : ''}`;

      modal.body.onclick = e => {
        const ac = e.target.closest('[data-ac]')?.dataset.ac;
        if (ac) { modal.close(); FaturaDetay.ac(ac, onChanged); }
      };

      const foot = $('.modal-foot', modal.el);
      if (!iptal && Yetki.yonetici()) {
        const d = document.createElement('button');
        d.className = 'btn primary';
        d.textContent = kullanilmis ? 'Düzelt (fiyat / SKT)' : 'Düzelt';
        d.onclick = () => { modal.close(); App.go('faturaYeni', { duzelt: f, kullanilmis }); };
        foot.appendChild(d);
      }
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
// Satır hesabı (sunucudakiyle birebir aynı, kesin ondalık): net ve KDV ayrı ayrı kuruşa yuvarlanır
function faturaSatir({ adet, mf, icerik, fiyat, isk, kdv }) {
  const net = carpYuvarla(2, adet, fiyat, kalanOran(isk));
  const kdvT = carpYuvarla(2, net, kdv, '0.01');
  const tutar = r2(net + kdvT);
  const miktar = carpYuvarla(3, r3(adet + mf), icerik);
  return { net, kdvT, tutar, miktar, bm: miktar > 0 ? carpYuvarla(6, tutar / miktar) : 0 };
}

Pages.faturaYeni = {
  title: 'Yeni Alış Faturası',
  nav: 'faturalar',
  async render(el, params = {}) {
    await Store.maddeleriYukle();
    Store.tedarikcileriYukle();
    const kdvVars = parseNum(Store.ayarlar.kdv_orani);
    // Düzeltme modu: d = düzeltilen fatura. "Kullanılmış" kararı sunucudan gelir (FaturaDetay).
    const d = params.duzelt || null;
    const kisitli = !!(d && params.kullanilmis);
    const korunan = params.korunan || null;   // tam düzeltmeden fiyat/SKT moduna geçerken formdaki değerler
    const taslak = params.taslak || null;     // sonucu belirsiz kalmış kayıt (aynı işlem kimliğiyle)
    if (d && !Yetki.kontrol()) return App.go('faturalar');
    if (d) $('#page-title').textContent = kisitli ? 'Fatura Düzelt (fiyat / SKT)' : 'Fatura Düzelt';
    const islemId = taslak?.islem_id || yeniIslemId();   // aynı işlem tekrar gönderilirse sunucu ikinci kez yapmaz
    let kirli = !!(taslak || korunan);
    App.isDirty = () => kirli;
    App.guard = async () => !kirli || confirmDialog('Kaydedilmemiş fatura bilgileri kaybolacak. Çıkmak istiyor musunuz?', { okLabel: 'Çık', danger: true });

    el.innerHTML = `
      <div class="card">
        ${taslak ? '<div class="uyari">Bu form, sunucuya ulaşmamış bir kayıttan geri yüklendi. Bilgileri kontrol edip kaydedin; aynı fatura iki kez girilmez.</div>' : ''}
        <div class="form-grid cols-4">
          <label>Tedarikçi *<input class="in" id="fy-ted" list="dl-tedarikciler" placeholder="Depo / firma adı"></label>
          <label>Fatura no<input class="in" id="fy-no"></label>
          <label>Fatura tarihi *<input class="in" type="date" id="fy-tarih" value="${todayStr()}" max="${todayStr()}"></label>
          <label>Açıklama<input class="in" id="fy-aciklama"></label>
        </div>
        ${d ? `<div class="uyari">${kisitli
          ? '<b>Bu faturadaki ürünlerden kullanıldı ya da üzerinde işlem yapıldı.</b> Madde ve miktarlar değiştirilemez; fiyat, iskonto, KDV, parti no, SKT ve başlık bilgileri düzeltilebilir. Yalnızca değiştirdiğiniz satırlar gönderilir. Daha önce hazırlanmış majistrallerin maliyeti değişmez, yeni fiyat bundan sonrakilere uygulanır.'
          : 'Fatura tamamen düzeltilebilir (madde, miktar, fiyat, satır ekleme/silme). Kaydedince eski fatura "düzeltildi" olarak iptal edilir ve bu hali yeni fatura olarak girilir.'}
          Siz düzeltirken başka biri bu faturayı değiştirirse kayıt reddedilir ve faturayı yeniden açmanız istenir.</div>
          <label>Düzeltme nedeni *<input class="in" id="fy-neden" placeholder="Örn. Adet yanlış girilmiş / fiyat hatalı"></label>` : ''}
      </div>
      <div class="card">
        <h3>Kalemler</h3>
        ${kisitli ? '' : `<div class="barkod-kutu">
          <label>Barkod okut<input class="in" id="fy-barkod" autocomplete="off" placeholder="Ambalajdaki barkodu / karekodu okutun"></label>
          <span class="small muted">Kayıtlı barkodda madde kendiliğinden gelir; aynı barkodu tekrar okutmak adedi artırır.
            Karekoddaki SKT ve parti no da okunur. Yeni barkodda maddeyi bir kez seçin; kaydedince barkod o maddeye bağlanır.</span>
        </div>`}
        <p class="hint">Faturadaki her satırı girin. <b>Ambalaj içeriği</b>: bir kutu/şişede kaç g, ml veya adet olduğu (ör. 500 g'lık 2 kavanoz → adet 2, içerik 500).
          <b>MF</b>: bedelsiz gelen (mal fazlası) ambalaj adedi; maliyet ücretli + bedelsiz toplam miktara dağıtılır.
          <b>Ambalaj fiyatı</b>: bir ambalajın KDV hariç fiyatı. Sayılarda ondalık için virgül kullanın (2,5); <b>binlik ayırıcı kullanmayın</b> (1250 yazın, 1.250 değil).
          Stok kartında "SKT zorunlu" olan maddelerde <b>SKT zorunludur</b> (adet birimli malzemelerde varsayılan olarak zorunlu değildir). Listede olmayan bir madde yazarsanız birimini seçip yeni madde olarak eklenir.</p>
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
          <button class="btn primary" id="fy-kaydet">${d ? 'Düzeltmeyi kaydet' : 'Faturayı kaydet ve stoğa ekle'}</button>
        </div>
      </div>`;

    const tbody = $('#fy-body', el);
    const satirEkle = () => {
      const tr = document.createElement('tr');
      tr.innerHTML = `
        <td><input class="in" data-f="ad" list="dl-maddeler" placeholder="Madde adı ya da barkod…"><div class="small muted" data-c="barkod"></div></td>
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
    const doldur = (tr, v) => Object.entries(v).forEach(([f, x]) => { const i = $(`[data-f=${f}]`, tr); if (i) i.value = x ?? ''; });
    const barkodGoster = tr => {
      const kod = tr.dataset.barkod;
      const bilinen = kod && Store.barkodlar.has(kod);
      $('[data-c=barkod]', tr).innerHTML = kod ? `▮ ${esc(kod.replace(/^0+(?=\d{13}$)/, ''))}${bilinen ? '' : ' <span class="tag warn">yeni barkod</span>'}` : '';
    };

    // Barkod okutuldu: kayıtlıysa madde, ambalaj içeriği, SKT ve parti no doldurulur;
    // aynı barkod + parti + SKT ile satır varsa adet 1 artar. Hedef satır verilirse ona yazılır.
    const barkodIsle = (ham, hedef = null) => {
      const b = Store.barkodBul(ham);
      if (!b) { toast('Barkod okunamadı', 'err'); return null; }
      if (!hedef) {
        const ayni = $$('tr', tbody).find(tr => tr.dataset.barkod === b.kod &&
          $('[data-f=parti]', tr).value.trim() === (b.parti || $('[data-f=parti]', tr).value.trim()) &&
          $('[data-f=skt]', tr).value === (b.skt || $('[data-f=skt]', tr).value));
        if (ayni) {
          const adet = $('[data-f=adet]', ayni);
          const n = parseNum(adet.value);
          adet.value = numIn((Number.isFinite(n) ? n : 0) + 1);
          kirli = true; hesapla();
          ayni.classList.add('row-flash'); setTimeout(() => ayni.classList.remove('row-flash'), 600);
          return ayni;
        }
        hedef = $$('tr', tbody).find(tr => !$('[data-f=ad]', tr).value.trim()) || satirEkle();
      }
      hedef.dataset.barkod = b.kod;
      const v = { ad: b.madde ? b.madde.ad : '' };
      if (b.icerik) v.icerik = numIn(b.icerik);
      if (b.skt) v.skt = b.skt;
      if (b.parti) v.parti = b.parti;
      doldur(hedef, v);
      barkodGoster(hedef);
      kirli = true; hesapla();
      if (!b.madde) {
        toast('Bu barkod kayıtlı değil: madde adını yazın ya da listeden seçin. Kaydedince barkod o maddeye bağlanacak.');
        $('[data-f=ad]', hedef).focus();
      }
      return hedef;
    };

    const ham = tr => {
      const v = f => $(`[data-f=${f}]`, tr).value;
      const ad = v('ad').trim();
      const madde = Store.maddeBul(ad);
      return { tr, ad, madde, yeniBirim: $('[data-f=birim]', tr)?.value || 'g', v };
    };
    const sktGerekli = r => r.madde ? r.madde.skt_gerekli !== false : r.yeniBirim !== 'adet';

    // Fiyat/SKT modunda: satır, düzeltilen faturadaki halinden farklı mı?
    const asil = id => d?.partiler.find(p => p.id === id);
    const satirDegisti = (r, s) => {
      const p = asil(r.tr.dataset.parti);
      return !p || s.fiyat !== Number(p.ambalaj_fiyat) || s.isk !== Number(p.iskonto_orani) || s.kdv !== Number(p.kdv_orani) ||
        s.parti !== (p.parti_no || '') || (s.skt || '') !== (p.skt || '');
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
      if (kisitli) {
        s.degisti = satirDegisti(r, s);
        // Değişmeyen eski satırdaki eksik SKT işlemi durdurmaz; SKT yalnızca silinemez
        const p = asil(r.tr.dataset.parti);
        if (s.degisti && !s.skt && p?.skt && sktGerekli(r)) throw new Error(`${ad}: SKT silinemez (bu madde için SKT zorunlu)`);
        return s;
      }
      if (!s.skt && sktGerekli(r)) throw new Error(`${ad}: SKT girin (bu madde için zorunlu)`);
      const kb = r.tr.dataset.barkod && Store.barkodlar.get(r.tr.dataset.barkod);
      if (kb && kb.madde_id !== r.madde?.id) {
        throw new Error(`${ad}: okutulan barkod "${Store.maddeById(kb.madde_id)?.ad || 'başka bir'}" maddesine kayıtlı. Madde adını değiştirdiyseniz satırı silip barkodu yeniden okutun.`);
      }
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
        const belirsiz = ['adet', 'mf', 'icerik', 'fiyat', 'isk', 'kdv'].some(k => sayiBelirsiz(r.v(k)));
        tr.classList.toggle('row-err', belirsiz);
        if (!belirsiz && adet > 0 && icerik > 0 && fiyat >= 0 && mf >= 0 && isk >= 0 && isk <= 100 && kd >= 0) {
          const h = faturaSatir({ adet, mf, icerik, fiyat, isk, kdv: kd });
          net += h.net; kdv += h.kdvT;
          set('miktar', `${fmtNum(h.miktar)} ${birim}`);
          set('bm', fmtTLd(h.bm));
          set('tutar', fmtTL(h.tutar));
        } else {
          ['miktar', 'bm', 'tutar'].forEach(c => set(c, ''));
          if (belirsiz) set('miktar', 'Sayı belirsiz (1.250?)');
        }
      });
      $('#fy-toplam', el).innerHTML = `Ara toplam (iskontolu, KDV hariç): <b>${fmtTL(r2(net))}</b> &nbsp;·&nbsp; KDV: <b>${fmtTL(r2(kdv))}</b>
        &nbsp;·&nbsp; <span style="color:var(--text);font-size:16px">Genel toplam: <b>${fmtTL(r2(net + kdv))}</b></span>`;
    };

    tbody.addEventListener('input', () => { kirli = true; hesapla(); });
    tbody.addEventListener('change', hesapla);
    tbody.addEventListener('click', e => {
      if (e.target.closest('[data-del]')) { e.target.closest('tr').remove(); if (!tbody.children.length) satirEkle(); hesapla(); }
    });
    $$('.card input', el).forEach(i => i.addEventListener('input', () => { kirli = true; }));
    $('#fy-ekle', el).onclick = () => { $('[data-f=ad]', satirEkle()).focus(); };
    const barkodKutu = $('#fy-barkod', el);
    if (barkodKutu) barkodKutu.addEventListener('keydown', e => {
      if (e.key !== 'Enter') return;
      e.preventDefault();
      const v = barkodKutu.value;
      barkodKutu.value = '';
      if (!v.trim()) return;
      const tr = barkodIsle(v);
      if (tr && $('[data-f=ad]', tr).value) barkodKutu.focus();
    });
    // Madde adı alanına barkod okutulursa da yakala
    tbody.addEventListener('keydown', e => {
      if (e.key !== 'Enter' || !e.target.matches('[data-f=ad]') || !barkodGibi(e.target.value)) return;
      e.preventDefault();
      const tr = e.target.closest('tr');
      const v = e.target.value;
      e.target.value = '';
      barkodIsle(v, tr);
    });
    $('#fy-iptal', el).onclick = () => App.go('faturalar');

    const baslikDoldur = b => {
      $('#fy-ted', el).value = b.tedarikci || '';
      $('#fy-no', el).value = b.fatura_no || '';
      if (b.tarih) $('#fy-tarih', el).value = b.tarih;
      $('#fy-aciklama', el).value = b.aciklama || '';
    };
    if (d) {
      baslikDoldur(d);
      [...d.partiler].sort((a, b) => String(a.olusturma).localeCompare(String(b.olusturma)) || String(a.id).localeCompare(String(b.id))).forEach(p => {
        const tr = satirEkle();
        tr.dataset.parti = p.id;
        doldur(tr, { ad: p.maddeler.ad, adet: numIn(p.ambalaj_adedi), mf: numIn(p.mf_adedi || 0), icerik: numIn(p.ambalaj_icerik),
          fiyat: numIn(p.ambalaj_fiyat, 4), isk: numIn(p.iskonto_orani, 2), kdv: numIn(p.kdv_orani, 2), parti: p.parti_no || '', skt: p.skt || '' });
        if (korunan?.satirlar?.[p.id]) doldur(tr, korunan.satirlar[p.id]);
        if (kisitli) {
          ['ad', 'adet', 'mf', 'icerik'].forEach(f => { $(`[data-f=${f}]`, tr).disabled = true; });
          $('[data-del]', tr).classList.add('hidden');
        }
      });
      if (korunan) { baslikDoldur(korunan.baslik); $('#fy-neden', el).value = korunan.neden || ''; }
      if (kisitli) $('#fy-ekle', el).classList.add('hidden');
    } else if (taslak) {
      baslikDoldur(taslak);
      taslak.kalemler.forEach(k => {
        const tr = satirEkle();
        doldur(tr, { ad: k.madde_id ? Store.maddeById(k.madde_id)?.ad : k.yeni_ad, adet: numIn(k.ambalaj_adedi), mf: numIn(k.mf_adedi || 0),
          icerik: numIn(k.ambalaj_icerik), fiyat: numIn(k.ambalaj_fiyat, 4), isk: numIn(k.iskonto_orani, 2), kdv: numIn(k.kdv_orani, 2),
          parti: k.parti_no || '', skt: k.skt || '' });
        if (!k.madde_id) { hesapla(); const sel = $('[data-f=birim]', tr); if (sel) sel.value = k.yeni_birim || 'g'; }
        if (k.barkod) { tr.dataset.barkod = k.barkod; barkodGoster(tr); }
      });
    } else {
      satirEkle(); satirEkle(); satirEkle();
    }
    hesapla();

    let kaydediliyor = false;
    $('#fy-kaydet', el).onclick = async e => {
      if (kaydediliyor) return;
      const btn = e.currentTarget;
      kaydediliyor = true;
      btn.disabled = true;   // çift tıklamada iki kayıt olmasın
      let gonderilen = null;
      try {
        const tedarikci = $('#fy-ted', el).value.trim();
        const tarih = $('#fy-tarih', el).value;
        if (!tedarikci) throw new Error('Tedarikçiyi girin');
        if (!tarih) throw new Error('Fatura tarihini girin');
        if (tarih > todayStr()) throw new Error('Fatura tarihi ileri bir tarih olamaz');
        const rows = $$('tr', tbody).map(ham).filter(r => r.ad);
        if (!rows.length) throw new Error('En az bir kalem girin');
        const neden = d ? $('#fy-neden', el).value.trim() : '';
        if (d && !neden) throw new Error('Düzeltme nedenini yazın');
        const kalemler = rows.map((r, i) => ({ r, s: dogrula(r, i + 1) }));
        const baslik = { tedarikci, tarih, fatura_no: $('#fy-no', el).value.trim(), aciklama: $('#fy-aciklama', el).value.trim() };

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

        // Onay ekranında her kalemin OKUNAN değerleri gösterilir (yanlış ayrıştırma gözden kaçmasın)
        const birimOf = r => r.madde ? r.madde.birim : r.yeniBirim;
        const satirOzet = ({ r, s }) => {
          const h = faturaSatir(s);
          return `<tr><td>${esc(r.ad)}</td><td class="num">${fmtNum(s.adet)}${s.mf ? ' + ' + fmtNum(s.mf) + ' MF' : ''} × ${fmtNum(s.icerik)}</td>
            <td class="num"><b>${fmtNum(h.miktar)} ${esc(birimOf(r))}</b></td><td class="num">${fmtTLd(s.fiyat)}</td>
            <td class="num">${fmtPct(s.isk)} / ${fmtPct(s.kdv)}</td><td class="num">${fmtTL(h.tutar)}</td><td>${s.skt ? fmtDate(s.skt) : '–'}</td></tr>`;
        };
        const tablo = list => `<div class="tbl-wrap" style="margin-top:8px"><table class="tbl"><thead><tr><th>Madde</th><th class="num">Ambalaj</th>
          <th class="num">Stoğa giren</th><th class="num">Ambalaj fiyatı</th><th class="num">İsk. / KDV</th><th class="num">Tutar</th><th>SKT</th></tr></thead>
          <tbody>${list.map(satirOzet).join('')}</tbody></table></div>`;

        const yeniler = [...yeniBirimler.values()];
        const bedelsiz = kalemler.filter(k => k.s.fiyat === 0).map(k => k.r.ad);
        let mesaj;
        let degisen = [];
        if (kisitli) {
          degisen = kalemler.filter(k => k.s.degisti);
          const baslikDegisti = baslik.tedarikci !== d.tedarikci || baslik.tarih !== d.tarih ||
            baslik.fatura_no !== (d.fatura_no || '') || baslik.aciklama !== (d.aciklama || '');
          if (!degisen.length && !baslikDegisti) throw new Error('Değişiklik yok');
          mesaj = `<b>${esc(tedarikci)}</b> faturasında şunlar düzeltilecek (stok miktarları değişmez):
            ${baslikDegisti ? '<br>• Başlık bilgileri' : ''}${degisen.length ? tablo(degisen) : ''}`;
        } else {
          mesaj = (d ? `Eski fatura "düzeltildi" olarak iptal edilecek ve <b>${esc(tedarikci)}</b> faturası bu haliyle yeniden girilecek:`
            : `<b>${esc(tedarikci)}</b> faturası kaydedilecek ve stoğa eklenecek:`) + tablo(kalemler) +
            `<div style="text-align:right;margin-top:6px">Genel toplam: <b>${fmtTL(r2(kalemler.reduce((t, k) => t + faturaSatir(k.s).tutar, 0)))}</b></div>` +
            (yeniler.length ? `<br>Şu maddeler yeni olarak oluşturulacak:<br>${yeniler.map(y => `• ${esc(y.ad)} (${esc(y.birim)})`).join('<br>')}` : '') +
            (bedelsiz.length ? `<br><br><span class="txt-err">Fiyatı 0 olan satırlar bedelsiz kabul edilecek ve son alış fiyatını değiştirmeyecek: ${bedelsiz.map(esc).join(', ')}. Mal fazlası ise satırdaki MF alanını kullanmanız önerilir.</span>` : '');
        }
        if (!await confirmDialog(mesaj, { okLabel: 'Kaydet', title: 'Kontrol edin' })) return;

        if (kisitli) {
          await API.faturaBilgiDuzelt({
            ...baslik, fatura_id: d.id, neden, revizyon: d.revizyon, islem_id: islemId,
            kalemler: degisen.map(({ r, s }) => ({
              parti_id: r.tr.dataset.parti, ambalaj_fiyat: s.fiyat, iskonto_orani: s.isk, kdv_orani: s.kdv,
              parti_no: s.parti, skt: s.skt || null
            }))
          });
        } else {
          const veri = {
            ...baslik, islem_id: islemId,
            kalemler: kalemler.map(({ r, s }) => ({
              ...(r.madde ? { madde_id: r.madde.id } : { yeni_ad: r.ad, yeni_birim: r.yeniBirim }),
              ...(r.tr.dataset.barkod ? { barkod: r.tr.dataset.barkod } : {}),
              ambalaj_adedi: s.adet, mf_adedi: s.mf, ambalaj_icerik: s.icerik, ambalaj_fiyat: s.fiyat,
              iskonto_orani: s.isk, kdv_orani: s.kdv,
              parti_no: s.parti, skt: s.skt || null
            }))
          };
          gonderilen = veri;
          // Sonuç gelene kadar bu bilgisayarda saklanır (bağlantı koparsa kaybolmasın, iki kez girilmesin)
          Bekleyen.kaydet(d ? 'fatura_duzelt' : 'fatura', veri);
          if (d) await API.faturaDuzelt({ ...veri, eski_id: d.id, neden, revizyon: d.revizyon });
          else await API.faturaKaydet(veri);
          Bekleyen.temizle(islemId);
        }
        kirli = false;
        toast(d ? 'Fatura düzeltildi' : 'Fatura kaydedildi, stoklar güncellendi');
        Store.tedarikcileriYukle();
        Store.maddeleriYukle().catch(() => {});   // yeni barkodlar / maddeler
        App.go('faturalar');
      } catch (err) {
        if (gonderilen) Bekleyen.sonuc(err, islemId);
        if (err.kod === 'AG') {
          toast('Sunucuya ulaşılamadı; kaydın yapılıp yapılmadığı belli değil. Bağlantı gelince aynı formdan tekrar "Kaydet"e basın — fatura iki kez girilmez.', 'err');
        } else toast(err.message, 'err');
        if (err.kod === 'KULLANILMIS' && d && !kisitli) {
          // Bu arada ürünlerden kullanılmış: formdaki fiyat/SKT/başlık değerleri korunarak fiyat/SKT moduna geçilir
          try {
            const yeni = await API.fatura(d.id);
            const satirlar = {};
            $$('tr', tbody).forEach(tr => {
              if (!tr.dataset.parti) return;
              const v = f => $(`[data-f=${f}]`, tr).value;
              satirlar[tr.dataset.parti] = { fiyat: v('fiyat'), isk: v('isk'), kdv: v('kdv'), parti: v('parti'), skt: v('skt') };
            });
            kirli = false;
            toast('Ürünlerden kullanıldığı için yalnızca fiyat / SKT / başlık düzeltilebilir. Değerleriniz korundu; madde ve miktar değişiklikleri uygulanmadı.');
            App.go('faturaYeni', { duzelt: yeni, kullanilmis: true, korunan: {
              baslik: { tedarikci: $('#fy-ted', el).value, fatura_no: $('#fy-no', el).value, tarih: $('#fy-tarih', el).value, aciklama: $('#fy-aciklama', el).value },
              neden: $('#fy-neden', el).value, satirlar } });
          } catch (e2) { toast(e2.message, 'err'); }
        } else if (err.kod === 'DEGISTI') {
          kirli = false;
          App.go('faturalar').then(() => FaturaDetay.ac(d.id, () => App.go('faturalar')));
        }
      } finally {
        kaydediliyor = false;
        btn.disabled = false;
      }
    };
    $('#fy-ted', el).focus();
  }
};
