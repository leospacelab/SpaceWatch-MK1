# 📱 SpaceLink Companion App (Flutter / Android)

Applicazione mobile Android di accompagnamento per lo smartwatch **SpaceWatch** (`io.github.leospacelab.spacelink`).

## ✨ Moduli Principali (`lib/` — 23 moduli Dart)
* **Connessione BLE (`ble_manager.dart`):** Client GATT (`flutter_blue_plus`), Service UUID `4fafc201-1fb5-459e-8fcc-c5c9c331914b`, MTU 512, auto-reconnect, coda TX serializzata e compatibilità sia con `"SpaceWatch"` sia con `"SmartClock"`.
* **Editor Layout 10 Pagine (`layout_editor.dart`):** Disposizione visuale a griglia 3x3, widget multi-blocco e D-Pad.
* **Sfondi & Colori (`background_gallery.dart`, `background_editor.dart`, `background_cache_manager.dart`, `theme_colors_screen.dart`):** Ritaglio, filtri, conversione RGB565 e trasferimento 100% BLE su LittleFS + palette temi in tempo reale.
* **Notifiche & Background (`notifications_screen.dart`, `notification_listener_manager.dart`, `background_service_manager.dart` + Kotlin nativo):** Regole per app, colori, pattern LED e `ForegroundService` persistente.
* **Home Assistant, Meteo & Stampanti 3D (`ha_screen.dart`, `ha_models.dart`, `ha_service_executor.dart`, `weather_service.dart`, `settings_manager.dart`):** Controllo domotico fino a 45 slot via Tailscale VPN (Token cifrato in Android KeyStore AES-256), rilevamento Bambu Lab / Klipper / OctoPrint / PrusaLink / Elegoo e meteo dual-channel.

## 🛠️ Compilazione Rapida
```bash
flutter pub get
flutter analyze
flutter build apk --release --build-name=1.0.0 --build-number=1
```

Per configurazione JDK/Gradle (`8.5` / AGP `8.2.0`), firma keystore e permessi Android, consulta [`../docs/APP_SETUP.md`](../docs/APP_SETUP.md) e [`../docs/AI_AGENT_GUIDE.md`](../docs/AI_AGENT_GUIDE.md).
