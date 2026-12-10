'use strict';
/* Supabase bağlantısı ve tüm veri işlemleri.
   Tüm yazma işlemleri sunucu fonksiyonlarıyla (RPC) yapılır ve personel oturum
   anahtarını (Store.oturum) taşır; yetki ve "işlemi kim yaptı" sunucuda belirlenir. */

const CFG = window.APP_CONFIG || {};
const CONFIG_OK = !!(CFG.SUPABASE_URL && CFG.SUPABASE_ANON_KEY && !CFG.SUPABASE_URL.includes('XXXX') && window.supabase);

const PERSONEL_ALANLARI = 'id, ad, aktif, yonetici, pin_var, olusturma';
// Hasta adı bu listede yok: sunucu ortak hesaba vermez (bkz. hastalariEkle)
const MAJISTRAL_ALANLARI = 'id, no, ad, tarih, aciklama, sablon_id, hazirlanan_miktar, hazirlanan_birim, malzeme_maliyeti, ek_maliyet, toplam_maliyet, kar_orani, satis_fiyati, durum, iptal_tarihi, iptal_eden, kullanici, islem_id, iptal_iade, iptal_nedeni, maliyet_eksik';
const SAYFA = 1000;   // Supabase tek seferde en fazla bu kadar satır döndürür

const sb = CONFIG_OK
  ? window.supabase.createClient(CFG.SUPABASE_URL, CFG.SUPABASE_ANON_KEY, { auth: { persistSession: true, autoRefreshToken: true } })
  : null;

const OTURUM_BITTI = /Personel oturumu sona erdi/i;

function hataMesaji(error) {
  const m = error?.message || String(error);
  if (/Failed to fetch|NetworkError|fetch failed/i.test(m)) return 'Sunucuya bağlanılamadı. İnternet bağlantınızı kontrol edin.';
  if (/Invalid login credentials/i.test(m)) return 'E-posta veya şifre hatalı.';
  if (/JWT expired|invalid JWT/i.test(m)) return 'Oturum süresi doldu, lütfen yeniden giriş yapın.';
  if (/faturalar_no_uniq/i.test(m)) return 'Bu tedarikçiden aynı numaralı bir fatura zaten girilmiş. Aynı faturayı iki kez girmemek için kontrol edin.';
  if (/permission denied/i.test(m)) return 'Bu işlem için yetki yok.';
  if (/duplicate key/i.test(m) && /maddeler/i.test(m)) return 'Bu isimde bir madde zaten var.';
  if (/duplicate key/i.test(m) && /sablon/i.test(m)) return 'Bu isimde bir şablon zaten var.';
  if (/duplicate key/i.test(m) && /personel/i.test(m)) return 'Bu isimde bir personel zaten var.';
  if (/duplicate key/i.test(m)) return 'Bu kayıt zaten var.';
  if (/foreign key/i.test(m)) return 'Bu kayıt başka kayıtlarda kullanıldığı için silinemez. Bunun yerine pasife alabilirsiniz.';
  if (/invalid input syntax for type numeric/i.test(m)) return 'Sayı alanlarından biri geçersiz.';
  return m.replace(/^(MALIYET_DEGISTI|KULLANILMIS|DEGISTI|SAYIM_DEGISTI|HAZIRLANDI_ONAY):\s*/, '');
}

async function q(promise) {
  const { data, error } = await promise;
  if (error) {
    const e = new Error(hataMesaji(error));
    if (/MALIYET_DEGISTI/.test(error.message || '')) e.kod = 'MALIYET';
    if (/KULLANILMIS/.test(error.message || '')) e.kod = 'KULLANILMIS';
    if (/^DEGISTI/.test(error.message || '')) e.kod = 'DEGISTI';
    if (/SAYIM_DEGISTI/.test(error.message || '')) e.kod = 'SAYIM';
    if (/HAZIRLANDI_ONAY/.test(error.message || '')) e.kod = 'HAZIRLANDI';
    if (error.code === '40P01' || error.code === '40001') e.kod = 'CAKISMA';
    if (/Failed to fetch|NetworkError|fetch failed/i.test(error.message || '')) e.kod = 'AG';
    if (OTURUM_BITTI.test(error.message || '')) {
      e.kod = 'OTURUM';
      setTimeout(() => Personel.goster('Personel oturumunuzun süresi doldu. Devam etmek için yeniden seçin.'), 0);
    }
    throw e;
  }
  return data;
}

// Sabit sıralamayla tüm sayfaları oku (liste ve toplamlar eksik kalmasın)
async function hepsi(sorgu) {
  const sonuc = [];
  for (let i = 0; ; i += SAYFA) {
    const d = await q(sorgu().range(i, i + SAYFA - 1));
    sonuc.push(...d);
    if (d.length < SAYFA) return sonuc;
  }
}

// RPC çağrısı. Eşzamanlı iki işlem kilitlenirse (deadlock) sunucu birini geri alır;
// hiçbir şey yazılmamış olduğundan aynı istek (aynı işlem kimliğiyle) güvenle yeniden denenir.
async function rpc(ad, args) {
  for (let deneme = 0; ; deneme++) {
    try { return await q(sb.rpc(ad, args)); }
    catch (e) {
      if (e.kod !== 'CAKISMA' || deneme >= 2) throw e;
      await new Promise(r => setTimeout(r, 200 + Math.random() * 400));
    }
  }
}
const ot = () => Store.oturum;

// Yerel tarih (YYYY-MM-DD) → o günün başlangıcı (ISO, UTC)
const gunBasi = s => parseDate(s).toISOString();
const ertesiGun = s => { const d = parseDate(s); d.setDate(d.getDate() + 1); return d.toISOString(); };

const API = {
  // --- Maddeler / stok ---
  maddeler: () => hepsi(() => sb.from('v_stok').select('*').order('ad').order('id')),
  barkodlar: () => hepsi(() => sb.from('madde_barkodlari').select('barkod, madde_id, ambalaj_icerik').order('barkod')),
  barkodBagla: (kod, maddeId, icerik) => rpc('barkod_bagla', { p_barkod: kod, p_madde: maddeId, p_icerik: icerik ?? null, p_oturum: ot() }),
  barkodOlustur: (maddeId, icerik) => rpc('barkod_olustur', { p_madde: maddeId, p_icerik: icerik ?? null, p_oturum: ot() }),
  barkodSil: kod => rpc('barkod_sil', { p_barkod: kod, p_oturum: ot() }),
  maddeBirlestir: (kaynak, hedef) => rpc('madde_birlestir', { p_kaynak: kaynak, p_hedef: hedef, p_oturum: ot() }),
  maddeKaydet: m => rpc('madde_kaydet', { p: { ...m, oturum: ot() } }),
  maddeDurum: (id, aktif) => rpc('madde_durum', { p_id: id, p_aktif: aktif, p_oturum: ot() }),
  maddeSil: id => rpc('madde_sil', { p_id: id, p_oturum: ot() }),
  partiler: id => hepsi(() => sb.from('partiler').select('*, faturalar!partiler_fatura_id_fkey(fatura_no, tedarikci, tarih, durum)')
    .eq('madde_id', id).order('giris_tarihi', { ascending: false }).order('olusturma', { ascending: false }).order('id')),
  // Hareketlerde parti no / SKT, işlem anındaki haliyle saklanır (sonradan düzeltilse de)
  hareketler: (id, limit = 200) => q(sb.from('stok_hareketleri')
    .select('*, majistraller!stok_hareketleri_majistral_id_fkey(no, ad), faturalar!stok_hareketleri_fatura_id_fkey(fatura_no, tedarikci)')
    .eq('madde_id', id).order('tarih', { ascending: false }).order('id', { ascending: false }).limit(limit)),
  sonHareket: id => rpc('madde_son_hareket', { p_madde: id }),
  stokIslem: p => rpc('stok_islem', { p: { ...p, oturum: ot() } }),
  partiSktBelirle: (parti, skt, partiNo) => rpc('parti_skt_belirle', { p_parti: parti, p_skt: skt, p_parti_no: partiNo || '', p_oturum: ot() }),

  // --- Faturalar ---
  faturalar: () => hepsi(() => sb.from('faturalar').select('*, partiler!partiler_fatura_id_fkey(count)')
    .order('tarih', { ascending: false }).order('olusturma', { ascending: false }).order('id')),
  fatura: id => q(sb.from('faturalar').select('*, partiler!partiler_fatura_id_fkey(*, maddeler!partiler_madde_id_fkey(ad, birim, skt_gerekli))').eq('id', id).single()),
  faturaKaydet: p => rpc('fatura_kaydet', { p: { ...p, oturum: ot() } }),
  faturaKullanildi: id => rpc('fatura_kullanildi', { p_id: id }),
  faturaIadeleri: id => q(sb.from('stok_hareketleri').select('*, maddeler!stok_hareketleri_madde_id_fkey(ad, birim)')
    .eq('fatura_id', id).eq('tur', 'iade').order('tarih').order('id')),
  faturaVarMi: islemId => q(sb.from('faturalar').select('id').eq('islem_id', islemId).limit(1)).then(d => d[0]?.id || null),
  faturaIptal: (id, neden) => rpc('fatura_iptal', { p_id: id, p_neden: neden, p_oturum: ot() }),
  faturaDuzelt: p => rpc('fatura_duzelt', { p: { ...p, oturum: ot() } }),
  faturaBilgiDuzelt: p => rpc('fatura_bilgi_duzelt', { p: { ...p, oturum: ot() } }),
  faturaSonraki: async id => (await q(sb.from('faturalar').select('id').eq('onceki_fatura_id', id).limit(1)))[0]?.id || null,
  faturaDuzeltmeleri: id => q(sb.from('fatura_duzeltmeleri').select('*').eq('fatura_id', id).order('tarih').order('id')),
  async tedarikciler() {
    const d = await hepsi(() => sb.from('faturalar').select('tedarikci').order('tedarikci').order('id'));
    return [...new Set(d.map(x => x.tedarikci))];
  },

  // --- Majistral ---
  majistralKaydet: p => rpc('majistral_kaydet', { p: { ...p, oturum: ot() } }),
  majistralVarMi: islemId => q(sb.from('majistraller').select('id').eq('islem_id', islemId).limit(1)).then(d => d[0]?.id || null),
  // Hasta adı ortak hesapla okunamaz; personel oturumuyla ayrıca istenir
  async hastalariEkle(list) {
    if (!list.length || !Store.oturum) return list;
    const harita = new Map();
    for (let i = 0; i < list.length; i += 500) {
      const d = await rpc('majistral_hastalar', { p_ids: list.slice(i, i + 500).map(x => x.id), p_oturum: ot() });
      d.forEach(r => harita.set(r.id, r.hasta));
    }
    list.forEach(x => { x.hasta = harita.get(x.id) || null; });
    return list;
  },
  async majistraller({ bas, bit } = {}) {
    const list = await hepsi(() => {
      let r = sb.from('majistraller').select(MAJISTRAL_ALANLARI).order('tarih', { ascending: false }).order('id');
      if (bas) r = r.gte('tarih', gunBasi(bas));
      if (bit) r = r.lt('tarih', ertesiGun(bit));
      return r;
    });
    return API.hastalariEkle(list);
  },
  async majistral(id) {
    const x = await q(sb.from('majistraller').select(MAJISTRAL_ALANLARI + ', majistral_kalemleri!majistral_kalemleri_majistral_id_fkey(*, maddeler!majistral_kalemleri_madde_id_fkey(ad, birim))').eq('id', id).single());
    await API.hastalariEkle([x]);
    return x;
  },
  // Majistralde kullanılan partiler (kullanım anındaki parti no / SKT)
  majistralPartileri: id => q(sb.from('stok_hareketleri').select('madde_id, parti_id, miktar, parti_no, skt, tur')
    .eq('majistral_id', id).order('id')),
  majistralIptal: (id, iade, neden, onay = false) => rpc('majistral_iptal', { p_id: id, p_iade: iade, p_neden: neden, p_oturum: ot(), p_hazirlanmadi_onay: onay }),

  // --- Şablonlar ---
  sablonlar: () => hepsi(() => sb.from('sablonlar').select('*, sablon_kalemleri!sablon_kalemleri_sablon_id_fkey(*, maddeler!sablon_kalemleri_madde_id_fkey(ad, birim))').order('ad').order('id')),
  sablonKaydet: p => rpc('sablon_kaydet', { p: { ...p, oturum: ot() } }),
  sablonSil: id => rpc('sablon_sil', { p_id: id, p_oturum: ot() }),

  // --- Personel ---
  personeller: () => q(sb.from('personel').select(PERSONEL_ALANLARI).eq('aktif', true).order('olusturma').order('id')),
  personelGiris: (id, pin) => rpc('personel_giris', { p_id: id, p_pin: pin || '' }),
  personelCikis: token => rpc('personel_cikis', { p_token: token }),
  personelIlkEkle: (ad, pin) => rpc('personel_ilk_ekle', { p_ad: ad, p_pin: pin }),
  oturumYenile: () => rpc('personel_oturum_yenile', { p_token: ot() }),
  personelEkle: ad => rpc('personel_ekle', { p_ad: ad, p_oturum: ot() }),
  personelGuncelle: (id, { aktif = null, yonetici = null }) => rpc('personel_guncelle', { p_id: id, p_aktif: aktif, p_yonetici: yonetici, p_oturum: ot() }),
  pinBelirle: (hedef, yeni) => rpc('personel_pin_belirle', { p_hedef: hedef, p_yeni: yeni || '', p_oturum: ot() }),

  // --- Yedek: sunucuda tek anda alınan tutarlı görüntü ---
  yedekAl: () => rpc('yedek_al', { p_oturum: ot() }),

  // --- Sürüm ---
  yayindakiSurum: async () => (await q(sb.from('uygulama_surum').select('surum').eq('id', 1).maybeSingle()))?.surum || null,

  // --- Ayarlar ---
  async ayarlar() {
    const d = await q(sb.from('ayarlar').select('*'));
    const o = {};
    d.forEach(r => { o[r.anahtar] = r.deger; });
    return o;
  },
  ayarKaydet: degerler => rpc('ayar_kaydet', { p: degerler, p_oturum: ot() })
};

/* Uygulama genelinde paylaşılan önbellek */
const Store = {
  user: null,
  personel: '',        // ekranda seçili çalışan (yalnızca gösterim; sunucu oturumdan bilir)
  personelId: null,
  yonetici: false,
  oturum: null,        // sunucunun verdiği personel oturum anahtarı (yalnızca bellekte)
  personeller: [],
  maddeler: [],
  ayarlar: { kar_orani: '50', kdv_orani: '20', skt_uyari_gun: '90' },

  get sktUyariGun() {
    const g = parseNum(this.ayarlar.skt_uyari_gun);
    return Number.isFinite(g) && g >= 0 ? g : 90;
  },

  barkodlar: new Map(),   // barkod → { madde_id, ambalaj_icerik }
  async maddeleriYukle() {
    const [maddeler, barkodlar] = await Promise.all([API.maddeler(), API.barkodlar().catch(() => null)]);
    this.maddeler = maddeler;
    if (barkodlar) this.barkodlar = new Map(barkodlar.map(b => [b.barkod, b]));
    $('#dl-maddeler').innerHTML = this.maddeler.filter(m => m.aktif)
      .map(m => `<option value="${esc(m.ad)}">${esc(m.birim)}</option>`).join('');
    return this.maddeler;
  },
  maddeBul(ad) {
    const a = lower(ad);
    return a ? this.maddeler.find(m => lower(m.ad) === a) || null : null;
  },
  maddeById(id) { return this.maddeler.find(m => m.id === id) || null; },
  // Okutulan barkodun maddesi (yoksa madde: null)
  barkodBul(ham) {
    const c = barkodCoz(ham);
    if (!c) return null;
    const b = this.barkodlar.get(c.kod);
    return { ...c, madde: b ? this.maddeById(b.madde_id) : null, icerik: b?.ambalaj_icerik ?? null };
  },
  maddeBarkodlari(id) { return [...this.barkodlar.values()].filter(b => b.madde_id === id); },

  async tedarikcileriYukle() {
    try {
      const list = await API.tedarikciler();
      $('#dl-tedarikciler').innerHTML = list.map(t => `<option value="${esc(t)}"></option>`).join('');
    } catch { /* önemli değil */ }
  }
};
