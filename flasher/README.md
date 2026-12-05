# ⚡ Flasher Rapido per Windows — SpaceWatch v1.0.0

Questa cartella contiene gli strumenti per installare il firmware **SpaceWatch** sul **LilyGO T-Display-S3 (ESP32-S3 16MB Flash / 8MB OPI PSRAM)** in pochi secondi, **senza installare Arduino IDE né PlatformIO**.

---

## 🚀 Installazione Rapida (Consigliata — 1 Click)

1. Scarica **`SpaceWatch_Flasher_Windows_v1.0.0.zip`** dalla sezione **Releases** di GitHub ed estrai tutto il contenuto in una cartella.
2. Collega il LilyGO T-Display-S3 al PC tramite cavo **USB-C dati** (non usare cavi solo ricarica).
3. Avvia **`SpaceWatch_Flasher.exe`** con doppio click.
4. Il programma rileva automaticamente la porta `COM` (es. `USB-Enhanced-SERIAL CH9102` o `ESP32-S3 CDC`): premi **INVIO** per confermare.
5. Scegli se mantenere le impostazioni salvate (`N`, consigliato per aggiornamenti) oppure fare una pulizia totale della flash (`S`, consigliato alla prima installazione).
6. Attendi il completamento (~15 secondi): lo smartwatch si riavvierà automaticamente pronto all'uso.

---

## 🛡️ Nota su Windows SmartScreen & Trasparenza

Poiché `SpaceWatch_Flasher.exe` è un progetto open-source privo di certificato commerciale a pagamento (Code Signing), Windows Defender SmartScreen potrebbe mostrare l'avviso *"PC protetto da Windows"*.

Hai **tre garanzie complete**:
1. **Codice sorgente ispezionabile e ricompilabile:** il sorgente completo del flasher è pubblico in [`SpaceWatch_Flasher.cs`](SpaceWatch_Flasher.cs) (compilabile con [`build_flasher.ps1`](build_flasher.ps1)).
2. **Script Batch trasparente alternativo:** dentro lo ZIP trovi anche [`flash_spacewatch.bat`](flash_spacewatch.bat), leggibile in chiaro con Blocco Note, che invoca direttamente `bin/esptool.exe` ufficiale Espressif.
3. **Verifica integrità SHA-256:** confronta l'hash dei file con [`SHA256SUMS.txt`](SHA256SUMS.txt) eseguendo in PowerShell:
   ```powershell
   Get-FileHash .\SpaceWatch_Flasher.exe -Algorithm SHA256
   ```

---

## 🔧 Mappa Offset di Flash (ESP32-S3 — 16MB Flash)

| File | Offset | Descrizione |
|:---|:---|:---|
| `bootloader.bin` | `0x0000` | Bootloader ESP32-S3 (QIO/DIO 80MHz) |
| `partitions.bin` | `0x8000` | Tabella partizioni custom (`app0` 2.5 MB + `spiffs`/LittleFS + `coredump`) |
| `boot_app0.bin` | `0xe000` | Selettore partizione OTA iniziale |
| `spacewatch.bin` | `0x10000` | Firmware completo SpaceWatch v1.0.0 |

Parametri `esptool`: `--chip esp32s3 --flash_mode dio --flash_freq 80m --flash_size 16MB`.

---

## ❓ Risoluzione Problemi Rapida

* **Nessuna porta COM rilevata:** controlla il cavo USB-C (deve trasferire dati) e, per schede con chip seriale CH9102/CH340, installa i driver WCH CH343/CH9102.
* **Errore di connessione / timeout durante il flash:** tieni premuto il pulsante **`BOOT` (GPIO 0)**, premi e rilascia **`RESET`**, poi rilascia **`BOOT`** per forzare la modalità Download USB e rilancia il flasher.
* **Porta occupata:** chiudi Arduino IDE, PlatformIO o eventuali terminali seriali aperti prima di avviare il flasher.

