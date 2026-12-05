import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:image/image.dart' as img;
import 'package:shared_preferences/shared_preferences.dart';
import 'ble_manager.dart';
import 'background_service_manager.dart';
import 'notification_listener_manager.dart';
import 'ha_models.dart';
import 'ha_service_executor.dart';
import 'notification_models.dart';
import 'weather_service.dart';

class SettingsManager extends ChangeNotifier {
  final BleManager bleManager;
  late SharedPreferences _prefs;
  final FlutterSecureStorage _secureStorage = const FlutterSecureStorage(
    aOptions: AndroidOptions(
      encryptedSharedPreferences: true,
    ),
  );
  StreamSubscription<Map<String, String>>? _settingsSub;
  StreamSubscription<void>? _colorsSub;
  StreamSubscription<int>? _haTriggerSub;
  StreamSubscription<String>? _printerCmdSub;
  StreamSubscription<InterceptedNotification>? _notifSub;
  VoidCallback? _bleStateListener;
  BleConnectionState? _lastObservedBleState;
  Timer? _weatherPollTimer;

  // --- Meteo Telemetria (FASE 22.1) ---
  WeatherData? activeWeather;
  bool isFetchingWeather = false;

  // --- Firmware NVS keys ---
  int timeout = 15000;
  bool is24h = true;
  int pwrMode = 1;       // 0=Standby Completo (Sleep), 1=Bilanciato / Eco (Consigliata), 2=Prestazioni / Always-On (FASE 38)
  bool bleAlwaysOn = true;
  int wakeMode = 0;      // 0=Entrambi (Pulsante + Touch), 1=Solo Pulsante, 2=Solo Touch (FASE 30)
  int lang = 0;          // 0=English, 1=Italiano
  int tzIdx = 1;         // index into availableTimezones[]
  bool screenDx = false;
  int blockRad = 0;
  int blockGap = 2;
  int sysFont = 0;
  int blockAlpha = 255;

  // Theme Colors (hex strings)
  String tLineV2 = '#00FFD0';
  String tBgV2 = '#262626';
  String tSbgV2 = '#000000';
  String tTextV2 = '#FFFFFF';

  // --- Home Assistant Configuration (Fase 2.4 & FASE 23.3) ---
  String haUrl = '';
  String haToken = '';
  List<HaWatchWidget> haWidgets = [];
  bool autoOpenTailscale = false;

  // --- 3D Printers Configuration (Fase 19 & 32.5) ---
  List<HaPrinter> printers = [];
  String? selectedPrinterId;
  List<String> customPrinterPrefixes = [];
  bool isFetchingPrinters = false;
  Timer? _printerPollTimer;
  String? _lastCoverUrlSent;

  HaPrinter? get activePrinter {
    if (printers.isEmpty) return null;
    if (selectedPrinterId != null) {
      try {
        return printers.firstWhere((p) => p.id == selectedPrinterId);
      } catch (_) {}
    }
    return printers.first;
  }

  // --- Background Service (Fase 8.1) ---
  bool backgroundServiceEnabled = true;

  // --- Notification Configurations (Fase 16.2) ---
  // --- Notification Configurations (Fase 16.2 & 49.4) ---
  Map<String, AppNotificationConfig> notificationConfigs = {};
  final List<Map<String, dynamic>> _pendingNotifications = [];

  // --- UI & Accessibilità: Tema e Lingua (FASE 24.2 & 24.3) ---
  String appLanguage = 'it'; // 'it' | 'en'
  ThemeMode appThemeMode = ThemeMode.dark; // ThemeMode.dark | ThemeMode.light | ThemeMode.system

  bool _isLoaded = false;
  bool get isLoaded => _isLoaded;

  bool _watchSynced = false;
  bool get watchSynced => _watchSynced;

  SettingsManager({required this.bleManager}) {
    _loadPrefs();
    _settingsSub = bleManager.onSettingsReceived.listen(_onWatchSettings);
    _colorsSub = bleManager.onColorsReceived.listen((_) => _onWatchColors());
    _haTriggerSub = bleManager.onHaTrigger.listen(_onHaTrigger);
    _printerCmdSub = bleManager.onPrinterCmd.listen(_onPrinterCmd);

    // Bridge notifiche OS permanente (attivo finché l'app/servizio vive)
    _notifSub = NotificationListenerManager.onNotificationReceived.listen(_onNotificationReceived);

    // Gestione reattiva dello stato BLE e Foreground Service permanente
    _bleStateListener = _handleBleStateChanged;
    bleManager.addListener(_bleStateListener!);
  }

  void _onNotificationReceived(InterceptedNotification notif) async {
    // Invia solo se lo smartwatch è connesso
    // Consegna immediata se connesso, altrimenti accoda e sollecita riconnessione (FASE 49.4)

    final cfg = notificationConfigs[notif.packageName];
    if (cfg == null || !cfg.enabled) return;

    String payloadText;
    if (cfg.useCustomText && cfg.customText.isNotEmpty) {
      payloadText = cfg.customText;
    } else {
      final t = notif.title.trim();
      final b = notif.text.trim();
      if (t.isNotEmpty && b.isNotEmpty) {
        payloadText = '$t: $b';
      } else if (b.isNotEmpty) {
        payloadText = b;
      } else if (t.isNotEmpty) {
        payloadText = t;
      } else {
        payloadText = 'Nuova notifica da ${cfg.appName}';
      }
    }

    if (bleManager.connectionState != BleConnectionState.connected) {
      if (_pendingNotifications.length >= 5) {
        _pendingNotifications.removeAt(0);
      }
      _pendingNotifications.add({
        'appName': cfg.appName,
        'hexColor': cfg.hexColor,
        'ledPattern': cfg.ledPattern,
        'durationSec': cfg.durationSec,
        'text': payloadText,
        'timestamp': DateTime.now().millisecondsSinceEpoch,
      });
      bleManager.addLog('Notifica in coda [${cfg.appName}] (in attesa BLE): $payloadText');
      bleManager.wakeUpAndReconnectImmediately();
      return;
    }

    debugPrint('[Background Notification Bridge] Invio per ${cfg.appName}: $payloadText');
    bleManager.addLog('Notifica [${cfg.appName}]: $payloadText');
    await bleManager.sendNotificationToWatch(
      hexColor: cfg.hexColor,
      ledPattern: cfg.ledPattern,
      durationSec: cfg.durationSec,
      text: payloadText,
    );
  }

  /// Invia una notifica di test allo smartwatch per collaudare colore bordo, pattern LED e durata (FASE 49.4)
  Future<bool> sendTestNotification({AppNotificationConfig? config}) async {
    final String hexColor = config?.hexColor ?? '#00FFD0';
    final int ledPattern = config?.ledPattern ?? 1;
    final int durationSec = config?.durationSec ?? 10;
    final String appName = config?.appName ?? 'SpaceLink';
    final String text = (config != null && config.useCustomText && config.customText.isNotEmpty)
        ? config.customText
        : 'Test notifica $appName - Notifiche attive!';

    if (bleManager.connectionState != BleConnectionState.connected) {
      if (_pendingNotifications.length >= 5) {
        _pendingNotifications.removeAt(0);
      }
      _pendingNotifications.add({
        'appName': appName,
        'hexColor': hexColor,
        'ledPattern': ledPattern,
        'durationSec': durationSec,
        'text': text,
        'timestamp': DateTime.now().millisecondsSinceEpoch,
      });
      bleManager.addLog('Test notifica [$appName] messo in coda (in attesa di connessione BLE)');
      bleManager.wakeUpAndReconnectImmediately();
      return false;
    }

    bleManager.addLog('Invio Test Notifica [$appName]: $text');
    await bleManager.sendNotificationToWatch(
      hexColor: hexColor,
      ledPattern: ledPattern,
      durationSec: durationSec,
      text: text,
    );
    return true;
  }

  void _handleBleStateChanged() async {
    if (!backgroundServiceEnabled) {
      if (await BackgroundServiceManager.isRunning()) {
        await BackgroundServiceManager.stopService();
      }
      return;
    }

    final currentState = bleManager.connectionState;
    if (currentState == _lastObservedBleState) return;
    _lastObservedBleState = currentState;

    if (currentState == BleConnectionState.connected) {
      final name = bleManager.connectedDevice?.platformName.isNotEmpty == true 
          ? bleManager.connectedDevice!.platformName 
          : 'Smartwatch';
      await BackgroundServiceManager.startService(
        statusText: 'Connesso a $name (Attivo in background)',
      );

      // FASE 49.4: Svuota subito eventuali notifiche ricevute mentre l'orologio era in Standby Sleep (0) o disconnesso
      if (_pendingNotifications.isNotEmpty) {
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        final toSend = List<Map<String, dynamic>>.from(_pendingNotifications);
        _pendingNotifications.clear();
        for (final item in toSend) {
          final ts = (item['timestamp'] as int?) ?? nowMs;
          // Inoltra notifiche ricevute negli ultimi 30 minuti
          if (nowMs - ts <= 1800000) {
            await Future.delayed(const Duration(milliseconds: 80));
            bleManager.addLog('Consegna notifica in coda [${item['appName']}]: ${item['text']}');
            await bleManager.sendNotificationToWatch(
              hexColor: item['hexColor'] as String,
              ledPattern: item['ledPattern'] as int,
              durationSec: item['durationSec'] as int,
              text: item['text'] as String,
            );
          }
        }
      }

      // Sincronizza i widget domotici all'avvenuta connessione con pacing a 30ms per non intasare il buffer BLE
      if (haWidgets.isNotEmpty) {
        for (var w in haWidgets) {
          await bleManager.sendHaSlotConfig(
            slotId: w.slotId,
            label: w.label,
            iconId: w.iconId,
            spanCols: w.spanCols,
            spanRows: w.spanRows,
          );
          // Micro-delay asincrono tra uno slot e l'altro per consentire all'ESP32 di elaborare il pacchetto
          await Future.delayed(const Duration(milliseconds: 30));
        }
      }

      // FASE 22.1: Sincronizza il meteo all'avvenuta connessione
      if (activeWeather != null) {
        await Future.delayed(const Duration(milliseconds: 50));
        await bleManager.sendWeatherData(
          temp: activeWeather!.temp,
          conditionId: activeWeather!.conditionId,
          tempMin: activeWeather!.tempMin,
          tempMax: activeWeather!.tempMax,
          city: activeWeather!.city,
        );
      } else {
        fetchWeather();
      }

      // FASE 27/28: Sincronizza la telemetria della stampante 3D all'avvenuta connessione (anche se Idle per mostrare temperature live ed uscire da "In attesa companion")
      _lastCoverUrlSent = null; // FASE 31.3: Reset cache per garantire re-invio thumbnail a nuovo boot/connessione smartwatch
      final curPrn = activePrinter;
      if (curPrn != null) {
        await Future.delayed(const Duration(milliseconds: 50));
        await bleManager.sendPrinterTelemetry(curPrn.toTelemetryString());
        if (curPrn.isActive) {
          _checkAndSendThumbnail(curPrn);
          startPrinterTelemetryStream();
        }
      } else if (haUrl.trim().isNotEmpty && haToken.trim().isNotEmpty) {
        fetchPrinters();
      }
    } else if (currentState == BleConnectionState.connecting) {
      await BackgroundServiceManager.startService(
        statusText: 'Riconnessione allo smartwatch in corso...',
      );
    } else if (currentState == BleConnectionState.disconnected) {
      if (await BackgroundServiceManager.isRunning()) {
        await BackgroundServiceManager.updateNotification(
          statusText: 'In attesa di connessione Smartwatch...',
        );
      }
    }
  }

  Future<void> _loadPrefs() async {
    _prefs = await SharedPreferences.getInstance();
    
    timeout = _prefs.getInt('timeout') ?? 15000;
    is24h = _prefs.getBool('is24h') ?? true;
    pwrMode = _prefs.getInt('pwr_mode') ?? ((_prefs.getBool('ble_aon') ?? true) ? 1 : 0);
    bleAlwaysOn = (pwrMode != 0);
    wakeMode = _prefs.getInt('wake_mode') ?? 0;
    lang = _prefs.getInt('lang') ?? 0;
    tzIdx = _prefs.getInt('tz_idx') ?? 1;
    screenDx = _prefs.getBool('screen_dx') ?? false;
    blockRad = _prefs.getInt('block_rad') ?? 0;
    blockGap = _prefs.getInt('block_gap') ?? 2;
    sysFont = _prefs.getInt('sys_font') ?? 0;
    blockAlpha = _prefs.getInt('block_alpha') ?? 255;
    
    tLineV2 = BleManager.normalizeRgb565Hex(_prefs.getString('t_line_v2') ?? '#00FFD0');
    tBgV2 = BleManager.normalizeRgb565Hex(_prefs.getString('t_bg_v2') ?? '#262626');
    tSbgV2 = BleManager.normalizeRgb565Hex(_prefs.getString('t_sbg_v2') ?? '#000000');
    tTextV2 = BleManager.normalizeRgb565Hex(_prefs.getString('t_text_v2') ?? '#FFFFFF');

    // FASE 42.1: Pre-popola activeColors e la palette memorizzata in cache
    bleManager.activeColors['t_line_v2'] ??= tLineV2;
    bleManager.activeColors['t_bg_v2'] ??= tBgV2;
    bleManager.activeColors['t_sbg_v2'] ??= tSbgV2;
    bleManager.activeColors['t_text_v2'] ??= tTextV2;

    final rawPalette = _prefs.getString('cached_watch_palette');
    if (rawPalette != null && rawPalette.isNotEmpty && bleManager.availableColors.isEmpty) {
      try {
        final List<dynamic> decoded = jsonDecode(rawPalette);
        bleManager.availableColors = decoded.map((e) => {
          'name': (e['name'] ?? '').toString(),
          'hex': BleManager.normalizeRgb565Hex((e['hex'] ?? '#FFFFFF').toString()),
        }).toList();
      } catch (_) {}
    }

    // Carica Home Assistant settings (FASE 18.3: KeyStore & migrazione trasparente)
    haUrl = _prefs.getString('ha_url') ?? '';
    final legacyToken = _prefs.getString('ha_token');
    if (legacyToken != null && legacyToken.isNotEmpty) {
      // Migrazione automatica trasparente da SharedPreferences al KeyStore crittografato
      await _secureStorage.write(key: 'ha_token_secure', value: legacyToken.trim());
      await _prefs.remove('ha_token'); // Eliminazione immediata della chiave in chiaro
      haToken = legacyToken.trim();
      debugPrint('[SettingsManager] Token HA migrato con successo in Android KeyStore (AES-256)');
    } else {
      haToken = (await _secureStorage.read(key: 'ha_token_secure')) ?? '';
    }
    final rawWidgets = _prefs.getString('ha_widgets') ?? '';
    haWidgets = HaWatchWidget.decodeList(rawWidgets);
    autoOpenTailscale = _prefs.getBool('auto_open_tailscale') ?? false;

    // Carica 3D printer selezionata e prefissi manuali (FASE 19 & 32.5)
    selectedPrinterId = _prefs.getString('selected_printer_id');
    customPrinterPrefixes = _prefs.getStringList('custom_printer_prefixes') ?? [];

    // Carica Background Service flag
    backgroundServiceEnabled = _prefs.getBool('bg_service_enabled') ?? true;

    // Carica Notification Configurations (Fase 16.2)
    final rawNotifs = _prefs.getString('notification_configs') ?? '{}';
    try {
      final decoded = jsonDecode(rawNotifs) as Map<String, dynamic>;
      notificationConfigs = decoded.map(
        (key, value) => MapEntry(key, AppNotificationConfig.fromMap(value as Map<String, dynamic>)),
      );
    } catch (_) {
      notificationConfigs = {};
    }

    // Carica Lingua e Tema (FASE 24.2 & 24.3)
    appLanguage = _prefs.getString('app_language') ?? 'it';
    final themeStr = _prefs.getString('app_theme_mode') ?? 'dark';
    if (themeStr == 'light') {
      appThemeMode = ThemeMode.light;
    } else if (themeStr == 'system') {
      appThemeMode = ThemeMode.system;
    } else {
      appThemeMode = ThemeMode.dark;
    }

    _isLoaded = true;
    notifyListeners();

    // Avvia automaticamente il recupero telemetria stampanti se le credenziali sono presenti
    if (haUrl.trim().isNotEmpty && haToken.trim().isNotEmpty) {
      fetchPrinters();
    }

    // FASE 22.1: Ripristina meteo memorizzato e avvia polling ogni 30 minuti
    final cachedWeatherJson = _prefs.getString('cached_weather');
    if (cachedWeatherJson != null && cachedWeatherJson.isNotEmpty) {
      try {
        activeWeather = WeatherData.fromMap(jsonDecode(cachedWeatherJson));
      } catch (_) {}
    }
    _weatherPollTimer = Timer.periodic(const Duration(minutes: 30), (_) => fetchWeather());
    fetchWeather();

    // Sincronizza lo stato della notifica persistente con lo stato BLE effettivo all'avvio
    if (backgroundServiceEnabled) {
      if (bleManager.connectionState == BleConnectionState.disconnected) {
        if (await BackgroundServiceManager.isRunning()) {
          await BackgroundServiceManager.updateNotification(
            statusText: 'In attesa di connessione Smartwatch...',
          );
        }
      }
    }
  }

  Future<void> setBackgroundServiceEnabled(bool enabled) async {
    backgroundServiceEnabled = enabled;
    await _prefs.setBool('bg_service_enabled', enabled);
    notifyListeners();
  }

  /// Called when the watch sends its current settings via BLE
  void _onWatchSettings(Map<String, String> settings) {
    if (settings.containsKey('timeout')) {
      timeout = int.tryParse(settings['timeout']!) ?? timeout;
    }
    if (settings.containsKey('is24h')) {
      is24h = settings['is24h'] == '1';
    }
    if (settings.containsKey('pwr_mode')) {
      pwrMode = int.tryParse(settings['pwr_mode']!) ?? pwrMode;
      bleAlwaysOn = (pwrMode != 0);
    } else if (settings.containsKey('ble_aon')) {
      bleAlwaysOn = settings['ble_aon'] == '1';
      pwrMode = bleAlwaysOn ? 1 : 0;
    }
    if (settings.containsKey('wake_mode')) {
      wakeMode = int.tryParse(settings['wake_mode']!) ?? wakeMode;
    }
    if (settings.containsKey('lang')) {
      lang = int.tryParse(settings['lang']!) ?? lang;
    }
    if (settings.containsKey('tz_idx')) {
      tzIdx = int.tryParse(settings['tz_idx']!) ?? tzIdx;
    }
    if (settings.containsKey('screen_dx')) {
      screenDx = settings['screen_dx'] == '1';
    }
    if (settings.containsKey('block_rad')) {
      blockRad = int.tryParse(settings['block_rad']!) ?? blockRad;
    }
    if (settings.containsKey('block_gap')) {
      blockGap = int.tryParse(settings['block_gap']!) ?? blockGap;
    }
    if (settings.containsKey('sys_font')) {
      sysFont = int.tryParse(settings['sys_font']!) ?? sysFont;
    }
    if (settings.containsKey('block_alpha')) {
      blockAlpha = int.tryParse(settings['block_alpha']!) ?? blockAlpha;
    }
    if (settings.containsKey('t_line_v2')) tLineV2 = BleManager.normalizeRgb565Hex(settings['t_line_v2']!);
    if (settings.containsKey('t_bg_v2')) tBgV2 = BleManager.normalizeRgb565Hex(settings['t_bg_v2']!);
    if (settings.containsKey('t_sbg_v2')) tSbgV2 = BleManager.normalizeRgb565Hex(settings['t_sbg_v2']!);
    if (settings.containsKey('t_text_v2')) tTextV2 = BleManager.normalizeRgb565Hex(settings['t_text_v2']!);


    // Persist locally
    _persistAll();
    _watchSynced = true;
    notifyListeners();
  }

  /// FASE 42.1: Sincronizza in tempo reale i colori attivi e la palette ricevuti da GET_COLORS / ACTIVE_COLORS
  void _onWatchColors() {
    if (!_isLoaded) return;
    final act = bleManager.activeColors;
    bool changed = false;
    if (act.containsKey('t_line_v2') && act['t_line_v2']!.isNotEmpty) {
      final v = BleManager.normalizeRgb565Hex(act['t_line_v2']!);
      if (tLineV2 != v) { tLineV2 = v; changed = true; }
    }
    if (act.containsKey('t_bg_v2') && act['t_bg_v2']!.isNotEmpty) {
      final v = BleManager.normalizeRgb565Hex(act['t_bg_v2']!);
      if (tBgV2 != v) { tBgV2 = v; changed = true; }
    }
    if (act.containsKey('t_sbg_v2') && act['t_sbg_v2']!.isNotEmpty) {
      final v = BleManager.normalizeRgb565Hex(act['t_sbg_v2']!);
      if (tSbgV2 != v) { tSbgV2 = v; changed = true; }
    }
    if (act.containsKey('t_text_v2') && act['t_text_v2']!.isNotEmpty) {
      final v = BleManager.normalizeRgb565Hex(act['t_text_v2']!);
      if (tTextV2 != v) { tTextV2 = v; changed = true; }
    }
    if (bleManager.availableColors.isNotEmpty) {
      _prefs.setString('cached_watch_palette', jsonEncode(bleManager.availableColors));
    }
    if (changed) {
      _prefs.setString('t_line_v2', tLineV2);
      _prefs.setString('t_bg_v2', tBgV2);
      _prefs.setString('t_sbg_v2', tSbgV2);
      _prefs.setString('t_text_v2', tTextV2);
      notifyListeners();
    }
  }

  Future<void> _persistAll() async {
    await _prefs.setInt('timeout', timeout);
    await _prefs.setBool('is24h', is24h);
    await _prefs.setInt('pwr_mode', pwrMode);
    await _prefs.setBool('ble_aon', bleAlwaysOn);
    await _prefs.setInt('wake_mode', wakeMode);
    await _prefs.setInt('lang', lang);
    await _prefs.setInt('tz_idx', tzIdx);
    await _prefs.setBool('screen_dx', screenDx);
    await _prefs.setInt('block_rad', blockRad);
    await _prefs.setInt('block_gap', blockGap);
    await _prefs.setInt('sys_font', sysFont);
    await _prefs.setInt('block_alpha', blockAlpha);
    await _prefs.setString('t_line_v2', tLineV2);
    await _prefs.setString('t_bg_v2', tBgV2);
    await _prefs.setString('t_sbg_v2', tSbgV2);
    await _prefs.setString('t_text_v2', tTextV2);
  }

  Future<void> _sendSetting(String key, String value) async {
    bleManager.sendCommand("SET:$key:$value");
    notifyListeners();
  }

  // --- Setters ---
  void setTimeout(int v) {
    timeout = v;
    _prefs.setInt('timeout', v);
    _sendSetting('timeout', v.toString());
  }

  void setIs24h(bool v) {
    is24h = v;
    _prefs.setBool('is24h', v);
    _sendSetting('is24h', v ? '1' : '0');
  }

  void setPwrMode(int v) {
    pwrMode = v;
    bleAlwaysOn = (v != 0);
    _prefs.setInt('pwr_mode', v);
    _prefs.setBool('ble_aon', bleAlwaysOn);
    bleManager.sendCommand("SET_PWR_MODE:$v");
    notifyListeners();
  }

  void setBleAlwaysOn(bool v) {
    setPwrMode(v ? 1 : 0);
  }

  void setWakeMode(int v) {
    wakeMode = v;
    _prefs.setInt('wake_mode', v);
    _sendSetting('wake_mode', v.toString());
    notifyListeners();
  }

  void setLang(int v) {
    lang = v;
    _prefs.setInt('lang', v);
    _sendSetting('lang', v.toString());
  }

  void setTzIdx(int v) {
    tzIdx = v;
    _prefs.setInt('tz_idx', v);
    _sendSetting('tz_idx', v.toString());
  }

  void setScreenDx(bool v) {
    screenDx = v;
    _prefs.setBool('screen_dx', v);
    _sendSetting('screen_dx', v ? '1' : '0');
  }

  void setBlockRad(int v, {bool sendBle = false}) {
    blockRad = v;
    _prefs.setInt('block_rad', v);
    if (sendBle) {
      _sendSetting('block_rad', v.toString());
    } else {
      notifyListeners();
    }
  }

  void setBlockGap(int v, {bool sendBle = false}) {
    blockGap = v;
    _prefs.setInt('block_gap', v);
    if (sendBle) {
      _sendSetting('block_gap', v.toString());
    } else {
      notifyListeners();
    }
  }

  void setSysFont(int v) {
    sysFont = v;
    _prefs.setInt('sys_font', v);
    _sendSetting('sys_font', v.toString());
  }

  void setBlockAlpha(int v, {bool sendBle = false}) {
    blockAlpha = v;
    _prefs.setInt('block_alpha', v);
    if (sendBle) {
      _sendSetting('block_alpha', v.toString());
    } else {
      notifyListeners();
    }
  }

  /// Invia la configurazione grafica completa allo smartwatch in un unico comando atomico su "Salva su Smartwatch"
  Future<void> sendBlockSettingsToWatch() async {
    await bleManager.sendCommand("SET_BLOCK_CFG:$blockRad:$blockGap:$blockAlpha");
  }

  Color _parseHex(String hex, Color fallback) {
    try {
      final clean = hex.replaceAll('#', '').trim();
      if (clean.length == 6) return Color(int.parse('FF$clean', radix: 16));
      if (clean.length == 8) return Color(int.parse(clean, radix: 16));
    } catch (_) {}
    return fallback;
  }

  Color get themeLineColor => _parseHex(tLineV2, const Color(0xFF00FFD0));
  Color get themeBgColor => _parseHex(tBgV2, const Color(0xFF262626));
  Color get themeScreenBgColor => _parseHex(tSbgV2, const Color(0xFF000000));
  Color get themeTextColor => _parseHex(tTextV2, const Color(0xFFFFFFFF));

  void setColorSetting(String key, String hexColor) {
    final normHex = BleManager.normalizeRgb565Hex(hexColor);
    switch (key) {
      case 't_line_v2': tLineV2 = normHex; break;
      case 't_bg_v2': tBgV2 = normHex; break;
      case 't_sbg_v2': tSbgV2 = normHex; break;
      case 't_text_v2': tTextV2 = normHex; break;
    }
    bleManager.activeColors[key] = normHex;
    bleManager.watchSettings[key] = normHex;
    _prefs.setString(key, normHex);
    _sendSetting(key, normHex);
  }

  // --- Gestione e Persistenza Home Assistant (Fase 10.3) ---
  // Supporta fino a 45 slot (pagine 1..5 x 9 celle = 45 posizioni totali possibili)
  static const int maxHaSlots = 45;

  Future<void> setHaConfig({required String url, required String token}) async {
    haUrl = url.trim();
    haToken = token.trim();
    await _prefs.setString('ha_url', haUrl);
    // FASE 18.3: Salvataggio crittografato nel KeyStore e rimozione da SharedPreferences
    if (haToken.isEmpty) {
      await _secureStorage.delete(key: 'ha_token_secure');
    } else {
      await _secureStorage.write(key: 'ha_token_secure', value: haToken);
    }
    await _prefs.remove('ha_token');
    notifyListeners();
  }

  Future<void> setAutoOpenTailscale(bool value) async {
    autoOpenTailscale = value;
    await _prefs.setBool('auto_open_tailscale', value);
    notifyListeners();
  }

  Future<void> saveHaWidgets(List<HaWatchWidget> widgets) async {
    // Limita a max 45 widget (pagine totali smartwatch)
    haWidgets = widgets.take(maxHaSlots).toList();
    await _prefs.setString('ha_widgets', HaWatchWidget.encodeList(haWidgets));
    notifyListeners();
  }

  /// Trova il primo slot libero (0..44) o null se tutti gli slot sono occupati
  int? getNextAvailableSlot() {
    final usedSlots = haWidgets.map((w) => w.slotId).toSet();
    for (int i = 0; i < maxHaSlots; i++) {
      if (!usedSlots.contains(i)) return i;
    }
    return null;
  }

  /// Aggiunge o aggiorna un widget domotico
  Future<bool> upsertHaWidget(HaWatchWidget widget) async {
    final index = haWidgets.indexWhere((w) => w.slotId == widget.slotId);
    if (index >= 0) {
      haWidgets[index] = widget;
    } else {
      if (haWidgets.length >= maxHaSlots) return false;
      haWidgets.add(widget);
    }
    haWidgets.sort((a, b) => a.slotId.compareTo(b.slotId));
    await _prefs.setString('ha_widgets', HaWatchWidget.encodeList(haWidgets));
    notifyListeners();
    return true;
  }

  /// Rimuove un widget liberando lo slot
  Future<void> removeHaWidget(int slotId) async {
    haWidgets.removeWhere((w) => w.slotId == slotId);
    await _prefs.setString('ha_widgets', HaWatchWidget.encodeList(haWidgets));
    notifyListeners();
  }

  /// Recupera il widget associato a uno slotId (es. su ricezione BLE HA_TRIG:<slot>)
  HaWatchWidget? getHaWidgetBySlot(int slotId) {
    try {
      return haWidgets.firstWhere((w) => w.slotId == slotId);
    } catch (_) {
      return null;
    }
  }

  // Stream per notificare la UI dell'esito dell'esecuzione di un comando domotico
  final _haExecutionController = StreamController<Map<String, dynamic>>.broadcast();
  Stream<Map<String, dynamic>> get onHaExecution => _haExecutionController.stream;

  /// Gestore del trigger BLE inviato dallo smartwatch per uno slot specifico
  Future<void> _onHaTrigger(int slotId) async {
    final widget = getHaWidgetBySlot(slotId);
    if (widget == null) {
      final msg = "⚠️ Slot #$slotId premuto sull'orologio, ma nessun widget domotico configurato";
      debugPrint('[HA Trigger] $msg');
      bleManager.addLog(msg);
      // FASE 18.2: Invio ACK di errore allo smartwatch
      await bleManager.sendCommand("HA_ACK:$slotId:ERR");
      return;
    }

    if (haUrl.trim().isEmpty || haToken.trim().isEmpty) {
      final msg = "⚠️ Slot #$slotId: Credenziali Home Assistant (URL/Token) mancanti!";
      debugPrint('[HA Trigger] $msg');
      bleManager.addLog(msg);
      // FASE 18.2: Invio ACK di errore allo smartwatch
      await bleManager.sendCommand("HA_ACK:$slotId:ERR");
      return;
    }

    final startLog = "⚡ HA Exec: ${widget.label} (${widget.domain}.${widget.service} su ${widget.entityId})";
    debugPrint('[HA Trigger] $startLog');
    bleManager.addLog(startLog);

    bool success = false;
    try {
      // Due tentativi da 3s ciascuno con budget complessivo 7s per resilienza Tailscale
      success = await HaServiceExecutor.executeWidgetCommand(
        baseUrl: haUrl,
        token: haToken,
        widget: widget,
        timeout: const Duration(seconds: 3),
      ).timeout(const Duration(seconds: 7), onTimeout: () {
        debugPrint('[HA Trigger] Timeout sicurezza a 7 secondi raggiunto per slot #$slotId');
        return false;
      });
    } catch (e) {
      debugPrint('[HA Trigger] Errore esecuzione comando slot #$slotId: $e');
      success = false;
    }

    // FASE 18.2: Trasmissione feedback visivo asincrono HA_ACK allo smartwatch
    final ackCmd = "HA_ACK:$slotId:${success ? 'OK' : 'ERR'}";
    await bleManager.sendCommand(ackCmd);

    final resultLog = success 
        ? "✅ HA Eseguito: ${widget.label} completato con successo (inviato $ackCmd)" 
        : "❌ HA Errore: chiamata fallita o timeout per ${widget.label} (inviato $ackCmd)";
    debugPrint('[HA Trigger] $resultLog');
    bleManager.addLog(resultLog);

    // Emette l'evento per la UI (snackbars, toast o indicatori)
    _haExecutionController.add({
      'slotId': slotId,
      'widget': widget,
      'success': success,
      'message': resultLog,
    });
  }

  // --- Gestione Notifiche per Applicazione (Fase 16.2) ---
  Future<void> saveNotificationConfig(AppNotificationConfig config) async {
    notificationConfigs[config.packageName] = config;
    await _persistNotificationConfigs();
    notifyListeners();
  }

  Future<void> removeNotificationConfig(String packageName) async {
    notificationConfigs.remove(packageName);
    await _persistNotificationConfigs();
    notifyListeners();
  }

  Future<void> toggleNotificationConfig(String packageName, bool enabled) async {
    if (notificationConfigs.containsKey(packageName)) {
      notificationConfigs[packageName] =
          notificationConfigs[packageName]!.copyWith(enabled: enabled);
      await _persistNotificationConfigs();
      notifyListeners();
    }
  }

  Future<void> _persistNotificationConfigs() async {
    final map = notificationConfigs.map((k, v) => MapEntry(k, v.toMap()));
    await _prefs.setString('notification_configs', jsonEncode(map));
  }

  // ==========================================
  // --- FASE 19: Gestione Stampanti 3D ---
  // ==========================================

  /// Recupera l'elenco aggiornato delle stampanti 3D con telemetria e cover
  Future<void> fetchPrinters() async {
    if (haUrl.trim().isEmpty || haToken.trim().isEmpty) return;
    isFetchingPrinters = true;
    notifyListeners();

    try {
      printers = await HaServiceExecutor.fetchPrinters(
        baseUrl: haUrl,
        token: haToken,
        customPrefixes: customPrinterPrefixes,
      );
      if (selectedPrinterId == null && printers.isNotEmpty) {
        selectedPrinterId = printers.first.id;
        await _prefs.setString('selected_printer_id', selectedPrinterId!);
      }

      // FASE 27/28: Invia sempre telemetria se c'è una stampante attiva o selezionata (anche in Idle per mostrare nozzle/bed temp ed eliminare "in attesa companion")
      final cur = activePrinter;
      if (cur != null) {
        if (bleManager.connectionState == BleConnectionState.connected) {
          await bleManager.sendPrinterTelemetry(cur.toTelemetryString());
          if (cur.isActive) {
            _checkAndSendThumbnail(cur);
          }
        }
        startPrinterTelemetryStream();
      }
    } catch (e) {
      debugPrint('[3D Printer] Errore fetch stampanti: $e');
    } finally {
      isFetchingPrinters = false;
      notifyListeners();
    }
  }

  /// FASE 32.5: Aggiunge un prefisso o entità personalizzata per associare universalmente qualsiasi stampante 3D
  Future<void> addCustomPrinterPrefix(String prefix) async {
    final clean = prefix.trim().toLowerCase().replaceAll('sensor.', '').replaceAll('binary_sensor.', '');
    if (clean.isEmpty) return;
    if (!customPrinterPrefixes.contains(clean)) {
      customPrinterPrefixes.add(clean);
      await _prefs.setStringList('custom_printer_prefixes', customPrinterPrefixes);
      notifyListeners();
      await fetchPrinters();
    }
  }

  /// FASE 32.5: Rimuove un prefisso personalizzato precedentemente aggiunto
  Future<void> removeCustomPrinterPrefix(String prefix) async {
    final clean = prefix.trim().toLowerCase();
    if (customPrinterPrefixes.remove(clean)) {
      await _prefs.setStringList('custom_printer_prefixes', customPrinterPrefixes);
      notifyListeners();
      await fetchPrinters();
    }
  }

  /// Imposta la stampante selezionata come primaria per lo smartwatch
  Future<void> setSelectedPrinter(String id) async {
    selectedPrinterId = id;
    await _prefs.setString('selected_printer_id', id);
    _lastCoverUrlSent = null; // Resetta per forzare l'invio della copertina della nuova stampante
    notifyListeners();

    final cur = activePrinter;
    if (cur != null && bleManager.connectionState == BleConnectionState.connected) {
      final cmd = cur.toTelemetryString();
      await bleManager.sendPrinterTelemetry(cmd);
      _lastPrinterTelemetrySent = cmd;
      _lastPrinterTelemetrySentAt = DateTime.now();
      if (cur.isActive) {
        _checkAndSendThumbnail(cur);
      }
      startPrinterTelemetryStream();
    }
  }

  int _printerPollCount = 0;
  String? _lastPrinterTelemetrySent;
  DateTime? _lastPrinterTelemetrySentAt;

  /// FASE 19.2 & 28: Streaming Dati Telemetria Continuo (ogni 15s in stampa, ogni 30s in standby/fallita)
  /// Invia su BLE solo quando il payload cambia o a heartbeat diradato (2m in stampa / 5m in standby).
  void startPrinterTelemetryStream() {
    if (_printerPollTimer != null && _printerPollTimer!.isActive) return;
    debugPrint('[3D Printer] Avvio polling telemetria continuo');
    _printerPollTimer = Timer.periodic(const Duration(seconds: 15), (timer) async {
      // Consegna immediata se connesso, altrimenti accoda e sollecita riconnessione (FASE 49.4)
      if (bleManager.connectionState != BleConnectionState.connected) return;
      if (haUrl.trim().isEmpty || haToken.trim().isEmpty) return;

      _printerPollCount++;
      final curPrn = activePrinter;
      // Se la stampante non è attiva, controlla ogni 30s (ogni 2 cicli da 15s)
      if (curPrn != null && !curPrn.isActive && (_printerPollCount % 2 != 0)) {
        return;
      }

      try {
        final prevSig = printers.map((p) => '${p.id}:${p.toTelemetryString()}').join('|');
        final list = await HaServiceExecutor.fetchPrinters(
          baseUrl: haUrl,
          token: haToken,
          customPrefixes: customPrinterPrefixes,
        );
        final nextSig = list.map((p) => '${p.id}:${p.toTelemetryString()}').join('|');
        printers = list;
        if (nextSig != prevSig) {
          notifyListeners();
        }

        final cur = activePrinter;
        if (cur != null && bleManager.connectionState == BleConnectionState.connected) {
          final cmd = cur.toTelemetryString();
          final now = DateTime.now();
          final heartbeatInterval = cur.isActive
              ? const Duration(minutes: 2)
              : const Duration(minutes: 5);
          final shouldSend = _lastPrinterTelemetrySent != cmd ||
              _lastPrinterTelemetrySentAt == null ||
              now.difference(_lastPrinterTelemetrySentAt!) >= heartbeatInterval;
          if (shouldSend) {
            debugPrint('[3D Printer Telemetry Streaming] $cmd');
            await bleManager.sendPrinterTelemetry(cmd);
            _lastPrinterTelemetrySent = cmd;
            _lastPrinterTelemetrySentAt = now;
          }
          if (cur.isActive) {
            _checkAndSendThumbnail(cur);
          }
        }
      } catch (e) {
        debugPrint('[3D Printer Poll] Errore timer: $e');
      }
    });
  }

  void stopPrinterTelemetryStream() {
    _printerPollTimer?.cancel();
    _printerPollTimer = null;
    _lastPrinterTelemetrySent = null;
    _lastPrinterTelemetrySentAt = null;
    debugPrint('[3D Printer] Streaming telemetria fermato');
  }

  /// FASE 19.2 & 31.3: Trasferimento Thumbnail "One-Shot" o forzato allo Smartwatch (80x80 px RGB565)
  Future<void> _checkAndSendThumbnail(HaPrinter printer, {bool force = false}) async {
    if (printer.coverImageUrl == null || printer.coverImageUrl!.isEmpty) return;
    if (!force && _lastCoverUrlSent == printer.coverImageUrl) return; // Inviata già una volta all'avvio se non forzata!

    try {
      debugPrint('[3D Printer] Download cover thumbnail: ${printer.coverImageUrl}');
      final rawBytes = await HaServiceExecutor.fetchImageBytes(
        baseUrl: haUrl,
        token: haToken,
        imagePath: printer.coverImageUrl!,
      );
      if (rawBytes == null || rawBytes.isEmpty) return;

      final decoded = img.decodeImage(rawBytes);
      if (decoded == null) return;

      // Ridimensionamento ad alta qualità a 80x80 pixel
      final resized = img.copyResize(decoded, width: 80, height: 80);
      final rgb565 = Uint8List(80 * 80 * 2);
      int idx = 0;
      for (int y = 0; y < 80; y++) {
        for (int x = 0; x < 80; x++) {
          final pixel = resized.getPixel(x, y);
          int r = pixel.r.toInt();
          int g = pixel.g.toInt();
          int b = pixel.b.toInt();
          int val = ((r & 0xF8) << 8) | ((g & 0xFC) << 3) | (b >> 3);
          rgb565[idx++] = (val >> 8) & 0xFF;
          rgb565[idx++] = val & 0xFF;
        }
      }

      await bleManager.sendPrinterThumbnail(rgb565);
      _lastCoverUrlSent = printer.coverImageUrl;
      debugPrint('[3D Printer] Thumbnail 80x80 trasmesso con successo!');
    } catch (e) {
      debugPrint('[3D Printer Thumbnail Error] $e');
    }
  }

  /// Comandi rapidi di controllo stampante
  Future<bool> pausePrinter(HaPrinter printer) async {
    if (printer.pauseEntityId == null) return false;
    final ok = await HaServiceExecutor.pressButton(
      baseUrl: haUrl,
      token: haToken,
      entityId: printer.pauseEntityId!,
    );
    if (ok) await fetchPrinters();
    return ok;
  }

  Future<bool> resumePrinter(HaPrinter printer) async {
    if (printer.resumeEntityId == null) return false;
    final ok = await HaServiceExecutor.pressButton(
      baseUrl: haUrl,
      token: haToken,
      entityId: printer.resumeEntityId!,
    );
    if (ok) await fetchPrinters();
    return ok;
  }

  Future<bool> stopPrinter(HaPrinter printer) async {
    if (printer.stopEntityId == null) return false;
    final ok = await HaServiceExecutor.pressButton(
      baseUrl: haUrl,
      token: haToken,
      entityId: printer.stopEntityId!,
    );
    if (ok) await fetchPrinters();
    return ok;
  }

  Future<void> _onPrinterCmd(String cmd) async {
    if (cmd == 'GET_PRINT_DATA') {
      await fetchPrinters();
      final cur = activePrinter;
      if (cur != null && bleManager.connectionState == BleConnectionState.connected) {
        await bleManager.sendPrinterTelemetry(cur.toTelemetryString());
        if (cur.coverImageUrl != null && cur.coverImageUrl!.isNotEmpty) {
          _checkAndSendThumbnail(cur);
        }
      }
      return;
    }

    if (cmd == 'GET_PRINT_THUMB') {
      if (printers.isEmpty) {
        await fetchPrinters();
      }
      final cur = activePrinter;
      if (cur != null && bleManager.connectionState == BleConnectionState.connected) {
        await _checkAndSendThumbnail(cur, force: true);
      }
      return;
    }

    if (selectedPrinterId == null || printers.isEmpty) return;
    HaPrinter printer;
    try {
      printer = printers.firstWhere((p) => p.id == selectedPrinterId);
    } catch (_) {
      printer = printers.first;
    }

    if (cmd == 'STOP') {
      await stopPrinter(printer);
    } else if (cmd == 'PAUSE') {
      await pausePrinter(printer);
    } else if (cmd == 'RESUME') {
      await resumePrinter(printer);
    }
  }

  // ==========================================
  // --- FASE 22.1: Modulo Meteo Multi-Canale ---
  // ==========================================

  /// Recupera i dati meteo aggiornati e li trasmette allo smartwatch se connesso
  Future<void> fetchWeather() async {
    isFetchingWeather = true;
    notifyListeners();

    try {
      final w = await WeatherService.fetchWeather(
        haBaseUrl: haUrl,
        haToken: haToken,
      );
      if (w != null) {
        activeWeather = w;
        await _prefs.setString('cached_weather', jsonEncode(w.toMap()));
        if (bleManager.connectionState == BleConnectionState.connected) {
          await bleManager.sendWeatherData(
            temp: w.temp,
            conditionId: w.conditionId,
            tempMin: w.tempMin,
            tempMax: w.tempMax,
            city: w.city,
          );
        }
      }
    } catch (e) {
      debugPrint('[Weather] Errore fetch meteo: $e');
    } finally {
      isFetchingWeather = false;
      notifyListeners();
    }
  }

  // --- Gestione Lingua e Tema Globale (FASE 24.2 & 24.3) ---
  Future<void> setLanguage(String lang) async {
    appLanguage = (lang == 'en') ? 'en' : 'it';
    await _prefs.setString('app_language', appLanguage);
    if (bleManager.connectionState == BleConnectionState.connected) {
      bleManager.sendCommand('SET:lang:$appLanguage');
    }
    notifyListeners();
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    appThemeMode = mode;
    String modeStr = 'dark';
    if (mode == ThemeMode.light) modeStr = 'light';
    if (mode == ThemeMode.system) modeStr = 'system';
    await _prefs.setString('app_theme_mode', modeStr);
    notifyListeners();
  }

  @override
  void dispose() {
    _settingsSub?.cancel();
    _colorsSub?.cancel();
    _haTriggerSub?.cancel();
    _printerCmdSub?.cancel();
    _notifSub?.cancel();
    _printerPollTimer?.cancel();
    _weatherPollTimer?.cancel();
    if (_bleStateListener != null) {
      bleManager.removeListener(_bleStateListener!);
    }
    _haExecutionController.close();
    super.dispose();
  }
}
