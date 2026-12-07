'use strict';
window.Pages = window.Pages || {};

Pages.pano = {
  title: 'Genel Bakış',
  async render(el) {
    const [maddeler, buAy] = await Promise.all([
      Store.maddeleriYukle(),
      API.majistraller({ bas: monthStartStr(), bit: todayStr() })
    ]);
    const gun = Store.sktUyariGun;
    const aktif = maddeler.filter(m => m.aktif);
    const kritik = aktif.filter(m => m.kritik);
    const skt = aktif
      .filter(m => Number(m.stok) > 0 && ((m.en_yakin_skt && daysUntil(m.en_yakin_skt) <= gun) || Number(m.skt_eksik_stok) > 0))
      .sort((a, b) => (parseDate(a.en_yakin_skt) || 0) - (parseDate(b.en_yakin_skt) || 0));
    const stokDegeri = aktif.reduce((s, m) => s + Number(m.stok_degeri || 0), 0);
    const maj = buAy.filter(x => x.durum === 'aktif');
    // Maliyeti eksik kayıtlar kâra katılmaz
    const tamMaj = maj.filter(x => !x.maliyet_eksik);
    const majMaliyet = r2(tamMaj.reduce((s, x) => s + Number(x.toplam_maliyet || 0), 0));
    const majSatis = r2(tamMaj.reduce((s, x) => s + Number(x.satis_fiyati || 0), 0));
    const eksikMaj = maj.length - tamMaj.length;

    el.innerHTML = `
      <div class="cards">
        <div class="stat"><div class="lbl">Toplam stok değeri (son alış fiyatıyla)</div><div class="val">${fmtTL(stokDegeri)}</div></div>
        <div class="stat ${kritik.length ? 'err' : ''}"><div class="lbl">Kritik seviyedeki madde</div><div class="val">${kritik.length}</div></div>
        <div class="stat ${skt.length ? 'warn' : ''}"><div class="lbl">SKT'si ${gun} gün içinde dolan / geçmiş</div><div class="val">${skt.length}</div></div>
        <div class="stat"><div class="lbl">Bu ay hazırlanan majistral</div><div class="val">${maj.length}</div></div>
        <div class="stat"><div class="lbl">Bu ay majistral kârı</div><div class="val">${fmtTL(majSatis - majMaliyet)}</div>
          <div class="small muted">Maliyet ${fmtTL(majMaliyet)} · Satış ${fmtTL(majSatis)}${eksikMaj ? `<br>${eksikMaj} maliyeti eksik kayıt hariç` : ''}</div></div>
      </div>
      <div class="grid-2">
        <div class="card">
          <h3>Kritik stok</h3>
          <table class="tbl"><thead><tr><th>Madde</th><th class="num">Kullanılabilir</th><th class="num">Kritik seviye</th></tr></thead>
          <tbody>${kritik.length ? kritik.map(m => `
            <tr class="click" data-madde="${m.id}"><td>${esc(m.ad)}</td>
              <td class="num"><span class="txt-err">${fmtNum(m.gecerli_stok)} ${esc(m.birim)}</span>
                ${Number(m.skt_gecmis_stok) > 0 ? `<div class="small muted">+${fmtNum(m.skt_gecmis_stok)} SKT geçmiş</div>` : ''}</td>
              <td class="num">${fmtNum(m.kritik_stok)} ${esc(m.birim)}</td></tr>`).join('') : emptyRow(3, 'Kritik seviyede madde yok')}
          </tbody></table>
        </div>
        <div class="card">
          <h3>Son kullanma tarihi yaklaşanlar</h3>
          <table class="tbl"><thead><tr><th>Madde</th><th class="num">Stok</th><th>En yakın SKT</th></tr></thead>
          <tbody>${skt.length ? skt.map(m => `
            <tr class="click" data-madde="${m.id}"><td>${esc(m.ad)}</td>
              <td class="num">${fmtNum(m.stok)} ${esc(m.birim)}</td>
              <td>${sktTag(m.en_yakin_skt, gun)}${Number(m.skt_eksik_stok) > 0 ? ` <span class="tag err">${fmtNum(m.skt_eksik_stok)} ${esc(m.birim)} SKT girilmemiş</span>` : ''}</td></tr>`).join('') : emptyRow(3, 'Yaklaşan SKT yok')}
          </tbody></table>
        </div>
      </div>
      <div class="card">
        <h3>Bu ayın son majistralleri</h3>
        <table class="tbl"><thead><tr><th>No</th><th>Tarih</th><th>Majistral</th><th>Hasta</th>
          <th class="num">Maliyet</th><th class="num">Satış</th><th class="num">Kâr</th></tr></thead>
        <tbody>${maj.length ? maj.slice(0, 10).map(x => `
          <tr class="click" data-maj="${x.id}"><td>#${x.no}</td><td>${fmtDateTime(x.tarih)}</td><td>${esc(x.ad)}</td>
            <td>${esc(x.hasta || '')}</td><td class="num">${fmtTL(x.toplam_maliyet)}</td>
            <td class="num">${fmtTL(x.satis_fiyati)}</td><td class="num">${fmtTL(x.satis_fiyati - x.toplam_maliyet)}</td></tr>`).join('')
          : emptyRow(7, 'Bu ay henüz majistral kaydı yok')}
        </tbody></table>
      </div>`;

    el.onclick = e => {
      const m = e.target.closest('[data-madde]');
      if (m) return StokDetay.ac(m.dataset.madde, () => App.go('pano'));
      const j = e.target.closest('[data-maj]');
      if (j) return MajistralDetay.ac(j.dataset.maj, () => App.go('pano'));
    };
  }
};
