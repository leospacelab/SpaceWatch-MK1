# 🤖 Guida Master per Sviluppatori & Agenti IA (`AI_AGENT_GUIDE.md`)

Questo documento è la guida di riferimento tecnico per comprendere, compilare, estendere e fare debugging su **SpaceWatch** (firmware ESP32-S3) e **SpaceLink** (app companion Android/Flutter) senza introdurre regressioni hardware, grafiche o di connettività.

---

## 📋 Master Prompt Copia-e-Incolla per Agenti IA

### 🇬🇧 English Master Prompt (for international users / any AI assistant)

```text
You are an expert embedded C++ (ESP32-S3 / Arduino) and mobile Flutter/Android developer assistant.
I am working on the "SpaceWatch & SpaceLink" open-source project.
- SpaceWatch (`firmware/SpaceWatch/SpaceWatch.ino`) runs on the LilyGO T-Display-S3 (ESP32-S3, 320x170 ST7789V 8-bit parallel LCD, CST816S/CST328 I2C touch on Wire, external DS3231 RTC on Wire1, 8MB OPI PSRAM, 16MB Flash, LittleFS, external torch LED on GPIO 1).
- SpaceLink (`companion_app/`) is a Flutter/Kotlin Android app (`io.github.leospacelab.spacelink`) communicating 100% over BLE (custom GATT service UUID `4fafc201-1fb5-459e-8fcc-c5c9c331914b`, MTU 512) and acting as a secure gateway to Home Assistant / 3D printers via Tailscale VPN.

Before modifying any file, strictly read `docs/AI_AGENT_GUIDE.md` and `docs/WIRING.md`.
Respect these non-negotiable constraints:
1. Keep `TFT_eSPI` configured for 8-bit parallel `Setup206_LilyGo_T_Display_S3.h`, `PSRAM=opi`, `FlashSize=16M`, `upload.maximum_size=2621440`, and `partitions.csv`.
2. Preserve Flash-to-PSRAM SRAM chunked loading (`sramBuf[2048]`) and scanline rendering (`lineBuf[320]`) to avoid MSPI bus collisions and heap exhaustion.
3. Keep Android Gradle 8.5 / AGP 8.2.0 / Kotlin 1.8.22 / NDK 25.1.8937393 and keep widget IDs (`0..79`) synchronized between `SpaceWatch.ino` and `companion_app/lib/layout_editor.dart` + `ha_models.dart`.

Explain what you plan to change before editing, and list exact affected files and line impacts.
```

### 🇮🇹 Master Prompt in Italiano (per Antigravity, Cursor, Claude, ChatGPT, Gemini)

```text
Sei un assistente esperto in firmware embedded ESP32-S3 (C++/Arduino) e sviluppo mobile Flutter/Kotlin.
Sto lavorando sul progetto open-source "SpaceWatch & SpaceLink":
- Firmware smartwatch: `firmware/SpaceWatch/SpaceWatch.ino` (LilyGO T-Display-S3, ST7789V parallelo 8-bit 320x170, touch I2C CST816S/CST328 su Wire, RTC DS3231 su Wire1, 8MB OPI PSRAM, 16MB Flash, LittleFS, torcia LED esterna GPIO 1).
- Companion app Flutter/Android: `companion_app/` (`io.github.leospacelab.spacelink`), comunicazione 100% BLE (GATT custom `4fafc201-...`, MTU 512) per layout 10 pagine, sfondi RGB565, notifiche Android, meteo e ponte domotico Home Assistant / stampanti 3D via Tailscale.

Prima di modificare il codice leggi `docs/AI_AGENT_GUIDE.md` e `docs/WIRING.md` e rispetta sempre le Regole d'Oro (display parallelo `Setup206`, `PSRAM=opi`, `partitions.csv`, lettura Flash->SRAM->PSRAM, scanline `lineBuf[320]`, Gradle 8.5 / AGP 8.2.0 e allineamento Widget ID `0..79` tra firmware e app).
```

---

## 🗂️ Mappa Reale dei Sorgenti

### 1. Firmware ESP32-S3 (`firmware/`)
| Percorso | Ruolo |
|:---|:---|
| `firmware/SpaceWatch/SpaceWatch.ino` | Firmware completo (~8.370 righe): UI griglia 3x3 a 10 pagine, widget, BLE GATT server FreeRTOS queue, LittleFS sfondi, RTC DS3231, power management e torcia |
| `firmware/SpaceWatch/pin_config.h` | Mappatura GPIO display 8-bit, touch, `PIN_POWER_ON`, batteria ADC, RTC (`10`/`11`) e `PIN_EXTERNAL_LED` (`1`) |
| `firmware/SpaceWatch/partitions.csv` | Tabella partizioni 16MB: `app0` (`0x280000` = 2,5 MB), `spiffs`/LittleFS (`0x160000` = 1,375 MB), `coredump` (`0x10000`) |
| `firmware/lib/TFT_eSPI/` | Driver display `2.5.0` preconfigurato su `User_Setups/Setup206_LilyGo_T_Display_S3.h` |
| `firmware/lib/SensorLib/` | Driver `0.2.0` per touch capacitivo (`TouchDrvCSTXXX.hpp`) |
| `firmware/lib/TouchLib/` | Libreria touch I2C di supporto |
| `firmware/platformio.ini` & `boards/` | Configurazione PlatformIO (`src_dir = SpaceWatch`, board `lilygo-t-displays3`) |
| `firmware/build.ps1` | Script PowerShell portatile per compilazione/upload via `arduino-cli` |

### 2. Companion App Flutter & Android (`companion_app/`)
| Modulo | Ruolo |
|:---|:---|
| `lib/main.dart`, `theme.dart`, `strings_i18n.dart` | Entrypoint `MultiProvider` + `ForegroundTask`, temi Dark/Light, localizzazione IT/EN |
| `lib/home_screen.dart`, `home_tab.dart`, `settings_tab.dart` | Shell a 5 schede, stato connessione/RTC, profili energetici, timeout, wake mode, lingua |
| `lib/ble_manager.dart` | GATT Client BLE (`flutter_blue_plus`), auto-reconnect, coda TX serializzata `_bleWriteChain`, chunking upload/download |
| `lib/settings_manager.dart` | Stato globale `ChangeNotifier`, `SharedPreferences`, KeyStore AES-256 (`flutter_secure_storage`) per Token HA, 45 slot HA, polling meteo/3D |
| `lib/layout_editor.dart` | Editor visuale griglia 3x3 fino a 10 pagine (`maxPages = 10`), blocchi multi-cella (1x2, 2x1, 3x1, 3x2) e D-Pad |
| `lib/background_gallery.dart`, `background_editor.dart`, `background_cache_manager.dart` | Galleria sfondi BLE su LittleFS, crop/filtri e conversione RGB565, cache locale miniature |
| `lib/theme_colors_screen.dart`, `quick_settings_editor.dart`, `scrolling_text.dart` | Editor palette colori RGB565 live, configuratore pulsanti Quick Settings, widget testo scorrevole |
| `lib/ha_screen.dart`, `ha_models.dart`, `ha_service_executor.dart` | UI domotica + stampanti 3D, parser entità/Bambu/Klipper/OctoPrint, client HTTP/HTTPS REST con sicurezza TLS su host privati |
| `lib/weather_service.dart` | Meteo dual-channel (prioritario Home Assistant `weather.*`, fallback `api.open-meteo.com`) |
| `lib/notifications_screen.dart`, `notification_listener_manager.dart`, `notification_models.dart`, `background_service_manager.dart` | Filtri notifiche per app, pattern LED, bridge nativo Android `NotificationListenerService`, foreground service |
| `android/app/src/main/kotlin/io/github/leospacelab/spacelink/` | `MainActivity.kt` (MethodChannel/EventChannel, `getInstalledApps`, `openTailscale`) & `WatchNotificationListenerService.kt` |

---

## ⚙️ Regole d'Oro di Compilazione & Architettura

### A. Firmware ESP32-S3 (Non Violare!)
1. **Bus Display Parallelo 8-bit (NO SPI standard):**
   - Il LilyGO T-Display-S3 usa ST7789V su bus parallelo 8-bit (`GPIO 39..48`, `WR 8`, `RD 9`, `CS 6`, `DC 7`, `RES 5`, `BL 38`). `firmware/lib/TFT_eSPI/User_Setup_Select.h` punta a `Setup206_LilyGo_T_Display_S3.h`: **non sostituirlo** con configurazioni SPI.
2. **PSRAM OPI Obbligatoria (`PSRAM=opi`):**
   - Lo sfondo fullscreen `320x170` RGB565 richiede un buffer persistente `customBgPool` da **108.800 byte** allocato via `ps_malloc` in PSRAM. Compilare senza PSRAM OPI causa crash o schermata nera/corrotta.
3. **Collisione Hardware MSPI (Flash $\rightarrow$ SRAM $\rightarrow$ PSRAM):**
   - Su ESP32-S3, leggere direttamente da `LittleFS` (SPI Flash) dentro un puntatore PSRAM causa errori di bus MSPI / schermata nera. In `loadCustomBg()`, la lettura deve sempre passare prima da un buffer intermedio in SRAM interna (`uint8_t sramBuf[2048]`) e poi essere copiata con `memcpy` in `customBgPool`.
4. **Rendering Scanline (`lineBuf[320]`):**
   - Per disegnare rettangoli/blocchi semitrasparenti sullo sfondo, `drawAlphaRoundRect` usa un buffer riga per riga su stack (`uint16_t lineBuf[320]`, max 640 byte) invece di uno sprite fullscreen (~101 KB). Non reintrodurre sprite fullscreen per non saturare la heap interna insieme allo stack BLE.
5. **Partizioni, Core & Flag di Flash:**
   - Core Arduino testato: **`esp32:esp32` v2.0.14** + librerie **`RTClib` (2.1.4)** e **`Adafruit BusIO` (1.17.4)**.
   - FQBN obbligatorio: `esp32:esp32:esp32s3:CDCOnBoot=cdc,FlashSize=16M,PSRAM=opi,FlashMode=qio` con `--build-property "upload.maximum_size=2621440"`.
   - In `esptool write_flash` su ESP32-S3 (come definito da `boards.txt` del core 2.0.14), il bootloader va all'offset **`0x0`** (non `0x1000`) con flag `--flash_mode dio --flash_freq 80m --flash_size 16MB`.
6. **Power Latch & Torcia Anti-Inrush:**
   - `PIN_POWER_ON` (`GPIO 15`) mantiene attivo il MOSFET di alimentazione a batteria e viene bloccato con `gpio_hold_en` fin dal boot e in standby.
   - `PIN_EXTERNAL_LED` (`GPIO 1`) usa rampa PWM quadratica soft-start (`setExternalLedSafe`) per evitare picchi di corrente che farebbero scattare il brownout detector su batteria LiPo.

### B. Companion App Flutter & Android
1. **Toolchain Gradle / SDK bloccata:**
   - **Gradle `8.5`**, **AGP `8.2.0`**, **Kotlin `1.8.22`**, **NDK `25.1.8937393`**, `minSdkVersion 21`. Non aggiornare a Gradle 9.x o AGP 9.x senza riallineare `flutter_blue_plus` e `flutter_foreground_task`.
   - `android/build.gradle` include una rimozione difensiva di `ANDROID_PREFS_ROOT` per evitare conflitti di cache su Windows.
2. **Protocollo BLE Reale (Post-FASE 49.7 — 100% BLE):**
   - **Service UUID:** `4fafc201-1fb5-459e-8fcc-c5c9c331914b`
   - **TX (App $\rightarrow$ Watch):** `beb5483e-36e1-4688-b7f5-ea07361b26a8` (`WRITE` e `WRITE_NR`)
   - **RX (Watch $\rightarrow$ App):** `beb5483f-36e1-4688-b7f5-ea07361b26a8` (`READ` + `NOTIFY`)
   - **MTU & Chunking:** l'app negozia `requestMtu(512)`. Lato ESP32 `bleSendResponse()` spezza stringhe lunghe in chunk fino a `500` byte; miniature `GET_THUMB:` viaggiano a pacchetti di `80` pixel; download `GET_BG_CHUNK:` max `100` pixel; upload immagini sfondi da Flutter (`uploadBackgroundBle`) invia chunk da `96` byte (`48` pixel = `192` hex char) attendendo `OK:CHUNK`.
   - **Nome Dispositivo & Retrocompatibilità:** il firmware fa advertising come `"SpaceWatch"`, mentre `ble_manager.dart` accetta sia `"spacewatch"` sia `"smartclock"`. Il namespace NVS resta `"smartclock"` per preservare le configurazioni degli orologi già in uso.
3. **Sicurezza & Permessi:**
   - Token Home Assistant cifrato in Android KeyStore AES-256 (`flutter_secure_storage`).
   - `HaServiceExecutor.createHttpClient` tollera certificati self-signed **solo** su IP privati/LAN/subnet Tailscale `100.64.0.0/10` e `.local`, imponendo verifica TLS rigorosa sui domini HTTPS pubblici.
   - `WatchNotificationListenerService.kt` non deve mai loggare titolo o testo delle notifiche in `Log.d`.

---

## 🧩 Tabella Widget ID (`WidgetType`) & Comandi BLE

Ogni cella della griglia 3x3 (9 celle per pagina, max `MAX_PAGES = 10`) memorizza un intero impacchettato `(fontIdx << 8) | widgetType`.

| ID | Costante (`SpaceWatch.ino`) | Dimensione | Funzione |
|:---:|:---|:---:|:---|
| `0` | `W_EMPTY` | 1x1 | Cella vuota |
| `1` | `W_CLOCK` | 1x1 | Orologio compatto |
| `2` | `W_BATTERY` | 1x1 | Batteria icona + % |
| `3` | `W_DATE` | 1x1 | Data compatta |
| `4` | `W_SETTINGS_APP` | 1x1 | Scorciatoia Impostazioni |
| `5` | `W_APPGRID_APP` | 1x1 | Scorciatoia Griglia App |
| `6` | `W_STATS` | 1x1 | Statistiche sistema |
| `8` | `W_CALC` | 1x1 | Calcolatrice |
| `9` | `W_CLOCK_LONG` | 2x1 / 3x1 | Orologio esteso con secondi |
| `10` | `W_HIDDEN` | - | Cella occupata da widget multi-blocco |
| `11` | `W_DAY_LONG` | 2x1 / 3x1 | Giorno e data estesi |
| `12` | `W_YEAR` | 1x1 | Anno corrente |
| `13` | `W_TIMER_APP` | 1x1 | Timer |
| `14` | `W_STOPWATCH_APP` | 1x1 | Cronometro |
| `15` | `W_3D_PRINTER_CLOUD` | 3x2 | Dashboard Stampante 3D Cloud (sola lettura) |
| `16` | `W_3D_PRINTER_FULL` | 3x2 | Dashboard Stampante 3D LAN (con Stop/Pausa/Riprendi) |
| `17` | `W_ANALOG_1X2` | 1x2 | Orologio Analogico |
| `18` | `W_WEATHER_1X2` | 1x2 | Meteo compatto |
| `19` | `W_DIGITAL_3X2` | 3x2 | Orologio Digitale Fullscreen |
| `20..64` | `W_HA_BASE..W_HA_MAX` | 1x1 / 2x1 / 3x1 | 45 slot Domotica Home Assistant (`20 + slot`) |
| `70` | `W_3D_MODEL_3X1` | 3x1 | Nome modello 3D + barra progresso |
| `71` | `W_3D_ETA_2X1` | 2x1 | Tempo rimanente e stato stampante |
| `72` | `W_3D_TEMPS_1X1` | 1x1 | Temperature ugello/piatto |
| `73` | `W_3D_LAYER_1X1` | 1x1 | Layer corrente / totale |
| `74` | `W_3D_AMS_TEMP` | 1x1 | Temperatura interna AMS |
| `75` | `W_3D_AMS_HUMIDITY` | 1x1 | Umidità interna AMS (% RH) |
| `76` | `W_3D_ALL_TEMPS_V` | 1x3 | Colonna multi-temperatura verticale |
| `77` | `W_3D_STATUS_2X1` | 2x1 | Modello e stato compatto 2x1 |
| `78` | `W_BATTERY_BAR` | 1x1 | Batteria solo barra |
| `79` | `W_BATTERY_PCT` | 1x1 | Batteria solo percentuale grande |

### Comandi BLE Principali (`processBleCommand`)
* **Tempo & Configurazione:** `SYNC_TIME:...`, `GET_SETTINGS`, `SET:<key>:<val>`, `SET_PWR_MODE:<0|1|2>`, `SET_BLOCK_CFG:<rad>:<gap>:<alpha>`
* **Layout & Quick Settings:** `GET_LAYOUT`, `SAVE_LAYOUT:<numPages>|<home>|...`, `GET_QS_CONFIG`, `SAVE_QS_CONFIG:...`
* **Colori & Sfondi LittleFS:** `GET_COLORS`, `ADD_COLOR:`, `RENAME_COLOR:`, `DEL_COLOR:`, `GET_BG_LIST`, `SET_BG:`, `REMOVE_BG:`, `CLEAR_BG`, `SET_SOLID_BG:`, `GET_THUMB:`, `GET_BG_CHUNK:`, `DOWNLOAD_BG:`, `UPLOAD_BG_START:`, `UPLOAD_BG_DATA:`, `UPLOAD_BG_END`
* **Domotica, Meteo, Notifiche & Stampante 3D:** `HA_CFG:`, `HA_ACK:`, `NOTIF:`, `WEATHER_DATA:`, `PRINT_DATA:`, `PRINT_NAME:`, `PRINT_MODEL:`, `PRINT_THUMB_START:`, `PRINT_THUMB_DATA:`, `PRINT_THUMB_END` (e da watch $\rightarrow$ app: `HA_TRIG:<slot>`, `PRINT_CMD:<PAUSE|RESUME|STOP>`)

### Come aggiungere un nuovo Widget senza rompere nulla
1. Scegli il primo ID libero (es. `80`, evitando gli intervalli `20..64` riservati a HA).
2. Aggiungi l'enum in `SpaceWatch.ino` (`enum WidgetType`), implementa il rendering nella funzione di disegno della cella e l'eventuale tap handler.
3. Aggiungi la stessa costante/descrizione/dimensione in `companion_app/lib/ha_models.dart` e nel catalogo blocchi di `companion_app/lib/layout_editor.dart` (assicurando che le celle adiacenti occupate vengano marcate `W_HIDDEN = 10` per blocchi > 1x1).
4. Aggiorna prima il firmware sull'orologio e poi ricompila SpaceLink.

---

## 🩺 Troubleshooting Tree (Risoluzione Rapida Errori)

```text
├── Schermo nero dopo flash / sfondo corrotto
│   ├── Verifica flag compilazione: `PSRAM=opi`, `FlashSize=16M`, `--flash_mode dio`
│   ├── Verifica pin backlight `GPIO 38` (`PIN_LCD_BL`) e `PIN_POWER_ON` (`GPIO 15`)
│   └── Se accade solo caricando uno sfondo: verifica lettura a chunk via `sramBuf[2048]` in `loadCustomBg()`
├── Touch non risponde o assi invertiti
│   ├── Verifica pin in `pin_config.h`: `SDA=18`, `SCL=17`, `INT=16`, `RES=21` (INT e RES non invertiti!)
│   ├── Verifica calibrazione rotazione in `docs/TOUCH_CALIBRATION_REFERENCE.md`
│   └── Controlla `SensorLib` in `firmware/lib/` e define `-DTOUCH_MODULES_CST_SELF`
├── SpaceLink non trova SpaceWatch via BLE
│   ├── Verifica su Android 12+ permesso "Dispositivi nelle vicinanze" + Bluetooth attivo
│   ├── Verifica su SpaceWatch che `BLE ON` sia attivo (Quick Settings o menu Impostazioni)
│   └── Verifica che `ble_manager.dart` accetti sia `"spacewatch"` sia `"smartclock"`
├── Errore compilazione Firmware (`arduino-cli` / PlatformIO)
│   ├── Installa Core `esp32:esp32` 2.0.14 + librerie `RTClib` (2.1.4) e `Adafruit BusIO` (1.17.4)
│   ├── Verifica di passare `--libraries firmware/lib` e `--build-property "upload.maximum_size=2621440"`
│   └── Su Windows ExecutionPolicy bloccata: usa `powershell -ExecutionPolicy Bypass -File .\build.ps1`
└── Errore compilazione App Flutter (`companion_app`)
    ├── Abilita Windows Developer Mode (`start ms-settings:developers`) per i symlink dei plugin
    ├── Non abbassare Gradle (< 8.5) o AGP (< 8.2.0); verifica JDK 17/21 in `JAVA_HOME`
    └── Per build release firmata: crea `android/key.properties` partendo da `android/key.properties.example`
```

