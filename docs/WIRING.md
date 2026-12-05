# 🔌 Schema Hardware, Cablaggio & Pinout (`WIRING.md`)

Guida completa al cablaggio hardware di **SpaceWatch**, verificata direttamente su [`firmware/SpaceWatch/pin_config.h`](../firmware/SpaceWatch/pin_config.h), [`firmware/SpaceWatch/SpaceWatch.ino`](../firmware/SpaceWatch/SpaceWatch.ino) e sullo schema ufficiale [`T_Display_S3_schematic.pdf`](T_Display_S3_schematic.pdf).

---

## 📦 1. Distinta Componenti & Materiali (BOM)

| Qtà | Componente | Specifiche Consigliate | Note & Link |
|:---:|:---|:---|:---|
| **1×** | **Scheda Madre** | **LilyGO T-Display-S3** *(versione Touch)* | ESP32-S3R8 Dual Core LX7, display IPS 1.9" `ST7789V` (`320×170`), touch `CST816S`/`CST328`, 8MB OPI PSRAM, 16MB Flash — [LilyGO](https://lilygo.cc/products/t-display-s3?variant=42490279166133) · [AliExpress](https://it.aliexpress.com/item/1005009921738090.html) |
| **1×** | **Batteria LiPo** | Cella `3.7V` **`1100 mAh`** (es. `LP603449`) | Dimensioni massime **`49 × 34 × 7 mm`** *(anche leggermente più piccola va bene)*; connettore JST `1.25mm` (`TP4065` integrato) — [Amazon](https://www.amazon.it/dp/B08FD39Y5R) |
| **1×** | **Modulo RTC Esterno** | Mini modulo **DS3231** (`3.3V`, I2C) | Su bus `Wire1` (`100 kHz`, UTC); da modificare leggermente per adattarlo agli ingombri del case — [Amazon](https://www.amazon.it/dp/B07RDHPYJD) · [AliExpress](https://it.aliexpress.com/item/1005007401701096.html) |
| **2×** | **LED Torcia / Notifiche** | **LED a testa piatta `3V`, diametro `5 mm`** | Collegati su `GPIO 1` (`PIN_EXTERNAL_LED`) |
| **1×** | **Resistenza** | **`22 Ω`** | In serie sul ramo del LED esterno verso `GND` |
| **12×** | **Inserti a caldo (heat-set)** | **`M2,5 × 3,5 × 2 mm`** | Per assemblaggio del case stampato in 3D |
| **8×** | **Viti a testa svasata** | **`M2,5 × 6 mm`** | Fissaggio scocca |
| **4×** | **Viti a testa svasata** | **`M2,5 × 5 mm`** | Fissaggio interno / chiusura |
| **1 set** | **Cavi cablaggio** | **Set cavi colorati `30 AWG`** | Consigliati molto fini e flessibili per una gestione pulita dentro il case |
| **1×** | **Protezione Display** | **Foglio grande di pellicola per schermi** | Da ritagliare su misura sopra il display |
| **1×** | **Cinturino** | **Cinturino per Apple Watch Ultra** *(versione grande)* | Compatibile con gli attacchi del case 3D |
| **q.b.** | **Finitura & Isolamento** | **Nastro biadesivo + tubetti termorestringenti** | Per fissaggio interno e isolamento sicuro delle saldature |

---

## 🗺️ 2. Mappatura Completa dei Pin (GPIO)

### A. Display Parallelo 8-bit & Alimentazione PCB (`pin_config.h`)
| Segnale | Costante Firmware | GPIO | Funzione |
|:---|:---|:---:|:---|
| Data Bus D0..D7 | `PIN_LCD_D0` .. `PIN_LCD_D7` | `39, 40, 41, 42, 45, 46, 47, 48` | Bus dati parallelo 8-bit `ST7789V` |
| Write Strobe | `PIN_LCD_WR` | `8` | Clock scrittura display |
| Read Strobe | `PIN_LCD_RD` | `9` | Segnale lettura display |
| Chip Select | `PIN_LCD_CS` | `6` | Selezione display |
| Data / Command | `PIN_LCD_DC` | `7` | Commutazione dato/comando |
| Reset LCD | `PIN_LCD_RES` | `5` | Reset hardware display |
| Backlight | `PIN_LCD_BL` | `38` | Retroilluminazione (`AW9364DNR`) |
| Power Latch | `PIN_POWER_ON` | `15` | Abilita rail 3.3V da batteria (`Q1 -> MOSFET Q2/Q3`, bloccato `HIGH` dal boot) |

### B. Touchscreen Capacitivo — Bus I2C `Wire` (`400 kHz`, timeout `20 ms`)
| Segnale | Costante Firmware | GPIO | Note |
|:---|:---|:---:|:---|
| Touch SDA | `PIN_IIC_SDA` / `TOUCH_SDA` | `18` | Dati I2C Touch |
| Touch SCL | `PIN_IIC_SCL` / `TOUCH_SCL` | `17` | Clock I2C Touch |
| Touch Interrupt | `PIN_TOUCH_INT` / `TOUCH_INT` | `16` | Interrupt risveglio (`FALLING` ISR) |
| Touch Reset | `PIN_TOUCH_RES` / `TOUCH_RES` | `21` | Reset hardware controller touch |

> [!IMPORTANT]
> **Attenzione ai pin Touch (`16` vs `21`):** su questa scheda `TOUCH_INT` è sul **GPIO 16** e `TOUCH_RES` sul **GPIO 21** (verificato su `pin_config.h` e `TOUCH_CALIBRATION_REFERENCE.md`). Non invertirli.

### C. Periferiche Esterne & Controlli (`pin_config.h` & `SpaceWatch.ino`)
| Segnale | Costante Firmware | GPIO | Collegamento / Comportamento |
|:---|:---|:---:|:---|
| **RTC SDA** | `RTC_SDA` | `10` | Bus I2C `Wire1` (`100 kHz`, timeout `30 ms`) $\rightarrow$ pin `SDA` del DS3231 |
| **RTC SCL** | `RTC_SCL` | `11` | Bus I2C `Wire1` (`100 kHz`, timeout `30 ms`) $\rightarrow$ pin `SCL` del DS3231 |
| **Torcia LED** | `PIN_EXTERNAL_LED` | `1` | Uscita PWM soft-start anti-inrush (`2.5 kHz` su 80 ms) $\rightarrow$ stadio LED esterno |
| **Pulsante 1 (Wake)** | `PIN_BUTTON_1` | `0` | `BOOT` (`INPUT_PULLUP`): click rapido (`< 2s`) = Schermo On/Off & Wakeup Deep Sleep; pressione `>= 2s` = Deep Sleep |
| **Pulsante 2 (Torcia)** | `PIN_BUTTON_2` | `14` | Tasto laterale (`INPUT_PULLUP`): dedicato **esclusivamente** al toggle della Torcia LED (funziona anche a schermo spento senza svegliare il display) |
| **Batteria ADC** | `PIN_BAT_VOLT` | `4` | Lettura tensione cella LiPo tramite partitore resistivo 100kΩ / 100kΩ (`ADC_11db`, 32 campioni trimmed mean) |

---

## 🔗 3. Schema Grafico dei Collegamenti Esterni

<p align="center">
  <img src="images/wiring_diagram.png" alt="SpaceWatch MK1 — Wiring Diagram" width="100%" />
</p>

<details>
<summary>📊 Mostra anche lo schema a blocchi Mermaid (testuale)</summary>

```mermaid
flowchart LR
    subgraph BOARD["LilyGO T-Display-S3 (ESP32-S3)"]
        G3V["3.3V"]
        GGND["GND"]
        G10["GPIO 10 (RTC_SDA)"]
        G11["GPIO 11 (RTC_SCL)"]
        G1["GPIO 1 (PIN_EXTERNAL_LED)"]
        JST["Connettore JST 1.25mm (BAT+ / GND)"]
    end

    subgraph RTC["Modulo RTC DS3231 (3.3V)"]
        RVCC["VCC"]
        RGND["GND"]
        RSDA["SDA"]
        RSCL["SCL"]
    end

    subgraph TORCH["Stadio Torcia LED"]
        RES["Resistenza 22 Ohm / Driver MOSFET o NPN"]
        LED["LED Esterno Alta Efficienza"]
    end

    subgraph BAT["Batteria LiPo 3.7V"]
        BP["+ Rosso (Verificare polarita!)"]
        BN["- Nero"]
    end

    G3V --> RVCC
    GGND --> RGND
    G10 <--> RSDA
    G11 --> RSCL

    G1 --> LED --> RES --> GGND
    BP --> JST
    BN --> JST
```

</details>

---

## ⚠️ 4. Note Elettriche & Costruttive Fondamentali

1. **Alimentazione RTC DS3231 a `3.3V` (MAI `5V`/`VBUS`):**
   - Alimenta il modulo DS3231 dal pin **`3.3V`** della T-Display-S3 (non dal pin `5V`/`VBUS`), così i livelli logici I2C su `GPIO 10/11` restano a `3.3V` sicuri per l'ESP32-S3 e l'RTC resta alimentato anche a batteria tramite il regolatore di bordo (`PIN_POWER_ON` su `GPIO 15`).
   - Il firmware usa un bus dedicato `Wire1` a `100 kHz` con recupero automatico anti-blocco (`recoverWire1Bus()`). Verifica che il tuo modulo DS3231 abbia le resistenze di pull-up I2C verso `3.3V` (quasi tutte le breakout board le integrano).
2. **Stadio LED Torcia su `GPIO 1` (`PIN_EXTERNAL_LED`):**
   - Un singolo GPIO dell'ESP32-S3 non è progettato per alimentare direttamente LED ad alta corrente (restare sotto ~`12–15 mA` se pilotato direttamente tramite resistenza limitatrice in serie verso `GND`).
   - Per torce luminose (`> 20 mA`), usa uno stadio di pilotaggio con **MOSFET N-channel logic-level** (o transistor NPN + resistenza di base) collegato a `GPIO 1` e alimentazione da `3.3V`/`VBAT` con adeguata resistenza sul LED.
   - Il firmware implementa già un **soft-start PWM quadratico** (`setExternalLedSafe`) abbassando temporaneamente la CPU a `80 MHz` per evitare cadute sul regolatore LDO (`AP2112K-3.3V`) e scatti del Brownout Detector.
3. **Controllo Polarità Batteria LiPo (Connettore JST 1.25mm):**
   - Prima di collegare la batteria LiPo, controlla con un tester o a vista che il filo **rosso (`+`)** e il filo **nero (`-`)** del connettore JST corrispondano esattamente a `BAT+` e `GND` serigrafati sulla T-Display-S3 (e riportati in [`T_Display_S3_schematic.pdf`](T_Display_S3_schematic.pdf)): molte batterie commerciali hanno la polarità invertita e brucerebbero istantaneamente il caricatore `TP4065`.
   - Sulla T-Display-S3 il diodo `D3` collega `VBUS` al nodo di misura `GPIO 4` quando il cavo USB è inserito, portando la lettura ADC a `>= 4180 mV` (~4.78V): il firmware sfrutta questo comportamento hardware per rilevare lo stato di ricarica USB.
4. **Isolamento Termico, Antenna BLE & Assemblaggio Case 3D:**
   - Applica **nastro Kapton** isolante tra il retro del PCB (zona `TP4065` / LDO `AP2112K` che scalda durante la ricarica), i pin saldati del DS3231 e il pacco batteria LiPo.
   - Lascia libera da parti metalliche o fili di alimentazione la zona dell'**antenna PCB/ceramica** dell'ESP32-S3 per garantire copertura BLE stabile verso lo smartphone.
   - Usa fili flessibili in silicone (`28–30 AWG`) con saldature corte e protette da guaina termorestringente.

