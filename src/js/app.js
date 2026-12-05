'use strict';
/* Giriş, menü ve sayfa geçişleri */

const App = {
  current: null,
  guard: null,      // kaydedilmemiş değişiklik varsa sayfadan çıkmadan önce sorar
  _token: 0,

  async init() {
    window.appInfo?.version().then(v => { $('#version').textContent = 'Sürüm ' + v; }).catch(() => {});

    if (!CONFIG_OK) {
      document.body.innerHTML = `<div class="login"><div class="login-card"><div class="brand-big">⚗️ Majistral Stok</div>
        <p class="txt-err">Bağlantı ayarları eksik.</p>
        <p class="hint">src/config.js dosyasına Supabase adresinizi ve anon anahtarınızı yazın, sonra programı yeniden başlatın.</p></div></div>`;
      return;
    }

    $('#login-form').onsubmit = async e => {
      e.preventDefault();
      const btn = $('#login-btn');
      btn.disabled = true;
      $('#login-err').textContent = '';
      try {
        const { data, error } = await sb.auth.signInWithPassword({
          email: $('#login-email').value.trim(), password: $('#login-pass').value
        });
        if (error) throw new Error(hataMesaji(error));
        localStorage.setItem('son_eposta', $('#login-email').value.trim());
        await this.start(data.user);
      } catch (err) {
        $('#login-err').textContent = err.message;
      } finally {
        btn.disabled = false;
      }
    };

    $$('.nav-btn').forEach(b => { b.onclick = () => this.go(b.dataset.page); });
    $('#logout').onclick = async () => {
      if (this.guard && !(await this.guard())) return;
      this.guard = null;
      await sb.auth.signOut();
    };

    sb.auth.onAuthStateChange(ev => { if (ev === 'SIGNED_OUT') this.showLogin(); });

    const { data: { session } } = await sb.auth.getSession();
    if (session) await this.start(session.user); else this.showLogin();
  },

  showLogin() {
    $('#app-view').classList.add('hidden');
    $('#login-view').classList.remove('hidden');
    $('#login-pass').value = '';
    const son = localStorage.getItem('son_eposta');
    if (son) { $('#login-email').value = son; $('#login-pass').focus(); } else $('#login-email').focus();
  },

  async start(user) {
    Store.user = user;
    $('#user-email').textContent = user.email;
    $('#login-view').classList.add('hidden');
    $('#app-view').classList.remove('hidden');
    try { Store.ayarlar = { ...Store.ayarlar, ...(await API.ayarlar()) }; } catch (e) { toast(e.message, 'err'); }
    Store.tedarikcileriYukle();
    this.go('pano');
  },

  setActions(list) {
    const box = $('#page-actions');
    box.innerHTML = '';
    list.forEach(a => {
      const b = document.createElement('button');
      b.className = 'btn ' + (a.cls || '');
      b.textContent = a.label;
      b.onclick = a.onClick;
      box.appendChild(b);
    });
  },

  async go(page, params = {}) {
    if (this.guard && !(await this.guard())) return;
    this.guard = null;
    const p = Pages[page];
    if (!p) return;
    this.current = page;
    const token = ++this._token;

    $$('.nav-btn').forEach(b => b.classList.toggle('active', b.dataset.page === (p.nav || page)));
    $('#page-title').textContent = p.title;
    $('#page-actions').innerHTML = '';
    const old = $('#page');
    const el = old.cloneNode(false);   // eski sayfanın olay dinleyicilerini temizler
    old.replaceWith(el);
    el.innerHTML = '<div class="loading">Yükleniyor…</div>';

    try {
      await p.render(el, params);
    } catch (e) {
      if (token !== this._token) return;
      el.innerHTML = `<div class="empty"><p class="txt-err">${esc(e.message)}</p>
        <button class="btn" id="tekrar">Tekrar dene</button></div>`;
      $('#tekrar', el).onclick = () => this.go(page, params);
    }
  }
};

document.addEventListener('DOMContentLoaded', () => App.init());
