@echo off
setlocal enabledelayedexpansion
title SpaceWatch Flasher Script (LilyGO T-Display-S3)

echo ========================================================
echo   SPACEWATCH FLASHER (Script Batch Trasparente)
echo ========================================================
echo.

set "BASE_DIR=%~dp0"
set "BIN_DIR=%BASE_DIR%bin"
set "ESPTOOL=%BIN_DIR%\esptool.exe"

if not exist "%ESPTOOL%" (
    where esptool.exe >nul 2>&1
    if errorlevel 1 (
        echo [ERRORE] esptool.exe non trovato in "%BIN_DIR%" ne' nel PATH.
        echo Scarica il pacchetto SpaceWatch_Flasher_Windows_v1.0.0.zip dalle GitHub Releases.
        pause
        exit /b 1
    )
    set "ESPTOOL=esptool.exe"
)

for %%F in (bootloader.bin partitions.bin boot_app0.bin spacewatch.bin) do (
    if not exist "%BIN_DIR%\%%F" (
        echo [ERRORE] File mancante: "%BIN_DIR%\%%F"
        echo Assicurati di aver estratto la cartella bin\ dalle GitHub Releases.
        pause
        exit /b 1
    )
)

echo Porte seriali disponibili:
powershell -NoProfile -Command "Get-CimInstance Win32_PnPEntity | Where-Object { $_.Name -match '\(COM\d+\)' } | ForEach-Object { '  - ' + $_.Name }"
echo.

set /p PORT="Inserisci la porta COM dello smartwatch (es. COM5): "
if "%PORT%"=="" (
    echo Operazione annullata.
    pause
    exit /b 1
)

echo.
echo Avvio flashing su %PORT% a 921600 baud...
"%ESPTOOL%" --chip esp32s3 --port "%PORT%" --baud 921600 --before default_reset --after hard_reset ^
  write_flash -z --flash_mode dio --flash_freq 80m --flash_size 16MB ^
  0x0 "%BIN_DIR%\bootloader.bin" ^
  0x8000 "%BIN_DIR%\partitions.bin" ^
  0xe000 "%BIN_DIR%\boot_app0.bin" ^
  0x10000 "%BIN_DIR%\spacewatch.bin"

if errorlevel 1 (
    echo.
    echo [WARN] Tentativo a 921600 fallito. Riprovo a 460800 baud...
    "%ESPTOOL%" --chip esp32s3 --port "%PORT%" --baud 460800 --before default_reset --after hard_reset ^
      write_flash -z --flash_mode dio --flash_freq 80m --flash_size 16MB ^
      0x0 "%BIN_DIR%\bootloader.bin" ^
      0x8000 "%BIN_DIR%\partitions.bin" ^
      0xe000 "%BIN_DIR%\boot_app0.bin" ^
      0x10000 "%BIN_DIR%\spacewatch.bin"
)

if errorlevel 1 (
    echo.
    echo [ERRORE] Flashing non riuscito. Prova a tenere premuto BOOT, premere RESET e riprovare.
) else (
    echo.
    echo [OK] Flashing completato! Lo smartwatch si sta riavviando.
)
pause

