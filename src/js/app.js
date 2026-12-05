'use strict';
/* Giriş, menü ve sayfa geçişleri */

const App = {
  current: null,
  guard: null,      // kaydedilmemiş değişiklik varsa sayfadan çıkmadan önce sorar
  isDirty: null,    // sayfada kaydedilmemiş iş var mı (soru sormadan)
  _token: 0,

  async init() {
    window.appInfo?.version().then(v => { $('#version').textContent = 'Sürüm ' + v; }).catch(() => {});
    Guncelleme.baslat();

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
    Personel.baglan();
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
    $('#personel-kilit').classList.add('hidden');
    Store.personel = '';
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
    try { await Personel.yukle(); } catch (e) { toast(e.message, 'err'); }
    Personel.goster();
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
    this.isDirty = null;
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

/* Personel seçimi: bilgisayar eczane hesabıyla açık kalır, işlemi yapan kişi
   açılışta ve 15 dakika işlem yapılmadığında yeniden seçilir (veresiye programındaki gibi). */
const KILIT_SURESI_MS = 15 * 60 * 1000;

const Personel = {
  sonEtkinlik: Date.now(),

  async yukle() {
    Store.personeller = await API.personeller();
    return Store.personeller;
  },

  goster(mesaj) {
    Store.personel = '';
    $('#aktif-personel').textContent = '';
    $('#personel-kilit').classList.remove('hidden');
    $('#pk-aciklama').textContent = mesaj || 'Kim çalışıyor? İşlemler seçtiğiniz kişinin adıyla kaydedilir.';
    this.ciz();
    Guncelleme.bostaYukle();
  },

  ciz() {
    const list = Store.personeller;
    $('#pk-liste').innerHTML = list.map(p => `<button class="btn" data-ad="${esc(p.ad)}">${esc(p.ad)}</button>`).join('');
    $('#pk-ekle').classList.toggle('hidden', list.length > 0);
    if (!list.length) {
      $('#pk-aciklama').textContent = 'Henüz personel tanımlı değil. İlk personeli ekleyin; diğerlerini sonra Ayarlar ekranından ekleyebilirsiniz.';
      setTimeout(() => $('#pk-ad').focus(), 30);
    }
  },

  sec(ad) {
    Store.personel = ad;
    $('#aktif-personel').textContent = ad;
    $('#personel-kilit').classList.add('hidden');
    this.sonEtkinlik = Date.now();
  },

  baglan() {
    $('#pk-liste').onclick = e => {
      const b = e.target.closest('[data-ad]');
      if (b) this.sec(b.dataset.ad);
    };
    const ekle = async () => {
      const ad = $('#pk-ad').value.trim();
      if (!ad) return toast('Personel adını yazın', 'err');
      try {
        await API.personelEkle(ad);
        await this.yukle();
        $('#pk-ad').value = '';
        this.sec(ad);
        toast(`${ad} eklendi`);
      } catch (e) { toast(e.message, 'err'); }
    };
    $('#pk-ekle-btn').onclick = ekle;
    $('#pk-ad').onkeydown = e => { if (e.key === 'Enter') ekle(); };
    $('#pk-cikis').onclick = async () => {
      if (await confirmDialog('Bu bilgisayar eczane hesabından çıkacak; tekrar girmek için e-posta ve şifre gerekecek. Emin misiniz?', { okLabel: 'Çıkış yap', danger: true })) {
        await sb.auth.signOut();
      }
    };
    $('#personel-degistir').onclick = async () => {
      try { await this.yukle(); } catch { /* listede eskisi kalır */ }
      this.goster();
    };

    ['pointerdown', 'keydown'].forEach(t => window.addEventListener(t, () => { this.sonEtkinlik = Date.now(); }, { passive: true }));
    setInterval(() => {
      if (Store.personel && Date.now() - this.sonEtkinlik > KILIT_SURESI_MS) {
        this.goster('15 dakika işlem yapılmadığı için ekran kilitlendi. Devam etmek için kim olduğunuzu seçin.');
      }
    }, 30 * 1000);
  }
};

/* Arka plan güncellemesi: indirilen sürüm, ekran boştayken sessizce yüklenir. */
const Guncelleme = {
  hazir: null,

  baslat() {
    if (!window.appInfo?.onUpdateReady) return;
    window.appInfo.onUpdateReady(v => this.hazirOldu(v));
    window.appInfo.updateStatus().then(v => { if (v) this.hazirOldu(v); }).catch(() => {});
  },

  hazirOldu(v) {
    this.hazir = v;
    const box = $('#guncelleme');
    box.classList.remove('hidden');
    box.innerHTML = `🔄 Yeni sürüm (${esc(v)}) indirildi. Program kapanınca ya da boşta kalınca kendiliğinden yüklenecek.
      <button class="btn sm" id="guncelle-simdi">Şimdi yükle</button>`;
    $('#guncelle-simdi').onclick = async () => {
      if (App.guard && !(await App.guard())) return;
      window.appInfo.installUpdate();
    };
    this.bostaYukle();
  },

  // Personel seçim ekranı açıksa ve kaydedilmemiş iş yoksa hemen yükle
  bostaYukle() {
    if (!this.hazir) return;
    const kilitAcik = !$('#personel-kilit').classList.contains('hidden');
    const kirli = App.isDirty ? App.isDirty() : false;
    if ((kilitAcik || !Store.personel) && !kirli) window.appInfo.installUpdate();
  }
};

document.addEventListener('DOMContentLoaded', () => App.init());
