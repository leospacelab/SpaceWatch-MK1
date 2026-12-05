# 📱 Guida Compilazione, Firma & Permessi SpaceLink (`APP_SETUP.md`)

Questa guida spiega come compilare da sorgente l'applicazione Android **SpaceLink** (Flutter + Kotlin), firmarla con un proprio keystore di release e configurare correttamente i permessi Android sul telefono.

> Se vuoi solo installare l'app pronta all'uso senza compilare nulla, scarica **`SpaceLink-v1.0.0.apk`** dalla sezione **Releases** di GitHub.

---

## 🛠️ 1. Prerequisiti per Compilare da Sorgente

* **Flutter SDK:** `3.19.x` (testato su `3.19.3`, Dart SDK `>= 3.3.1 < 4.0.0`).
* **JDK:** **JDK 17** (o JDK 21) impostato in `JAVA_HOME` (la toolchain Gradle `8.5` / AGP `8.2.0` / Kotlin `1.8.22` richiede Java 17+; su Windows puoi opzionalmente decommentare `org.gradle.java.home` in `companion_app/android/gradle.properties`).
* **Android SDK & NDK:** Android SDK + NDK `25.1.8937393` (richiesto da `flutter_blue_plus`).
* **Solo su Windows — Modalità Sviluppatore:** i plugin Flutter richiedono il supporto ai symlink su Windows. Abilita **Impostazioni $\rightarrow$ Per sviluppatori $\rightarrow$ Modalità sviluppatore** (oppure esegui `start ms-settings:developers`).

---

## 🔐 2. Configurazione Firma Release (Keystore)

Per pubblicare aggiornamenti compatibili nel tempo e ridurre gli avvisi di Play Protect, genera un keystore `.jks` personale (da conservare **fuori** dal repository Git!):

1. Crea il keystore (esempio valido 10.000 giorni):
   ```bash
   keytool -genkeypair -v -keystore ../spacelink-release.jks -alias spacelink -keyalg RSA -keysize 2048 -validity 10000
   ```
2. Copia [`companion_app/android/key.properties.example`](../companion_app/android/key.properties.example) in `companion_app/android/key.properties` (già escluso da `.gitignore`) e compila i campi usando slash `/` nei percorsi:
   ```properties
   storePassword=LA_TUA_PASSWORD
   keyPassword=LA_TUA_PASSWORD
   keyAlias=spacelink
   storeFile=D:/percorso/sicuro/spacelink-release.jks
   ```
   *(Nota: evita il carattere `\` nelle password dei file `.properties`. Se `android/key.properties` è assente, Gradle usa automaticamente la chiave di debug locale solo per test di sviluppo.)*

---

## 🚀 3. Compilazione dell'APK

Dalla cartella `companion_app/`:
```bash
flutter pub get
flutter analyze
flutter build apk --release --build-name=1.0.0 --build-number=1
```
Il file compilato verrà generato in:
`companion_app/build/app/outputs/flutter-apk/app-release.apk`

Per verificarne il certificato di firma:
```bash
keytool -printcert -jarfile build/app/outputs/flutter-apk/app-release.apk
```

---

## 📲 4. Guida Permessi Android per l'Utente Finale

Dopo aver installato `SpaceLink-v1.0.0.apk`, concedi questi permessi per il funzionamento completo in background:

1. **Bluetooth & Dispositivi nelle Vicinanze (`BLUETOOTH_SCAN`, `BLUETOOTH_CONNECT`):**
   - Indispensabile su Android 12+ per rilevare e mantenere connesso **SpaceWatch** via BLE senza richiedere il GPS attivo.
   - Su Android $\le 11$, Android richiede il permesso di **Posizione** per eseguire la scansione BLE.
2. **Accesso alle Notifiche (`SpaceLink Notification Service`):**
   - Dalla scheda **Notifiche** dell'app, tocca il pulsante di attivazione per aprire *Accesso alle notifiche* di sistema e abilita **SpaceLink Notification Service**.
   - Puoi scegliere esattamente quali app inoltrare, colore bordo e pattern LED.
3. **Batteria Senza Restrizioni & Foreground Service:**
   - Nella scheda **Impostazioni** di SpaceLink, disattiva l'ottimizzazione batteria (*Senza restrizioni*) per impedire a Android / Samsung OneUI / Xiaomi MIUI / Huawei EMUI di chiudere il ponte BLE $\leftrightarrow$ Home Assistant quando lo schermo è spento.
   - Su dispositivi Samsung/Xiaomi/Huawei verifica anche che **Avvio automatico** e **Attività in background** siano consentiti sia per **SpaceLink** sia per **Tailscale**.
4. **Tailscale VPN (solo se usi Home Assistant fuori casa):**
   - Installa l'app **Tailscale** da Play Store e accedi alla stessa rete del tuo server Home Assistant (vedi [`HOME_ASSISTANT_GUIDE.md`](HOME_ASSISTANT_GUIDE.md)).

