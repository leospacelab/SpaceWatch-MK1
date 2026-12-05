/*
 * SpaceWatch Firmware for LilyGO T-Display-S3
 * - Touch on 16/17/18/21 (Wire)
 * - RTC on 10/11 (Wire1)
 * - Auto RTC Sync on Wakeup (Light & Deep Sleep)
 * - RTC stores UTC time
 */

#include "pin_config.h"
#include <Arduino.h>
#include <BLE2902.h>
#include <BLEDevice.h>
#include <BLEServer.h>
#include <BLEUtils.h>
#include <LittleFS.h>
#include <Preferences.h>
#include <RTClib.h>
#include <SPI.h>
#include <TFT_eSPI.h>
#include <TouchDrvCSTXXX.hpp>
#include <Wire.h>
#include <driver/gpio.h>
#include <driver/rtc_io.h>
#include <esp_adc_cal.h>
#include <esp_bt.h>
#include <esp_sleep.h>
#include <soc/rtc.h>
#include <time.h>

// --- PIN DEFINITIONS (vedi anche pin_config.h) ---
#define TOUCH_INT 16
#define TOUCH_SCL 17
#define TOUCH_SDA 18
#define TOUCH_RES 21

// --- CONFIGURATION ---
uint32_t screenTimeoutMs = 15000;

// --- BATTERY CALIBRATION (FASE 38.1 & 38.2) ---
// Ricalibrazione per cella LiPo 1000 mAh con filtro ADC a 32 campioni e
// isolamento burst BLE
#define BAT_ADC_SAMPLES 32
volatile uint32_t lastBleRadioActivityMs = 0;

// --- GLOBALS ---
TFT_eSPI tft = TFT_eSPI();
Preferences preferences;
TouchDrvCSTXXX touch;
RTC_DS3231 rtc;

extern bool isScreenOn;
extern bool screenSleeping;

static TaskHandle_t g_smartWatchLoopTask = nullptr;
volatile bool touchInterruptTriggered = false;
void IRAM_ATTR onTouchISR() {
  touchInterruptTriggered = true;
  if ((!isScreenOn || screenSleeping) && g_smartWatchLoopTask) {
    BaseType_t xHigherPriorityTaskWoken = pdFALSE;
    vTaskNotifyGiveFromISR(g_smartWatchLoopTask, &xHigherPriorityTaskWoken);
    portYIELD_FROM_ISR(xHigherPriorityTaskWoken);
  }
}

void IRAM_ATTR onButtonISR() {
  if ((!isScreenOn || screenSleeping) && g_smartWatchLoopTask) {
    BaseType_t xHigherPriorityTaskWoken = pdFALSE;
    vTaskNotifyGiveFromISR(g_smartWatchLoopTask, &xHigherPriorityTaskWoken);
    portYIELD_FROM_ISR(xHigherPriorityTaskWoken);
  }
}

static uint32_t lastBleDisconnectTime = 0;

bool isFlashlightMode = false;
bool rtcFound = false;
static bool s_externalLedPhysicalState = false;

// FASE 49.2: Blindatura hardware glitch-free per GPIO 15 (PIN_POWER_ON -> Q1 ->
// MOSFET Q2/Q3) Pre-carica il registro di uscita digitale a HIGH prima di
// sbloccare l'hold o disabilitare RTC_IO, garantendo 0 ns di caduta sulla
// linea 3.3V / V3V durante boot, risvegli e transizioni.
void latchBatteryPowerPin() {
  gpio_set_level((gpio_num_t)PIN_POWER_ON, 1);
  rtc_gpio_hold_dis((gpio_num_t)PIN_POWER_ON);
  gpio_hold_dis((gpio_num_t)PIN_POWER_ON);
  rtc_gpio_deinit((gpio_num_t)PIN_POWER_ON);
  gpio_set_level((gpio_num_t)PIN_POWER_ON, 1);
  gpio_set_direction((gpio_num_t)PIN_POWER_ON, GPIO_MODE_OUTPUT);
  gpio_set_drive_capability((gpio_num_t)PIN_POWER_ON, GPIO_DRIVE_CAP_3);
  gpio_hold_en((gpio_num_t)PIN_POWER_ON);
  gpio_deep_sleep_hold_en();
}

// FASE 49.3: Controllo Torcia LED (GPIO 1) con Soft-Start PWM Quadratico
// Anti-Inrush Elimina il picco di corrente dI/dt all'accensione con schermo
// attivo che innescava il Brownout Detector dell'ESP32-S3 o il drop del
// regolatore LDO U7 (AP2112K-3.3V).
void setExternalLedSafe(bool on, bool fastPulse = false) {
  if (on == s_externalLedPhysicalState) {
    digitalWrite(PIN_EXTERNAL_LED, on ? HIGH : LOW);
    return;
  }
  latchBatteryPowerPin();

  if (on) {
    if (!fastPulse) {
      // Riduce temporaneamente il clock CPU a 80 MHz durante la rampa (~45 mA
      // in meno sul rail 3.3V)
      uint32_t prevCpuMhz = getCpuFrequencyMhz();
      if (prevCpuMhz > 80) {
        setCpuFrequencyMhz(80);
      }
      // Rampa PWM quadratica a 2.5 kHz (periodo 400 us) su 200 step (~80 ms)
      const int steps = 200;
      const int periodUs = 400;
      for (int i = 1; i <= steps; i++) {
        int onUs = (i * i * periodUs) / (steps * steps);
        if (onUs < 2)
          onUs = 2;
        int offUs = periodUs - onUs;
        digitalWrite(PIN_EXTERNAL_LED, HIGH);
        delayMicroseconds(onUs);
        if (offUs > 0) {
          digitalWrite(PIN_EXTERNAL_LED, LOW);
          delayMicroseconds(offUs);
        }
      }
      digitalWrite(PIN_EXTERNAL_LED, HIGH);
      delay(10); // Assestamento condensatori rail 3.3V (C30/C31)
      if (prevCpuMhz > 80 && isScreenOn && !screenSleeping) {
        setCpuFrequencyMhz(prevCpuMhz);
      }
    } else {
      // Micro-rampa rapida (~12 ms) per lampeggi notifiche / timer
      const int steps = 40;
      const int periodUs = 300;
      for (int i = 1; i <= steps; i++) {
        int onUs = (i * periodUs) / steps;
        int offUs = periodUs - onUs;
        digitalWrite(PIN_EXTERNAL_LED, HIGH);
        delayMicroseconds(onUs);
        if (offUs > 0) {
          digitalWrite(PIN_EXTERNAL_LED, LOW);
          delayMicroseconds(offUs);
        }
      }
      digitalWrite(PIN_EXTERNAL_LED, HIGH);
    }
  } else {
    // Rampa di discesa morbida (~12 ms) anti-load-dump sul rail 3.3V
    const int steps = 40;
    const int periodUs = 300;
    for (int i = steps - 1; i >= 1; i--) {
      int onUs = (i * periodUs) / steps;
      int offUs = periodUs - onUs;
      digitalWrite(PIN_EXTERNAL_LED, HIGH);
      delayMicroseconds(onUs);
      digitalWrite(PIN_EXTERNAL_LED, LOW);
      delayMicroseconds(offUs);
    }
    digitalWrite(PIN_EXTERNAL_LED, LOW);
  }

  s_externalLedPhysicalState = on;
}

// --- BLE ---
#define BLE_SERVICE_UUID "4fafc201-1fb5-459e-8fcc-c5c9c331914b"
#define BLE_CHAR_TX_UUID "beb5483e-36e1-4688-b7f5-ea07361b26a8"
#define BLE_CHAR_RX_UUID "beb5483f-36e1-4688-b7f5-ea07361b26a8"
BLEServer *pServer = nullptr;
BLECharacteristic *pTxCharacteristic = nullptr;
BLECharacteristic *pRxCharacteristic = nullptr;
bool bleDeviceConnected = false;
bool bleOldDeviceConnected = false;

// Coda FIFO FreeRTOS Thread-Safe per Pacchetti BLE (FASE 17.1 & FASE 23: esteso
// a 512 byte per supportare layout fino a 10 pagine)
struct BleCommandPacket {
  char data[512];
};
QueueHandle_t bleQueue = nullptr;

bool bleEnabled = false;

uint16_t *customBgPool = nullptr;
uint16_t *customBg = nullptr;
File bgUploadFile;

void initCustomBgPool() {
  if (!customBgPool) {
#if defined(BOARD_HAS_PSRAM)
    if (psramFound()) {
      customBgPool = (uint16_t *)ps_malloc(320 * 170 * 2);
    }
#endif
    if (!customBgPool) {
      customBgPool = (uint16_t *)malloc(320 * 170 * 2);
    }
    Serial.printf("BG POOL: %s (psram=%s, free_heap=%u, free_psram=%u)\n",
                  customBgPool ? "Reserved 108800 bytes" : "ALLOC FAILED",
                  psramFound() ? "YES" : "NO", (unsigned)ESP.getFreeHeap(),
                  (unsigned)ESP.getFreePsram());
  }
}

bool loadCustomBg() {
  customBg = nullptr;
  initCustomBgPool();
  if (!customBgPool) {
    Serial.println("BG ERR: customBgPool null");
    return false;
  }

  String activeBgNode = preferences.getString("bg_file", "");
  if (activeBgNode.length() == 0) {
    return false;
  }
  if (!activeBgNode.startsWith("/")) {
    activeBgNode = "/" + activeBgNode;
  }
  if (!LittleFS.exists(activeBgNode)) {
    Serial.println("BG ERR: File not found " + activeBgNode);
    return false;
  }

  File f = LittleFS.open(activeBgNode, "r");
  if (!f) {
    Serial.println("BG ERR: Cannot open " + activeBgNode);
    return false;
  }
  size_t size = f.size();
  if (size != 320 * 170 * 2) {
    f.close();
    Serial.printf("BG ERR: Invalid size %u for %s\n", (unsigned)size,
                  activeBgNode.c_str());
    LittleFS.remove(activeBgNode);
    if (activeBgNode == preferences.getString("bg_file", "")) {
      preferences.remove("bg_file");
    }
    return false;
  }
  // FASE 45.1: Lettura a chunk con buffer SRAM intermedio (evita la collisione
  // hardware MSPI tra SPI Flash e PSRAM su ESP32-S3, che causa letture a zero /
  // schermo nero)
  uint8_t sramBuf[2048];
  size_t totalRead = 0;
  uint8_t *dest = (uint8_t *)customBgPool;
  while (totalRead < size && f.available()) {
    size_t toRead = (size - totalRead > sizeof(sramBuf)) ? sizeof(sramBuf)
                                                         : (size - totalRead);
    size_t n = f.read(sramBuf, toRead);
    if (n == 0)
      break;
    memcpy(dest + totalRead, sramBuf, n);
    totalRead += n;
  }
  f.close();

  if (totalRead == size) {
    customBg = customBgPool;
    Serial.printf("BG OK: Loaded %s (%u bytes)\n", activeBgNode.c_str(),
                  (unsigned)totalRead);
    Serial.printf(
        "BG SAMPLES: [0]=0x%04X, [160]=0x%04X, [mid]=0x%04X, [last]=0x%04X\n",
        customBg[0], customBg[160], customBg[320 * 85 + 160],
        customBg[320 * 170 - 1]);
    return true;
  }
  Serial.printf("BG ERR: Short read %u/%u\n", (unsigned)totalRead,
                (unsigned)size);
  return false;
}

int lastSecond = -1;
int lastMinute = -1;
struct tm timeInfo;

bool isScreenOn = true;
bool screenSleeping =
    false; // FASE 17.2: DFS tracking display a riposo (80 MHz <-> 240 MHz)
uint32_t lastActivityTime = 0;
int16_t touchX[5], touchY[5];

bool is24HourFormat = true;
int languageIndex = 0; // 0 = EN, 1 = IT (FASE 24.2)
inline const char *tr(const char *it, const char *en) {
  return (languageIndex == 1) ? it : en;
}

// Statistics
uint32_t lastWakeTimestamp = 0;
bool isScreenDX = false;
enum PageID {
  PAGE_WATCHFACE = 0,
  PAGE_APP_GRID = 1,
  PAGE_SETTINGS = 2,
  PAGE_DEBUG = 3,
  PAGE_SLEEP_SETTINGS = 4,
  PAGE_TIME_FORMAT = 5,
  PAGE_COLORS_MENU = 6,
  PAGE_COLOR_PICKER = 7,
  PAGE_TIMEZONE = 8,
  PAGE_RTC_INFO = 10,
  PAGE_TIMEOUT_SELECTION = 13,
  PAGE_STATS = 14,
  PAGE_QUICK_SETTINGS_1 = 15,
  PAGE_QUICK_SETTINGS_2 = 16,
  PAGE_CALCULATOR = 17,
  PAGE_TIMER = 18,
  PAGE_STOPWATCH = 19,
  PAGE_NOTIFICATION = 20
};

int currentPage = PAGE_WATCHFACE;

// Grid UI Globals
enum WidgetType {
  W_EMPTY,
  W_CLOCK,
  W_BATTERY,
  W_DATE,
  W_SETTINGS_APP,
  W_APPGRID_APP,
  W_STATS,
  W_CALC = 8,
  W_CLOCK_LONG = 9,
  W_HIDDEN = 10,
  W_DAY_LONG = 11,
  W_YEAR = 12,
  W_TIMER_APP = 13,
  W_STOPWATCH_APP = 14,
  W_3D_PRINTER_CLOUD =
      15, // Dashboard di monitoraggio 3D Cloud a schermo intero (FASE 32)
  W_3D_PRINTER_FULL = 16, // Dashboard di monitoraggio 3D LAN a schermo intero
                          // con pulsanti (FASE 20 & 32)
  W_ANALOG_1X2 =
      17, // Orologio Analogico a sviluppo verticale 1x2 (FASE 21 & 25)
  W_ANALOG_2X2 = 17,  // Retrocompatibilità alias
  W_WEATHER_1X2 = 18, // Widget Meteo a sviluppo verticale 1x2 (FASE 22)
  W_DIGITAL_3X2 = 19, // Orologio Digitale gigante a tutto schermo 3x2 (FASE 22)
  W_HA_BASE = 20, // Base per slot domotica Home Assistant (20..64 per 45 slot:
                  // slot 0..44)
  W_HA_MAX = 64,  // Limite superiore per gli slot domotica (20 + 44 = 64)
  W_3D_MODEL_3X1 = 70, // FASE 26: Modello 3D panoramico e barra progresso (3x1)
  W_3D_ETA_2X1 = 71,   // FASE 26: Tempo residuo e stato stampante (2x1)
  W_3D_TEMPS_1X1 = 72, // FASE 26: Temperature live ugello/piatto (1x1)
  W_3D_LAYER_1X1 = 73, // FASE 26: Layer corrente e totale (1x1)
  W_3D_AMS_TEMP = 74,  // FASE 32: Temperatura interna AMS (1x1)
  W_3D_AMS_HUMIDITY = 75, // FASE 32: Umidità interna AMS (1x1)
  W_3D_ALL_TEMPS_V = 76,  // FASE 32: Colonna multi-temperatura verticale (1x3)
  W_3D_STATUS_2X1 = 77,   // FASE 33: Modello e Stato Compatto 2x1
  W_BATTERY_BAR =
      78, // FASE 40.3: Batteria Solo Barra / Slot Colorato maggiorato (1x1)
  W_BATTERY_PCT = 79 // FASE 40.4: Batteria Solo Percentuale maggiorata (1x1)
};
struct PageConfig {
  int blocks[9]; // packed: (fontIdx << 8) | widgetType
};
#define MAX_PAGES 10
PageConfig pages[MAX_PAGES];
int numPages = 1;
int currentGridPage = 0;
int homeGridPage = 0;

inline int getBlockType(int packed) { return packed & 0xFF; }
inline int getBlockFont(int packed) { return (packed >> 8) & 0xFF; }

// --- SPAN HELPERS PER WIDGET SPECIALI RESIZABILI (FASE 28) ---
inline int getBlockSpanCols(int packed) {
  int type = packed & 0xFF;
  if (type == 17 || type == 16) { // W_ANALOG_2X2 o W_ANALOG_1X2
    int c = (packed >> 16) & 0x0F;
    if (c >= 1 && c <= 3)
      return c;
    return (type == 17) ? 1 : 1; // Default 1
  }
  return 1;
}

inline int getBlockSpanRows(int packed) {
  int type = packed & 0xFF;
  if (type == 17 || type == 16) {
    int r = (packed >> 20) & 0x0F;
    if (r >= 1 && r <= 3)
      return r;
    return 2; // Default 2
  }
  return 1;
}

// --- HOME ASSISTANT WIDGET SLOTS (0..44 - Fino a 45 widget per coprire 5
// pagine intere da 9 celle) ---
#define HA_MAX_SLOTS 45
struct HaSlotConfig {
  char label[12];   // Nome breve per visualizzazione sul blocco (max 11 char +
                    // '\0')
  uint8_t iconId;   // ID Icona grafica (1=Luce, 2=Presa, 3=Su, 4=Giù, ecc.)
  uint8_t spanCols; // Spanning orizzontale colonne (1..3, FASE 27.4)
  uint8_t spanRows; // Spanning verticale righe (1..3, FASE 27.4)
  uint8_t alignH;   // Allineamento orizzontale: 0=Centro, 1=Sinistra, 2=Destra
                    // (FASE 28)
  uint8_t alignV;   // Allineamento verticale: 0=Centro, 1=In alto, 2=In basso
                    // (FASE 28)
};
HaSlotConfig haSlots[HA_MAX_SLOTS];

void loadHaSlots() {
  size_t expectedSize = sizeof(haSlots);
  size_t len = preferences.getBytesLength("ha_slots");
  if (len == expectedSize) {
    preferences.getBytes("ha_slots", haSlots, expectedSize);
  } else if (len > 0 && len < expectedSize) {
    preferences.getBytes("ha_slots", haSlots, len);
    int loadedSlots = len / sizeof(HaSlotConfig);
    for (int i = loadedSlots; i < HA_MAX_SLOTS; i++) {
      snprintf(haSlots[i].label, sizeof(haSlots[i].label), "HA %d", i);
      haSlots[i].iconId = 1;
      haSlots[i].spanCols = 1;
      haSlots[i].spanRows = 1;
      haSlots[i].alignH = 0;
      haSlots[i].alignV = 0;
    }
    preferences.putBytes("ha_slots", haSlots, expectedSize);
  } else {
    // Inizializza con valori predefiniti vuoti
    for (int i = 0; i < HA_MAX_SLOTS; i++) {
      snprintf(haSlots[i].label, sizeof(haSlots[i].label), "HA %d", i);
      haSlots[i].iconId = 1;
      haSlots[i].spanCols = 1;
      haSlots[i].spanRows = 1;
      haSlots[i].alignH = 0;
      haSlots[i].alignV = 0;
    }
    preferences.putBytes("ha_slots", haSlots, expectedSize);
  }

  // Sanitizzazione campi span e allineamento
  for (int i = 0; i < HA_MAX_SLOTS; i++) {
    if (haSlots[i].spanCols < 1 || haSlots[i].spanCols > 3)
      haSlots[i].spanCols = 1;
    if (haSlots[i].spanRows < 1 || haSlots[i].spanRows > 3)
      haSlots[i].spanRows = 1;
    if (haSlots[i].alignH > 2)
      haSlots[i].alignH = 0;
    if (haSlots[i].alignV > 2)
      haSlots[i].alignV = 0;
  }
}

// --- GESTIONE DEBOUNCE SCRITTURA FLASH NVS SLOT HA (FASE 17.3) ---
bool haSlotsDirty = false;
uint32_t lastHaSlotUpdateTime = 0;

void saveHaSlot(int slot, const char *label, uint8_t iconId,
                uint8_t spanCols = 1, uint8_t spanRows = 1, uint8_t alignH = 0,
                uint8_t alignV = 0) {
  if (slot < 0 || slot >= HA_MAX_SLOTS)
    return;
  strncpy(haSlots[slot].label, label, sizeof(haSlots[slot].label) - 1);
  haSlots[slot].label[sizeof(haSlots[slot].label) - 1] = '\0';
  haSlots[slot].iconId = iconId;
  haSlots[slot].spanCols = (spanCols >= 1 && spanCols <= 3) ? spanCols : 1;
  haSlots[slot].spanRows = (spanRows >= 1 && spanRows <= 3) ? spanRows : 1;
  haSlots[slot].alignH = (alignH <= 2) ? alignH : 0;
  haSlots[slot].alignV = (alignV <= 2) ? alignV : 0;
  haSlotsDirty = true;
  lastHaSlotUpdateTime = millis();
}

void flushHaSlotsNvs(bool force = false) {
  if (haSlotsDirty && (force || (millis() - lastHaSlotUpdateTime >= 500))) {
    preferences.putBytes("ha_slots", haSlots, sizeof(haSlots));
    haSlotsDirty = false;
    Serial.println("NVS: Saved ha_slots to Flash (debounced 500ms)");
  }
}

// --- 3D PRINTER SUB-SYSTEM & FULLSCREEN DASHBOARD (FASE 20, 26 & 32) ---
struct PrinterTelemetry {
  int progress;          // 0..100 %
  int remainingMinutes;  // minuti stimati rimanenti
  int statusCode;        // 0=IDLE, 1=PRINTING, 2=PAUSED, 3=FINISH, 4=ERROR
  int nozzleTemp;        // °C
  int bedTemp;           // °C
  int currentLayer;      // layer corrente
  int totalLayers;       // layer totali
  char modelName[32];    // FASE 26: Nome file/modello in stampa
  bool hasData;          // true se ricevuti dati validi via BLE
  uint32_t lastUpdateMs; // timestamp ultimo pacchetto ricevuto
  int chamberTemp;       // °C (FASE 32)
  int amsTemp;           // °C (FASE 32)
  int amsHumidity;       // % RH (FASE 32)
  char printerName[32];  // Nome stampante / modello (FASE 32)
};
PrinterTelemetry printerState = {0,  0,     0, 0, 0, 0, 0,
                                 "", false, 0, 0, 0, 0, ""};

// FASE 32.4: Estrae un badge breve per la stampante (es. "P2S", "X1C", "A1M",
// "3D")
void getPrinterShortBadge(char *out, size_t maxLen) {
  if (!out || maxLen == 0)
    return;
  if (printerState.printerName[0] != '\0') {
    String s = String(printerState.printerName);
    s.toUpperCase();
    if (s.indexOf("P2S") >= 0) {
      strncpy(out, "P2S", maxLen - 1);
    } else if (s.indexOf("P1S") >= 0) {
      strncpy(out, "P1S", maxLen - 1);
    } else if (s.indexOf("P1P") >= 0) {
      strncpy(out, "P1P", maxLen - 1);
    } else if (s.indexOf("X1C") >= 0 || s.indexOf("X1-CARBON") >= 0) {
      strncpy(out, "X1C", maxLen - 1);
    } else if (s.indexOf("A1 MINI") >= 0 || s.indexOf("A1M") >= 0) {
      strncpy(out, "A1M", maxLen - 1);
    } else if (s.indexOf("A1") >= 0) {
      strncpy(out, "A1", maxLen - 1);
    } else if (s.indexOf("K1") >= 0) {
      strncpy(out, "K1", maxLen - 1);
    } else if (s.indexOf("ENDER") >= 0) {
      strncpy(out, "ENDR", maxLen - 1);
    } else if (s.indexOf("VORON") >= 0) {
      strncpy(out, "VRN", maxLen - 1);
    } else {
      size_t len = s.length() < (maxLen - 1) ? s.length() : (maxLen - 1);
      if (len > 4)
        len = 4;
      for (size_t i = 0; i < len; i++)
        out[i] = s[i];
      out[len] = '\0';
      return;
    }
    out[maxLen - 1] = '\0';
    return;
  }
  strncpy(out, "3D", maxLen - 1);
  out[maxLen - 1] = '\0';
}

#define PRINTER_THUMB_W 80
#define PRINTER_THUMB_H 80
#define PRINTER_THUMB_SIZE (PRINTER_THUMB_W * PRINTER_THUMB_H * 2)

uint16_t *printerThumbBuffer = nullptr;
bool printerHasThumbnail = false;
int printerThumbBytesReceived = 0;

enum PrinterModalType {
  MODAL_NONE = 0,
  MODAL_CONFIRM_STOP = 1,
  MODAL_CONFIRM_PAUSE = 2
};
PrinterModalType printerModal = MODAL_NONE;

#define COLOR_PRINTER_BG 0x0821     // Nero navy profondo
#define COLOR_PRINTER_CARD 0x10A4   // Grigio scuro ardesia
#define COLOR_PRINTER_ACCENT 0x07FF // Cyan brillante
#define COLOR_PRINTER_GREEN 0x07E0  // Verde brillante
#define COLOR_PRINTER_AMBER 0xFDA0  // Ambra / Arancio
#define COLOR_PRINTER_RED 0xF800    // Rosso allarme
#define COLOR_PRINTER_LINE 0x2965   // Bordo sottile grigio scuro

void initPrinterThumbBuffer() {
  if (!printerThumbBuffer) {
    printerThumbBuffer = (uint16_t *)ps_malloc(PRINTER_THUMB_SIZE);
    if (!printerThumbBuffer) {
      printerThumbBuffer = (uint16_t *)malloc(PRINTER_THUMB_SIZE);
    }
  }
}

// --- QUICK SETTINGS ---
enum QSAction {
  QS_NONE = 0,
  QS_TIMEOUT = 1,
  QS_SCREEN_ROTATE = 2,
  QS_BLE_TOGGLE = 3,
  QS_FLASHLIGHT = 4,
  QS_BLE_ALWAYS_ON = 5,
  QS_WAKE_MODE = 6
};

// --- WAKE MODE (FASE 30) ---
enum WakeMode {
  WAKE_BOTH = 0,        // Entrambi (Pulsante e Touch)
  WAKE_BUTTON_ONLY = 1, // Solo Pulsante (Touch in deep sleep: autonomia max &
                        // zero falsi risvegli)
  WAKE_TOUCH_ONLY = 2   // Solo Touch
};
uint8_t wakeMode = WAKE_BOTH;

// --- POWER MODE (FASE 38 & 50: Vero Light Sleep + BLE Modem Sleep) ---
// 0 = Standby Completo (BLE spento + vero Light Sleep a display disattivato;
// massima autonomia: giorni/settimane)
// 1 = Bilanciato / Eco (Schermo spento, BLE connesso con Modem Sleep, TX 0dBm,
// intervalli 100-200ms lat=2; se disconnesso >10min entra in Light Sleep)
// 2 = Prestazioni / Always-On (BLE sempre attivo a 15-30ms, latenza minima)
enum PowerMode {
  PWR_STANDBY_SLEEP = 0,
  PWR_BALANCED_ECO = 1,
  PWR_PERFORMANCE_AON = 2
};
uint8_t powerMode = PWR_BALANCED_ECO;
bool bleAlwaysOn = true; // Compatibilità retroattiva: true se powerMode >= 1
esp_bd_addr_t lastConnectedBda;
bool hasConnectedBda = false;
static bool s_bleStackInitialized = false;
static bool s_bleAdvUuidAdded = false;
static bool s_btModemSleepConfigured = false;
static bool bleWasEnabledBeforeSleep = false;
static bool blePausedByStandby = false;
static uint32_t lightSleepCycles = 0;
static uint32_t lightSleepTotalMs = 0;
static uint32_t bleConnectTimestamp = 0;
static bool bleConnParamsApplied = false;
void applyPowerModeBleParams(uint8_t mode);
void stopBle(bool fullDeinit = false);
void enterSafeLightSleep();

uint8_t quickSettingSlots[12]; // 12 bottoni (6 in pg15, 6 in pg16)

void loadQSSettings() {
  size_t len = preferences.getBytesLength("qs_cfg");
  if (len == 12) {
    preferences.getBytes("qs_cfg", quickSettingSlots, 12);
    for (int i = 0; i < 12; i++) {
      if (quickSettingSlots[i] > 6)
        quickSettingSlots[i] = QS_NONE;
    }
  } else {
    // Default setup
    quickSettingSlots[0] = QS_TIMEOUT;
    quickSettingSlots[1] = QS_SCREEN_ROTATE;
    quickSettingSlots[2] = QS_BLE_TOGGLE;
    quickSettingSlots[3] = QS_FLASHLIGHT;
    quickSettingSlots[4] = QS_BLE_ALWAYS_ON;
    quickSettingSlots[5] = QS_WAKE_MODE;
    for (int i = 6; i < 12; i++)
      quickSettingSlots[i] = QS_NONE;
    preferences.putBytes("qs_cfg", quickSettingSlots, 12);
  }
  // Se lo slot 5 era QS_NONE (da versioni precedenti), impostalo a QS_WAKE_MODE
  if (quickSettingSlots[5] == QS_NONE) {
    quickSettingSlots[5] = QS_WAKE_MODE;
    saveQSSettings();
  }
}

void saveQSSettings() { preferences.putBytes("qs_cfg", quickSettingSlots, 12); }

// Calculator Globals
String calcDisplay = "0";
String calcExpr = "";
String calcInputStr = "0";
float calcNum1 = 0.0;
char calcOp = ' ';
bool calcClearOnNext = false;

// --- NOTIFICATION SYSTEM (FASE 15) ---
#define MAX_NOTIFICATIONS 5
enum NotifPattern {
  NOTIF_PAT_FAST = 1,
  NOTIF_PAT_HEARTBEAT = 2,
  NOTIF_PAT_BREATHE = 3
};

struct WatchNotification {
  uint16_t borderColor;
  uint8_t ledPattern;
  uint16_t durationSec;
  char text[128];
};

WatchNotification notifQueue[MAX_NOTIFICATIONS];
int notifCount = 0;
int notifTotalInBatch = 0;
uint32_t notifStartTime = 0;
bool notifLedRunning = false;
uint32_t notifLedLastUpdate = 0;
int notifLedStep = 0;
int previousPageBeforeNotif = PAGE_WATCHFACE;
bool wasScreenOnBeforeNotif = true;

// Forward declaration per notifiche
void handleIncomingNotification(uint16_t color, uint8_t pattern,
                                uint16_t duration, const char *text);
void drawNotificationPopup(bool forceFullRedraw = false);
void handleNotificationClick(int x, int y);
void dismissCurrentNotification();
void updateNotificationLed();
void wakeScreenForNotification();

// Forward declaration per gestione schermo & standby (FASE 30)
void turnScreenOn(bool redraw = true);
void turnScreenOff();

// Forward declaration per batteria (Fase 17.4, 39.6 & 48.6)
void updateBatteryVoltageCache(bool force = false);
void sampleBatteryAtWakeup();
uint32_t getBatteryVoltage();
int calculateLutPercentage(uint32_t voltage);
uint32_t readRawBatteryVoltage();
extern uint32_t cachedBatteryVoltage;
int getBatteryPercentage(uint32_t voltage);
bool isBatteryCharging();
static uint32_t lastRawBatV = 0;
static uint32_t lastMinBatV = 0;
static uint32_t lastMaxBatV = 0;

// --- DIAGNOSTICA RESET & POWER PERSISTENTE (FASE 46.1) ---
struct BootDiagRecord {
  uint32_t bootCount;
  int lastResetReason;
  char lastResetStr[64];
  uint32_t prevUptimeSec;
  uint32_t prevBatteryMv;
  char prevState[32];
};

static BootDiagRecord currentDiag;

const char *getResetReasonString(esp_reset_reason_t r) {
  switch (r) {
  case ESP_RST_POWERON:
    return "POWERON (Accensione a freddo o ripristino linea 3.3V da cavo USB)";
  case ESP_RST_EXT:
    return "EXT_PIN (Reset esterno su pin EN)";
  case ESP_RST_SW:
    return "SOFTWARE (Riavvio software esp_restart)";
  case ESP_RST_PANIC:
    return "PANIC (Crash firmware / Guru Meditation)";
  case ESP_RST_INT_WDT:
    return "INT_WDT (Watchdog interrupt bloccato)";
  case ESP_RST_TASK_WDT:
    return "TASK_WDT (Task Watchdog timeout / Freeze loop o I2C)";
  case ESP_RST_WDT:
    return "RTC_WDT (Watchdog hardware RTC)";
  case ESP_RST_DEEPSLEEP:
    return "DEEPSLEEP (Risveglio normale da sonno profondo)";
  case ESP_RST_BROWNOUT:
    return "BROWNOUT (Calo critico tensione batteria sotto soglia minima)";
  case ESP_RST_SDIO:
    return "SDIO (Reset da bus SDIO)";
  default:
    return "UNKNOWN (Codice sconosciuto)";
  }
}

void initAndLogDiagnostics() {
  esp_reset_reason_t rstReason = esp_reset_reason();
  currentDiag.lastResetReason = (int)rstReason;
  strncpy(currentDiag.lastResetStr, getResetReasonString(rstReason),
          sizeof(currentDiag.lastResetStr) - 1);
  currentDiag.lastResetStr[sizeof(currentDiag.lastResetStr) - 1] = '\0';

  // Lettura e aggiornamento contatore boot da NVS
  uint32_t bootCount = preferences.getUInt("diag_boot_cnt", 0) + 1;
  preferences.putUInt("diag_boot_cnt", bootCount);
  currentDiag.bootCount = bootCount;

  currentDiag.prevUptimeSec = preferences.getUInt("diag_p_up", 0);
  currentDiag.prevBatteryMv = preferences.getUInt("diag_p_vbat", 0);
  String prevSt = preferences.getString("diag_p_st", "FIRST_BOOT");
  strncpy(currentDiag.prevState, prevSt.c_str(),
          sizeof(currentDiag.prevState) - 1);
  currentDiag.prevState[sizeof(currentDiag.prevState) - 1] = '\0';

  // Registra stato della nuova sessione in NVS
  preferences.putInt("diag_last_rst", (int)rstReason);
  preferences.putString("diag_rst_str", currentDiag.lastResetStr);
  preferences.putString("diag_p_st", "RUNNING");
  preferences.putUInt("diag_p_up", 0);

  // Stampa diagnostica su USB Serial (115200)
  Serial.println("\n=======================================================");
  Serial.println("               [SPACEWATCH DIAGNOSTICA]                ");
  Serial.println("=======================================================");
  Serial.printf(" Boot Totali        : #%u\n", bootCount);
  Serial.printf(" Causa Ultimo Reset : [%d] %s\n", (int)rstReason,
                currentDiag.lastResetStr);
  Serial.printf(
      " Sessione Precedente: Uptime %u sec (%u min %u sec) | VBat: %u mV\n",
      currentDiag.prevUptimeSec, currentDiag.prevUptimeSec / 60,
      currentDiag.prevUptimeSec % 60, currentDiag.prevBatteryMv);
  Serial.printf(" Stato Pre-Arresto  : %s\n", currentDiag.prevState);

  if (rstReason == ESP_RST_POWERON && currentDiag.prevUptimeSec > 30) {
    Serial.println(" [!] ANALISI HARDWARE: Rilevata perdita totale di "
                   "alimentazione durante l'uso!");
    Serial.println("     L'ESP32 e' stato riavviato a freddo via cavo USB dopo "
                   "che la linea 3.3V e' andata a 0V.");
    Serial.printf("     La tensione registrata prima del distacco era: %u mV\n",
                  currentDiag.prevBatteryMv);
  } else if (rstReason == ESP_RST_BROWNOUT) {
    Serial.println(" [!] ANALISI HARDWARE: Rilevato Brownout! La tensione "
                   "della batteria e' scesa sotto la soglia minima.");
  } else if (rstReason == ESP_RST_TASK_WDT) {
    Serial.println(" [!] ANALISI SOFTWARE: Il Task Watchdog e' scattato per "
                   "blocco loop o bus I2C!");
  } else if (rstReason == ESP_RST_PANIC) {
    Serial.println(" [!] ANALISI SOFTWARE: Rilevato crash del firmware (Guru "
                   "Meditation / Exception)!");
  }
  Serial.println(" Invia 'DIAG' su porta seriale per interrogare lo stato live "
                 "in memoria.");
  Serial.println("=======================================================\n");
}

DateTime safeRTCNow();

void printLiveDiagnostics() {
  uint32_t upSec = millis() / 1000;
  uint32_t batMv = getBatteryVoltage();
  int batPct = getBatteryPercentage(batMv);
  bool charging = isBatteryCharging();
  time_t nowEpoch = time(nullptr);
  struct tm locTm;
  localtime_r(&nowEpoch, &locTm);
  DateTime rtcDt = safeRTCNow();

  Serial.println("\n--- [SPACEWATCH TELEMETRIA & DIAGNOSTICA LIVE] ---");
  Serial.printf(" Uptime Corrente       : %u sec (%u min %u sec)\n", upSec,
                upSec / 60, upSec % 60);
  Serial.printf(
      " Orario Sistema (Loc)  : %04d-%02d-%02d %02d:%02d:%02d (Epoch: %ld)\n",
      locTm.tm_year + 1900, locTm.tm_mon + 1, locTm.tm_mday, locTm.tm_hour,
      locTm.tm_min, locTm.tm_sec, (long)nowEpoch);
  Serial.printf(" Orario RTC DS3231 UTC : %04d-%02d-%02d %02d:%02d:%02d "
                "(rtcFound=%d, NVS_Epoch=%lu)\n",
                rtcDt.year(), rtcDt.month(), rtcDt.day(), rtcDt.hour(),
                rtcDt.minute(), rtcDt.second(), rtcFound ? 1 : 0,
                (unsigned long)preferences.getULong("saved_epoch", 0));
  Serial.printf(
      " Batteria Live         : %d%% (comp=%u mV) | In ricarica: %s\n", batPct,
      batMv, charging ? "SI (USB)" : "NO (Batteria)");
  Serial.printf(
      " Ultima Lettura Raw ADC: %u mV (min=%u max=%u) | NVS Saved: %d%%\n",
      lastRawBatV, lastMinBatV, lastMaxBatV,
      preferences.getInt("saved_bat_pct", -1));
  Serial.printf(" Modalita' Energetica  : %d (%s) | CPU: %u MHz | Torcia: %s\n",
                powerMode,
                powerMode == 0 ? "SLEEP" : (powerMode == 1 ? "ECO" : "MAX"),
                getCpuFrequencyMhz(), isFlashlightMode ? "ON" : "OFF");
  esp_bt_controller_status_t btSt = esp_bt_controller_get_status();
  const char *btStStr =
      (btSt == ESP_BT_CONTROLLER_STATUS_IDLE)
          ? "IDLE(OFF)"
          : ((btSt == ESP_BT_CONTROLLER_STATUS_INITED) ? "INITED" : "ENABLED");
  bool btSleeping = (btSt == ESP_BT_CONTROLLER_STATUS_ENABLED)
                        ? esp_bt_controller_is_sleeping()
                        : false;
  Serial.printf(" Stato BLE             : %s (bleEn=%d, paused=%d) | BT Ctrl: "
                "%s | ModemSleepCfg=%d (sleeping=%d)\n",
                bleDeviceConnected
                    ? "CONNESSO"
                    : (bleEnabled ? "DISCONNESSO (In Adv)" : "SPENTO"),
                bleEnabled ? 1 : 0, blePausedByStandby ? 1 : 0, btStStr,
                s_btModemSleepConfigured ? 1 : 0, btSleeping ? 1 : 0);
  Serial.printf(" Timeout / WakeMode    : %u ms | wakeMode=%u | LightSleep: %u "
                "cicli (%u s)\n",
                screenTimeoutMs, (unsigned)wakeMode, lightSleepCycles,
                lightSleepTotalMs / 1000);
  Serial.printf(
      " Stato Schermo         : %s | Pagina: %d | Notifiche in coda: %d\n",
      isScreenOn ? "ACCESO" : "SPENTO (Standby)", (int)currentPage, notifCount);
  Serial.printf(" Memoria Heap Libera   : %u byte (Minima storica: %u byte)\n",
                (uint32_t)esp_get_free_heap_size(),
                (uint32_t)esp_get_minimum_free_heap_size());
  Serial.printf(" Causa Ultimo Reset    : [%d] %s\n",
                currentDiag.lastResetReason, currentDiag.lastResetStr);
  Serial.printf(" Boot Totali           : #%u\n", currentDiag.bootCount);
  Serial.printf(" Pre-Reset Uptime      : %u sec | Pre-Reset VBat: %u mV | "
                "Pre-Reset Stato: %s\n",
                currentDiag.prevUptimeSec, currentDiag.prevBatteryMv,
                currentDiag.prevState);
  Serial.println("---------------------------------------------------\n");
}

// --- TIMER GLOBALS ---
enum TimerState { T_STOPPED, T_RUNNING, T_PAUSED };
TimerState timerState = T_STOPPED;
int timerSetH = 0;
int timerSetM = 0;
int timerSetS = 0;
int timerRemH = 0;
int timerRemM = 0;
int timerRemS = 0;
uint32_t timerLastTick = 0;
bool timerBlink = false;

// --- STOPWATCH GLOBALS ---
enum StopwatchState { S_STOPPED, S_RUNNING, S_PAUSED };
StopwatchState stopwatchState = S_STOPPED;
uint32_t stopwatchLastTickMs = 0;
uint32_t stopwatchElapsedMs = 0;

// --- HARDENING RTC DS3231 & PERSISTENZA ORARIO (FASE 49.1) ---
static uint32_t lastRtcSyncMs = 0;
static uint32_t lastEpochNvsSaveMs = 0;
static const time_t MIN_VALID_EPOCH = 1735689600L; // 2025-01-01 00:00:00 UTC

bool isValidRtcDateTime(const DateTime &dt) {
  if (!dt.isValid())
    return false;
  uint16_t y = dt.year();
  uint8_t m = dt.month();
  uint8_t d = dt.day();
  uint8_t hh = dt.hour();
  uint8_t mm = dt.minute();
  uint8_t ss = dt.second();
  return (y >= 2025 && y <= 2036 && m >= 1 && m <= 12 && d >= 1 && d <= 31 &&
          hh <= 23 && mm <= 59 && ss <= 59);
}

void recoverWire1Bus() {
  // Sblocco hardware bus I2C secondario (SDA=10, SCL=11) in caso di slave
  // DS3231 bloccato
  Wire1.end();
  pinMode(RTC_SDA, INPUT_PULLUP);
  pinMode(RTC_SCL, OUTPUT);
  for (int i = 0; i < 9; i++) {
    digitalWrite(RTC_SCL, LOW);
    delayMicroseconds(10);
    digitalWrite(RTC_SCL, HIGH);
    delayMicroseconds(10);
    if (digitalRead(RTC_SDA) == HIGH)
      break;
  }
  Wire1.begin(RTC_SDA, RTC_SCL);
  Wire1.setClock(
      100000); // 100 kHz Standard Mode per massima immunita' al rumore
  Wire1.setTimeOut(30);
  if (rtc.begin(&Wire1)) {
    rtcFound = true;
  }
}

inline void setWire1ToRTC() {}

void saveValidEpochToNvs(time_t utcEpoch, bool force = false) {
  if (utcEpoch < MIN_VALID_EPOCH)
    return;
  uint32_t nowMs = millis();
  if (force || lastEpochNvsSaveMs == 0 ||
      (nowMs - lastEpochNvsSaveMs >= 300000UL)) {
    uint32_t prevSaved = preferences.getULong("saved_epoch", 0);
    if (force || abs((long)utcEpoch - (long)prevSaved) >= 30) {
      preferences.putULong("saved_epoch", (uint32_t)utcEpoch);
      lastEpochNvsSaveMs = nowMs;
    }
  }
}

bool readVerifiedRTC(DateTime &outDt) {
  for (int attempt = 0; attempt < 3; attempt++) {
    if (!rtcFound) {
      if (rtc.begin(&Wire1)) {
        rtcFound = true;
      } else {
        recoverWire1Bus();
      }
    }
    if (rtcFound) {
      DateTime dt1 = rtc.now();
      delayMicroseconds(500);
      DateTime dt2 = rtc.now();
      if (isValidRtcDateTime(dt1) && isValidRtcDateTime(dt2)) {
        long diff = (long)dt2.unixtime() - (long)dt1.unixtime();
        if (diff >= 0 && diff <= 2) {
          outDt = dt2;
          return true;
        }
      }
    }
    recoverWire1Bus();
    delay(5);
  }
  return false;
}

DateTime safeRTCNow() {
  DateTime now;
  if (readVerifiedRTC(now)) {
    return now;
  }
  time_t sysNow = time(nullptr);
  if (sysNow >= MIN_VALID_EPOCH) {
    return DateTime((uint32_t)sysNow);
  }
  if (rtcFound) {
    return rtc.now();
  }
  return DateTime(2026, 1, 1, 0, 0, 0);
}

float safeRTCGetTemp() {
  float t = 0.0;
  if (rtcFound) {
    t = rtc.getTemperature();
  }
  return t;
}

void safeRTCAdjust(DateTime dt) {
  if (!isValidRtcDateTime(dt)) {
    Serial.printf("RTC Adjust ignorato: data non valida (%04d-%02d-%02d)\n",
                  dt.year(), dt.month(), dt.day());
    return;
  }
  for (int attempt = 0; attempt < 3; attempt++) {
    if (!rtcFound) {
      if (rtc.begin(&Wire1)) {
        rtcFound = true;
      } else {
        recoverWire1Bus();
      }
    }
    if (rtcFound) {
      rtc.adjust(dt);
      delay(2);
      DateTime check = rtc.now();
      if (isValidRtcDateTime(check) &&
          abs((long)check.unixtime() - (long)dt.unixtime()) <= 3) {
        saveValidEpochToNvs((time_t)dt.unixtime(), true);
        return;
      }
    }
    recoverWire1Bus();
    delay(5);
  }
}

void updateRTCWithUTC();

void syncTimeFromRTC(bool force = false) {
  time_t sysNow = time(nullptr);
  bool sysValid = (sysNow >= MIN_VALID_EPOCH);

  // Throttling: se l'orologio di sistema e' gia' valido e sincronizzato negli
  // ultimi 15 minuti, evita transazioni I2C inutili ad ogni singolo risveglio
  // dello schermo
  if (!force && sysValid && lastRtcSyncMs > 0 &&
      (millis() - lastRtcSyncMs < 900000UL)) {
    return;
  }

  Serial.print("Syncing Time from RTC... ");
  DateTime validRtcDt;
  if (readVerifiedRTC(validRtcDt)) {
    time_t utcEpoch = (time_t)validRtcDt.unixtime();
    struct timeval tv = {utcEpoch, 0};
    settimeofday(&tv, NULL);
    tzset();
    lastRtcSyncMs = millis();
    saveValidEpochToNvs(utcEpoch, false);
    Serial.printf("Done (%04d-%02d-%02d %02d:%02d:%02d UTC).\n",
                  validRtcDt.year(), validRtcDt.month(), validRtcDt.day(),
                  validRtcDt.hour(), validRtcDt.minute(), validRtcDt.second());
  } else {
    // L'RTC ha restituito una data corrotta/azzerata (es. anno 2000 o timeout
    // I2C): MAI sovrascrivere l'orario di sistema con un valore invalido!
    if (sysValid) {
      Serial.println("WARN: RTC invalid/lost power -> Auto-healing RTC from "
                     "valid System UTC!");
      updateRTCWithUTC();
      lastRtcSyncMs = millis();
    } else {
      // Cold boot con RTC scarico/invalido: ripristina l'ultimo epoch valido da
      // NVS
      uint32_t savedEpoch = preferences.getULong("saved_epoch", 0);
      if ((time_t)savedEpoch >= MIN_VALID_EPOCH) {
        time_t restoredEpoch = (time_t)savedEpoch;
        struct timeval tv = {restoredEpoch, 0};
        settimeofday(&tv, NULL);
        tzset();
        Serial.printf("WARN: RTC invalid at boot -> Restored NVS epoch (%lu) & "
                      "healing RTC!\n",
                      (unsigned long)savedEpoch);
        updateRTCWithUTC();
        lastRtcSyncMs = millis();
      } else {
        Serial.println(
            "ERR: RTC invalid and no valid NVS epoch available yet.");
      }
    }
  }
}

// --- TIMEZONES ---
struct TimezoneItem {
  const char *name;
  const char *tz;
};

const TimezoneItem availableTimezones[] = {
    {"UTC", "UTC0"},
    {"Italy", "CET-1CEST,M3.5.0,M10.5.0/3"},
    {"New York", "EST5EDT,M3.2.0,M11.1.0"},
    {"London", "GMT0BST,M3.5.0/1,M10.5.0"},
    {"Tokyo", "JST-9"},
    {"Sydney", "AEST-10AEDT,M10.1.0,M4.1.0/3"}};
const int NUM_TIMEZONES = 6;
int timezoneIndex = 1;

// --- COLORS ---
#include <vector>

struct DynamicColor {
  String name;
  uint16_t value;
};

std::vector<DynamicColor> customColors;

uint16_t theme_bg;
uint16_t theme_line;
uint16_t theme_text;
uint16_t theme_screen_bg = TFT_BLACK;

int colorTarget = 0;
int blockRad = 0;
int blockGap = 2;
int sysFont = 0;
int blockAlpha = 255;

// UI State
int16_t startTouchX = -1, startTouchY = -1;
int16_t lastTouchX = 0, lastTouchY = 0;
bool wasTouched = false;

// Scroll State
int scrollY = 0;
bool isScrolling = false;
const int HEADER_HEIGHT = 40;
const int ITEM_HEIGHT = 50;
const int ITEM_MARGIN = 5;

// --- FORWARD DECLARATIONS ---
void drawBlockGrid(int pageIndex, bool forceFullRedraw = false);
void drawWidgetInBlock(int x, int y, int w, int h, int packed);
void handleBlockGridClick(int x, int y);
void saveLayoutToNVS();
void loadLayoutFromNVS();

bool is3dPrinterPage(int pageIndex);
bool is3dPrinterCloudPage(int pageIndex);
void draw3dPrinterFullscreen(bool forceFullRedraw = false);
void drawPrinterSafetyModal();
void handle3dPrinterClick(int x, int y);
void draw3dModelWidget(TFT_eSprite *pSpr, int x, int y, int w, int h);
void draw3dEtaWidget(TFT_eSprite *pSpr, int x, int y, int w, int h);
void draw3dTempsWidget(TFT_eSprite *pSpr, int x, int y, int w, int h);
void draw3dLayerWidget(TFT_eSprite *pSpr, int x, int y, int w, int h);
void draw3dAmsTempWidget(TFT_eSprite *pSpr, int x, int y, int w, int h);
void draw3dAmsHumidityWidget(TFT_eSprite *pSpr, int x, int y, int w, int h);
void draw3dAllTempsVerticalWidget(TFT_eSprite *pSpr, int x, int y, int w,
                                  int h);
void draw3dStatus2x1Widget(TFT_eSprite *pSpr, int x, int y, int w, int h);
void drawAnalogClockOnTarget(TFT_eSprite *pSpr, int x, int y, int w, int h);
void drawWeatherIconOnTarget(TFT_eSprite *pSpr, int cx, int cy,
                             uint8_t conditionId, uint16_t color);
void drawWeatherWidget(TFT_eSprite *pSpr, int x, int y, int w, int h);
void drawDigitalGiantWidget(TFT_eSprite *pSpr, int x, int y, int w, int h);

// --- MODULO METEO MULTI-CANALE (FASE 22) ---
struct WeatherTelemetry {
  int16_t temp = 22;
  int16_t tempMin = 14;
  int16_t tempMax = 24;
  uint8_t conditionId = 1; // 1: Sole, 2: P. Nuvoloso, 3: Nuvoloso, 4: Pioggia,
                           // 5: Temporale, 6: Neve, 7: Nebbia
  char city[20] = "Meteo";
  bool valid = false;
};
WeatherTelemetry weatherState;

void drawAppGrid(bool forceFullRedraw = false);
void handleAppGridClick(int x, int y);
void drawSettingsPage(bool forceFullRedraw = false);
void handleSettingsClick(int x, int y);
void drawDebugPage(bool forceFullRedraw = false);
void handleDebugClick(int x, int y);
void drawSleepSettingsPage(bool forceFullRedraw = false);
void handleSleepSettingsClick(int x, int y);
void drawTimeFormatPage(bool forceFullRedraw = false);
void handleTimeFormatClick(int x, int y);
void drawColorsMenu(bool forceFullRedraw = false);
void handleColorsMenuClick(int x, int y);
void drawColorPicker(bool forceFullRedraw = false);
void handleColorPickerClick(int x, int y);
void drawTimezonePage(bool forceFullRedraw = false);
void handleTimezoneClick(int x, int y);
void drawRTCInfoPage(bool forceFullRedraw = false);
void handleRTCInfoClick(int x, int y);
void drawTimeoutSelectionPage(bool forceFullRedraw = false);
void handleTimeoutSelectionClick(int x, int y);
void drawStatsPage(bool forceFullRedraw = false);
void handleStatsClick(int x, int y);
void drawQuickSettings(bool forceFullRedraw = false);
void handleQuickSettingsClick(int x, int y);
void drawCalculator(bool forceFullRedraw = false);
void handleCalculatorClick(int x, int y);
void drawTimerPage(bool forceFullRedraw = false);
void handleTimerClick(int x, int y);
void drawStopwatchPage(bool forceFullRedraw = false);
void handleStopwatchClick(int x, int y);

int getClickedItemIndex(int y);
void redrawCurrentPage(bool forceFullRedraw = true);
void handleCurrentPageClick(int x, int y);

inline void drawScreenBackground() {
  if (customBg) {
    tft.setSwapBytes(true);
    tft.pushImage(0, 0, 320, 170, customBg);
    tft.setSwapBytes(false);
  } else {
    tft.fillScreen(theme_screen_bg);
  }
}

void redrawCurrentPage(bool forceFullRedraw) {
  switch (currentPage) {
  case PAGE_WATCHFACE:
    drawBlockGrid(currentGridPage, forceFullRedraw);
    if (forceFullRedraw) {
      lastSecond = -1;
      lastMinute = -1;
    }
    break;
  case PAGE_APP_GRID:
    drawAppGrid(forceFullRedraw);
    break;
  case PAGE_SETTINGS:
    drawSettingsPage(forceFullRedraw);
    break;
  case PAGE_DEBUG:
    drawDebugPage(forceFullRedraw);
    break;
  case PAGE_SLEEP_SETTINGS:
    drawSleepSettingsPage(forceFullRedraw);
    break;
  case PAGE_TIME_FORMAT:
    drawTimeFormatPage(forceFullRedraw);
    break;
  case PAGE_COLORS_MENU:
    drawColorsMenu(forceFullRedraw);
    break;
  case PAGE_COLOR_PICKER:
    drawColorPicker(forceFullRedraw);
    break;
  case PAGE_TIMEZONE:
    drawTimezonePage(forceFullRedraw);
    break;
  case PAGE_RTC_INFO:
    drawRTCInfoPage(forceFullRedraw);
    break;
  case PAGE_TIMEOUT_SELECTION:
    drawTimeoutSelectionPage(forceFullRedraw);
    break;
  case PAGE_STATS:
    drawStatsPage(forceFullRedraw);
    break;
  case PAGE_QUICK_SETTINGS_1:
  case PAGE_QUICK_SETTINGS_2:
    drawQuickSettings(forceFullRedraw);
    break;
  case PAGE_CALCULATOR:
    drawCalculator(forceFullRedraw);
    break;
  case PAGE_TIMER:
    drawTimerPage(forceFullRedraw);
    break;
  case PAGE_STOPWATCH:
    drawStopwatchPage(forceFullRedraw);
    break;
  case PAGE_NOTIFICATION:
    drawNotificationPopup(forceFullRedraw);
    break;
  default:
    break;
  }
}

void handleCurrentPageClick(int x, int y) {
  switch (currentPage) {
  case PAGE_NOTIFICATION:
    handleNotificationClick(x, y);
    break;
  case PAGE_WATCHFACE:
    handleBlockGridClick(x, y);
    break;
  case PAGE_APP_GRID:
    handleAppGridClick(x, y);
    break;
  case PAGE_SETTINGS:
    handleSettingsClick(x, y);
    break;
  case PAGE_DEBUG:
    handleDebugClick(x, y);
    break;
  case PAGE_SLEEP_SETTINGS:
    handleSleepSettingsClick(x, y);
    break;
  case PAGE_TIME_FORMAT:
    handleTimeFormatClick(x, y);
    break;
  case PAGE_COLORS_MENU:
    handleColorsMenuClick(x, y);
    break;
  case PAGE_COLOR_PICKER:
    handleColorPickerClick(x, y);
    break;
  case PAGE_TIMEZONE:
    handleTimezoneClick(x, y);
    break;
  case PAGE_RTC_INFO:
    handleRTCInfoClick(x, y);
    break;
  case PAGE_TIMEOUT_SELECTION:
    handleTimeoutSelectionClick(x, y);
    break;
  case PAGE_STATS:
    handleStatsClick(x, y);
    break;
  case PAGE_QUICK_SETTINGS_1:
  case PAGE_QUICK_SETTINGS_2:
    handleQuickSettingsClick(x, y);
    break;
  case PAGE_CALCULATOR:
    handleCalculatorClick(x, y);
    break;
  case PAGE_TIMER:
    handleTimerClick(x, y);
    break;
  case PAGE_STOPWATCH:
    handleStopwatchClick(x, y);
    break;
  default:
    break;
  }
}

void updateRTCWithUTC() {
  setWire1ToRTC();
  time_t now = time(nullptr);
  if (now < MIN_VALID_EPOCH) {
    return; // Non scrivere mai sull'RTC un orario di sistema non valido (<
            // 2025)
  }
  struct tm utc_tm;
  gmtime_r(&now, &utc_tm);
  DateTime utcTime(utc_tm.tm_year + 1900, utc_tm.tm_mon + 1, utc_tm.tm_mday,
                   utc_tm.tm_hour, utc_tm.tm_min, utc_tm.tm_sec);
  safeRTCAdjust(utcTime);
  Serial.println("RTC Updated with UTC Time");
}

void drawAlphaRoundRect(int x, int y, int w, int h, int radius, uint16_t color,
                        uint8_t alpha, int vpX = 0, int vpY = 0) {
  if (w <= 0 || h <= 0)
    return;

  // 1. Modalità Tinta Unita (!customBg): applica alpha blend tra 'color'
  // (theme_bg) e 'theme_screen_bg'
  if (!customBg) {
    uint16_t blended =
        (alpha == 255)
            ? color
            : ((alpha == 0) ? theme_screen_bg
                            : tft.alphaBlend(alpha, color, theme_screen_bg));
    tft.fillRoundRect(x, y, w, h, radius, blended);
    return;
  }

  // 2. Modalità Sfondo Immagine (customBg presente) con opacità 100%
  if (alpha == 255) {
    tft.fillRoundRect(x, y, w, h, radius, color);
    return;
  }

  // 3. Modalità Sfondo Immagine con alpha < 255 (incluso alpha == 0):
  // Disegna a scanline ripristinando SEMPRE i pixel originali di customBg.
  // Se alpha == 0, ripristina bgPixel puro da customBg, cancellando il vecchio
  // testo ed eliminando qualsiasi sovrapposizione/glitch prima di ridisegnare!
  uint16_t lineBuf[320];
  int drawW = (w > 320) ? 320 : w;

  for (int sy = 0; sy < h; sy++) {
    int curY = y + sy;
    if (curY < 0 || curY >= 170)
      continue;
    int bgY = curY + vpY;
    if (bgY < 0 || bgY >= 170)
      bgY = (curY >= 0 && curY < 170) ? curY : 0;

    for (int sx = 0; sx < drawW; sx++) {
      int curX = x + sx;
      if (curX < 0 || curX >= 320) {
        lineBuf[sx] = color;
        continue;
      }
      int bgX = curX + vpX;
      if (bgX < 0 || bgX >= 320)
        bgX = (curX >= 0 && curX < 320) ? curX : 0;

      uint16_t bgPixel = customBg[bgY * 320 + bgX];

      bool inside = true;
      if (radius > 0) {
        int rx = sx, ry = sy;
        if (sx < radius)
          rx = radius - sx;
        else if (sx >= w - radius)
          rx = sx - (w - radius - 1);
        else
          rx = 0;
        if (sy < radius)
          ry = radius - sy;
        else if (sy >= h - radius)
          ry = sy - (h - radius - 1);
        else
          ry = 0;
        if (rx * rx + ry * ry > radius * radius)
          inside = false;
      }

      if (inside) {
        // bgPixel e color sono in formato nativo RGB565. tft.alphaBlend opera
        // direttamente in formato nativo (FASE 37.1)
        uint16_t blended =
            (alpha == 0) ? bgPixel : tft.alphaBlend(alpha, color, bgPixel);
        lineBuf[sx] = blended;
      } else {
        lineBuf[sx] = bgPixel;
      }
    }
    tft.setSwapBytes(true);
    tft.pushImage(x, curY, drawW, 1, lineBuf);
    tft.setSwapBytes(false);
  }
}
void drawAlphaRect(int x, int y, int w, int h, uint16_t color, uint8_t alpha,
                   int vpX = 0, int vpY = 0) {
  drawAlphaRoundRect(x, y, w, h, 0, color, alpha, vpX, vpY);
}

void drawListMenu(const char *title, const char **items, int count,
                  bool forceFullRedraw, int activeIndex = -1) {
  tft.resetViewport();

  if (forceFullRedraw) {
    drawScreenBackground();
    drawAlphaRect(0, 0, tft.width(), HEADER_HEIGHT, theme_bg, blockAlpha);
    tft.setTextFont(4);
    tft.setTextSize(1);
    tft.setTextColor(
        theme_text); // remove theme_bg background to allow transparency
    tft.setTextDatum(MC_DATUM);
    tft.drawString(title, tft.width() / 2, HEADER_HEIGHT / 2);
    tft.drawString("<", 20, HEADER_HEIGHT / 2);
    tft.drawLine(0, HEADER_HEIGHT, tft.width(), HEADER_HEIGHT, TFT_DARKGREY);
  }

  tft.setViewport(0, HEADER_HEIGHT, tft.width(), tft.height() - HEADER_HEIGHT);
  if (customBg) {
    tft.setSwapBytes(true);
    tft.pushImage(0, -HEADER_HEIGHT, 320, 170, customBg);
    tft.setSwapBytes(false);
  } else {
    tft.fillScreen(theme_bg);
  }

  int listHeight = count * (ITEM_HEIGHT + ITEM_MARGIN);
  int maxScroll = listHeight - (tft.height() - HEADER_HEIGHT - 10);
  if (maxScroll < 0)
    maxScroll = 0;
  if (scrollY < 0)
    scrollY = 0;
  if (scrollY > maxScroll)
    scrollY = maxScroll;

  int startY = 5 - scrollY;

  tft.setTextFont(4);
  tft.setTextSize(1);
  tft.setTextDatum(MC_DATUM);
  tft.setTextColor(theme_text);

  for (int i = 0; i < count; i++) {
    int y = startY + i * (ITEM_HEIGHT + ITEM_MARGIN);
    if (y + ITEM_HEIGHT < 0)
      continue;
    if (y > tft.height())
      break;

    drawAlphaRoundRect(5, y, tft.width() - 10, ITEM_HEIGHT, 8, theme_bg,
                       blockAlpha, 0, HEADER_HEIGHT);
    tft.drawRoundRect(5, y, tft.width() - 10, ITEM_HEIGHT, 8, theme_line);
    if (i == activeIndex) {
      tft.drawRoundRect(6, y + 1, tft.width() - 12, ITEM_HEIGHT - 2, 7,
                        theme_line);
      tft.drawRoundRect(7, y + 2, tft.width() - 14, ITEM_HEIGHT - 4, 6,
                        theme_line);
    }
    tft.drawString(items[i], tft.width() / 2, y + ITEM_HEIGHT / 2);
  }

  tft.resetViewport();
}

const char *homeItems[] = {"Statistiche", "Calcolatrice", "Settings"};
void drawAppGrid(bool forceFullRedraw) {
  drawListMenu("Home", homeItems, 3, forceFullRedraw);
}

void drawStatsPage(bool forceFullRedraw) {
  if (forceFullRedraw) {
    drawScreenBackground();
    drawAlphaRect(0, 0, tft.width(), HEADER_HEIGHT, theme_bg, blockAlpha);

    tft.setTextFont(4);
    tft.setTextSize(1);
    tft.setTextColor(theme_text);
    tft.setTextDatum(MC_DATUM);
    tft.drawString("Statistiche", tft.width() / 2, HEADER_HEIGHT / 2);
    tft.setTextDatum(ML_DATUM);
    tft.drawString(" <", 10, HEADER_HEIGHT / 2);
    tft.drawLine(0, HEADER_HEIGHT, tft.width(), HEADER_HEIGHT, TFT_DARKGREY);
  }

  drawAlphaRect(0, HEADER_HEIGHT + 1, tft.width(),
                tft.height() - HEADER_HEIGHT - 1, theme_bg, blockAlpha);

  // Use a viewport to clip text scrolling under the header
  tft.setViewport(0, HEADER_HEIGHT + 1, tft.width(),
                  tft.height() - HEADER_HEIGHT - 1);

  tft.setTextFont(2);
  tft.setTextSize(1);
  tft.setTextColor(theme_text);
  tft.setTextDatum(TL_DATUM);

  int y = 5 + scrollY; // Start slightly below header, apply scroll
  int lh = 25;
  char buf[64];

  // Uptime
  uint32_t uptimeSec = millis() / 1000;
  sprintf(buf, "Uptime: %02dh %02dm %02ds", uptimeSec / 3600,
          (uptimeSec % 3600) / 60, uptimeSec % 60);
  tft.drawString(buf, 20, y);
  y += lh;

  // Since last wake
  uint32_t wakeSec = (millis() - lastWakeTimestamp) / 1000;
  sprintf(buf, "Da risveglio: %02dm %02ds", wakeSec / 60, wakeSec % 60);
  tft.drawString(buf, 20, y);
  y += lh;

  // Battery live telemetry
  uint32_t batV = getBatteryVoltage();
  int batPct = getBatteryPercentage(batV);
  sprintf(buf, "Batteria: %d%% (%u mV / raw %u)", batPct, batV, lastRawBatV);
  tft.drawString(buf, 20, y);

  tft.resetViewport();
}

void drawQuickSettings(bool forceFullRedraw) {
  if (forceFullRedraw) {
    drawScreenBackground();
    drawAlphaRect(0, 0, tft.width(), HEADER_HEIGHT, theme_bg, blockAlpha);

    tft.setTextFont(4);
    tft.setTextSize(1);
    tft.setTextColor(theme_text);
    tft.setTextDatum(MC_DATUM);

    char title[30];
    sprintf(title, "Quick Sets %d/2",
            (currentPage == PAGE_QUICK_SETTINGS_1 ? 1 : 2));
    tft.drawString(title, tft.width() / 2, HEADER_HEIGHT / 2);

    tft.setTextDatum(ML_DATUM);
    tft.drawString(" ^", 10, HEADER_HEIGHT / 2);

    // Page indicators
    tft.fillCircle(
        tft.width() - 30, HEADER_HEIGHT / 2, 3,
        (currentPage == PAGE_QUICK_SETTINGS_1 ? theme_text : TFT_DARKGREY));
    tft.fillCircle(
        tft.width() - 15, HEADER_HEIGHT / 2, 3,
        (currentPage == PAGE_QUICK_SETTINGS_2 ? theme_text : TFT_DARKGREY));

    tft.drawLine(0, HEADER_HEIGHT, tft.width(), HEADER_HEIGHT, TFT_DARKGREY);
  }

  tft.setTextFont(2);
  tft.setTextSize(1);
  tft.setTextColor(theme_text);
  tft.setTextDatum(MC_DATUM);

  int rectW = 90;
  int rectH = 45;
  int gapX = 15;
  int gapY = 10;
  int startX = (tft.width() - (3 * rectW + 2 * gapX)) / 2 + rectW / 2;
  int startY = HEADER_HEIGHT + 10;

  int offset = (currentPage == PAGE_QUICK_SETTINGS_1) ? 0 : 6;

  for (int i = 0; i < 6; i++) {
    int row = i / 3;
    int col = i % 3;
    int x = (startX - rectW / 2) + col * (rectW + gapX);
    int y = startY + row * (rectH + gapY);

    int action = quickSettingSlots[i + offset];

    drawAlphaRoundRect(x, y, rectW, rectH, 6, theme_bg, blockAlpha);
    tft.drawRoundRect(x, y, rectW, rectH, 6, theme_line);

    int cx = x + rectW / 2;
    int cy = y + rectH / 2;

    switch (action) {
    case QS_TIMEOUT: {
      char timeoutStr[20];
      if (screenTimeoutMs == 0)
        sprintf(timeoutStr, "T: On");
      else if (screenTimeoutMs < 60000)
        sprintf(timeoutStr, "T: %ds", screenTimeoutMs / 1000);
      else
        sprintf(timeoutStr, "T: %dm", screenTimeoutMs / 60000);
      tft.drawString(timeoutStr, cx, cy);
    } break;
    case QS_SCREEN_ROTATE:
      tft.drawString(isScreenDX ? "Screen: DX" : "Screen: SX", cx, cy);
      break;
    case QS_BLE_TOGGLE:
      tft.drawString(bleEnabled ? "BLE ON" : "BLE OFF", cx, cy);
      break;
    case QS_FLASHLIGHT:
      tft.drawString(isFlashlightMode ? tr("Torcia ON", "Torch ON")
                                      : tr("Torcia OFF", "Torch OFF"),
                     cx, cy);
      break;
    case QS_BLE_ALWAYS_ON: {
      const char *pwrStr = "Pwr: Eco";
      if (powerMode == PWR_STANDBY_SLEEP)
        pwrStr = "Pwr: Sleep";
      else if (powerMode == PWR_PERFORMANCE_AON)
        pwrStr = "Pwr: Max";
      tft.drawString(pwrStr, cx, cy);
    } break;
    case QS_WAKE_MODE: {
      const char *wmStr = "Wake: Entrambi";
      if (wakeMode == WAKE_BUTTON_ONLY) {
        wmStr = tr("Wake: Tasto", "Wake: Button");
      } else if (wakeMode == WAKE_TOUCH_ONLY) {
        wmStr = "Wake: Touch";
      } else {
        wmStr = tr("Wake: Tutti", "Wake: Both");
      }
      tft.drawString(wmStr, cx, cy);
    } break;
    case QS_NONE:
    default:
      // Vuoto
      break;
    }
  }
}

void handleQuickSettingsClick(int x, int y) {
  if (y < HEADER_HEIGHT) {
    currentPage = PAGE_WATCHFACE;
    drawBlockGrid(currentGridPage, true);
    lastSecond = -1;
    lastMinute = -1;
    return;
  }

  int rectW = 90;
  int rectH = 45;
  int gapX = 15;
  int gapY = 10;
  int startX = (tft.width() - (3 * rectW + 2 * gapX)) / 2;
  int startY = HEADER_HEIGHT + 10;

  int col = -1;
  int row = -1;

  if (x >= startX && x <= startX + rectW)
    col = 0;
  else if (x >= startX + rectW + gapX && x <= startX + 2 * rectW + gapX)
    col = 1;
  else if (x >= startX + 2 * rectW + 2 * gapX &&
           x <= startX + 3 * rectW + 2 * gapX)
    col = 2;

  if (y >= startY && y <= startY + rectH)
    row = 0;
  else if (y >= startY + rectH + gapY && y <= startY + 2 * rectH + gapY)
    row = 1;

  if (col != -1 && row != -1) {
    int index = row * 3 + col;
    int offset = (currentPage == PAGE_QUICK_SETTINGS_1) ? 0 : 6;
    int action = quickSettingSlots[index + offset];

    switch (action) {
    case QS_TIMEOUT:
      if (screenTimeoutMs == 15000)
        screenTimeoutMs = 25000;
      else if (screenTimeoutMs == 25000)
        screenTimeoutMs = 60000;
      else if (screenTimeoutMs == 60000)
        screenTimeoutMs = 0;
      else
        screenTimeoutMs = 15000;
      preferences.putUInt("timeout", screenTimeoutMs);
      drawQuickSettings(false);
      Serial.printf("Timeout Toggled: %d ms\n", screenTimeoutMs);
      break;
    case QS_SCREEN_ROTATE:
      isScreenDX = !isScreenDX;
      preferences.putBool("screen_dx", isScreenDX);
      tft.setRotation(isScreenDX ? 3 : 1);
      drawQuickSettings(true);
      Serial.printf("Screen Rotation Toggled: %s\n", isScreenDX ? "DX" : "SX");
      break;
    case QS_BLE_TOGGLE:
      if (bleEnabled) {
        bleWasEnabledBeforeSleep = false;
        blePausedByStandby = false;
        stopBle(true);
      } else {
        blePausedByStandby = false;
        initBle();
        bleEnabled = true;
      }
      drawQuickSettings(false);
      Serial.printf("BLE Toggled: %s\n", bleEnabled ? "ON" : "OFF");
      break;
    case QS_FLASHLIGHT:
      isFlashlightMode = !isFlashlightMode;
      setExternalLedSafe(isFlashlightMode, false);
      if (!isFlashlightMode) {
        delay(100);
        sampleBatteryAtWakeup();
      }
      drawQuickSettings(false);
      Serial.printf("Torcia LED: %s (Soft-Start)\n",
                    isFlashlightMode ? "ON" : "OFF");
      break;
    case QS_BLE_ALWAYS_ON:
      powerMode = (powerMode + 1) % 3;
      bleAlwaysOn = (powerMode != PWR_STANDBY_SLEEP);
      preferences.putUChar("pwr_mode", powerMode);
      preferences.putBool("ble_aon", bleAlwaysOn);
      applyPowerModeBleParams(powerMode);
      if (bleEnabled && !bleDeviceConnected && pServer) {
        BLEDevice::startAdvertising();
      }
      drawQuickSettings(false);
      Serial.printf("Power Mode Toggled: %d (%s)\n", powerMode,
                    powerMode == 0 ? "SLEEP"
                                   : (powerMode == 1 ? "ECO" : "MAX"));
      break;
    case QS_WAKE_MODE:
      if (wakeMode == WAKE_BOTH) {
        wakeMode = WAKE_BUTTON_ONLY;
      } else if (wakeMode == WAKE_BUTTON_ONLY) {
        wakeMode = WAKE_TOUCH_ONLY;
      } else {
        wakeMode = WAKE_BOTH;
      }
      preferences.putUChar("wake_mode", wakeMode);
      drawQuickSettings(false);
      Serial.printf("Wake Mode Toggled: %d\n", wakeMode);
      break;
    case QS_NONE:
    default:
      break;
    }
  }
}

void handleStatsClick(int x, int y) {
  if (y < HEADER_HEIGHT && x < 80) {
    currentPage = PAGE_APP_GRID;
    drawAppGrid(true);
  }
}

void handleHomeButton(void *user_data) {
  if (currentPage == PAGE_NOTIFICATION) {
    dismissCurrentNotification();
    return;
  }
  currentPage = PAGE_WATCHFACE;
  currentGridPage = homeGridPage;
  drawBlockGrid(currentGridPage, true);
  lastSecond = -1;
  lastMinute = -1;
  lastActivityTime = millis();
  Serial.println("Home Button Pressed!");
}

void drawTimerPage(bool forceFullRedraw) {
  if (forceFullRedraw) {
    drawScreenBackground();
  }

  int btnH = 30;
  int btnW = 85;
  int space = (tft.width() - 3 * btnW) / 4;
  int colX[3] = {space, space * 2 + btnW, space * 3 + btnW * 2};

  int topY = 10;
  int topH = tft.height() - btnH - 20; // 170 - 30 - 20 = 120

  uint16_t cText =
      (timerState == T_STOPPED && timerBlink) ? TFT_RED : theme_text;
  tft.setTextColor(cText);
  tft.setTextDatum(MC_DATUM);

  int tH = (timerState == T_STOPPED) ? timerSetH : timerRemH;
  int tM = (timerState == T_STOPPED) ? timerSetM : timerRemM;
  int tS = (timerState == T_STOPPED) ? timerSetS : timerRemS;
  int vals[3] = {tH, tM, tS};
  const char *labels[3] = {"Ore", "Min", "Sec"};

  for (int i = 0; i < 3; i++) {
    // Clear and draw top block
    drawAlphaRoundRect(colX[i], topY, btnW, topH, 5, theme_bg, blockAlpha);
    tft.drawRoundRect(colX[i], topY, btnW, topH, 5, theme_line);

    // Draw Number
    tft.setTextColor(cText);
    tft.setTextFont(6);
    char buf[5];
    sprintf(buf, "%02d", vals[i]);
    tft.drawString(buf, colX[i] + btnW / 2, topY + topH / 2);

    // Draw Controls or Labels
    if (timerState == T_STOPPED && !timerBlink) {
      tft.setTextColor(theme_line);
      tft.setTextFont(4);
      tft.drawString("+", colX[i] + btnW / 2, topY + 15);
      tft.drawString("-", colX[i] + btnW / 2, topY + topH - 12);
    } else {
      tft.setTextColor(theme_line);
      tft.setTextFont(2);
      tft.drawString(labels[i], colX[i] + btnW / 2, topY + topH - 12);
    }
  }

  int btnY = tft.height() - 35;

  if (forceFullRedraw) {
    // We already cleared background, just draw backgrounds for buttons
    drawAlphaRect(0, btnY - 2, tft.width(), btnH + 4, theme_bg,
                  0); // No full bar, simply individual buttons
  }

  tft.setTextFont(2);
  tft.setTextColor(theme_text);

  // Left Button
  drawAlphaRoundRect(colX[0], btnY, btnW, btnH, 5, theme_bg, blockAlpha);
  tft.drawRoundRect(colX[0], btnY, btnW, btnH, 5, theme_line);
  tft.drawString("Reset", colX[0] + btnW / 2, btnY + btnH / 2);

  // Middle Button
  drawAlphaRoundRect(colX[1], btnY, btnW, btnH, 5, theme_bg, blockAlpha);
  tft.drawRoundRect(colX[1], btnY, btnW, btnH, 5, theme_line);
  if (timerState == T_RUNNING)
    tft.drawString("Pausa", colX[1] + btnW / 2, btnY + btnH / 2);
  else if (timerState == T_PAUSED)
    tft.drawString("Riprendi", colX[1] + btnW / 2, btnY + btnH / 2);
  else
    tft.drawString("---", colX[1] + btnW / 2, btnY + btnH / 2);

  // Right Button
  drawAlphaRoundRect(colX[2], btnY, btnW, btnH, 5, theme_bg, blockAlpha);
  tft.drawRoundRect(colX[2], btnY, btnW, btnH, 5, theme_line);
  if (timerBlink || timerState != T_STOPPED)
    tft.drawString("Stop", colX[2] + btnW / 2, btnY + btnH / 2);
  else
    tft.drawString("Start", colX[2] + btnW / 2, btnY + btnH / 2);
}

void handleTimerClick(int x, int y) {
  int btnY = tft.height() - 35;
  int btnW = 85;
  int space = (tft.width() - 3 * btnW) / 4;
  int colX[3] = {space, space * 2 + btnW, space * 3 + btnW * 2};

  if (y >= btnY - 5) {
    // Reset
    if (x >= colX[0] && x <= colX[0] + btnW) {
      timerSetH = 0;
      timerSetM = 0;
      timerSetS = 0;
      timerState = T_STOPPED;
      timerBlink = false;
      digitalWrite(PIN_EXTERNAL_LED, LOW);
      isFlashlightMode = false;
    }
    // Pause / Resume
    else if (x >= colX[1] && x <= colX[1] + btnW) {
      if (timerState == T_RUNNING) {
        timerState = T_PAUSED;
      } else if (timerState == T_PAUSED) {
        timerState = T_RUNNING;
        timerLastTick = millis();
      }
    }
    // Start / Stop
    else if (x >= colX[2] && x <= colX[2] + btnW) {
      if (timerState == T_STOPPED && !timerBlink &&
          (timerSetH > 0 || timerSetM > 0 || timerSetS > 0)) {
        timerRemH = timerSetH;
        timerRemM = timerSetM;
        timerRemS = timerSetS;
        timerState = T_RUNNING;
        timerBlink = false;
        timerLastTick = millis();
      } else {
        timerState = T_STOPPED;
        timerBlink = false;
        digitalWrite(PIN_EXTERNAL_LED, LOW);
        isFlashlightMode = false;
      }
    }
  } else if (timerState == T_STOPPED && !timerBlink) {
    int col = -1;
    if (x >= colX[0] && x <= colX[0] + btnW)
      col = 0;
    else if (x >= colX[1] && x <= colX[1] + btnW)
      col = 1;
    else if (x >= colX[2] && x <= colX[2] + btnW)
      col = 2;

    int topY = 10;
    int topH = tft.height() - 30 - 20;
    int yCenter = topY + topH / 2;

    if (col != -1) {
      if (y < yCenter) {
        if (col == 0) {
          timerSetH++;
          if (timerSetH > 99)
            timerSetH = 0;
        } else if (col == 1) {
          timerSetM++;
          if (timerSetM > 59)
            timerSetM = 0;
        } else if (col == 2) {
          timerSetS++;
          if (timerSetS > 59)
            timerSetS = 0;
        }
      } else if (y > yCenter && y < btnY - 5) {
        if (col == 0) {
          timerSetH--;
          if (timerSetH < 0)
            timerSetH = 99;
        } else if (col == 1) {
          timerSetM--;
          if (timerSetM < 0)
            timerSetM = 59;
        } else if (col == 2) {
          timerSetS--;
          if (timerSetS < 0)
            timerSetS = 59;
        }
      }
    }
  }
  drawTimerPage(false);
}

void drawStopwatchPage(bool forceFullRedraw) {
  if (forceFullRedraw) {
    drawScreenBackground();
  }

  int btnH = 30;
  int btnW = 85;
  int space = (tft.width() - 3 * btnW) / 4;
  int colX[3] = {space, space * 2 + btnW, space * 3 + btnW * 2};

  int topY = 10;
  int topH = tft.height() - btnH - 20;

  tft.setTextColor(theme_text);
  tft.setTextDatum(MC_DATUM);

  uint32_t currentMs = stopwatchElapsedMs;
  if (stopwatchState == S_RUNNING) {
    currentMs += (millis() - stopwatchLastTickMs);
  }

  int tM = (currentMs / 60000) % 100;
  int tS = (currentMs / 1000) % 60;
  int tC = (currentMs / 10) % 100;

  int vals[3] = {tM, tS, tC};
  const char *labels[3] = {"Min", "Sec", "Cen"};

  for (int i = 0; i < 3; i++) {
    drawAlphaRoundRect(colX[i], topY, btnW, topH, 5, theme_bg, blockAlpha);
    tft.drawRoundRect(colX[i], topY, btnW, topH, 5, theme_line);

    tft.setTextColor(theme_text);
    tft.setTextFont(6);
    char buf[5];
    sprintf(buf, "%02d", vals[i]);
    tft.drawString(buf, colX[i] + btnW / 2, topY + topH / 2);

    tft.setTextColor(theme_line);
    tft.setTextFont(2);
    tft.drawString(labels[i], colX[i] + btnW / 2, topY + 15);
  }

  int btnY = tft.height() - 35;

  if (forceFullRedraw) {
    drawAlphaRect(0, btnY - 2, tft.width(), btnH + 4, theme_bg, 0);
  }

  tft.setTextFont(2);
  tft.setTextColor(theme_text);

  drawAlphaRoundRect(colX[0], btnY, btnW, btnH, 5, theme_bg, blockAlpha);
  tft.drawRoundRect(colX[0], btnY, btnW, btnH, 5, theme_line);
  tft.drawString("Reset", colX[0] + btnW / 2, btnY + btnH / 2);

  drawAlphaRoundRect(colX[1], btnY, btnW, btnH, 5, theme_bg, blockAlpha);
  tft.drawRoundRect(colX[1], btnY, btnW, btnH, 5, theme_line);
  tft.drawString("---", colX[1] + btnW / 2, btnY + btnH / 2);

  drawAlphaRoundRect(colX[2], btnY, btnW, btnH, 5, theme_bg, blockAlpha);
  tft.drawRoundRect(colX[2], btnY, btnW, btnH, 5, theme_line);
  if (stopwatchState == S_RUNNING)
    tft.drawString("Stop", colX[2] + btnW / 2, btnY + btnH / 2);
  else
    tft.drawString("Start", colX[2] + btnW / 2, btnY + btnH / 2);
}

void handleStopwatchClick(int x, int y) {
  int btnY = tft.height() - 35;
  int btnW = 85;
  int space = (tft.width() - 3 * btnW) / 4;
  int colX[3] = {space, space * 2 + btnW, space * 3 + btnW * 2};

  if (y >= btnY - 5) {
    if (x >= colX[0] && x <= colX[0] + btnW) {
      stopwatchState = S_STOPPED;
      stopwatchElapsedMs = 0;
    } else if (x >= colX[2] && x <= colX[2] + btnW) {
      if (stopwatchState == S_STOPPED || stopwatchState == S_PAUSED) {
        stopwatchState = S_RUNNING;
        stopwatchLastTickMs = millis();
      } else {
        stopwatchState = S_PAUSED;
        stopwatchElapsedMs += (millis() - stopwatchLastTickMs);
      }
    }
  }
  drawStopwatchPage(false);
}

void drawCalculator(bool forceFullRedraw) {
  const int C_HDR = 0;   // Header removed
  const int C_DISP = 40; // Taller display for 2 lines
  const int C_GAP = 4;   // Larger gaps

  if (forceFullRedraw) {
    drawScreenBackground();
  }

  // Display Area (starting from the top)
  int dispY = 2;
  // Fully clear display area to prevent ghosting
  drawAlphaRect(10, dispY, tft.width() - 20, C_DISP, theme_bg, blockAlpha);
  tft.drawRect(10, dispY, tft.width() - 20, C_DISP, theme_line);

  // Main display line
  tft.setTextColor(TFT_WHITE);
  tft.setTextFont(4); // Use Font 4
  tft.setTextSize(1); // Set size to 1 for a smaller continuous string
  tft.setTextDatum(MR_DATUM);
  tft.drawString(calcDisplay.c_str(), tft.width() - 25, dispY + C_DISP / 2);

  // Button Grid
  const char *btns[] = {"7", "8", "9", "/", "4", "5", "6", "*",
                        "1", "2", "3", "-", "C", "0", "=", "+"};

  int gridY = dispY + C_DISP + C_GAP;
  int gridH = tft.height() - gridY - 2;
  int btnW = (tft.width() - 50) / 4;
  int btnH = (gridH - (3 * C_GAP)) / 4;

  tft.setTextDatum(MC_DATUM);
  tft.setTextFont(2); // Use smaller font for buttons
  tft.setTextSize(1);
  for (int i = 0; i < 16; i++) {
    int row = i / 4;
    int col = i % 4;
    int bx = 10 + col * (btnW + 10);
    int by = gridY + row * (btnH + C_GAP);

    // Using theme_bg with blockAlpha for the buttons
    drawAlphaRect(bx, by, btnW, btnH, theme_bg, blockAlpha);
    tft.drawRect(bx, by, btnW, btnH, theme_line);
    tft.setTextColor(TFT_WHITE);
    tft.drawString(btns[i], bx + btnW / 2, by + btnH / 2);
  }
}

void handleCalculatorClick(int x, int y) {
  const int C_DISP = 40;
  const int C_GAP = 4;
  const int dispY = 2;
  const int gridY = dispY + C_DISP + C_GAP;

  if (y < gridY)
    return;

  int gridH = tft.height() - gridY - 2;
  int btnW = (tft.width() - 50) / 4;
  int btnH = (gridH - (3 * C_GAP)) / 4;

  int col = (x - 10) / (btnW + 10);
  int row = (y - gridY) / (btnH + C_GAP);

  if (col < 0 || col > 3 || row < 0 || row > 3)
    return;

  const char *btns[] = {"7", "8", "9", "/", "4", "5", "6", "*",
                        "1", "2", "3", "-", "C", "0", "=", "+"};
  int idx = row * 4 + col;
  String val = btns[idx];

  auto formatNum = [](float n) {
    String s = String(n, 2);
    while (s.length() > 0 && s.endsWith("0")) {
      s = s.substring(0, s.length() - 1);
    }
    if (s.endsWith(".")) {
      s = s.substring(0, s.length() - 1);
    }
    return s;
  };

  if (val >= "0" && val <= "9") {
    if (calcClearOnNext) {
      calcInputStr = val;
      calcExpr = "";
      calcClearOnNext = false;
    } else if (calcInputStr == "0") {
      calcInputStr = val;
    } else {
      calcInputStr += val;
    }
  } else if (val == "C") {
    calcInputStr = "0";
    calcExpr = "";
    calcNum1 = 0;
    calcOp = ' ';
    calcClearOnNext = false;
  } else if (val == "=") {
    if (calcOp != ' ') {
      float num2 = calcInputStr.toFloat();
      float res = 0;
      if (calcOp == '+')
        res = calcNum1 + num2;
      else if (calcOp == '-')
        res = calcNum1 - num2;
      else if (calcOp == '*')
        res = calcNum1 * num2;
      else if (calcOp == '/')
        res = (num2 != 0) ? calcNum1 / num2 : 0;

      calcExpr = formatNum(calcNum1) + " " + String(calcOp) + " " +
                 formatNum(num2) + " = ";
      calcInputStr = formatNum(res);
      calcOp = ' ';
      calcClearOnNext = true;
    }
  } else {
    // +, -, *, /
    if (calcClearOnNext) {
      calcNum1 = calcInputStr.toFloat();
      calcOp = val[0];
      calcExpr = formatNum(calcNum1) + " " + String(calcOp) + " ";
      calcInputStr = "";
      calcClearOnNext = false;
    } else if (calcOp != ' ' && calcInputStr != "") {
      float num2 = calcInputStr.toFloat();
      float res = 0;
      if (calcOp == '+')
        res = calcNum1 + num2;
      else if (calcOp == '-')
        res = calcNum1 - num2;
      else if (calcOp == '*')
        res = calcNum1 * num2;
      else if (calcOp == '/')
        res = (num2 != 0) ? calcNum1 / num2 : 0;

      calcNum1 = res;
      calcOp = val[0];
      calcExpr = formatNum(calcNum1) + " " + String(calcOp) + " ";
      calcInputStr = "";
    } else {
      calcNum1 = calcInputStr.toFloat();
      calcOp = val[0];
      calcExpr = formatNum(calcNum1) + " " + String(calcOp) + " ";
      calcInputStr = "";
    }
  }

  calcDisplay = calcExpr + calcInputStr;
  drawCalculator(false);
}

const char *settingsItems[] = {"Sleep Mode", "Time Format", "Colors",
                               "Timezone",   "Debug",       "Reboot"};
void drawSettingsPage(bool forceFullRedraw) {
  drawListMenu("Settings", settingsItems, 6, forceFullRedraw);
}

const char *sleepModeItems[2];
char timeoutItemStr[30];
char wakeModeItemStr[30];

void drawSleepSettingsPage(bool forceFullRedraw) {
  if (screenTimeoutMs == 0)
    sprintf(timeoutItemStr, "Timeout: Always On");
  else if (screenTimeoutMs < 60000)
    sprintf(timeoutItemStr, "Timeout: %d Sec", screenTimeoutMs / 1000);
  else
    sprintf(timeoutItemStr, "Timeout: %d Min", screenTimeoutMs / 60000);

  if (wakeMode == WAKE_BUTTON_ONLY)
    sprintf(wakeModeItemStr, "Wake: Solo Pulsante");
  else if (wakeMode == WAKE_TOUCH_ONLY)
    sprintf(wakeModeItemStr, "Wake: Solo Touch");
  else
    sprintf(wakeModeItemStr, "Wake: Entrambi");

  sleepModeItems[0] = timeoutItemStr;
  sleepModeItems[1] = wakeModeItemStr;
  drawListMenu("Sleep Mode", sleepModeItems, 2, forceFullRedraw);
}

const char *timeoutItems[] = {"15 Seconds", "30 Seconds", "1 Minute",
                              "Always On"};
void drawTimeoutSelectionPage(bool forceFullRedraw) {
  int activeIndex = 0;
  if (screenTimeoutMs == 15000)
    activeIndex = 0;
  else if (screenTimeoutMs == 25000)
    activeIndex = 1;
  else if (screenTimeoutMs == 60000)
    activeIndex = 2;
  else if (screenTimeoutMs == 0)
    activeIndex = 3;
  drawListMenu("Select Timeout", timeoutItems, 4, forceFullRedraw, activeIndex);
}

void handleTimeoutSelectionClick(int x, int y) {
  if (y < HEADER_HEIGHT) {
    if (x < 50) {
      currentPage = PAGE_SLEEP_SETTINGS;
      drawSleepSettingsPage(true);
    }
    return;
  }
  int index = getClickedItemIndex(y);
  if (index >= 0) {
    if (index == 0)
      screenTimeoutMs = 15000;
    else if (index == 1)
      screenTimeoutMs = 25000;
    else if (index == 2)
      screenTimeoutMs = 60000;
    else if (index == 3)
      screenTimeoutMs = 0;
    preferences.putUInt("timeout", screenTimeoutMs);
    currentPage = PAGE_SLEEP_SETTINGS;
    drawSleepSettingsPage(true);
  }
}

void handleSleepSettingsClick(int x, int y) {
  if (y < HEADER_HEIGHT) {
    if (x < 50) {
      currentPage = PAGE_SETTINGS;
      drawSettingsPage(true);
    }
    return;
  }
  int index = getClickedItemIndex(y);
  if (index == 0) {
    currentPage = PAGE_TIMEOUT_SELECTION;
    drawTimeoutSelectionPage(true);
  } else if (index == 1) {
    wakeMode = (wakeMode + 1) % 3;
    preferences.putUChar("wake_mode", wakeMode);
    drawSleepSettingsPage(true);
  }
}

const char *timeFormatItems[2];
char langItemStr[30];
char formatItemStr[30];

void drawTimeFormatPage(bool forceFullRedraw) {
  sprintf(langItemStr, "Language: %s",
          (languageIndex == 1) ? "Italiano" : "English");
  sprintf(formatItemStr, "Format: %s",
          is24HourFormat ? "24 Hours" : "12 Hours");
  timeFormatItems[0] = langItemStr;
  timeFormatItems[1] = formatItemStr;
  drawListMenu("Time Format", timeFormatItems, 2, forceFullRedraw);
}

void handleTimeFormatClick(int x, int y) {
  if (y < HEADER_HEIGHT) {
    if (x < 50) {
      currentPage = PAGE_SETTINGS;
      drawSettingsPage(true);
    }
    return;
  }
  int index = getClickedItemIndex(y);
  if (index == 0) {
    languageIndex = (languageIndex == 0) ? 1 : 0;
    preferences.putInt("lang", languageIndex);
    drawTimeFormatPage(true);
  } else if (index == 1) {
    is24HourFormat = !is24HourFormat;
    preferences.putBool("is24h", is24HourFormat);
    drawTimeFormatPage(true);
  }
}

const char *debugItems[] = {"RTC Info"};
void drawDebugPage(bool forceFullRedraw) {
  drawListMenu("Debug Menu", debugItems, 1, forceFullRedraw);
}

int getClickedItemIndex(int y) {
  if (y < HEADER_HEIGHT)
    return -1;
  int adjustedY = y - HEADER_HEIGHT + scrollY;
  int index = adjustedY / (ITEM_HEIGHT + ITEM_MARGIN);
  int offsetInItem = adjustedY % (ITEM_HEIGHT + ITEM_MARGIN);
  if (offsetInItem > ITEM_HEIGHT)
    return -1;
  return index;
}

void handleAppGridClick(int x, int y) {
  if (y < HEADER_HEIGHT) {
    if (x < 50) {
      currentPage = PAGE_WATCHFACE;
      drawBlockGrid(currentGridPage, true);
      lastSecond = -1;
      lastMinute = -1;
    }
    return;
  }
  int index = getClickedItemIndex(y);
  if (index == 0) {
    currentPage = PAGE_STATS;
    drawStatsPage(true);
  } else if (index == 1) {
    currentPage = PAGE_CALCULATOR;
    drawCalculator(true);
  } else if (index == 2) { // Settings
    currentPage = PAGE_SETTINGS;
    drawSettingsPage(true);
  }
}

void handleSettingsClick(int x, int y) {
  if (y < HEADER_HEIGHT) {
    if (x < 50) {
      currentPage = PAGE_APP_GRID;
      drawAppGrid(true);
    }
    return;
  }
  int index = getClickedItemIndex(y);
  if (index == 0) {
    currentPage = PAGE_SLEEP_SETTINGS;
    drawSleepSettingsPage(true);
  } else if (index == 1) {
    currentPage = PAGE_TIME_FORMAT;
    drawTimeFormatPage(true);
  } else if (index == 2) {
    currentPage = PAGE_COLORS_MENU;
    drawColorsMenu(true);
  } else if (index == 3) {
    currentPage = PAGE_TIMEZONE;
    drawTimezonePage(true);
  } else if (index == 4) {
    currentPage = PAGE_DEBUG;
    drawDebugPage(true);
  } else if (index == 5) {
    preferences.putString("diag_p_st", "USER_REBOOT");
    ESP.restart();
  }
}

const char *colorsMenuItems[] = {"Line Color", "Background Color",
                                 "Text Color"};
void drawColorsMenu(bool forceFullRedraw) {
  drawListMenu("Colors", colorsMenuItems, 3, forceFullRedraw);
}

void handleColorsMenuClick(int x, int y) {
  if (y < HEADER_HEIGHT) {
    if (x < 50) {
      currentPage = PAGE_SETTINGS;
      drawSettingsPage(true);
    }
    return;
  }
  int index = getClickedItemIndex(y);
  // 0: Line Color, 1: Background Color, 2: Text Color
  if (index >= 0 && index <= 2) {
    colorTarget = index;
    currentPage = PAGE_COLOR_PICKER;
    drawColorPicker(true);
  }
}

void drawColorPicker(bool forceFullRedraw) {
  const char *title = "Select Color";
  uint16_t targetColor = 0;

  if (colorTarget == 0) {
    title = "Line Color";
    targetColor = theme_line;
  } else if (colorTarget == 1) {
    title = "Background Color";
    targetColor = theme_bg;
  } else if (colorTarget == 2) {
    title = "Text Color";
    targetColor = theme_text;
  }

  int maxColors = customColors.size();
  const char **cNames = (const char **)malloc(maxColors * sizeof(const char *));
  int activeIndex = -1;

  for (int i = 0; i < maxColors; i++) {
    cNames[i] = customColors[i].name.c_str();
    if (customColors[i].value == targetColor) {
      activeIndex = i;
    }
  }

  drawListMenu(title, cNames, maxColors, forceFullRedraw, activeIndex);
  free(cNames);
}

void sendActiveColorsBle();

void handleColorPickerClick(int x, int y) {
  if (y < HEADER_HEIGHT) {
    if (x < 50) {
      currentPage = PAGE_COLORS_MENU;
      drawColorsMenu(true);
    }
    return;
  }
  int index = getClickedItemIndex(y);
  if (index >= 0 && index < customColors.size()) {
    uint16_t chosenColor = customColors[index].value;

    if (colorTarget == 0) {
      theme_line = chosenColor;
      preferences.putUInt("c_line_v2", theme_line);
      preferences.putUInt("u_line_v2", theme_line);
    } else if (colorTarget == 1) {
      theme_bg = chosenColor;
      preferences.putUInt("c_bg_v2", theme_bg);
      preferences.putUInt("u_bg_v2", theme_bg);
    } else if (colorTarget == 2) {
      theme_text = chosenColor;
      preferences.putUInt("c_text_v2", theme_text);
      preferences.putUInt("u_text_v2", theme_text);
    }
    sendActiveColorsBle();
    currentPage = PAGE_COLORS_MENU;
    drawColorsMenu(true);
  }
}

const char *timezoneNames[NUM_TIMEZONES];
void drawTimezonePage(bool forceFullRedraw) {
  for (int i = 0; i < NUM_TIMEZONES; i++)
    timezoneNames[i] = availableTimezones[i].name;
  drawListMenu("Select Timezone", timezoneNames, NUM_TIMEZONES, forceFullRedraw,
               timezoneIndex);
}

void handleTimezoneClick(int x, int y) {
  if (y < HEADER_HEIGHT) {
    if (x < 50) {
      currentPage = PAGE_SETTINGS;
      drawSettingsPage(true);
    }
    return;
  }
  int index = getClickedItemIndex(y);
  if (index >= 0 && index < NUM_TIMEZONES && index != timezoneIndex) {
    timezoneIndex = index;
    preferences.putInt("tz_idx", timezoneIndex);
    setenv("TZ", availableTimezones[timezoneIndex].tz, 1);
    tzset();
    drawTimezonePage(true);
  }
}

void handleDebugClick(int x, int y) {
  if (y < HEADER_HEIGHT) {
    if (x < 50) {
      currentPage = PAGE_SETTINGS;
      drawSettingsPage(true);
    }
    return;
  }
  int index = getClickedItemIndex(y);
  if (index == 0) {
    currentPage = PAGE_RTC_INFO;
    drawRTCInfoPage(true);
  }
}

void drawRTCInfoPage(bool forceFullRedraw) {
  if (forceFullRedraw) {
    tft.fillScreen(theme_bg);
    tft.fillRect(0, 0, tft.width(), HEADER_HEIGHT, theme_line);
    tft.setTextColor(theme_text, theme_line);
    tft.setTextDatum(ML_DATUM);
    tft.setTextFont(4);
    tft.drawString(" < RTC Info", 10, HEADER_HEIGHT / 2);
  }

  tft.setTextColor(theme_text, theme_bg);
  tft.setTextFont(2);
  tft.setTextDatum(TL_DATUM);

  // System local time
  time_t nowEpoch = time(nullptr);
  struct tm timeinfo;
  localtime_r(&nowEpoch, &timeinfo);
  char sysLocal[30];
  sprintf(sysLocal, "Sys locale: %02d:%02d:%02d", timeinfo.tm_hour,
          timeinfo.tm_min, timeinfo.tm_sec);
  tft.fillRect(10, 45, 300, 16, theme_bg);
  tft.drawString(sysLocal, 10, 45);

  // System UTC
  struct tm utcinfo;
  gmtime_r(&nowEpoch, &utcinfo);
  char sysUTC[30];
  sprintf(sysUTC, "Sys UTC:    %02d:%02d:%02d", utcinfo.tm_hour, utcinfo.tm_min,
          utcinfo.tm_sec);
  tft.fillRect(10, 62, 300, 16, theme_bg);
  tft.drawString(sysUTC, 10, 62);

  if (rtcFound) {
    DateTime rtcNow = safeRTCNow();
    char rtcUTC[30];
    sprintf(rtcUTC, "RTC UTC:    %02d:%02d:%02d", rtcNow.hour(),
            rtcNow.minute(), rtcNow.second());
    tft.fillRect(10, 79, 300, 16, theme_bg);
    tft.drawString(rtcUTC, 10, 79);

    // Delta
    long rtcEpoch = (long)rtcNow.unixtime();
    long delta = rtcEpoch - (long)nowEpoch;
    char deltaStr[30];
    sprintf(deltaStr, "Delta: %+lds", delta);
    tft.fillRect(10, 96, 300, 16,
                 delta == 0 ? TFT_GREEN
                            : (abs(delta) < 5 ? TFT_YELLOW : TFT_RED));
    tft.setTextColor(TFT_WHITE);
    tft.drawString(deltaStr, 10, 96);
    tft.setTextColor(theme_text, theme_bg);

    char tempStr[20];
    sprintf(tempStr, "Temp: %.1f C", safeRTCGetTemp());
    tft.fillRect(10, 113, 200, 16, theme_bg);
    tft.drawString(tempStr, 10, 113);
  } else {
    tft.fillRect(10, 79, 200, 16, theme_bg);
    tft.drawString("RTC: non trovato!", 10, 79);
  }

  // Button 1: sync system from RTC
  tft.setTextDatum(MC_DATUM);
  tft.fillRoundRect(5, 132, 148, 26, 4, TFT_BLUE);
  tft.setTextColor(TFT_WHITE);
  tft.drawString("Sys <- RTC", 79, 145);

  // Button 2: overwrite RTC from system (fix wrong RTC)
  tft.fillRoundRect(160, 132, 150, 26, 4, TFT_DARKGREY);
  tft.setTextColor(TFT_WHITE);
  tft.drawString("RTC <- Sys", 235, 145);
}

void handleRTCInfoClick(int x, int y) {
  if (y < HEADER_HEIGHT) {
    if (x < 50) {
      currentPage = PAGE_DEBUG;
      drawDebugPage(true);
    }
    return;
  }

  if (y > 115) {
    if (x >= 5 && x < 153) {
      // Button 1: sync system time FROM RTC
      syncTimeFromRTC(true);
      tft.fillRoundRect(5, 132, 148, 26, 4, TFT_GREEN);
      tft.setTextDatum(MC_DATUM);
      tft.setTextColor(TFT_WHITE);
      tft.drawString("FATTO!", 79, 145);
      delay(800);
      drawRTCInfoPage(true);
    } else if (x >= 160 && x < 310) {
      // Button 2: overwrite RTC WITH current system UTC (fixes wrong RTC)
      time_t nowEpoch = time(nullptr);
      struct tm *utc = gmtime(&nowEpoch);
      safeRTCAdjust(DateTime(utc->tm_year + 1900, utc->tm_mon + 1, utc->tm_mday,
                             utc->tm_hour, utc->tm_min, utc->tm_sec));
      tft.fillRoundRect(160, 132, 150, 26, 4, TFT_GREEN);
      tft.setTextDatum(MC_DATUM);
      tft.setTextColor(TFT_WHITE);
      tft.drawString("FATTO!", 235, 145);
      delay(800);
      drawRTCInfoPage(true);
    }
  }
}

// =============================================================
// BLE GATT SERVER
// =============================================================

void applyPowerModeBleParams(uint8_t mode) {
  if (!bleEnabled || !pServer)
    return;
  bool screenActive = (isScreenOn && !screenSleeping);
  if (!bleDeviceConnected || !hasConnectedBda) {
    BLEAdvertising *pAdv = BLEDevice::getAdvertising();
    if (pAdv) {
      pAdv->stop();
      if (!screenActive && mode != PWR_PERFORMANCE_AON) {
        // Advertising rilassato in standby ECO/SLEEP (500-800ms) per ridurre
        // consumo radio
        pAdv->setMinInterval(0x0320); // 800 * 0.625ms = 500ms
        pAdv->setMaxInterval(0x0500); // 1280 * 0.625ms = 800ms
        if (s_btModemSleepConfigured) {
          esp_bt_sleep_enable();
        }
      } else {
        // Advertising rapido a schermo acceso o in MAX (160-250ms)
        pAdv->setMinInterval(0x0100);
        pAdv->setMaxInterval(0x0190);
        esp_bt_sleep_disable();
      }
      pAdv->start();
    } else {
      BLEDevice::startAdvertising();
    }
    return;
  }
  if (mode == PWR_PERFORMANCE_AON) {
    // Profilo 2: Prestazioni / Always-On (MAX)
    // Intervalli rapidi 15-30ms (12-24 * 1.25ms), slave latency 0, supervision
    // timeout 10000ms
    pServer->updateConnParams(lastConnectedBda, 12, 24, 0, 1000);
    esp_bt_sleep_disable();
    Serial.println(
        "BLE: Profilo 2 (MAX) applicato (15-30ms, latency=0, timeout=10s)");
  } else if (mode == PWR_BALANCED_ECO) {
    // Profilo 1: Bilanciato / Eco (stabilità link Android + risparmio radio
    // reale)
    if (screenActive) {
      // A schermo acceso: reattività immediata (30-50ms, latency=0, timeout
      // 10000ms)
      pServer->updateConnParams(lastConnectedBda, 24, 40, 0, 1000);
      esp_bt_sleep_disable();
      Serial.println("BLE: Profilo 1 (ECO - Schermo ON) applicato (30-50ms, "
                     "latency=0, timeout=10s)");
    } else {
      // A schermo spento: 100-200ms (80-160 * 1.25ms), latency=2 (effettivo
      // 300-600ms), timeout=10s Con supervision timeout 10s >> 600ms il link
      // Android resta stabile senza Reason[8]
      pServer->updateConnParams(lastConnectedBda, 80, 160, 2, 1000);
      if (s_btModemSleepConfigured) {
        esp_err_t sr = esp_bt_sleep_enable();
        Serial.printf("BLE: Profilo 1 (ECO - Standby) applicato (100-200ms, "
                      "lat=2, modem_sleep=%s)\n",
                      sr == ESP_OK ? "ON" : "ERR");
      } else {
        Serial.println("BLE: Profilo 1 (ECO - Standby) applicato (100-200ms, "
                       "lat=2, timeout=10s)");
      }
    }
  } else {
    // Profilo 0: Standby / Sleep (a batteria spegne BLE in Light Sleep; su USB
    // resta connesso a basso consumo)
    if (screenActive) {
      pServer->updateConnParams(lastConnectedBda, 24, 40, 0, 1000);
      esp_bt_sleep_disable();
      Serial.println("BLE: Profilo 0 (SLEEP - Schermo ON) applicato (30-50ms, "
                     "latency=0, timeout=10s)");
    } else {
      pServer->updateConnParams(lastConnectedBda, 80, 160, 2, 1000);
      if (s_btModemSleepConfigured) {
        esp_bt_sleep_enable();
      }
      Serial.println("BLE: Profilo 0 (SLEEP - Standby USB) applicato "
                     "(100-200ms, lat=2, timeout=10s)");
    }
  }
  bleConnParamsApplied = true;
}

class MyServerCallbacks : public BLEServerCallbacks {
  void onConnect(BLEServer *server) {
    bleDeviceConnected = true;
    bleConnectTimestamp = millis();
    bleConnParamsApplied = false;
    lastBleDisconnectTime = 0;
    lastBleRadioActivityMs = millis();
    Serial.println("BLE Client Connected");
    if (g_smartWatchLoopTask) {
      xTaskNotifyGive(g_smartWatchLoopTask);
    }
  }

  void onConnect(BLEServer *server, esp_ble_gatts_cb_param_t *param) {
    bleDeviceConnected = true;
    bleConnectTimestamp = millis();
    bleConnParamsApplied = false;
    lastBleDisconnectTime = 0;
    lastBleRadioActivityMs = millis();
    Serial.println(
        "BLE Client Connected (gatts cb - fast handshake window 4s)");
    if (server && param) {
      memcpy(lastConnectedBda, param->connect.remote_bda,
             sizeof(esp_bd_addr_t));
      hasConnectedBda = true;
      // FASE 49.4: NON rallentare il link al millisecondo 0!
      // Mantiene la connessione veloce per i primi 4 secondi per completare
      // requestMtu(512), discoverServices() e la sincronizzazione iniziale
      // senza timeout.
    }
    if (g_smartWatchLoopTask) {
      xTaskNotifyGive(g_smartWatchLoopTask);
    }
  }

  void onDisconnect(BLEServer *server) {
    if (bgUploadFile) {
      bgUploadFile.close();
    }
    bleDeviceConnected = false;
    hasConnectedBda = false;
    bleConnParamsApplied = false;
    lastBleDisconnectTime = millis();
    lastBleRadioActivityMs = millis();
    Serial.println("BLE Client Disconnected");
    if (bleEnabled && server) {
      BLEDevice::startAdvertising();
      Serial.println(
          "BLE: Immediata riattivazione advertising dopo disconnessione");
    }
  }
};

class MyCharCallbacks : public BLECharacteristicCallbacks {
  void onWrite(BLECharacteristic *pCharacteristic) {
    lastBleRadioActivityMs = millis();
    // Thread-safe: inserimento in coda FreeRTOS eseguito dal task Bluetooth su
    // Core 0 (FASE 17.1)
    std::string rxValue = pCharacteristic->getValue();
    if (rxValue.length() > 0 && bleQueue != nullptr) {
      BleCommandPacket pkt;
      size_t len = rxValue.length();
      if (len >= sizeof(pkt.data))
        len = sizeof(pkt.data) - 1;
      memcpy(pkt.data, rxValue.c_str(), len);
      pkt.data[len] = '\0';

      while (len > 0 &&
             (pkt.data[len - 1] == '\r' || pkt.data[len - 1] == '\n' ||
              pkt.data[len - 1] == ' ')) {
        pkt.data[--len] = '\0';
      }

      if (len > 0) {
        if (xQueueSend(bleQueue, &pkt, 0) != pdPASS) {
          Serial.println("BLE RX: bleQueue piena, pacchetto perso!");
        } else {
          Serial.printf("BLE RX queued (Core %d): [%s] len=%d\n",
                        xPortGetCoreID(), pkt.data, len);
          // FASE 49.4: Risveglia a 0 ms il task principale da ulTaskNotifyTake
          // per elaborare istantaneamente notifiche (NOTIF:) e comandi anche in
          // Standby!
          if (g_smartWatchLoopTask) {
            xTaskNotifyGive(g_smartWatchLoopTask);
          }
        }
      }
    }
  }
};

uint16_t parseHexToRGB565(String hex) {
  if (hex.startsWith("#"))
    hex.remove(0, 1);
  long rgb = strtol(hex.c_str(), NULL, 16);
  uint8_t r = (rgb >> 16) & 0xFF;
  uint8_t g = (rgb >> 8) & 0xFF;
  uint8_t b = rgb & 0xFF;
  return ((r & 0xF8) << 8) | ((g & 0xFC) << 3) | (b >> 3);
}

String rgb565ToHex(uint16_t c) {
  char h[8];
  sprintf(h, "#%02X%02X%02X", (c >> 11) * 8, ((c >> 5) & 0x3F) * 4,
          (c & 0x1F) * 8);
  return String(h);
}

void bleSendResponse(String msg) {
  if (pRxCharacteristic && bleDeviceConnected) {
    lastBleRadioActivityMs = millis();
    // Split into chunks of 500 bytes if needed (BLE MTU safety)
    int len = msg.length();
    int offset = 0;
    while (offset < len) {
      int chunkSize = min(500, len - offset);
      String chunk = msg.substring(offset, offset + chunkSize);
      pRxCharacteristic->setValue(chunk.c_str());
      pRxCharacteristic->notify();
      lastBleRadioActivityMs = millis();
      offset += chunkSize;
      if (offset < len)
        delay(20); // small delay between chunks
    }
  }
}

void forceRedrawCurrentPage() {
  if (isScreenOn && !screenSleeping) {
    redrawCurrentPage(true);
  }
}
bool pendingBleRedraw = false;
inline void requestBleRedraw() { pendingBleRedraw = true; }

// FASE 42.1: Invio compatto e atomico dei 4 colori ruolo attivi (< 90 byte,
// mai soggetto a frammentazione BLE MTU)
void sendActiveColorsBle() {
  String act = "ACTIVE_COLORS:";
  act += "t_line_v2:" + rgb565ToHex(theme_line);
  act += ",t_bg_v2:" + rgb565ToHex(theme_bg);
  act += ",t_sbg_v2:" + rgb565ToHex(theme_screen_bg);
  act += ",t_text_v2:" + rgb565ToHex(theme_text);
  bleSendResponse(act);
}

// =============================================================
// GESTIONE SFONDI SMARTWATCH (MODALITÀ BLUETOOTH OTTIMIZZATA)
// =============================================================
String buildBgListResponse() {
  String resp = "BGLIST:";
  String activeBg = preferences.getString("bg_file", "");
  if (activeBg.startsWith("/"))
    activeBg = activeBg.substring(1);
  File root = LittleFS.open("/");
  if (root) {
    File file = root.openNextFile();
    bool first = true;
    while (file) {
      String name = String(file.name());
      if (name.startsWith("/"))
        name = name.substring(1);
      if (!file.isDirectory() && name.endsWith(".bin")) {
        if (!first)
          resp += ",";
        bool isActive = (activeBg == name || activeBg.endsWith(name));
        resp += name + ":" + (isActive ? "1" : "0");
        first = false;
      }
      file.close();
      file = root.openNextFile();
    }
    root.close();
    if (first)
      resp += "EMPTY";
  } else {
    resp += "EMPTY";
  }
  return resp;
}

// --- FEEDBACK VISIVO ASINCRONO HA_ACK (FASE 17.5) ---
struct HaAckFeedback {
  int slot = -1;
  int gridPage = -1;
  int blockIdx = -1;
  uint32_t expireTime = 0;
  uint16_t color = 0;
};
HaAckFeedback activeHaAck;

void handleHaAck(int slot, bool isOk) {
  uint16_t color = isOk ? TFT_GREEN : TFT_RED;

  // Mostra feedback visivo solo se lo slot appartiene alla pagina correntemente
  // visualizzata
  if (isScreenOn && !screenSleeping && currentPage == PAGE_WATCHFACE) {
    int foundIdx = -1;
    for (int i = 0; i < 9; i++) {
      int packed = pages[currentGridPage].blocks[i];
      if (getBlockType(packed) == (W_HA_BASE + slot)) {
        foundIdx = i;
        break;
      }
    }

    if (foundIdx != -1) {
      int row = foundIdx / 3;
      int col = foundIdx % 3;
      int gap = blockGap;
      int totalGapX = gap * 4;
      int totalGapY = gap * 4;
      int blockW = (tft.width() - totalGapX) / 3;
      int blockH = (tft.height() - totalGapY) / 3;
      int bx = gap + col * (blockW + gap);
      int by = gap + row * (blockH + gap);

      // Calcola dimensioni per widget HA multi-blocco (FASE 36.4)
      int sC = (haSlots[slot].spanCols >= 1 && haSlots[slot].spanCols <= 3)
                   ? haSlots[slot].spanCols
                   : 1;
      int sR = (haSlots[slot].spanRows >= 1 && haSlots[slot].spanRows <= 3)
                   ? haSlots[slot].spanRows
                   : 1;
      int ackW = blockW * sC + gap * (sC - 1);
      int ackH = blockH * sR + gap * (sR - 1);

      // Disegna il contorno evidenziato temporaneo per l'intero widget composto
      if (blockRad > 0) {
        tft.drawRoundRect(bx, by, ackW, ackH, blockRad, color);
      } else {
        tft.drawRect(bx, by, ackW, ackH, color);
      }

      activeHaAck.slot = slot;
      activeHaAck.gridPage = currentGridPage;
      activeHaAck.blockIdx = foundIdx;
      activeHaAck.expireTime =
          millis() + 3500; // Timer a scomparsa di 3.5 secondi
      activeHaAck.color = color;
      return;
    }
  }

  activeHaAck.expireTime = 0;
  activeHaAck.slot = -1;
}

void processBleCommand(String cmd) {
  cmd.trim();
  // Remove any null bytes or control chars
  while (cmd.length() > 0 && (cmd.charAt(cmd.length() - 1) < 32)) {
    cmd.remove(cmd.length() - 1);
  }
  Serial.println("BLE CMD: [" + cmd + "] len=" + String(cmd.length()));

  // I pacchetti di telemetria/sincronizzazione in background o sola lettura
  // NON devono resettare il timeout di spegnimento automatico dello schermo.
  const bool isBackgroundTelemetryCmd =
      cmd.startsWith("PRINT_DATA:") || cmd.startsWith("PRINT_NAME:") ||
      cmd.startsWith("PRINT_MODEL:") || cmd.startsWith("PRINT_THUMB_START:") ||
      cmd.startsWith("PRINT_THUMB_DATA:") || cmd == "PRINT_THUMB_END" ||
      cmd.startsWith("WEATHER_DATA:") || cmd.startsWith("SYNC_TIME:") ||
      cmd.startsWith("HA_ACK:") || cmd == "GET_SETTINGS" ||
      cmd == "GET_COLORS" || cmd == "GET_BG_LIST" || cmd == "GET_LAYOUT" ||
      cmd == "GET_QS_CONFIG" || cmd.startsWith("GET_THUMB:") ||
      cmd.startsWith("GET_BG_CHUNK:") || cmd.startsWith("DOWNLOAD_BG:");

  if (!isBackgroundTelemetryCmd && isScreenOn && !screenSleeping) {
    lastActivityTime = millis();
  }

  if (cmd.startsWith("SYNC_TIME:")) {
    // Format: SYNC_TIME:YYYY:MM:DD:HH:MM:SS
    int parts[6];
    int idx = 0;
    String rest = cmd.substring(10);
    for (int i = 0; i < 6 && rest.length() > 0; i++) {
      int sep = rest.indexOf(':');
      if (sep == -1) {
        parts[i] = rest.toInt();
        rest = "";
      } else {
        parts[i] = rest.substring(0, sep).toInt();
        rest = rest.substring(sep + 1);
      }
      idx++;
    }
    if (idx >= 6) {
      DateTime syncDt(parts[0], parts[1], parts[2], parts[3], parts[4],
                      parts[5]);
      if (isValidRtcDateTime(syncDt)) {
        // 1. Imposta IMMEDIATAMENTE l'orario di sistema ESP32 dal timestamp BLE
        // validato
        //    (indipendentemente da eventuali glitch I2C dell'RTC esterno)
        time_t utcEpoch = (time_t)syncDt.unixtime();
        struct timeval tv = {utcEpoch, 0};
        settimeofday(&tv, NULL);
        tzset();
        lastRtcSyncMs = millis();
        saveValidEpochToNvs(utcEpoch, true);

        // 2. Aggiorna e verifica l'RTC DS3231 esterno su Wire1
        safeRTCAdjust(syncDt);

        lastSecond = -1;
        lastMinute = -1;
        requestBleRedraw();
        bleSendResponse("OK:TIME_SYNCED");
        Serial.println(
            "BLE: Time synced (App UTC -> Sys + NVS + RTC verified)");
      } else {
        bleSendResponse("ERR:INVALID_TIME");
        Serial.println("BLE: SYNC_TIME rejected (invalid date fields)");
      }
    }
  } else if (cmd.startsWith("SET:")) {
    // Format: SET:key:value
    String rest = cmd.substring(4);
    int sep = rest.indexOf(':');
    if (sep > 0) {
      String key = rest.substring(0, sep);
      String val = rest.substring(sep + 1);

      if (key == "timeout") {
        screenTimeoutMs = val.toInt();
        preferences.putUInt("timeout", screenTimeoutMs);
      } else if (key == "is24h") {
        is24HourFormat = (val.toInt() == 1);
        preferences.putBool("is24h", is24HourFormat);
      } else if (key == "lang") {
        if (val == "it" || val == "1") {
          languageIndex = 1;
        } else {
          languageIndex = 0;
        }
        preferences.putInt("lang", languageIndex);
        bleSendResponse("OK:LANG_SET");
        forceRedrawCurrentPage();
      } else if (key == "tz_idx") {
        int idx = val.toInt();
        if (idx >= 0 && idx < NUM_TIMEZONES) {
          timezoneIndex = idx;
          preferences.putInt("tz_idx", timezoneIndex);
          setenv("TZ", availableTimezones[timezoneIndex].tz, 1);
          tzset();
        }
      } else if (key == "l2w" || key == "auto_flash") {
        // Gyro/accelerometer removed - ignore
      } else if (key == "screen_dx") {
        isScreenDX = (val.toInt() == 1);
        preferences.putBool("screen_dx", isScreenDX);
        tft.setRotation(isScreenDX ? 3 : 1);
        forceRedrawCurrentPage();
      } else if (key == "block_rad") {
        blockRad = val.toInt();
        preferences.putInt("block_rad", blockRad);
      } else if (key == "block_gap") {
        blockGap = val.toInt();
        preferences.putInt("block_gap", blockGap);
      } else if (key == "block_alpha") {
        blockAlpha = val.toInt();
        preferences.putInt("block_alpha", blockAlpha);
      } else if (key == "sys_font") {
        sysFont = val.toInt();
        preferences.putInt("sys_font", sysFont);
      } else if (key == "t_line_v2" || key == "c_line_v2" ||
                 key == "u_line_v2") {
        theme_line = parseHexToRGB565(val);
        preferences.putUInt("c_line_v2", theme_line);
        preferences.putUInt("t_line_v2", theme_line);
        preferences.putUInt("u_line_v2", theme_line);
        sendActiveColorsBle();
        forceRedrawCurrentPage();
      } else if (key == "t_bg_v2" || key == "c_bg_v2" || key == "u_bg_v2") {
        theme_bg = parseHexToRGB565(val);
        preferences.putUInt("c_bg_v2", theme_bg);
        preferences.putUInt("t_bg_v2", theme_bg);
        preferences.putUInt("u_bg_v2", theme_bg);
        sendActiveColorsBle();
        forceRedrawCurrentPage();
      } else if (key == "t_sbg_v2" || key == "c_sbg_v2" || key == "u_sbg_v2") {
        theme_screen_bg = parseHexToRGB565(val);
        preferences.putUInt("c_sbg_v2", theme_screen_bg);
        preferences.putUInt("t_sbg_v2", theme_screen_bg);
        sendActiveColorsBle();
        forceRedrawCurrentPage();
      } else if (key == "t_text_v2" || key == "c_text_v2" ||
                 key == "u_text_v2") {
        theme_text = parseHexToRGB565(val);
        preferences.putUInt("c_text_v2", theme_text);
        preferences.putUInt("t_text_v2", theme_text);
        preferences.putUInt("u_text_v2", theme_text);
        sendActiveColorsBle();
        forceRedrawCurrentPage();
      } else if (key == "pwr_mode") {
        int mode = val.toInt();
        if (mode >= 0 && mode <= 2) {
          powerMode = (uint8_t)mode;
          bleAlwaysOn = (powerMode != PWR_STANDBY_SLEEP);
          preferences.putUChar("pwr_mode", powerMode);
          preferences.putBool("ble_aon", bleAlwaysOn);
          applyPowerModeBleParams(powerMode);
        }
      } else if (key == "ble_aon") {
        bleAlwaysOn = (val.toInt() == 1);
        if (!bleAlwaysOn)
          powerMode = PWR_STANDBY_SLEEP;
        else if (powerMode == PWR_STANDBY_SLEEP)
          powerMode = PWR_BALANCED_ECO;
        preferences.putUChar("pwr_mode", powerMode);
        preferences.putBool("ble_aon", bleAlwaysOn);
        applyPowerModeBleParams(powerMode);
      } else if (key == "wake_mode") {
        wakeMode = (uint8_t)val.toInt();
        if (wakeMode > 2)
          wakeMode = WAKE_BOTH;
        preferences.putUChar("wake_mode", wakeMode);
      }

      bleSendResponse("OK:" + key);
      Serial.println("BLE SET: " + key + " = " + val);
      requestBleRedraw();
    }
  } else if (cmd.startsWith("SET_PWR_MODE:")) {
    // Format: SET_PWR_MODE:<0|1|2> (FASE 38: Gestione a 3 Modalità Energetiche)
    int mode = cmd.substring(13).toInt();
    if (mode >= 0 && mode <= 2) {
      powerMode = (uint8_t)mode;
      bleAlwaysOn = (powerMode != PWR_STANDBY_SLEEP);
      preferences.putUChar("pwr_mode", powerMode);
      preferences.putBool("ble_aon", bleAlwaysOn);
      applyPowerModeBleParams(powerMode);
      bleSendResponse("OK:PWR_MODE:" + String(powerMode));
      Serial.printf("BLE: SET_PWR_MODE = %d\n", powerMode);
    }
  } else if (cmd.startsWith("SET_BLOCK_CFG:")) {
    // Format: SET_BLOCK_CFG:rad:gap:alpha (FASE 36 & 37 / Fix Passi Intermedi
    // Grafici)
    String rest = cmd.substring(14);
    int p1 = rest.indexOf(':');
    int p2 = rest.indexOf(':', p1 + 1);
    if (p1 > 0 && p2 > 0) {
      blockRad = rest.substring(0, p1).toInt();
      blockGap = rest.substring(p1 + 1, p2).toInt();
      blockAlpha = rest.substring(p2 + 1).toInt();
      preferences.putInt("block_rad", blockRad);
      preferences.putInt("block_gap", blockGap);
      preferences.putInt("block_alpha", blockAlpha);
      bleSendResponse("OK:BLOCK_CFG");
      Serial.printf("BLE: SET_BLOCK_CFG rad=%d gap=%d alpha=%d\n", blockRad,
                    blockGap, blockAlpha);
      requestBleRedraw();
    }
  } else if (cmd == "GET_SETTINGS") {
    String cfg = "CFG:";
    cfg += "timeout:" + String(screenTimeoutMs);
    cfg += "|is24h:" + String(is24HourFormat ? 1 : 0);
    cfg += "|pwr_mode:" + String(powerMode);
    cfg += "|ble_aon:" + String(bleAlwaysOn ? 1 : 0);
    cfg += "|wake_mode:" + String(wakeMode);
    cfg += "|lang:" + String(languageIndex);
    cfg += "|tz_idx:" + String(timezoneIndex);
    cfg += "|l2w:0";
    cfg += "|auto_flash:0";
    cfg += "|screen_dx:" + String(isScreenDX ? 1 : 0);
    cfg += "|block_rad:" + String(blockRad);
    cfg += "|block_gap:" + String(blockGap);
    cfg += "|sys_font:" + String(sysFont);
    cfg += "|block_alpha:" + String(blockAlpha);
    cfg += "|t_line_v2:" + rgb565ToHex(theme_line);
    cfg += "|t_bg_v2:" + rgb565ToHex(theme_bg);
    cfg += "|t_sbg_v2:" + rgb565ToHex(theme_screen_bg);
    cfg += "|t_text_v2:" + rgb565ToHex(theme_text);

    bleSendResponse(cfg);
    delay(20);
    sendActiveColorsBle();
    Serial.println("BLE: Sent settings");
  } else if (cmd == "GET_COLORS") {
    // FASE 42.1: Invia prima ACTIVE_COLORS in un pacchetto dedicato compatto
    // (< 90 byte) e poi la palette a blocchi di max 10 colori per non superare
    // mai la soglia BLE MTU di 500 byte!
    sendActiveColorsBle();
    delay(25);
    const int batchSize = 10;
    int totalC = (int)customColors.size();
    for (int startIdx = 0; startIdx < totalC; startIdx += batchSize) {
      int endIdx = min(startIdx + batchSize, totalC);
      String resp = (startIdx == 0) ? "COLORS:" : "COLORS_APPEND:";
      for (int i = startIdx; i < endIdx; i++) {
        if (i > startIdx)
          resp += ",";
        resp += customColors[i].name + ":" + rgb565ToHex(customColors[i].value);
      }
      if (endIdx >= totalC) {
        resp += "|ACTIVE:";
        resp += "t_line_v2:" + rgb565ToHex(theme_line);
        resp += ",t_bg_v2:" + rgb565ToHex(theme_bg);
        resp += ",t_sbg_v2:" + rgb565ToHex(theme_screen_bg);
        resp += ",t_text_v2:" + rgb565ToHex(theme_text);
      }
      bleSendResponse(resp);
      if (endIdx < totalC)
        delay(25);
    }
    Serial.println("BLE: Sent colors");
  } else if (cmd.startsWith("ADD_COLOR:")) {
    // Format: ADD_COLOR:name:#RRGGBB
    String rest = cmd.substring(10);
    int sep = rest.indexOf(':');
    if (sep > 0) {
      String name = rest.substring(0, sep);
      String hex = rest.substring(sep + 1);
      uint16_t cVal = parseHexToRGB565(hex);
      customColors.push_back({name, cVal});
      int numCustom = preferences.getInt("c_count", 0);
      preferences.putString(("c_n_" + String(numCustom)).c_str(), name);
      preferences.putUInt(("c_v_" + String(numCustom)).c_str(), cVal);
      preferences.putInt("c_count", numCustom + 1);
      bleSendResponse("OK:COLOR_ADDED");
      Serial.println("BLE: Added color " + name);
    }
  } else if (cmd.startsWith("RENAME_COLOR:")) {
    // Format: RENAME_COLOR:old_name:new_name (FASE 24.1)
    String rest = cmd.substring(13);
    int sep = rest.indexOf(':');
    if (sep > 0) {
      String oldName = rest.substring(0, sep);
      String newName = rest.substring(sep + 1);
      bool renamed = false;
      for (size_t i = 0; i < customColors.size(); i++) {
        if (customColors[i].name == oldName) {
          customColors[i].name = newName;
          renamed = true;
          if (i >= 6) {
            preferences.putString(("c_n_" + String(i - 6)).c_str(), newName);
          }
          break;
        }
      }
      if (renamed) {
        bleSendResponse("OK:COLOR_RENAMED");
        Serial.println("BLE: Renamed color " + oldName + " to " + newName);
      } else {
        bleSendResponse("ERR:COLOR_NOT_FOUND");
      }
    }
  } else if (cmd.startsWith("DEL_COLOR:")) {
    // Format: DEL_COLOR:name (FASE 24.1)
    String name = cmd.substring(10);
    int foundIdx = -1;
    for (size_t i = 6; i < customColors.size(); i++) {
      if (customColors[i].name == name) {
        foundIdx = (int)i;
        break;
      }
    }
    if (foundIdx >= 6) {
      uint16_t deletedVal = customColors[foundIdx].value;
      customColors.erase(customColors.begin() + foundIdx);
      int newCount = (int)customColors.size() - 6;
      preferences.putInt("c_count", newCount);
      for (int k = 0; k < newCount; k++) {
        preferences.putString(("c_n_" + String(k)).c_str(),
                              customColors[6 + k].name);
        preferences.putUInt(("c_v_" + String(k)).c_str(),
                            customColors[6 + k].value);
      }
      preferences.remove(("c_n_" + String(newCount)).c_str());
      preferences.remove(("c_v_" + String(newCount)).c_str());

      // Fallback trasparente se il colore eliminato era attualmente impostato
      // come sfondo/tema
      if (theme_screen_bg == deletedVal) {
        theme_screen_bg = TFT_BLACK;
        preferences.putUInt("c_sbg_v2", TFT_BLACK);
      }
      if (theme_bg == deletedVal) {
        theme_bg = customColors[4].value; // Dark Grey default
        preferences.putUInt("c_bg_v2", theme_bg);
      }
      if (theme_line == deletedVal) {
        theme_line = customColors[0].value; // Turquoise default
        preferences.putUInt("c_line_v2", theme_line);
      }
      if (theme_text == deletedVal) {
        theme_text = customColors[2].value; // White default
        preferences.putUInt("c_text_v2", theme_text);
      }
      sendActiveColorsBle();
      bleSendResponse("OK:COLOR_DELETED");
      Serial.println("BLE: Deleted color " + name);
      forceRedrawCurrentPage();
    } else {
      bleSendResponse("ERR:CANNOT_DELETE_DEFAULT");
    }
  } else if (cmd == "GET_BG_LIST") {
    String resp = buildBgListResponse();
    bleSendResponse(resp);
    Serial.println("BLE: Sent bg list");
  } else if (cmd.startsWith("SET_BG:")) {
    String filename = cmd.substring(7);
    if (!filename.startsWith("/"))
      filename = "/" + filename;
    if (LittleFS.exists(filename)) {
      preferences.putString("bg_file", filename);
      if (blockAlpha > 80) {
        blockAlpha = 0;
        preferences.putInt("block_alpha", blockAlpha);
      }
      loadCustomBg();
      bleSendResponse("OK:BG_SET");
      Serial.println("BLE: Set bg " + filename);
      if (!isScreenOn || screenSleeping) {
        turnScreenOn(true);
      } else {
        forceRedrawCurrentPage();
      }
    } else {
      bleSendResponse("ERR:FILE_NOT_FOUND");
    }
  } else if (cmd.startsWith("REMOVE_BG:") || cmd.startsWith("DEL_BG:")) {
    String filename =
        cmd.startsWith("REMOVE_BG:") ? cmd.substring(10) : cmd.substring(7);
    filename.trim();
    if (!filename.startsWith("/"))
      filename = "/" + filename;
    if (LittleFS.exists(filename)) {
      LittleFS.remove(filename);
      String activeBg = preferences.getString("bg_file", "");
      if (activeBg.length() > 0 && !activeBg.startsWith("/"))
        activeBg = "/" + activeBg;
      bool wasActive = (activeBg == filename);
      if (wasActive) {
        preferences.remove("bg_file");
        customBg = nullptr;
      }
      bleSendResponse("OK:BG_REMOVED");
      Serial.println("BLE: Removed bg " + filename);
      if (wasActive) {
        forceRedrawCurrentPage();
      }
    } else {
      bleSendResponse("ERR:FILE_NOT_FOUND");
    }
  } else if (cmd == "CLEAR_BG") {
    preferences.remove("bg_file");
    customBg = nullptr;
    bleSendResponse("OK:BG_CLEARED");
    Serial.println("BLE: Cleared bg");
    forceRedrawCurrentPage();
  } else if (cmd.startsWith("SET_SOLID_BG:")) {
    String hex = cmd.substring(13);
    preferences.remove("bg_file");
    customBg = nullptr;
    theme_screen_bg = parseHexToRGB565(hex);
    preferences.putUInt("c_sbg_v2", theme_screen_bg);
    sendActiveColorsBle();
    bleSendResponse("OK:BG_CLEARED");
    Serial.println("BLE: Set solid bg: " + hex);
    if (!isScreenOn || screenSleeping) {
      turnScreenOn(true);
    } else {
      forceRedrawCurrentPage();
    }
  } else if (cmd.startsWith("GET_THUMB:")) {
    // FASE 49.7: Ritorno al fallback BLE affidabile per le miniature (80x42
    // pixel, 4x downscale)
    String filename = cmd.substring(10);
    if (!filename.startsWith("/"))
      filename = "/" + filename;
    if (LittleFS.exists(filename)) {
      File f = LittleFS.open(filename, "r");
      if (f && f.size() == 320 * 170 * 2) {
        const int tw = 80, th = 42;
        uint16_t *thumb = (uint16_t *)ps_malloc(tw * th * 2);
        if (!thumb)
          thumb = (uint16_t *)malloc(tw * th * 2);
        if (thumb) {
          uint16_t row[320];
          for (int ty = 0; ty < th; ty++) {
            int sy = ty * 4;
            f.seek(sy * 320 * 2);
            f.read((uint8_t *)row, 320 * 2);
            for (int tx = 0; tx < tw; tx++) {
              thumb[ty * tw + tx] = row[tx * 4];
            }
          }
          f.close();
          bleSendResponse("THUMB_START:" + String(tw) + ":" + String(th));
          delay(40);
          const int total = tw * th;
          const int chunkSize = 80;
          static const char hexDigits[] = "0123456789ABCDEF";
          char hexBuf[11 + chunkSize * 4 + 1];
          memcpy(hexBuf, "THUMB_DATA:", 11);
          const uint32_t interChunkMs =
              (!isScreenOn || screenSleeping) ? 55 : 40;
          for (int i = 0; i < total; i += chunkSize) {
            if (!bleDeviceConnected) {
              break;
            }
            int len = min(chunkSize, total - i);
            char *p = hexBuf + 11;
            for (int j = 0; j < len; j++) {
              uint16_t px = thumb[i + j];
              *p++ = hexDigits[(px >> 12) & 0x0F];
              *p++ = hexDigits[(px >> 8) & 0x0F];
              *p++ = hexDigits[(px >> 4) & 0x0F];
              *p++ = hexDigits[px & 0x0F];
            }
            *p = '\0';
            if (pRxCharacteristic && bleDeviceConnected) {
              lastBleRadioActivityMs = millis();
              pRxCharacteristic->setValue((uint8_t *)hexBuf,
                                          (size_t)(p - hexBuf));
              pRxCharacteristic->notify();
              lastBleRadioActivityMs = millis();
            }
            delay(interChunkMs);
          }
          if (bleDeviceConnected) {
            bleSendResponse("THUMB_END");
          }
          free(thumb);
          Serial.println("BLE: Sent thumbnail for " + filename);
        } else {
          f.close();
          bleSendResponse("ERR:NO_MEMORY");
        }
      } else {
        if (f)
          f.close();
        bleSendResponse("ERR:INVALID_FILE");
      }
    } else {
      bleSendResponse("ERR:FILE_NOT_FOUND");
    }
  } else if (cmd.startsWith("GET_BG_CHUNK:")) {
    // Format: GET_BG_CHUNK:filename:offset:count
    String rest = cmd.substring(13);
    int p1 = rest.indexOf(':');
    int p2 = rest.indexOf(':', p1 + 1);
    if (p1 > 0 && p2 > 0) {
      String fname = rest.substring(0, p1);
      int offset = rest.substring(p1 + 1, p2).toInt();
      int count = rest.substring(p2 + 1).toInt();
      if (!fname.startsWith("/"))
        fname = "/" + fname;
      File f = LittleFS.open(fname, "r");
      if (f) {
        int totalPixels = f.size() / 2;
        if (offset < totalPixels) {
          int toRead = min(count, totalPixels - offset);
          if (toRead > 100)
            toRead =
                100; // max 100 pixel (400 char hex) per garantire MTU < 512
          f.seek(offset * 2);
          uint8_t buf[200];
          f.read(buf, toRead * 2);
          f.close();
          String resp = "BG_CHUNK:" + String(offset) + ":" + String(toRead) +
                        ":" + String(totalPixels) + ":";
          for (int j = 0; j < toRead; j++) {
            uint16_t pixel = buf[j * 2] | (buf[j * 2 + 1] << 8);
            char h[5];
            sprintf(h, "%04X", pixel);
            resp += h;
          }
          bleSendResponse(resp);
        } else {
          f.close();
          bleSendResponse("ERR:OFFSET_OUT_OF_BOUNDS");
        }
      } else {
        bleSendResponse("ERR:FILE_NOT_FOUND");
      }
    }
  } else if (cmd.startsWith("DOWNLOAD_BG:")) {
    String filename = cmd.substring(12);
    if (!filename.startsWith("/"))
      filename = "/" + filename;
    File f = LittleFS.open(filename, "r");
    if (f) {
      int fileSize = f.size();
      int totalPixels = fileSize / 2;
      bleSendResponse("DL_START:" + String(totalPixels));
      delay(30);
      uint8_t buf[200];
      int chunkSize = 100;
      int sent = 0;
      while (sent < totalPixels) {
        int toRead = min(chunkSize, totalPixels - sent);
        f.read(buf, toRead * 2);
        String hexStr = "DL_DATA:";
        for (int j = 0; j < toRead; j++) {
          uint16_t pixel = buf[j * 2] | (buf[j * 2 + 1] << 8);
          char h[5];
          sprintf(h, "%04X", pixel);
          hexStr += h;
        }
        bleSendResponse(hexStr);
        delay(40);
        sent += toRead;
      }
      f.close();
      delay(30);
      bleSendResponse("DL_END");
      Serial.println("BLE: Sent full bg " + filename);
    } else {
      bleSendResponse("ERR:FILE_NOT_FOUND");
    }
  } else if (cmd.startsWith("UPLOAD_BG_START:")) {
    String rest = cmd.substring(16);
    int sep = rest.indexOf(':');
    if (sep > 0) {
      String fname = rest.substring(0, sep);
      int fsize = rest.substring(sep + 1).toInt();
      if (!fname.startsWith("/"))
        fname = "/" + fname;
      if (bgUploadFile)
        bgUploadFile.close();
      if (LittleFS.exists(fname))
        LittleFS.remove(fname);
      // Non chiamare free(customBg): customBg punta al pool persistente
      // customBgPool
      customBg = nullptr;
      bgUploadFile = LittleFS.open(fname, "w");
      if (bgUploadFile) {
        bleSendResponse("OK:UPLOAD_READY");
        Serial.println("BLE: Upload started " + fname + " (" + String(fsize) +
                       " bytes)");
      } else {
        bleSendResponse("ERR:CANT_CREATE_FILE");
      }
    } else {
      bleSendResponse("ERR:BAD_FORMAT");
    }
  } else if (cmd.startsWith("UPLOAD_BG_DATA:")) {
    if (bgUploadFile) {
      String rest = cmd.substring(15);
      int sep = rest.indexOf(':');
      String hexData;
      if (sep > 0) {
        int offset = rest.substring(0, sep).toInt();
        hexData = rest.substring(sep + 1);
        bgUploadFile.seek(offset * 2);
      } else {
        hexData = rest;
      }
      int len = hexData.length() / 4;
      for (int i = 0; i < len; i++) {
        String hexPixel = hexData.substring(i * 4, i * 4 + 4);
        uint16_t pixel = (uint16_t)strtol(hexPixel.c_str(), NULL, 16);
        bgUploadFile.write((uint8_t *)&pixel, 2);
      }
      bleSendResponse("OK:CHUNK");
    } else {
      bleSendResponse("ERR:NO_UPLOAD");
    }
  } else if (cmd == "UPLOAD_BG_END") {
    if (bgUploadFile) {
      String name = bgUploadFile.name();
      bgUploadFile.flush();
      bgUploadFile.close();
      bleSendResponse("OK:BG_UPLOADED");
      Serial.println("BLE: Upload complete " + name);
    } else {
      bleSendResponse("ERR:NO_UPLOAD");
    }
  } else if (cmd == "GET_LAYOUT") {
    // Send current layout:
    // LAYOUT:numPages|homeGridPage|page0blocks|page1blocks...
    String resp = "LAYOUT:" + String(numPages) + "|" + String(homeGridPage);
    for (int p = 0; p < numPages; p++) {
      resp += "|";
      for (int b = 0; b < 9; b++) {
        if (b > 0)
          resp += ",";
        resp += String(pages[p].blocks[b]);
      }
    }
    bleSendResponse(resp);
    Serial.println("BLE: Sent layout");
  } else if (cmd.startsWith("SAVE_LAYOUT:")) {
    // Format: SAVE_LAYOUT:numPages|homePage|block0,block1,...,block8|...
    String rest = cmd.substring(12);
    int sep1 = rest.indexOf('|');
    if (sep1 > 0) {
      int newNumPages = rest.substring(0, sep1).toInt();
      rest = rest.substring(sep1 + 1);
      int sep2 = rest.indexOf('|');
      int newHomePage = 0;
      if (sep2 > 0) {
        newHomePage = rest.substring(0, sep2).toInt();
        rest = rest.substring(sep2 + 1);
      }
      if (newNumPages < 1)
        newNumPages = 1;
      if (newNumPages > MAX_PAGES)
        newNumPages = MAX_PAGES;
      numPages = newNumPages;
      homeGridPage = newHomePage;
      if (homeGridPage >= numPages)
        homeGridPage = 0;
      currentGridPage = homeGridPage;

      for (int p = 0; p < numPages; p++) {
        String pageStr;
        int pSep = rest.indexOf('|');
        if (pSep >= 0) {
          pageStr = rest.substring(0, pSep);
          rest = rest.substring(pSep + 1);
        } else {
          pageStr = rest;
          rest = "";
        }

        int bIdx = 0;
        while (pageStr.length() > 0 && bIdx < 9) {
          int comma = pageStr.indexOf(',');
          String bVal;
          if (comma >= 0) {
            bVal = pageStr.substring(0, comma);
            pageStr = pageStr.substring(comma + 1);
          } else {
            bVal = pageStr;
            pageStr = "";
          }
          int packed = bVal.toInt();
          pages[p].blocks[bIdx] = packed;
          bIdx++;
        }
      }
      saveLayoutToNVS();
      bleSendResponse("OK:LAYOUT_SAVED");
      Serial.println("BLE: Layout saved");
      requestBleRedraw();
    }
  } else if (cmd == "GET_QS_CONFIG") {
    String resp = "QS_CONFIG:";
    for (int i = 0; i < 12; i++) {
      if (i > 0)
        resp += ",";
      resp += String(quickSettingSlots[i]);
    }
    bleSendResponse(resp);
    Serial.println("BLE: Sent QS Config");
  } else if (cmd.startsWith("SAVE_QS_CONFIG:")) {
    String rest = cmd.substring(15);
    for (int i = 0; i < 12; i++) {
      int comma = rest.indexOf(',');
      String valStr;
      if (comma >= 0) {
        valStr = rest.substring(0, comma);
        rest = rest.substring(comma + 1);
      } else {
        valStr = rest;
        rest = "";
      }
      quickSettingSlots[i] = (uint8_t)valStr.toInt();
    }
    saveQSSettings();
    bleSendResponse("OK:QS_SAVED");
    Serial.println("BLE: QS Config saved");
    requestBleRedraw();
  } else if (cmd.startsWith("HA_CFG:")) {
    // Format: HA_CFG:<slot>:<label>:<icon> OR
    // HA_CFG:<slot>:<label>:<icon>:<spanCols>:<spanRows> es. HA_CFG:0:Luce
    // Soppalco:1:3:1
    String rest = cmd.substring(7);
    int sep1 = rest.indexOf(':');
    if (sep1 >= 0) {
      int slot = rest.substring(0, sep1).toInt();
      rest = rest.substring(sep1 + 1);
      int sep2 = rest.indexOf(':');
      if (sep2 >= 0) {
        String label = rest.substring(0, sep2);
        label.trim();
        String iconRemainder = rest.substring(sep2 + 1);
        int icon = 1;
        int spanCols = 1;
        int spanRows = 1;
        int alignH = 0;
        int alignV = 0;

        int sep3 = iconRemainder.indexOf(':');
        if (sep3 >= 0) {
          icon = iconRemainder.substring(0, sep3).toInt();
          String remaining = iconRemainder.substring(sep3 + 1);
          int sep4 = remaining.indexOf(':');
          if (sep4 >= 0) {
            spanCols = remaining.substring(0, sep4).toInt();
            String afterCols = remaining.substring(sep4 + 1);
            int sep5 = afterCols.indexOf(':');
            if (sep5 >= 0) {
              spanRows = afterCols.substring(0, sep5).toInt();
              String afterRows = afterCols.substring(sep5 + 1);
              int sep6 = afterRows.indexOf(':');
              if (sep6 >= 0) {
                alignH = afterRows.substring(0, sep6).toInt();
                alignV = afterRows.substring(sep6 + 1).toInt();
              } else {
                alignH = afterRows.toInt();
              }
            } else {
              spanRows = afterCols.toInt();
            }
          } else {
            spanCols = remaining.toInt();
          }
        } else {
          icon = iconRemainder.toInt();
        }

        if (slot >= 0 && slot < HA_MAX_SLOTS) {
          saveHaSlot(slot, label.c_str(), (uint8_t)icon, (uint8_t)spanCols,
                     (uint8_t)spanRows, (uint8_t)alignH, (uint8_t)alignV);
          bleSendResponse("OK:HA_SLOT_SAVED:" + String(slot));
          Serial.printf("BLE: HA Slot %d saved ('%s', icon %d, span %dx%d, "
                        "align %d/%d)\n",
                        slot, label.c_str(), icon, spanCols, spanRows, alignH,
                        alignV);
          requestBleRedraw();
        } else {
          bleSendResponse("ERR:INVALID_HA_SLOT");
        }
      } else {
        bleSendResponse("ERR:HA_CFG_FORMAT");
      }
    } else {
      bleSendResponse("ERR:HA_CFG_FORMAT");
    }
  } else if (cmd.startsWith("HA_ACK:")) {
    // Format: HA_ACK:<slot>:OK o HA_ACK:<slot>:ERR (FASE 17.5)
    String rest = cmd.substring(7);
    int sep = rest.indexOf(':');
    if (sep >= 0) {
      int slot = rest.substring(0, sep).toInt();
      String status = rest.substring(sep + 1);
      status.trim();
      status.toUpperCase();
      bool isOk = (status == "OK");
      bool isErr = (status == "ERR");
      if (slot >= 0 && slot < HA_MAX_SLOTS && (isOk || isErr)) {
        handleHaAck(slot, isOk);
        bleSendResponse("OK:HA_ACK_PROCESSED");
        Serial.printf("BLE: HA_ACK slot %d status %s\n", slot, status.c_str());
      } else {
        bleSendResponse("ERR:INVALID_HA_ACK");
      }
    } else {
      bleSendResponse("ERR:HA_ACK_FORMAT");
    }
  } else if (cmd.startsWith("NOTIF:")) {
    // Format: NOTIF:<HEX_COLOR>:<LED_PATTERN>:<DURATION_SEC>:<TESTO>
    // es. NOTIF:#25D366:1:10:Nuovo messaggio WhatsApp
    String rest = cmd.substring(6);
    int p1 = rest.indexOf(':');
    if (p1 >= 0) {
      String hexColor = rest.substring(0, p1);
      rest = rest.substring(p1 + 1);
      int p2 = rest.indexOf(':');
      if (p2 >= 0) {
        int pattern = rest.substring(0, p2).toInt();
        rest = rest.substring(p2 + 1);
        int p3 = rest.indexOf(':');
        if (p3 >= 0) {
          int duration = rest.substring(0, p3).toInt();
          String notifText = rest.substring(p3 + 1);
          notifText.trim();

          uint16_t color565 = parseHexToRGB565(hexColor);
          if (pattern <= 0 || pattern > 3)
            pattern = NOTIF_PAT_FAST;
          if (duration < 0)
            duration = 0;

          handleIncomingNotification(color565, (uint8_t)pattern,
                                     (uint16_t)duration, notifText.c_str());
          bleSendResponse("OK:NOTIF_QUEUED:" + String(notifCount));
          Serial.printf("BLE: Notification received ('%s', color=0x%04X, "
                        "pat=%d, dur=%d, queue=%d)\n",
                        notifText.c_str(), color565, pattern, duration,
                        notifCount);
        } else {
          bleSendResponse("ERR:NOTIF_FORMAT");
        }
      } else {
        bleSendResponse("ERR:NOTIF_FORMAT");
      }
    } else {
      bleSendResponse("ERR:NOTIF_FORMAT");
    }
  } else if (cmd.startsWith("PRINT_DATA:")) {
    // Format:
    // PRINT_DATA:<prog>:<rem_m>:<status>:<nozzle>:<bed>:<layer_c>:<layer_t>[:<chamber>:<ams_t>:<ams_h>[:<modelName>[:<printerName>]]]
    String rest = cmd.substring(11);
    String tokens[12];
    int tokenCount = 0;
    while (rest.length() > 0 && tokenCount < 12) {
      int sep = rest.indexOf(':');
      if (sep >= 0) {
        tokens[tokenCount++] = rest.substring(0, sep);
        rest = rest.substring(sep + 1);
      } else {
        tokens[tokenCount++] = rest;
        rest = "";
      }
    }
    if (tokenCount >= 7) {
      printerState.progress = tokens[0].toInt();
      printerState.remainingMinutes = tokens[1].toInt();
      printerState.statusCode = tokens[2].toInt();
      printerState.nozzleTemp = tokens[3].toInt();
      printerState.bedTemp = tokens[4].toInt();
      printerState.currentLayer = tokens[5].toInt();
      printerState.totalLayers = tokens[6].toInt();

      if (tokenCount >= 10) {
        // FASE 32: Nuovi campi telemetria estesa
        printerState.chamberTemp = tokens[7].toInt();
        printerState.amsTemp = tokens[8].toInt();
        printerState.amsHumidity = tokens[9].toInt();
        if (tokenCount >= 11 && tokens[10].length() > 0) {
          tokens[10].trim();
          strncpy(printerState.modelName, tokens[10].c_str(),
                  sizeof(printerState.modelName) - 1);
          printerState.modelName[sizeof(printerState.modelName) - 1] = '\0';
        }
        if (tokenCount >= 12 && tokens[11].length() > 0) {
          tokens[11].trim();
          strncpy(printerState.printerName, tokens[11].c_str(),
                  sizeof(printerState.printerName) - 1);
          printerState.printerName[sizeof(printerState.printerName) - 1] = '\0';
        }
      } else if (tokenCount >= 8 && tokens[7].length() > 0) {
        // Retrocompatibilità: token 7 è il modelName
        tokens[7].trim();
        strncpy(printerState.modelName, tokens[7].c_str(),
                sizeof(printerState.modelName) - 1);
        printerState.modelName[sizeof(printerState.modelName) - 1] = '\0';
      }

      printerState.hasData = true;
      printerState.lastUpdateMs = millis();
      bleSendResponse("OK:PRINT_DATA_UPDATED");
      if (isScreenOn && !screenSleeping && currentPage == PAGE_WATCHFACE) {
        if (is3dPrinterPage(currentGridPage)) {
          draw3dPrinterFullscreen(false);
        } else {
          drawBlockGrid(currentGridPage, false);
        }
      }
    } else {
      bleSendResponse("ERR:PRINT_DATA_FORMAT");
    }
  } else if (cmd.startsWith("PRINT_NAME:")) {
    // FASE 32.4: Aggiornamento nome/modello stampante
    String pName = cmd.substring(11);
    pName.trim();
    strncpy(printerState.printerName, pName.c_str(),
            sizeof(printerState.printerName) - 1);
    printerState.printerName[sizeof(printerState.printerName) - 1] = '\0';
    bleSendResponse("OK:PRINT_NAME_UPDATED");
    if (isScreenOn && !screenSleeping && currentPage == PAGE_WATCHFACE) {
      if (is3dPrinterPage(currentGridPage)) {
        draw3dPrinterFullscreen(false);
      } else {
        drawBlockGrid(currentGridPage, false);
      }
    }
  } else if (cmd.startsWith("PRINT_MODEL:")) {
    // Format: PRINT_MODEL:<nome_file_gcode>
    String mName = cmd.substring(12);
    mName.trim();
    strncpy(printerState.modelName, mName.c_str(),
            sizeof(printerState.modelName) - 1);
    printerState.modelName[sizeof(printerState.modelName) - 1] = '\0';
    bleSendResponse("OK:PRINT_MODEL_UPDATED");
    if (isScreenOn && !screenSleeping && currentPage == PAGE_WATCHFACE) {
      if (is3dPrinterPage(currentGridPage)) {
        draw3dPrinterFullscreen(false);
      } else {
        drawBlockGrid(currentGridPage, false);
      }
    }
  } else if (cmd.startsWith("WEATHER_DATA:")) {
    // Format: WEATHER_DATA:<temp>:<condition_id>:<t_min>:<t_max>:<city>
    String rest = cmd.substring(13);
    int p1 = rest.indexOf(':');
    int p2 = rest.indexOf(':', p1 + 1);
    int p3 = rest.indexOf(':', p2 + 1);
    int p4 = rest.indexOf(':', p3 + 1);
    if (p1 > 0 && p2 > 0 && p3 > 0 && p4 > 0) {
      weatherState.temp = rest.substring(0, p1).toInt();
      weatherState.conditionId = rest.substring(p1 + 1, p2).toInt();
      weatherState.tempMin = rest.substring(p2 + 1, p3).toInt();
      weatherState.tempMax = rest.substring(p3 + 1, p4).toInt();
      String cityStr = rest.substring(p4 + 1);
      strncpy(weatherState.city, cityStr.c_str(),
              sizeof(weatherState.city) - 1);
      weatherState.city[sizeof(weatherState.city) - 1] = '\0';
      weatherState.valid = true;
      bleSendResponse("OK:WEATHER_UPDATED");
      if (isScreenOn && !screenSleeping && currentPage == PAGE_WATCHFACE) {
        drawBlockGrid(currentGridPage, false);
      }
    } else {
      bleSendResponse("ERR:WEATHER_FORMAT");
    }
  } else if (cmd.startsWith("PRINT_THUMB_START:")) {
    // Format: PRINT_THUMB_START:80:80:<size>
    initPrinterThumbBuffer();
    printerThumbBytesReceived = 0;
    printerHasThumbnail = false;
    bleSendResponse("OK:THUMB_READY");
  } else if (cmd.startsWith("PRINT_THUMB_DATA:")) {
    // Format: PRINT_THUMB_DATA:<hexString>
    String hexData = cmd.substring(17);
    int hexLen = hexData.length();
    if (printerThumbBuffer != nullptr) {
      for (int i = 0; i < hexLen; i += 4) {
        if (i + 4 <= hexLen &&
            printerThumbBytesReceived + 2 <= PRINTER_THUMB_SIZE) {
          char sub[5];
          sub[0] = hexData[i];
          sub[1] = hexData[i + 1];
          sub[2] = hexData[i + 2];
          sub[3] = hexData[i + 3];
          sub[4] = '\0';
          uint16_t pix = (uint16_t)strtoul(sub, nullptr, 16);
          int pixelIdx = printerThumbBytesReceived / 2;
          printerThumbBuffer[pixelIdx] = pix;
          printerThumbBytesReceived += 2;
        }
      }
    }
  } else if (cmd == "PRINT_THUMB_END") {
    if (printerThumbBuffer != nullptr && printerThumbBytesReceived > 0) {
      printerHasThumbnail = true;
      bleSendResponse("OK:THUMB_RECEIVED:" + String(printerThumbBytesReceived));
      Serial.printf("3D Printer Thumbnail received: %d bytes\n",
                    printerThumbBytesReceived);
      if (isScreenOn && !screenSleeping && currentPage == PAGE_WATCHFACE &&
          is3dPrinterPage(currentGridPage)) {
        draw3dPrinterFullscreen(false);
      }
    } else {
      bleSendResponse("ERR:THUMB_EMPTY");
    }
  }
}

// =============================================================
// SISTEMA GESTIONE SCHERMO & STANDBY (FASE 30)
// =============================================================

void turnScreenOn(bool redraw) {
  if (isScreenOn && !screenSleeping) {
    lastActivityTime = millis();
    return;
  }
  latchBatteryPowerPin();

  // FASE 50: Campionamento reale a vuoto PRIMA di salire a 240 MHz e PRIMA di
  // risvegliare il display ST7789V / retroilluminazione (vero OCV senza sag!)
  sampleBatteryAtWakeup();

  // Dynamic Frequency Scaling: risalita istantanea a 240 MHz prima del
  // rendering TFT (FASE 17.2 / 30.1)
  setCpuFrequencyMhz(240);
  delay(2); // Stabilizzazione clock APB/I2C post cambio frequenza CPU
  syncTimeFromRTC(false);
  tft.writecommand(0x11); // ST7789 Sleep Out (risveglio hardware display)

  delay(120);
  tft.writecommand(0x29); // ST7789 Display On
  digitalWrite(PIN_LCD_BL, HIGH);

  if (wakeMode == WAKE_BUTTON_ONLY) {
    touch.wakeup(); // Risveglia il controller capacitivo CST816 tramite reset
                    // pulse
  } else {
    // Verifica di salute I2C sul controller touch CST816S al risveglio
    Wire.beginTransmission(CST816_SLAVE_ADDRESS);
    if (Wire.endTransmission() != 0) {
      touch.wakeup();
    }
  }

  isScreenOn = true;
  screenSleeping = false;
  lastActivityTime = millis();
  lastWakeTimestamp = millis();
  lastBleDisconnectTime = millis();
  getBatteryPercentage(cachedBatteryVoltage); // Aggiorna istantaneamente la
                                              // percentuale al risveglio

  // Se siamo nella schermata di notifica, resettiamo notifStartTime
  // per evitare che scada immediatamente al risveglio!
  if (currentPage == PAGE_NOTIFICATION) {
    if (notifCount > 0) {
      notifStartTime = millis();
    } else {
      currentPage = PAGE_WATCHFACE;
    }
  }

  touchInterruptTriggered = false;
  touch.getPoint(touchX, touchY);
  wasTouched = false;

  if (redraw) {
    redrawCurrentPage(true);
  }

  // FASE 50: Riaccende lo stack BLE se era stato messo in pausa dallo standby
  // (Mode 0 SLEEP o Mode 1 ECO disconnesso >10min) dopo il primo frame grafico
  if (blePausedByStandby && bleWasEnabledBeforeSleep) {
    blePausedByStandby = false;
    bleWasEnabledBeforeSleep = false;
    initBle();
  } else if (bleEnabled && pServer) {
    if (bleDeviceConnected && bleConnParamsApplied) {
      applyPowerModeBleParams(powerMode);
    } else if (!bleDeviceConnected) {
      applyPowerModeBleParams(powerMode);
    }
  }
}

void turnScreenOff() {
  if (!isScreenOn && screenSleeping)
    return;
  Serial.println("Display Off -> Standby & Low Power");
  latchBatteryPowerPin();
  flushHaSlotsNvs(true);
  saveValidEpochToNvs(time(nullptr), false);
  notifLedRunning = false;
  if (!isFlashlightMode && !timerBlink) {
    setExternalLedSafe(false, true);
  }

  digitalWrite(PIN_LCD_BL, LOW);
  tft.writecommand(0x28); // ST7789 Display Off (spegnimento uscite pannello)
  delay(10);
  tft.writecommand(
      0x10); // ST7789 Sleep In (spegnimento booster/oscillatore LCD)
  delay(120);

  if (wakeMode == WAKE_BUTTON_ONLY) {
    touch.sleep(); // CST816 in deep sleep: assorbimento minimo e zero falsi
                   // risvegli da tocco
  }

  isScreenOn = false;
  screenSleeping = true;
  touchInterruptTriggered = false;
  if (!bleDeviceConnected && lastBleDisconnectTime == 0) {
    lastBleDisconnectTime = millis();
  }

  // FASE 50: In Mode 0 (SLEEP) a batteria, spegne realmente controller + radio
  // BLE per consentire vero esp_light_sleep_start() (~2-4 mA)
  if (powerMode == PWR_STANDBY_SLEEP && bleEnabled && !isBatteryCharging()) {
    bleWasEnabledBeforeSleep = true;
    blePausedByStandby = true;
    Serial.println("SLEEP: Spegnimento reale BLE per Light Sleep");
    stopBle(true);
  } else if (bleEnabled && pServer) {
    if (bleDeviceConnected && bleConnParamsApplied) {
      applyPowerModeBleParams(powerMode);
    } else if (!bleDeviceConnected) {
      applyPowerModeBleParams(powerMode);
    }
  }

  if (g_smartWatchLoopTask) {
    ulTaskNotifyTake(pdTRUE,
                     0); // Pulisce eventuali notifiche residue pre-standby
  }
  preferences.putString("diag_p_st", "STANDBY_OFF");
  preferences.putUInt("diag_p_up", millis() / 1000);
  preferences.putUInt("diag_p_vbat", getBatteryVoltage());

  // Dynamic Frequency Scaling: scala la CPU a 80 MHz a display spento
  // (FASE 30.1)
  setCpuFrequencyMhz(80);
  delay(10);
}

void wakeScreenForNotification() {
  turnScreenOn(false);
  lastActivityTime = millis();
  if (g_smartWatchLoopTask) {
    xTaskNotifyGive(g_smartWatchLoopTask);
  }
}

void handleIncomingNotification(uint16_t color, uint8_t pattern,
                                uint16_t duration, const char *text) {
  // Se la pagina non è ancora PAGE_NOTIFICATION, salviamo la pagina precedente
  // e lo stato dello schermo pre-notifica per il ripristino intelligente
  if (currentPage != PAGE_NOTIFICATION) {
    previousPageBeforeNotif = currentPage;
    wasScreenOnBeforeNotif = (isScreenOn && !screenSleeping);
    notifTotalInBatch = 0; // Inizio nuovo batch di notifiche
  }

  // Se la coda è già al massimo (5 elementi), facciamo scorrere indietro per
  // fare spazio
  if (notifCount >= MAX_NOTIFICATIONS) {
    for (int i = 0; i < MAX_NOTIFICATIONS - 1; i++) {
      notifQueue[i] = notifQueue[i + 1];
    }
    notifCount = MAX_NOTIFICATIONS - 1;
  }

  // La nuova notifica prende il primo posto in evidenza (indice notifCount)
  notifQueue[notifCount].borderColor = color;
  notifQueue[notifCount].ledPattern = pattern;
  notifQueue[notifCount].durationSec = duration;
  strncpy(notifQueue[notifCount].text, text,
          sizeof(notifQueue[notifCount].text) - 1);
  notifQueue[notifCount].text[sizeof(notifQueue[notifCount].text) - 1] = '\0';
  notifCount++;
  notifTotalInBatch++;

  // Reset timer e stato pattern LED per la nuova notifica
  notifStartTime = millis();
  notifLedRunning = true;
  notifLedLastUpdate = millis();
  notifLedStep = 0;

  // Risveglio immediato dello schermo
  wakeScreenForNotification();

  // Porta subito la visualizzazione sul popup modale notifica
  currentPage = PAGE_NOTIFICATION;
  drawNotificationPopup(true);
}

void dismissCurrentNotification() {
  if (previousPageBeforeNotif == PAGE_NOTIFICATION) {
    previousPageBeforeNotif = PAGE_WATCHFACE;
  }

  if (notifCount <= 0) {
    notifLedRunning = false;
    notifTotalInBatch = 0;
    setExternalLedSafe(false, true);
    currentPage = previousPageBeforeNotif;
    lastSecond = -1;
    lastMinute = -1;
    redrawCurrentPage(true);
    return;
  }

  // Rimuoviamo la notifica corrente in cima alla pila (indice notifCount - 1)
  notifCount--;

  if (notifCount > 0) {
    // C'è ancora una notifica precedente in coda: la mostriamo subito!
    notifStartTime = millis();
    notifLedRunning = true;
    notifLedLastUpdate = millis();
    notifLedStep = 0;
    wakeScreenForNotification();
    drawNotificationPopup(true);
  } else {
    // Tutte le notifiche sono state confermate: spegniamo LED e torniamo alla
    // pagina precedente
    notifLedRunning = false;
    notifTotalInBatch = 0;
    setExternalLedSafe(false, true);
    currentPage = previousPageBeforeNotif;
    lastActivityTime = millis();
    lastSecond = -1;
    lastMinute = -1;
    redrawCurrentPage(true);
  }
}

void drawNotificationPopup(bool forceFullRedraw) {
  if (notifCount <= 0) {
    currentPage = previousPageBeforeNotif;
    redrawCurrentPage(true);
    return;
  }

  WatchNotification &cur = notifQueue[notifCount - 1];

  // Dimensioni popup modale (sovraimpressione su display 320x170)
  const int popX = 14;
  const int popY = 10;
  const int popW = 292;
  const int popH = 150;
  const int popR = 10;

  // Ridisegna sfondo dello schermo se richiesto
  if (forceFullRedraw) {
    drawScreenBackground();
  }

  // Sfondo scuro del popup per massimo contrasto
  tft.fillRoundRect(popX, popY, popW, popH, popR, TFT_BLACK);

  // Bordo spesso (3 pixel) con il colore personalizzato dell'app
  tft.drawRoundRect(popX, popY, popW, popH, popR, cur.borderColor);
  tft.drawRoundRect(popX + 1, popY + 1, popW - 2, popH - 2, popR - 1,
                    cur.borderColor);
  tft.drawRoundRect(popX + 2, popY + 2, popW - 4, popH - 4, popR - 2,
                    cur.borderColor);

  // Intestazione / Icona campana
  tft.setTextColor(cur.borderColor, TFT_BLACK);
  tft.setTextFont(2);
  tft.setTextDatum(TL_DATUM);
  tft.drawString(tr("NOTIFICA", "NOTIFICATION"), popX + 14, popY + 10);

  // Indicatore coda in alto a destra: "X di Y" (es. "2 di 2", oppure "1 di 2"
  // alla conferma)
  char queueBadge[16];
  int totalToShow = max(notifCount, notifTotalInBatch);
  snprintf(queueBadge, sizeof(queueBadge), tr("%d di %d", "%d of %d"),
           notifCount, totalToShow);
  tft.setTextColor(TFT_LIGHTGREY, TFT_BLACK);
  tft.setTextDatum(TR_DATUM);
  tft.drawString(queueBadge, popX + popW - 14, popY + 10);

  // Linea separatrice orizzontale
  tft.drawFastHLine(popX + 10, popY + 30, popW - 20, TFT_DARKGREY);

  // Rendering del testo con word-wrapping automatico
  tft.setTextColor(TFT_WHITE, TFT_BLACK);
  tft.setTextFont(2);
  tft.setTextDatum(TL_DATUM);

  int cursorY = popY + 36;
  const int maxTextW = popW - 24;
  const int maxLines = 3;
  int currentLine = 0;

  String fullText = String(cur.text);
  String remaining = fullText;

  while (remaining.length() > 0 && currentLine < maxLines) {
    int splitIdx = remaining.length();
    while (splitIdx > 0 &&
           tft.textWidth(remaining.substring(0, splitIdx)) > maxTextW) {
      // Cerca lo spazio precedente per non spezzare le parole
      int spaceIdx = remaining.lastIndexOf(' ', splitIdx - 1);
      if (spaceIdx > 0) {
        splitIdx = spaceIdx;
      } else {
        splitIdx--; // Parola singola più lunga della riga
      }
    }

    if (splitIdx == 0) {
      splitIdx = 1; // Fallback di sicurezza
    }

    String lineStr = remaining.substring(0, splitIdx);
    lineStr.trim();
    if (currentLine == maxLines - 1 &&
        remaining.length() > (unsigned int)splitIdx) {
      // Ultima riga disponibile: aggiungi ellissi
      while (lineStr.length() > 0 &&
             tft.textWidth(lineStr + "...") > maxTextW) {
        lineStr.remove(lineStr.length() - 1);
      }
      lineStr += "...";
    }

    tft.drawString(lineStr, popX + 12, cursorY);
    cursorY += 18;
    currentLine++;

    if (currentLine >= maxLines)
      break;
    remaining = remaining.substring(splitIdx);
    remaining.trim();
  }

  // Pulsante Touch "OK" in basso centrato
  const int btnW = 120;
  const int btnH = 26;
  const int btnX = popX + (popW - btnW) / 2;
  const int btnY = popY + popH - btnH - 8;

  tft.fillRoundRect(btnX, btnY, btnW, btnH, 6, cur.borderColor);
  tft.drawRoundRect(btnX, btnY, btnW, btnH, 6, TFT_WHITE);

  tft.setTextColor(TFT_BLACK, cur.borderColor);
  tft.setTextDatum(MC_DATUM);
  if (notifCount > 1) {
    char btnLabel[20];
    snprintf(btnLabel, sizeof(btnLabel), "OK (%d rimaste)", notifCount - 1);
    tft.drawString(btnLabel, btnX + btnW / 2, btnY + btnH / 2);
  } else {
    tft.drawString("OK", btnX + btnW / 2, btnY + btnH / 2);
  }
}

void handleNotificationClick(int x, int y) {
  // Il tocco in qualsiasi punto del pulsante OK o nella parte inferiore del
  // popup conferma la notifica
  const int popX = 14;
  const int popY = 10;
  const int popW = 292;
  const int popH = 150;
  const int btnY = popY + popH - 34;

  if (y >= btnY - 10 && y <= popY + popH + 5) {
    dismissCurrentNotification();
  } else if (x >= popX && x <= popX + popW && y >= popY && y <= popY + popH) {
    // Un tocco generico sul popup funge anche da OK rapido
    dismissCurrentNotification();
  }
}

void updateNotificationLed() {
  if (!notifLedRunning || notifCount <= 0) {
    // Se non vi è pattern attivo e la torcia manuale non è accesa,
    // assicuriamoci che il LED sia spento
    if (!isFlashlightMode && !timerBlink) {
      setExternalLedSafe(false, true);
    }
    return;
  }

  WatchNotification &cur = notifQueue[notifCount - 1];
  uint32_t now = millis();

  // Controllo scadenza durata pattern torcia
  if (cur.durationSec > 0) {
    if (now - notifStartTime >= (uint32_t)(cur.durationSec * 1000UL)) {
      notifLedRunning = false;
      if (!isFlashlightMode && !timerBlink) {
        setExternalLedSafe(false, true);
      }
      return;
    }
  } else {
    // Timeout di sicurezza globale salva-batteria (3 minuti = 180s)
    if (now - notifStartTime >= 180000UL) {
      notifLedRunning = false;
      if (!isFlashlightMode && !timerBlink) {
        setExternalLedSafe(false, true);
      }
      return;
    }
  }

  // Generatore di Pattern Torcia non-bloccante (con micro-rampa anti-inrush)
  switch (cur.ledPattern) {
  case NOTIF_PAT_FAST: {
    // Flash Veloce: 100ms ON, 100ms OFF
    if (now - notifLedLastUpdate >= 100) {
      notifLedLastUpdate = now;
      notifLedStep = (notifLedStep + 1) % 2;
      setExternalLedSafe(notifLedStep == 1, true);
    }
    break;
  }
  case NOTIF_PAT_HEARTBEAT: {
    // Heartbeat (doppio lampo ritmico):
    // Step 0: ON (80ms) -> Step 1: OFF (100ms) -> Step 2: ON (80ms) -> Step 3:
    // OFF (740ms)
    static const uint16_t hbDelays[4] = {80, 100, 80, 740};
    if (now - notifLedLastUpdate >= hbDelays[notifLedStep % 4]) {
      notifLedLastUpdate = now;
      notifLedStep = (notifLedStep + 1) % 4;
      bool ledOn = (notifLedStep == 0 || notifLedStep == 2);
      setExternalLedSafe(ledOn, true);
    }
    break;
  }
  case NOTIF_PAT_BREATHE: {
    // Respiro / Pulso soft: alternanza ON 350ms, OFF 350ms
    if (now - notifLedLastUpdate >= 350) {
      notifLedLastUpdate = now;
      notifLedStep = (notifLedStep + 1) % 2;
      setExternalLedSafe(notifLedStep == 1, true);
    }
    break;
  }
  default: {
    // Default: flash standard 150ms ON / 150ms OFF
    if (now - notifLedLastUpdate >= 150) {
      notifLedLastUpdate = now;
      notifLedStep = (notifLedStep + 1) % 2;
      setExternalLedSafe(notifLedStep == 1, true);
    }
    break;
  }
  }
}

void initBle() {
  static MyServerCallbacks s_bleServerCallbacks;
  static MyCharCallbacks s_bleCharCallbacks;

  if (bleQueue == nullptr) {
    // FASE 35.2: Aumento capacità coda FreeRTOS da 16 a 48 per assorbire i
    // burst di configurazione BLE
    bleQueue = xQueueCreate(48, sizeof(BleCommandPacket));
  }
  if (!s_bleStackInitialized || pServer == nullptr) {
    // FASE 50: Inizializza esplicitamente il controller BT con Modem Sleep
    // (ESP_BT_SLEEP_MODE_1 + MAIN_XTAL) PRIMA di BLEDevice::init() per superare
    // il default CONFIG_BT_CTRL_SLEEP_MODE_EFF=0 del core Arduino 2.0.14.
    s_btModemSleepConfigured = false;
    if (esp_bt_controller_get_status() == ESP_BT_CONTROLLER_STATUS_IDLE) {
      esp_bt_controller_config_t bt_cfg = BT_CONTROLLER_INIT_CONFIG_DEFAULT();
      bt_cfg.sleep_mode = ESP_BT_SLEEP_MODE_1;
      bt_cfg.sleep_clock = ESP_BT_SLEEP_CLOCK_MAIN_XTAL;
      esp_err_t rc = esp_bt_controller_init(&bt_cfg);
      if (rc == ESP_OK) {
        rc = esp_bt_controller_enable(ESP_BT_MODE_BLE);
        if (rc == ESP_OK) {
          s_btModemSleepConfigured = true;
          Serial.println("BLE: Controller avviato con Modem Sleep (MAIN_XTAL)");
        } else {
          Serial.printf(
              "BLE: enable(MODEM_SLEEP) err=0x%x -> fallback default\n",
              (int)rc);
          esp_bt_controller_deinit();
        }
      } else {
        Serial.printf("BLE: init(MODEM_SLEEP) err=0x%x -> fallback default\n",
                      (int)rc);
      }
    }

    BLEDevice::init("SpaceWatch");
    // FASE 50: Riduce la potenza RF TX BLE dal default +9 dBm a 0 dBm
    // (portata ~8-10 m indoor con picchi RF drasticamente ridotti)
    esp_ble_tx_power_set(ESP_BLE_PWR_TYPE_DEFAULT, ESP_PWR_LVL_N0);
    esp_ble_tx_power_set(ESP_BLE_PWR_TYPE_ADV, ESP_PWR_LVL_N0);
    esp_ble_tx_power_set(ESP_BLE_PWR_TYPE_SCAN, ESP_PWR_LVL_N0);

    pServer = BLEDevice::createServer();
    pServer->setCallbacks(&s_bleServerCallbacks);

    BLEService *pService = pServer->createService(BLE_SERVICE_UUID);

    // TX Characteristic: App writes TO this (App -> ESP32)
    // Supporta sia WRITE (con ACK) che WRITE_NR (senza risposta) per massima
    // compatibilità
    pTxCharacteristic = pService->createCharacteristic(
        BLE_CHAR_TX_UUID, BLECharacteristic::PROPERTY_WRITE |
                              BLECharacteristic::PROPERTY_WRITE_NR);
    pTxCharacteristic->setCallbacks(&s_bleCharCallbacks);

    // RX Characteristic: ESP32 notifies ON this (ESP32 -> App)
    pRxCharacteristic = pService->createCharacteristic(
        BLE_CHAR_RX_UUID,
        BLECharacteristic::PROPERTY_READ | BLECharacteristic::PROPERTY_NOTIFY);
    pRxCharacteristic->addDescriptor(new BLE2902());

    pService->start();

    BLEAdvertising *pAdvertising = BLEDevice::getAdvertising();
    if (!s_bleAdvUuidAdded) {
      pAdvertising->addServiceUUID(BLE_SERVICE_UUID);
      s_bleAdvUuidAdded = true;
    }
    pAdvertising->setScanResponse(true);
    pAdvertising->setMinPreferred(0x18); // 24 * 1.25ms = 30ms
    pAdvertising->setMaxPreferred(0x50); // 80 * 1.25ms = 100ms
    pAdvertising->setMinInterval(0x0100);
    pAdvertising->setMaxInterval(0x0190);
    s_bleStackInitialized = true;
  }

  bleEnabled = true;
  lastBleDisconnectTime = millis();
  applyPowerModeBleParams(powerMode);
  Serial.println("BLE Server started, advertising as SpaceWatch (TX 0dBm)");
}

void stopBle(bool fullDeinit) {
  if (bleEnabled || (fullDeinit && s_bleStackInitialized)) {
    BLEAdvertising *pAdv = BLEDevice::getAdvertising();
    if (pAdv) {
      pAdv->stop();
    }
    if (bleDeviceConnected && pServer) {
      pServer->disconnect(pServer->getConnId());
      delay(40);
    }
    if (fullDeinit) {
      esp_bt_sleep_disable();
      BLEDevice::deinit(false);
      pServer = nullptr;
      pTxCharacteristic = nullptr;
      pRxCharacteristic = nullptr;
      s_bleStackInitialized = false;
      s_btModemSleepConfigured = false;
    }
    bleDeviceConnected = false;
    bleOldDeviceConnected = false;
    hasConnectedBda = false;
    bleConnParamsApplied = false;
    bleEnabled = false;
    Serial.printf("BLE Stopped (fullDeinit=%d, bt_ctrl=%d)\n",
                  fullDeinit ? 1 : 0, (int)esp_bt_controller_get_status());
  }
}

// FASE 50: Vero Light Sleep hardware sicuro a batteria (solo quando controller
// BT è completamente IDLE/spento e cavo USB NON inserito). Mantiene GPIO 15
// (PIN_POWER_ON) bloccato HIGH + RTC_PERIPH ON per zero sganci MOSFET Q2/Q3, e
// ripristina gli interrupt FALLING al risveglio per zero INT_WDT.
void enterSafeLightSleep() {
  if (isScreenOn || !screenSleeping)
    return;
  if (bleEnabled ||
      esp_bt_controller_get_status() != ESP_BT_CONTROLLER_STATUS_IDLE)
    return;
  if (isBatteryCharging())
    return;
  if (isFlashlightMode || timerBlink || timerState == T_RUNNING ||
      stopwatchState == S_RUNNING)
    return;

  // Non entrare in sleep se un tasto o il touch sono già attivi
  if (digitalRead(PIN_BUTTON_1) == LOW || digitalRead(PIN_BUTTON_2) == LOW)
    return;
  if (wakeMode != WAKE_BUTTON_ONLY &&
      (touchInterruptTriggered || digitalRead(TOUCH_INT) == LOW)) {
    touchInterruptTriggered = true;
    return;
  }

  latchBatteryPowerPin();
  esp_sleep_pd_config(ESP_PD_DOMAIN_RTC_PERIPH, ESP_PD_OPTION_ON);

  // Disattiva gli ISR edge-triggered prima di passare i pin a wakeup LOW_LEVEL
  detachInterrupt(digitalPinToInterrupt(TOUCH_INT));
  detachInterrupt(digitalPinToInterrupt(PIN_BUTTON_1));
  detachInterrupt(digitalPinToInterrupt(PIN_BUTTON_2));

  esp_sleep_disable_wakeup_source(ESP_SLEEP_WAKEUP_ALL);
  gpio_wakeup_enable((gpio_num_t)PIN_BUTTON_1, GPIO_INTR_LOW_LEVEL);
  gpio_wakeup_enable((gpio_num_t)PIN_BUTTON_2, GPIO_INTR_LOW_LEVEL);
  if (wakeMode != WAKE_BUTTON_ONLY) {
    gpio_wakeup_enable((gpio_num_t)TOUCH_INT, GPIO_INTR_LOW_LEVEL);
  }
  esp_sleep_enable_gpio_wakeup();
  // Risveglio periodico ogni 5 minuti per campionamento OCV reale + check
  // USB/NVS
  esp_sleep_enable_timer_wakeup(300ULL * 1000000ULL);

  int64_t sleepStartUs = esp_timer_get_time();
  esp_err_t sleepErr = esp_light_sleep_start();
  int64_t sleepDurMs = (esp_timer_get_time() - sleepStartUs) / 1000LL;
  if (sleepDurMs > 0) {
    lightSleepTotalMs += (uint32_t)sleepDurMs;
  }
  if (sleepErr == ESP_OK) {
    lightSleepCycles++;
  }

  latchBatteryPowerPin();
  esp_sleep_wakeup_cause_t cause = esp_sleep_get_wakeup_cause();

  // Disabilita i wakeup LOW_LEVEL e ripristina gli interrupt FALLING originali
  gpio_wakeup_disable((gpio_num_t)PIN_BUTTON_1);
  gpio_wakeup_disable((gpio_num_t)PIN_BUTTON_2);
  gpio_wakeup_disable((gpio_num_t)TOUCH_INT);
  esp_sleep_disable_wakeup_source(ESP_SLEEP_WAKEUP_ALL);

  // Se il risveglio è stato da GPIO e nessuno dei 2 tasti fisici è LOW,
  // l'impulso breve (~1ms) del CST816S su TOUCH_INT è già terminato -> segnala
  // risveglio touch!
  if (cause == ESP_SLEEP_WAKEUP_GPIO) {
    if (digitalRead(PIN_BUTTON_1) == HIGH &&
        digitalRead(PIN_BUTTON_2) == HIGH && wakeMode != WAKE_BUTTON_ONLY) {
      touchInterruptTriggered = true;
    }
  }

  attachInterrupt(digitalPinToInterrupt(TOUCH_INT), onTouchISR, FALLING);
  attachInterrupt(digitalPinToInterrupt(PIN_BUTTON_1), onButtonISR, FALLING);
  attachInterrupt(digitalPinToInterrupt(PIN_BUTTON_2), onButtonISR, FALLING);

  // Al risveglio da timer periodico (5 min): campiona la batteria a vero riposo
  // OCV e verifica eventuale inserimento cavo USB + checkpoint NVS
  if (cause == ESP_SLEEP_WAKEUP_TIMER) {
    updateBatteryVoltageCache(true);
    preferences.putUInt("diag_p_up", millis() / 1000);
    if (cachedBatteryVoltage > 0) {
      preferences.putUInt("diag_p_vbat", cachedBatteryVoltage);
    }
    saveValidEpochToNvs(time(nullptr), false);
  }
}

void enterDeepSleepShutdown(const char *diagState, bool initWakeBtn = true) {
  flushHaSlotsNvs(true);
  if (bleEnabled || s_bleStackInitialized) {
    stopBle(true);
  }
  touch.sleep();
  setExternalLedSafe(false, true);
  digitalWrite(PIN_LCD_BL, LOW);
  tft.writecommand(0x10); // ST7789 Sleep In
  delay(80);
  if (initWakeBtn) {
    pinMode(PIN_BUTTON_1, INPUT_PULLUP);
    gpio_pullup_en((gpio_num_t)PIN_BUTTON_1);
    gpio_pulldown_dis((gpio_num_t)PIN_BUTTON_1);
    esp_sleep_enable_ext1_wakeup(1ULL << PIN_BUTTON_1, ESP_EXT1_WAKEUP_ANY_LOW);
  }
  preferences.putString("diag_p_st", diagState);
  esp_deep_sleep_start();
}

void setup() {
  // 1. POWER LATCH HARDWARE IMMEDIATO AL MICROSECONDO ZERO (FASE 49.2)
  // Blocca GPIO 15 (PIN_POWER_ON -> Q1 -> MOSFET Q2/Q3) a livello HIGH senza
  // alcun rimbalzo sul mux RTC_IO prima di qualsiasi altra inizializzazione.
  latchBatteryPowerPin();

  esp_reset_reason_t bootRstReason = esp_reset_reason();
  bool isBrownoutBoot = (bootRstReason == ESP_RST_BROWNOUT);

  // Su riavvio da brownout mantieni inizialmente la CPU a 80 MHz per ridurre il
  // picco di corrente
  setCpuFrequencyMhz(isBrownoutBoot ? 80 : 240);
  Serial.begin(115200);
  Serial.setTxTimeoutMs(20); // 20ms: evita troncamento FIFO 64B su DIAG senza
                             // bloccare il loop a batteria
  initCustomBgPool();

  // Tieni la retroilluminazione SPENTA durante il campionamento ADC iniziale e
  // l'init per evitare cali di tensione all'avvio
  pinMode(PIN_LCD_BL, OUTPUT);
  digitalWrite(PIN_LCD_BL, LOW);
  analogReadResolution(12);
  analogSetPinAttenuation(PIN_BAT_VOLT, ADC_11db);

  if (isBrownoutBoot) {
    // Stabilizzazione alimentatore/cella post-brownout prima di accedere a
    // flash/display/BLE
    for (int i = 0; i < 4; i++) {
      latchBatteryPowerPin();
      delay(300);
    }
    uint32_t preBootV = readRawBatteryVoltage();
    if (preBootV >= 2800 && preBootV < 4180 && preBootV <= 3180) {
      // Namespace NVS mantenuto ("smartclock") per retrocompatibilita' con
      // orologi gia' configurati
      preferences.begin("smartclock", false);
      preferences.putInt("saved_bat_pct", 0);
      preferences.putBool("bat_crit_empty", true);
      preferences.putUInt("diag_p_vbat", preBootV);
      preferences.putString("diag_p_st", "LOW_BAT_BROWNOUT_SLEEP");
      preferences.end();
      pinMode(PIN_BUTTON_1, INPUT_PULLUP);
      gpio_pullup_en((gpio_num_t)PIN_BUTTON_1);
      gpio_pulldown_dis((gpio_num_t)PIN_BUTTON_1);
      esp_sleep_enable_ext1_wakeup(1ULL << PIN_BUTTON_1,
                                   ESP_EXT1_WAKEUP_ANY_LOW);
      esp_deep_sleep_start();
    }
  } else {
    delay(100); // Give power time to stabilize
  }

  // Campiona la tensione reale a vuoto (con backlight ancora LOW) prima di log
  // e cache
  readRawBatteryVoltage();

  // Namespace NVS mantenuto ("smartclock") per retrocompatibilita' con orologi
  // gia' configurati
  preferences.begin("smartclock", false);
  if (isBrownoutBoot && preferences.getUInt("diag_p_vbat", 0) < 3550) {
    preferences.putInt("saved_bat_pct", 0);
    preferences.putBool("bat_crit_empty", true);
  }
  initAndLogDiagnostics(); // FASE 46.1: Registra e logga diagnostica reset

  setCpuFrequencyMhz(240);
  // 2. INIT SCREEN
  tft.init();

  loadLayoutFromNVS();
  loadQSSettings();
  loadHaSlots();

  if (LittleFS.begin(true)) {
    loadCustomBg();
  } else {
    Serial.println("LittleFS Mount Failed");
  }
  isScreenDX = preferences.getBool("screen_dx", false);
  tft.setRotation(isScreenDX ? 3 : 1);
  if (!isBrownoutBoot) {
    digitalWrite(PIN_LCD_BL, HIGH);
    tft.fillScreen(TFT_RED); // Diagnostic flash
    delay(350);
  }
  tft.fillScreen(theme_bg);

  g_smartWatchLoopTask = xTaskGetCurrentTaskHandle();
  lastBleDisconnectTime = millis();
  screenTimeoutMs = preferences.getUInt("timeout", 15000);
  is24HourFormat = preferences.getBool("is24h", true);
  powerMode = preferences.getUChar("pwr_mode", PWR_BALANCED_ECO);
  if (powerMode > 2)
    powerMode = PWR_BALANCED_ECO;
  bleAlwaysOn = (powerMode != PWR_STANDBY_SLEEP);
  wakeMode = preferences.getUChar("wake_mode", WAKE_BOTH);
  if (wakeMode > 2)
    wakeMode = WAKE_BOTH;
  languageIndex = preferences.getInt("lang", 0);
  timezoneIndex = preferences.getInt("tz_idx", 1);
  if (timezoneIndex >= 0) {
    setenv("TZ", availableTimezones[timezoneIndex].tz, 1);
    tzset();
  }

  // Init Default Colors
  customColors.push_back({"Turquoise", tft.color565(0, 255, 209)});
  customColors.push_back({"Gold", tft.color565(255, 199, 0)});
  customColors.push_back({"White", tft.color565(255, 255, 255)});
  customColors.push_back({"Red", tft.color565(199, 35, 54)});
  customColors.push_back({"Dark Grey", tft.color565(38, 38, 38)});
  customColors.push_back({"Coral", tft.color565(255, 90, 72)});

  // Load Custom Colors from NVS
  int numCustom = preferences.getInt("c_count", 0);
  for (int i = 0; i < numCustom; i++) {
    String nKey = "c_n_" + String(i);
    String vKey = "c_v_" + String(i);
    String cName = preferences.getString(nKey.c_str(), "Custom");
    uint16_t cVal = preferences.getUInt(vKey.c_str(), 0xFFFF);
    customColors.push_back({cName, cVal});
  }

  // Load Theme Colors (unified — use c_ keys as primary)
  theme_line = preferences.getUInt("c_line_v2", customColors[0].value);
  theme_bg = preferences.getUInt("c_bg_v2", customColors[4].value);
  theme_text = preferences.getUInt("c_text_v2", customColors[2].value);
  theme_screen_bg = preferences.getUInt("c_sbg_v2", TFT_BLACK);

  // Load block_rad, block_gap, sys_font
  blockRad = preferences.getInt("block_rad", 0);
  blockGap = preferences.getInt("block_gap", 2);
  sysFont = preferences.getInt("sys_font", 0);
  blockAlpha = preferences.getInt("block_alpha", 255);

  tft.fillScreen(theme_bg);
  tft.setTextColor(theme_text, theme_bg);
  tft.setTextSize(1);
  tft.setTextFont(2);
  tft.setCursor(10, 10);
  tft.println("Booting SpaceWatch...");

  // 4. INIT TOUCH
  tft.println("Init Touch...");
  touch.setPins(PIN_TOUCH_RES, PIN_TOUCH_INT);
  Wire.begin(TOUCH_SDA, TOUCH_SCL);
  Wire.setClock(400000); // Imposta I2C Fast-Mode a 400 kHz per polling touch
                         // istantaneo (Fase 13.4)
  Wire.setTimeOut(20);   // Timeout anti-blocco transazioni I2C (20 ms)
  if (!touch.begin(Wire, CST816_SLAVE_ADDRESS, PIN_IIC_SDA, PIN_IIC_SCL)) {
    Serial.println("Failed to find touch chip");
  } else {
    // T-Display-S3 CST816 touch panel, touch button coordinates is 85 , 360
    touch.setCenterButtonCoordinate(85, 360);
    touch.setHomeButtonCallback(handleHomeButton);
    tft.println("Touch OK (816)");
  }
  pinMode(TOUCH_INT, INPUT_PULLUP);
  attachInterrupt(digitalPinToInterrupt(TOUCH_INT), onTouchISR, FALLING);
  pinMode(PIN_BUTTON_1, INPUT_PULLUP); // Boot Btn
  pinMode(PIN_BUTTON_2, INPUT_PULLUP); // Side Btn (Flashlight)
  attachInterrupt(digitalPinToInterrupt(PIN_BUTTON_1), onButtonISR, FALLING);
  attachInterrupt(digitalPinToInterrupt(PIN_BUTTON_2), onButtonISR, FALLING);

  // Inizializza il LED esterno (spento)
  pinMode(PIN_EXTERNAL_LED, OUTPUT);
  digitalWrite(PIN_EXTERNAL_LED, LOW);
  s_externalLedPhysicalState = false;

  // 5. INIT RTC (FASE 49.1: I2C 100kHz + Verifica congruenza + Fallback NVS +
  // Auto-Heal)
  tft.println("Init RTC (10/11)...");
  Wire1.begin(RTC_SDA, RTC_SCL);
  Wire1.setClock(100000); // 100 kHz Standard Mode per massima immunita' al
                          // rumore su DS3231
  Wire1.setTimeOut(
      30); // FASE 46.3: Timeout anti-blocco transazioni I2C RTC (30 ms)
  if (rtc.begin(&Wire1)) {
    rtcFound = true;
    Serial.println("RTC connected on Wire1");
  }
  syncTimeFromRTC(true);

  // BLE starts automatically on boot
  initBle();
  updateBatteryVoltageCache(
      true); // FASE 17.4: Inizializza cache batteria a boot

  lastActivityTime = millis();
  lastWakeTimestamp = millis();

  // Draw initial watchface cleanly from the block grid
  currentPage = PAGE_WATCHFACE;
  currentGridPage = homeGridPage;
  drawBlockGrid(currentGridPage, true);
  // Accendi la retroilluminazione dopo il completamento dell'init BLE e il
  // primo frame (in caso di riavvio post-brownout evita il picco di corrente
  // simultaneo con BLE RF/LittleFS)
  digitalWrite(PIN_LCD_BL, HIGH);
  lastSecond = -1;
  lastMinute = -1;
}

// =============================================================
// BATTERIA - FUNZIONI CORRETTE (FASE 38.1, 38.2 & 39.6)
// =============================================================

// --- CAMPIONAMENTO IN CACHE TENSIONE BATTERIA & PROTEZIONE STACCO BMS ---
uint32_t cachedBatteryVoltage = 0;
uint32_t lastBatterySampleTime = 0;

#define BAT_FILTER_SAMPLES 4
static uint32_t batFilterHistory[BAT_FILTER_SAMPLES] = {0};
static uint8_t batFilterCount = 0;
static uint8_t batFilterIdx = 0;

// Stato per gestione avanzata ricarica USB e Slew-Rate Limiter (FASE 48.7
// - 48.10)
static bool prevUsbConnected = false;
static int displayedBatteryPct = -1;
static uint32_t lastPctStepTime = 0;
static uint8_t lowSpikeCount = 0;
static uint8_t lowBatShutdownCount = 0;

// FASE 48.6: Rileva presenza alimentazione/carica USB (hardware LilyGO: VBUS
// porta VBAT a ~4.78V tramite D3)
bool isBatteryCharging() { return (lastRawBatV >= 4180); }

// Legge la tensione reale della batteria mediando 32 campioni con rigetto
// outlier (FASE 38.2)
uint32_t readRawBatteryVoltage() {
  esp_adc_cal_characteristics_t adc_chars;
  esp_adc_cal_characterize(ADC_UNIT_1, ADC_ATTEN_DB_11, ADC_WIDTH_BIT_12, 1100,
                           &adc_chars);
  uint32_t samples[BAT_ADC_SAMPLES];
  for (int i = 0; i < BAT_ADC_SAMPLES; i++) {
    samples[i] =
        esp_adc_cal_raw_to_voltage(analogRead(PIN_BAT_VOLT), &adc_chars);
    delayMicroseconds(600);
  }

  // Insertion sort per estrarre trimmed mean ed eliminare spike o rumore
  for (int i = 1; i < BAT_ADC_SAMPLES; i++) {
    uint32_t key = samples[i];
    int j = i - 1;
    while (j >= 0 && samples[j] > key) {
      samples[j + 1] = samples[j];
      j--;
    }
    samples[j + 1] = key;
  }

  lastMinBatV = samples[0] * 2;
  lastMaxBatV = samples[BAT_ADC_SAMPLES - 1] * 2;

  // Scarta i 4 campioni inferiori e i 4 superiori (media sui 24 campioni
  // centrali)
  uint32_t sum = 0;
  for (int i = 4; i < BAT_ADC_SAMPLES - 4; i++) {
    sum += samples[i];
  }
  // Il partitore sul T-Display-S3 dimezza la tensione -> moltiplica x2
  uint32_t voltage = (sum / (BAT_ADC_SAMPLES - 8)) * 2;
  lastRawBatV = voltage;
  return voltage;
}

// FASE 50.2: Compensazione dinamica del voltage sag calibrata sperimentalmente
// da doppia misura su hardware reale (sag schermo ON ~120 mV, standby BLE ~20 mV).
uint32_t compensateBatterySag(uint32_t rawV) {
  if (rawV >= 4180 || rawV < 2800) {
    return rawV;
  }
  uint32_t comp = 0;
  if (isFlashlightMode) {
    comp = (isScreenOn && !screenSleeping) ? 180 : 75;
  } else if (isScreenOn && !screenSleeping) {
    comp = 120; // Sag reale misurato con display + backlight AW9364 + CPU 240 MHz + BLE
  } else if (bleEnabled) {
    comp = 20; // Carico leggero standby BLE (~40-60 mA)
  }
  uint32_t res = rawV + comp;
  return (res > 4160) ? 4160 : res;
}

// FASE 48.6, 48.7 & 50: Campionamento a vuoto istantaneo PRIMA di 240 MHz e
// LCD/backlight
void sampleBatteryAtWakeup() {
  uint32_t freshV = readRawBatteryVoltage();
  bool isUsb = (freshV >= 4180);
  if (!prevUsbConnected && isUsb) {
    // Cavo USB inserito a schermo spento: resetta il timer di carica
    lastPctStepTime = millis();
    prevUsbConnected = true;
  } else if (prevUsbConnected && !isUsb) {
    // Il cavo USB e' stato rimosso mentre lo schermo era spento: attendi
    // scarica VBUS e risincronizza subito
    delay(450);
    freshV = readRawBatteryVoltage();
    prevUsbConnected = false;
    lastPctStepTime = millis();
    if (freshV >= 2800 && freshV < 4180) {
      uint32_t compV = compensateBatterySag(freshV);
      cachedBatteryVoltage = compV;
      for (int i = 0; i < BAT_FILTER_SAMPLES; i++) {
        batFilterHistory[i] = compV;
      }
      batFilterCount = BAT_FILTER_SAMPLES;
      displayedBatteryPct = calculateLutPercentage(compV);
      preferences.putInt("saved_bat_pct", displayedBatteryPct);
    }
  }
  if (!isUsb && freshV >= 2800 && freshV <= 4250) {
    uint32_t compV = compensateBatterySag(freshV);
    cachedBatteryVoltage = compV;
    for (int i = 0; i < BAT_FILTER_SAMPLES; i++) {
      batFilterHistory[i] = compV;
    }
    batFilterCount = BAT_FILTER_SAMPLES;
    getBatteryPercentage(cachedBatteryVoltage);
  }
}

// Restituisce istantaneamente il valore in cache (0 ms di latenza UI - 60 fps
// fluidi)
uint32_t getBatteryVoltage() {
  if (cachedBatteryVoltage == 0) {
    updateBatteryVoltageCache(true);
  }
  return cachedBatteryVoltage;
}

// Campionamento asincrono periodico in background con isolamento radio BLE,
// protezione stacco BMS fine carica e Slew-Rate Limiting (FASE 38.2, 39.6
// & 48.6)
void updateBatteryVoltageCache(bool force) {
  uint32_t now = millis();

  if (!force) {
    // 1. Scarta letture acquisite durante o subito dopo burst di trasmissione
    // radio BLE
    if (bleDeviceConnected && (now - lastBleRadioActivityMs < 200)) {
      return;
    }
  }

  if (force || cachedBatteryVoltage == 0 ||
      (now - lastBatterySampleTime >= 5000)) {
    lastBatterySampleTime = now;
    uint32_t rawV = readRawBatteryVoltage();

    if (rawV < 2800) {
      if (cachedBatteryVoltage == 0) {
        cachedBatteryVoltage = 3700;
      }
      return;
    }

    // Rilevamento presenza alimentazione USB (tensione caricatore TP4065 >=
    // 4180 mV)
    bool isUsb = (rawV >= 4180);

    // Gestione Evento Inserimento Cavo USB (FASE 48.8): azzera timer di carica
    // per evitare salti da tempo pregresso!
    if (!prevUsbConnected && isUsb) {
      lastPctStepTime = now;
      prevUsbConnected = true;
      lowBatShutdownCount = 0;
      Serial.println("BAT: Cavo USB inserito! Timer carica azzerato.");
    }

    // Gestione Evento Distacco Cavo USB: attesa assestamento transitorio e
    // lettura della tensione reale stabilizzata (FASE 44.4 & 48.7)
    if (prevUsbConnected && !isUsb) {
      delay(450); // Attesa scarica completa condensatori rail VBUS
      rawV = readRawBatteryVoltage();
      delay(150);
      uint32_t sV = readRawBatteryVoltage();
      if (sV >= 2800 && sV < 4180) {
        rawV = sV; // Plateau reale cella a riposo stabilizzata
      }
      uint32_t compV = compensateBatterySag(rawV);
      lowSpikeCount = 0;
      lowBatShutdownCount = 0;
      for (int i = 0; i < BAT_FILTER_SAMPLES; i++) {
        batFilterHistory[i] = compV;
      }
      cachedBatteryVoltage = compV;
      prevUsbConnected = false;
      lastPctStepTime = now;
      displayedBatteryPct =
          calculateLutPercentage(compV); // Calcolo diretto, mai -1!
      preferences.putInt("saved_bat_pct", displayedBatteryPct);
      preferences.putBool("bat_crit_empty", displayedBatteryPct <= 3);
      Serial.printf(
          "BAT: Cavo USB rimosso stabilizzato! raw=%u mV comp=%u mV (pct=%d)\n",
          rawV, compV, displayedBatteryPct);
      return;
    }
    prevUsbConnected = isUsb;

    // Protezione scarica profonda su batteria (sempre su tensione RAW non
    // compensata per sicurezza HW!)
    if (!isUsb && rawV >= 2800 && rawV <= 3150) {
      lowBatShutdownCount++;
      if (lowBatShutdownCount >= 3) {
        displayedBatteryPct = 0;
        preferences.putInt("saved_bat_pct", 0);
        preferences.putBool("bat_crit_empty", true);
        preferences.putUInt("diag_p_vbat", rawV);
        Serial.printf(
            "BAT: Tensione critica %u mV -> spegnimento protettivo!\n", rawV);
        if (isScreenOn && !screenSleeping) {
          tft.fillScreen(theme_bg);
          tft.setTextSize(2);
          tft.setTextDatum(MC_DATUM);
          tft.setTextColor(theme_text, theme_bg);
          tft.drawString(tr("Batteria scarica!", "Low battery!"),
                         tft.width() / 2, tft.height() / 2);
          delay(600);
        }
        enterDeepSleepShutdown("LOW_BAT_SLEEP", true);
      }
    } else if (rawV > 3220) {
      lowBatShutdownCount = 0;
    }

    uint32_t sampleV = rawV;
    if (isUsb) {
      lowBatShutdownCount = 0;
      // Clamping per visualizzazione percentuale sotto carica (max 4120 mV =
      // 100%)
      if (sampleV > 4120)
        sampleV = 4120;
    } else {
      sampleV = compensateBatterySag(rawV);
    }

    if (force || batFilterCount == 0 || cachedBatteryVoltage == 0) {
      for (int i = 0; i < BAT_FILTER_SAMPLES; i++) {
        batFilterHistory[i] = sampleV;
      }
      batFilterCount = BAT_FILTER_SAMPLES;
      cachedBatteryVoltage = sampleV;
      getBatteryPercentage(cachedBatteryVoltage);
      Serial.printf("BAT_INIT: compV=%u (adc=%u) cached=%u pct=%d usb=%d\n",
                    sampleV, lastRawBatV, cachedBatteryVoltage,
                    displayedBatteryPct, isUsb ? 1 : 0);
      return;
    }

    // Filtro anti-spike per cadute anomale transitorie
    if (sampleV < (cachedBatteryVoltage - 180)) {
      lowSpikeCount++;
      if (lowSpikeCount <= 2) {
        return;
      }
    } else {
      lowSpikeCount = 0;
    }

    // Media mobile circolare a BAT_FILTER_SAMPLES campioni
    batFilterHistory[batFilterIdx] = sampleV;
    batFilterIdx = (batFilterIdx + 1) % BAT_FILTER_SAMPLES;
    uint32_t sum = 0;
    for (int i = 0; i < BAT_FILTER_SAMPLES; i++) {
      sum += batFilterHistory[i];
    }
    cachedBatteryVoltage = sum / BAT_FILTER_SAMPLES;
    getBatteryPercentage(
        cachedBatteryVoltage); // Sincronizza displayedBatteryPct sia a schermo
                               // acceso che spento
    Serial.printf("BAT_UPD: compV=%u (adc=%u) cached=%u pct=%d usb=%d\n",
                  sampleV, lastRawBatV, cachedBatteryVoltage,
                  displayedBatteryPct, isUsb ? 1 : 0);
  }
}

// Converte la tensione a riposo/compensata (mV) in percentuale (LUT OCV reale
// per LiPo 3.7V 1100 mAh - FASE 50)
int calculateLutPercentage(uint32_t voltage) {
  const uint16_t voltTable[] = {4120, 4020, 3930, 3850, 3790, 3740,
                                3690, 3640, 3580, 3500, 3400, 3300};
  const uint8_t percTable[] = {100, 90, 80, 70, 60, 50, 40, 30, 20, 10, 5, 0};
  const int tableLen = 12;

  if (voltage >= voltTable[0])
    return 100;
  if (voltage <= voltTable[tableLen - 1])
    return 0;
  for (int i = 0; i < tableLen - 1; i++) {
    if (voltage >= voltTable[i + 1]) {
      return percTable[i + 1] + (int)((long)(voltage - voltTable[i + 1]) *
                                      (percTable[i] - percTable[i + 1]) /
                                      (voltTable[i] - voltTable[i + 1]));
    }
  }
  return 0;
}

int getBatteryPercentage(uint32_t voltage) {
  int rawPct = calculateLutPercentage(voltage);
  uint32_t now = millis();
  if (displayedBatteryPct < 0) {
    bool isUsb = (lastRawBatV >= 4180);
    if (isUsb) {
      // Boot con cavo USB inserito: ripristina fedelmente il valore persistito
      // (incluso 0%)
      bool critEmpty = preferences.getBool("bat_crit_empty", false);
      int saved = preferences.getInt("saved_bat_pct", -1);
      if (critEmpty) {
        displayedBatteryPct = 0;
      } else if (saved >= 0 && saved <= 100) {
        displayedBatteryPct = saved;
      } else {
        displayedBatteryPct = 50; // Fallback solo se NVS non inizializzato (-1)
      }
    } else {
      displayedBatteryPct = rawPct;
      if (rawPct >= 10) {
        preferences.putBool("bat_crit_empty", false);
      } else if (rawPct <= 3) {
        preferences.putBool("bat_crit_empty", true);
      }
    }
    preferences.putInt("saved_bat_pct", displayedBatteryPct);
    lastPctStepTime = now;
  } else if (rawPct > displayedBatteryPct) {
    bool usbActive = (lastRawBatV >= 4180);
    if (usbActive) {
      // FASE 50.1: Ricarica USB calibrata sul campo su TP4065 (580 mA) + LiPo
      // 1100 mAh: fase CC (0-80%): +1% ogni 72s (~1h36m); fase CV (80-100%):
      // +1% ogni 180s (~1h00m) -> totale ~2h36m
      uint32_t chargeStepMs = (displayedBatteryPct < 80) ? 72000UL : 180000UL;
      uint32_t elapsedMs = now - lastPctStepTime;
      int steps = elapsedMs / chargeStepMs;
      if (steps > 0) {
        displayedBatteryPct += steps;
        if (displayedBatteryPct > 100)
          displayedBatteryPct = 100;
        lastPctStepTime += (uint32_t)steps * chargeStepMs;
        preferences.putInt("saved_bat_pct", displayedBatteryPct);
        if (displayedBatteryPct >= 5) {
          preferences.putBool("bat_crit_empty", false);
        }
      }
    } else if (!isFlashlightMode &&
               ((!isScreenOn || screenSleeping)
                    ? (rawPct >= displayedBatteryPct + 3)
                    : (rawPct >= displayedBatteryPct + 6))) {
      // FASE 48.7 & 50.1: Su batteria, recupero post-carico pesante (es. torcia
      // spenta). Richiede margine +6% a display acceso per evitare falsi
      // rimbalzi verso l'alto.
      if (now - lastPctStepTime >= 45000UL) {
        displayedBatteryPct++;
        if (displayedBatteryPct > rawPct)
          displayedBatteryPct = rawPct;
        lastPctStepTime = now;
        preferences.putInt("saved_bat_pct", displayedBatteryPct);
        if (displayedBatteryPct >= 10) {
          preferences.putBool("bat_crit_empty", false);
        }
      }
    } else {
      // Su batteria a riposo stabilizzata: mantieni il timer al presente
      lastPctStepTime = now;
    }
  } else if (rawPct < displayedBatteryPct) {
    // FASE 50: Slew-rate conservativo in scarica per filtrare sag transitori a
    // schermo acceso pur inseguendo fedelmente il reale scaricamento della
    // cella
    int diff = displayedBatteryPct - rawPct;
    uint32_t stepIntervalMs =
        (diff >= 20) ? 15000UL : ((diff >= 8) ? 35000UL : 60000UL);
    uint32_t elapsedMs = now - lastPctStepTime;
    int allowedSteps = elapsedMs / stepIntervalMs;
    if (allowedSteps > 0) {
      int drop = min(allowedSteps, diff);
      displayedBatteryPct -= drop;
      lastPctStepTime += (uint32_t)drop * stepIntervalMs;
      preferences.putInt("saved_bat_pct", displayedBatteryPct);
      preferences.putUInt("diag_p_vbat", voltage);
      if (displayedBatteryPct <= 3) {
        preferences.putBool("bat_crit_empty", true);
      }
    }
  } else {
    // rawPct == displayedBatteryPct: perfettamente sincronizzato, timer al
    // presente per evitare salti temporali futuri
    lastPctStepTime = now;
  }

  return displayedBatteryPct;
}

// =============================================================
// FINE SEZIONE BATTERIA
// =============================================================

// =============================================================
// BLOCK GRID UI
// =============================================================

void loadLayoutFromNVS() {
  numPages = preferences.getInt("grid_pages", 1);
  if (numPages < 1 || numPages > MAX_PAGES)
    numPages = 1;

  homeGridPage = preferences.getInt("home_page", 0);
  if (homeGridPage >= numPages)
    homeGridPage = 0;

  bool loadedConfig = false;
  size_t expectedSize = sizeof(pages[0].blocks);
  for (int i = 0; i < numPages; i++) {
    String key = "grid_pg_" + String(i);
    size_t len = preferences.getBytesLength(key.c_str());
    if (len == expectedSize) {
      preferences.getBytes(key.c_str(), pages[i].blocks, expectedSize);
      loadedConfig = true;
    } else {
      // Inizializza pagina vuota se non ancora memorizzata in NVS (FASE 23)
      for (int b = 0; b < 9; b++)
        pages[i].blocks[b] = W_EMPTY;
    }
  }

  if (!loadedConfig) {
    numPages = 1;
    for (int i = 0; i < 9; i++)
      pages[0].blocks[i] = W_EMPTY;
    pages[0].blocks[0] = W_DATE;
    pages[0].blocks[1] = W_CLOCK;
    pages[0].blocks[2] = W_BATTERY;
    pages[0].blocks[7] = W_SETTINGS_APP;
    pages[0].blocks[8] = W_APPGRID_APP;
  }
}

void saveLayoutToNVS() {
  preferences.putInt("grid_pages", numPages);
  preferences.putInt("home_page", homeGridPage);
  for (int i = 0; i < numPages; i++) {
    String key = "grid_pg_" + String(i);
    preferences.putBytes(key.c_str(), pages[i].blocks, sizeof(pages[i].blocks));
  }
  // FASE 35.4: Pulizia automatica delle chiavi NVS orfane quando il numero di
  // pagine viene ridotto
  for (int i = numPages; i < MAX_PAGES; i++) {
    String key = "grid_pg_" + String(i);
    preferences.remove(key.c_str());
  }
}

// Helper per il disegno vettoriale delle icone domotica Home Assistant (1..9)
// su TFT_eSprite
void drawHaIconOnSprite(TFT_eSprite &spr, int cx, int cy, uint8_t iconId,
                        uint16_t color) {
  switch (iconId) {
  case 1: // Luce / Lampadina
    spr.drawCircle(cx, cy - 3, 5, color);
    spr.drawLine(cx - 2, cy + 4, cx + 2, cy + 4, color);
    spr.drawLine(cx - 1, cy + 6, cx + 1, cy + 6, color);
    spr.drawPixel(cx, cy - 10, color);
    spr.drawPixel(cx - 8, cy - 3, color);
    spr.drawPixel(cx + 8, cy - 3, color);
    break;
  case 2: // Presa / Interruttore
    spr.drawRoundRect(cx - 7, cy - 7, 14, 14, 3, color);
    spr.fillCircle(cx - 3, cy, 1, color);
    spr.fillCircle(cx + 3, cy, 1, color);
    break;
  case 3: // Tapparella Su / Freccia Su
    spr.drawLine(cx, cy - 6, cx - 6, cy, color);
    spr.drawLine(cx, cy - 6, cx + 6, cy, color);
    spr.drawLine(cx, cy - 6, cx, cy + 6, color);
    spr.drawLine(cx - 7, cy - 8, cx + 7, cy - 8, color);
    break;
  case 4: // Tapparella Giù / Freccia Giù
    spr.drawLine(cx, cy + 6, cx - 6, cy, color);
    spr.drawLine(cx, cy + 6, cx + 6, cy, color);
    spr.drawLine(cx, cy - 6, cx, cy + 6, color);
    spr.drawLine(cx - 7, cy + 8, cx + 7, cy + 8, color);
    break;
  case 5: // Stop / Pausa
    spr.drawRoundRect(cx - 6, cy - 6, 12, 12, 2, color);
    spr.fillRect(cx - 4, cy - 4, 8, 8, color);
    break;
  case 6: // Clima / Termostato
    spr.drawRoundRect(cx - 2, cy - 8, 4, 10, 2, color);
    spr.drawCircle(cx, cy + 4, 4, color);
    spr.fillCircle(cx, cy + 4, 2, color);
    break;
  case 7: // Scena / Stellina
    spr.drawLine(cx, cy - 7, cx, cy + 7, color);
    spr.drawLine(cx - 7, cy, cx + 7, cy, color);
    spr.drawLine(cx - 4, cy - 4, cx + 4, cy + 4, color);
    spr.drawLine(cx - 4, cy + 4, cx + 4, cy - 4, color);
    break;
  case 8: // Lock / Serratura
    spr.drawRoundRect(cx - 5, cy - 1, 10, 8, 2, color);
    spr.drawCircle(cx, cy - 4, 3, color);
    spr.drawPixel(cx, cy + 3, color);
    break;
  case 9: // Ventilatore / Ventola
    spr.drawCircle(cx, cy, 6, color);
    spr.drawLine(cx, cy - 5, cx, cy + 5, color);
    spr.drawLine(cx - 5, cy, cx + 5, cy, color);
    break;
  case 10: // Dimmer / Luminosita
    spr.drawCircle(cx, cy, 4, color);
    spr.drawLine(cx - 7, cy, cx - 5, cy, color);
    spr.drawLine(cx + 5, cy, cx + 7, cy, color);
    spr.drawLine(cx, cy - 7, cx, cy - 5, color);
    spr.drawLine(cx, cy + 5, cx, cy + 7, color);
    break;
  case 11: // Inching / Impulso
    spr.drawRoundRect(cx - 4, cy - 5, 8, 11, 2, color);
    spr.drawCircle(cx, cy - 7, 2, color);
    spr.drawPixel(cx, cy, color);
    break;
  case 12: // Colore LED
    spr.drawCircle(cx, cy, 6, color);
    spr.fillCircle(cx - 2, cy - 2, 1, color);
    spr.fillCircle(cx + 2, cy - 2, 1, color);
    spr.fillCircle(cx, cy + 2, 1, color);
    break;
  default:
    spr.drawCircle(cx, cy, 5, color);
    break;
  }
}

// Helper per il disegno vettoriale delle icone domotica su TFT diretto
// (fallback)
void drawHaIconDirect(int cx, int cy, uint8_t iconId, uint16_t color) {
  switch (iconId) {
  case 1:
    tft.drawCircle(cx, cy - 3, 5, color);
    tft.drawLine(cx - 2, cy + 4, cx + 2, cy + 4, color);
    tft.drawLine(cx - 1, cy + 6, cx + 1, cy + 6, color);
    tft.drawPixel(cx, cy - 10, color);
    tft.drawPixel(cx - 8, cy - 3, color);
    tft.drawPixel(cx + 8, cy - 3, color);
    break;
  case 2:
    tft.drawRoundRect(cx - 7, cy - 7, 14, 14, 3, color);
    tft.fillCircle(cx - 3, cy, 1, color);
    tft.fillCircle(cx + 3, cy, 1, color);
    break;
  case 3:
    tft.drawLine(cx, cy - 6, cx - 6, cy, color);
    tft.drawLine(cx, cy - 6, cx + 6, cy, color);
    tft.drawLine(cx, cy - 6, cx, cy + 6, color);
    tft.drawLine(cx - 7, cy - 8, cx + 7, cy - 8, color);
    break;
  case 4:
    tft.drawLine(cx, cy + 6, cx - 6, cy, color);
    tft.drawLine(cx, cy + 6, cx + 6, cy, color);
    tft.drawLine(cx, cy - 6, cx, cy + 6, color);
    tft.drawLine(cx - 7, cy + 8, cx + 7, cy + 8, color);
    break;
  case 5:
    tft.drawRoundRect(cx - 6, cy - 6, 12, 12, 2, color);
    tft.fillRect(cx - 4, cy - 4, 8, 8, color);
    break;
  case 6:
    tft.drawRoundRect(cx - 2, cy - 8, 4, 10, 2, color);
    tft.drawCircle(cx, cy + 4, 4, color);
    tft.fillCircle(cx, cy + 4, 2, color);
    break;
  case 7:
    tft.drawLine(cx, cy - 7, cx, cy + 7, color);
    tft.drawLine(cx - 7, cy, cx + 7, cy, color);
    tft.drawLine(cx - 4, cy - 4, cx + 4, cy + 4, color);
    tft.drawLine(cx - 4, cy + 4, cx + 4, cy - 4, color);
    break;
  case 8:
    tft.drawRoundRect(cx - 5, cy - 1, 10, 8, 2, color);
    tft.drawCircle(cx, cy - 4, 3, color);
    tft.drawPixel(cx, cy + 3, color);
    break;
  case 9:
    tft.drawCircle(cx, cy, 6, color);
    tft.drawLine(cx, cy - 5, cx, cy + 5, color);
    tft.drawLine(cx - 5, cy, cx + 5, cy, color);
    break;
  case 10:
    tft.drawCircle(cx, cy, 4, color);
    tft.drawLine(cx - 7, cy, cx - 5, cy, color);
    tft.drawLine(cx + 5, cy, cx + 7, cy, color);
    tft.drawLine(cx, cy - 7, cx, cy - 5, color);
    tft.drawLine(cx, cy + 5, cx, cy + 7, color);
    break;
  case 11:
    tft.drawRoundRect(cx - 4, cy - 5, 8, 11, 2, color);
    tft.drawCircle(cx, cy - 7, 2, color);
    tft.drawPixel(cx, cy, color);
    break;
  case 12:
    tft.drawCircle(cx, cy, 6, color);
    tft.fillCircle(cx - 2, cy - 2, 1, color);
    tft.fillCircle(cx + 2, cy - 2, 1, color);
    tft.fillCircle(cx, cy + 2, 1, color);
    break;
  default:
    tft.drawCircle(cx, cy, 5, color);
    break;
  }
}

// =============================================================
// OROLOGIO ANALOGICO RETTANGOLARE 1x2 (FASE 21 & 25.3)
// =============================================================
void drawAnalogClockOnTarget(TFT_eSprite *pSpr, int x, int y, int w, int h) {
  auto dLine = [&](int x0, int y0, int x1, int y1, uint16_t c) {
    if (pSpr)
      pSpr->drawLine(x0, y0, x1, y1, c);
    else
      tft.drawLine(x0, y0, x1, y1, c);
  };
  auto fCircle = [&](int x0, int y0, int r, uint16_t c) {
    if (pSpr)
      pSpr->fillCircle(x0, y0, r, c);
    else
      tft.fillCircle(x0, y0, r, c);
  };

  int cx = pSpr ? w / 2 : x + w / 2;
  int cy = pSpr ? h / 2 : y + h / 2;
  float halfW = w / 2.0f;
  float halfH = h / 2.0f;
  if (halfW < 8 || halfH < 8)
    return;

  // FASE 25.3: Orologio Analogico 1x2 Rettangolare.
  // Nessun cerchio interno: gli indici perimetrali seguono direttamente
  // i bordi del blocco (con inset di 5px per rispettare il raggio di
  // curvatura).
  const float inset = 5.0f;

  for (int a = 0; a < 12; a++) {
    float ang = a * (2.0f * PI / 12.0f) - (PI / 2.0f);
    float c = cosf(ang);
    float s = sinf(ang);
    bool isMajor = (a % 3 == 0); // 12, 3, 6, 9

    float scaleX =
        (fabsf(c) > 0.0001f) ? (halfW - inset) / fabsf(c) : 999999.0f;
    float scaleY =
        (fabsf(s) > 0.0001f) ? (halfH - inset) / fabsf(s) : 999999.0f;
    float tOuter = fminf(scaleX, scaleY);
    float tickLen = isMajor ? 8.0f : 4.5f;
    float tInner = fmaxf(0.0f, tOuter - tickLen);

    int x0 = cx + (int)roundf(c * tInner);
    int y0 = cy + (int)roundf(s * tInner);
    int x1 = cx + (int)roundf(c * tOuter);
    int y1 = cy + (int)roundf(s * tOuter);

    dLine(x0, y0, x1, y1, isMajor ? theme_text : theme_line);
    if (isMajor) {
      int tox = (int)roundf(-s);
      int toy = (int)roundf(c);
      dLine(x0 + tox, y0 + toy, x1 + tox, y1 + toy, theme_text);
    }
  }

  // Lancette orarie proporzionate
  float minDim = fminf(halfW, halfH);

  // Lancetta Ore (spessore 3px, lunghezza ~52%)
  float hourAngle = ((timeInfo.tm_hour % 12) + timeInfo.tm_min / 60.0f +
                     timeInfo.tm_sec / 3600.0f) *
                        (2.0f * PI / 12.0f) -
                    (PI / 2.0f);
  int hourLen = (int)(minDim * 0.52f);
  int hx = cx + (int)roundf(cosf(hourAngle) * hourLen);
  int hy = cy + (int)roundf(sinf(hourAngle) * hourLen);
  float hPerpX = -sinf(hourAngle);
  float hPerpY = cosf(hourAngle);
  int hox = (int)roundf(hPerpX);
  int hoy = (int)roundf(hPerpY);
  dLine(cx + hox, cy + hoy, hx + hox, hy + hoy, theme_text);
  dLine(cx, cy, hx, hy, theme_text);
  dLine(cx - hox, cy - hoy, hx - hox, hy - hoy, theme_text);

  // Lancetta Minuti (spessore 2px, lunghezza ~80%)
  float minAngle =
      (timeInfo.tm_min + timeInfo.tm_sec / 60.0f) * (2.0f * PI / 60.0f) -
      (PI / 2.0f);
  int minLen = (int)(minDim * 0.80f);
  int mx = cx + (int)roundf(cosf(minAngle) * minLen);
  int my = cy + (int)roundf(sinf(minAngle) * minLen);
  float mPerpX = -sinf(minAngle);
  float mPerpY = cosf(minAngle);
  int mox = (int)roundf(mPerpX);
  int moy = (int)roundf(mPerpY);
  dLine(cx, cy, mx, my, theme_text);
  dLine(cx + mox, cy + moy, mx + mox, my + moy, theme_text);

  // Lancetta Secondi (arancione vivo sportivo con bilanciere)
  float secAngle = timeInfo.tm_sec * (2.0f * PI / 60.0f) - (PI / 2.0f);
  int secLen = (int)(minDim * 0.88f);
  int tailLen = (int)(minDim * 0.18f);
  int sx = cx + (int)roundf(cosf(secAngle) * secLen);
  int sy = cy + (int)roundf(sinf(secAngle) * secLen);
  int tx = cx - (int)roundf(cosf(secAngle) * tailLen);
  int ty = cy - (int)roundf(sinf(secAngle) * tailLen);
  uint16_t secColor = 0xFD20; // Arancione brillante
  dLine(tx, ty, sx, sy, secColor);

  // Perno centrale
  fCircle(cx, cy, 3, theme_text);
  fCircle(cx, cy, 1, secColor);
}

// =============================================================
// MODULO METEO 1x2 & OROLOGIO GIGANTE 3x2 (FASE 22 & 25)
// =============================================================

void drawWeatherIconOnTarget(TFT_eSprite *pSpr, int cx, int cy,
                             uint8_t conditionId, uint16_t color) {
  auto dCircle = [&](int x0, int y0, int r, uint16_t c) {
    if (pSpr)
      pSpr->drawCircle(x0, y0, r, c);
    else
      tft.drawCircle(x0, y0, r, c);
  };
  auto fCircle = [&](int x0, int y0, int r, uint16_t c) {
    if (pSpr)
      pSpr->fillCircle(x0, y0, r, c);
    else
      tft.fillCircle(x0, y0, r, c);
  };
  auto dLine = [&](int x0, int y0, int x1, int y1, uint16_t c) {
    if (pSpr)
      pSpr->drawLine(x0, y0, x1, y1, c);
    else
      tft.drawLine(x0, y0, x1, y1, c);
  };

  switch (conditionId) {
  case 1: // Sole / Sereno
    fCircle(cx, cy, 6, TFT_YELLOW);
    for (int i = 0; i < 8; i++) {
      float a = i * (PI / 4.0f);
      int rx1 = cx + (int)roundf(cosf(a) * 8.0f);
      int ry1 = cy + (int)roundf(sinf(a) * 8.0f);
      int rx2 = cx + (int)roundf(cosf(a) * 12.0f);
      int ry2 = cy + (int)roundf(sinf(a) * 12.0f);
      dLine(rx1, ry1, rx2, ry2, TFT_ORANGE);
    }
    break;
  case 2:                                   // Parzialmente Nuvoloso
    fCircle(cx + 4, cy - 4, 5, TFT_YELLOW); // Sole dietro
    fCircle(cx - 4, cy + 2, 5, 0xC618);     // Nuvola grigio chiara
    fCircle(cx + 3, cy + 2, 4, 0xC618);
    fCircle(cx, cy - 1, 5, 0xC618);
    break;
  case 3: // Nuvoloso
    fCircle(cx - 5, cy + 1, 5, 0xBDF7);
    fCircle(cx + 4, cy + 1, 5, 0xBDF7);
    fCircle(cx, cy - 2, 6, 0xBDF7);
    break;
  case 4: // Pioggia
    fCircle(cx - 4, cy - 3, 5, 0x94B2);
    fCircle(cx + 3, cy - 3, 5, 0x94B2);
    fCircle(cx, cy - 5, 5, 0x94B2);
    dLine(cx - 4, cy + 3, cx - 6, cy + 7, TFT_CYAN);
    dLine(cx, cy + 3, cx - 2, cy + 7, TFT_CYAN);
    dLine(cx + 4, cy + 3, cx + 2, cy + 7, TFT_CYAN);
    break;
  case 5: // Temporale
    fCircle(cx - 4, cy - 3, 5, 0x7BEF);
    fCircle(cx + 3, cy - 3, 5, 0x7BEF);
    fCircle(cx, cy - 5, 5, 0x7BEF);
    dLine(cx + 1, cy + 2, cx - 2, cy + 6, TFT_YELLOW);
    dLine(cx - 2, cy + 6, cx + 2, cy + 6, TFT_YELLOW);
    dLine(cx + 2, cy + 6, cx - 1, cy + 10, TFT_YELLOW);
    break;
  case 6: // Neve
    fCircle(cx - 4, cy - 3, 5, 0xBDF7);
    fCircle(cx + 3, cy - 3, 5, 0xBDF7);
    fCircle(cx - 3, cy + 5, 1, TFT_WHITE);
    fCircle(cx + 3, cy + 5, 1, TFT_WHITE);
    fCircle(cx, cy + 8, 1, TFT_WHITE);
    break;
  case 7: // Nebbia
    dLine(cx - 8, cy - 3, cx + 8, cy - 3, 0xAD55);
    dLine(cx - 10, cy, cx + 10, cy, 0xAD55);
    dLine(cx - 7, cy + 3, cx + 7, cy + 3, 0xAD55);
    dLine(cx - 9, cy + 6, cx + 9, cy + 6, 0xAD55);
    break;
  case 8: // Vento
    dLine(cx - 10, cy - 3, cx + 6, cy - 3, TFT_CYAN);
    dCircle(cx + 7, cy - 5, 2, TFT_CYAN);
    dLine(cx - 7, cy + 1, cx + 8, cy + 1, TFT_CYAN);
    dLine(cx - 9, cy + 5, cx + 4, cy + 5, TFT_CYAN);
    dCircle(cx + 5, cy + 7, 2, TFT_CYAN);
    break;
  default:
    fCircle(cx, cy, 6, TFT_YELLOW);
    break;
  }
}

void drawWeatherWidget(TFT_eSprite *pSpr, int x, int y, int w, int h) {
  auto dString = [&](const char *str, int dx, int dy, int font, uint16_t col,
                     uint8_t datum) {
    if (pSpr) {
      pSpr->setTextDatum(datum);
      pSpr->setTextFont(font);
      pSpr->setTextColor(col);
      pSpr->drawString(str, dx, dy);
    } else {
      tft.setTextDatum(datum);
      tft.setTextFont(font);
      tft.setTextColor(col);
      tft.drawString(str, x + dx, y + dy);
    }
  };
  auto dCircle = [&](int cx, int cy, int r, uint16_t c) {
    if (pSpr)
      pSpr->drawCircle(cx, cy, r, c);
    else
      tft.drawCircle(x + cx, y + cy, r, c);
  };

  // Città in alto (Font 1, MC_DATUM a y = 10)
  dString(weatherState.city, w / 2, 10, 1, theme_text, MC_DATUM);

  // Icona meteo centrata (y = 30)
  int iconX = pSpr ? w / 2 : x + w / 2;
  int iconY = pSpr ? 30 : y + 30;
  drawWeatherIconOnTarget(pSpr, iconX, iconY, weatherState.conditionId,
                          theme_line);

  // Temperatura attuale grande (Font 4, MC_DATUM a y = 56)
  char tBuf[16];
  sprintf(tBuf, "%d", weatherState.temp);
  dString(tBuf, w / 2, 56, 4, theme_text, MC_DATUM);

  // Cerchietto dei gradi ° senza caratteri UTF-8 corrotti
  int tLen = pSpr ? pSpr->textWidth(tBuf, 4) : tft.textWidth(tBuf, 4);
  dCircle(w / 2 + tLen / 2 + 4, 48, 2, theme_text);

  // Min / Max a y = 78 (Font 2, MC_DATUM)
  char mmBuf[24];
  sprintf(mmBuf, "%d / %d", weatherState.tempMin, weatherState.tempMax);
  dString(mmBuf, w / 2, 78, 2, TFT_CYAN, MC_DATUM);

  // Condizione testuale in basso a y = 96
  const char *cName = "SERENO";
  if (weatherState.conditionId == 2)
    cName = "P. NUVOLOSO";
  else if (weatherState.conditionId == 3)
    cName = "NUVOLOSO";
  else if (weatherState.conditionId == 4)
    cName = "PIOGGIA";
  else if (weatherState.conditionId == 5)
    cName = "TEMPORALE";
  else if (weatherState.conditionId == 6)
    cName = "NEVE";
  else if (weatherState.conditionId == 7)
    cName = "NEBBIA";
  else if (weatherState.conditionId == 8)
    cName = "VENTO";
  dString(cName, w / 2, 96, 1, 0xCE59, MC_DATUM);
}

void drawDigitalGiantWidget(TFT_eSprite *pSpr, int x, int y, int w, int h) {
  auto dString = [&](const char *str, int dx, int dy, int font, uint16_t col,
                     uint8_t datum) {
    if (pSpr) {
      pSpr->setTextDatum(datum);
      pSpr->setTextFont(font);
      pSpr->setTextColor(col);
      pSpr->drawString(str, dx, dy);
    } else {
      tft.setTextDatum(datum);
      tft.setTextFont(font);
      tft.setTextColor(col);
      tft.drawString(str, x + dx, y + dy);
    }
  };

  // FASE 26: Barra superiore: Data a sinistra, Giorno della settimana a destra
  // (stessa dimensione Font 2)
  char dBuf[20];
  sprintf(dBuf, "%02d/%02d/%04d", timeInfo.tm_mday, timeInfo.tm_mon + 1,
          timeInfo.tm_year + 1900);
  dString(dBuf, 12, 14, 2, theme_text, ML_DATUM);

  const char *dayIT[] = {"DOMENICA", "LUNEDI",  "MARTEDI", "MERCOLEDI",
                         "GIOVEDI",  "VENERDI", "SABATO"};
  const char *dayEN[] = {"SUNDAY",   "MONDAY", "TUESDAY", "WEDNESDAY",
                         "THURSDAY", "FRIDAY", "SATURDAY"};
  const char *dName =
      (languageIndex == 1) ? dayIT[timeInfo.tm_wday] : dayEN[timeInfo.tm_wday];
  dString(dName, w - 12, 14, 2, 0x07FF, MR_DATUM);

  // FASE 26: Orologio Digitale Gigante al centro (HH:MM:SS tutto nello stesso
  // identico Font 7)
  char timeBuf[16];
  sprintf(timeBuf, "%02d:%02d:%02d", timeInfo.tm_hour, timeInfo.tm_min,
          timeInfo.tm_sec);

  int clockFont = 7;
  int tw = pSpr ? pSpr->textWidth(timeBuf, 7) : tft.textWidth(timeBuf, 7);
  if (tw > w - 4) {
    clockFont = 6; // Fallback se larghezza ridotta
  }

  dString(timeBuf, w / 2, h / 2 + 12, clockFont, theme_text, MC_DATUM);
}

// =============================================================
// MODULO WIDGET MODULARI STAMPA 3D (FASE 26 & 32)
// =============================================================

// Widget 3x1 Panoramico: Nome Modello in Stampa + Barra Progresso + Badge
void draw3dModelWidget(TFT_eSprite *pSpr, int x, int y, int w, int h) {
  auto dFreeStr = [&](const char *str, int dx, int dy, const GFXfont *f,
                      uint16_t col, uint8_t datum) {
    if (pSpr) {
      pSpr->setTextDatum(datum);
      pSpr->setFreeFont(f);
      pSpr->setTextColor(col);
      pSpr->drawString(str, dx, dy);
      pSpr->setTextFont(1);
    } else {
      tft.setTextDatum(datum);
      tft.setFreeFont(f);
      tft.setTextColor(col);
      tft.drawString(str, x + dx, y + dy);
      tft.setTextFont(1);
    }
  };
  auto fRoundRect = [&](int rx, int ry, int rw, int rh, int rad, uint16_t col) {
    if (pSpr)
      pSpr->fillRoundRect(rx, ry, rw, rh, rad, col);
    else
      tft.fillRoundRect(x + rx, y + ry, rw, rh, rad, col);
  };
  auto dRoundRect = [&](int rx, int ry, int rw, int rh, int rad, uint16_t col) {
    if (pSpr)
      pSpr->drawRoundRect(rx, ry, rw, rh, rad, col);
    else
      tft.drawRoundRect(x + rx, y + ry, rw, rh, rad, col);
  };

  char pBuf[12];
  sprintf(pBuf, "%d%%", printerState.progress);
  if (pSpr)
    pSpr->setFreeFont(&FreeSansBold9pt7b);
  else
    tft.setFreeFont(&FreeSansBold9pt7b);
  int pW = (pSpr ? pSpr->textWidth(pBuf) : tft.textWidth(pBuf)) + 14;

  char badge[8];
  getPrinterShortBadge(badge, sizeof(badge));
  const char *mName = (printerState.modelName[0] != '\0')
                          ? printerState.modelName
                          : "Bambu Lab 3D";
  char mBuf[48];
  snprintf(mBuf, sizeof(mBuf), "[%s] %s", badge, mName);

  // Tronca il nome modello se rischia di sovrapporsi alla percentuale a destra
  int maxModelW = w - 20 - pW;
  int len = strlen(mBuf);
  while (len > 4 &&
         (pSpr ? pSpr->textWidth(mBuf) : tft.textWidth(mBuf)) > maxModelW) {
    mBuf[len - 1] = '\0';
    len--;
  }
  if (pSpr)
    pSpr->setTextFont(1);
  else
    tft.setTextFont(1);

  int topY = h / 3;
  dFreeStr(mBuf, 10, topY, &FreeSansBold9pt7b, theme_text, ML_DATUM);
  dFreeStr(pBuf, w - 10, topY, &FreeSansBold9pt7b, theme_text, MR_DATUM);

  // Barra di avanzamento orizzontale proporzionata nella metà inferiore
  int barX = 10;
  int barH = 8;
  int barY = h - 16;
  int barW = w - 20;
  dRoundRect(barX, barY, barW, barH, 4, theme_line);
  int fillW = (printerState.progress * (barW - 2)) / 100;
  if (fillW > 0) {
    fRoundRect(barX + 1, barY + 1, fillW, barH - 2, 3, theme_text);
  }
}

// Widget 2x1 Orizzontale: Tempo residuo ETA + Stato stampante + Badge
void draw3dEtaWidget(TFT_eSprite *pSpr, int x, int y, int w, int h) {
  auto dString = [&](const char *str, int dx, int dy, int font, uint16_t col,
                     uint8_t datum) {
    if (pSpr) {
      pSpr->setTextDatum(datum);
      pSpr->setTextFont(font);
      pSpr->setTextColor(col);
      pSpr->drawString(str, dx, dy);
    } else {
      tft.setTextDatum(datum);
      tft.setTextFont(font);
      tft.setTextColor(col);
      tft.drawString(str, x + dx, y + dy);
    }
  };
  auto dFreeStr = [&](const char *str, int dx, int dy, const GFXfont *f,
                      uint16_t col, uint8_t datum) {
    if (pSpr) {
      pSpr->setTextDatum(datum);
      pSpr->setFreeFont(f);
      pSpr->setTextColor(col);
      pSpr->drawString(str, dx, dy);
      pSpr->setTextFont(1);
    } else {
      tft.setTextDatum(datum);
      tft.setFreeFont(f);
      tft.setTextColor(col);
      tft.drawString(str, x + dx, y + dy);
      tft.setTextFont(1);
    }
  };

  char badge[8];
  getPrinterShortBadge(badge, sizeof(badge));
  const char *stText = tr("PRONTA", "READY");
  if (printerState.statusCode == 1) {
    stText = tr("STAMPA", "PRINTING");
  } else if (printerState.statusCode == 2) {
    stText = tr("PAUSA", "PAUSED");
  } else if (printerState.statusCode == 4) {
    stText = tr("ERRORE", "ERROR");
  }

  char stBuf[32];
  snprintf(stBuf, sizeof(stBuf), "[%s] %s", badge, stText);
  dString(stBuf, w / 2, 10, 1, theme_text, MC_DATUM);

  char remBuf[20];
  if (printerState.statusCode == 1 &&
      ((printerState.remainingMinutes <= 5 &&
        (printerState.progress < 5 || printerState.currentLayer == 0)) ||
       printerState.remainingMinutes <= 0)) {
    sprintf(remBuf, tr("In avvio...", "Starting..."));
  } else if (printerState.remainingMinutes >= 60) {
    sprintf(remBuf, "%dh %02dm", printerState.remainingMinutes / 60,
            printerState.remainingMinutes % 60);
  } else if (printerState.remainingMinutes > 0) {
    sprintf(remBuf, "%d min", printerState.remainingMinutes);
  } else if (printerState.statusCode == 1) {
    sprintf(remBuf, tr("Calcolo...", "Calculating..."));
  } else {
    sprintf(remBuf, "--");
  }

  if (pSpr)
    pSpr->setFreeFont(&FreeSansBold12pt7b);
  else
    tft.setFreeFont(&FreeSansBold12pt7b);
  int tw = pSpr ? pSpr->textWidth(remBuf) : tft.textWidth(remBuf);
  if (pSpr)
    pSpr->setTextFont(1);
  else
    tft.setTextFont(1);

  if (tw <= w - 12) {
    dFreeStr(remBuf, w / 2, h / 2 + 7, &FreeSansBold12pt7b, theme_text,
             MC_DATUM);
  } else {
    dFreeStr(remBuf, w / 2, h / 2 + 7, &FreeSansBold9pt7b, theme_text,
             MC_DATUM);
  }
}

// Widget 1x1: Temperature live Nozzle / Bed + Badge
void draw3dTempsWidget(TFT_eSprite *pSpr, int x, int y, int w, int h) {
  auto dString = [&](const char *str, int dx, int dy, int font, uint16_t col,
                     uint8_t datum) {
    if (pSpr) {
      pSpr->setTextDatum(datum);
      pSpr->setTextFont(font);
      pSpr->setTextColor(col);
      pSpr->drawString(str, dx, dy);
    } else {
      tft.setTextDatum(datum);
      tft.setTextFont(font);
      tft.setTextColor(col);
      tft.drawString(str, x + dx, y + dy);
    }
  };
  auto dFreeStr = [&](const char *str, int dx, int dy, const GFXfont *f,
                      uint16_t col, uint8_t datum) {
    if (pSpr) {
      pSpr->setTextDatum(datum);
      pSpr->setFreeFont(f);
      pSpr->setTextColor(col);
      pSpr->drawString(str, dx, dy);
      pSpr->setTextFont(1);
    } else {
      tft.setTextDatum(datum);
      tft.setFreeFont(f);
      tft.setTextColor(col);
      tft.drawString(str, x + dx, y + dy);
      tft.setTextFont(1);
    }
  };

  char badge[8];
  getPrinterShortBadge(badge, sizeof(badge));
  char bBuf0[16];
  snprintf(bBuf0, sizeof(bBuf0), "[%s]", badge);
  dString(bBuf0, w / 2, 8, 1, theme_text, MC_DATUM);

  char nBuf[16];
  sprintf(nBuf, "N: %dC", printerState.nozzleTemp);
  dFreeStr(nBuf, w / 2, 22, &FreeSansBold9pt7b, theme_text, MC_DATUM);

  char bBuf[16];
  sprintf(bBuf, "B: %dC", printerState.bedTemp);
  dFreeStr(bBuf, w / 2, 39, &FreeSansBold9pt7b, theme_text, MC_DATUM);
}

// Widget 1x1: Layer corrente / totale + Badge
void draw3dLayerWidget(TFT_eSprite *pSpr, int x, int y, int w, int h) {
  auto dString = [&](const char *str, int dx, int dy, int font, uint16_t col,
                     uint8_t datum) {
    if (pSpr) {
      pSpr->setTextDatum(datum);
      pSpr->setTextFont(font);
      pSpr->setTextColor(col);
      pSpr->drawString(str, dx, dy);
    } else {
      tft.setTextDatum(datum);
      tft.setTextFont(font);
      tft.setTextColor(col);
      tft.drawString(str, x + dx, y + dy);
    }
  };
  auto dFreeStr = [&](const char *str, int dx, int dy, const GFXfont *f,
                      uint16_t col, uint8_t datum) {
    if (pSpr) {
      pSpr->setTextDatum(datum);
      pSpr->setFreeFont(f);
      pSpr->setTextColor(col);
      pSpr->drawString(str, dx, dy);
      pSpr->setTextFont(1);
    } else {
      tft.setTextDatum(datum);
      tft.setFreeFont(f);
      tft.setTextColor(col);
      tft.drawString(str, x + dx, y + dy);
      tft.setTextFont(1);
    }
  };

  char badge[8];
  getPrinterShortBadge(badge, sizeof(badge));
  char lbBuf[20];
  snprintf(lbBuf, sizeof(lbBuf), "[%s] LAYER", badge);
  dString(lbBuf, w / 2, 10, 1, theme_text, MC_DATUM);

  char lBuf[16];
  if (printerState.totalLayers > 0) {
    sprintf(lBuf, "%d/%d", printerState.currentLayer, printerState.totalLayers);
  } else {
    sprintf(lBuf, "%d", printerState.currentLayer);
  }

  if (pSpr)
    pSpr->setFreeFont(&FreeSansBold12pt7b);
  else
    tft.setFreeFont(&FreeSansBold12pt7b);
  int tw12 = pSpr ? pSpr->textWidth(lBuf) : tft.textWidth(lBuf);
  if (pSpr)
    pSpr->setTextFont(1);
  else
    tft.setTextFont(1);

  if (tw12 <= w - 10) {
    dFreeStr(lBuf, w / 2, h / 2 + 7, &FreeSansBold12pt7b, theme_text, MC_DATUM);
  } else {
    if (pSpr)
      pSpr->setFreeFont(&FreeSansBold9pt7b);
    else
      tft.setFreeFont(&FreeSansBold9pt7b);
    int tw9 = pSpr ? pSpr->textWidth(lBuf) : tft.textWidth(lBuf);
    if (pSpr)
      pSpr->setTextFont(1);
    else
      tft.setTextFont(1);
    if (tw9 <= w - 8) {
      dFreeStr(lBuf, w / 2, h / 2 + 7, &FreeSansBold9pt7b, theme_text,
               MC_DATUM);
    } else {
      dString(lBuf, w / 2, h / 2 + 8, 2, theme_text, MC_DATUM);
    }
  }
}

// FASE 32.2 & 41.3: Widget 1x1 Temperatura AMS
void draw3dAmsTempWidget(TFT_eSprite *pSpr, int x, int y, int w, int h) {
  auto dString = [&](const char *str, int dx, int dy, int font, uint16_t col,
                     uint8_t datum) {
    if (pSpr) {
      pSpr->setTextDatum(datum);
      pSpr->setTextFont(font);
      pSpr->setTextColor(col);
      pSpr->drawString(str, dx, dy);
    } else {
      tft.setTextDatum(datum);
      tft.setTextFont(font);
      tft.setTextColor(col);
      tft.drawString(str, x + dx, y + dy);
    }
  };
  auto dFreeStr = [&](const char *str, int dx, int dy, const GFXfont *f,
                      uint16_t col, uint8_t datum) {
    if (pSpr) {
      pSpr->setTextDatum(datum);
      pSpr->setFreeFont(f);
      pSpr->setTextColor(col);
      pSpr->drawString(str, dx, dy);
      pSpr->setTextFont(1);
    } else {
      tft.setTextDatum(datum);
      tft.setFreeFont(f);
      tft.setTextColor(col);
      tft.drawString(str, x + dx, y + dy);
      tft.setTextFont(1);
    }
  };

  char badge[8];
  getPrinterShortBadge(badge, sizeof(badge));
  char bBuf[24];
  snprintf(bBuf, sizeof(bBuf), "[%s] AMS T", badge);
  dString(bBuf, w / 2, 10, 1, theme_text, MC_DATUM);

  char tBuf[16];
  if (printerState.amsTemp > 0) {
    snprintf(tBuf, sizeof(tBuf), "%d C", printerState.amsTemp);
  } else {
    snprintf(tBuf, sizeof(tBuf), "-- C");
  }
  dFreeStr(tBuf, w / 2, h / 2 + 7, &FreeSansBold12pt7b, theme_text, MC_DATUM);
}

// FASE 32.2, 33.2 & 41.3: Widget 1x1 Umidità AMS (Icona a goccia rossa se >40%,
// spunta verde se <=40%)
void draw3dAmsHumidityWidget(TFT_eSprite *pSpr, int x, int y, int w, int h) {
  auto dString = [&](const char *str, int dx, int dy, int font, uint16_t col,
                     uint8_t datum) {
    if (pSpr) {
      pSpr->setTextDatum(datum);
      pSpr->setTextFont(font);
      pSpr->setTextColor(col);
      pSpr->drawString(str, dx, dy);
    } else {
      tft.setTextDatum(datum);
      tft.setTextFont(font);
      tft.setTextColor(col);
      tft.drawString(str, x + dx, y + dy);
    }
  };
  auto dFreeStr = [&](const char *str, int dx, int dy, const GFXfont *f,
                      uint16_t col, uint8_t datum) {
    if (pSpr) {
      pSpr->setTextDatum(datum);
      pSpr->setFreeFont(f);
      pSpr->setTextColor(col);
      pSpr->drawString(str, dx, dy);
      pSpr->setTextFont(1);
    } else {
      tft.setTextDatum(datum);
      tft.setFreeFont(f);
      tft.setTextColor(col);
      tft.drawString(str, x + dx, y + dy);
      tft.setTextFont(1);
    }
  };

  char badge[8];
  getPrinterShortBadge(badge, sizeof(badge));
  char bBuf[24];
  snprintf(bBuf, sizeof(bBuf), "[%s] AMS RH", badge);
  dString(bBuf, w / 2, 10, 1, theme_text, MC_DATUM);

  char hBuf[16];
  if (printerState.amsHumidity > 0) {
    snprintf(hBuf, sizeof(hBuf), "%d%%", printerState.amsHumidity);
  } else {
    snprintf(hBuf, sizeof(hBuf), "--%%");
  }

  int valY = h / 2 + 7;
  if (printerState.amsHumidity > 0) {
    if (pSpr)
      pSpr->setFreeFont(&FreeSansBold12pt7b);
    else
      tft.setFreeFont(&FreeSansBold12pt7b);
    int tw = pSpr ? pSpr->textWidth(hBuf) : tft.textWidth(hBuf);
    if (pSpr)
      pSpr->setTextFont(1);
    else
      tft.setTextFont(1);

    int textX = (w / 2) - 6;
    dFreeStr(hBuf, textX, valY, &FreeSansBold12pt7b, theme_text, MC_DATUM);

    // Icona goccia rossa (>40%) o spunta verde (<=40%) affiancata dinamicamente
    int icX = textX + (tw / 2) + 8;
    int icY = valY;
    if (printerState.amsHumidity > 40) {
      if (pSpr) {
        pSpr->fillCircle(icX, icY + 2, 3, TFT_RED);
        pSpr->fillTriangle(icX, icY - 5, icX - 3, icY + 1, icX + 3, icY + 1,
                           TFT_RED);
      } else {
        tft.fillCircle(x + icX, y + icY + 2, 3, TFT_RED);
        tft.fillTriangle(x + icX, y + icY - 5, x + icX - 3, y + icY + 1,
                         x + icX + 3, y + icY + 1, TFT_RED);
      }
    } else {
      if (pSpr) {
        pSpr->drawLine(icX - 3, icY, icX - 1, icY + 3, TFT_GREEN);
        pSpr->drawLine(icX - 1, icY + 3, icX + 4, icY - 3, TFT_GREEN);
      } else {
        tft.drawLine(x + icX - 3, y + icY, x + icX - 1, y + icY + 3, TFT_GREEN);
        tft.drawLine(x + icX - 1, y + icY + 3, x + icX + 4, y + icY - 3,
                     TFT_GREEN);
      }
    }
  } else {
    dFreeStr(hBuf, w / 2, valY, &FreeSansBold12pt7b, theme_text, MC_DATUM);
  }
}

// FASE 32.3, 33.4 & 41.3: Widget 1x3 Verticale Tutte le Temperature (NOZZLE,
// BED, CHAMBER, AMS TEMP, AMS HUM)
void draw3dAllTempsVerticalWidget(TFT_eSprite *pSpr, int x, int y, int w,
                                  int h) {
  auto dString = [&](const char *str, int dx, int dy, int font, uint16_t col,
                     uint8_t datum) {
    if (pSpr) {
      pSpr->setTextDatum(datum);
      pSpr->setTextFont(font);
      pSpr->setTextColor(col);
      pSpr->drawString(str, dx, dy);
    } else {
      tft.setTextDatum(datum);
      tft.setTextFont(font);
      tft.setTextColor(col);
      tft.drawString(str, x + dx, y + dy);
    }
  };
  auto dFreeStr = [&](const char *str, int dx, int dy, const GFXfont *f,
                      uint16_t col, uint8_t datum) {
    if (pSpr) {
      pSpr->setTextDatum(datum);
      pSpr->setFreeFont(f);
      pSpr->setTextColor(col);
      pSpr->drawString(str, dx, dy);
      pSpr->setTextFont(1);
    } else {
      tft.setTextDatum(datum);
      tft.setFreeFont(f);
      tft.setTextColor(col);
      tft.drawString(str, x + dx, y + dy);
      tft.setTextFont(1);
    }
  };
  auto dRoundRect = [&](int rx, int ry, int rw, int rh, int rad, uint16_t col) {
    if (pSpr)
      pSpr->drawRoundRect(rx, ry, rw, rh, rad, col);
    else
      tft.drawRoundRect(x + rx, y + ry, rw, rh, rad, col);
  };

  // Badge stampante in alto
  char badge[8];
  getPrinterShortBadge(badge, sizeof(badge));
  char bBuf[24];
  snprintf(bBuf, sizeof(bBuf), "[%s] TEMPS", badge);
  dRoundRect(4, 3, w - 8, 14, 3, theme_line);
  dString(bBuf, w / 2, 10, 1, theme_text, MC_DATUM);

  // 5 Sezioni verticali distribuite uniformemente
  int availH = h - 22;
  int stepY = availH / 5;

  const char *labels[5] = {"NOZZLE", "BED", "CHAMBER", "AMS TEMP", "AMS HUM"};
  char vals[5][16];
  snprintf(vals[0], sizeof(vals[0]), "%d C", printerState.nozzleTemp);
  snprintf(vals[1], sizeof(vals[1]), "%d C", printerState.bedTemp);
  if (printerState.chamberTemp > 0)
    snprintf(vals[2], sizeof(vals[2]), "%d C", printerState.chamberTemp);
  else
    snprintf(vals[2], sizeof(vals[2]), "-- C");
  if (printerState.amsTemp > 0)
    snprintf(vals[3], sizeof(vals[3]), "%d C", printerState.amsTemp);
  else
    snprintf(vals[3], sizeof(vals[3]), "-- C");
  if (printerState.amsHumidity > 0)
    snprintf(vals[4], sizeof(vals[4]), "%d%% RH", printerState.amsHumidity);
  else
    snprintf(vals[4], sizeof(vals[4]), "--%%");

  for (int i = 0; i < 5; i++) {
    int ry = 21 + i * stepY;
    dString(labels[i], w / 2, ry + 3, 1, theme_text, MC_DATUM);
    dFreeStr(vals[i], w / 2, ry + 16, &FreeSansBold9pt7b, theme_text, MC_DATUM);
  }
}

// FASE 33.3 & 41.3: Widget 2x1 Compatto: Nome Modello, Barra Progresso e Stato
void draw3dStatus2x1Widget(TFT_eSprite *pSpr, int x, int y, int w, int h) {
  auto dString = [&](const char *str, int dx, int dy, int font, uint16_t col,
                     uint8_t datum) {
    if (pSpr) {
      pSpr->setTextDatum(datum);
      pSpr->setTextFont(font);
      pSpr->setTextColor(col);
      pSpr->drawString(str, dx, dy);
    } else {
      tft.setTextDatum(datum);
      tft.setTextFont(font);
      tft.setTextColor(col);
      tft.drawString(str, x + dx, y + dy);
    }
  };
  auto dFreeStr = [&](const char *str, int dx, int dy, const GFXfont *f,
                      uint16_t col, uint8_t datum) {
    if (pSpr) {
      pSpr->setTextDatum(datum);
      pSpr->setFreeFont(f);
      pSpr->setTextColor(col);
      pSpr->drawString(str, dx, dy);
      pSpr->setTextFont(1);
    } else {
      tft.setTextDatum(datum);
      tft.setFreeFont(f);
      tft.setTextColor(col);
      tft.drawString(str, x + dx, y + dy);
      tft.setTextFont(1);
    }
  };
  auto fRoundRect = [&](int rx, int ry, int rw, int rh, int rad, uint16_t col) {
    if (pSpr)
      pSpr->fillRoundRect(rx, ry, rw, rh, rad, col);
    else
      tft.fillRoundRect(x + rx, y + ry, rw, rh, rad, col);
  };
  auto dRoundRect = [&](int rx, int ry, int rw, int rh, int rad, uint16_t col) {
    if (pSpr)
      pSpr->drawRoundRect(rx, ry, rw, rh, rad, col);
    else
      tft.drawRoundRect(x + rx, y + ry, rw, rh, rad, col);
  };

  char badge[8];
  getPrinterShortBadge(badge, sizeof(badge));
  const char *mName = (printerState.modelName[0] != '\0')
                          ? printerState.modelName
                          : "Bambu Lab 3D";

  // Status text
  const char *stText = tr("PRONTA", "READY");
  if (printerState.statusCode == 1)
    stText = tr("STAMPA", "PRINTING");
  else if (printerState.statusCode == 2)
    stText = tr("PAUSA", "PAUSED");
  else if (printerState.statusCode == 3)
    stText = tr("FINE", "DONE");
  else if (printerState.statusCode == 4)
    stText = tr("ERRORE", "ERROR");

  int stW = (pSpr ? pSpr->textWidth(stText, 1) : tft.textWidth(stText, 1)) + 10;

  // Riga 1: Badge + Model Name a sinistra (FreeSansBold9pt7b), Status a destra
  char mBuf[40];
  snprintf(mBuf, sizeof(mBuf), "[%s] %s", badge, mName);
  if (pSpr)
    pSpr->setFreeFont(&FreeSansBold9pt7b);
  else
    tft.setFreeFont(&FreeSansBold9pt7b);
  int maxModelW = w - 16 - stW;
  int len = strlen(mBuf);
  while (len > 4 &&
         (pSpr ? pSpr->textWidth(mBuf) : tft.textWidth(mBuf)) > maxModelW) {
    mBuf[len - 1] = '\0';
    len--;
  }
  if (pSpr)
    pSpr->setTextFont(1);
  else
    tft.setTextFont(1);

  int topY = h / 3;
  dFreeStr(mBuf, 8, topY, &FreeSansBold9pt7b, theme_text, ML_DATUM);
  dString(stText, w - 8, topY, 1, theme_text, MR_DATUM);

  // Riga 2: Barra di avanzamento orizzontale e percentuale
  char pBuf[10];
  sprintf(pBuf, "%d%%", printerState.progress);
  if (pSpr)
    pSpr->setFreeFont(&FreeSansBold9pt7b);
  else
    tft.setFreeFont(&FreeSansBold9pt7b);
  int pWidth = (pSpr ? pSpr->textWidth(pBuf) : tft.textWidth(pBuf)) + 8;
  if (pSpr)
    pSpr->setTextFont(1);
  else
    tft.setTextFont(1);

  int botY = h - 14;
  dFreeStr(pBuf, w - 8, botY - 1, &FreeSansBold9pt7b, theme_text, MR_DATUM);

  int barX = 8;
  int barW = w - 16 - pWidth;
  int barH = 8;
  int barY = botY - (barH / 2);
  dRoundRect(barX, barY, barW, barH, 3, theme_line);
  int fillW = (printerState.progress * (barW - 2)) / 100;
  if (fillW > 0) {
    fRoundRect(barX + 1, barY + 1, fillW, barH - 2, 2, theme_text);
  }
}

// Helper per disegnare l'icona del fulmine di ricarica (su Sprite o
// direttamente su TFT)
void drawChargingBolt(TFT_eSprite *pSpr, int cx, int cy, uint16_t color,
                      bool large = false) {
  auto fTri = [&](int x0, int y0, int x1, int y1, int x2, int y2, uint16_t c) {
    if (pSpr)
      pSpr->fillTriangle(x0, y0, x1, y1, x2, y2, c);
    else
      tft.fillTriangle(x0, y0, x1, y1, x2, y2, c);
  };
  if (large) {
    // Fulmine ~10x16 px centrato in (cx, cy) per W_BATTERY_PCT
    fTri(cx + 2, cy - 8, cx - 5, cy + 1, cx + 1, cy + 1, color);
    fTri(cx - 1, cy - 1, cx + 5, cy - 1, cx - 2, cy + 8, color);
  } else {
    // Fulmine ~8x12 px centrato in (cx, cy) per W_BATTERY standard
    fTri(cx + 2, cy - 6, cx - 4, cy + 1, cx + 1, cy + 1, color);
    fTri(cx - 1, cy - 1, cx + 4, cy - 1, cx - 2, cy + 6, color);
  }
}

void drawWidgetInBlock(int x, int y, int w, int h, int packed) {
  WidgetType type = (WidgetType)getBlockType(packed);
  int fontOverride = getBlockFont(packed);
  int useFont = fontOverride > 0 ? fontOverride : (sysFont > 0 ? sysFont : 0);

  // Use sprite to avoid flicker
  TFT_eSprite spr = TFT_eSprite(&tft);
  spr.setColorDepth(16);
  if (spr.createSprite(w, h)) {
    for (int sy = 0; sy < h; sy++) {
      for (int sx = 0; sx < w; sx++) {
        bool inside = false;
        if (blockRad > 0) {
          int r = blockRad;
          if (sx >= r && sx < w - r)
            inside = true;
          else if (sy >= r && sy < h - r)
            inside = true;
          else {
            int cx = (sx < r) ? r : (w - r - 1);
            int cy = (sy < r) ? r : (h - r - 1);
            int dx = sx - cx;
            int dy = sy - cy;
            if ((dx * dx + dy * dy) <= (r * r))
              inside = true;
          }
        } else {
          inside = true;
        }

        uint16_t bg =
            customBg ? customBg[(y + sy) * 320 + (x + sx)] : theme_screen_bg;
        if (inside) {
          uint16_t blended =
              (blockAlpha == 255)
                  ? theme_bg
                  : ((blockAlpha == 0)
                         ? bg
                         : tft.alphaBlend(blockAlpha, theme_bg, bg));
          spr.drawPixel(sx, sy, blended);
        } else {
          spr.drawPixel(sx, sy, bg);
        }
      }
    }

    if (blockRad > 0) {
      spr.drawRoundRect(0, 0, w, h, blockRad, theme_line);
    } else {
      spr.drawRect(0, 0, w, h, theme_line);
    }

    spr.setTextColor(theme_text);
    spr.setTextDatum(MC_DATUM);

    if (type >= W_HA_BASE && type <= W_HA_MAX) {
      // WIDGET DOMOTICA HOME ASSISTANT (Slot 0..44) - FASE 41.2
      int slot = type - W_HA_BASE;
      uint8_t aH = haSlots[slot].alignH; // 0=Centro, 1=Sinistra, 2=Destra
      uint8_t aV = haSlots[slot].alignV; // 0=Centro, 1=In alto, 2=In basso
      const char *lbl = haSlots[slot].label;

      if (w > 140) {
        // Layout orizzontale panoramico (2x1, 3x1)
        bool usedFreeFont = false;
        int tw = 0;
        if (useFont > 0) {
          spr.setTextFont(useFont);
          tw = spr.textWidth(lbl);
        } else {
          spr.setFreeFont(&FreeSansBold12pt7b);
          tw = spr.textWidth(lbl);
          if (26 + tw > w - 20) {
            spr.setFreeFont(&FreeSansBold9pt7b);
            tw = spr.textWidth(lbl);
            if (26 + tw > w - 16) {
              spr.setTextFont(2);
              tw = spr.textWidth(lbl);
            } else {
              usedFreeFont = true;
            }
          } else {
            usedFreeFont = true;
          }
        }
        int cw = 26 + tw; // Icona (~18) + Spazio (8) + Testo

        int iconX;
        int textX;
        if (aH == 1) { // Sinistra
          iconX = 20;
          textX = iconX + 17;
          spr.setTextDatum(ML_DATUM);
        } else if (aH == 2) { // Destra
          int startX = max(12, w - cw - 12);
          iconX = startX + 9;
          textX = iconX + 17;
          spr.setTextDatum(ML_DATUM);
        } else { // Centro
          int startX = max(12, (w - cw) / 2);
          iconX = startX + 9;
          textX = iconX + 17;
          spr.setTextDatum(ML_DATUM);
        }

        int iconY;
        if (aV == 1) { // In alto
          iconY = h / 3;
        } else if (aV == 2) { // In basso
          iconY = (h * 2) / 3;
        } else { // Centro
          iconY = h / 2;
        }
        int textY = usedFreeFont ? (iconY - 1) : (iconY + 1);

        drawHaIconOnSprite(spr, iconX, iconY, haSlots[slot].iconId, theme_line);
        spr.setTextColor(theme_text);
        spr.drawString(lbl, textX, textY);
        if (usedFreeFont)
          spr.setTextFont(1);
      } else {
        // Layout compatto verticale (1x1, 1x2)
        int iconX;
        int textX;
        uint8_t datum = MC_DATUM;
        if (aH == 1) { // Sinistra
          iconX = 18;
          textX = 8;
          datum = ML_DATUM;
        } else if (aH == 2) { // Destra
          iconX = w - 18;
          textX = w - 8;
          datum = MR_DATUM;
        } else { // Centro
          iconX = w / 2;
          textX = w / 2;
          datum = MC_DATUM;
        }

        int iconY;
        int textY;
        if (h > 80) { // Blocco alto 1x2
          if (aV == 1) {
            iconY = 18;
            textY = 42;
          } else if (aV == 2) {
            textY = h - 14;
            iconY = textY - 24;
          } else {
            iconY = h / 2 - 12;
            textY = h / 2 + 12;
          }
        } else { // Blocco 1x1 (~52 px di altezza)
          if (aV == 1) {
            iconY = 14;
            textY = 36;
          } else if (aV == 2) {
            textY = h - 11;
            iconY = textY - 21;
          } else {
            iconY = 16;
            textY = 38;
          }
        }

        drawHaIconOnSprite(spr, iconX, iconY, haSlots[slot].iconId, theme_line);
        spr.setTextDatum(datum);
        spr.setTextColor(theme_text);
        if (useFont > 0) {
          spr.setTextFont(useFont);
          spr.drawString(lbl, textX, textY + 1);
        } else {
          spr.setFreeFont(&FreeSansBold9pt7b);
          if (spr.textWidth(lbl) <= w - 10) {
            spr.drawString(lbl, textX, textY - 1);
            spr.setTextFont(1);
          } else {
            spr.setTextFont(2);
            if (spr.textWidth(lbl) <= w - 6) {
              spr.drawString(lbl, textX, textY + 1);
            } else {
              // Troncamento pulito su Font 2 se la stringa è molto lunga
              char tLbl[24];
              strncpy(tLbl, lbl, sizeof(tLbl) - 1);
              tLbl[sizeof(tLbl) - 1] = '\0';
              int l = strlen(tLbl);
              while (l > 3 && spr.textWidth(tLbl) > w - 8) {
                tLbl[l - 1] = '\0';
                l--;
              }
              spr.drawString(tLbl, textX, textY + 1);
            }
          }
        }
      }
    } else if (type == W_CLOCK) {
      spr.setTextFont(useFont > 0 ? useFont : 4);
      char buf[15];
      sprintf(buf, "%02d:%02d", timeInfo.tm_hour, timeInfo.tm_min);
      spr.drawString(buf, w / 2, h / 2 + 2);
    } else if (type == W_CLOCK_LONG) {
      char buf[15];
      sprintf(buf, "%02d:%02d:%02d", timeInfo.tm_hour, timeInfo.tm_min,
              timeInfo.tm_sec);
      if (useFont > 0) {
        spr.setTextFont(useFont);
        spr.drawString(buf, w / 2, h / 2 + (useFont == 4 ? 2 : 1));
      } else {
        spr.setFreeFont(&FreeSansBold18pt7b);
        spr.drawString(buf, w / 2, h / 2 - 1);
        spr.setTextFont(1);
      }
    } else if (type == W_DATE) {
      int f = useFont > 0 ? useFont : 4;
      spr.setTextFont(f);
      char buf[15];
      sprintf(buf, "%02d/%02d", timeInfo.tm_mday, timeInfo.tm_mon + 1);
      spr.drawString(buf, w / 2, h / 2 + (f == 4 ? 2 : 1));
    } else if (type == W_BATTERY) {
      uint32_t voltage = getBatteryVoltage();
      int percentage = getBatteryPercentage(voltage);
      bool charging = isBatteryCharging();

      int barW = (w * 6) / 10;
      int barH = 10;
      int barX = (w - barW) / 2;
      int barY = 11;

      uint16_t bColor = TFT_GREEN;
      if (percentage <= 20)
        bColor = TFT_RED;
      else if (percentage <= 50)
        bColor = TFT_ORANGE;

      int r = barH / 2;
      spr.drawRoundRect(barX, barY, barW, barH, r, theme_line);
      int fillW = (percentage * (barW - 2)) / 100;
      if (fillW > 0) {
        int innerR = (barH - 2) / 2;
        if (fillW < innerR * 2)
          innerR = max(1, fillW / 2);
        spr.fillRoundRect(barX + 1, barY + 1, fillW, barH - 2, innerR, bColor);
      }

      spr.setTextFont(useFont > 0 ? useFont : 2);
      char buf[15];
      sprintf(buf, "%d%%", percentage);
      int textY = h / 2 + 10;
      if (charging) {
        int tw = spr.textWidth(buf);
        int textX = (w / 2) - 6;
        spr.drawString(buf, textX, textY);
        int boltX = textX + (tw / 2) + 7;
        drawChargingBolt(&spr, boltX, textY, TFT_YELLOW, false);
      } else {
        spr.drawString(buf, w / 2, textY);
      }
    } else if (type == W_BATTERY_BAR) {
      uint32_t voltage = getBatteryVoltage();
      int percentage = getBatteryPercentage(voltage);

      int barW = (w * 76) / 100;
      int barH = 16;
      int barX = (w - barW) / 2;
      int barY = (h - barH) / 2;

      uint16_t bColor = TFT_GREEN;
      if (percentage <= 20)
        bColor = TFT_RED;
      else if (percentage <= 50)
        bColor = TFT_ORANGE;

      int r = barH / 2;
      spr.drawRoundRect(barX, barY, barW, barH, r, theme_line);
      int fillW = (percentage * (barW - 4)) / 100;
      if (fillW > 0) {
        int innerR = (barH - 4) / 2;
        if (fillW < innerR * 2)
          innerR = max(1, fillW / 2);
        spr.fillRoundRect(barX + 2, barY + 2, fillW, barH - 4, innerR, bColor);
      }
    } else if (type == W_BATTERY_PCT) {
      uint32_t voltage = getBatteryVoltage();
      int percentage = getBatteryPercentage(voltage);
      bool charging = isBatteryCharging();

      int f = useFont > 0 ? useFont : 4;
      spr.setTextFont(f);
      char buf[15];
      sprintf(buf, "%d%%", percentage);
      int textY = h / 2 + (f == 4 ? 2 : 1);
      if (charging) {
        int tw = spr.textWidth(buf);
        int textX = (w / 2) - 7;
        spr.drawString(buf, textX, textY);
        int boltX = textX + (tw / 2) + 8;
        drawChargingBolt(&spr, boltX, h / 2, TFT_YELLOW, true);
      } else {
        spr.drawString(buf, w / 2, textY);
      }
    } else if (type == W_SETTINGS_APP) {
      spr.setTextFont(useFont > 0 ? useFont : 2);
      spr.drawString(tr("Impostazioni", "Settings"), w / 2, h / 2 + 1);
    } else if (type == W_APPGRID_APP) {
      spr.setTextFont(useFont > 0 ? useFont : 2);
      spr.drawString("App", w / 2, h / 2 + 1);
    } else if (type == W_STATS) {
      spr.setTextFont(useFont > 0 ? useFont : 2);
      spr.drawString(tr("Statistiche", "Stats"), w / 2, h / 2 + 1);
    } else if (type == W_CALC) {
      spr.setTextFont(useFont > 0 ? useFont : 2);
      spr.drawString(tr("Calcolatrice", "Calculator"), w / 2, h / 2 + 1);
    } else if (type == W_TIMER_APP) {
      spr.setTextFont(useFont > 0 ? useFont : 2);
      spr.drawString("Timer", w / 2, h / 2 + 1);
    } else if (type == W_STOPWATCH_APP) {
      spr.setTextFont(useFont > 0 ? useFont : 2);
      spr.drawString(tr("Crono", "Stopwatch"), w / 2, h / 2 + 1);
    } else if (type == W_DAY_LONG) {
      const char *dayEN[] = {"SUNDAY",   "MONDAY", "TUESDAY", "WEDNESDAY",
                             "THURSDAY", "FRIDAY", "SATURDAY"};
      const char *dayIT[] = {"DOMENICA", "LUNEDI",  "MARTEDI", "MERCOLEDI",
                             "GIOVEDI",  "VENERDI", "SABATO"};
      const char *dayName = (languageIndex == 1) ? dayIT[timeInfo.tm_wday]
                                                 : dayEN[timeInfo.tm_wday];
      if (useFont > 0) {
        spr.setTextFont(useFont);
        if (spr.textWidth(dayName) > w - 12 && useFont == 4) {
          spr.setFreeFont(&FreeSansBold12pt7b);
          spr.drawString(dayName, w / 2, h / 2 - 1);
          spr.setTextFont(1);
        } else {
          spr.drawString(dayName, w / 2, h / 2 + (useFont == 4 ? 2 : 1));
        }
      } else {
        spr.setFreeFont(&FreeSansBold12pt7b);
        if (spr.textWidth(dayName) > w - 12) {
          spr.setTextFont(2);
          spr.drawString(dayName, w / 2, h / 2 + 1);
        } else {
          spr.drawString(dayName, w / 2, h / 2 - 1);
          spr.setTextFont(1);
        }
      }
    } else if (type == W_YEAR) {
      char buf[15];
      sprintf(buf, "%04d", timeInfo.tm_year + 1900);
      if (useFont > 0) {
        spr.setTextFont(useFont);
        spr.drawString(buf, w / 2, h / 2 + (useFont == 4 ? 2 : 1));
      } else {
        spr.setFreeFont(&FreeSansBold18pt7b);
        spr.drawString(buf, w / 2, h / 2 - 1);
        spr.setTextFont(1);
      }
    } else if (type == W_ANALOG_1X2 || type == W_ANALOG_2X2) {
      drawAnalogClockOnTarget(&spr, 0, 0, w, h);
    } else if (type == W_WEATHER_1X2) {
      drawWeatherWidget(&spr, 0, 0, w, h);
    } else if (type == W_DIGITAL_3X2) {
      drawDigitalGiantWidget(&spr, 0, 0, w, h);
    } else if (type == W_3D_MODEL_3X1) {
      draw3dModelWidget(&spr, 0, 0, w, h);
    } else if (type == W_3D_ETA_2X1) {
      draw3dEtaWidget(&spr, 0, 0, w, h);
    } else if (type == W_3D_TEMPS_1X1) {
      draw3dTempsWidget(&spr, 0, 0, w, h);
    } else if (type == W_3D_LAYER_1X1) {
      draw3dLayerWidget(&spr, 0, 0, w, h);
    } else if (type == W_3D_AMS_TEMP) {
      draw3dAmsTempWidget(&spr, 0, 0, w, h);
    } else if (type == W_3D_AMS_HUMIDITY) {
      draw3dAmsHumidityWidget(&spr, 0, 0, w, h);
    } else if (type == W_3D_ALL_TEMPS_V) {
      draw3dAllTempsVerticalWidget(&spr, 0, 0, w, h);
    } else if (type == W_3D_STATUS_2X1) {
      draw3dStatus2x1Widget(&spr, 0, 0, w, h);
    } else if (type == W_3D_PRINTER_FULL || type == W_3D_PRINTER_CLOUD) {
      spr.setTextFont(useFont > 0 ? useFont : 2);
      spr.drawString(type == W_3D_PRINTER_CLOUD ? "3D Cloud" : "3D Print",
                     w / 2, h / 2);
    }

    spr.pushSprite(x, y);
    spr.deleteSprite();
  } else {
    // Fallback a scanline con supporto trasparenza sfondo (customBg +
    // blockAlpha)
    drawAlphaRoundRect(x, y, w, h, blockRad, theme_bg, blockAlpha);
    if (blockRad > 0) {
      tft.drawRoundRect(x, y, w, h, blockRad, theme_line);
    } else {
      tft.drawRect(x, y, w, h, theme_line);
    }
    tft.setTextColor(theme_text);
    tft.setTextDatum(MC_DATUM);

    if (type >= W_HA_BASE && type <= W_HA_MAX) {
      // WIDGET DOMOTICA HOME ASSISTANT (Fallback) - FASE 41.2
      int slot = type - W_HA_BASE;
      uint8_t aH = haSlots[slot].alignH; // 0=Centro, 1=Sinistra, 2=Destra
      uint8_t aV = haSlots[slot].alignV; // 0=Centro, 1=In alto, 2=In basso
      const char *lbl = haSlots[slot].label;

      if (w > 140) {
        // Layout orizzontale panoramico (2x1, 3x1)
        bool usedFreeFont = false;
        int tw = 0;
        if (useFont > 0) {
          tft.setTextFont(useFont);
          tw = tft.textWidth(lbl);
        } else {
          tft.setFreeFont(&FreeSansBold12pt7b);
          tw = tft.textWidth(lbl);
          if (26 + tw > w - 20) {
            tft.setFreeFont(&FreeSansBold9pt7b);
            tw = tft.textWidth(lbl);
            if (26 + tw > w - 16) {
              tft.setTextFont(2);
              tw = tft.textWidth(lbl);
            } else {
              usedFreeFont = true;
            }
          } else {
            usedFreeFont = true;
          }
        }
        int cw = 26 + tw;

        int iconX;
        int textX;
        if (aH == 1) { // Sinistra
          iconX = x + 20;
          textX = iconX + 17;
          tft.setTextDatum(ML_DATUM);
        } else if (aH == 2) { // Destra
          int startX = max(12, w - cw - 12);
          iconX = x + startX + 9;
          textX = iconX + 17;
          tft.setTextDatum(ML_DATUM);
        } else { // Centro
          int startX = max(12, (w - cw) / 2);
          iconX = x + startX + 9;
          textX = iconX + 17;
          tft.setTextDatum(ML_DATUM);
        }

        int iconY;
        if (aV == 1) { // In alto
          iconY = y + h / 3;
        } else if (aV == 2) { // In basso
          iconY = y + (h * 2) / 3;
        } else { // Centro
          iconY = y + h / 2;
        }
        int textY = usedFreeFont ? (iconY - 1) : (iconY + 1);

        drawHaIconDirect(iconX, iconY, haSlots[slot].iconId, theme_line);
        tft.setTextColor(theme_text);
        tft.drawString(lbl, textX, textY);
        if (usedFreeFont)
          tft.setTextFont(1);
      } else {
        // Layout compatto verticale (1x1, 1x2)
        int iconX;
        int textX;
        uint8_t datum = MC_DATUM;
        if (aH == 1) { // Sinistra
          iconX = x + 18;
          textX = x + 8;
          datum = ML_DATUM;
        } else if (aH == 2) { // Destra
          iconX = x + w - 18;
          textX = x + w - 8;
          datum = MR_DATUM;
        } else { // Centro
          iconX = x + w / 2;
          textX = x + w / 2;
          datum = MC_DATUM;
        }

        int iconY;
        int textY;
        if (h > 80) { // Blocco 1x2
          if (aV == 1) {
            iconY = y + 18;
            textY = y + 42;
          } else if (aV == 2) {
            textY = y + h - 14;
            iconY = textY - 24;
          } else {
            iconY = y + h / 2 - 12;
            textY = y + h / 2 + 12;
          }
        } else { // Blocco 1x1
          if (aV == 1) {
            iconY = y + 14;
            textY = y + 36;
          } else if (aV == 2) {
            textY = y + h - 11;
            iconY = textY - 21;
          } else {
            iconY = y + 16;
            textY = y + 38;
          }
        }

        drawHaIconDirect(iconX, iconY, haSlots[slot].iconId, theme_line);
        tft.setTextDatum(datum);
        tft.setTextColor(theme_text);
        if (useFont > 0) {
          tft.setTextFont(useFont);
          tft.drawString(lbl, textX, textY + 1);
        } else {
          tft.setFreeFont(&FreeSansBold9pt7b);
          if (tft.textWidth(lbl) <= w - 10) {
            tft.drawString(lbl, textX, textY - 1);
            tft.setTextFont(1);
          } else {
            tft.setTextFont(2);
            if (tft.textWidth(lbl) <= w - 6) {
              tft.drawString(lbl, textX, textY + 1);
            } else {
              char tLbl[24];
              strncpy(tLbl, lbl, sizeof(tLbl) - 1);
              tLbl[sizeof(tLbl) - 1] = '\0';
              int l = strlen(tLbl);
              while (l > 3 && tft.textWidth(tLbl) > w - 8) {
                tLbl[l - 1] = '\0';
                l--;
              }
              tft.drawString(tLbl, textX, textY + 1);
            }
          }
        }
      }
    } else if (type == W_CLOCK) {
      tft.setTextFont(useFont > 0 ? useFont : 4);
      char buf[15];
      sprintf(buf, "%02d:%02d", timeInfo.tm_hour, timeInfo.tm_min);
      tft.drawString(buf, x + w / 2, y + h / 2 + 2);
    } else if (type == W_CLOCK_LONG) {
      char buf[15];
      sprintf(buf, "%02d:%02d:%02d", timeInfo.tm_hour, timeInfo.tm_min,
              timeInfo.tm_sec);
      if (useFont > 0) {
        tft.setTextFont(useFont);
        tft.drawString(buf, x + w / 2, y + h / 2 + (useFont == 4 ? 2 : 1));
      } else {
        tft.setFreeFont(&FreeSansBold18pt7b);
        tft.drawString(buf, x + w / 2, y + h / 2 - 1);
        tft.setTextFont(1);
      }
    } else if (type == W_DATE) {
      int f = useFont > 0 ? useFont : 4;
      tft.setTextFont(f);
      char buf[15];
      sprintf(buf, "%02d/%02d", timeInfo.tm_mday, timeInfo.tm_mon + 1);
      tft.drawString(buf, x + w / 2, y + h / 2 + (f == 4 ? 2 : 1));
    } else if (type == W_BATTERY) {
      uint32_t voltage = getBatteryVoltage();
      int percentage = getBatteryPercentage(voltage);
      bool charging = isBatteryCharging();

      int barW = (w * 6) / 10;
      int barH = 10;
      int barX = x + (w - barW) / 2;
      int barY = y + 11;

      uint16_t bColor = TFT_GREEN;
      if (percentage <= 20)
        bColor = TFT_RED;
      else if (percentage <= 50)
        bColor = TFT_ORANGE;

      int r = barH / 2;
      tft.drawRoundRect(barX, barY, barW, barH, r, theme_line);
      int fillW = (percentage * (barW - 2)) / 100;
      if (fillW > 0) {
        int innerR = (barH - 2) / 2;
        if (fillW < innerR * 2)
          innerR = max(1, fillW / 2);
        tft.fillRoundRect(barX + 1, barY + 1, fillW, barH - 2, innerR, bColor);
      }

      tft.setTextFont(useFont > 0 ? useFont : 2);
      char buf[15];
      sprintf(buf, "%d%%", percentage);
      int textY = y + h / 2 + 10;
      if (charging) {
        int tw = tft.textWidth(buf);
        int textX = x + (w / 2) - 6;
        tft.drawString(buf, textX, textY);
        int boltX = textX + (tw / 2) + 7;
        drawChargingBolt(nullptr, boltX, textY, TFT_YELLOW, false);
      } else {
        tft.drawString(buf, x + w / 2, textY);
      }
    } else if (type == W_BATTERY_BAR) {
      uint32_t voltage = getBatteryVoltage();
      int percentage = getBatteryPercentage(voltage);

      int barW = (w * 76) / 100;
      int barH = 16;
      int barX = x + (w - barW) / 2;
      int barY = y + (h - barH) / 2;

      uint16_t bColor = TFT_GREEN;
      if (percentage <= 20)
        bColor = TFT_RED;
      else if (percentage <= 50)
        bColor = TFT_ORANGE;

      int r = barH / 2;
      tft.drawRoundRect(barX, barY, barW, barH, r, theme_line);
      int fillW = (percentage * (barW - 4)) / 100;
      if (fillW > 0) {
        int innerR = (barH - 4) / 2;
        if (fillW < innerR * 2)
          innerR = max(1, fillW / 2);
        tft.fillRoundRect(barX + 2, barY + 2, fillW, barH - 4, innerR, bColor);
      }
    } else if (type == W_BATTERY_PCT) {
      uint32_t voltage = getBatteryVoltage();
      int percentage = getBatteryPercentage(voltage);
      bool charging = isBatteryCharging();

      int f = useFont > 0 ? useFont : 4;
      tft.setTextFont(f);
      char buf[15];
      sprintf(buf, "%d%%", percentage);
      int textY = y + h / 2 + (f == 4 ? 2 : 1);
      if (charging) {
        int tw = tft.textWidth(buf);
        int textX = x + (w / 2) - 7;
        tft.drawString(buf, textX, textY);
        int boltX = textX + (tw / 2) + 8;
        drawChargingBolt(nullptr, boltX, y + h / 2, TFT_YELLOW, true);
      } else {
        tft.drawString(buf, x + w / 2, textY);
      }
    } else if (type == W_SETTINGS_APP) {
      tft.setTextFont(useFont > 0 ? useFont : 2);
      tft.drawString(tr("Impostazioni", "Settings"), x + w / 2, y + h / 2 + 1);
    } else if (type == W_APPGRID_APP) {
      tft.setTextFont(useFont > 0 ? useFont : 2);
      tft.drawString("App", x + w / 2, y + h / 2 + 1);
    } else if (type == W_STATS) {
      tft.setTextFont(useFont > 0 ? useFont : 2);
      tft.drawString(tr("Statistiche", "Stats"), x + w / 2, y + h / 2 + 1);
    } else if (type == W_CALC) {
      tft.setTextFont(useFont > 0 ? useFont : 2);
      tft.drawString(tr("Calcolatrice", "Calculator"), x + w / 2,
                     y + h / 2 + 1);
    } else if (type == W_TIMER_APP) {
      tft.setTextFont(useFont > 0 ? useFont : 2);
      tft.drawString("Timer", x + w / 2, y + h / 2 + 1);
    } else if (type == W_STOPWATCH_APP) {
      tft.setTextFont(useFont > 0 ? useFont : 2);
      tft.drawString(tr("Crono", "Stopwatch"), x + w / 2, y + h / 2 + 1);
    } else if (type == W_DAY_LONG) {
      const char *dayEN[] = {"SUNDAY",   "MONDAY", "TUESDAY", "WEDNESDAY",
                             "THURSDAY", "FRIDAY", "SATURDAY"};
      const char *dayIT[] = {"DOMENICA", "LUNEDI",  "MARTEDI", "MERCOLEDI",
                             "GIOVEDI",  "VENERDI", "SABATO"};
      const char *dayName = (languageIndex == 1) ? dayIT[timeInfo.tm_wday]
                                                 : dayEN[timeInfo.tm_wday];
      if (useFont > 0) {
        tft.setTextFont(useFont);
        if (tft.textWidth(dayName) > w - 12 && useFont == 4) {
          tft.setFreeFont(&FreeSansBold12pt7b);
          tft.drawString(dayName, x + w / 2, y + h / 2 - 1);
          tft.setTextFont(1);
        } else {
          tft.drawString(dayName, x + w / 2,
                         y + h / 2 + (useFont == 4 ? 2 : 1));
        }
      } else {
        tft.setFreeFont(&FreeSansBold12pt7b);
        if (tft.textWidth(dayName) > w - 12) {
          tft.setTextFont(2);
          tft.drawString(dayName, x + w / 2, y + h / 2 + 1);
        } else {
          tft.drawString(dayName, x + w / 2, y + h / 2 - 1);
          tft.setTextFont(1);
        }
      }
    } else if (type == W_YEAR) {
      char buf[15];
      sprintf(buf, "%04d", timeInfo.tm_year + 1900);
      if (useFont > 0) {
        tft.setTextFont(useFont);
        tft.drawString(buf, x + w / 2, y + h / 2 + (useFont == 4 ? 2 : 1));
      } else {
        tft.setFreeFont(&FreeSansBold18pt7b);
        tft.drawString(buf, x + w / 2, y + h / 2 - 1);
        tft.setTextFont(1);
      }
    } else if (type == W_ANALOG_1X2 || type == W_ANALOG_2X2) {
      drawAnalogClockOnTarget(nullptr, x, y, w, h);
    } else if (type == W_WEATHER_1X2) {
      drawWeatherWidget(nullptr, x, y, w, h);
    } else if (type == W_DIGITAL_3X2) {
      drawDigitalGiantWidget(nullptr, x, y, w, h);
    } else if (type == W_3D_MODEL_3X1) {
      draw3dModelWidget(nullptr, x, y, w, h);
    } else if (type == W_3D_ETA_2X1) {
      draw3dEtaWidget(nullptr, x, y, w, h);
    } else if (type == W_3D_TEMPS_1X1) {
      draw3dTempsWidget(nullptr, x, y, w, h);
    } else if (type == W_3D_LAYER_1X1) {
      draw3dLayerWidget(nullptr, x, y, w, h);
    } else if (type == W_3D_AMS_TEMP) {
      draw3dAmsTempWidget(nullptr, x, y, w, h);
    } else if (type == W_3D_AMS_HUMIDITY) {
      draw3dAmsHumidityWidget(nullptr, x, y, w, h);
    } else if (type == W_3D_ALL_TEMPS_V) {
      draw3dAllTempsVerticalWidget(nullptr, x, y, w, h);
    } else if (type == W_3D_STATUS_2X1) {
      draw3dStatus2x1Widget(nullptr, x, y, w, h);
    } else if (type == W_3D_PRINTER_FULL || type == W_3D_PRINTER_CLOUD) {
      tft.setTextFont(useFont > 0 ? useFont : 2);
      tft.drawString(type == W_3D_PRINTER_CLOUD ? "3D Cloud" : "3D Print",
                     x + w / 2, y + h / 2);
    }
  }
}

// =============================================================
// MODULO STAMPA 3D - DASHBOARD FULLSCREEN 320x170 (FASE 20 & 32)
// =============================================================

bool is3dPrinterPage(int pageIndex) {
  if (pageIndex < 0 || pageIndex >= numPages)
    return false;
  for (int i = 0; i < 9; i++) {
    int bt = getBlockType(pages[pageIndex].blocks[i]);
    if (bt == W_3D_PRINTER_FULL || bt == W_3D_PRINTER_CLOUD) {
      return true;
    }
  }
  return false;
}

bool is3dPrinterCloudPage(int pageIndex) {
  if (pageIndex < 0 || pageIndex >= numPages)
    return false;
  for (int i = 0; i < 9; i++) {
    int bt = getBlockType(pages[pageIndex].blocks[i]);
    if (bt == W_3D_PRINTER_CLOUD) {
      return true;
    }
  }
  return false;
}

void drawPrinterSafetyModal() {
  int mx = 15;
  int my = 15;
  int mw = 290;
  int mh = 140;

  bool isPauseModal = (printerModal == MODAL_CONFIRM_PAUSE);
  uint16_t borderColor = isPauseModal ? COLOR_PRINTER_AMBER : COLOR_PRINTER_RED;

  // Box modale ad alta visibilità con bordo colorato anti-errore (Fase 20.3
  // / 31.2)
  tft.fillRoundRect(mx, my, mw, mh, 10, COLOR_PRINTER_BG);
  tft.drawRoundRect(mx, my, mw, mh, 10, borderColor);
  tft.drawRoundRect(mx + 1, my + 1, mw - 2, mh - 2, 9, borderColor);

  tft.setTextFont(2);
  tft.setTextColor(borderColor, COLOR_PRINTER_BG);
  tft.drawCentreString(isPauseModal
                           ? tr("! PAUSA STAMPA !", "! PAUSE PRINT !")
                           : tr("! ARRESTO STAMPA !", "! STOP PRINT !"),
                       160, my + 10, 2);

  tft.setTextColor(TFT_WHITE, COLOR_PRINTER_BG);
  tft.drawCentreString(
      isPauseModal ? tr("Mettere in pausa?", "Pause current print?")
                   : tr("Interrompere il lavoro?", "Cancel current print?"),
      160, my + 34, 2);

  tft.setTextFont(1);
  tft.setTextColor(0x9CD3, COLOR_PRINTER_BG);
  tft.drawCentreString(
      isPauseModal
          ? tr("Puo' essere ripresa.", "Can be resumed later.")
          : tr("L'azione e' irreversibile.", "Action is irreversible."),
      160, my + 54, 1);

  // Due pulsanti touch grandi e distanziati
  int bY = my + 76;
  int bH = 50;
  int bW = 125;
  int b1X = mx + 12;
  uint16_t btnActionColor =
      isPauseModal ? COLOR_PRINTER_AMBER : COLOR_PRINTER_RED;
  tft.fillRoundRect(b1X, bY, bW, bH, 8, btnActionColor);
  tft.setTextFont(2);
  tft.setTextColor(isPauseModal ? TFT_BLACK : TFT_WHITE, btnActionColor);
  tft.drawCentreString(isPauseModal ? tr("SI, PAUSA", "YES, PAUSE")
                                    : tr("SI, FERMA", "YES, STOP"),
                       b1X + bW / 2, bY + 16, 2);

  // Tasto DESTRO: [ NO, ANNULLA ] (Grigio / Blu neutro)
  int b2X = mx + mw - 12 - bW;
  tft.fillRoundRect(b2X, bY, bW, bH, 8, 0x2965);
  tft.drawRoundRect(b2X, bY, bW, bH, 8, TFT_DARKGREY);
  tft.setTextFont(2);
  tft.setTextColor(TFT_WHITE, 0x2965);
  tft.drawCentreString(tr("NO, ANNULLA", "NO, RESUME"), b2X + bW / 2, bY + 16,
                       2);
  tft.setTextDatum(TL_DATUM);
}

void draw3dPrinterFullscreen(bool forceFullRedraw) {
  bool isCloud = is3dPrinterCloudPage(currentGridPage);
  tft.setTextDatum(TL_DATUM);

  int gap = blockGap;
  int boxX = gap;
  int boxY = gap;
  int boxW = 320 - gap * 2;
  int boxH = 170 - gap * 2;

  // Se forceFullRedraw è true, ridisegna interamente lo sfondo dello schermo
  // senza aberrazioni e la cornice esterna
  if (forceFullRedraw) {
    drawScreenBackground();

    // Sfondo a blocchi con trasparenza e bordi configurabili (FASE 33.7 & 36.2)
    drawAlphaRoundRect(boxX, boxY, boxW, boxH, blockRad, theme_bg, blockAlpha);
    if (blockRad > 0) {
      tft.drawRoundRect(boxX, boxY, boxW, boxH, blockRad, theme_line);
    } else {
      tft.drawRect(boxX, boxY, boxW, boxH, theme_line);
    }
  }

  int headerY = boxY + 4;
  int bX = boxX + 6;

  // 1. Barra Superiore: Badge Stampante e Titolo (ridisegnati solo se
  // forceFullRedraw)
  if (forceFullRedraw) {
    char badge[8];
    getPrinterShortBadge(badge, sizeof(badge));
    int badgeBoxW = tft.textWidth(badge, 1) + 8;
    tft.fillRoundRect(bX, headerY, badgeBoxW, 14, 3, isCloud ? 0x0418 : 0x0210);
    tft.drawRoundRect(bX, headerY, badgeBoxW, 14, 3, theme_line);
    tft.setTextFont(1);
    tft.setTextColor(theme_text);
    tft.drawCentreString(badge, bX + badgeBoxW / 2, headerY + 1, 1);

    // Titolo / Nome Modello (FASE 33.4: tema uniforme con theme_text)
    tft.setTextFont(2);
    tft.setTextColor(theme_text);
    tft.setTextDatum(TL_DATUM);
    int titleX = bX + badgeBoxW + 6;
    if (printerState.modelName[0] != '\0') {
      char titleBuf[32];
      snprintf(titleBuf, sizeof(titleBuf), "%s", printerState.modelName);
      tft.drawString(titleBuf, titleX, headerY - 1, 2);
    } else {
      tft.drawString(isCloud ? "3D CLOUD MONITOR" : "3D LAN MONITOR", titleX,
                     headerY - 1, 2);
    }
  }

  // Status Badge in alto a destra (Dinamico, solo al cambio di stato)
  static int lastRenderedStatus = -1;
  String statusStr = "IDLE";
  uint16_t statusColor = TFT_DARKGREY;
  switch (printerState.statusCode) {
  case 1:
    statusStr = "STAMPA";
    statusColor = COLOR_PRINTER_GREEN;
    break;
  case 2:
    statusStr = "PAUSA";
    statusColor = COLOR_PRINTER_AMBER;
    break;
  case 3:
    statusStr = "COMPLETA";
    statusColor = COLOR_PRINTER_GREEN;
    break;
  case 4:
    statusStr = "ERRORE";
    statusColor = COLOR_PRINTER_RED;
    break;
  default:
    statusStr = "IDLE";
    statusColor = TFT_DARKGREY;
    break;
  }
  int badgeW = tft.textWidth(statusStr, 2) + 10;
  int badgeX = boxX + boxW - 6 - badgeW;
  if (forceFullRedraw || printerState.statusCode != lastRenderedStatus) {
    if (!forceFullRedraw) {
      drawAlphaRoundRect(boxX + boxW - 85, headerY - 1, 80, 16, 0, theme_bg,
                         blockAlpha);
    }
    tft.fillRoundRect(badgeX, headerY, badgeW, 14, 3, statusColor);
    tft.setTextFont(2);
    tft.setTextColor(TFT_BLACK, statusColor);
    tft.drawCentreString(statusStr, badgeX + badgeW / 2, headerY - 1, 2);
    tft.setTextDatum(TL_DATUM);
    lastRenderedStatus = printerState.statusCode;
  }

  // 2. Riquadro Sinistro: Thumbnail 80x80 px (ridisegnata solo al cambio di
  // immagine o full redraw)
  int thumbX = boxX + 6;
  int thumbY = headerY + 18;
  static bool lastHadThumb = false;
  if (forceFullRedraw || (printerHasThumbnail != lastHadThumb)) {
    if (printerHasThumbnail && printerThumbBuffer != nullptr) {
      tft.setSwapBytes(true);
      tft.pushImage(thumbX, thumbY, PRINTER_THUMB_W, PRINTER_THUMB_H,
                    printerThumbBuffer);
      tft.setSwapBytes(false);
      tft.drawRoundRect(thumbX - 1, thumbY - 1, PRINTER_THUMB_W + 2,
                        PRINTER_THUMB_H + 2, 4, theme_line);
    } else {
      tft.fillRoundRect(thumbX, thumbY, 80, 80, 4, 0x10A4);
      tft.drawRoundRect(thumbX, thumbY, 80, 80, 4, theme_line);
      int cx = thumbX + 40;
      int cy = thumbY + 36;
      tft.drawLine(cx, cy - 20, cx + 22, cy - 8, theme_line);
      tft.drawLine(cx + 22, cy - 8, cx, cy + 5, theme_line);
      tft.drawLine(cx, cy + 5, cx - 22, cy - 8, theme_line);
      tft.drawLine(cx - 22, cy - 8, cx, cy - 20, theme_line);
      tft.drawLine(cx, cy + 5, cx, cy + 28, theme_line);
      tft.drawLine(cx + 22, cy - 8, cx + 22, cy + 15, theme_line);
      tft.drawLine(cx - 22, cy - 8, cx - 22, cy + 15, theme_line);
      tft.drawLine(cx - 22, cy + 15, cx, cy + 28, theme_line);
      tft.drawLine(cx, cy + 28, cx + 22, cy + 15, theme_line);
    }
    lastHadThumb = printerHasThumbnail;
  }

  // Percentuale sotto la thumbnail (Micro-Sprite anti-flicker da 2.5KB)
  char progBuf[16];
  snprintf(progBuf, sizeof(progBuf), "%d%%", printerState.progress);
  TFT_eSprite progSpr = TFT_eSprite(&tft);
  progSpr.setColorDepth(16);
  if (progSpr.createSprite(80, 16)) {
    if (customBg && blockAlpha < 255) {
      uint16_t *pPtr = (uint16_t *)progSpr.getPointer();
      for (int py = 0; py < 16; py++) {
        int bgY = thumbY + 80 + py;
        for (int px = 0; px < 80; px++) {
          int bgX = thumbX + px;
          uint16_t bgP = customBg[bgY * 320 + bgX];
          uint16_t blended = (blockAlpha == 255)
                                 ? theme_bg
                                 : tft.alphaBlend(blockAlpha, theme_bg, bgP);
          pPtr[py * 80 + px] =
              (blended >> 8) |
              (blended << 8); // Formato SPI order per buffer Sprite
        }
      }
    } else {
      uint16_t bgSolid =
          (blockAlpha == 255)
              ? theme_bg
              : ((blockAlpha == 0)
                     ? theme_screen_bg
                     : tft.alphaBlend(blockAlpha, theme_bg, theme_screen_bg));
      progSpr.fillSprite(bgSolid);
    }
    progSpr.setTextFont(2);
    progSpr.setTextColor(theme_text);
    progSpr.setTextDatum(MC_DATUM);
    progSpr.drawCentreString(progBuf, 40, 8, 2);
    progSpr.pushSprite(thumbX, thumbY + 80);
    progSpr.deleteSprite();
  } else {
    drawAlphaRoundRect(thumbX, thumbY + 80, 80, 16, 0, theme_bg, blockAlpha);
    tft.setTextFont(2);
    tft.setTextColor(theme_text);
    tft.drawCentreString(progBuf, thumbX + 40, thumbY + 82, 2);
  }
  tft.setTextDatum(TL_DATUM);

  // 3. Riquadro Destro: Telemetria (Micro-Sprite anti-flicker da 15KB per
  // azzerare il lampeggio)
  int rightX = thumbX + 86;
  int rightW = (boxX + boxW - 6) - rightX;

  // Barra di avanzamento lineare (ridisegnata solo se il progresso è cambiato o
  // full redraw)
  int barY = thumbY;
  int barH = 6;
  static int lastDrawnProgress = -1;
  if (forceFullRedraw || printerState.progress != lastDrawnProgress) {
    tft.fillRoundRect(rightX, barY, rightW, barH, 2, 0x18C3);
    int fillW = (rightW * constrain(printerState.progress, 0, 100)) / 100;
    if (fillW > 0) {
      tft.fillRoundRect(rightX, barY, fillW, barH, 2, theme_line);
    }
    lastDrawnProgress = printerState.progress;
  }

  int etaY = barY + 9;
  int botY = boxY + boxH - 35;
  int textH = botY - etaY - 2;

  // Stringhe telemetria
  char etaBuf[32];
  if (printerState.statusCode == 1 &&
      ((printerState.remainingMinutes <= 5 &&
        (printerState.progress < 5 || printerState.currentLayer == 0)) ||
       printerState.remainingMinutes <= 0)) {
    snprintf(etaBuf, sizeof(etaBuf), "In avvio...");
  } else if (printerState.remainingMinutes > 0) {
    int h = printerState.remainingMinutes / 60;
    int m = printerState.remainingMinutes % 60;
    if (h > 0)
      snprintf(etaBuf, sizeof(etaBuf), "%dh %02dm", h, m);
    else
      snprintf(etaBuf, sizeof(etaBuf), "%d min", m);
  } else if (printerState.statusCode == 1) {
    snprintf(etaBuf, sizeof(etaBuf), "Calcolo...");
  } else {
    snprintf(etaBuf, sizeof(etaBuf), "--");
  }

  char nozBuf[24];
  snprintf(nozBuf, sizeof(nozBuf), "N:%d C", printerState.nozzleTemp);
  char bedBuf[24];
  snprintf(bedBuf, sizeof(bedBuf), "B:%d C", printerState.bedTemp);
  char chBuf[20] = "";
  if (printerState.chamberTemp > 0) {
    snprintf(chBuf, sizeof(chBuf), "C:%d C", printerState.chamberTemp);
  }

  char layerBuf[32];
  if (printerState.totalLayers > 0) {
    snprintf(layerBuf, sizeof(layerBuf), "LAYER: %d/%d",
             printerState.currentLayer, printerState.totalLayers);
  } else if (printerState.currentLayer > 0) {
    snprintf(layerBuf, sizeof(layerBuf), "LAYER: %d",
             printerState.currentLayer);
  } else {
    snprintf(layerBuf, sizeof(layerBuf), "LAYER: --");
  }

  char tsBuf[32];
  if (printerState.hasData && (millis() - printerState.lastUpdateMs < 60000)) {
    int secAgo = (millis() - printerState.lastUpdateMs) / 1000;
    snprintf(tsBuf, sizeof(tsBuf), "Dati live (%ds fa)", secAgo);
  } else if (printerState.hasData) {
    snprintf(tsBuf, sizeof(tsBuf), "Dati non aggiornati");
  } else {
    snprintf(tsBuf, sizeof(tsBuf), "In attesa companion...");
  }

  // Rendering Anti-Flicker Atomico tramite Sprite Locale
  TFT_eSprite teleSpr = TFT_eSprite(&tft);
  teleSpr.setColorDepth(16);
  if (teleSpr.createSprite(rightW, textH)) {
    if (customBg && blockAlpha < 255) {
      uint16_t *tPtr = (uint16_t *)teleSpr.getPointer();
      for (int sy = 0; sy < textH; sy++) {
        int bgY = etaY + sy;
        for (int sx = 0; sx < rightW; sx++) {
          int bgX = rightX + sx;
          uint16_t bgP = customBg[bgY * 320 + bgX];
          uint16_t blended = (blockAlpha == 255)
                                 ? theme_bg
                                 : tft.alphaBlend(blockAlpha, theme_bg, bgP);
          tPtr[sy * rightW + sx] =
              (blended >> 8) |
              (blended << 8); // Formato SPI order per buffer Sprite
        }
      }
    } else {
      uint16_t bgSolid =
          (blockAlpha == 255)
              ? theme_bg
              : ((blockAlpha == 0)
                     ? theme_screen_bg
                     : tft.alphaBlend(blockAlpha, theme_bg, theme_screen_bg));
      teleSpr.fillSprite(bgSolid);
    }

    teleSpr.setTextDatum(TL_DATUM);
    teleSpr.setTextFont(2);
    teleSpr.setTextColor(theme_text);
    teleSpr.drawString("ETA:", 0, 0, 2);
    teleSpr.drawString(etaBuf, 38, 0, 2);

    teleSpr.drawString(nozBuf, 0, 17, 2);
    teleSpr.drawString(bedBuf, 68, 17, 2);
    if (chBuf[0] != '\0') {
      teleSpr.drawString(chBuf, 136, 17, 2);
    }

    int curY = 34;
    if (printerState.amsTemp > 0 || printerState.amsHumidity > 0) {
      teleSpr.drawString("AMS:", 0, curY, 2);
      char atBuf[16];
      snprintf(atBuf, sizeof(atBuf), "%d C", printerState.amsTemp);
      teleSpr.drawString(atBuf, 40, curY, 2);

      char ahBuf[16];
      snprintf(ahBuf, sizeof(ahBuf), "%d%% RH", printerState.amsHumidity);
      int humX = 90;
      teleSpr.drawString(ahBuf, humX, curY, 2);

      int iconX = humX + teleSpr.textWidth(ahBuf, 2) + 8;
      int iconY = curY + 7;
      if (printerState.amsHumidity > 40) {
        teleSpr.fillCircle(iconX, iconY + 2, 3, TFT_RED);
        teleSpr.fillTriangle(iconX, iconY - 5, iconX - 3, iconY + 1, iconX + 3,
                             iconY + 1, TFT_RED);
      } else if (printerState.amsHumidity > 0) {
        teleSpr.drawLine(iconX - 3, iconY, iconX - 1, iconY + 3, TFT_GREEN);
        teleSpr.drawLine(iconX - 1, iconY + 3, iconX + 4, iconY - 3, TFT_GREEN);
      }
      curY += 17;
      teleSpr.drawString(layerBuf, 0, curY, 2);
    } else {
      teleSpr.drawString(layerBuf, 0, curY, 2);
    }

    curY += 16;
    teleSpr.setTextFont(1);
    teleSpr.drawString(tsBuf, 0, curY, 1);

    teleSpr.pushSprite(rightX, etaY);
    teleSpr.deleteSprite();
  } else {
    // Fallback pulizia diretta se heap saturo
    drawAlphaRoundRect(rightX, etaY, rightW, textH, 0, theme_bg, blockAlpha);
    tft.setTextFont(2);
    tft.setTextColor(theme_text);
    tft.drawString("ETA:", rightX, etaY, 2);
    tft.drawString(etaBuf, rightX + 38, etaY, 2);
    tft.drawString(nozBuf, rightX, etaY + 17, 2);
    tft.drawString(bedBuf, rightX + 68, etaY + 17, 2);
    tft.drawString(layerBuf, rightX, etaY + 34, 2);
    tft.setTextFont(1);
    tft.drawString(tsBuf, rightX, etaY + 50, 1);
  }

  // 4. Area Inferiore (Pulsanti o Card Cloud) - Ridisegnata SOLO se
  // forceFullRedraw o stato pausa cambiato
  static bool lastPauseState = false;
  bool isPaused = (printerState.statusCode == 2);
  if (forceFullRedraw || (!isCloud && (isPaused != lastPauseState))) {
    if (!isCloud) {
      // 4. LAN MODE: Scritta rossa "LAN MODE RICHIESTA" e Pulsanti compatti
      // (FASE 33.5 & 33.7)
      drawAlphaRoundRect(boxX + 4, botY - 12, boxW - 8, 38, 0, theme_bg,
                         blockAlpha);
      tft.setTextColor(TFT_RED);
      tft.setTextFont(1);
      tft.drawCentreString(tr("LAN MODE RICHIESTA", "LAN MODE REQUIRED"),
                           boxX + boxW / 2, botY - 9, 1);

      int btnH = 26;
      int btnW = (boxW - 18) / 2;
      int btn1X = boxX + 6;
      int btn2X = btn1X + btnW + 6;
      int btn2W = btnW;

      uint16_t btn1Color = isPaused ? 0x0410 : 0x4A60;
      tft.fillRoundRect(btn1X, botY + 4, btnW, btnH, 4, btn1Color);
      tft.drawRoundRect(btn1X, botY + 4, btnW, btnH, 4, theme_line);
      tft.setTextFont(2);
      tft.setTextColor(TFT_WHITE, btn1Color);
      tft.drawCentreString(isPaused ? tr("> RIPRENDI", "> RESUME")
                                    : tr("|| PAUSA", "|| PAUSE"),
                           btn1X + btnW / 2, botY + 8, 2);

      uint16_t btn2Color = 0x6000;
      tft.fillRoundRect(btn2X, botY + 4, btnW, btnH, 4, btn2Color);
      tft.drawRoundRect(btn2X, botY + 4, btnW, btnH, 4, TFT_RED);
      tft.setTextFont(2);
      tft.setTextColor(TFT_WHITE, btn2Color);
      tft.drawCentreString(tr("[X] ARRESTA", "[X] STOP"), btn2X + btn2W / 2,
                           botY + 8, 2);
      lastPauseState = isPaused;
    } else {
      // 4. CLOUD MONITOR MODE: Scheda Compatta con icona umidità AMS (FASE 33.2
      // & 33.7)
      int cardX = boxX + 6;
      int cardW = boxW - 12;
      int cardH = 28;
      int cardY = botY + 2;
      drawAlphaRoundRect(cardX, cardY, cardW, cardH, 4, theme_bg, blockAlpha);
      tft.drawRoundRect(cardX, cardY, cardW, cardH, 4, theme_line);

      tft.setTextFont(2);
      tft.setTextColor(theme_text);
      tft.drawString("CLOUD MONITOR", cardX + 8, cardY + 6, 2);

      int statX = cardX + cardW - 8;
      if (printerState.amsHumidity > 40) {
        tft.setTextDatum(MR_DATUM);
        tft.setTextColor(TFT_RED);
        char humStr[24];
        snprintf(humStr, sizeof(humStr), "%d%% RH", printerState.amsHumidity);
        tft.drawString(humStr, statX, cardY + 14, 2);
        int dX = statX - tft.textWidth(humStr, 2) - 8;
        int dY = cardY + 14;
        tft.fillCircle(dX, dY + 2, 4, TFT_RED);
        tft.fillTriangle(dX, dY - 6, dX - 4, dY + 1, dX + 4, dY + 1, TFT_RED);
      } else if (printerState.amsHumidity > 0) {
        tft.setTextDatum(MR_DATUM);
        tft.setTextColor(TFT_GREEN);
        char humStr[24];
        snprintf(humStr, sizeof(humStr), "%d%% RH", printerState.amsHumidity);
        tft.drawString(humStr, statX, cardY + 14, 2);
        int dX = statX - tft.textWidth(humStr, 2) - 8;
        int dY = cardY + 14;
        tft.drawLine(dX - 4, dY, dX - 1, dY + 4, TFT_GREEN);
        tft.drawLine(dX - 1, dY + 4, dX + 5, dY - 4, TFT_GREEN);
      }
      tft.setTextDatum(TL_DATUM);
    }
  }

  // Indicatori di pagina in basso al centro (FASE 23: fino a 10 pagine, solo se
  // forceFullRedraw)
  if (forceFullRedraw && numPages > 1) {
    int dotRadius = 2;
    int dotSpacing = 8;
    int totalWidth = (numPages - 1) * dotSpacing;
    int startX = (tft.width() - totalWidth) / 2;
    int yPos = tft.height() - 3;
    for (int i = 0; i < numPages; i++) {
      uint16_t color = (i == currentGridPage) ? theme_text : theme_line;
      tft.fillCircle(startX + (i * dotSpacing), yPos, dotRadius, color);
    }
  }

  // 5. Popup di Sicurezza Anti-Errore (se aperto in LAN mode)
  if (!isCloud && (printerModal == MODAL_CONFIRM_STOP ||
                   printerModal == MODAL_CONFIRM_PAUSE)) {
    drawPrinterSafetyModal();
  }
  tft.setTextDatum(TL_DATUM);
}

void handle3dPrinterClick(int x, int y) {
  bool isCloud = is3dPrinterCloudPage(currentGridPage);
  if (isCloud) {
    // In Cloud Mode non ci sono comandi remoti Pausa/Stop.
    // Toccando la thumbnail o la schermata si forza il refresh telemetria.
    bleSendResponse("GET_PRINT_DATA");
    bleSendResponse("GET_PRINT_THUMB");
    return;
  }

  // Se una finestra modale è attiva, intercetta esclusivamente i pulsanti di
  // conferma/annulla
  if (printerModal == MODAL_CONFIRM_STOP ||
      printerModal == MODAL_CONFIRM_PAUSE) {
    int mx = 15;
    int my = 15;
    int mw = 290;
    int mh = 140;
    int bY = my + 76;
    int bH = 50;
    int bW = 125;
    int b1X = mx + 12;
    int b2X = mx + mw - 12 - bW;

    // Tasto SINISTRO: Conferma (SÌ, FERMA o SÌ, PAUSA)
    if (x >= b1X && x <= b1X + bW && y >= bY && y <= bY + bH) {
      if (printerModal == MODAL_CONFIRM_STOP) {
        printerModal = MODAL_NONE;
        bleSendResponse("PRINT_CMD:STOP");
        tft.fillRoundRect(mx, my, mw, mh, 10, COLOR_PRINTER_BG);
        tft.setTextFont(2);
        tft.setTextColor(COLOR_PRINTER_GREEN, COLOR_PRINTER_BG);
        tft.drawCentreString("Comando STOP inviato!", 160, 75, 2);
        delay(350);
      } else {
        printerModal = MODAL_NONE;
        bleSendResponse("PRINT_CMD:PAUSE");
        printerState.statusCode = 2;
        tft.fillRoundRect(mx, my, mw, mh, 10, COLOR_PRINTER_BG);
        tft.setTextFont(2);
        tft.setTextColor(COLOR_PRINTER_AMBER, COLOR_PRINTER_BG);
        tft.drawCentreString("Stampa in pausa!", 160, 75, 2);
        delay(350);
      }
      draw3dPrinterFullscreen(true);
      return;
    }

    // Tasto DESTRO: NO, ANNULLA
    if (x >= b2X && x <= b2X + bW && y >= bY && y <= bY + bH) {
      printerModal = MODAL_NONE;
      draw3dPrinterFullscreen(true);
      return;
    }

    // Tocco fuori dai pulsanti: chiudi la modale per sicurezza
    printerModal = MODAL_NONE;
    draw3dPrinterFullscreen(true);
    return;
  }

  // Modale non aperta: gestisci le hitbox della dashboard LAN (FASE 33.7:
  // coordinate responsive)
  int gap = blockGap;
  int boxX = gap;
  int boxY = gap;
  int boxW = 320 - gap * 2;
  int boxH = 170 - gap * 2;
  int botY = boxY + boxH - 35;
  int btnH = 32;
  int btnW = (boxW - 18) / 2;
  int btn1X = boxX + 6;
  int btn2X = btn1X + btnW + 6;
  int btn2W = btnW;

  // Hitbox Tasto 1 (Pausa / Riprendi)
  if (x >= btn1X && x <= btn1X + btnW && y >= botY - 5 &&
      y <= botY + btnH + 10) {
    if (printerState.statusCode == 2) {
      bleSendResponse("PRINT_CMD:RESUME");
      printerState.statusCode = 1;
      draw3dPrinterFullscreen(false);
    } else {
      printerModal = MODAL_CONFIRM_PAUSE;
      drawPrinterSafetyModal();
    }
    return;
  }

  // Hitbox Tasto 2 (Arresta) -> APRE IL POPUP DI SICUREZZA ANTI-ERRORE
  // (Fase 20.3)
  if (x >= btn2X && x <= btn2X + btn2W && y >= botY - 5 &&
      y <= botY + btnH + 10) {
    printerModal = MODAL_CONFIRM_STOP;
    drawPrinterSafetyModal();
    return;
  }
}

void drawBlockGrid(int pageIndex, bool forceFullRedraw) {
  // Se la pagina contiene il widget fullscreen 3D printer (ID 16), renderizza
  // la dashboard dedicata
  if (is3dPrinterPage(pageIndex)) {
    static int lastDrawn3dPageIndex = -1;
    if (pageIndex != lastDrawn3dPageIndex) {
      forceFullRedraw = true;
      lastDrawn3dPageIndex = pageIndex;
    }
    static uint32_t lastPrintDataReq = 0;
    if (!printerState.hasData || (millis() - lastPrintDataReq > 10000)) {
      lastPrintDataReq = millis();
      bleSendResponse("GET_PRINT_DATA");
    }
    // FASE 31.3: Se la telemetria è presente ma non abbiamo ancora la thumbnail
    // nel buffer, richiedila on-demand
    static uint32_t lastThumbReq = 0;
    if (printerState.hasData && !printerHasThumbnail &&
        (millis() - lastThumbReq > 15000)) {
      lastThumbReq = millis();
      bleSendResponse("GET_PRINT_THUMB");
    }
    draw3dPrinterFullscreen(forceFullRedraw);
    return;
  }

  if (forceFullRedraw) {
    drawScreenBackground();
  }

  int gap = blockGap;
  int totalGapX = gap * 4; // 2 inner gaps + 2 outer margins
  int totalGapY = gap * 4;
  int blockW = (tft.width() - totalGapX) / 3;
  int blockH = (tft.height() - totalGapY) / 3;

  for (int row = 0; row < 3; row++) {
    for (int col = 0; col < 3; col++) {
      int idx = row * 3 + col;
      int packed = pages[pageIndex].blocks[idx];
      WidgetType type = (WidgetType)getBlockType(packed);

      if (type == W_HIDDEN)
        continue; // Skip ghost cells

      int x = gap + col * (blockW + gap);
      int y = gap + row * (blockH + gap);
      int w = blockW;
      int drawH = blockH;

      // Spanning multi-blocco per widget speciali (Fase 21, 22, 25, 26 e 28)
      if (type == W_DIGITAL_3X2 && row < 2 && col == 0) {
        w = blockW * 3 + gap * 2;
        drawH = blockH * 2 + gap;
        col += 2; // Salta le restanti 2 colonne della riga superiore
      } else if (type == W_3D_MODEL_3X1 && col == 0) {
        // FASE 26: 3x1 panoramico (tutta la riga)
        w = blockW * 3 + gap * 2;
        col += 2; // Salta le restanti 2 colonne della riga
      } else if ((type == W_3D_STATUS_2X1 || type == W_3D_ETA_2X1 ||
                  type == W_CLOCK_LONG || type == W_DAY_LONG) &&
                 col < 2) {
        // 2x1 horizontal spanning
        w = blockW * 2 + gap;
        col++; // Skip next column
      } else if (type == W_ANALOG_1X2 || type == W_ANALOG_2X2) {
        // FASE 28: Spanning dinamico multi-blocco NxM per Orologio Analogico
        // (1x1, 1x2, 2x1, 2x2, 3x2, 3x3)
        int spanC = getBlockSpanCols(packed);
        int spanR = getBlockSpanRows(packed);
        if (col + spanC > 3)
          spanC = 3 - col;
        if (row + spanR > 3)
          spanR = 3 - row;
        w = blockW * spanC + gap * (spanC - 1);
        drawH = blockH * spanR + gap * (spanR - 1);
        col += (spanC - 1);
      } else if (type == W_WEATHER_1X2 && row < 2) {
        w = blockW;
        drawH = blockH * 2 + gap;
      } else if (type == W_3D_ALL_TEMPS_V && row == 0) {
        // FASE 32.3: 1x3 Verticale (tutte le 3 righe della colonna)
        w = blockW;
        drawH = blockH * 3 + gap * 2;
      } else if (type >= W_HA_BASE && type <= W_HA_MAX) {
        // FASE 27.4: Spanning dinamico multi-blocco per widget Home Assistant
        // (es. 3x1, 2x1, 1x2, ecc.)
        int slot = type - W_HA_BASE;
        int spanC = (haSlots[slot].spanCols >= 1 && haSlots[slot].spanCols <= 3)
                        ? haSlots[slot].spanCols
                        : 1;
        int spanR = (haSlots[slot].spanRows >= 1 && haSlots[slot].spanRows <= 3)
                        ? haSlots[slot].spanRows
                        : 1;
        if (col + spanC > 3)
          spanC = 3 - col;
        if (row + spanR > 3)
          spanR = 3 - row;
        if (spanC > 1 || spanR > 1) {
          w = blockW * spanC + gap * (spanC - 1);
          drawH = blockH * spanR + gap * (spanR - 1);
          col += (spanC - 1);
        }
      }

      drawWidgetInBlock(x, y, w, drawH, packed);
    }
  }

  // Draw Page Dots (FASE 23: supporto elegante fino a 10 pagine)
  if (numPages > 1) {
    int dotRadius = 2;
    int dotSpacing = 8;
    int totalWidth = (numPages - 1) * dotSpacing;
    int startX = (tft.width() - totalWidth) / 2;
    int yPos = tft.height() - 4;

    for (int i = 0; i < numPages; i++) {
      uint16_t color = (i == pageIndex) ? theme_text : theme_line;
      tft.fillCircle(startX + (i * dotSpacing), yPos, dotRadius, color);
    }
  }

  // Feedback visivo HA_ACK: se attivo per questa pagina, ridisegna il bordo
  // evidenziato (Fase 17.5 & 27.4)
  if (activeHaAck.expireTime > millis() && activeHaAck.gridPage == pageIndex &&
      activeHaAck.blockIdx >= 0) {
    int ackRow = activeHaAck.blockIdx / 3;
    int ackCol = activeHaAck.blockIdx % 3;
    int bx = gap + ackCol * (blockW + gap);
    int by = gap + ackRow * (blockH + gap);
    int ackW = blockW;
    int ackH = blockH;
    int packed = pages[pageIndex].blocks[activeHaAck.blockIdx];
    WidgetType t = (WidgetType)getBlockType(packed);
    if (t >= W_HA_BASE && t <= W_HA_MAX) {
      int s = t - W_HA_BASE;
      int sC = (haSlots[s].spanCols >= 1 && haSlots[s].spanCols <= 3)
                   ? haSlots[s].spanCols
                   : 1;
      int sR = (haSlots[s].spanRows >= 1 && haSlots[s].spanRows <= 3)
                   ? haSlots[s].spanRows
                   : 1;
      ackW = blockW * sC + gap * (sC - 1);
      ackH = blockH * sR + gap * (sR - 1);
    }
    if (blockRad > 0) {
      tft.drawRoundRect(bx, by, ackW, ackH, blockRad, activeHaAck.color);
    } else {
      tft.drawRect(bx, by, ackW, ackH, activeHaAck.color);
    }
  }
}

void handleBlockGridClick(int x, int y) {
  if (is3dPrinterPage(currentGridPage)) {
    handle3dPrinterClick(x, y);
    return;
  }

  int gap = blockGap;
  int blockW = (tft.width() - gap * 4) / 3;
  int blockH = (tft.height() - gap * 4) / 3;
  int col = (x - gap) / (blockW + gap);
  int row = (y - gap) / (blockH + gap);
  if (col >= 3)
    col = 2;
  if (col < 0)
    col = 0;
  if (row >= 3)
    row = 2;
  if (row < 0)
    row = 0;

  int idx = row * 3 + col;
  WidgetType type =
      (WidgetType)getBlockType(pages[currentGridPage].blocks[idx]);

  // FASE 27.4: Se la cella cliccata è W_HIDDEN, risolvi alla cella genitore (a
  // sinistra o sopra)
  int originCol = col;
  int originRow = row;
  if (type == W_HIDDEN) {
    // Prova prima a sinistra sulla stessa riga
    for (int c = col - 1; c >= 0; c--) {
      int testIdx = row * 3 + c;
      WidgetType t =
          (WidgetType)getBlockType(pages[currentGridPage].blocks[testIdx]);
      if (t != W_HIDDEN) {
        type = t;
        originCol = c;
        originRow = row;
        idx = testIdx;
        break;
      }
    }
    // Se ancora W_HIDDEN, prova sopra
    if (type == W_HIDDEN) {
      for (int r = row - 1; r >= 0; r--) {
        int testIdx = r * 3 + col;
        WidgetType t =
            (WidgetType)getBlockType(pages[currentGridPage].blocks[testIdx]);
        if (t != W_HIDDEN) {
          type = t;
          originCol = col;
          originRow = r;
          idx = testIdx;
          break;
        }
      }
    }
  }

  if (type >= W_HA_BASE && type <= W_HA_MAX) {
    int slot = type - W_HA_BASE;
    int spanC = (haSlots[slot].spanCols >= 1 && haSlots[slot].spanCols <= 3)
                    ? haSlots[slot].spanCols
                    : 1;
    int spanR = (haSlots[slot].spanRows >= 1 && haSlots[slot].spanRows <= 3)
                    ? haSlots[slot].spanRows
                    : 1;
    int spanW = blockW * spanC + gap * (spanC - 1);
    int spanH = blockH * spanR + gap * (spanR - 1);
    int bx = gap + originCol * (blockW + gap);
    int by = gap + originRow * (blockH + gap);

    // Effetto visivo di click: evidenzia il bordo dell'intero widget
    // multi-blocco per 150ms
    if (blockRad > 0) {
      tft.drawRoundRect(bx, by, spanW, spanH, blockRad, TFT_WHITE);
    } else {
      tft.drawRect(bx, by, spanW, spanH, TFT_WHITE);
    }

    // Invio notifica BLE immediata alla companion app ("HA_TRIG:<slot>")
    if (pRxCharacteristic && bleDeviceConnected) {
      lastBleRadioActivityMs = millis();
      String trigMsg = "HA_TRIG:" + String(slot);
      pRxCharacteristic->setValue(trigMsg.c_str());
      pRxCharacteristic->notify();
      lastBleRadioActivityMs = millis();
      Serial.println("BLE TX HA_TRIG: " + trigMsg);
    } else {
      Serial.printf("HA Trigger slot %d (BLE non connesso)\n", slot);
    }

    delay(150);
    // Ripristina il bordo con il colore del tema
    if (blockRad > 0) {
      tft.drawRoundRect(bx, by, spanW, spanH, blockRad, theme_line);
    } else {
      tft.drawRect(bx, by, spanW, spanH, theme_line);
    }
  } else if (type == W_SETTINGS_APP) {
    currentPage = PAGE_SETTINGS;
    drawSettingsPage(true);
  } else if (type == W_APPGRID_APP) {
    currentPage = PAGE_APP_GRID;
    drawAppGrid(true);
  } else if (type == W_STATS) {
    currentPage = PAGE_STATS;
    drawStatsPage(true);
  } else if (type == W_CALC) {
    currentPage = PAGE_CALCULATOR;
    drawCalculator(true);
  } else if (type == W_TIMER_APP) {
    currentPage = PAGE_TIMER;
    drawTimerPage(true);
  } else if (type == W_STOPWATCH_APP) {
    currentPage = PAGE_STOPWATCH;
    drawStopwatchPage(true);
  }
}

void loop() {
  // FASE 46.1 & 49: Interrogazione diagnostica e test da porta seriale PC
  // (COM5)
  if (Serial.available()) {
    String serCmd = Serial.readStringUntil('\n');
    serCmd.trim();
    if (serCmd.equalsIgnoreCase("DIAG") ||
        serCmd.equalsIgnoreCase("GET_DIAG")) {
      printLiveDiagnostics();
    } else if (serCmd.equalsIgnoreCase("TORCH_ON")) {
      isFlashlightMode = true;
      setExternalLedSafe(true, false);
      Serial.println("DIAG_CMD: Torcia ON (Soft-Start OK)");
    } else if (serCmd.equalsIgnoreCase("TORCH_OFF")) {
      isFlashlightMode = false;
      setExternalLedSafe(false, false);
      Serial.println("DIAG_CMD: Torcia OFF (Ramp-Down OK)");
    } else if (serCmd.startsWith("SYNC_TIME:") || serCmd.startsWith("NOTIF:") ||
               serCmd.startsWith("SET_PWR_MODE:") ||
               serCmd.startsWith("SET:") ||
               serCmd.equalsIgnoreCase("GET_SETTINGS")) {
      processBleCommand(serCmd);
    }
  }

  // FASE 46.1: Aggiornamento periodico stato ogni 5 minuti per tracciamento
  // pre-reset senza bloccare il controller BLE in standby con scritture SPI
  // flash ogni minuto
  static uint32_t lastDiagNvsSave = 0;
  static int lastDiagScreenState = -1;
  if (millis() - lastDiagNvsSave > 300000UL) {
    lastDiagNvsSave = millis();
    preferences.putUInt("diag_p_up", millis() / 1000);
    if (cachedBatteryVoltage > 0) {
      preferences.putUInt("diag_p_vbat", cachedBatteryVoltage);
    }
    int curSt = isScreenOn ? 1 : 0;
    if (curSt != lastDiagScreenState) {
      preferences.putString("diag_p_st",
                            isScreenOn ? "SCREEN_ON" : "STANDBY_OFF");
      lastDiagScreenState = curSt;
    }
    saveValidEpochToNvs(time(nullptr), false);
  }

  // Salva differito debounced NVS per i 45 slot HA (Fase 17.3)
  flushHaSlotsNvs(false);

  // Campionamento asincrono tensione batteria a display acceso (Fase 17.4)
  if (isScreenOn && !screenSleeping) {
    updateBatteryVoltageCache(false);
  }

  // Timer a scomparsa non bloccante per feedback HA_ACK (Fase 17.5)
  if (activeHaAck.expireTime > 0 && millis() >= activeHaAck.expireTime) {
    if (isScreenOn && !screenSleeping && currentPage == PAGE_WATCHFACE &&
        currentGridPage == activeHaAck.gridPage && activeHaAck.blockIdx >= 0) {
      int ackRow = activeHaAck.blockIdx / 3;
      int ackCol = activeHaAck.blockIdx % 3;
      int gap = blockGap;
      int totalGapX = gap * 4;
      int totalGapY = gap * 4;
      int blockW = (tft.width() - totalGapX) / 3;
      int blockH = (tft.height() - totalGapY) / 3;
      int bx = gap + ackCol * (blockW + gap);
      int by = gap + ackRow * (blockH + gap);
      int ackW = blockW;
      int ackH = blockH;
      int packed = pages[activeHaAck.gridPage].blocks[activeHaAck.blockIdx];
      WidgetType t = (WidgetType)getBlockType(packed);
      if (t >= W_HA_BASE && t <= W_HA_MAX) {
        int s = t - W_HA_BASE;
        int sC = (haSlots[s].spanCols >= 1 && haSlots[s].spanCols <= 3)
                     ? haSlots[s].spanCols
                     : 1;
        int sR = (haSlots[s].spanRows >= 1 && haSlots[s].spanRows <= 3)
                     ? haSlots[s].spanRows
                     : 1;
        ackW = blockW * sC + gap * (sC - 1);
        ackH = blockH * sR + gap * (sR - 1);
      }
      if (blockRad > 0) {
        tft.drawRoundRect(bx, by, ackW, ackH, blockRad, theme_line);
      } else {
        tft.drawRect(bx, by, ackW, ackH, theme_line);
      }
    }
    activeHaAck.expireTime = 0;
    activeHaAck.slot = -1;
  }

  // --- BLE COMMAND PROCESSING (Coda FIFO FreeRTOS Thread-Safe - FASE 17.1) ---
  if (bleEnabled && bleQueue != nullptr) {
    BleCommandPacket pkt;
    while (xQueueReceive(bleQueue, &pkt, 0) == pdTRUE) {
      String cmd = String(pkt.data);
      processBleCommand(cmd);
    }
    if (pendingBleRedraw) {
      pendingBleRedraw = false;
      forceRedrawCurrentPage();
    }

    // Handle BLE reconnection advertising
    if (!bleDeviceConnected && bleOldDeviceConnected) {
      delay(200);
      if (pServer) {
        BLEDevice::startAdvertising();
      }
      bleOldDeviceConnected = false;
      Serial.println("BLE: Restarted advertising");
    }
    if (bleDeviceConnected && !bleOldDeviceConnected) {
      bleOldDeviceConnected = true;
      // Send settings on connect
      delay(100);
      processBleCommand("GET_SETTINGS");
    }

    // FASE 49.4: Applica i parametri di connessione della modalità energetica
    // solo dopo 4 secondi dall'aggancio, per non rallentare
    // discoverServices/MTU
    if (bleDeviceConnected && !bleConnParamsApplied &&
        (millis() - bleConnectTimestamp >= 4000)) {
      bleConnParamsApplied = true;
      applyPowerModeBleParams(powerMode);
    }

    // FASE 49.4 & 50: Watchdog periodico di Advertising (15s a schermo acceso,
    // 60s in standby ECO)
    static uint32_t lastAdvRefreshMs = 0;
    uint32_t advWatchdogMs =
        (isScreenOn && !screenSleeping) ? 15000UL : 60000UL;
    if (!bleDeviceConnected && pServer &&
        (millis() - lastAdvRefreshMs > advWatchdogMs)) {
      lastAdvRefreshMs = millis();
      BLEDevice::startAdvertising();
    }
  }

  // --- FLASHLIGHT MODE DEDICATA VIA PIN_BUTTON_2 (GPIO 14) ---
  // Il pulsante 2 controlla ESCLUSIVAMENTE la Torcia LED (sia a schermo acceso
  // sia a schermo spento), senza mai accendere né spegnere lo schermo!
  if (digitalRead(PIN_BUTTON_2) == LOW) {
    uint32_t pressStart = millis();
    bool heldTrigger = false;
    while (digitalRead(PIN_BUTTON_2) == LOW) {
      if (millis() - pressStart >= 500) {
        heldTrigger = true;
        break;
      }
      vTaskDelay(pdMS_TO_TICKS(20));
    }

    uint32_t pressDuration = millis() - pressStart;
    if (heldTrigger || pressDuration >= 50) {
      isFlashlightMode = !isFlashlightMode;

      if (isFlashlightMode) {
        // Accendi LED fisico con Soft-Start quadratico anti-inrush (FASE 49.3)
        setExternalLedSafe(true, false);
        Serial.println("Torcia LED: ON (Soft-Start)");
      } else {
        // Spegni LED fisico con rampa morbida
        setExternalLedSafe(false, false);
        Serial.println("Torcia LED: OFF");
        vTaskDelay(pdMS_TO_TICKS(100));
        sampleBatteryAtWakeup();
      }

      if (isScreenOn && !screenSleeping &&
          (currentPage == PAGE_QUICK_SETTINGS_1 ||
           currentPage == PAGE_QUICK_SETTINGS_2)) {
        drawQuickSettings(false);
      }
    }

    // Aspetta il rilascio completo del tasto per evitare toggle multipli
    // mentre il pulsante resta premuto (con timeout anti-WDT)
    uint32_t relWait = millis();
    while (digitalRead(PIN_BUTTON_2) == LOW && (millis() - relWait < 3000)) {
      vTaskDelay(pdMS_TO_TICKS(20));
    }
    vTaskDelay(pdMS_TO_TICKS(50));
    if (isScreenOn && !screenSleeping) {
      lastActivityTime = millis();
    }
  }

  if (isFlashlightMode && isScreenOn && !screenSleeping) {
    // Mantieni lo schermo acceso finchè la torcia è attiva (solo se lo schermo
    // era già acceso)
    lastActivityTime = millis();
  }

  // --- GESTIONE MULTIFUNZIONE PULSANTE 1 (GPIO 0 - FASE 30) ---
  if (digitalRead(PIN_BUTTON_1) == LOW) {
    uint32_t pressStart = millis();
    bool longPress = false;
    while (digitalRead(PIN_BUTTON_1) == LOW) {
      if (millis() - pressStart >= 2000) {
        longPress = true;
        break;
      }
      delay(20);
    }

    if (longPress) {
      // 1. Spegnimento / Sonno Profondo
      flushHaSlotsNvs(true);
      if (!isScreenOn || screenSleeping) {
        setCpuFrequencyMhz(240);
        digitalWrite(PIN_LCD_BL, HIGH);
        tft.writecommand(0x11);
        delay(120);
        isScreenOn = true;
        screenSleeping = false;
      }

      tft.fillScreen(theme_bg);
      tft.setTextSize(2);
      tft.setTextDatum(MC_DATUM);
      tft.setTextColor(theme_text, theme_bg);
      tft.drawString(tr("Spegnimento in corso...", "Powering off..."),
                     tft.width() / 2, tft.height() / 2);

      // Risoluzione Bug Riavvio (FASE 30.1): attesa bloccante con debounce fino
      // all'effettivo rilascio fisico completo
      while (digitalRead(PIN_BUTTON_1) == LOW) {
        delay(50);
      }
      delay(250); // Debounce anti-rimbalzo post-rilascio

      Serial.println("Entering Deep Sleep...");
      enterDeepSleepShutdown("USER_POWER_OFF", true);
    } else {
      // 2. Pressione Singola (Click Rapido < 400 ms)
      uint32_t pressDuration = millis() - pressStart;
      while (digitalRead(PIN_BUTTON_1) == LOW) {
        delay(20);
      }
      delay(50); // Debounce post-rilascio

      if (pressDuration >= 30) {
        if (isScreenOn && !screenSleeping) {
          // Se lo schermo è acceso ed era già sveglio (non appena risvegliato
          // da questo tocco):
          if (millis() - lastWakeTimestamp > 500) {
            turnScreenOff();
          }
        } else {
          // Se lo schermo era spento: risveglio hardware istantaneo
          turnScreenOn(true);
        }
      }
    }
  }

  // --- BACKGROUND APP LOGIC (TIMER) ---
  if (timerState == T_RUNNING) {
    if (millis() - timerLastTick >= 1000) {
      timerLastTick += 1000;
      if (timerRemS == 0) {
        if (timerRemM == 0) {
          if (timerRemH == 0) {
            // Timer Finished!
            timerState = T_STOPPED;
            timerBlink = true;
            lastActivityTime = millis();
            if (!isScreenOn || screenSleeping) {
              turnScreenOn(false);
            }
            if (currentPage != PAGE_TIMER) {
              currentPage = PAGE_TIMER;
              drawTimerPage(true);
            }
          } else {
            timerRemH--;
            timerRemM = 59;
            timerRemS = 59;
          }
        } else {
          timerRemM--;
          timerRemS = 59;
        }
      } else {
        timerRemS--;
      }
      if (isScreenOn && currentPage == PAGE_TIMER)
        drawTimerPage(false);
    }
  } else if (timerBlink) {
    static uint32_t lastTimerBlink = 0;
    if (millis() - lastTimerBlink > 500) {
      lastTimerBlink = millis();
      isFlashlightMode = !isFlashlightMode;
      setExternalLedSafe(isFlashlightMode, true);

      if (isScreenOn && currentPage == PAGE_TIMER)
        drawTimerPage(false);
    }
  }
  // ------------------------------------

  // Aggiornamento Pattern Torcia Notifiche (non bloccante)
  updateNotificationLed();

  if (isScreenOn) {
    // Risoluzione Reattività Touch con BLE attivo:
    // Il CST816 genera un impulso LOW di breve durata (~1ms). Quando il BLE
    // FreeRTOS è attivo, un polling saltuario basato su digitalRead perde
    // l'impulso. L'interrupt hardware 'onTouchISR' cattura l'istante di tocco
    // istantaneamente. Inoltre un controllo di sicurezza a 20ms e il
    // mantenimento su 'wasTouched' garantiscono zero input persi e scrolling
    // fluido.
    static uint32_t lastTouchPoll = 0;
    bool touched = false;
    if (touchInterruptTriggered || wasTouched ||
        (millis() - lastTouchPoll >= 20)) {
      lastTouchPoll = millis();
      touchInterruptTriggered = false;
      touched = (touch.getPoint(touchX, touchY) > 0);
    }

    if (touched) {
      int16_t rawX = touchX[0];
      int16_t rawY = touchY[0];
      touchX[0] = map(rawY, 0, 310, 0, 319);
      touchY[0] = map(rawX, 10, 151, 169, 0);

      if (isScreenDX) {
        touchX[0] = 319 - touchX[0];
        touchY[0] = 169 - touchY[0];
      }

      if (touchX[0] < 0)
        touchX[0] = 0;
      if (touchX[0] >= tft.width())
        touchX[0] = tft.width() - 1;
      if (touchY[0] < 0)
        touchY[0] = 0;
      if (touchY[0] >= tft.height())
        touchY[0] = tft.height() - 1;
    }

    if (touched) {
      lastActivityTime = millis();

      if (!wasTouched) {

        startTouchX = touchX[0];
        startTouchY = touchY[0];
        lastTouchX = touchX[0];
        lastTouchY = touchY[0];
        isScrolling = false;
      } else {
        int dy = touchY[0] - lastTouchY;
        int dx = touchX[0] - lastTouchX;

        if (currentPage != PAGE_WATCHFACE && currentPage != PAGE_NOTIFICATION &&
            abs(dy) > abs(dx) && abs(dy) > 8) {
          scrollY -= dy;
          isScrolling = true;
          redrawCurrentPage(false);
        }
        lastTouchX = touchX[0];
        lastTouchY = touchY[0];
      }
      wasTouched = true;
    } else {
      if (wasTouched) {
        int deltaX = lastTouchX - startTouchX;
        int deltaY = lastTouchY - startTouchY;

        if (!isScrolling && abs(deltaX) > 40 && abs(deltaX) > abs(deltaY) &&
            currentPage != PAGE_NOTIFICATION) {
          if (deltaX < 0) {
            if (currentPage == PAGE_WATCHFACE) {
              if (numPages > 1) {
                printerModal = MODAL_NONE;
                if (currentGridPage < numPages - 1) {
                  currentGridPage++;
                } else {
                  currentGridPage = 0; // wrapping ciclico 9 -> 0 (FASE 23)
                }
                drawBlockGrid(currentGridPage, true);
                lastSecond = -1;
                lastMinute = -1;
              }
            } else if (currentPage == PAGE_QUICK_SETTINGS_1) {
              currentPage = PAGE_QUICK_SETTINGS_2;
              drawQuickSettings(true);
            }
          } else {
            if (currentPage == PAGE_WATCHFACE) {
              if (numPages > 1) {
                printerModal = MODAL_NONE;
                if (currentGridPage > 0) {
                  currentGridPage--;
                } else {
                  currentGridPage =
                      numPages - 1; // wrapping ciclico 0 -> 9 (FASE 23)
                }
                drawBlockGrid(currentGridPage, true);
                lastSecond = -1;
                lastMinute = -1;
              }
            } else if (currentPage == PAGE_APP_GRID) {
              printerModal = MODAL_NONE;
              currentPage = PAGE_WATCHFACE;
              drawBlockGrid(currentGridPage, true);
              lastSecond = -1;
              lastMinute = -1;
            } else if (currentPage == PAGE_SETTINGS) {
              currentPage = PAGE_APP_GRID;
              scrollY = 0;
              drawAppGrid(true);
            } else if (currentPage >= PAGE_DEBUG &&
                       currentPage <= PAGE_TIMEZONE) {
              currentPage = PAGE_SETTINGS;
              scrollY = 0;
              drawSettingsPage(true);
            } else if (currentPage == PAGE_RTC_INFO) {
              currentPage = PAGE_DEBUG;
              drawDebugPage(true);
            } else if (currentPage == PAGE_STATS) {
              currentPage = PAGE_APP_GRID;
              drawAppGrid(true);
            } else if (currentPage == PAGE_QUICK_SETTINGS_2) {
              currentPage = PAGE_QUICK_SETTINGS_1;
              drawQuickSettings(true);
            } else if (currentPage == PAGE_QUICK_SETTINGS_1) {
              currentPage = PAGE_WATCHFACE;
              drawBlockGrid(currentGridPage, true);
              lastSecond = -1;
              lastMinute = -1;
            }
          }
        }
        // Swipe Down/Up (Navigation)
        else if (!isScrolling && abs(deltaY) > 40 &&
                 abs(deltaY) > abs(deltaX) &&
                 currentPage != PAGE_NOTIFICATION) {
          if (deltaY > 0) { // Swipe Down
            if (currentPage == PAGE_WATCHFACE) {
              currentPage = PAGE_QUICK_SETTINGS_1;
              drawQuickSettings(true);
            }
          } else { // Swipe Up
            if (currentPage == PAGE_QUICK_SETTINGS_1 ||
                currentPage == PAGE_QUICK_SETTINGS_2) {
              currentPage = PAGE_WATCHFACE;
              drawBlockGrid(currentGridPage, true);
              lastSecond = -1;
              lastMinute = -1;
            }
          }
        } else if (!isScrolling && abs(deltaX) < 10 && abs(deltaY) < 10) {
          handleCurrentPageClick(lastTouchX, lastTouchY);
        }
        wasTouched = false;
        isScrolling = false;
      }

      // Gestione Timeout Spegnimento Schermo
      bool screenShouldTimeout = false;
      if (currentPage == PAGE_NOTIFICATION && notifCount > 0) {
        WatchNotification &curNotif = notifQueue[notifCount - 1];
        if (curNotif.durationSec > 0) {
          // Se la notifica ha una durata impostata (es. 10s, 20s, 30s) ed è
          // scaduta:
          if (millis() - notifStartTime >=
              (uint32_t)(curNotif.durationSec * 1000UL)) {
            // Dismiss della notifica scaduta e ritorno alla schermata
            // precedente (o alla notifica successiva in coda)
            dismissCurrentNotification();
            if (notifCount == 0 && !wasScreenOnBeforeNotif) {
              // Lo schermo era spento prima della notifica: spegnilo ora
              screenShouldTimeout = true;
            } else {
              // Lo schermo era già acceso prima della notifica (o ci sono altre
              // notifiche in coda): mantieni lo schermo acceso!
              lastActivityTime = millis();
            }
          }
        } else {
          // Durata 0 = Fino a OK: timeout di sicurezza globale salva-batteria a
          // 3 minuti (180s)
          if (millis() - notifStartTime >= 180000UL) {
            screenShouldTimeout = true;
          }
        }
      } else if (screenTimeoutMs > 0 &&
                 (millis() - lastActivityTime > screenTimeoutMs)) {
        screenShouldTimeout = true;
      }

      if (screenShouldTimeout) {
        turnScreenOff();
      } else {
        time_t now = time(nullptr);
        localtime_r(&now, &timeInfo);

        if (currentPage == PAGE_WATCHFACE && timeInfo.tm_sec != lastSecond) {
          lastSecond = timeInfo.tm_sec;
          if (is3dPrinterPage(currentGridPage)) {
            // FASE 26: Nessun ridisegno continuo al secondo per evitare
            // sfarfallio/lampeggio dello schermo. La dashboard viene aggiornata
            // su ricezione pacchetti BLE e interazione touch.
          } else if (timeInfo.tm_min != lastMinute) {
            lastMinute = timeInfo.tm_min;
            drawBlockGrid(currentGridPage, false);
          } else {
            int gap = blockGap;
            int totalGapX = gap * 4;
            int totalGapY = gap * 4;
            int blockW = (tft.width() - totalGapX) / 3;
            int blockH = (tft.height() - totalGapY) / 3;
            for (int row = 0; row < 3; row++) {
              for (int col = 0; col < 3; col++) {
                int idx = row * 3 + col;
                int packed = pages[currentGridPage].blocks[idx];
                WidgetType type = (WidgetType)getBlockType(packed);
                if (type == W_HIDDEN)
                  continue; // Salta le celle fantasma/spanned
                if (type == W_CLOCK_LONG || type == W_CLOCK ||
                    type == W_BATTERY || type == W_BATTERY_BAR ||
                    type == W_BATTERY_PCT || type == W_ANALOG_1X2 ||
                    type == W_ANALOG_2X2 || type == W_DIGITAL_3X2) {
                  int x = gap + col * (blockW + gap);
                  int y = gap + row * (blockH + gap);
                  int w = blockW;
                  int drawH = blockH;
                  if (type == W_DIGITAL_3X2 && row < 2 && col == 0) {
                    w = blockW * 3 + gap * 2;
                    drawH = blockH * 2 + gap;
                    col += 2;
                  } else if (type == W_3D_MODEL_3X1 && col == 0) {
                    w = blockW * 3 + gap * 2;
                    col += 2;
                  } else if ((type == W_3D_ETA_2X1 || type == W_CLOCK_LONG ||
                              type == W_DAY_LONG) &&
                             col < 2) {
                    w = blockW * 2 + gap;
                    col++;
                  } else if (type == W_ANALOG_1X2 || type == W_ANALOG_2X2) {
                    int spanC = getBlockSpanCols(packed);
                    int spanR = getBlockSpanRows(packed);
                    if (col + spanC > 3)
                      spanC = 3 - col;
                    if (row + spanR > 3)
                      spanR = 3 - row;
                    w = blockW * spanC + gap * (spanC - 1);
                    drawH = blockH * spanR + gap * (spanR - 1);
                    col += (spanC - 1);
                  }
                  drawWidgetInBlock(x, y, w, drawH, packed);
                }
              }
            }
          }
        }

        if (currentPage == PAGE_RTC_INFO) {
          drawRTCInfoPage(false);
          delay(100);
        }

        if (currentPage == PAGE_STATS) {
          static uint32_t lastStatsUpdate = 0;
          if (millis() - lastStatsUpdate > 500) {
            drawStatsPage(false);
            lastStatsUpdate = millis();
          }
        }

        if (stopwatchState == S_RUNNING && currentPage == PAGE_STOPWATCH) {
          static uint32_t lastSwDraw = 0;
          if (millis() - lastSwDraw > 70) {
            drawStopwatchPage(false);
            lastSwDraw = millis();
          }
        }
      }
    }
  } else {
    // Schermo spento (isScreenOn == false, CPU a 80 MHz)
    // Campionamento periodico della batteria ogni 60 secondi a schermo spento
    static uint32_t lastScreenOffBatCheck = 0;
    if (millis() - lastScreenOffBatCheck > 60000) {
      lastScreenOffBatCheck = millis();
      updateBatteryVoltageCache(false);
    }

    // FASE 50: Rinfresco leggero latch GPIO 15 senza interrogare CST816S su I2C
    // (evita di svegliare il controller touch dal proprio auto-sleep a
    // microampere!)
    static uint32_t lastStandbyHealthCheck = 0;
    if (millis() - lastStandbyHealthCheck > 60000) {
      lastStandbyHealthCheck = millis();
      gpio_set_level((gpio_num_t)PIN_POWER_ON, 1);
    }

    // FASE 50: Transizione automatica a BLE OFF + Light Sleep su batteria:
    // - Mode 0 (SLEEP): se USB è stato scollegato a schermo già spento ->
    // spegne BLE
    // - Mode 1 (ECO): se disconnesso dal telefono per >= 10 minuti -> Smart
    // Light Sleep
    if (bleEnabled && !isBatteryCharging()) {
      if (powerMode == PWR_STANDBY_SLEEP) {
        bleWasEnabledBeforeSleep = true;
        blePausedByStandby = true;
        Serial.println(
            "SLEEP: Batteria attiva in standby -> BLE OFF + Light Sleep");
        stopBle(true);
      } else if (powerMode == PWR_BALANCED_ECO && !bleDeviceConnected &&
                 lastBleDisconnectTime > 0 &&
                 (millis() - lastBleDisconnectTime >= 600000UL)) {
        bleWasEnabledBeforeSleep = true;
        blePausedByStandby = true;
        Serial.println(
            "ECO: Disconnesso >10 min in standby -> BLE OFF + Light Sleep");
        stopBle(true);
      }
    }

    // FASE 50: Quando il controller BT è completamente spento (BLE OFF, Mode 0
    // SLEEP o Mode 1 ECO disconnesso >10min) e siamo a batteria senza
    // torcia/timer attivi, entra in vero esp_light_sleep_start() (~2-4 mA con
    // risveglio hardware istantaneo).
    bool canLightSleep =
        (!bleEnabled &&
         esp_bt_controller_get_status() == ESP_BT_CONTROLLER_STATUS_IDLE &&
         !isBatteryCharging() && !isFlashlightMode && !timerBlink &&
         timerState != T_RUNNING && stopwatchState != S_RUNNING);

    if (canLightSleep) {
      enterSafeLightSleep();
    } else {
      // Standby con BLE attivo (ECO/MAX) o cavo USB inserito: FreeRTOS Task
      // Notification
      uint32_t standbyWaitMs = 200;
      if (powerMode == PWR_STANDBY_SLEEP || !bleEnabled || !bleAlwaysOn) {
        standbyWaitMs = 250;
      } else if (powerMode == PWR_PERFORMANCE_AON) {
        standbyWaitMs = 35;
      }

      if (timerState == T_RUNNING || timerBlink ||
          stopwatchState == S_RUNNING) {
        if (standbyWaitMs > 100)
          standbyWaitMs = 100;
      }

      ulTaskNotifyTake(pdTRUE, pdMS_TO_TICKS(standbyWaitMs));
    }

    // Solo il pulsante fisico 1 (GPIO 0) e il touch capacitivo (quando
    // abilitato) risvegliano lo schermo; il pulsante 2 (GPIO 14) è dedicato
    // esclusivamente alla Torcia!
    bool buttonPressed = (digitalRead(PIN_BUTTON_1) == LOW);
    bool touchTriggered =
        (wakeMode != WAKE_BUTTON_ONLY) &&
        (touchInterruptTriggered || digitalRead(TOUCH_INT) == LOW);
    bool wakeUp = buttonPressed || touchTriggered;

    if (wakeUp) {
      touchInterruptTriggered = false;
      lastBleDisconnectTime = millis();
      turnScreenOn(true);

      // Se il risveglio è avvenuto tramite pulsante 1, attendi il rilascio
      // completo per evitare che il loop successivo interpreti la coda della
      // pressione come comando di spegnimento immediato!
      if (buttonPressed) {
        uint32_t relWait = millis();
        while (digitalRead(PIN_BUTTON_1) == LOW &&
               (millis() - relWait < 2500)) {
          vTaskDelay(pdMS_TO_TICKS(20));
        }
        vTaskDelay(pdMS_TO_TICKS(50));
        lastWakeTimestamp = millis();
        lastActivityTime = millis();
      }

      if (bleEnabled && !bleDeviceConnected && pServer) {
        pServer->startAdvertising();
      }
    }
  }
}
