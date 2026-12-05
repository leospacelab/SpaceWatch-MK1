# 🏠 Guida Home Assistant, Tailscale VPN & Stampanti 3D (`HOME_ASSISTANT_GUIDE.md`)

Questa guida spiega come collegare **SpaceWatch** e **SpaceLink** alla tua istanza **Home Assistant** per controllare dispositivi domotici e monitorare stampanti 3D sia da casa sia fuori casa (in 4G/5G), **senza aprire nessuna porta sul router**.

---

## 🔐 1. Architettura Sicura a Ponte (BLE $\leftrightarrow$ Tailscale VPN)

```mermaid
flowchart LR
    W["SpaceWatch (ESP32-S3)"] -- "BLE GATT (Zero Wi-Fi)" --> A["SpaceLink (App Android)"]
    A -- "Tunnel VPN WireGuard (Tailscale) + Bearer Token" --> HA["Server Home Assistant (CasaOS / HAOS / Docker)"]
    HA --- D["Luci, Prese, Clima, Serrature, Meteo, Stampanti 3D"]
```

* **Zero Wi-Fi sull'orologio:** SpaceWatch comunica solo via Bluetooth Low Energy con lo smartphone, preservando la batteria LiPo.
* **Zero porte esposte su Internet:** SpaceLink inoltra le richieste REST (`/api/states`, `/api/services/...`) attraverso il tunnel cifrato **Tailscale** (`100.x.y.z:8123` o hostname MagicDNS `.ts.net`).
* **Sicurezza Token & TLS:**
  * Il *Long-Lived Access Token* è cifrato localmente nell'**Android KeyStore hardware (AES-256)** tramite `flutter_secure_storage`.
  * `HaServiceExecutor` gestisce automaticamente un timeout di `8s` con retry in 4G/5G (per assorbire il risveglio dei relay DERP di Tailscale) e verifica rigorosamente i certificati TLS sugli host HTTPS pubblici, consentendo certificati self-signed solo su reti locali/VPN private (`100.64.0.0/10`, `192.168.x.x`, `10.x.x.x`, `.local`).

---

## 🖥️ 2. Configurazione su Home Assistant

### Passo 1 — Installa Tailscale sull'host Home Assistant
* **Home Assistant OS (HAOS):** installa l'Add-on ufficiale **Tailscale** dallo Store degli Add-on, avvialo e accedi con il tuo account Tailscale (Google/GitHub/Apple).
* **CasaOS / Linux / Docker:** installa `tailscale` sul server host (`curl -fsSL https://tailscale.com/install.sh | sh && sudo tailscale up`).
* Prendi nota dell'**IP Tailscale** assegnato al tuo server nella dashboard Tailscale (formato `100.x.y.z`). L'URL di Home Assistant sarà di norma:
  `http://100.x.y.z:8123` (oppure `https://<nome-nodo>.<tailnet>.ts.net` se usi `tailscale serve`).

### Passo 2 — Crea un Long-Lived Access Token
1. Apri Home Assistant nel browser e clicca sul tuo **Profilo Utente** (in basso a sinistra nella barra laterale).
2. Scorri fino alla scheda **Sicurezza** $\rightarrow$ **Token di accesso a lunga durata** (*Long-Lived Access Tokens*).
3. Clicca su **Crea token**, assegnagli un nome (es. `SpaceLink Smartwatch`) e **copia subito il token generato** (non verrà mostrato una seconda volta).

---

## 📱 3. Configurazione nell'App SpaceLink

### 3.1 Connessione & Tailscale Helper
1. Installa l'app **Tailscale** sul tuo smartphone Android e accedi allo **stesso account** usato sul server Home Assistant, attivando la VPN.
2. Apri **SpaceLink** $\rightarrow$ scheda **Domotica / Home Assistant**.
3. Inserisci:
   * **URL Home Assistant:** `http://100.x.y.z:8123` (oppure l'URL locale `http://homeassistant.local:8123` se usi l'orologio solo in LAN domestica).
   * **Long-Lived Access Token:** incolla il token copiato al Passo 2.
4. Premi **Salva** e poi **Test Connessione**:
   * Se vedi il banner verde di conferma, SpaceLink comunica correttamente con Home Assistant.
   * Se l'endpoint è un indirizzo Tailscale e la VPN risulta spenta, SpaceLink mostra un avviso mirato con il pulsante rapido **Apri Tailscale** e ti permette di attivare **Avvio Automatico Tailscale** per aprire automaticamente l'app VPN in caso di mancata risposta.

### 3.2 Selezione Dispositivi & Domini Supportati (fino a 45 Slot)
Premi il pulsante di ricerca/aggiornamento dispositivi in SpaceLink per importare automaticamente le entità da `/api/states`. Sono supportati fino a **45 slot configurabili** (`0..44`) nei seguenti domini:

| Dominio Home Assistant | Azioni supportate su SpaceWatch |
|:---|:---|
| `light` | Accensione / Spegnimento / Toggle |
| `switch` | Presa / Relè On / Off / Toggle |
| `cover` | Tapparelle / Tende / Basculanti (Apri / Chiudi / Stop) |
| `climate` | Termostati e Climatizzatori |
| `scene` | Attivazione scene |
| `script` | Avvio script personalizzati |
| `button` / `input_button` | Pulsanti istantanei e trigger (es. apri-porta **Ring Intercom**) |
| `lock` | Serrature smart e citofoni |

* **Meteo prioritario:** se su Home Assistant è presente un'entità `weather.*`, SpaceLink legge temperatura e condizioni direttamente dal tuo server (passando automaticamente a `api.open-meteo.com` come fallback se offline).

---

## 🖨️ 4. Monitoraggio & Controllo Stampanti 3D

SpaceLink rileva automaticamente da Home Assistant le entità delle principali integrazioni 3D:
* **Bambu Lab** (`ha-bambulab` — riconoscimento automatico per prefissi `p2s_`, `p1s_`, `p1p_`, `x1c_`, `x1e_`, `a1m_`, `a1_` con copertina modello e telemetria AMS)
* **Klipper / Moonraker**, **OctoPrint**, **PrusaLink**, **Elegoo (SDCP)**, **Creality / Ender**
* **Prefissi custom:** se la tua integrazione usa nomi entità personalizzati, puoi aggiungere manualmente i prefissi nella scheda Stampanti 3D di SpaceLink.

### Modalità Cloud Monitor vs LAN Mode (Bambu Lab)
* **`Stampante 3D - Monitor Cloud` (`W_3D_PRINTER_CLOUD = 15`, 3x2 fullscreen):** dashboard di sola lettura con progresso, stato, temperature, layer, ETA, copertina pezzo e stato essiccante AMS. Ideale quando usi Bambu Lab in modalità Cloud standard (le API cloud Bambu non consentono comandi remoti di pausa/stop).
* **`Stampante 3D - Controllo LAN` (`W_3D_PRINTER_FULL = 16`, 3x2 fullscreen):** sblocca direttamente dallo smartwatch i pulsanti **Pausa**, **Riprendi** e **Stop** (richiede stampante configurata in **LAN Mode** su Home Assistant / Klipper / OctoPrint).
* **Widget modulari singoli (per composizioni personalizzate):** Modello + Progresso (`3x1`), ETA + Stato (`2x1`), Modello + Stato (`2x1`), Temperature Ugello/Piatto (`1x1`), Layer (`1x1`), Temperatura AMS (`1x1`), Umidità AMS (`1x1`) e Colonna Multi-Temp (`1x3`).

---

## 🧩 5. Posizionamento dei Widget sullo Smartwatch (`LayoutEditor`)

1. Apri l'editor di layout di **SpaceLink** (fino a **10 pagine** configurabili).
2. Seleziona una pagina e tocca una cella della griglia **3x3** per inserire:
   * I tuoi slot domotici Home Assistant (`1x1`, `2x1` o `3x1`, con etichetta e icona personalizzabili).
   * La dashboard Stampante 3D fullscreen (`3x2`) o i singoli widget granulari di telemetria.
3. Premi **Salva Layout**: SpaceLink trasmette via BLE sia la matrice delle pagine (`SAVE_LAYOUT`) sia i metadati dei singoli widget domotici (`HA_CFG`), rendendoli subito operativi su SpaceWatch con conferma di esecuzione (`HA_ACK`).

---

## ❓ Risoluzione Problemi Rapida

* **Funziona sotto Wi-Fi di casa ma non in 4G/5G:** verifica che sull'app **Tailscale** dello smartphone il tunnel sia connesso, controlla che su Android il risparmio energetico non chiuda in background né **Tailscale** né **SpaceLink**, e verifica che l'URL inserito punti all'IP Tailscale `100.x.y.z:8123` (non all'IP LAN `192.168.x.x`!).
* **Stampante non trovata automaticamente:** verifica che le entità della stampante siano abilitate in Home Assistant (in particolare sensori stato/progresso/temperature) oppure aggiungi il prefisso radice delle entità nei **Prefissi Personalizzati** in SpaceLink.
* **Ring Intercom non compare tra i dispositivi:** in Home Assistant (*Impostazioni $\rightarrow$ Dispositivi $\rightarrow$ Ring*), assicurati che l'entità `button` o `lock` di apertura porta sia abilitata e visibile.

