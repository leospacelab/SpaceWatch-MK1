import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'background_cache_manager.dart';

enum BleConnectionState { disconnected, scanning, connecting, connected }

class BgChunkResult {
  final int offset;
  final int count;
  final int totalPixels;
  final List<int> pixels;

  BgChunkResult(this.offset, this.count, this.totalPixels, this.pixels);

  int get total => totalPixels;
}

class BleManager extends ChangeNotifier {
  BleConnectionState _connectionState = BleConnectionState.disconnected;
  BleConnectionState get connectionState => _connectionState;

  BluetoothDevice? _connectedDevice;
  BluetoothDevice? get connectedDevice => _connectedDevice;

  String? _lastDeviceId;
  String? get lastDeviceId => _lastDeviceId;

  bool _autoReconnectEnabled = true;
  bool get autoReconnectEnabled => _autoReconnectEnabled;
  bool _isManualDisconnect = false;
  bool _disposed = false;
  bool _isConnecting = false;
  bool _isReconnecting = false;
  bool _isDiscoveringServices = false;
  bool _isScanningQuietly = false;
  int _consecutiveReconnectErrors = 0;
  Timer? _autoReconnectTimer;
  Timer? _connectionWatchdogTimer;
  DateTime? _disconnectTime; // FASE 18.1: Riconnessione a due velocità

  BluetoothCharacteristic? _txCharacteristic;
  BluetoothCharacteristic? _rxCharacteristic;

  // UUIDs matching the ESP32 firmware
  static const String serviceUuid = "4fafc201-1fb5-459e-8fcc-c5c9c331914b";
  static const String characteristicTxUuid = "beb5483e-36e1-4688-b7f5-ea07361b26a8"; // App -> ESP32
  static const String characteristicRxUuid = "beb5483f-36e1-4688-b7f5-ea07361b26a8"; // ESP32 -> App

  StreamSubscription<List<ScanResult>>? _scanSubscription;
  StreamSubscription<BluetoothConnectionState>? _connectionSubscription;
  StreamSubscription<List<int>>? _rxSubscription;
  StreamSubscription<BluetoothAdapterState>? _adapterSubscription;

  List<String> logs = [];

  // Settings received from the watch
  Map<String, String> watchSettings = {};
  final _settingsController = StreamController<Map<String, String>>.broadcast();
  Stream<Map<String, String>> get onSettingsReceived => _settingsController.stream;

  // Stream notifiche trigger domotica Home Assistant (HA_TRIG:<slot>)
  final _haTriggerController = StreamController<int>.broadcast();
  Stream<int> get onHaTrigger => _haTriggerController.stream;

  // Stream comandi stampante 3D dallo smartwatch (PRINT_CMD:STOP, PRINT_CMD:PAUSE, PRINT_CMD:RESUME)
  final _printerCmdController = StreamController<String>.broadcast();
  Stream<String> get onPrinterCmd => _printerCmdController.stream;

  BleManager() {
    _initAdapterListener();
    _loadLastDevice();
  }

  void _initAdapterListener() {
    _adapterSubscription?.cancel();
    _adapterSubscription = FlutterBluePlus.adapterState.listen((state) {
      if (_disposed) return;
      if (state == BluetoothAdapterState.off ||
          state == BluetoothAdapterState.turningOff) {
        if (_connectionState != BleConnectionState.disconnected ||
            _connectedDevice != null) {
          _addLog("Adattatore Bluetooth spento -> chiusura connessione GATT");
          _handleDisconnection();
        }
      } else if (state == BluetoothAdapterState.on) {
        if (_connectionState == BleConnectionState.disconnected &&
            !_isManualDisconnect &&
            _autoReconnectEnabled &&
            _lastDeviceId != null) {
          _addLog("Adattatore Bluetooth riattivato -> tentativo riconnessione");
          wakeUpAndReconnectImmediately();
        }
      }
    });
  }

  bool _isMissingPluginError(Object e) {
    return e is MissingPluginException ||
        e.toString().contains('MissingPluginException') ||
        e.toString().contains('No implementation found');
  }

  void _cleanupConnectionResources() {
    _connectionWatchdogTimer?.cancel();
    _connectionWatchdogTimer = null;
    _scanSubscription?.cancel();
    _scanSubscription = null;
    _connectionSubscription?.cancel();
    _connectionSubscription = null;
    _rxSubscription?.cancel();
    _rxSubscription = null;
    _txCharacteristic = null;
    _rxCharacteristic = null;
    _connectedDevice = null;
    layoutPages.clear();
  }

  void _startConnectionWatchdog() {
    _connectionWatchdogTimer?.cancel();
    _connectionWatchdogTimer =
        Timer.periodic(const Duration(seconds: 20), (timer) {
      if (_disposed || _connectionState != BleConnectionState.connected) {
        timer.cancel();
        if (identical(_connectionWatchdogTimer, timer)) {
          _connectionWatchdogTimer = null;
        }
        return;
      }
      final dev = _connectedDevice;
      final isAlive = dev != null &&
          dev.isConnected &&
          FlutterBluePlus.connectedDevices
              .any((d) => d.remoteId == dev.remoteId);
      if (!isAlive) {
        _addLog(
            "Watchdog GATT: link BLE interrotto silenziosamente -> ripristino riconnessione");
        _handleDisconnection();
      }
    });
  }

  bool _isDisconnectedBleError(Object error) {
    if (_connectedDevice != null && !_connectedDevice!.isConnected) {
      return true;
    }
    final msg = error.toString().toLowerCase();
    return msg.contains('fbp-code: 6') ||
        msg.contains('device is not connected') ||
        msg.contains('not connected') ||
        msg.contains('gatt_error') ||
        msg.contains('status: 133');
  }

  /// Ferma immediatamente timer e stream quando il FlutterEngine sta per essere staccato
  /// (evita loop di riconnessione in background su MissingPluginException).
  void prepareForEngineDetach() {
    if (_disposed) return;
    _disposed = true;
    _isManualDisconnect = true;
    _autoReconnectTimer?.cancel();
    _autoReconnectTimer = null;
    _adapterSubscription?.cancel();
    _adapterSubscription = null;
    _cleanupConnectionResources();
  }

  Future<void> _loadLastDevice() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (_disposed) return;
      _lastDeviceId = prefs.getString('last_ble_device_id');
      if (_lastDeviceId != null && _lastDeviceId!.isNotEmpty) {
        _addLog("Dispositivo smartwatch memorizzato: $_lastDeviceId");
        // Se non siamo già connessi, avvia auto-reconnect silente all'avvio dell'app
        if (_connectionState == BleConnectionState.disconnected &&
            _autoReconnectEnabled &&
            !_isConnecting &&
            _autoReconnectTimer == null) {
          _scheduleAutoReconnect();
        }
      }
    } catch (_) {}
  }

  void _updateState(BleConnectionState state) {
    if (_disposed) return;
    _connectionState = state;
    notifyListeners();
  }

  void addLog(String message) {
    if (_disposed) return;
    final tag = message.contains("watchHttp") || message.contains("Wi-Fi") ? "[WIFI_LOG]" : "[BLE_LOG]";
    debugPrint("$tag $message");
    logs.insert(0, "${DateTime.now().toLocal().toString().split(' ')[1]} - $message");
    if (logs.length > 50) logs.removeLast();
    notifyListeners();
  }

  void _addLog(String message) => addLog(message);

  Future<bool> _requestPermissions() async {
    // FASE 18.4: Disaccoppiamento permesso Posizione su Android 12+ (API 31+)
    bool isAndroid12Plus = false;
    if (Platform.isAndroid) {
      try {
        final androidInfo = await DeviceInfoPlugin().androidInfo;
        isAndroid12Plus = androidInfo.version.sdkInt >= 31;
      } catch (_) {}
    }

    if (isAndroid12Plus) {
      // Su Android 12+ con neverForLocation, richiediamo solo i permessi Bluetooth dedicati
      Map<Permission, PermissionStatus> statuses = await [
        Permission.bluetoothScan,
        Permission.bluetoothConnect,
      ].request();

      bool btScanGranted = statuses[Permission.bluetoothScan]?.isGranted ?? false;
      bool btConnectGranted = statuses[Permission.bluetoothConnect]?.isGranted ?? false;

      if (!btScanGranted || !btConnectGranted) {
        _addLog("Permessi Bluetooth (Scan/Connect) negati su Android 12+.");
        return false;
      }
      return true;
    } else {
      // Su Android 11 e versioni precedenti la scansione BLE richiede anche la Posizione
      Map<Permission, PermissionStatus> statuses = await [
        Permission.bluetoothScan,
        Permission.bluetoothConnect,
        Permission.locationWhenInUse,
      ].request();

      bool allGranted = true;
      statuses.forEach((permission, status) {
        if (!status.isGranted) {
          _addLog("Permission denied: $permission");
          allGranted = false;
        }
      });

      if (!allGranted) {
        _addLog("BLE permissions not granted. Check app settings.");
      }
      return allGranted;
    }
  }

  Future<void> startScan() async {
    // Request runtime permissions first
    bool permissionsOk = await _requestPermissions();
    if (!permissionsOk) {
      return;
    }
    
    if (await FlutterBluePlus.isSupported == false) {
      _addLog("BLE not supported on this device");
      return;
    }
    
    // Ensure Bluetooth adapter is on
    var adapterState = await FlutterBluePlus.adapterState.first;
    if (adapterState != BluetoothAdapterState.on) {
      _addLog("Bluetooth is off, turning on...");
      try {
        await FlutterBluePlus.turnOn();
        await Future.delayed(const Duration(seconds: 1));
      } catch (e) {
        _addLog("Cannot enable Bluetooth: $e");
        return;
      }
    }

    _updateState(BleConnectionState.scanning);
    _addLog("Starting BLE scan (15s)...");

    _scanSubscription = FlutterBluePlus.onScanResults.listen((results) {
      for (ScanResult r in results) {
        String name = r.device.platformName.isNotEmpty 
            ? r.device.platformName 
            : r.advertisementData.advName;
        if (name.isNotEmpty) {
          _addLog("Found: $name (${r.device.remoteId})");
        }
        final lower = name.toLowerCase();
        if (lower.contains("spacewatch") || lower.contains("smartclock")) {
          _addLog(">>> SpaceWatch found! Connecting...");
          stopScan();
          connectToDevice(r.device);
          return;
        }
      }
    }, onError: (e) {
      _addLog("Scan error: $e");
      _updateState(BleConnectionState.disconnected);
    });

    try {
      bool isAndroid12Plus = false;
      if (Platform.isAndroid) {
        try {
          final androidInfo = await DeviceInfoPlugin().androidInfo;
          isAndroid12Plus = androidInfo.version.sdkInt >= 31;
        } catch (_) {}
      }

      await FlutterBluePlus.startScan(
        timeout: const Duration(seconds: 15),
        androidUsesFineLocation: !isAndroid12Plus,
      );
    } catch (e) {
      _addLog("Scan failed: $e");
    }
    
    if (_connectionState == BleConnectionState.scanning) {
        _updateState(BleConnectionState.disconnected);
        _addLog("Scan completed - no SpaceWatch found");
    }
  }

  Future<void> stopScan() async {
    await FlutterBluePlus.stopScan();
    _scanSubscription?.cancel();
    if (_connectionState == BleConnectionState.scanning) {
      _updateState(BleConnectionState.disconnected);
    }
  }

  Future<void> connectToDevice(BluetoothDevice device) async {
    if (_disposed || _isConnecting) return;
    if (_connectionState == BleConnectionState.connected &&
        _connectedDevice?.remoteId == device.remoteId) {
      return;
    }
    _isManualDisconnect = false;
    _autoReconnectTimer?.cancel();
    _autoReconnectTimer = null;
    _addLog("Connecting to ${device.platformName.isNotEmpty ? device.platformName : device.remoteId.str}...");
    final ok = await _connectAndSetupDevice(device, persistDeviceId: true);
    if (!ok && !_disposed && !_isManualDisconnect && _autoReconnectEnabled) {
      _consecutiveReconnectErrors++;
      _scheduleAutoReconnect(resetTimer: true);
    }
  }

  Future<bool> _connectAndSetupDevice(
    BluetoothDevice device, {
    Duration? connectTimeout,
    bool persistDeviceId = true,
  }) async {
    if (_disposed || _isConnecting) return false;
    if (_connectionState == BleConnectionState.connected &&
        _connectedDevice?.remoteId == device.remoteId) {
      return true;
    }

    _isConnecting = true;
    _autoReconnectTimer?.cancel();
    _autoReconnectTimer = null;
    _updateState(BleConnectionState.connecting);
    _connectedDevice = device;
    _lastDeviceId = device.remoteId.str;

    try {
      try {
        await FlutterBluePlus.stopScan();
      } catch (e) {
        if (_isMissingPluginError(e)) {
          prepareForEngineDetach();
          return false;
        }
      }

      if (connectTimeout != null) {
        await device.connect(autoConnect: false, timeout: connectTimeout);
      } else {
        await device.connect(autoConnect: false);
      }
      if (_disposed) return false;
      if (!device.isConnected) {
        throw Exception("Disconnesso subito dopo connect()");
      }

      _addLog("Connected! Discovering GATT services...");

      if (persistDeviceId) {
        try {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString('last_ble_device_id', device.remoteId.str);
        } catch (_) {}
      }

      try {
        int mtu = await device.requestMtu(512);
        _addLog("MTU negotiated: $mtu");
      } catch (e) {
        _addLog("MTU negotiation failed: $e");
      }
      if (_disposed) return false;

      bool sawDisconnected = false;
      await _connectionSubscription?.cancel();
      _connectionSubscription = device.connectionState.listen((state) {
        if (!_disposed && state == BluetoothConnectionState.disconnected) {
          sawDisconnected = true;
          if (!_isConnecting || _connectionState == BleConnectionState.connected) {
            _handleDisconnection();
          }
        }
      });

      await _discoverServices(device);
      if (!sawDisconnected &&
          _connectionState == BleConnectionState.connected &&
          device.isConnected) {
        _consecutiveReconnectErrors = 0;
        return true;
      }
      if (sawDisconnected || !device.isConnected) {
        _addLog("Disconnessione rilevata durante setup GATT");
        _cleanupConnectionResources();
        _updateState(BleConnectionState.disconnected);
      }
      return false;
    } catch (e) {
      if (_isMissingPluginError(e)) {
        prepareForEngineDetach();
        return false;
      }
      _addLog("Connection failed: $e");
      try {
        await device.disconnect().timeout(const Duration(seconds: 1));
      } catch (_) {}
      _cleanupConnectionResources();
      _updateState(BleConnectionState.disconnected);
      return false;
    } finally {
      _isConnecting = false;
    }
  }

  Future<void> _discoverServices(BluetoothDevice device) async {
    if (_disposed || _isDiscoveringServices) return;
    _isDiscoveringServices = true;
    try {
      _txCharacteristic = null;
      _rxCharacteristic = null;
      List<BluetoothService> services = await device.discoverServices();
      if (_disposed) return;

      for (BluetoothService service in services) {
        if (service.uuid.toString() == serviceUuid) {
          for (BluetoothCharacteristic characteristic in service.characteristics) {
            if (characteristic.uuid.toString() == characteristicTxUuid) {
              _txCharacteristic = characteristic;
            } else if (characteristic.uuid.toString() == characteristicRxUuid) {
              _rxCharacteristic = characteristic;
              await _setupNotifications(_rxCharacteristic!);
            }
          }
        }
      }

      if (_disposed || !device.isConnected) return;
      if (_txCharacteristic != null && _rxCharacteristic != null) {
        // FASE 49.4: Notifica lo stato 'connected' SOLO DOPO che _txCharacteristic e _rxCharacteristic
        // sono pronti, così ogni invio immediato (notifiche in coda, HA_CFG, meteo) va a buon fine!
        _updateState(BleConnectionState.connected);
        _startConnectionWatchdog();
        _addLog("Services setup ready!");
        // Auto-sync time on connect
        _autoSyncTime();
        requestLayout();
        await Future.delayed(const Duration(milliseconds: 150));
        if (_disposed ||
            _connectionState != BleConnectionState.connected ||
            !device.isConnected) return;
        await requestSettings();
        await Future.delayed(const Duration(milliseconds: 100));
        if (_disposed ||
            _connectionState != BleConnectionState.connected ||
            !device.isConnected) return;
        await requestColors();
        await Future.delayed(const Duration(milliseconds: 100));
        if (_disposed ||
            _connectionState != BleConnectionState.connected ||
            !device.isConnected) return;
        await requestQsConfig();
      } else {
        _addLog("Missing TX/RX Characteristics");
        _cleanupConnectionResources();
        _updateState(BleConnectionState.disconnected);
      }
    } catch (e) {
      if (_isMissingPluginError(e)) {
        prepareForEngineDetach();
        return;
      }
      _addLog("Service discovery failed: $e");
      _cleanupConnectionResources();
      _updateState(BleConnectionState.disconnected);
    } finally {
      _isDiscoveringServices = false;
    }
  }

  Future<void> _setupNotifications(BluetoothCharacteristic characteristic) async {
    try {
      await _rxSubscription?.cancel();
      _rxSubscription = null;
      await characteristic.setNotifyValue(true);
      if (_disposed) return;
      // Seconda guardia anti-corsa nel caso di chiamate sovrapposte durante await
      await _rxSubscription?.cancel();
      _rxSubscription = characteristic.onValueReceived.listen((value) {
        if (_disposed) return;
        String data = utf8.decode(value);
        _addLog("RX: $data");
        _parseResponse(data);
      });
    } catch (e) {
      if (_isMissingPluginError(e)) {
        prepareForEngineDetach();
        return;
      }
      _addLog("Notification setup failed: $e");
    }
  }

  // Color palette received from the watch
  List<Map<String, String>> availableColors = [];
  Map<String, String> activeColors = {};
  final _colorsController = StreamController<void>.broadcast();
  Stream<void> get onColorsReceived => _colorsController.stream;

  /// FASE 42.1: Normalizza una stringa HEX (#RRGGBB) all'equivalente RGB565
  /// esattamente come fa lo smartwatch (parseHexToRGB565 -> rgb565ToHex)
  static String normalizeRgb565Hex(String hex) {
    try {
      String clean = hex.replaceAll('#', '').trim();
      if (clean.length == 8) clean = clean.substring(2);
      if (clean.length != 6) return hex.toUpperCase();
      int rgb = int.parse(clean, radix: 16);
      int r = (rgb >> 16) & 0xFF;
      int g = (rgb >> 8) & 0xFF;
      int b = rgb & 0xFF;
      int c = ((r & 0xF8) << 8) | ((g & 0xFC) << 3) | (b >> 3);
      int r5 = (c >> 11) * 8;
      int g6 = ((c >> 5) & 0x3F) * 4;
      int b5 = (c & 0x1F) * 8;
      return '#${r5.toRadixString(16).padLeft(2, '0')}${g6.toRadixString(16).padLeft(2, '0')}${b5.toRadixString(16).padLeft(2, '0')}'.toUpperCase();
    } catch (_) {
      return hex.toUpperCase();
    }
  }

  void updateActiveColor(String key, String hex) {
    final norm = normalizeRgb565Hex(hex);
    activeColors[key] = norm;
    watchSettings[key] = norm;
    _colorsController.add(null);
    notifyListeners();
  }

  Future<void> _bleWriteChain = Future.value();

  // Backgrounds received from the watch
  List<Map<String, dynamic>> backgroundFiles = [];
  final _bgController = StreamController<void>.broadcast();
  Stream<void> get onBgListReceived => _bgController.stream;

  // Thumbnails
  Map<String, Uint8List> thumbnails = {}; // filename -> RGBA bytes
  int _thumbW = 0, _thumbH = 0;
  String _thumbTarget = '';
  List<int> _thumbPixels = [];
  final _thumbController = StreamController<String>.broadcast();
  Stream<String> get onThumbnailReceived => _thumbController.stream;

  // Full background download
  int _dlTotalPixels = 0;
  List<int> _dlPixels = [];
  Completer<List<int>>? _dlCompleter;
  Completer<BgChunkResult?>? _chunkCompleter;
  double downloadProgress = 0.0;

  // Upload Handlers & Completers
  Completer<bool>? _uploadStartCompleter;
  Completer<void>? _chunkAckCompleter;
  Completer<bool>? _uploadEndCompleter;
  String? lastBleError;
  bool isTransferringBg = false;

  // Layout Grid
  List<List<int>> layoutPages = []; // List of pages, each page has 9 widget type IDs
  int homeGridPage = 0; // Default index to return to on wake
  final int maxPages = 10;
  Completer<bool>? _layoutSavedCompleter;
  final _layoutController = StreamController<void>.broadcast();
  Stream<void> get onLayoutReceived => _layoutController.stream;

  void requestLayout() {
    layoutPages.clear();
    notifyListeners();
    sendCommand("GET_LAYOUT");
  }

  /// FASE 35.3: Pacing e Serializzazione Trasmissione Layout
  Future<bool> saveLayout(List<List<int>> newLayout, int homePage) async {
    if (newLayout.isEmpty || newLayout.length > maxPages) return false;
    
    // Update locally immediately
    layoutPages = List.from(newLayout.map((e) => List<int>.from(e)));
    homeGridPage = homePage;
    notifyListeners();

    _layoutSavedCompleter = Completer<bool>();

    String cmd = "SAVE_LAYOUT:${newLayout.length}|$homePage";
    for (var page in newLayout) {
      cmd += "|${page.join(',')}";
    }
    await sendCommand(cmd);

    // Attesa conferma ACK con timeout di sicurezza di 1500ms
    bool success = false;
    try {
      success = await _layoutSavedCompleter!.future.timeout(const Duration(milliseconds: 1500));
    } catch (_) {
      _addLog("Layout save ACK timeout - procedo con fallback");
      success = true;
    }
    return success;
  }

  /// Invia la configurazione degli slot domotica usati (`HA_CFG:<slot_id>:<label>:<icon_id>:<spanCols>:<spanRows>:<alignH>:<alignV>`) (FASE 27.4, 28 & 35.3)
  Future<void> sendHaSlotConfig({
    required int slotId,
    required String label,
    required int iconId,
    int spanCols = 1,
    int spanRows = 1,
    int alignH = 0,
    int alignV = 0,
  }) async {
    // Sanitizza label (no due punti, pipe o newline, max 11 char)
    final cleanLabel = label.replaceAll(':', ' ').replaceAll('|', ' ').replaceAll('\r', '').replaceAll('\n', '').trim();
    final safeLabel = cleanLabel.length > 11 ? cleanLabel.substring(0, 11) : cleanLabel;
    final cmd = "HA_CFG:$slotId:$safeLabel:$iconId:$spanCols:$spanRows:$alignH:$alignV";
    await sendCommand(cmd);
    // FASE 35.3: Pacing controllato con micro-delay per non saturare la coda radio BLE
    await Future.delayed(const Duration(milliseconds: 40));
  }

  /// Invia i dati meteo aggiornati allo smartwatch (`WEATHER_DATA:<temp>:<condition_id>:<t_min>:<t_max>:<city>`) (FASE 22.1)
  Future<void> sendWeatherData({
    required double temp,
    required int conditionId,
    required double tempMin,
    required double tempMax,
    required String city,
  }) async {
    final t = temp.round();
    final tMin = tempMin.round();
    final tMax = tempMax.round();
    final cleanCity = city.replaceAll(':', ' ').trim();
    final safeCity = cleanCity.length > 12 ? cleanCity.substring(0, 12) : cleanCity;
    final cmd = "WEATHER_DATA:$t:$conditionId:$tMin:$tMax:$safeCity";
    await sendCommand(cmd);
  }

  /// Invia una notifica in tempo reale allo smartwatch (`NOTIF:<HEX_COLOR>:<LED_PATTERN>:<DURATION_SEC>:<TEXT>`)
  Future<void> sendNotificationToWatch({
    required String hexColor,
    required int ledPattern,
    required int durationSec,
    required String text,
  }) async {
    // Sanitizza il colore (deve iniziare con # ed essere valido)
    final cleanHex = hexColor.startsWith('#') ? hexColor : '#$hexColor';
    // Sanitizza il testo: rimuove due punti ':' usati come delimitatori dal protocollo firmware
    // e caratteri di a capo indesiderati
    final cleanText = text.replaceAll(':', ' - ').replaceAll('\r', ' ').replaceAll('\n', ' ').trim();
    // Limita a max 120 caratteri per adattarsi al buffer sicuro del firmware
    final safeText = cleanText.length > 120 ? cleanText.substring(0, 120) : cleanText;
    final cmd = "NOTIF:$cleanHex:$ledPattern:$durationSec:$safeText";
    await sendCommand(cmd);
  }

  /// FASE 19.2: Streaming Dati Telemetria Stampa 3D compatto (~30 byte):
  /// `PRINT_DATA:<progress>:<rem_minutes>:<status_code>:<nozzle>:<bed>:<layer_cur>:<layer_tot>`
  Future<void> sendPrinterTelemetry(String telemetryCmd) async {
    await sendCommand(telemetryCmd);
  }

  /// FASE 19.2: Trasferimento Thumbnail "One-Shot" allo Smartwatch (80x80 px RGB565)
  Future<void> sendPrinterThumbnail(Uint8List rgb565Bytes) async {
    if (_connectionState != BleConnectionState.connected || _txCharacteristic == null) return;
    _addLog("Inizio trasferimento thumbnail 80x80 (${rgb565Bytes.length} bytes)");
    await sendCommand("PRINT_THUMB_START:80:80:${rgb565Bytes.length}");
    await Future.delayed(const Duration(milliseconds: 50));

    // Trasmissione a chunk di 96 byte (48 pixel = 192 caratteri hex)
    const int chunkSize = 96;
    for (int i = 0; i < rgb565Bytes.length; i += chunkSize) {
      int end = (i + chunkSize < rgb565Bytes.length) ? i + chunkSize : rgb565Bytes.length;
      final sub = rgb565Bytes.sublist(i, end);
      final hexStr = sub.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
      await sendCommand("PRINT_THUMB_DATA:$hexStr");
      await Future.delayed(const Duration(milliseconds: 25));
    }

    await sendCommand("PRINT_THUMB_END");
    _addLog("Thumbnail 80x80 trasmesso con successo!");
  }

  // Quick Settings
  List<int> qsConfig = List.filled(12, 0);
  final _qsController = StreamController<void>.broadcast();
  Stream<void> get onQsReceived => _qsController.stream;

  Future<void> requestQsConfig() async {
    await sendCommand("GET_QS_CONFIG");
  }

  void saveQsConfig(List<int> newQsConfig) {
    if (newQsConfig.length != 12) return;
    qsConfig = List.from(newQsConfig);
    notifyListeners();
    String cmd = "SAVE_QS_CONFIG:${newQsConfig.join(',')}";
    sendCommand(cmd);
  }

  void _parseResponse(String data) {
    data = data.trim(); // strip trailing \r\n\0 from BLE
    if (data.isEmpty) return;
    if (data.startsWith("CFG:")) {
      String payload = data.substring(4);
      Map<String, String> settings = {};
      for (String pair in payload.split('|')) {
        int sep = pair.indexOf(':');
        if (sep > 0) {
          String key = pair.substring(0, sep);
          String val = pair.substring(sep + 1);
          settings[key] = val;
        }
      }
      watchSettings = settings;
      for (final r in ['t_line_v2', 't_bg_v2', 't_sbg_v2', 't_text_v2']) {
        if (settings.containsKey(r) && settings[r]!.isNotEmpty) {
          activeColors[r] = normalizeRgb565Hex(settings[r]!);
        }
      }
      _settingsController.add(settings);
      _colorsController.add(null);
      _addLog("Settings received: ${settings.length} entries");
      notifyListeners();
    } else if (data.startsWith("ACTIVE_COLORS:")) {
      String payload = data.substring(14);
      for (String entry in payload.split(',')) {
        int sep = entry.indexOf(':');
        if (sep > 0) {
          String k = entry.substring(0, sep);
          String v = normalizeRgb565Hex(entry.substring(sep + 1));
          activeColors[k] = v;
          watchSettings[k] = v;
        }
      }
      _colorsController.add(null);
      _addLog("Active colors received: $activeColors");
      notifyListeners();
    } else if (data.startsWith("COLORS:") || data.startsWith("COLORS_APPEND:")) {
      final bool isAppend = data.startsWith("COLORS_APPEND:");
      final String body = data.substring(isAppend ? 14 : 7);
      List<String> parts = body.split('|ACTIVE:');
      if (!isAppend) {
        availableColors = [];
      }
      if (parts.isNotEmpty) {
        for (String entry in parts[0].split(',')) {
          int sep = entry.indexOf(':');
          if (sep > 0) {
            availableColors.add({
              'name': entry.substring(0, sep),
              'hex': normalizeRgb565Hex(entry.substring(sep + 1)),
            });
          }
        }
      }
      if (parts.length > 1) {
        for (String entry in parts[1].split(',')) {
          int sep = entry.indexOf(':');
          if (sep > 0) {
            String k = entry.substring(0, sep);
            String v = normalizeRgb565Hex(entry.substring(sep + 1));
            activeColors[k] = v;
            watchSettings[k] = v;
          }
        }
      }
      _colorsController.add(null);
      _addLog("Colors received: ${availableColors.length} colors");
      notifyListeners();
    } else if (data.startsWith("LAYOUT:")) {
      try {
        String payload = data.substring(7);
        List<String> parts = payload.split('|');
        if (parts.isNotEmpty) {
          int numPages = int.tryParse(parts[0]) ?? 0;
          homeGridPage = (parts.length > 1) ? (int.tryParse(parts[1]) ?? 0) : 0;
          List<List<int>> newLayout = [];
          for (int i = 2; i <= numPages + 1 && i < parts.length; i++) {
            List<int> page = parts[i]
                .split(',')
                .map((e) => int.tryParse(e) ?? 0)
                .toList();
            while (page.length < 9) {
              page.add(0);
            }
            if (page.length > 9) page = page.sublist(0, 9);
            newLayout.add(page);
          }
          layoutPages = newLayout;
          _layoutController.add(null);
          _addLog("Layout received: $numPages pages");
          notifyListeners();
        }
      } catch(e) {
        _addLog("Layout parse error: $e");
      }
    } else if (data == "OK:LAYOUT_SAVED") {
      _addLog("Layout saved successfully");
      if (_layoutSavedCompleter != null && !_layoutSavedCompleter!.isCompleted) {
        _layoutSavedCompleter!.complete(true);
      }
    } else if (data.startsWith("QS_CONFIG:")) {
      String payload = data.substring(10);
      List<String> parts = payload.split(',');
      if (parts.length == 12) {
        qsConfig = parts.map((e) => int.tryParse(e) ?? 0).toList();
        _qsController.add(null);
        _addLog("QS Config received.");
        notifyListeners();
      }
    } else if (data.startsWith("BGLIST:")) {
      String payload = data.substring(7);
      backgroundFiles = [];
      if (payload != "EMPTY") {
        for (String entry in payload.split(',')) {
          int sep = entry.indexOf(':');
          if (sep > 0) {
            backgroundFiles.add({
              'name': entry.substring(0, sep),
              'active': entry.substring(sep + 1) == '1',
            });
          }
        }
      }
      _bgController.add(null);
      _addLog("Backgrounds: ${backgroundFiles.length} files");
      notifyListeners();
    } else if (data.startsWith("THUMB_START:")) {
      // Format: THUMB_START:width:height
      var parts = data.substring(12).split(':');
      if (parts.length >= 2) {
        _thumbW = int.tryParse(parts[0]) ?? 0;
        _thumbH = int.tryParse(parts[1]) ?? 0;
        _thumbPixels = [];
        _addLog("Thumb start: ${_thumbW}x$_thumbH");
      }
    } else if (data.startsWith("THUMB_DATA:")) {
      String hexData = data.substring(11);
      // Parse hex pairs into RGB565 pixels
      for (int i = 0; i + 3 < hexData.length; i += 4) {
        int pixel = int.tryParse(hexData.substring(i, i + 4), radix: 16) ?? 0;
        _thumbPixels.add(pixel);
      }
    } else if (data == "THUMB_END") {
      if (_thumbW > 0 && _thumbH > 0 && _thumbTarget.isNotEmpty) {
        final expectedPixels = _thumbW * _thumbH;
        if (_thumbPixels.isNotEmpty) {
          // Se mancano pochi pixel a causa di un pacchetto BLE perso, completa con pixel nero
          while (_thumbPixels.length < expectedPixels) {
            _thumbPixels.add(0);
          }
          final rgba = Uint8List(expectedPixels * 4);
          for (int i = 0; i < expectedPixels; i++) {
            int p = _thumbPixels[i];
            int r = ((p >> 11) & 0x1F) * 255 ~/ 31;
            int g = ((p >> 5) & 0x3F) * 255 ~/ 63;
            int b = (p & 0x1F) * 255 ~/ 31;
            rgba[i * 4] = r;
            rgba[i * 4 + 1] = g;
            rgba[i * 4 + 2] = b;
            rgba[i * 4 + 3] = 255;
          }
          thumbnails[_thumbTarget] = rgba;
          _addLog("Thumb received: $_thumbTarget (${_thumbPixels.length}px)");
        } else {
          _addLog("Thumb empty: $_thumbTarget");
        }
        _thumbController.add(_thumbTarget);
        notifyListeners();
      }
      _thumbPixels = [];
      _thumbTarget = '';
    } else if (data.startsWith("ERR:")) {
      final err = data.substring(4);
      lastBleError = err;
      _addLog("ERR from watch: $err");
      if (_thumbTarget.isNotEmpty) {
        final failedTarget = _thumbTarget;
        _thumbTarget = '';
        _thumbPixels = [];
        _thumbController.add(failedTarget);
        notifyListeners();
      }
      if (_uploadStartCompleter != null && !_uploadStartCompleter!.isCompleted) {
        _uploadStartCompleter!.complete(false);
      }
      if (_uploadEndCompleter != null && !_uploadEndCompleter!.isCompleted) {
        _uploadEndCompleter!.complete(false);
      }
      if (_chunkCompleter != null && !_chunkCompleter!.isCompleted) {
        _chunkCompleter!.complete(null);
      }
    } else if (data.startsWith("BG_CHUNK:")) {
      try {
        final p1 = data.indexOf(':', 9);
        final p2 = data.indexOf(':', p1 + 1);
        final p3 = data.indexOf(':', p2 + 1);
        if (p1 > 0 && p2 > 0 && p3 > 0) {
          final offset = int.tryParse(data.substring(9, p1)) ?? 0;
          final count = int.tryParse(data.substring(p1 + 1, p2)) ?? 0;
          final total = int.tryParse(data.substring(p2 + 1, p3)) ?? 54400;
          final hex = data.substring(p3 + 1);
          final pixels = <int>[];
          for (int i = 0; i + 3 < hex.length; i += 4) {
            pixels.add(int.tryParse(hex.substring(i, i + 4), radix: 16) ?? 0);
          }
          if (_chunkCompleter != null && !_chunkCompleter!.isCompleted) {
            _chunkCompleter!.complete(BgChunkResult(offset, count, total, pixels));
          }
        }
      } catch (e) {
        if (_chunkCompleter != null && !_chunkCompleter!.isCompleted) {
          _chunkCompleter!.complete(null);
        }
      }
    } else if (data.startsWith("DL_START:")) {
      _dlTotalPixels = int.tryParse(data.substring(9)) ?? 0;
      _dlPixels = [];
      downloadProgress = 0.0;
      _addLog("Download start: $_dlTotalPixels pixels");
      notifyListeners();
    } else if (data.startsWith("DL_DATA:")) {
      String hexData = data.substring(8);
      for (int i = 0; i + 3 < hexData.length; i += 4) {
        int pixel = int.tryParse(hexData.substring(i, i + 4), radix: 16) ?? 0;
        _dlPixels.add(pixel);
      }
      if (_dlTotalPixels > 0) {
        downloadProgress = (_dlPixels.length / _dlTotalPixels).clamp(0.0, 1.0);
        // Notifica UI ogni 2500 pixel (~5%) o quando il download è completato
        if (_dlPixels.length % 2500 == 0 || _dlPixels.length >= _dlTotalPixels) {
          notifyListeners();
        }
        if (_dlPixels.length >= _dlTotalPixels) {
          _addLog("Download auto-complete: ${_dlPixels.length} pixels");
          if (_dlCompleter != null && !_dlCompleter!.isCompleted) {
            _dlCompleter!.complete(List<int>.from(_dlPixels));
          }
        }
      }
    } else if (data.contains("DL_END")) {
      if (_dlCompleter != null && !_dlCompleter!.isCompleted) {
        _addLog("Download DL_END: ${_dlPixels.length} pixels");
        downloadProgress = 1.0;
        notifyListeners();
        _dlCompleter!.complete(List<int>.from(_dlPixels));
      }
      _dlPixels = [];
    } else if (data.startsWith("OK:")) {
      String ack = data.substring(3);
      _addLog("ACK: $ack");
      if (ack == "UPLOAD_READY") {
        if (_uploadStartCompleter != null && !_uploadStartCompleter!.isCompleted) {
          _uploadStartCompleter!.complete(true);
        }
      } else if (ack == "CHUNK") {
        if (_chunkAckCompleter != null && !_chunkAckCompleter!.isCompleted) {
          _chunkAckCompleter!.complete();
        }
      } else if (ack == "BG_UPLOADED") {
        if (_uploadEndCompleter != null && !_uploadEndCompleter!.isCompleted) {
          _uploadEndCompleter!.complete(true);
        }
      }
      if (ack == "COLOR_ADDED" || ack == "COLOR_RENAMED" || ack == "COLOR_DELETED") requestColors();
      if (ack == "BG_SET" || ack == "BG_REMOVED" || ack == "BG_CLEARED") requestBgList();
    } else if (data.startsWith("HA_TRIG:")) {
      // Ricevuto trigger tocco blocco domotica dallo smartwatch: HA_TRIG:<slot>
      final slotStr = data.substring(8).trim();
      final slotId = int.tryParse(slotStr);
      if (slotId != null) {
        _addLog("HA Trigger ricevuto per slot #$slotId");
        _haTriggerController.add(slotId);
      } else {
        _addLog("HA Trigger non valido: $data");
      }
    } else if (data.startsWith("PRINT_CMD:")) {
      // Ricevuto comando interattivo stampante 3D dall'orologio: PRINT_CMD:STOP / PAUSE / RESUME
      final cmd = data.substring(10).trim().toUpperCase();
      _addLog("3D Printer comando ricevuto da orologio: $cmd");
      _printerCmdController.add(cmd);
    } else if (data.trim() == "GET_PRINT_DATA" || data.trim() == "GET_PRINT_THUMB") {
      final cmd = data.trim();
      _addLog("Richiesta 3D dall'orologio ($cmd)");
      _printerCmdController.add(cmd);
    }
  }

  /// Stores an already-computed 80x42 RGBA thumbnail immediately (e.g. after local upload).
  void setThumbnail(String filename, Uint8List rgba) {
    final clean = filename.startsWith('/') ? filename.substring(1) : filename;
    thumbnails[clean] = rgba;
    notifyListeners();
  }

  Future<void> sendCommand(String command) async {
    if (_connectionState != BleConnectionState.connected || _txCharacteristic == null) {
      _addLog("Cannot send: not connected");
      return;
    }

    // Se e' in corso un trasferimento sfondo, sopprimi telemetria non urgente per evitare congestione GATT
    if (isTransferringBg &&
        !command.startsWith("UPLOAD_BG") &&
        !command.startsWith("GET_BG") &&
        !command.startsWith("SET_BG") &&
        !command.startsWith("DOWNLOAD_BG") &&
        !command.startsWith("REMOVE_BG") &&
        !command.startsWith("DEL_BG")) {
      return;
    }

    final completer = Completer<void>();
    final prev = _bleWriteChain;
    _bleWriteChain = completer.future;
    bool lostConnection = false;

    try {
      await prev;
      if (_connectionState == BleConnectionState.connected && _txCharacteristic != null) {
        final dev = _connectedDevice;
        if (dev == null || !dev.isConnected) {
          lostConnection = true;
          _addLog("GATT disconnesso rilevato prima dell'invio ($command)");
        } else {
          _addLog("TX: $command");
          List<int> bytes = utf8.encode(command);
          try {
            await _txCharacteristic!
                .write(bytes, withoutResponse: false)
                .timeout(const Duration(seconds: 4));
          } catch (writeErr) {
            if (_isDisconnectedBleError(writeErr)) {
              rethrow;
            }
            // Fallback a writeWithoutResponse se supportato dal GATT server (FASE 49.4)
            if (_txCharacteristic != null &&
                _txCharacteristic!.properties.writeWithoutResponse) {
              _addLog("Retry TX (withoutResponse): $command");
              await _txCharacteristic!
                  .write(bytes, withoutResponse: true)
                  .timeout(const Duration(seconds: 2));
            } else {
              rethrow;
            }
          }
          await Future.delayed(const Duration(milliseconds: 20));
        }
      }
    } catch (e) {
      if (_isDisconnectedBleError(e)) {
        lostConnection = true;
        _addLog("Connessione GATT persa su invio ($command): $e");
      } else {
        _addLog("Send failed: $e");
      }
    } finally {
      if (!completer.isCompleted) completer.complete();
    }

    if (lostConnection && !_disposed && _connectionState == BleConnectionState.connected) {
      _handleDisconnection();
    }
  }

  // =============================================================
  // GESTIONE SFONDI SMARTWATCH (MODALITÀ BLUETOOTH OTTIMIZZATA)
  // =============================================================

  Future<bool> selectBackgroundSmart(String filename) async {
    await sendCommand("SET_BG:$filename");
    await Future.delayed(const Duration(milliseconds: 80));
    await requestBgList();
    return true;
  }

  Future<bool> deleteBackgroundSmart(String filename) async {
    if (_connectionState != BleConnectionState.connected) return false;
    final clean = filename.replaceAll('/', '').trim();
    thumbnails.remove(filename);
    thumbnails.remove(clean);
    backgroundFiles.removeWhere((bg) {
      final n = (bg['name'] as String? ?? '').replaceAll('/', '').trim();
      return n == clean;
    });
    notifyListeners();
    await BackgroundCacheManager.deleteLocalBg(clean);
    await sendCommand("REMOVE_BG:$clean");
    await Future.delayed(const Duration(milliseconds: 150));
    await requestBgList();
    return true;
  }

  Future<bool> setSolidBackgroundSmart(String hex) async {
    await sendCommand("SET_COLOR:theme_screen_bg:$hex");
    await sendCommand("SET_BG:");
    await Future.delayed(const Duration(milliseconds: 80));
    await requestBgList();
    return true;
  }

  /// Auto-sync time with the watch on connect
  void _autoSyncTime() {
    final now = DateTime.now().toUtc();
    final cmd = "SYNC_TIME:${now.year}:${now.month}:${now.day}:${now.hour}:${now.minute}:${now.second}";
    sendCommand(cmd);
    _addLog("Auto time sync sent (UTC)");
  }

  /// Request fresh settings from the watch
  Future<void> requestSettings() async {
    await sendCommand("GET_SETTINGS");
  }

  /// Request color palette from the watch
  Future<void> requestColors() async {
    await sendCommand("GET_COLORS");
  }

  /// Rinomina un colore personalizzato nella palette dello smartwatch (FASE 24.1)
  Future<void> renameColor(String oldName, String newName) async {
    await sendCommand("RENAME_COLOR:$oldName:$newName");
  }

  /// Elimina definitivamente un colore personalizzato dalla palette (FASE 24.1)
  Future<void> deleteColor(String name) async {
    await sendCommand("DEL_COLOR:$name");
  }

  /// Request background file list from the watch
  Future<void> requestBgList() async {
    await sendCommand("GET_BG_LIST");
  }

  /// Request a thumbnail for a specific background file
  Future<void> requestThumbnail(String filename) async {
    _thumbTarget = filename;
    _thumbPixels = [];
    await sendCommand("GET_THUMB:$filename");
  }

  /// Download completo sfondo come pixel RGB565 via chunk pull affidabile
  Future<List<int>> downloadBackground(
    String filename, {
    void Function(double progress)? onProgress,
  }) async {
    _addLog("Avvio download BLE affidabile per $filename...");
    isTransferringBg = true;
    try {
      final List<int> pixels = List<int>.filled(54400, 0);
      int currentOffset = 0;
      const int chunkSize = 100;
      int totalPixels = 54400;
      int consecutiveFailures = 0;

      downloadProgress = 0.0;
      notifyListeners();

      while (currentOffset < totalPixels) {
        if (_connectionState != BleConnectionState.connected) {
          _addLog("Download interrotto: smartwatch disconnesso");
          return [];
        }

        int countToRequest = (totalPixels - currentOffset).clamp(1, chunkSize);
        _chunkCompleter = Completer<BgChunkResult?>();
        await sendCommand("GET_BG_CHUNK:$filename:$currentOffset:$countToRequest");

        BgChunkResult? res;
        try {
          res = await _chunkCompleter!.future.timeout(const Duration(milliseconds: 1500));
        } catch (e) {
          res = null;
        }

        if (res != null && res.pixels.isNotEmpty) {
          consecutiveFailures = 0;
          if (res.total > 0 && res.total != totalPixels) {
            totalPixels = res.total;
            if (pixels.length < totalPixels) {
              pixels.addAll(List<int>.filled(totalPixels - pixels.length, 0));
            }
          }

          for (int i = 0; i < res.pixels.length; i++) {
            int targetIdx = res.offset + i;
            if (targetIdx < pixels.length) {
              pixels[targetIdx] = res.pixels[i];
            }
          }
          currentOffset = res.offset + res.pixels.length;
          downloadProgress = (currentOffset / totalPixels).clamp(0.0, 1.0);
          if (onProgress != null) onProgress(downloadProgress);
          if (currentOffset % 5000 == 0 || currentOffset >= totalPixels) {
            notifyListeners();
          }
        } else {
          consecutiveFailures++;
          _addLog("Chunk BLE ritentato a offset $currentOffset ($consecutiveFailures/4)");
          if (consecutiveFailures >= 4) {
            _addLog("Download BLE terminato per troppi timeout.");
            return [];
          }
          await Future.delayed(const Duration(milliseconds: 100));
        }
      }

      downloadProgress = 1.0;
      notifyListeners();
      _addLog("Download BLE completato: ${pixels.length} pixel");
      return pixels;
    } finally {
      isTransferringBg = false;
    }
  }

  Future<List<int>> downloadBackgroundSmart(String filename) => downloadBackground(filename);

  /// Inizia la sessione di upload di uno sfondo e attende OK:UPLOAD_READY dal firmware con retry automatico
  Future<bool> startBackgroundUpload(String filename, int byteSize) async {
    lastBleError = null;
    isTransferringBg = true;
    for (int attempt = 1; attempt <= 3; attempt++) {
      _uploadStartCompleter = Completer<bool>();
      await sendCommand("UPLOAD_BG_START:$filename:$byteSize");
      try {
        final success = await _uploadStartCompleter!.future.timeout(const Duration(seconds: 4));
        if (success) {
          _addLog("Upload avviato con successo per $filename");
          return true;
        }
      } catch (e) {
        _addLog("Upload start timeout (tentativo $attempt/3)");
        if (attempt < 3) {
          await Future.delayed(const Duration(milliseconds: 200));
        }
      }
    }
    isTransferringBg = false;
    return false;
  }

  /// Invia un chunk esadecimale e attende l'ACK OK:CHUNK dal firmware con retry automatico
  Future<bool> sendUploadChunk(String chunkPayload, {int maxRetries = 3}) async {
    for (int attempt = 1; attempt <= maxRetries; attempt++) {
      _chunkAckCompleter = Completer<void>();
      await sendCommand("UPLOAD_BG_DATA:$chunkPayload");
      try {
        await _chunkAckCompleter!.future.timeout(const Duration(seconds: 4));
        return true;
      } catch (e) {
        _addLog("Chunk ACK timeout (tentativo $attempt/$maxRetries)");
        if (attempt < maxRetries) {
          await Future.delayed(const Duration(milliseconds: 100));
        }
      }
    }
    return false;
  }

  /// Finalizza la sessione di upload e attende conferma OK:BG_UPLOADED con retry automatico
  Future<bool> endBackgroundUpload() async {
    for (int attempt = 1; attempt <= 3; attempt++) {
      _uploadEndCompleter = Completer<bool>();
      await sendCommand("UPLOAD_BG_END");
      try {
        final ok = await _uploadEndCompleter!.future.timeout(const Duration(seconds: 5));
        if (ok) {
          isTransferringBg = false;
          return true;
        }
      } catch (e) {
        _addLog("Upload end timeout (tentativo $attempt/3)");
        if (attempt < 3) {
          await Future.delayed(const Duration(milliseconds: 200));
        }
      }
    }
    isTransferringBg = false;
    return false;
  }

  void setAutoReconnectEnabled(bool enabled) {
    _autoReconnectEnabled = enabled;
    if (!enabled) {
      _autoReconnectTimer?.cancel();
    }
    notifyListeners();
  }

  Future<void> disconnect() async {
    _isManualDisconnect = true;
    _autoReconnectTimer?.cancel();
    _addLog("Disconnecting (manual)...");
    await _connectedDevice?.disconnect();
    _handleDisconnection();
  }

  void _handleDisconnection() {
    if (_disposed) return;
    final staleDevice = _connectedDevice;
    final hadActiveState =
        _connectionState != BleConnectionState.disconnected ||
        staleDevice != null ||
        _txCharacteristic != null ||
        _rxCharacteristic != null;
    _cleanupConnectionResources();
    if (staleDevice != null) {
      unawaited(staleDevice.disconnect().catchError((_) {}));
    }
    if (hadActiveState) {
      _updateState(BleConnectionState.disconnected);
      _addLog("Disconnected");
    }

    if (!_isManualDisconnect &&
        _autoReconnectEnabled &&
        _autoReconnectTimer == null) {
      _scheduleAutoReconnect(resetTimer: true);
    }
  }

  void _scheduleAutoReconnect({bool resetTimer = false}) {
    if (_disposed || _isManualDisconnect || !_autoReconnectEnabled) return;
    _autoReconnectTimer?.cancel();
    _autoReconnectTimer = null;
    if (resetTimer || _disconnectTime == null) {
      _disconnectTime = DateTime.now();
      _consecutiveReconnectErrors = 0;
    }
    _addLog("Auto-reconnect a due velocità attivato (in attesa dello smartwatch)...");
    _scheduleNextReconnectAttempt(delayOverride: const Duration(milliseconds: 600));
  }

  void _scheduleNextReconnectAttempt({Duration? delayOverride}) {
    _autoReconnectTimer?.cancel();
    _autoReconnectTimer = null;
    if (_disposed || _isManualDisconnect || !_autoReconnectEnabled) return;
    if (_connectionState == BleConnectionState.connected) return;

    final elapsed = DateTime.now().difference(_disconnectTime ?? DateTime.now());
    final Duration interval;
    if (delayOverride != null) {
      interval = delayOverride;
    } else if (_consecutiveReconnectErrors >= 3) {
      final backoffSec = (4 * (1 << (_consecutiveReconnectErrors - 2).clamp(0, 3))).clamp(4, 30);
      interval = Duration(seconds: backoffSec);
    } else {
      // FASE 18.1: 4s in Fase Rapida (< 60s), 14s in Fase a Riposo (-75% consumo)
      interval = elapsed.inSeconds < 60
          ? const Duration(seconds: 4)
          : const Duration(seconds: 14);
    }

    _autoReconnectTimer = Timer(interval, () async {
      _autoReconnectTimer = null;
      if (_disposed || _isManualDisconnect || !_autoReconnectEnabled) return;
      if (_connectionState == BleConnectionState.connected) return;

      if (_isConnecting ||
          _isReconnecting ||
          _isScanningQuietly ||
          _connectionState == BleConnectionState.connecting ||
          _connectionState == BleConnectionState.scanning) {
        _scheduleNextReconnectAttempt();
        return;
      }

      await _attemptDirectReconnect();
      if (!_disposed &&
          !_isManualDisconnect &&
          _autoReconnectEnabled &&
          _connectionState != BleConnectionState.connected &&
          _autoReconnectTimer == null) {
        _scheduleNextReconnectAttempt();
      }
    });
  }

  /// Risveglio immediato allo sblocco dello schermo o accesso all'app (FASE 18.1):
  /// Azzera il contatore tornando in Fase Rapida senza sovrapporre tentativi concorrenti.
  void wakeUpAndReconnectImmediately() {
    if (_disposed || _isManualDisconnect || !_autoReconnectEnabled) return;
    if (_connectionState == BleConnectionState.connected) {
      final dev = _connectedDevice;
      final isAlive = dev != null &&
          dev.isConnected &&
          FlutterBluePlus.connectedDevices
              .any((d) => d.remoteId == dev.remoteId);
      if (!isAlive) {
        _addLog("Risveglio app: rilevata connessione fantasma -> riconnessione");
        _handleDisconnection();
      }
      return;
    }
    if (_connectionState != BleConnectionState.disconnected ||
        _isConnecting ||
        _isReconnecting ||
        _isScanningQuietly) {
      return;
    }
    _addLog("Risveglio sblocco/app: tentativo immediato e ripristino Fase Rapida (4s)");
    _disconnectTime = DateTime.now();
    _consecutiveReconnectErrors = 0;
    _autoReconnectTimer?.cancel();
    _autoReconnectTimer = null;
    unawaited(_attemptDirectReconnect().then((_) {
      if (!_disposed &&
          !_isManualDisconnect &&
          _autoReconnectEnabled &&
          _connectionState != BleConnectionState.connected &&
          _autoReconnectTimer == null) {
        _scheduleNextReconnectAttempt();
      }
    }));
  }

  Future<void> _attemptDirectReconnect() async {
    if (_disposed ||
        _isManualDisconnect ||
        !_autoReconnectEnabled ||
        _isConnecting ||
        _isReconnecting ||
        _isScanningQuietly ||
        _connectionState == BleConnectionState.connected) {
      return;
    }

    _isReconnecting = true;
    try {
      try {
        final isSupported = await FlutterBluePlus.isSupported;
        if (!isSupported) return;
        final adapterState = await FlutterBluePlus.adapterState.first
            .timeout(const Duration(seconds: 2));
        if (adapterState != BluetoothAdapterState.on) {
          _consecutiveReconnectErrors++;
          if (_connectionState != BleConnectionState.disconnected) {
            _updateState(BleConnectionState.disconnected);
          }
          return;
        }
      } catch (e) {
        if (_isMissingPluginError(e)) {
          prepareForEngineDetach();
          return;
        }
        _consecutiveReconnectErrors++;
        return;
      }

      // 1. Prova prima tramite lastDeviceId se noto
      if (_lastDeviceId != null && _lastDeviceId!.isNotEmpty) {
        final device = BluetoothDevice.fromId(_lastDeviceId!);
        _addLog("Tentativo riconnessione diretta a ${device.remoteId}...");
        final ok = await _connectAndSetupDevice(
          device,
          connectTimeout: const Duration(seconds: 8),
          persistDeviceId: false,
        );
        if (ok || _disposed || _isManualDisconnect || !_autoReconnectEnabled) {
          return;
        }
      }

      // 2. Fallback: scansione silente solo quando utile per non saturare la radio BLE
      if (!_disposed &&
          !_isManualDisconnect &&
          _autoReconnectEnabled &&
          _connectionState != BleConnectionState.connected &&
          (_lastDeviceId == null ||
              _lastDeviceId!.isEmpty ||
              _consecutiveReconnectErrors % 2 == 0)) {
        await _scanAndConnectQuietly();
      }

      if (!_disposed && _connectionState != BleConnectionState.connected) {
        _consecutiveReconnectErrors++;
      }
    } finally {
      _isReconnecting = false;
    }
  }

  Future<void> _scanAndConnectQuietly() async {
    if (_disposed ||
        _isManualDisconnect ||
        !_autoReconnectEnabled ||
        _isConnecting ||
        _isScanningQuietly ||
        _connectionState != BleConnectionState.disconnected) {
      return;
    }

    _isScanningQuietly = true;
    StreamSubscription? sub;
    BluetoothDevice? matchedDevice;
    try {
      final isSupported = await FlutterBluePlus.isSupported;
      if (!isSupported) return;
      final adapterState = await FlutterBluePlus.adapterState.first
          .timeout(const Duration(seconds: 2));
      if (adapterState != BluetoothAdapterState.on) return;

      _updateState(BleConnectionState.scanning);
      final completer = Completer<void>();
      sub = FlutterBluePlus.onScanResults.listen((results) {
        if (matchedDevice != null || _disposed) return;
        for (ScanResult r in results) {
          String name = r.device.platformName.isNotEmpty
              ? r.device.platformName
              : r.advertisementData.advName;
          final lower = name.toLowerCase();
          if (lower.contains("spacewatch") ||
              lower.contains("smartclock") ||
              (_lastDeviceId != null && r.device.remoteId.str == _lastDeviceId)) {
            matchedDevice = r.device;
            if (!completer.isCompleted) completer.complete();
            return;
          }
        }
      });

      bool isAndroid12Plus = false;
      if (Platform.isAndroid) {
        try {
          final androidInfo = await DeviceInfoPlugin().androidInfo;
          isAndroid12Plus = androidInfo.version.sdkInt >= 31;
        } catch (_) {}
      }

      final scanFuture = FlutterBluePlus.startScan(
        timeout: const Duration(seconds: 4),
        androidUsesFineLocation: !isAndroid12Plus,
      );
      await Future.any([
        scanFuture,
        completer.future.timeout(const Duration(seconds: 4), onTimeout: () {}),
      ]);

      await sub.cancel();
      sub = null;
      try {
        await FlutterBluePlus.stopScan();
      } catch (_) {}

      if (matchedDevice != null && !_disposed && !_isManualDisconnect) {
        _isScanningQuietly = false;
        await connectToDevice(matchedDevice!);
        return;
      }
      if (!_disposed && _connectionState == BleConnectionState.scanning) {
        _updateState(BleConnectionState.disconnected);
      }
    } catch (e) {
      if (_isMissingPluginError(e)) {
        prepareForEngineDetach();
      } else if (!_disposed && _connectionState == BleConnectionState.scanning) {
        _updateState(BleConnectionState.disconnected);
      }
    } finally {
      await sub?.cancel();
      _isScanningQuietly = false;
    }
  }

  @override
  void dispose() {
    prepareForEngineDetach();
    _settingsController.close();
    _colorsController.close();
    _bgController.close();
    _thumbController.close();
    _haTriggerController.close();
    _printerCmdController.close();
    super.dispose();
  }
}
