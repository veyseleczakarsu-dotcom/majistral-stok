@echo off
chcp 65001 >nul
title Majistral Stok
cd /d "%~dp0"
where npm >nul 2>nul
if errorlevel 1 (
  echo Node.js bulunamadi. https://nodejs.org adresinden LTS surumunu kurup tekrar deneyin.
  pause
  exit /b 1
)
if not exist "node_modules\electron" (
  echo Ilk kurulum yapiliyor, birkac dakika surebilir...
  call npm install
  if errorlevel 1 (
    echo Kurulum sirasinda hata olustu.
    pause
    exit /b 1
  )
)
call npm start
