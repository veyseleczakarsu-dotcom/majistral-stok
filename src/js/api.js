'use strict';
/* Supabase bağlantısı ve tüm veri işlemleri */

const CFG = window.APP_CONFIG || {};
const CONFIG_OK = !!(CFG.SUPABASE_URL && CFG.SUPABASE_ANON_KEY && !CFG.SUPABASE_URL.includes('XXXX') && window.supabase);

const PERSONEL_ALANLARI = 'id, ad, aktif, yonetici, pin_var, olusturma';

const sb = CONFIG_OK
  ? window.supabase.createClient(CFG.SUPABASE_URL, CFG.SUPABASE_ANON_KEY, { auth: { persistSession: true, autoRefreshToken: true } })
  : null;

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
  return m;
}

async function q(promise) {
  const { data, error } = await promise;
  if (error) throw new Error(hataMesaji(error));
  return data;
}

// Yerel tarih (YYYY-MM-DD) → o günün başlangıcı (ISO, UTC)
const gunBasi = s => parseDate(s).toISOString();
const ertesiGun = s => { const d = parseDate(s); d.setDate(d.getDate() + 1); return d.toISOString(); };

const API = {
  // --- Maddeler / stok ---
  maddeler: () => q(sb.from('v_stok').select('*').order('ad')),
  maddeEkle: m => q(sb.from('maddeler').insert(m).select().single()),
  maddeGuncelle: (id, m) => q(sb.from('maddeler').update(m).eq('id', id).select().single()),
  maddeSil: id => q(sb.from('maddeler').delete().eq('id', id)),
  partiler: id => q(sb.from('partiler').select('*, faturalar!partiler_fatura_id_fkey(fatura_no, tedarikci, tarih)')
    .eq('madde_id', id).order('giris_tarihi', { ascending: false }).order('olusturma', { ascending: false })),
  hareketler: (id, limit = 200) => q(sb.from('stok_hareketleri')
    .select('*, majistraller!stok_hareketleri_majistral_id_fkey(no, ad), faturalar!stok_hareketleri_fatura_id_fkey(fatura_no, tedarikci), partiler!stok_hareketleri_parti_id_fkey(parti_no)')
    .eq('madde_id', id).order('tarih', { ascending: false }).order('id', { ascending: false }).limit(limit)),
  stokDuzelt: p => q(sb.rpc('stok_duzelt', { ...p, p_personel: Store.personel })),

  // --- Faturalar ---
  faturalar: () => q(sb.from('faturalar').select('*, partiler!partiler_fatura_id_fkey(count)')
    .order('tarih', { ascending: false }).order('olusturma', { ascending: false }).limit(1000)),
  fatura: id => q(sb.from('faturalar').select('*, partiler!partiler_fatura_id_fkey(*, maddeler!partiler_madde_id_fkey(ad, birim))').eq('id', id).single()),
  faturaKaydet: p => q(sb.rpc('fatura_kaydet', { p: { ...p, personel: Store.personel } })),
  faturaSil: id => q(sb.rpc('fatura_sil', { p_id: id })),
  async tedarikciler() {
    const d = await q(sb.from('faturalar').select('tedarikci').order('tedarikci').limit(2000));
    return [...new Set(d.map(x => x.tedarikci))];
  },

  // --- Majistral ---
  majistralKaydet: p => q(sb.rpc('majistral_kaydet', { p: { ...p, personel: Store.personel } })),
  majistraller({ bas, bit } = {}) {
    let r = sb.from('majistraller').select('*').order('tarih', { ascending: false }).limit(2000);
    if (bas) r = r.gte('tarih', gunBasi(bas));
    if (bit) r = r.lt('tarih', ertesiGun(bit));
    return q(r);
  },
  majistral: id => q(sb.from('majistraller').select('*, majistral_kalemleri!majistral_kalemleri_majistral_id_fkey(*, maddeler!majistral_kalemleri_madde_id_fkey(ad, birim))').eq('id', id).single()),
  majistralIptal: id => q(sb.rpc('majistral_iptal', { p_id: id, p_personel: Store.personel })),

  // --- Şablonlar ---
  sablonlar: () => q(sb.from('sablonlar').select('*, sablon_kalemleri!sablon_kalemleri_sablon_id_fkey(*, maddeler!sablon_kalemleri_madde_id_fkey(ad, birim))').order('ad')),
  sablonKaydet: p => q(sb.rpc('sablon_kaydet', { p })),
  sablonSil: id => q(sb.from('sablonlar').delete().eq('id', id)),

  // --- Personel ---
  personeller: () => q(sb.from('personel').select(PERSONEL_ALANLARI).eq('aktif', true).order('olusturma')),
  personelEkle: ad => q(sb.from('personel').insert({ ad }).select(PERSONEL_ALANLARI).single()),
  personelSil: id => q(sb.from('personel').update({ aktif: false }).eq('id', id)),
  personelYonetici: (id, yonetici) => q(sb.from('personel').update({ yonetici }).eq('id', id)),
  pinDogrula: (id, pin) => q(sb.rpc('personel_pin_dogrula', { p_id: id, p_pin: pin })),
  async pinAyarla(hedef, yeni) {
    const r = await q(sb.rpc('personel_pin_ayarla', { p_hedef: hedef, p_yeni: yeni || '', p_yetkili: Store.personelId, p_yetkili_pin: Store.pin }));
    if (r === 'pin hatali') throw new Error('Yetkili PIN doğrulanamadı. Personeli değiştirip PIN\'inizle yeniden giriş yapın.');
    return r;
  },

  // --- Yedek: tüm tabloları sayfa sayfa indirir ---
  async tumunuOku(tablo, alanlar = '*') {
    const sonuc = [];
    for (let i = 0; ; i += 1000) {
      const d = await q(sb.from(tablo).select(alanlar).range(i, i + 999));
      sonuc.push(...d);
      if (d.length < 1000) return sonuc;
    }
  },

  // --- Sürüm ---
  yayindakiSurum: async () => (await q(sb.from('uygulama_surum').select('surum').eq('id', 1).maybeSingle()))?.surum || null,

  // --- Ayarlar ---
  async ayarlar() {
    const d = await q(sb.from('ayarlar').select('*'));
    const o = {};
    d.forEach(r => { o[r.anahtar] = r.deger; });
    return o;
  },
  ayarKaydet: (anahtar, deger) => q(sb.from('ayarlar').upsert({ anahtar, deger: String(deger) }))
};

/* Uygulama genelinde paylaşılan önbellek */
const Store = {
  user: null,
  personel: '',        // ekranda seçili çalışan
  personelId: null,
  yonetici: false,
  pin: null,           // seçilen kişinin doğrulanmış PIN'i (yalnızca bellekte)
  personeller: [],
  maddeler: [],
  ayarlar: { kar_orani: '50', kdv_orani: '20', skt_uyari_gun: '90' },

  get sktUyariGun() { return Number(this.ayarlar.skt_uyari_gun) || 90; },

  async maddeleriYukle() {
    this.maddeler = await API.maddeler();
    $('#dl-maddeler').innerHTML = this.maddeler.filter(m => m.aktif)
      .map(m => `<option value="${esc(m.ad)}">${esc(m.birim)}</option>`).join('');
    return this.maddeler;
  },
  maddeBul(ad) {
    const a = lower(ad);
    return a ? this.maddeler.find(m => lower(m.ad) === a) || null : null;
  },
  maddeById(id) { return this.maddeler.find(m => m.id === id) || null; },

  async tedarikcileriYukle() {
    try {
      const list = await API.tedarikciler();
      $('#dl-tedarikciler').innerHTML = list.map(t => `<option value="${esc(t)}"></option>`).join('');
    } catch { /* önemli değil */ }
  }
};
