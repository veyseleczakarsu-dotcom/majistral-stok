'use strict';
/* Ortak yardımcılar: biçimlendirme, sayı okuma, pencere (modal), bildirim */

const $ = (sel, root = document) => root.querySelector(sel);
const $$ = (sel, root = document) => Array.from(root.querySelectorAll(sel));

function esc(v) {
  return String(v ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
}

/*
 * Sayı okuma. Ondalık ayırıcı virgüldür; BİNLİK AYIRICI KABUL EDİLMEZ.
 *   "1250" "2,5" "0,125"        → 1250, 2.5, 0.125
 *   "2.5" "0.125" "0.001"        → noktalı ondalık da kabul edilir (başka programdan kopyalama)
 *   "1.250" "12.500"             → BELİRSİZ (bin iki yüz elli mi, bir virgül iki yüz elli mi?) → reddedilir
 *   "1.250,5", "1 2", "1,2,3"    → geçersiz
 * Boş giriş NaN döner; sonlu olmayan değerler reddedilir.
 */
function sayiBelirsiz(v) {
  const s = String(v ?? '').trim().replace(/^-/, '');
  const m = /^(\d+)\.(\d{3})$/.exec(s);
  return !!m && !/^0+$/.test(m[1]);
}
function parseNum(v) {
  if (v === null || v === undefined) return NaN;
  if (typeof v === 'number') return Number.isFinite(v) ? v : NaN;
  const s = String(v).trim();
  if (!s) return NaN;
  let n;
  if (/^-?\d+(,\d+)?$/.test(s)) n = Number(s.replace(',', '.'));      // 1250 / 2,5
  else if (/^-?\d+\.\d+$/.test(s) && !sayiBelirsiz(s)) n = Number(s);   // 2.5 / 0.125
  else return NaN;
  return Number.isFinite(n) ? n : NaN;
}

// Boşsa varsayılanı, doluysa geçerli sayıyı döndürür; geçersizse hata fırlatır
function sayiAlan(v, alan, { bos = NaN, min = -Infinity, max = Infinity, ondalik = 3 } = {}) {
  if (v === null || v === undefined || String(v).trim() === '') {
    if (Number.isNaN(bos)) throw new Error(`${alan}: değer girin`);
    return bos;
  }
  if (sayiBelirsiz(v)) {
    const [t, k] = String(v).trim().split('.');
    throw new Error(`${alan}: "${v}" belirsiz — ${t}${k} mü, ${t},${k} mi? Binlik ayırıcı kullanmayın; tam sayı için ${t}${k}, ondalık için ${t},${k} yazın.`);
  }
  const n = parseNum(v);
  if (Number.isNaN(n)) throw new Error(`${alan}: "${v}" geçerli bir sayı değil (ondalık için virgül kullanın, ör. 2,5; binlik ayırıcı kullanmayın)`);
  if (n < min || n > max) throw new Error(`${alan}: ${min === 0 ? '0 veya daha büyük' : min > 0 ? min + ' veya daha büyük' : 'geçersiz aralık'} olmalı`);
  if (carpYuvarla(ondalik, n) !== n) throw new Error(`${alan}: en fazla ${ondalik} ondalık basamak girilebilir`);
  return n;
}

/*
 * Kesin ondalık çarpım ve yuvarlama (PostgreSQL numeric ile aynı sonuç):
 * sayılar ondalık metinleri üzerinden tam sayıya çevrilir, çarpılır ve
 * "yarım sıfırdan uzağa" kuralıyla yuvarlanır. Ör. 10,075 → 10,08 (kayan noktada 10,07 çıkar).
 */
function _ondalik(x) {
  let s = typeof x === 'string' ? x.trim() : String(x);
  if (/e/i.test(s)) s = Number(s).toFixed(15).replace(/0+$/, '');
  const neg = s.startsWith('-');
  if (neg) s = s.slice(1);
  const [a, b = ''] = s.split('.');
  return [BigInt((a || '0') + b) * (neg ? -1n : 1n), b.length];
}
function carpYuvarla(dp, ...xs) {
  let v = 1n, sc = 0;
  for (const x of xs) { const [a, s] = _ondalik(x); v *= a; sc += s; }
  if (sc <= dp) return Number(v * 10n ** BigInt(dp - sc)) / 10 ** dp;
  const bol = 10n ** BigInt(sc - dp);
  let q = v / bol;
  const r = v % bol;
  if ((r < 0n ? -r : r) * 2n >= bol) q += v < 0n ? -1n : 1n;
  return Number(q) / 10 ** dp;
}
// (100 - oran) / 100 kesin ondalık metin olarak (iskonto için)
const kalanOran = oran => { const n = 10000 - Math.round(Number(oran) * 100); return (n / 10000).toString(); };

const r2 = n => carpYuvarla(2, Number(n) || 0);
const r3 = n => carpYuvarla(3, Number(n) || 0);
const yeniIslemId = () => (crypto.randomUUID ? crypto.randomUUID()
  : 'xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx'.replace(/[xy]/g, c => { const r = Math.random() * 16 | 0; return (c === 'x' ? r : (r & 3 | 8)).toString(16); }));

// Birim çevrimi: aynı türdeki birimleri ortak tabana çevirir (kütle: mg, hacim: ml)
const BIRIM_TABAN = { g: ['kutle', 1000], mg: ['kutle', 1], ml: ['hacim', 1], cc: ['hacim', 1], L: ['hacim', 1000] };
function birimCevir(miktar, kaynak, hedef) {
  if (kaynak === hedef) return miktar;
  const a = BIRIM_TABAN[kaynak], b = BIRIM_TABAN[hedef];
  if (!a || !b || a[0] !== b[0]) return null;   // çevrilemez (ör. g → ml, adet, IU)
  return miktar * a[1] / b[1];
}
const _tl = new Intl.NumberFormat('tr-TR', { style: 'currency', currency: 'TRY' });
const fmtTL = n => _tl.format(Number(n) || 0);
const fmtTLd = (n, d = 4) => new Intl.NumberFormat('tr-TR', { style: 'currency', currency: 'TRY', minimumFractionDigits: 2, maximumFractionDigits: d }).format(Number(n) || 0);
const fmtNum = (n, d = 3) => new Intl.NumberFormat('tr-TR', { maximumFractionDigits: d }).format(Number(n) || 0);
const fmtPct = n => '%' + fmtNum(n, 1);
// Input kutusuna yazmak için (binlik ayırıcısız, virgüllü)
const numIn = (n, d = 3) => (n === null || n === undefined || n === '' || isNaN(Number(n))) ? '' :
  new Intl.NumberFormat('tr-TR', { maximumFractionDigits: d, useGrouping: false }).format(Number(n));

function parseDate(s) {
  if (!s) return null;
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(s);
  return m ? new Date(+m[1], +m[2] - 1, +m[3]) : new Date(s);
}
const fmtDate = s => { const d = parseDate(s); return d ? d.toLocaleDateString('tr-TR') : '–'; };
const fmtDateTime = s => s ? new Date(s).toLocaleString('tr-TR', { dateStyle: 'short', timeStyle: 'short' }) : '–';
function dateStr(d) {
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
}
const todayStr = () => dateStr(new Date());
const monthStartStr = () => { const d = new Date(); return dateStr(new Date(d.getFullYear(), d.getMonth(), 1)); };
function daysUntil(s) {
  const d = parseDate(s);
  if (!d) return null;
  const t = new Date(); t.setHours(0, 0, 0, 0);
  return Math.round((d - t) / 86400000);
}
const lower = s => String(s || '').trim().toLocaleLowerCase('tr-TR');

// SKT etiketi
function sktTag(skt, uyariGun) {
  if (!skt) return '<span class="muted">–</span>';
  const g = daysUntil(skt);
  if (g < 0) return `<span class="tag err">${fmtDate(skt)} · geçti</span>`;
  if (g <= uyariGun) return `<span class="tag warn">${fmtDate(skt)} · ${g} gün</span>`;
  return fmtDate(skt);
}

function toast(msg, type = 'ok') {
  const t = document.createElement('div');
  t.className = 'toast ' + type;
  t.textContent = msg;
  $('#toast-root').appendChild(t);
  setTimeout(() => t.remove(), type === 'err' ? 6000 : 3000);
}

/**
 * openModal({ title, body, actions:[{label, cls, onClick}], wide })
 * onClick false döndürürse pencere açık kalır. Hata fırlatırsa mesaj gösterilir.
 */
const acikPencereler = new Set();
// Kilit ekranında açık pencereler kapatılır (yetkisiz kişinin önceki işi onaylamasın)
function tumPencereleriKapat() { [...acikPencereler].forEach(c => c()); }

function openModal({ title, body, actions = [], wide = false, onClose } = {}) {
  const root = $('#modal-root');
  const wrap = document.createElement('div');
  wrap.className = 'modal-backdrop';
  wrap.innerHTML = `<div class="modal ${wide ? 'wide' : ''}" role="dialog">
      <div class="modal-head"><h2>${esc(title)}</h2><button class="icon-btn" data-close title="Kapat">×</button></div>
      <div class="modal-body"></div><div class="modal-foot"></div></div>`;
  const bodyEl = $('.modal-body', wrap);
  if (typeof body === 'string') bodyEl.innerHTML = body; else if (body) bodyEl.appendChild(body);

  let closed = false;
  const close = () => {
    if (closed) return;
    closed = true;
    acikPencereler.delete(close);
    wrap.remove();
    document.removeEventListener('keydown', onKey);
    if (onClose) onClose();
  };
  const onKey = e => { if (e.key === 'Escape' && root.lastElementChild === wrap) close(); };
  document.addEventListener('keydown', onKey);
  $('[data-close]', wrap).onclick = close;

  const foot = $('.modal-foot', wrap);
  actions.forEach(a => {
    const b = document.createElement('button');
    b.className = 'btn ' + (a.cls || '');
    b.textContent = a.label;
    b.onclick = async () => {
      b.disabled = true;
      try {
        const keep = a.onClick ? await a.onClick({ close, body: bodyEl }) : undefined;
        if (keep !== false) close();
      } catch (e) {
        toast(e.message, 'err');
      } finally {
        b.disabled = false;
      }
    };
    foot.appendChild(b);
  });

  root.appendChild(wrap);
  acikPencereler.add(close);
  const first = $('input, select, textarea', bodyEl);
  if (first) setTimeout(() => first.focus(), 30);
  return { close, body: bodyEl, el: wrap };
}

function confirmDialog(html, { okLabel = 'Evet', cancelLabel = 'Vazgeç', danger = false, title = 'Onay' } = {}) {
  return new Promise(resolve => {
    let result = false;
    openModal({
      title,
      body: `<div>${html}</div>`,
      onClose: () => resolve(result),
      actions: [
        { label: cancelLabel, cls: 'ghost' },
        { label: okLabel, cls: danger ? 'danger' : 'primary', onClick: () => { result = true; } }
      ]
    });
  });
}

function emptyRow(cols, text) {
  return `<tr><td colspan="${cols}" class="empty">${esc(text)}</td></tr>`;
}

// PIN sorma penceresi: girilen PIN'i ya da vazgeçilirse null döndürür
function pinSor({ title = 'PIN', mesaj = 'PIN girin', okLabel = 'Tamam' } = {}) {
  return new Promise(resolve => {
    let sonuc = null;
    const m = openModal({
      title,
      body: `<p>${esc(mesaj)}</p>
        <input class="in pin-in" type="password" inputmode="numeric" maxlength="6" autocomplete="off" id="pin-girdi">`,
      onClose: () => resolve(sonuc),
      actions: [
        { label: 'Vazgeç', cls: 'ghost' },
        { label: okLabel, cls: 'primary', onClick: () => {
          const v = $('#pin-girdi').value.trim();
          if (!/^\d{4,6}$/.test(v)) throw new Error('PIN 4-6 haneli rakam olmalı');
          sonuc = v;
        } }
      ]
    });
    $('#pin-girdi', m.el).addEventListener('keydown', e => {
      if (e.key === 'Enter') $('.modal-foot .btn.primary', m.el).click();
    });
  });
}

function dosyaIndir(ad, icerik, tur) {
  const url = URL.createObjectURL(new Blob([icerik], { type: tur }));
  const a = document.createElement('a');
  a.href = url; a.download = ad;
  document.body.appendChild(a); a.click(); a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 10000);
}

// CSV hücresi: Excel'in formül olarak çalıştırmaması için =,+,-,@ ile başlayan metinlere ' eklenir
function csvHucre(v, metin = true) {
  let s = String(v ?? '');
  if (metin && /^[=+\-@\t\r]/.test(s)) s = "'" + s;
  return `"${s.replace(/"/g, '""')}"`;
}
