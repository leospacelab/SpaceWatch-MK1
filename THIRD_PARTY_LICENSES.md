# 📜 Licenze di Terze Parti (`THIRD_PARTY_LICENSES.md`)

Questo progetto include e utilizza librerie open-source i cui copyright e testi di licenza originali vengono preservati integralmente nelle rispettive cartelle.

---

## 🔧 Librerie & Base Firmware (`firmware/`)

| Componente | Autore / Copyright | Licenza | File di Licenza nel Repo |
|:---|:---|:---|:---|
| **LilyGO T-Display-S3** (base hardware & board definition) | Copyright (c) 2022 Xinyuan-LilyGO | MIT | [`LICENSE`](LICENSE) |
| **TFT_eSPI** (`v2.5.0`) | Bodmer (con componenti Adafruit_ILI9341 / Adafruit_GFX) | FreeBSD / MIT / BSD | [`firmware/lib/TFT_eSPI/license.txt`](firmware/lib/TFT_eSPI/license.txt) |
| **SensorLib** (`v0.2.0`) | Copyright (c) 2022 lewis he | MIT | [`firmware/lib/SensorLib/LICENSE`](firmware/lib/SensorLib/LICENSE) |
| **TouchLib** | Copyright (c) 2022 Micky | MIT | [`firmware/lib/TouchLib/LICENSE`](firmware/lib/TouchLib/LICENSE) |
| **RTClib** & **Adafruit BusIO** | Adafruit Industries | MIT | Installate esternamente via Arduino Library Manager / PlatformIO |
| **arduino-esp32** (`v2.0.14`) | Espressif Systems | Apache-2.0 / LGPL-2.1 | Core Arduino ESP32 |

---

## 📱 Dipendenze Companion App (`companion_app/`)

Consultare [`companion_app/pubspec.yaml`](companion_app/pubspec.yaml) per l'elenco esatto delle librerie Flutter/Dart utilizzate (`flutter_blue_plus`, `provider`, `shared_preferences`, `flutter_secure_storage`, `flutter_foreground_task`, `permission_handler`, `device_info_plus`, `flutter_colorpicker`, `image_picker`, `image`, `path_provider`, `cupertino_icons`), ciascuna distribuita secondo la propria licenza open-source su pub.dev.

---

## ⚡ Utility Flasher (`flasher/`)

* **esptool** (`v4.5.1` incluso nel pacchetto binario di release): Espressif Systems — GPL-2.0-or-later.
