'use strict';
window.Pages = window.Pages || {};

/**
 * Majistral hazırlama ekranı.
 * params.sablonId → şablonu yükler; params.kopya → geçmişteki bir majistrali tekrar yapar.
 */
Pages.majistral = {
  title: 'Majistral Hazırla',
  async render(el, params = {}) {
    const [, sablonlar] = await Promise.all([Store.maddeleriYukle(), API.sablonlar()]);
    const karVars = parseNum(Store.ayarlar.kar_orani);
    let ozet = { toplam: 0, hatalar: [] };
    let satisElle = false;
    let aktifSablon = null;
    let kirli = false;
    App.isDirty = () => kirli;
    App.guard = async () => !kirli || confirmDialog('Kaydedilmemiş majistral bilgileri kaybolacak. Çıkmak istiyor musunuz?', { okLabel: 'Çık', danger: true });

    el.innerHTML = `
      <div class="grid-2 maj-layout">
        <div>
          <div class="card">
            <div class="form-grid">
              <label class="span-2">Şablondan başla
                <select id="m-sablon"><option value="">— Şablon seçin (isteğe bağlı) —</option>
                  ${sablonlar.map(s => `<option value="${s.id}">${esc(s.ad)}</option>`).join('')}</select></label>
              <label>Majistral adı *<input class="in" id="m-ad" placeholder="Örn. %5 salisilik asitli vazelin"></label>
              <label>Hazırlanan miktar
                <div class="input-group"><input class="in num" id="m-hmiktar" inputmode="decimal" placeholder="Örn. 100">
                  <select id="m-hbirim">${BIRIMLER.map(b => `<option>${b}</option>`).join('')}</select></div></label>
              <label>Hasta / reçete<input class="in" id="m-hasta"></label>
              <label>Açıklama<input class="in" id="m-aciklama"></label>
            </div>
            <div id="m-olcek" class="olcek hidden"></div>
          </div>
          <div class="card">
            <h3>Kullanılan maddeler</h3>
            <p class="hint">Maliyet, her maddenin <b>son alış fiyatından</b> hesaplanır. Kaydettiğinizde miktarlar SKT'si en yakın partiden başlanarak stoktan düşülür.
              Kap, etiket gibi stokta tuttuğunuz malzemeleri de buraya madde olarak ekleyebilirsiniz.</p>
            <div id="m-kalemler"></div>
          </div>
        </div>
        <div class="card sticky">
          <h3>Maliyet ve fiyat</h3>
          <div class="ozet-satir"><span>Malzeme maliyeti</span><b id="o-malzeme"></b></div>
          <label>Ek maliyet (hizmet, stokta olmayan kap vb.)<input class="in num" id="m-ek" inputmode="decimal" value="0"></label>
          <div class="ozet-satir big"><span>Toplam maliyet</span><b id="o-toplam"></b></div>
          <div class="small muted" id="o-birim"></div>
          <hr>
          <label>Kâr oranı (maliyet üzerine %)<input class="in num" id="m-kar" inputmode="decimal" value="${esc(numIn(isNaN(karVars) ? 0 : karVars, 2))}"></label>
          <label>Satış fiyatı<input class="in num" id="m-satis" inputmode="decimal"></label>
          <div class="ozet-satir"><span>Kâr</span><b id="o-kar"></b></div>
          <div id="o-hatalar" class="hatalar"></div>
          <button class="btn primary block" id="m-kaydet">Kaydet ve stoktan düş</button>
          <button class="btn block" id="m-sablon-kaydet">Şablon olarak kaydet</button>
          <button class="btn ghost block" id="m-temizle">Temizle</button>
        </div>
      </div>`;

    function hesapla() {
      const ek = parseNum($('#m-ek').value) || 0;
      const toplam = r2(ozet.toplam + ek);
      $('#o-malzeme').textContent = fmtTL(ozet.toplam);
      $('#o-toplam').textContent = fmtTL(toplam);
      const hm = parseNum($('#m-hmiktar').value);
      $('#o-birim').textContent = hm > 0 && toplam > 0 ? `1 ${$('#m-hbirim').value} maliyeti: ${fmtTLd(toplam / hm)}` : '';

      if (!satisElle) {
        const kar = parseNum($('#m-kar').value);
        $('#m-satis').value = numIn(r2(toplam * (1 + (isNaN(kar) ? 0 : kar) / 100)), 2);
      }
      const satis = parseNum($('#m-satis').value);
      const k = isNaN(satis) ? 0 : r2(satis - toplam);
      $('#o-kar').textContent = fmtTL(k);
      $('#o-kar').className = k < 0 ? 'txt-err' : 'txt-ok';
      $('#o-hatalar').innerHTML = ozet.hatalar.map(h => `<div>• ${esc(h)}</div>`).join('');
    }

    const editor = KalemEditor({ onChange: o => { ozet = o; hesapla(); } });
    $('#m-kalemler').appendChild(editor.el);

    // Etkileşimler
    el.addEventListener('input', () => { kirli = true; });
    ['#m-ek', '#m-hmiktar', '#m-hbirim'].forEach(s => $(s).addEventListener('input', hesapla));
    $('#m-hbirim').addEventListener('change', hesapla);
    $('#m-kar').addEventListener('input', () => { satisElle = false; hesapla(); });
    $('#m-satis').addEventListener('input', () => {
      satisElle = true;
      const toplam = r2(ozet.toplam + (parseNum($('#m-ek').value) || 0));
      const satis = parseNum($('#m-satis').value);
      if (toplam > 0 && !isNaN(satis)) $('#m-kar').value = numIn(r2((satis / toplam - 1) * 100), 2);
      hesapla();
    });

    function sablonYukle(s, carpan = 1) {
      aktifSablon = s;
      $('#m-ad').value = s.ad;
      if (carpan === 1) {
        $('#m-hmiktar').value = numIn(s.hazirlanan_miktar);
        if (s.hazirlanan_birim) $('#m-hbirim').value = s.hazirlanan_birim;
        $('#m-ek').value = numIn(s.ek_maliyet, 2);
        if (s.kar_orani !== null && s.kar_orani !== undefined) $('#m-kar').value = numIn(s.kar_orani, 2);
      }
      satisElle = false;
      const kalemler = [...s.sablon_kalemleri].sort((a, b) => a.sira - b.sira)
        .map(k => ({ madde_id: k.madde_id, ad: k.maddeler?.ad, miktar: r2Miktar(k.miktar * carpan) }));
      editor.setRows(kalemler);
      olcekKutusu();
    }
    const r2Miktar = n => Math.round(n * 1000) / 1000;

    function olcekKutusu() {
      const box = $('#m-olcek');
      if (!aktifSablon || !(Number(aktifSablon.hazirlanan_miktar) > 0)) { box.classList.add('hidden'); return; }
      box.classList.remove('hidden');
      box.innerHTML = `<span>Şablon <b>${fmtNum(aktifSablon.hazirlanan_miktar)} ${esc(aktifSablon.hazirlanan_birim || '')}</b> için.
        Farklı miktar hazırlayacaksanız yukarıdaki "Hazırlanan miktar"ı değiştirip</span>
        <button class="btn sm" id="m-olcekle">Miktarları ölçekle</button>`;
      $('#m-olcekle').onclick = () => {
        const yeni = parseNum($('#m-hmiktar').value);
        if (!(yeni > 0)) return toast('Önce hazırlanacak miktarı girin', 'err');
        sablonYukle(aktifSablon, yeni / Number(aktifSablon.hazirlanan_miktar));
        $('#m-hmiktar').value = numIn(yeni);
        hesapla();
        toast(`Miktarlar ${fmtNum(yeni / Number(aktifSablon.hazirlanan_miktar))} katına göre ayarlandı`);
      };
    }

    $('#m-sablon').onchange = e => {
      const s = sablonlar.find(x => x.id === e.target.value);
      if (s) sablonYukle(s); else { aktifSablon = null; olcekKutusu(); }
      hesapla();
    };

    function temizle() {
      ['#m-ad', '#m-hmiktar', '#m-hasta', '#m-aciklama'].forEach(s => { $(s).value = ''; });
      $('#m-ek').value = '0';
      $('#m-kar').value = numIn(isNaN(karVars) ? 0 : karVars, 2);
      $('#m-sablon').value = '';
      aktifSablon = null; satisElle = false; kirli = false;
      editor.setRows([]);
      olcekKutusu();
      hesapla();
    }
    $('#m-temizle').onclick = temizle;

    // Kaydet
    $('#m-kaydet').onclick = async e => {
      const btn = e.currentTarget;
      try {
        const ad = $('#m-ad').value.trim();
        const rows = editor.getRows();
        if (!ad) throw new Error('Majistral adını girin');
        if (!rows.length) throw new Error('En az bir madde ekleyin');
        if (ozet.hatalar.length) throw new Error('Önce kırmızı işaretli sorunları düzeltin');
        const ek = parseNum($('#m-ek').value) || 0;
        if (ek < 0) throw new Error('Ek maliyet negatif olamaz');
        const satis = parseNum($('#m-satis').value);
        const toplam = r2(ozet.toplam + ek);
        const fiyatsiz = rows.filter(r => !(Number(r.madde.son_alis_fiyati) > 0)).map(r => r.madde.ad);

        const ok = await confirmDialog(
          `<b>${esc(ad)}</b> kaydedilecek ve kullanılan ${rows.length} madde stoktan düşülecek.<br><br>
           Toplam maliyet: <b>${fmtTL(toplam)}</b> · Satış: <b>${fmtTL(satis)}</b>` +
          (fiyatsiz.length ? `<br><br><span class="txt-err">Şu maddelerin alış fiyatı yok, maliyete 0 TL olarak girecek: ${fiyatsiz.map(esc).join(', ')}</span>` : ''),
          { okLabel: 'Kaydet' });
        if (!ok) return;

        btn.disabled = true;
        const id = await API.majistralKaydet({
          ad,
          hasta: $('#m-hasta').value.trim(),
          aciklama: $('#m-aciklama').value.trim(),
          sablon_id: aktifSablon?.id || null,
          hazirlanan_miktar: parseNum($('#m-hmiktar').value) || null,
          hazirlanan_birim: $('#m-hbirim').value,
          ek_maliyet: ek,
          kar_orani: isNaN(parseNum($('#m-kar').value)) ? null : parseNum($('#m-kar').value),
          satis_fiyati: isNaN(satis) ? null : satis,
          kalemler: rows.map(r => ({ madde_id: r.madde_id, miktar: r.miktar }))
        });
        kirli = false;
        toast('Majistral kaydedildi, stoklar düşüldü');
        App.go('gecmis', { ac: id });
      } catch (err) {
        toast(err.message, 'err');
        // Stok başka bir bilgisayardan değişmiş olabilir: güncel stokları çek
        Store.maddeleriYukle().then(() => editor.update()).catch(() => {});
      } finally {
        btn.disabled = false;
      }
    };

    // Şablon olarak kaydet
    $('#m-sablon-kaydet').onclick = () => {
      const rows = editor.getRows();
      if (!rows.length) return toast('Önce madde ekleyin', 'err');
      if (rows.some(r => !r.madde || !(r.miktar > 0))) return toast('Tüm satırlarda geçerli madde ve miktar olmalı', 'err');
      const veri = id => ({
        id, ad: $('#sk-ad').value.trim(),
        aciklama: $('#m-aciklama').value.trim(),
        hazirlanan_miktar: parseNum($('#m-hmiktar').value) || null,
        hazirlanan_birim: $('#m-hbirim').value,
        ek_maliyet: parseNum($('#m-ek').value) || 0,
        kar_orani: isNaN(parseNum($('#m-kar').value)) ? null : parseNum($('#m-kar').value),
        kalemler: rows.map(r => ({ madde_id: r.madde_id, miktar: r.miktar }))
      });
      const kaydet = async id => {
        const v = veri(id);
        if (!v.ad) throw new Error('Şablon adını girin');
        const sid = await API.sablonKaydet(v);
        toast(id ? 'Şablon güncellendi' : 'Şablon kaydedildi');
        const yeni = await API.sablonlar();
        sablonlar.splice(0, sablonlar.length, ...yeni);
        $('#m-sablon').innerHTML = '<option value="">— Şablon seçin (isteğe bağlı) —</option>' +
          sablonlar.map(s => `<option value="${s.id}">${esc(s.ad)}</option>`).join('');
        $('#m-sablon').value = sid;
        aktifSablon = sablonlar.find(s => s.id === sid) || null;
        olcekKutusu();
      };
      const actions = [{ label: 'Vazgeç', cls: 'ghost' }];
      if (aktifSablon) actions.push({ label: `"${aktifSablon.ad}" şablonunu güncelle`, onClick: () => kaydet(aktifSablon.id) });
      actions.push({ label: 'Yeni şablon olarak kaydet', cls: 'primary', onClick: () => kaydet(null) });
      openModal({
        title: 'Şablon olarak kaydet',
        body: `<label>Şablon adı *<input class="in" id="sk-ad" value="${esc($('#m-ad').value.trim())}"></label>
          <p class="hint">Maddeler, miktarlar, hazırlanan miktar, ek maliyet ve kâr oranı kaydedilir.</p>`,
        actions
      });
    };

    // Başlangıç verisi
    if (params.sablonId) {
      const s = sablonlar.find(x => x.id === params.sablonId);
      if (s) { $('#m-sablon').value = s.id; sablonYukle(s); }
    } else if (params.kopya) {
      const k = params.kopya;
      $('#m-ad').value = k.ad;
      $('#m-hmiktar').value = numIn(k.hazirlanan_miktar);
      if (k.hazirlanan_birim) $('#m-hbirim').value = k.hazirlanan_birim;
      $('#m-ek').value = numIn(k.ek_maliyet, 2);
      if (k.kar_orani !== null && k.kar_orani !== undefined) $('#m-kar').value = numIn(k.kar_orani, 2);
      editor.setRows(k.majistral_kalemleri.map(x => ({ madde_id: x.madde_id, ad: x.maddeler?.ad, miktar: Number(x.miktar) })));
    }
    hesapla();
    $('#m-ad').focus();
  }
};
