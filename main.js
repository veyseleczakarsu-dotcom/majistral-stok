'use strict';
const { app, BrowserWindow, ipcMain, shell, Menu } = require('electron');
const path = require('path');

let autoUpdater = null;
try { autoUpdater = require('electron-updater').autoUpdater; } catch { /* geliştirme ortamında yoksa sorun değil */ }

let win = null;

function createWindow() {
  win = new BrowserWindow({
    width: 1400,
    height: 900,
    minWidth: 1100,
    minHeight: 700,
    title: 'Majistral Stok',
    backgroundColor: '#f3f5f7',
    show: false,
    webPreferences: {
      preload: path.join(__dirname, 'preload.js'),
      contextIsolation: true,
      nodeIntegration: false,
      sandbox: true,
      spellcheck: false
    }
  });

  if (app.isPackaged) Menu.setApplicationMenu(null);

  win.loadFile(path.join(__dirname, 'src', 'index.html'));
  win.once('ready-to-show', () => { win.maximize(); win.show(); });

  // Dış bağlantılar tarayıcıda açılsın, uygulama içinde başka sayfaya gidilmesin
  win.webContents.setWindowOpenHandler(({ url }) => {
    if (/^https?:\/\//i.test(url)) shell.openExternal(url);
    return { action: 'deny' };
  });
  win.webContents.on('will-navigate', (e, url) => {
    if (!url.startsWith('file://')) e.preventDefault();
  });
}

/*
 * Arka planda güncelleme:
 * - Yeni sürüm yayınlanınca Supabase'teki uygulama_surum tablosu güncellenir; arayüz bunu
 *   5 saniyede bir okur ve check-update ile indirmeyi hemen başlatır.
 * - Yeni sürüm sessizce indirilir, kimseye soru sorulmaz.
 * - Program kapatılınca kendiliğinden yüklenir.
 * - Program gün boyu açık kalıyorsa: ekran boşta iken (personel seçim ekranında,
 *   kaydedilmemiş iş yokken) arayüz isteğiyle sessizce yüklenip yeniden açılır.
 */
let indirilenSurum = null;

function setupUpdater() {
  if (!app.isPackaged || !autoUpdater) return;
  autoUpdater.autoDownload = true;
  autoUpdater.autoInstallOnAppQuit = true;
  autoUpdater.on('update-downloaded', (info) => {
    indirilenSurum = info.version;
    if (win && !win.isDestroyed()) win.webContents.send('update-ready', info.version);
  });
  autoUpdater.on('error', (err) => {
    console.error('Güncelleme hatası:', err?.message || err);
    // Arayüz bir süre sonra yeniden denesin
    if (win && !win.isDestroyed()) win.webContents.send('update-error', String(err?.message || err));
  });
  const kontrol = () => autoUpdater.checkForUpdates().catch(() => {});
  kontrol();
  setInterval(kontrol, 60 * 60 * 1000);   // yedek: saatte bir (asıl tetik Supabase'ten 5 sn'de bir)
}

// IPC yalnızca programın kendi penceresinin ana çerçevesinden (yerel dosya) kabul edilir
function guvenliGonderen(e) {
  const f = e.senderFrame;
  return !!(win && !win.isDestroyed() && e.sender === win.webContents && f && f === win.webContents.mainFrame &&
            typeof f.url === 'string' && f.url.startsWith('file://'));
}
const guvenli = (ad, fn) => ipcMain.handle(ad, (e, ...a) => {
  if (!guvenliGonderen(e)) throw new Error('Yetkisiz istek');
  return fn(...a);
});

guvenli('app-version', () => app.getVersion());
guvenli('update-status', () => indirilenSurum);
let kontrolSuruyor = false;
guvenli('check-update', async () => {
  if (!app.isPackaged || !autoUpdater || kontrolSuruyor || indirilenSurum) return false;
  kontrolSuruyor = true;
  try { await autoUpdater.checkForUpdates(); } catch { /* sonraki denemede */ }
  finally { kontrolSuruyor = false; }
  return true;
});
guvenli('install-update', () => {
  if (indirilenSurum && autoUpdater) setImmediate(() => autoUpdater.quitAndInstall(true, true));
  return !!indirilenSurum;
});

if (!app.requestSingleInstanceLock()) {
  app.quit();
} else {
  app.on('second-instance', () => {
    if (win) { if (win.isMinimized()) win.restore(); win.focus(); }
  });
  app.whenReady().then(() => { createWindow(); setupUpdater(); });
  app.on('window-all-closed', () => app.quit());
}
