# ⌚ SpaceWatch Firmware (ESP32-S3 / LilyGO T-Display-S3)

Codice sorgente del firmware per smartwatch basato su **LilyGO T-Display-S3**.

## Contenuto
* `SpaceWatch/SpaceWatch.ino` — Sorgente principale firmware (BLE GATT `SpaceWatch`, griglia 3x3 fino a 10 pagine, sfondi LittleFS, DS3231 UTC, calcolatrice, timer, cronometro, torcia PWM GPIO 1, widget domotica HA e stampanti 3D).
* `SpaceWatch/pin_config.h` — Definizione pin hardware.
* `SpaceWatch/partitions.csv` — Tabella partizioni Flash 16MB (`app0` 2.5 MB + `spiffs`/LittleFS + `coredump`).
* `lib/` — Driver locali configurati (`TFT_eSPI` Setup206, `SensorLib`, `TouchLib`).
* `boards/` & `platformio.ini` — Configurazione PlatformIO.
* `build.ps1` — Script rapido Windows per `arduino-cli`.

## Compilazione & Flash
* **Per utenti finali (senza installare IDE):** vedi [`../flasher/README.md`](../flasher/README.md) e scarica lo ZIP dalle GitHub Releases.
* **Per sviluppatori / personalizzazioni:** segui la guida completa in [`../docs/FIRMWARE_SETUP.md`](../docs/FIRMWARE_SETUP.md) e le regole architetturali in [`../docs/AI_AGENT_GUIDE.md`](../docs/AI_AGENT_GUIDE.md).

Comandi rapidi su Windows (`arduino-cli` + `esp32:esp32@2.0.14` + `RTClib` + `Adafruit BusIO`):
```powershell
powershell -ExecutionPolicy Bypass -File .\build.ps1
powershell -ExecutionPolicy Bypass -File .\build.ps1 -Upload -Port COM5
```

