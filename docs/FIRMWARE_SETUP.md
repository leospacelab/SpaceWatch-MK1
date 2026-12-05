# 🛠️ Guida Compilazione & Personalizzazione Firmware (`FIRMWARE_SETUP.md`)

Questa guida spiega come compilare, modificare e caricare da codice sorgente il firmware **SpaceWatch** per **LilyGO T-Display-S3** (ESP32-S3 16MB Flash / 8MB OPI PSRAM).

> Se vuoi solo installare il firmware pronto in 1 click su Windows senza compilare nulla, usa il pacchetto in [`../flasher/README.md`](../flasher/README.md).

---

## 📦 Struttura della Cartella `firmware/`

```text
firmware/
├── SpaceWatch/
│   ├── SpaceWatch.ino          # Sketch principale ESP32-S3
│   ├── pin_config.h            # Mappatura GPIO display, touch, RTC e torcia LED
│   └── partitions.csv          # Tabella partizioni 16MB (app0 2.5MB + LittleFS + coredump)
├── boards/
│   └── lilygo-t-displays3.json # Board custom per PlatformIO
├── lib/                        # Librerie locali già configurate (con relative LICENSE):
│   ├── TFT_eSPI/               # v2.5.0 preconfigurata per T-Display-S3 (Setup206)
│   ├── SensorLib/              # v0.2.0 (TouchDrvCSTXXX)
│   └── TouchLib/               # Supporto touch I2C
├── platformio.ini              # Configurazione PlatformIO
└── build.ps1                   # Script compilazione/upload automatico Windows (Arduino CLI)
```

---

## ✅ Opzione 1: Compilazione con Arduino CLI (Consigliata — Windows / Linux / macOS)

### 1. Prerequisiti
1. Installa **Arduino IDE 2.x** oppure **`arduino-cli`** (verificato con v1.5.1).
2. Installa il core **ESP32 by Espressif Systems** alla versione **`2.0.14`** (versione di riferimento testata):
   ```bash
   arduino-cli core update-index
   arduino-cli core install esp32:esp32@2.0.14
   ```
3. Installa le due librerie esterne richieste (le librerie hardware `TFT_eSPI`, `SensorLib` e `TouchLib` sono **già incluse** nella cartella locale `firmware/lib/`):
   ```bash
   arduino-cli lib install "RTClib@2.1.4" "Adafruit BusIO@1.17.4"
   ```

### 2. Compilazione Rapida su Windows (`build.ps1`)
Dalla cartella `firmware/`, apri PowerShell ed esegui:
```powershell
# Solo compilazione di verifica:
powershell -ExecutionPolicy Bypass -File .\build.ps1

# Compilazione + upload diretto sullo smartwatch collegato (es. COM5):
powershell -ExecutionPolicy Bypass -File .\build.ps1 -Upload -Port COM5

# Compilazione salvando i binari in una cartella specifica:
powershell -ExecutionPolicy Bypass -File .\build.ps1 -OutputDir .\out_bin
```

> [!NOTE]
> L'opzione `-ExecutionPolicy Bypass` serve solo su Windows quando la policy predefinita blocca l'avvio degli script `.ps1` locali.

### 3. Comando Manuale `arduino-cli` (Cross-Platform)
Dalla cartella `firmware/`:
```bash
arduino-cli compile \
  --fqbn "esp32:esp32:esp32s3:CDCOnBoot=cdc,FlashSize=16M,PSRAM=opi,FlashMode=qio" \
  --build-property "upload.maximum_size=2621440" \
  --libraries ./lib \
  ./SpaceWatch
```
Per caricare via USB (sostituisci `COM5` o `/dev/ttyACM0`):
```bash
arduino-cli upload \
  -p COM5 \
  --fqbn "esp32:esp32:esp32s3:CDCOnBoot=cdc,FlashSize=16M,PSRAM=opi,FlashMode=qio" \
  ./SpaceWatch
```

---

## ✅ Opzione 2: Compilazione con Arduino IDE 2.x (GUI)

1. Apri `firmware/SpaceWatch/SpaceWatch.ino` in Arduino IDE.
2. Verifica nel Gestore Schede che sia installato **`esp32` by Espressif v2.0.14** e nel Gestore Librerie **`RTClib`** + **`Adafruit BusIO`**.
3. Copia o collega le librerie da `firmware/lib/` (`TFT_eSPI`, `SensorLib`, `TouchLib`) nella tua cartella Arduino `libraries` (facendo attenzione a **non** sovrascrivere `TFT_eSPI` con una versione standard priva di `Setup206_LilyGo_T_Display_S3.h`!).
4. Imposta esattamente in **Strumenti**:
   * **Board:** `ESP32S3 Dev Module`
   * **USB CDC On Boot:** `Enabled`
   * **Flash Mode:** `QIO 80MHz`
   * **Flash Size:** `16MB (128Mb)`
   * **Partition Scheme:** viene letto automaticamente da `SpaceWatch/partitions.csv` (`2.5MB App / 1.375MB LittleFS`)
   * **PSRAM:** `OPI PSRAM`

---

## ✅ Opzione 3: Compilazione con PlatformIO (VS Code)

La cartella `firmware/` include [`platformio.ini`](../firmware/platformio.ini) già allineato a `src_dir = SpaceWatch` e `boards/lilygo-t-displays3.json`:
```bash
cd firmware
pio run -e smartwatch
# Per flashare via USB:
pio run -e smartwatch -t upload
```

> [!WARNING]
> **Controllo Partizioni in PlatformIO:** `lilygo-t-displays3.json` dichiara di default `default_16MB.csv`. Se desideri replicare al byte la tabella custom di `arduino-cli`, aggiungi `board_build.partitions = SpaceWatch/partitions.csv` in `platformio.ini` verificando la compatibilità con la tua versione PlatformIO Espressif32.

---

## 🔄 Rigenerare il Flasher Windows dopo una Modifica Custom

Se hai personalizzato `SpaceWatch.ino` e vuoi ricreare un `SpaceWatch_Flasher.exe` aggiornato:
1. Compila con `-OutputDir` per ottenere `SpaceWatch.ino.bootloader.bin`, `SpaceWatch.ino.partitions.bin` e `SpaceWatch.ino.bin`.
2. Affiancali a `boot_app0.bin` (da `Arduino15/.../esp32/2.0.14/tools/partitions/`) e `esptool.exe` in una cartella temporanea `bin_custom\`.
3. Lancia:
   ```powershell
   powershell -ExecutionPolicy Bypass -File ..\flasher\build_flasher.ps1 -BinDir .\bin_custom -OutputExe .\SpaceWatch_Flasher_Custom.exe
   ```

---

## 🎨 Personalizzazione Font

Lo script [`tools/font_converter.py`](../tools/font_converter.py) permette di convertire font `.ttf` in header C compatibili con `TFT_eSPI` (es. per nuove watchface numeriche).

