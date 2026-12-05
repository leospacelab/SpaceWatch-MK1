# Smartwatch Companion App - Project Context

Questo documento contiene il contesto architetturale, lo stack tecnologico e le funzionalità dell'app Flutter "Smartwatch Companion". Puoi fornire questo file a un'altra istanza IA per metterla immediatamente al corrente di come è strutturato il progetto.

## Stack Tecnologico
- **Framework:** Flutter (v 3.19.3) / Dart
- **Target OS:** Android
- **Build System Android:** 
  - `compileSdkVersion`: 34
  - `minSdkVersion`: 21
  - `targetSdkVersion`: 34
  - `ndkVersion`: 25.1.8937393 (Requisito di `flutter_blue_plus`)
  - **Gradle:** v8.5, AGP (Android Gradle Plugin) v8.2.0, eseguito su Java 21.

### Dipendenze Principali (`pubspec.yaml`)
- `flutter_blue_plus`: ^1.32.0 (Libreria Core per Bluetooth Low Energy GATT Client)
- `provider`: ^6.1.2 (State management e Dependency Injection)
- `shared_preferences`: ^2.2.2 (Archiviazione su disco delle preferenze locali)
- `cupertino_icons`: ^1.0.6

---

## Architettura del Progetto

L'applicazione Flutter agisce da **GATT Client (Central)** per interagire con uno smartwatch custom ESP32 (LilyGO T-Display-S3). Comunica esclusivamente via Bluetooth Low Energy (BLE), inviando comandi di configurazione e ricevendo dati di telemetria, soppiantando i vecchi controlli via rete Wi-Fi.

### 1. Livello Dati e Comunicazione

#### `BleManager` (`lib/ble_manager.dart`)
Questa classe funge da `ChangeNotifier` e gestisce centralmente tutto lo strato Bluetooth.
**Funzionalità implementate:**
- **Gestione Stato Adattatore:** Monitora se il Bluetooth è acceso o spento (`BluetoothAdapterState`).
- **Scansione & Scelta Dispositivi:** Scannerizza i dintorni, filtra per nome (o ID) i dispositivi smartwatch e permette la connessione associata (`connect(BluetoothDevice device)`).
- **Handshake e Discovery:** Una volta connesso, interroga le Service UUID e Characteristic UUID del GATT Server sull'ESP32.
- **Flusso TX (Trasmissione):** Fornisce metodi per scrivere stringhe e comandi bytes verso le caratteristiche riceventi dello smartwatch (es. sincronizzare l'ora o cambiare configurazioni).
- **Flusso RX (Ricezione/Notifiche):** Si mette in ascolto tramite `setNotifyValue(true)` sulle caratteristiche dello smartwatch che trasmettono dati. Aggiorna internamente una lista/stream di log o letture dei sensori per mostrarle alla UI.

#### `SettingsManager` (`lib/settings_manager.dart`)
Classe adibita allo storage persistente della companion app.
**Funzionalità implementate:**
- Inizializza `SharedPreferences`.
- Fornisce funzioni getter e setter asincrone per salvare le preferenze dell'utente (come i formati orari, le preferenze di connessione o il MAC address dell'ultimo smartwatch usato per riconnessione rapida).

### 2. Livello Interfaccia Utente (UI)

Il livello visivo sfrutta il pattern architetturale `Provider` per leggere i dati dal `BleManager` rigenerando solo i widget interessati in modo reattivo.

#### `HomeScreen` (`lib/home_screen.dart`)
Il main scaffold dell'app.
- Funge da contenitore Radice.
- Gestisce la navigazione orizzontale tramite una `BottomNavigationBar`.
- Alloca la memoria e decide se mostrare la tab Dashboard o la tab Impostazioni.

#### `HomeTab` (`lib/home_tab.dart`)
La dashboard principale per l'utente, costruita per reagire agli stati di `BleManager`.
- **Card Connessione:** Suggerisce all'utente l'ultimo device trovato o lo stato attuale (Ricerca, Connesso, Disconnesso).
- **Card Time Sync Action:** Espone un'azione rapida (es. `_buildTimeSyncCard`) per inviare l'Epoch time attuale del telefono e sincronizzare il RTC dello Smartwatch.
- **Card Log Console:** Tramite il metodo `_buildLogsCard(BuildContext context, BleManager manager)`, disegna una console testuale o una lista che stampa a schermo tutte le risposte asincrone (RX) ricevute o gli errori inviati dal microcontrollore.

#### `SettingsTab` (`lib/settings_tab.dart`)
Schermata secondaria dedicata specificamente alla personalizzazione.
- Legge/Scrive dal `SettingsManager`.
- Invia in differita agglomerati di impostazioni verso lo smartwatch.

---

## Peculiarità e Storico Risoluzione Bug
Se si riprende in mano il progetto e tenta la compilazione Android, tenere a mente che la codebase è stata esplicitamente riparata per aggirare il seguente comportamento:
- Android Studio include nativamente il JDK 21 compilando gli script gradle (dando luogo a eccezioni `Unsupported class file major version 65` se combinato col template originale di flutter).
- Al fine di compilarlo correttamente, i file in `android/build.gradle`, `android/settings.gradle` e il `gradle-wrapper` sono fissati ad **AGP 8.2.0** e **Gradle 8.5** per matchare la natura del JDK 21 e compilare il motore C++ nativo di `flutter_blue_plus` (impostando `ndkVersion` alla v25). Non declassare mai AGP sotto la v8 in questo ambiente.
