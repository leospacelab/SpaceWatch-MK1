<p align="center">
  <img src="docs/images/spacelink_icon.png" alt="SpaceWatch & SpaceLink" width="110" />
</p>

<h1 align="center">⌚ SpaceWatch MK1 & 📱 SpaceLink</h1>

<p align="center">
  <strong>Smartwatch Open-Source su LilyGO T-Display-S3 (ESP32-S3) + App Android Companion Flutter con Home Assistant via Tailscale & Telemetria Stampanti 3D</strong>
</p>

<p align="center">
  <a href="https://github.com/leospacelab/SpaceWatch-MK1/releases/tag/v1.0.0"><img alt="Release" src="https://img.shields.io/badge/Release-v1.0.0-00FFD0?style=for-the-badge" /></a>
  <a href="https://www.youtube.com/watch?v=9k5_OPAgQJ8" target="_blank"><img alt="YouTube" src="https://img.shields.io/badge/YouTube-Video%20Build-FF0000?style=for-the-badge&logo=youtube&logoColor=white" /></a>
  <a href="https://makerworld.com/it/models/3750487-diy-smartwatch-android-app-no-coding-needed#profileId-4315336" target="_blank"><img alt="MakerWorld" src="https://img.shields.io/badge/MakerWorld-Case%203D-00AE42?style=for-the-badge&logo=bambulab&logoColor=white" /></a>
  <img alt="License" src="https://img.shields.io/badge/License-MIT-blue?style=for-the-badge" />
  <img alt="Hardware" src="https://img.shields.io/badge/ESP32--S3-LilyGO%20T--Display--S3-orange?style=for-the-badge" />
  <img alt="App" src="https://img.shields.io/badge/Flutter-Android%20BLE-02569B?style=for-the-badge" />
  <img alt="Home Assistant" src="https://img.shields.io/badge/Home%20Assistant-Tailscale%20VPN-41BDF5?style=for-the-badge" />
</p>

---

## 🌐 Quick AI Assistant Overview & Master Prompt (English)

> ### 🤖 Copy & Paste Prompt for any AI (ChatGPT, Claude, Gemini, Antigravity, Cursor)
>
> ```text
> You are an expert embedded C++ (ESP32-S3 / Arduino) and mobile Flutter/Android developer assistant.
> I am working with the "SpaceWatch & SpaceLink" open-source project.
> - SpaceWatch (`firmware/SpaceWatch/SpaceWatch.ino`) is a custom smartwatch built on the LilyGO T-Display-S3 (ESP32-S3, ST7789V 8-bit parallel LCD 320x170, CST816S/CST328 I2C touch on Wire, external DS3231 RTC on Wire1, 8MB OPI PSRAM, 16MB Flash, LittleFS, external torch LED on GPIO 1).
> - SpaceLink (`companion_app/`) is the companion Android app written in Flutter (`io.github.leospacelab.spacelink`), communicating 100% over BLE (custom GATT service UUID `4fafc201-1fb5-459e-8fcc-c5c9c331914b`, MTU 512) and acting as a secure gateway to Home Assistant & 3D printers via Tailscale VPN mesh.
>
> Please read the repository files starting from `docs/AI_AGENT_GUIDE.md`, `docs/WIRING.md`, and this `README.md`.
> Explain to me in detail in English:
> 1. The full system architecture and how SpaceWatch and SpaceLink interact over BLE.
> 2. How to flash the smartwatch quickly using `SpaceWatch_Flasher.exe` (GitHub Releases) or how to compile/customize from source via Arduino CLI / PlatformIO.
> 3. How to install the pre-built APK (`SpaceLink-v1.0.0.apk`) or build/customize the Flutter app from source.
> 4. How to integrate Home Assistant entities (lights, switches, climate, locks, 3D printer telemetry) through Tailscale.
> 5. How to customize pages, 3x3 widget layouts, or troubleshoot build/connectivity/pinout issues.
> ```

> [!NOTE]
> 🇮🇹 **Nota sulla sezione in inglese:** il riquadro sopra permette a sviluppatori internazionali (o a qualsiasi assistente IA) di tradurre, spiegare e navigare istantaneamente l'intero progetto. Documentazione e commenti nativi del progetto sono redatti in italiano.

---

## 🎬 Video Build YouTube & 🖨️ Modello 3D (MakerWorld)

### ▶️ Video Costruzione & Demo (YouTube)

<p align="center">
  <a href="https://www.youtube.com/watch?v=9k5_OPAgQJ8" target="_blank">
    <img src="https://img.youtube.com/vi/9k5_OPAgQJ8/maxresdefault.jpg" alt="Guarda il video SpaceWatch MK1 su YouTube" width="760" />
  </a>
  <br />
  <a href="https://www.youtube.com/watch?v=9k5_OPAgQJ8" target="_blank">
    <img alt="Guarda su YouTube" src="https://img.shields.io/badge/YouTube-Guarda%20il%20Video%20Build-FF0000?style=for-the-badge&logo=youtube&logoColor=white" />
  </a>
</p>

### 🖨️ Case & Componenti Stampabili in 3D (MakerWorld)

<p align="center">
  <a href="https://makerworld.com/it/models/3750487-diy-smartwatch-android-app-no-coding-needed#profileId-4315336" target="_blank">
    <img alt="Scarica il modello 3D su MakerWorld" src="https://img.shields.io/badge/MakerWorld-Scarica%20il%20Case%203D%20(STL%20%2F%203MF)-00AE42?style=for-the-badge&logo=bambulab&logoColor=white" />
  </a>
</p>

---

## 🔌 Schema Cablaggio Hardware (SpaceWatch MK1)

<p align="center">
  <img src="docs/images/wiring_diagram.png" alt="SpaceWatch MK1 — Schema Cablaggio Hardware" width="100%" />
</p>

* **RTC DS3231 (`3.3V` su `Wire1`):** `+` → `3V` · `D` (SDA) → `GPIO 10` · `C` (SCL) → `GPIO 11` · `-` → `G` (GND)
* **Torcia LED esterna:** Anodo (`+`, Rosso) → `GPIO 1` · Catodo (`-`, Nero) → resistore **`22 Ω`** → `G` (GND)
* **Batteria LiPo `3.7V`:** connettore JST `1.25mm` inferiore *(verificare sempre la polarità Rosso `+` / Nero `-` prima di collegarla!)*
* 📖 **Guida completa, pinout di tutti i GPIO e note elettriche:** [`docs/WIRING.md`](docs/WIRING.md) · [`T_Display_S3_schematic.pdf`](docs/T_Display_S3_schematic.pdf)

---

## 📦 Lista Materiali (BOM)

| Qtà | Componente | Specifiche & Note | Link |
|:---:|:---|:---|:---|
| **1×** | **LilyGO T-Display-S3** *(versione Touch)* | ESP32-S3, display IPS 1.9" `320×170`, 8MB OPI PSRAM, 16MB Flash | [LilyGO](https://lilygo.cc/products/t-display-s3?variant=42490279166133) · [AliExpress](https://it.aliexpress.com/item/1005009921738090.html) |
| **1×** | **Batteria LiPo `3.7V` `1100 mAh`** | Dimensioni massime **`49 × 34 × 7 mm`** *(se leggermente più piccola va comunque bene)* | [Amazon](https://www.amazon.it/dp/B08FD39Y5R) |
| **1×** | **Modulo RTC `DS3231`** *(mini 3.3V)* | Modulo compatto I2C da modificare leggermente per l'alloggiamento interno | [Amazon](https://www.amazon.it/dp/B07RDHPYJD) · [AliExpress](https://it.aliexpress.com/item/1005007401701096.html) |
| **12×** | **Inserti filettati a caldo (heat-set)** | Misura **`M2,5 × 3,5 × 2 mm`** | — |
| **8×** | **Viti a testa svasata** | **`M2,5 × 6 mm`** | — |
| **4×** | **Viti a testa svasata** | **`M2,5 × 5 mm`** | — |
| **2×** | **LED a testa piatta `3V` (`Ø 5 mm`)** | Con **1× resistenza da `22 Ω`** | — |
| **1 set** | **Cavi colorati `30 AWG`** | Consigliati molto fini e flessibili per gestirli agevolmente dentro il case | — |
| **1×** | **Foglio grande di pellicola protettiva per schermi** | Da ritagliare su misura come protezione del display | — |
| **1×** | **Cinturino per Apple Watch Ultra** | Versione grande (`49 mm`) | — |
| **q.b.** | **Nastro biadesivo & tubetti termorestringenti** | Per fissaggio interno e isolamento sicuro delle saldature dei cavi | — |

---

## ✨ Caratteristiche Principali

| Area | Funzionalità incluse |
|:---|:---|
| **⌚ Watchface & UI Modulare** | Griglia **3x3** personalizzabile fino a **10 pagine** con widget `1x1`, `2x1`, `3x1`, `1x2` e `3x2`, tema colori personalizzabile in tempo reale e sfondi `320x170` RGB565 su **LittleFS** trasferiti 100% via **BLE**. |
| **⏱️ Utility & Hardware** | Calcolatrice, Timer, Cronometro, **Torcia LED esterna (`GPIO 1`)** con soft-start PWM anti-inrush, tasto fisico laterale dedicato (`GPIO 14`), gestione energetica a 3 profili e **RTC DS3231** esterno su `Wire1` (UTC + fuso orario automatico). |
| **🔔 Notifiche Android** | Inoltro notifiche filtrabile per singola app tramite `SpaceLink Notification Service`, bordo colorato personalizzabile e **pattern LED** dedicati. |
| **🏠 Domotica Home Assistant** | Fino a **45 slot** (`light`, `switch`, `cover`, `climate`, `scene`, `script`, `button`, `input_button`, `lock`/citofoni) accessibili ovunque tramite **Tailscale VPN** senza aprire porte sul router. Token cifrato in **Android KeyStore (AES-256)**. |
| **🖨️ Monitor & Controllo 3D** | Supporto **Bambu Lab** (Cloud Monitor & LAN Mode con Pausa/Riprendi/Stop + AMS temp/umidità + anteprima modello), **Klipper/Moonraker**, **OctoPrint**, **PrusaLink**, **Elegoo** e prefissi custom. |
| **🌤️ Meteo Dual-Channel** | Lettura prioritaria dall'entità `weather.*` di Home Assistant con fallback automatico pubblico **Open-Meteo** (senza API key). |

---

## 🚀 Sezione 1 — Installazione Rapida (Utenti Finali — Zero Setup)

Non serve installare Arduino IDE, Python o Android Studio. Scarica i pacchetti pronti dalla sezione **Releases** su GitHub (colonna destra della pagina principale del repository o aggiungendo `/releases` all'URL):

1. **Flash dello Smartwatch (Windows 10/11):**
   * Scarica **`SpaceWatch_Flasher_Windows_v1.0.0.zip`** ed estrailo in una cartella.
   * Collega il **LilyGO T-Display-S3** al PC con un cavo **USB-C dati**.
   * Avvia **`SpaceWatch_Flasher.exe`** con doppio click (rileva la porta `COM` e scrive bootloader, partizioni, `boot_app0` e firmware in 15 secondi).
   * *(In alternativa è incluso anche [`flasher/flash_spacewatch.bat`](flasher/flash_spacewatch.bat); vedi [`flasher/README.md`](flasher/README.md) per nota Windows SmartScreen e verifica [`SHA256SUMS.txt`](flasher/SHA256SUMS.txt).)*
2. **Installazione App Android SpaceLink:**
   * Scarica **`SpaceLink-v1.0.0.apk`** sullo smartphone Android e installalo.
   * Segui la checklist permessi in [`docs/APP_SETUP.md`](docs/APP_SETUP.md#4-guida-permessi-android-per-lutente-finale) (Bluetooth/Dispositivi vicini, Accesso alle notifiche, Batteria senza restrizioni).
3. **Collegamento Domotica & Stampante 3D (opzionale):**
   * Configura Tailscale e Long-Lived Access Token seguendo [`docs/HOME_ASSISTANT_GUIDE.md`](docs/HOME_ASSISTANT_GUIDE.md).

---

## 🛠️ Sezione 2 — Compilazione e Personalizzazione da Sorgente (Sviluppatori & Maker)

Tutto il codice sorgente completo è incluso nel repository:

* **⌚ Codice Sorgente Firmware (Arduino / PlatformIO):** [`firmware/`](firmware/)
  * Sorgente principale: [`firmware/SpaceWatch/SpaceWatch.ino`](firmware/SpaceWatch/SpaceWatch.ino)
  * Pinout & partizioni: [`pin_config.h`](firmware/SpaceWatch/pin_config.h), [`partitions.csv`](firmware/SpaceWatch/partitions.csv)
  * Guida completa compilazione: [`docs/FIRMWARE_SETUP.md`](docs/FIRMWARE_SETUP.md)
* **📱 Codice Sorgente App Android (Flutter / Kotlin):** [`companion_app/`](companion_app/)
  * 23 moduli Dart in [`companion_app/lib/`](companion_app/lib/) + servizi Android nativi in [`companion_app/android/`](companion_app/android/)
  * Guida completa compilazione & firma keystore: [`docs/APP_SETUP.md`](docs/APP_SETUP.md)
* **🔌 Schema Hardware & Cablaggio Verificato:** [`docs/WIRING.md`](docs/WIRING.md) e [`T_Display_S3_schematic.pdf`](docs/T_Display_S3_schematic.pdf)
* **🤖 Guida Master per Agenti IA (Architettura, BLE UUID/MTU, Widget ID & Troubleshooting):** [`docs/AI_AGENT_GUIDE.md`](docs/AI_AGENT_GUIDE.md)

---

## 🗺️ Struttura del Repository

```text
├── .github/workflows/       # CI GitHub Actions (compilazione firmware ESP32-S3 + flutter analyze/build)
├── companion_app/           # Codice sorgente completo app Android SpaceLink (Flutter + Kotlin)
├── docs/                    # Guide tecniche (AI_AGENT_GUIDE, WIRING, FIRMWARE_SETUP, APP_SETUP, HOME_ASSISTANT_GUIDE)
├── firmware/                # Codice sorgente completo firmware SpaceWatch (Arduino CLI / PlatformIO) + lib/
├── flasher/                 # Sorgente C# SpaceWatch_Flasher.cs, script batch trasparente e checksum SHA256SUMS.txt
├── tools/                   # font_converter.py (conversione font TTF -> header C per TFT_eSPI)
├── LICENSE                  # Licenza MIT
└── THIRD_PARTY_LICENSES.md  # Attribuzioni LilyGO, TFT_eSPI, SensorLib, TouchLib, esptool
```

---

## 📜 Licenza

Rilasciato sotto licenza **MIT** ([`LICENSE`](LICENSE)). Le librerie hardware incluse in `firmware/lib/` e la base hardware LilyGO mantengono le rispettive licenze e attribuzioni originali riportate in [`THIRD_PARTY_LICENSES.md`](THIRD_PARTY_LICENSES.md).
