'use strict';
/* Ortak yardımcılar: biçimlendirme, sayı okuma, pencere (modal), bildirim */

const $ = (sel, root = document) => root.querySelector(sel);
const $$ = (sel, root = document) => Array.from(root.querySelectorAll(sel));

function esc(v) {
  return String(v ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
}

// "1.250,5" / "1250,5" / "1250.5" → 1250.5
function parseNum(v) {
  if (v === null || v === undefined) return NaN;
  let s = String(v).trim().replace(/\s/g, '');
  if (!s) return NaN;
  if (s.includes(',')) s = s.replace(/\./g, '').replace(',', '.');
  return /^-?\d*\.?\d+$/.test(s) ? Number(s) : NaN;
}

const r2 = n => Math.round((Number(n) + Number.EPSILON) * 100) / 100;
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
