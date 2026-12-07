'use strict';
/* Giriş, menü ve sayfa geçişleri */

const App = {
  current: null,
  guard: null,      // kaydedilmemiş değişiklik varsa sayfadan çıkmadan önce sorar
  isDirty: null,    // sayfada kaydedilmemiş iş var mı (soru sormadan)
  _token: 0,

  async init() {
    window.appInfo?.version().then(v => { Guncelleme.surum = v; $('#version').textContent = 'Sürüm ' + v; }).catch(() => {});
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
      if (!Yetki.kontrol()) return;
      if (!await confirmDialog('Bu bilgisayar eczane hesabından çıkacak; tekrar girmek için e-posta ve şifre gerekecek. Emin misiniz?', { okLabel: 'Çıkış yap', danger: true })) return;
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
    Personel.temizle();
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
    const devam = Guncelleme.devamBilgisi();
    const dp = devam && Store.personeller.find(p => p.ad === devam.personel);
    if (dp && !dp.pin_var && await Personel.dene(dp)) {
      this.go(Pages[devam.sayfa] ? devam.sayfa : 'pano');
      toast(`Program güncellendi (sürüm ${Guncelleme.surum || ''})`);
    } else if (dp) {
      Personel.goster(`Program güncellendi (sürüm ${Guncelleme.surum || ''}). Devam etmek için PIN'inizle giriş yapın.`);
      this.go(Pages[devam.sayfa] ? devam.sayfa : 'pano');
    } else {
      Personel.goster();
      this.go('pano');
    }
  },

  // Personel değişince yetkiye bağlı düğmeler güncellensin (yarım iş yoksa sayfayı yeniden çiz)
  yenile() {
    if (this.current && !(this.isDirty && this.isDirty())) this.go(this.current, this.currentParams);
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
    this.currentParams = params;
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
      Guncelleme.bostaYukle();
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

  temizle() {
    if (Store.oturum) API.personelCikis(Store.oturum).catch(() => {});
    Store.personel = '';
    Store.personelId = null;
    Store.yonetici = false;
    Store.oturum = null;
    $('#aktif-personel').textContent = '';
  },

  goster(mesaj) {
    tumPencereleriKapat();
    this.temizle();
    $('#personel-kilit').classList.remove('hidden');
    $('#pk-aciklama').textContent = mesaj || 'Kim çalışıyor? İşlemler seçtiğiniz kişinin adıyla kaydedilir.';
    this.ciz();
    Guncelleme.bostaYukle();
  },

  ciz() {
    const list = Store.personeller;
    $('#pk-liste').innerHTML = list.map(p => `<button class="btn" data-id="${p.id}">${esc(p.ad)}${p.pin_var ? ' 🔒' : ''}</button>`).join('');
    $('#pk-ekle').classList.toggle('hidden', list.length > 0);
    if (!list.length) {
      $('#pk-aciklama').textContent = 'Henüz personel tanımlı değil. Önce kendinizi ekleyin: ilk eklenen kişi yönetici olur. Diğer personeli sonra Ayarlar ekranından eklersiniz.';
      setTimeout(() => $('#pk-ad').focus(), 30);
    }
  },

  // PIN'i varsa sorar; sunucu doğrularsa oturum anahtarı verir
  async dene(p) {
    let pin = '';
    if (p.pin_var) {
      pin = await pinSor({ title: p.ad, mesaj: `${p.ad} için PIN girin` });
      if (pin === null) return false;
    }
    try {
      const token = await API.personelGiris(p.id, pin);
      if (!token) { toast('PIN hatalı', 'err'); return false; }
      this.sec(p, token);
      return true;
    } catch (e) { toast(e.message, 'err'); return false; }
  },

  sec(p, token) {
    Store.personel = p.ad;
    Store.personelId = p.id;
    Store.yonetici = !!p.yonetici;
    Store.oturum = token;
    $('#aktif-personel').textContent = p.ad + (p.yonetici ? ' (yönetici)' : '');
    $('#personel-kilit').classList.add('hidden');
    this.sonEtkinlik = Date.now();
    this.sonYenileme = Date.now();
    App.yenile();
    setTimeout(() => Bekleyen.kontrol(), 300);
  },

  baglan() {
    $('#pk-liste').onclick = e => {
      const b = e.target.closest('[data-id]');
      const p = b && Store.personeller.find(x => x.id === b.dataset.id);
      if (p) this.dene(p);
    };
    // İlk personel yönetici olur ve PIN'i zorunludur (PIN'siz yönetici olamaz)
    const ekle = async () => {
      const ad = $('#pk-ad').value.trim();
      if (!ad) return toast('Personel adını yazın', 'err');
      const pin = await pinSor({ title: 'Yönetici PIN\'i', mesaj: `${ad} yönetici olacak. 4-6 haneli bir PIN belirleyin.` });
      if (pin === null) return;
      const tekrar = await pinSor({ title: 'Yönetici PIN\'i', mesaj: 'PIN\'i tekrar girin' });
      if (tekrar === null) return;
      if (pin !== tekrar) return toast('PIN\'ler aynı değil', 'err');
      try {
        const id = await API.personelIlkEkle(ad, pin);
        await this.yukle();
        $('#pk-ad').value = '';
        const p = Store.personeller.find(x => x.id === id);
        const token = p && await API.personelGiris(p.id, pin);
        if (token) { this.sec(p, token); toast(`${ad} yönetici olarak eklendi.`); }
      } catch (e) { toast(e.message, 'err'); }
    };
    $('#pk-ekle-btn').onclick = ekle;
    $('#pk-ad').onkeydown = e => { if (e.key === 'Enter') ekle(); };
    $('#personel-degistir').onclick = async () => {
      try { await this.yukle(); } catch { /* listede eskisi kalır */ }
      this.goster();
    };

    // Kullanıldığı sürece sunucudaki oturum da canlı tutulur (yönetici işlemleri 20 dk boşta kalan oturumu kabul etmez)
    ['pointerdown', 'keydown'].forEach(t => window.addEventListener(t, () => {
      this.sonEtkinlik = Date.now();
      if (Store.oturum && Date.now() - (this.sonYenileme || 0) > 4 * 60 * 1000) {
        this.sonYenileme = Date.now();
        API.oturumYenile().catch(() => {});
      }
    }, { passive: true }));
    setInterval(() => {
      if (Store.personel && Date.now() - this.sonEtkinlik > KILIT_SURESI_MS) {
        this.goster('15 dakika işlem yapılmadığı için ekran kilitlendi. Devam etmek için kim olduğunuzu seçin.');
      }
    }, 30 * 1000);
  }
};

/* Sonucu belirsiz kalan kayıt (yanıt gelmeden bağlantı koptu ya da program kapandı).
   İşlem kimliği ve içerik, sunucu "kaydedildi" diyene kadar bu bilgisayarda saklanır.
   Program yeniden açılınca sunucuya sorulur: kaydedilmişse bildirilir, değilse form
   AYNI işlem kimliğiyle geri açılır (iki kez kaydedilmez). */
const Bekleyen = {
  ANAHTAR: 'bekleyen_islem',
  oku() { try { return JSON.parse(localStorage.getItem(this.ANAHTAR) || 'null'); } catch { return null; } },
  kaydet(tur, veri) {
    try { localStorage.setItem(this.ANAHTAR, JSON.stringify({ tur, veri, t: Date.now(), personel: Store.personel })); } catch { /* yer yoksa */ }
  },
  temizle(islemId) {
    const b = this.oku();
    if (b && (!islemId || b.veri?.islem_id === islemId)) localStorage.removeItem(this.ANAHTAR);
  },
  // Sunucu kesin bir hata döndürdüyse kayıt yapılmamıştır; ağ hatasında belirsizdir
  sonuc(err, islemId) { if (err?.kod !== 'AG') this.temizle(islemId); },
  kontrolEdildi: false,
  async kontrol() {
    if (this.kontrolEdildi) return;   // yalnızca program açılışında
    this.kontrolEdildi = true;
    const b = this.oku();
    if (!b?.veri?.islem_id) return;
    const ad = b.tur === 'majistral' ? 'majistral' : 'fatura';
    try {
      const id = b.tur === 'majistral' ? await API.majistralVarMi(b.veri.islem_id) : await API.faturaVarMi(b.veri.islem_id);
      if (id) { this.temizle(); toast(`Bağlantı kopmadan önce gönderilen ${ad} kaydı sunucuda kayıtlı (tekrar girmeyin).`); return; }
    } catch { this.kontrolEdildi = false; return; }   // sunucuya ulaşılamadı: sonra tekrar
    const zaman = fmtDateTime(new Date(b.t).toISOString());
    if (b.tur === 'fatura_duzelt') {
      this.temizle();
      toast(`${zaman} tarihli fatura düzeltmesi sunucuya ulaşmamış; gerekiyorsa yeniden düzeltin.`, 'err');
      return;
    }
    const ok = await confirmDialog(`${zaman} tarihinde ${esc(b.personel || '')} tarafından gönderilen bir ${ad} kaydı sunucuya ulaşmamış
      (bağlantı kopmuş ya da program kapanmış). Formu aynı bilgilerle açıp kontrol ederek kaydetmek ister misiniz?`,
      { okLabel: 'Formu aç', cancelLabel: 'Sil' });
    if (!ok) { this.temizle(); return; }
    App.go(b.tur === 'majistral' ? 'majistral' : 'faturaYeni', { taslak: b.veri });
  }
};

/* Yönetici yetkisi gerektiren işlemler (fatura silme, majistral iptali, stok düzeltme,
   madde silme/pasife alma, ayarlar ve personel yönetimi) */
const Yetki = {
  yonetici: () => !!Store.yonetici,
  mesaj: 'Bu işlem için yönetici yetkisi gerekir. Yönetici olan personelle giriş yapın.',
  kontrol() {
    if (this.yonetici()) return true;
    toast(this.mesaj, 'err');
    return false;
  },
  // Yönetici değilse butonu pasif yapan öznitelik
  attr() { return this.yonetici() ? '' : `disabled title="${esc(this.mesaj)}"`; }
};

/* Arka plan güncellemesi: indirilen sürüm, ekran boştayken sessizce yüklenir. */
const Guncelleme = {
  hazir: null,

  surum: null,       // çalışan sürüm
  istenen: null,     // indirilmesi istenen sürüm

  baslat() {
    if (!window.appInfo?.onUpdateReady) return;
    window.appInfo.onUpdateReady(v => this.hazirOldu(v));
    // İndirme başarısız olursa 1 dakika sonra aynı sürümü yeniden dene
    window.appInfo.onUpdateError?.(() => { setTimeout(() => { this.istenen = null; }, 60 * 1000); });
    window.appInfo.updateStatus().then(v => { if (v) this.hazirOldu(v); }).catch(() => {});
    setInterval(() => this.kontrol(), 5000);
  },

  // Supabase'teki yayın sürümünü 5 sn'de bir oku; yeniyse indirmeyi başlat
  async kontrol() {
    if (!Store.user || !this.surum) return;
    if (this.hazir) return this.bostaYukle();
    try {
      const yayin = await API.yayindakiSurum();
      if (yayin && this.yeniMi(yayin, this.surum) && this.istenen !== yayin) {
        this.istenen = yayin;
        window.appInfo.checkUpdate();
      }
    } catch { /* ağ yoksa sonra tekrar */ }
  },

  yeniMi(a, b) {
    const x = a.split('.').map(Number), y = b.split('.').map(Number);
    for (let i = 0; i < 3; i++) { if ((x[i] || 0) !== (y[i] || 0)) return (x[i] || 0) > (y[i] || 0); }
    return false;
  },

  // Güncelleme sonrası kaldığı yerden devam (personel ve sayfa)
  devamBilgisi() {
    try {
      const d = JSON.parse(localStorage.getItem('guncelleme_devam') || 'null');
      localStorage.removeItem('guncelleme_devam');
      return d && Date.now() - d.t < 5 * 60 * 1000 ? d : null;
    } catch { return null; }
  },

  yukle() {
    try {
      localStorage.setItem('guncelleme_devam', JSON.stringify({ personel: Store.personel, sayfa: App.current, t: Date.now() }));
    } catch { /* önemli değil */ }
    window.appInfo.installUpdate();
  },

  hazirOldu(v) {
    this.hazir = v;
    const box = $('#guncelleme');
    box.classList.remove('hidden');
    box.innerHTML = `🔄 Yeni sürüm (${esc(v)}) indirildi. Yarım kalan işiniz kaydedilince kendiliğinden yüklenecek.
      <button class="btn sm" id="guncelle-simdi">Şimdi yükle</button>`;
    $('#guncelle-simdi').onclick = async () => {
      if (App.guard && !(await App.guard())) return;
      this.yukle();
    };
    this.bostaYukle();
  },

  // Kaydedilmemiş form ya da açık pencere yoksa hemen yükle (birkaç saniyede yeniden açılır,
  // personel ve sayfa korunur). Yarım iş varsa, iş bitince yüklenir.
  bostaYukle() {
    if (!this.hazir || this.yukleniyor) return;
    const kirli = App.isDirty ? App.isDirty() : false;
    const pencereAcik = $('#modal-root').children.length > 0;
    if (kirli || pencereAcik) return;
    this.yukleniyor = true;
    this.yukle();
  }
};

document.addEventListener('DOMContentLoaded', () => App.init());
