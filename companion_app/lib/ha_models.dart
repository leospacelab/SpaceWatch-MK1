import 'dart:convert';

/// Rappresenta una funzione/azione attivabile su un dispositivo Home Assistant.
class HaFunction {
  final String id; // es. "toggle", "turn_on_100", "turn_off", "night_mode"
  final String label; // es. "Toggle", "Accendi 100%", "Spegni", "Notte (10%)"
  final String service; // es. "toggle", "turn_on", "turn_off", "open_cover", etc.
  final Map<String, dynamic>? serviceData; // es. {"brightness_pct": 10}
  final int defaultIconId; // Icona suggerita per lo smartwatch

  const HaFunction({
    required this.id,
    required this.label,
    required this.service,
    this.serviceData,
    this.defaultIconId = 1,
  });

  Map<String, dynamic> toJson() => {
    'id': id,
    'label': label,
    'service': service,
    if (serviceData != null) 'serviceData': serviceData,
    'defaultIconId': defaultIconId,
  };

  factory HaFunction.fromJson(Map<String, dynamic> json) => HaFunction(
    id: json['id'] as String,
    label: json['label'] as String,
    service: json['service'] as String,
    serviceData: json['serviceData'] != null ? Map<String, dynamic>.from(json['serviceData'] as Map) : null,
    defaultIconId: json['defaultIconId'] as int? ?? 1,
  );
}

/// Rappresenta un dispositivo/entità di Home Assistant con le funzioni disponibili.
class HaDevice {
  final String entityId; // es. "light.salotto"
  final String friendlyName; // es. "Luce Salotto"
  final String domain; // es. "light", "switch", "cover", "climate", "scene", "script"
  final String state; // es. "on", "off", "open", "closed", "unavailable"
  final Map<String, dynamic> attributes;
  final List<HaFunction> availableFunctions;

  const HaDevice({
    required this.entityId,
    required this.friendlyName,
    required this.domain,
    required this.state,
    this.attributes = const {},
    this.availableFunctions = const [],
  });

  Map<String, dynamic> toJson() => {
    'entityId': entityId,
    'friendlyName': friendlyName,
    'domain': domain,
    'state': state,
    'attributes': attributes,
    'availableFunctions': availableFunctions.map((f) => f.toJson()).toList(),
  };

  factory HaDevice.fromJson(Map<String, dynamic> json) => HaDevice(
    entityId: json['entityId'] as String,
    friendlyName: json['friendlyName'] as String,
    domain: json['domain'] as String,
    state: json['state'] as String? ?? '',
    attributes: json['attributes'] != null ? Map<String, dynamic>.from(json['attributes'] as Map) : const {},
    availableFunctions: (json['availableFunctions'] as List<dynamic>?)
            ?.map((f) => HaFunction.fromJson(Map<String, dynamic>.from(f as Map)))
            .toList() ??
        const [],
  );
}

/// Rappresenta un singolo widget domotico configurato e assegnato a uno slot dell'orologio (slot 0..15).
class HaWatchWidget {
  final int slotId; // Indice slot (0..15)
  String label; // Nome breve mostrato sull'orologio (max 10-12 caratteri)
  int iconId; // ID Icona firmware (1=Luce, 2=Presa, 3=Su, 4=Giù, 5=Stop, 6=Clima, 7=Scena, ecc.)
  final String entityId; // es. "light.salotto"
  final String domain; // es. "light"
  final String service; // es. "toggle"
  final Map<String, dynamic>? serviceData; // es. {"brightness": 255}
  final int spanCols; // FASE 26.5: colonne occupate (1..3, default 1)
  final int spanRows; // FASE 26.5: righe occupate (1..2, default 1)
  final int alignH; // 0 = Centro, 1 = Sinistra, 2 = Destra
  final int alignV; // 0 = Centro, 1 = In Alto, 2 = In Basso

  HaWatchWidget({
    required this.slotId,
    required this.label,
    required this.iconId,
    required this.entityId,
    required this.domain,
    required this.service,
    this.serviceData,
    this.spanCols = 1,
    this.spanRows = 1,
    this.alignH = 0,
    this.alignV = 0,
  });

  /// Crea una copia con eventuali campi aggiornati
  HaWatchWidget copyWith({
    int? slotId,
    String? label,
    int? iconId,
    String? entityId,
    String? domain,
    String? service,
    Map<String, dynamic>? serviceData,
    int? spanCols,
    int? spanRows,
    int? alignH,
    int? alignV,
  }) {
    return HaWatchWidget(
      slotId: slotId ?? this.slotId,
      label: label ?? this.label,
      iconId: iconId ?? this.iconId,
      entityId: entityId ?? this.entityId,
      domain: domain ?? this.domain,
      service: service ?? this.service,
      serviceData: serviceData ?? this.serviceData,
      spanCols: spanCols ?? this.spanCols,
      spanRows: spanRows ?? this.spanRows,
      alignH: alignH ?? this.alignH,
      alignV: alignV ?? this.alignV,
    );
  }

  Map<String, dynamic> toJson() => {
    'slotId': slotId,
    'label': label,
    'iconId': iconId,
    'entityId': entityId,
    'domain': domain,
    'service': service,
    'spanCols': spanCols,
    'spanRows': spanRows,
    'alignH': alignH,
    'alignV': alignV,
    if (serviceData != null) 'serviceData': serviceData,
  };

  factory HaWatchWidget.fromJson(Map<String, dynamic> json) => HaWatchWidget(
    slotId: json['slotId'] as int,
    label: json['label'] as String,
    iconId: json['iconId'] as int,
    entityId: json['entityId'] as String,
    domain: json['domain'] as String,
    service: json['service'] as String,
    serviceData: json['serviceData'] != null ? Map<String, dynamic>.from(json['serviceData'] as Map) : null,
    spanCols: json['spanCols'] as int? ?? 1,
    spanRows: json['spanRows'] as int? ?? 1,
    alignH: json['alignH'] as int? ?? 0,
    alignV: json['alignV'] as int? ?? 0,
  );

  static String encodeList(List<HaWatchWidget> widgets) {
    return jsonEncode(widgets.map((w) => w.toJson()).toList());
  }

  static List<HaWatchWidget> decodeList(String jsonString) {
    if (jsonString.trim().isEmpty) return [];
    try {
      final List<dynamic> list = jsonDecode(jsonString) as List<dynamic>;
      return list.map((item) => HaWatchWidget.fromJson(Map<String, dynamic>.from(item as Map))).toList();
    } catch (_) {
      return [];
    }
  }
}

/// Identificatori delle icone per i blocchi domotica sullo smartwatch (firmware & companion app)
class HaIcons {
  static const int light = 1;      // Lampadina / Luce
  static const int switchPlug = 2; // Presa / Interruttore
  static const int coverUp = 3;    // Tapparella Su / Apri
  static const int coverDown = 4;  // Tapparella Giù / Chiudi
  static const int coverStop = 5;  // Stop / Pausa
  static const int climate = 6;    // Termostato / Clima
  static const int scene = 7;      // Scena / Script / Stellina
  static const int lock = 8;       // Serratura / Sicurezza
  static const int fan = 9;        // Ventilatore / Ventola
  static const int brightness = 10; // Dimmer / Luminosità luce
  static const int inching = 11;   // Pulsante momentaneo / Impulso / Inching
  static const int colorWheel = 12;// Ruota / Palette colori LED

  static const Map<int, String> names = {
    light: 'Luce',
    switchPlug: 'Presa',
    coverUp: 'Tapparella Su',
    coverDown: 'Tapparella Giù',
    coverStop: 'Stop',
    climate: 'Clima',
    scene: 'Scena / Script',
    lock: 'Serratura',
    fan: 'Ventilatore',
    brightness: 'Luminosità',
    inching: 'Impulso (Inching)',
    colorWheel: 'Colore LED',
  };
}

/// Parser intelligente per trasformare gli stati ricevuti da Home Assistant (`/api/states`)
/// in dispositivi (`HaDevice`) con relative funzioni selezionabili (`HaFunction`).
class HaParser {
  /// Domini supportati per la domotica dello smartwatch
  static const supportedDomains = {
    'light',
    'switch',
    'cover',
    'climate',
    'scene',
    'script',
    'button',       // es. Ring Intercom "Apri porta" (button.xxx_open_door)
    'input_button', // pulsanti helper di Home Assistant
    'lock',         // serrature / citofoni (es. Ring Intercom su versioni con lock)
  };

  /// Converte la risposta JSON di `/api/states` in una lista di `HaDevice`
  static List<HaDevice> parseStates(List<dynamic> statesJson) {
    final List<HaDevice> devices = [];

    for (final raw in statesJson) {
      if (raw is! Map<String, dynamic>) continue;
      final entityId = raw['entity_id'] as String? ?? '';
      if (entityId.isEmpty || !entityId.contains('.')) continue;

      final domain = entityId.split('.').first;
      if (!supportedDomains.contains(domain)) continue;

      final state = raw['state'] as String? ?? '';
      final attributes = raw['attributes'] != null ? Map<String, dynamic>.from(raw['attributes'] as Map) : <String, dynamic>{};
      final friendlyName = attributes['friendly_name'] as String? ?? entityId;

      final functions = buildFunctions(domain, entityId, state, attributes);

      // Aggiungiamo solo dispositivi che hanno almeno una funzione attivabile
      if (functions.isNotEmpty) {
        devices.add(HaDevice(
          entityId: entityId,
          friendlyName: friendlyName,
          domain: domain,
          state: state,
          attributes: attributes,
          availableFunctions: functions,
        ));
      }
    }

    // Ordina alfabeticamente per nome leggibile
    devices.sort((a, b) => a.friendlyName.toLowerCase().compareTo(b.friendlyName.toLowerCase()));
    return devices;
  }

  /// Genera le funzioni contestuali in base al dominio e agli attributi dell'entità
  static List<HaFunction> buildFunctions(
    String domain,
    String entityId,
    String state,
    Map<String, dynamic> attributes,
  ) {
    final List<HaFunction> functions = [];

    switch (domain) {
      case 'light':
        // 1. Toggle generico
        functions.add(const HaFunction(
          id: 'toggle',
          label: 'Toggle (Accendi/Spegni)',
          service: 'toggle',
          defaultIconId: HaIcons.light,
        ));

        // 2. Accendi (100% luminosità)
        functions.add(const HaFunction(
          id: 'turn_on_100',
          label: 'Accendi 100%',
          service: 'turn_on',
          serviceData: {'brightness_pct': 100},
          defaultIconId: HaIcons.light,
        ));

        // 3. Spegni
        functions.add(const HaFunction(
          id: 'turn_off',
          label: 'Spegni',
          service: 'turn_off',
          defaultIconId: HaIcons.light,
        ));

        // 4. Funzioni dimmer / luminosità graduata (se supportate)
        final supportedColorModes = attributes['supported_color_modes'] as List<dynamic>?;
        final hasDimming = supportedColorModes != null &&
            supportedColorModes.any((mode) => mode != 'onoff');

        if (hasDimming || attributes.containsKey('brightness')) {
          functions.add(const HaFunction(
            id: 'brightness_up_25',
            label: 'Luminosità +25%',
            service: 'turn_on',
            serviceData: {'brightness_step_pct': 25},
            defaultIconId: HaIcons.brightness,
          ));
          functions.add(const HaFunction(
            id: 'brightness_down_25',
            label: 'Luminosità -25%',
            service: 'turn_on',
            serviceData: {'brightness_step_pct': -25},
            defaultIconId: HaIcons.brightness,
          ));
          functions.add(const HaFunction(
            id: 'brightness_50',
            label: 'Luminosità 50%',
            service: 'turn_on',
            serviceData: {'brightness_pct': 50},
            defaultIconId: HaIcons.brightness,
          ));
          functions.add(const HaFunction(
            id: 'night_mode',
            label: 'Luce Notte (10%)',
            service: 'turn_on',
            serviceData: {'brightness_pct': 10},
            defaultIconId: HaIcons.brightness,
          ));
        }

        // 5. Selettore colori LED / Palette (se supporta colori o temperature colore)
        final hasColor = supportedColorModes != null &&
            supportedColorModes.any((mode) => ['hs', 'rgb', 'rgbw', 'rgbww', 'xy'].contains(mode));

        if (hasColor || attributes.containsKey('rgb_color')) {
          functions.add(const HaFunction(
            id: 'color_warm_white',
            label: 'Luce Calda (2700K)',
            service: 'turn_on',
            serviceData: {'color_temp_kelvin': 2700},
            defaultIconId: HaIcons.colorWheel,
          ));
          functions.add(const HaFunction(
            id: 'color_cool_white',
            label: 'Luce Fredda (5500K)',
            service: 'turn_on',
            serviceData: {'color_temp_kelvin': 5500},
            defaultIconId: HaIcons.colorWheel,
          ));
          functions.add(const HaFunction(
            id: 'color_red',
            label: 'Colore Rosso',
            service: 'turn_on',
            serviceData: {'rgb_color': [255, 0, 0]},
            defaultIconId: HaIcons.colorWheel,
          ));
          functions.add(const HaFunction(
            id: 'color_green',
            label: 'Colore Verde',
            service: 'turn_on',
            serviceData: {'rgb_color': [0, 255, 0]},
            defaultIconId: HaIcons.colorWheel,
          ));
          functions.add(const HaFunction(
            id: 'color_blue',
            label: 'Colore Blu',
            service: 'turn_on',
            serviceData: {'rgb_color': [0, 100, 255]},
            defaultIconId: HaIcons.colorWheel,
          ));
          functions.add(const HaFunction(
            id: 'color_purple',
            label: 'Colore Viola',
            service: 'turn_on',
            serviceData: {'rgb_color': [180, 0, 255]},
            defaultIconId: HaIcons.colorWheel,
          ));
          functions.add(const HaFunction(
            id: 'color_cyan',
            label: 'Colore Ciano',
            service: 'turn_on',
            serviceData: {'rgb_color': [0, 255, 220]},
            defaultIconId: HaIcons.colorWheel,
          ));
          functions.add(const HaFunction(
            id: 'color_yellow',
            label: 'Colore Giallo',
            service: 'turn_on',
            serviceData: {'rgb_color': [255, 200, 0]},
            defaultIconId: HaIcons.colorWheel,
          ));
        }

        // 6. Inching / Impulso momentaneo per lampade
        functions.add(const HaFunction(
          id: 'inching_flash',
          label: 'Flash / Lampeggio Impulso',
          service: 'turn_on',
          serviceData: {'flash': 'short'},
          defaultIconId: HaIcons.inching,
        ));
        break;

      case 'switch':
        // Prese, relè, interruttori
        functions.add(const HaFunction(
          id: 'toggle',
          label: 'Toggle (Accendi/Spegni)',
          service: 'toggle',
          defaultIconId: HaIcons.switchPlug,
        ));
        functions.add(const HaFunction(
          id: 'turn_on',
          label: 'Accendi',
          service: 'turn_on',
          defaultIconId: HaIcons.switchPlug,
        ));
        functions.add(const HaFunction(
          id: 'turn_off',
          label: 'Spegni',
          service: 'turn_off',
          defaultIconId: HaIcons.switchPlug,
        ));
        // Pulsante momentaneo / Impulso (Inching) per relè / cancelli / apriporta
        functions.add(const HaFunction(
          id: 'inching_pulse',
          label: 'Impulso (Inching)',
          service: 'turn_on',
          defaultIconId: HaIcons.inching,
        ));
        break;

      case 'cover':
        // Tapparelle, tende, serrande
        functions.add(const HaFunction(
          id: 'open_cover',
          label: 'Apri (Su)',
          service: 'open_cover',
          defaultIconId: HaIcons.coverUp,
        ));
        functions.add(const HaFunction(
          id: 'close_cover',
          label: 'Chiudi (Giù)',
          service: 'close_cover',
          defaultIconId: HaIcons.coverDown,
        ));
        functions.add(const HaFunction(
          id: 'stop_cover',
          label: 'Stop',
          service: 'stop_cover',
          defaultIconId: HaIcons.coverStop,
        ));
        break;

      case 'climate':
        // Climatizzatori, termostati
        functions.add(const HaFunction(
          id: 'temp_up',
          label: 'Temp +1°C',
          service: 'set_temperature',
          serviceData: {'temperature_offset': 1},
          defaultIconId: HaIcons.climate,
        ));
        functions.add(const HaFunction(
          id: 'temp_down',
          label: 'Temp -1°C',
          service: 'set_temperature',
          serviceData: {'temperature_offset': -1},
          defaultIconId: HaIcons.climate,
        ));
        functions.add(const HaFunction(
          id: 'turn_off',
          label: 'Spegni Clima',
          service: 'turn_off',
          defaultIconId: HaIcons.climate,
        ));
        functions.add(const HaFunction(
          id: 'turn_on',
          label: 'Accendi / Auto',
          service: 'turn_on',
          defaultIconId: HaIcons.climate,
        ));
        break;

      case 'scene':
        // Scene
        functions.add(const HaFunction(
          id: 'turn_on',
          label: 'Attiva Scena',
          service: 'turn_on',
          defaultIconId: HaIcons.scene,
        ));
        break;

      case 'script':
        // Script
        functions.add(const HaFunction(
          id: 'turn_on',
          label: 'Esegui Script',
          service: 'turn_on',
          defaultIconId: HaIcons.scene,
        ));
        break;

      case 'button':
      case 'input_button':
        // Pulsanti (es. Ring Intercom "Open door", riavvii, trigger)
        final isDoor = entityId.contains('door') ||
            entityId.contains('open') ||
            entityId.contains('intercom') ||
            entityId.contains('porta');
        functions.add(HaFunction(
          id: 'press',
          label: isDoor ? 'Apri Porta (Premi)' : 'Premi Pulsante',
          service: 'press',
          defaultIconId: isDoor ? HaIcons.lock : HaIcons.inching,
        ));
        break;

      case 'lock':
        // Serrature e citofoni
        functions.add(const HaFunction(
          id: 'unlock',
          label: 'Sblocca / Apri',
          service: 'unlock',
          defaultIconId: HaIcons.lock,
        ));
        functions.add(const HaFunction(
          id: 'lock',
          label: 'Blocca',
          service: 'lock',
          defaultIconId: HaIcons.lock,
        ));
        functions.add(const HaFunction(
          id: 'open',
          label: 'Apri (Scrocco)',
          service: 'open',
          defaultIconId: HaIcons.lock,
        ));
        break;
    }

    return functions;
  }

  /// FASE 19.1, 26.3 & 32.5: Filtro Entità Intelligente & Riconoscimento Stampanti 3D Universale
  /// Estrae e aggrega dispositivi di stampa 3D (Bambu Lab, Elegoo, Moonraker/Klipper, OctoPrint, PrusaLink o prefissi custom)
  static List<HaPrinter> parsePrinters(List<dynamic> statesJson, {List<String>? customPrefixes}) {
    final Map<String, Map<String, dynamic>> entityMap = {};
    for (final raw in statesJson) {
      if (raw is! Map<String, dynamic>) continue;
      final entityId = raw['entity_id'] as String? ?? '';
      if (entityId.isEmpty) continue;
      entityMap[entityId] = raw;
    }

    // 1. Individua tutte le entità candidate per le stampanti
    final Set<String> printerPrefixes = {};

    // FASE 32.5: Aggiunge prefissi personalizzati definiti manualmente dall'utente
    if (customPrefixes != null) {
      for (final cp in customPrefixes) {
        final clean = cp.trim().toLowerCase().replaceAll('sensor.', '').replaceAll('binary_sensor.', '');
        if (clean.isNotEmpty) {
          printerPrefixes.add(clean);
        }
      }
    }

    // Pattern per stampanti Bambu Lab (modello + numero seriale hardware, es. p2s_000000000000000)
    final bambuRegex = RegExp(r'^((?:p2s|p1s|p1p|x1c|x1e|a1m|a1)_[a-zA-Z0-9]+)', caseSensitive: false);

    for (final entry in entityMap.entries) {
      final entityId = entry.key;
      final raw = entry.value;
      final lower = entityId.toLowerCase();
      final domain = entityId.split('.').first;

      // Scarta tassativamente entità che NON sono sensori di stato o telemetria della stampante
      if (domain == 'update' || domain == 'camera' || domain == 'image' || domain == 'light' ||
          domain == 'select' || domain == 'number' || domain == 'switch' || domain == 'media_player') {
        continue;
      }

      final parts = entityId.split('.');
      if (parts.length != 2) continue;
      final objectId = parts[1];
      final attrs = raw['attributes'] as Map<String, dynamic>? ?? {};
      final fn = (attrs['friendly_name'] as String? ?? '').toLowerCase();

      // a) Se è una Bambu Lab con seriale hardware: estrae l'identificatore univoco del dispositivo fisico
      final bambuMatch = bambuRegex.firstMatch(objectId);
      if (bambuMatch != null) {
        final deviceRoot = bambuMatch.group(1)!.toLowerCase();
        printerPrefixes.add(deviceRoot);
        continue;
      }

      // b) Altre stampanti 3D (Klipper, OctoPrint, Elegoo, Prusa, Creality/Ender)
      bool isCandidate = lower.contains('_print_status') ||
          lower.contains('_print_state') ||
          lower.contains('_print_progress') ||
          lower.contains('_print_percentage') ||
          lower.contains('_gcode_state') ||
          lower.contains('_current_stage') ||
          lower.contains('_stage') ||
          lower.contains('_subtask_name') ||
          lower.contains('_in_linea') ||
          lower.contains('_errore_di_stampa') ||
          lower.contains('_temperatura_ugello') ||
          lower.contains('_temperatura_piatto') ||
          lower.contains('_progresso_stampa') ||
          lower.contains('_progresso_di_stampa') ||
          attrs.containsKey('gcode_state') ||
          attrs.containsKey('subtask_name') ||
          attrs.containsKey('nozzle_temperatures') ||
          attrs.containsKey('print_percentage') ||
          attrs.containsKey('stage') ||
          ((lower.contains('bambu') || lower.contains('klipper') || lower.contains('octoprint') || lower.contains('prusa') || lower.contains('elegoo') || lower.contains('ender')) &&
              (lower.contains('status') || lower.contains('state') || lower.contains('print') || lower.contains('printer') || lower.contains('stampa') || lower.contains('in_linea') || lower.contains('temperatura') || lower.contains('ugello') || lower.contains('piatto') || fn.contains('printer') || fn.contains('stampante') || fn.contains('bambu')));

      if (isCandidate) {
        // Rimuove i suffissi noti per estrarre il prefisso radice della stampante
        String prefix = objectId
            .replaceAll('_print_status', '')
            .replaceAll('_print_state', '')
            .replaceAll('_gcode_state', '')
            .replaceAll('_print_progress', '')
            .replaceAll('_print_percentage', '')
            .replaceAll('_current_stage', '')
            .replaceAll('_stage', '')
            .replaceAll('_subtask_name', '')
            .replaceAll('_current_state', '')
            .replaceAll('_status', '')
            .replaceAll('_state', '')
            .replaceAll('_in_linea', '')
            .replaceAll('_errore_di_stampa', '')
            .replaceAll('_errori_hms', '')
            .replaceAll('_temperatura_ugello', '')
            .replaceAll('_temperatura_piatto', '')
            .replaceAll('_progresso_di_stampa', '')
            .replaceAll('_progresso_stampa', '')
            .replaceAll('_tempo_rimanente', '')
            .replaceAll('_stato_del_filamento_di_estrusore', '')
            .replaceAll('_aggiornamento_firmware', '')
            .replaceAll('_controllo_dei_blocchi_mqtt_ibrido', '')
            .replaceAll('_porta_dell_armadio', '')
            .replaceAll('_modalita_lan_sviluppatore', '')
            .replaceAll('_firmware_di_crittografia_mqtt', '')
            .replaceAll('_externalspool_attivo', '')
            .replaceAll('_registra_timelapse', '');

        // Rimuove eventuali suffissi AMS per estrarre la radice della stampante
        if (prefix.contains('_ams_')) {
          prefix = prefix.substring(0, prefix.indexOf('_ams_'));
        }

        // Escludi parole generiche non-dispositivo
        if (prefix.isNotEmpty && prefix.length >= 3 && prefix != 'update' && !prefix.endsWith('_update')) {
          printerPrefixes.add(prefix);
        }
      }
    }

    final List<HaPrinter> printers = [];

    for (final prefix in printerPrefixes) {
      Map<String, dynamic>? statusEntity;
      Map<String, dynamic>? progressEntity;
      Map<String, dynamic>? nozzleTempEntity;
      Map<String, dynamic>? bedTempEntity;
      Map<String, dynamic>? chamberTempEntity;
      Map<String, dynamic>? amsTempEntity;
      Map<String, dynamic>? amsHumidityEntity;
      Map<String, dynamic>? currentLayerEntity;
      Map<String, dynamic>? totalLayerEntity;
      Map<String, dynamic>? remainingTimeEntity;
      Map<String, dynamic>? coverImageEntity;
      Map<String, dynamic>? subtaskEntity;
      Map<String, dynamic>? onlineEntity;
      String? pauseEntityId;
      String? resumeEntityId;
      String? stopEntityId;

      final modelPrefix = prefix.contains('_') ? prefix.substring(0, prefix.indexOf('_')) : prefix;

      // Cerca entità correlate a questo prefisso
      for (final entry in entityMap.entries) {
        final eId = entry.key;
        final raw = entry.value;
        final lower = eId.toLowerCase();
        final matchesPrefix = lower.contains(prefix.toLowerCase()) ||
                             (modelPrefix.length >= 2 && lower.contains(modelPrefix.toLowerCase()));
        if (!matchesPrefix) continue;

        final domain = eId.split('.').first;

        if (domain == 'sensor' || domain == 'binary_sensor') {
          if (lower.contains('in_linea') || lower.contains('_online')) {
            onlineEntity = raw;
          }
          if (lower.endsWith('_print_status') || lower.endsWith('_print_state') || lower.endsWith('_gcode_state') || lower.endsWith('_current_state') || lower.contains('stato_di_stampa') || (statusEntity == null && (lower.contains('gcode_state') || lower.contains('status') || lower.contains('stage') || lower.contains('fase_corrente')))) {
            statusEntity = raw;
          } else if (lower.endsWith('_print_progress') || lower.endsWith('_progress') || lower.endsWith('_print_percentage') || lower.contains('progress') || lower.contains('progresso') || lower.contains('percentuale')) {
            progressEntity = raw;
          } else if ((lower.contains('nozzle') || lower.contains('toolhead') || lower.contains('extruder') || lower.contains('ugello') || lower.contains('estrusore')) &&
                     (lower.contains('temp') || lower.contains('temperatura')) &&
                     !lower.contains('dimensione') && !lower.contains('size') && !lower.contains('target') && !lower.contains('obiettivo')) {
            nozzleTempEntity = raw;
          } else if ((lower.contains('bed') || lower.contains('piatto') || lower.contains('letto')) &&
                     (lower.contains('temp') || lower.contains('temperatura')) &&
                     !lower.contains('attivo') && !lower.contains('tipo') && !lower.contains('target') && !lower.contains('obiettivo')) {
            bedTempEntity = raw;
          } else if ((lower.contains('chamber') || lower.contains('camera')) &&
                     (lower.contains('temp') || lower.contains('temperatura')) &&
                     !lower.contains('target') && !lower.contains('obiettivo')) {
            chamberTempEntity = raw;
          } else if ((lower.contains('ams') || lower.contains('essiccatore')) &&
                     (lower.contains('temp') || lower.contains('temperatura')) &&
                     !lower.contains('target') && !lower.contains('obiettivo')) {
            amsTempEntity = raw;
          } else if ((lower.contains('ams') || lower.contains('essiccatore') || lower.contains('filamento')) &&
                     (lower.contains('humidity') || lower.contains('umidita') || lower.contains('umidit')) &&
                     !lower.contains('target') && !lower.contains('obiettivo')) {
            amsHumidityEntity = raw;
          } else if (lower.endsWith('_current_layer') || lower.endsWith('layer_num') || lower.contains('livello_corrente') || (lower.contains('layer') && !lower.contains('total') && !lower.contains('totali'))) {
            currentLayerEntity = raw;
          } else if (lower.endsWith('_total_layer_count') || lower.endsWith('_total_layer') || lower.endsWith('_total_layers') || lower.contains('livelli_totali') || (lower.contains('layer') && (lower.contains('total') || lower.contains('totali')))) {
            totalLayerEntity = raw;
          } else if ((lower.endsWith('_remaining_time') || lower.endsWith('_print_time_left') || lower.endsWith('_eta') || lower.contains('tempo_rimanente') || lower.contains('remaining_time')) &&
                     !lower.contains('ams') && !lower.contains('asciugatura') && !lower.contains('dry') && !lower.contains('filamento') &&
                     !lower.contains('stage') && !lower.contains('fase')) {
            remainingTimeEntity = raw;
          } else if (lower.contains('nome_attivita') || lower.contains('nome_dell_attivita') || lower.endsWith('_subtask_name') || lower.contains('subtask') || lower.contains('print_file') || lower.contains('filename') || lower.contains('nome_file') || lower.contains('gcode_file') || lower.contains('file_gcode') || lower.contains('file_in_stampa')) {
            subtaskEntity = raw;
          }
        } else if (domain == 'image') {
          if (lower.contains('cover') || lower.contains('plate') || lower.contains('thumbnail') || lower.contains('modello') || lower.contains('anteprima') || lower.contains('copertina') || lower.contains('image') || coverImageEntity == null) {
            coverImageEntity = raw;
          }
        } else if (domain == 'camera') {
          if (coverImageEntity == null && (lower.contains('cover') || lower.contains('camera') || lower.contains('live'))) {
            final camState = (raw['state'] as String? ?? '').toLowerCase();
            if (camState != 'inattivo' && camState != 'idle' && camState != 'off' && camState != 'unavailable') {
              coverImageEntity = raw;
            }
          }
        } else if (domain == 'button' || domain == 'input_button') {
          if (lower.contains('pause') || lower.contains('pausa') || lower.contains('sospendi')) pauseEntityId = eId;
          if (lower.contains('resume') || lower.contains('start') || lower.contains('riprendi') || lower.contains('avvia')) resumeEntityId = eId;
          if (lower.contains('stop') || lower.contains('cancel') || lower.contains('arresta') || lower.contains('annulla') || lower.contains('ferma') || lower.contains('interrompi')) stopEntityId = eId;
        }
      }

      // Fallback globale per coverImageEntity se non trovata con il prefisso stretto
      if (coverImageEntity == null) {
        for (final entry in entityMap.entries) {
          final eId = entry.key;
          final domain = eId.split('.').first;
          final lower = eId.toLowerCase();
          if (domain == 'image' && (lower.contains('cover') || lower.contains('thumbnail') || lower.contains('plate') || lower.contains('modello') || lower.contains('print'))) {
            coverImageEntity = entry.value;
            break;
          }
        }
      }

      // Fallback per comandi selettori pulsanti
      if (pauseEntityId == null || stopEntityId == null) {
        for (final entry in entityMap.entries) {
          final eId = entry.key;
          final domain = eId.split('.').first;
          final lower = eId.toLowerCase();
          if (domain == 'button' || domain == 'input_button') {
            if (pauseEntityId == null && (lower.contains('pause') || lower.contains('pausa') || lower.contains('sospendi'))) {
              if (lower.contains('print') || lower.contains('stampa') || lower.contains(modelPrefix.toLowerCase())) {
                pauseEntityId = eId;
              }
            }
            if (resumeEntityId == null && (lower.contains('resume') || lower.contains('riprendi'))) {
              if (lower.contains('print') || lower.contains('stampa') || lower.contains(modelPrefix.toLowerCase())) {
                resumeEntityId = eId;
              }
            }
            if (stopEntityId == null && (lower.contains('stop') || lower.contains('arresta') || lower.contains('cancel') || lower.contains('ferma') || lower.contains('interrompi'))) {
              if (lower.contains('print') || lower.contains('stampa') || lower.contains(modelPrefix.toLowerCase())) {
                stopEntityId = eId;
              }
            }
          }
        }
      }

      // Se non abbiamo trovato alcuna entità di stato, temperatura o progresso, scarta questo candidato
      if (statusEntity == null && nozzleTempEntity == null && bedTempEntity == null && progressEntity == null) {
        continue;
      }

      // Estrazione attributi integrati (Bambu Lab aggregato)
      final statusAttrs = statusEntity?['attributes'] as Map<String, dynamic>? ?? {};

      // 1. Estrazione Stato
      String rawState = statusAttrs['gcode_state'] as String? ??
          (statusEntity != null ? (statusEntity['state'] as String? ?? 'idle') : 'idle');
      if (rawState.isEmpty || rawState == 'unavailable' || rawState == 'unknown') {
        if (onlineEntity != null && onlineEntity['state'] == 'on') {
          rawState = 'idle'; // Online e pronta!
        } else {
          rawState = 'idle';
        }
      }

      // 2. Estrazione Progresso %
      int progress = 0;
      if (statusAttrs.containsKey('print_percentage')) {
        progress = (double.tryParse(statusAttrs['print_percentage']?.toString() ?? '0') ?? 0.0).round();
      } else if (progressEntity != null) {
        final pVal = double.tryParse(progressEntity['state']?.toString() ?? '0') ?? 0.0;
        if (pVal <= 1.0 && pVal > 0.0) {
          progress = (pVal * 100).round();
        } else {
          progress = pVal.clamp(0.0, 100.0).round();
        }
      }

      // 3. Estrazione Temperature
      double nozzleTemp = 0.0;
      if (statusAttrs.containsKey('nozzle_temperatures')) {
        nozzleTemp = double.tryParse(statusAttrs['nozzle_temperatures']?.toString() ?? '0') ?? 0.0;
      } else if (nozzleTempEntity != null) {
        nozzleTemp = double.tryParse(nozzleTempEntity['state']?.toString() ?? '0') ?? 0.0;
      }

      double bedTemp = 0.0;
      if (statusAttrs.containsKey('bed_temperatures')) {
        bedTemp = double.tryParse(statusAttrs['bed_temperatures']?.toString() ?? '0') ?? 0.0;
      } else if (bedTempEntity != null) {
        bedTemp = double.tryParse(bedTempEntity['state']?.toString() ?? '0') ?? 0.0;
      }

      // FASE 32.2: Estrazione Temperatura Camera, AMS Temp & AMS Umidità
      double chamberTemp = 0.0;
      if (statusAttrs.containsKey('chamber_temperatures')) {
        chamberTemp = double.tryParse(statusAttrs['chamber_temperatures']?.toString() ?? '0') ?? 0.0;
      } else if (statusAttrs.containsKey('chamber_temperature')) {
        chamberTemp = double.tryParse(statusAttrs['chamber_temperature']?.toString() ?? '0') ?? 0.0;
      } else if (statusAttrs.containsKey('temperatura_camera')) {
        chamberTemp = double.tryParse(statusAttrs['temperatura_camera']?.toString() ?? '0') ?? 0.0;
      } else if (chamberTempEntity != null) {
        chamberTemp = double.tryParse(chamberTempEntity['state']?.toString() ?? '0') ?? 0.0;
      }

      double amsTemp = 0.0;
      if (statusAttrs.containsKey('ams_temperatures')) {
        amsTemp = double.tryParse(statusAttrs['ams_temperatures']?.toString() ?? '0') ?? 0.0;
      } else if (statusAttrs.containsKey('ams_1_temperature')) {
        amsTemp = double.tryParse(statusAttrs['ams_1_temperature']?.toString() ?? '0') ?? 0.0;
      } else if (statusAttrs.containsKey('temperatura_ams')) {
        amsTemp = double.tryParse(statusAttrs['temperatura_ams']?.toString() ?? '0') ?? 0.0;
      } else if (amsTempEntity != null) {
        amsTemp = double.tryParse(amsTempEntity['state']?.toString() ?? '0') ?? 0.0;
      }

      double amsHumidity = 0.0;
      if (statusAttrs.containsKey('ams_humidity')) {
        amsHumidity = double.tryParse(statusAttrs['ams_humidity']?.toString() ?? '0') ?? 0.0;
      } else if (statusAttrs.containsKey('ams_1_humidity')) {
        amsHumidity = double.tryParse(statusAttrs['ams_1_humidity']?.toString() ?? '0') ?? 0.0;
      } else if (statusAttrs.containsKey('umidita_ams')) {
        amsHumidity = double.tryParse(statusAttrs['umidita_ams']?.toString() ?? '0') ?? 0.0;
      } else if (amsHumidityEntity != null) {
        amsHumidity = double.tryParse(amsHumidityEntity['state']?.toString() ?? '0') ?? 0.0;
      }

      // 4. Estrazione Layer
      int currentLayer = 0;
      if (statusAttrs.containsKey('current_layer')) {
        currentLayer = int.tryParse(statusAttrs['current_layer']?.toString() ?? '0') ?? 0;
      } else if (currentLayerEntity != null) {
        currentLayer = int.tryParse(currentLayerEntity['state']?.toString() ?? '0') ?? 0;
      }

      int totalLayers = 0;
      if (statusAttrs.containsKey('total_layer_count')) {
        totalLayers = int.tryParse(statusAttrs['total_layer_count']?.toString() ?? '0') ?? 0;
      } else if (totalLayerEntity != null) {
        totalLayers = int.tryParse(totalLayerEntity['state']?.toString() ?? '0') ?? 0;
      }

      // 5. Estrazione Tempo Rimanente (minuti)
      int remainingMin = 0;
      if (statusAttrs.containsKey('remaining_time')) {
        final tVal = double.tryParse(statusAttrs['remaining_time']?.toString() ?? '0') ?? 0.0;
        remainingMin = (tVal > 500) ? (tVal / 60).round() : tVal.round();
      } else if (remainingTimeEntity != null) {
        final stStr = remainingTimeEntity['state']?.toString() ?? '0';
        final uom = (remainingTimeEntity['attributes']?['unit_of_measurement'] as String?)?.toLowerCase();

        // Se è un timestamp ISO (es. 2026-10-27T19:35:00)
        final dt = DateTime.tryParse(stStr);
        if (dt != null && stStr.contains('T') && stStr.contains(':')) {
          final diff = dt.difference(DateTime.now()).inMinutes;
          remainingMin = diff > 0 ? diff : 0;
        } else {
          final tVal = double.tryParse(stStr) ?? 0.0;
          if (uom == 'h' || uom == 'hours' || uom == 'ore') {
            remainingMin = (tVal * 60).round();
          } else if (uom == 's' || uom == 'seconds' || uom == 'sec') {
            remainingMin = (tVal / 60).round();
          } else {
            remainingMin = (tVal > 500) ? (tVal / 60).round() : tVal.round();
          }
        }
      }

      // 6. Nome del file in stampa (subtask_name)
      String subtaskName = statusAttrs['subtask_name'] as String? ?? '';
      if (subtaskName.isEmpty && statusAttrs['nome_attivita'] != null) {
        subtaskName = statusAttrs['nome_attivita'].toString();
      }
      if (subtaskName.isEmpty && statusAttrs['nome_dell_attivita'] != null) {
        subtaskName = statusAttrs['nome_dell_attivita'].toString();
      }
      if (subtaskName.isEmpty && statusAttrs['gcode_file'] != null) {
        subtaskName = statusAttrs['gcode_file'].toString();
      }
      if (subtaskName.isEmpty && statusAttrs['file_name'] != null) {
        subtaskName = statusAttrs['file_name'].toString();
      }
      if (subtaskName.isEmpty && statusAttrs['filename'] != null) {
        subtaskName = statusAttrs['filename'].toString();
      }
      if (subtaskName.isEmpty && statusAttrs['print_file'] != null) {
        subtaskName = statusAttrs['print_file'].toString();
      }
      if (subtaskName.isEmpty && subtaskEntity != null) {
        subtaskName = subtaskEntity['state']?.toString() ?? '';
      }
      if (subtaskName == 'unavailable' || subtaskName == 'unknown') subtaskName = '';

      // Pulizia percorso file (es. /data/Metadata/plate_1.gcode -> plate_1)
      if (subtaskName.contains('/')) {
        subtaskName = subtaskName.substring(subtaskName.lastIndexOf('/') + 1);
      }
      if (subtaskName.contains(r'\')) {
        subtaskName = subtaskName.substring(subtaskName.lastIndexOf(r'\') + 1);
      }
      if (subtaskName.toLowerCase().endsWith('.gcode')) {
        subtaskName = subtaskName.substring(0, subtaskName.length - 6);
      }
      if (subtaskName.toLowerCase().endsWith('.3mf')) {
        subtaskName = subtaskName.substring(0, subtaskName.length - 4);
      }

      // Brand & Nome leggibile
      String brand = 'Stampante 3D';
      final pLower = prefix.toLowerCase();
      String friendlyName = '';

      if (pLower.startsWith('p2s_')) {
        brand = 'Bambu Lab';
        final serial = prefix.substring(4).toUpperCase();
        friendlyName = 'Bambu Lab P2S ($serial)';
      } else if (pLower.startsWith('p1s_')) {
        brand = 'Bambu Lab';
        final serial = prefix.substring(4).toUpperCase();
        friendlyName = 'Bambu Lab P1S ($serial)';
      } else if (pLower.startsWith('p1p_')) {
        brand = 'Bambu Lab';
        final serial = prefix.substring(4).toUpperCase();
        friendlyName = 'Bambu Lab P1P ($serial)';
      } else if (pLower.startsWith('x1c_') || pLower.startsWith('x1_')) {
        brand = 'Bambu Lab';
        final serial = prefix.substring(prefix.indexOf('_') + 1).toUpperCase();
        friendlyName = 'Bambu Lab X1-Carbon ($serial)';
      } else if (pLower.startsWith('a1_') || pLower.startsWith('a1m_')) {
        brand = 'Bambu Lab';
        final serial = prefix.substring(prefix.indexOf('_') + 1).toUpperCase();
        friendlyName = 'Bambu Lab A1 ($serial)';
      } else if (pLower.contains('bambu')) {
        brand = 'Bambu Lab';
      } else if (pLower.contains('elegoo')) {
        brand = 'Elegoo';
      } else if (pLower.contains('moonraker') || pLower.contains('klipper')) {
        brand = 'Moonraker / Klipper';
      } else if (pLower.contains('octoprint')) {
        brand = 'OctoPrint';
      } else if (pLower.contains('prusa')) {
        brand = 'PrusaLink';
      }

      if (friendlyName.isEmpty && statusEntity != null && statusEntity['attributes'] != null) {
        final fn = statusEntity['attributes']['friendly_name'] as String?;
        if (fn != null && fn.isNotEmpty) {
          friendlyName = fn
              .replaceAll('Gcode State', '')
              .replaceAll('gcode state', '')
              .replaceAll('Print Status', '')
              .replaceAll('Print State', '')
              .replaceAll('Current Stage', '')
              .replaceAll('Status', '')
              .trim();
        }
      }
      if (friendlyName.isEmpty) friendlyName = '$brand ($prefix)';

      // Cover image URL proxy
      String? coverUrl;
      if (coverImageEntity != null) {
        final ep = coverImageEntity['attributes']?['entity_picture'] as String?;
        if (ep != null && ep.isNotEmpty) {
          coverUrl = ep;
        } else if (coverImageEntity['entity_id'] != null) {
          final domain = (coverImageEntity['entity_id'] as String).split('.').first;
          coverUrl = '/api/${domain}_proxy/${coverImageEntity['entity_id']}';
        }
      }

      printers.add(HaPrinter(
        id: prefix,
        name: friendlyName,
        brand: brand,
        state: rawState,
        progress: progress,
        currentLayer: currentLayer,
        totalLayers: totalLayers,
        nozzleTemp: nozzleTemp,
        bedTemp: bedTemp,
        chamberTemp: chamberTemp,
        amsTemp: amsTemp,
        amsHumidity: amsHumidity,
        remainingMinutes: remainingMin,
        coverImageUrl: coverUrl,
        pauseEntityId: pauseEntityId,
        resumeEntityId: resumeEntityId,
        stopEntityId: stopEntityId,
        subtaskName: subtaskName,
      ));
    }

    return printers;
  }
}

/// FASE 19.3, 20.1 & 32.1: Identificativi widget speciali a tutto schermo
const int W_3D_PRINTER_CLOUD = 15; // Monitor 3D Fullscreen Cloud (FASE 32.1)
const int W_3D_PRINTER_FULL = 16;  // Monitor 3D Fullscreen LAN (FASE 20 & 32.1)

/// Identificativo widget orologio analogico 1x2 (FASE 21 & 25)
const int W_ANALOG_2X2 = 17;
const int W_ANALOG_1X2 = 17;

/// Identificativo widget meteo compatto 1x2 (FASE 22.2)
const int W_WEATHER_1X2 = 18;

/// Identificativo widget orologio digitale panoramico 3x2 (FASE 22.3)
const int W_DIGITAL_3X2 = 19;

/// FASE 26.6 & 32: Identificativi widget modulari singoli per Stampante 3D nella griglia 3x3
const int W_3D_MODEL_3X1 = 70;    // Modello in stampa + progresso (3x1)
const int W_3D_ETA_2X1 = 71;      // Tempo rimanente ETA + stato (2x1)
const int W_3D_TEMPS_1X1 = 72;    // Temperature ugello e piatto (1x1)
const int W_3D_LAYER_1X1 = 73;    // Layer corrente e totale (1x1)
const int W_3D_AMS_TEMP = 74;     // Temperatura interna AMS (1x1) (FASE 32.2)
const int W_3D_AMS_HUMIDITY = 75; // Umidità interna AMS % RH (1x1) (FASE 32.2)
const int W_3D_ALL_TEMPS_V = 76;  // Multi-Temp Verticale 1x3 (FASE 32.3)
const int W_3D_STATUS_2X1 = 77;   // Modello e Stato Compatto 2x1 (FASE 33.3)

/// Rappresenta una stampante 3D integrata tramite Home Assistant
class HaPrinter {
  final String id;
  final String name;
  final String brand; // "Bambu Lab", "Elegoo", "Moonraker / Klipper", "OctoPrint", "PrusaLink"
  final String state; // "printing", "paused", "idle", "error", "finish"
  final int progress; // 0..100
  final int currentLayer;
  final int totalLayers;
  final double nozzleTemp;
  final double nozzleTarget;
  final double bedTemp;
  final double bedTarget;
  final double chamberTemp; // FASE 32.2: Temperatura camera di stampa
  final double amsTemp;     // FASE 32.2: Temperatura interna AMS
  final double amsHumidity; // FASE 32.2: Umidità interna AMS % RH
  final int remainingMinutes;
  final String? coverImageUrl;
  final String? pauseEntityId;
  final String? resumeEntityId;
  final String? stopEntityId;
  final String subtaskName; // FASE 26.6: Nome del file/modello in stampa

  const HaPrinter({
    required this.id,
    required this.name,
    required this.brand,
    required this.state,
    required this.progress,
    this.currentLayer = 0,
    this.totalLayers = 0,
    this.nozzleTemp = 0.0,
    this.nozzleTarget = 0.0,
    this.bedTemp = 0.0,
    this.bedTarget = 0.0,
    this.chamberTemp = 0.0,
    this.amsTemp = 0.0,
    this.amsHumidity = 0.0,
    this.remainingMinutes = 0,
    this.coverImageUrl,
    this.pauseEntityId,
    this.resumeEntityId,
    this.stopEntityId,
    this.subtaskName = '',
  });

  /// Codice numerico dello stato macchina per il pacchetto compatto verso lo smartwatch:
  /// 0 = Idle / Standby
  /// 1 = In Stampa (Printing / Busy)
  /// 2 = In Pausa (Paused)
  /// 3 = Completata (Finish / Complete)
  /// 4 = Errore / Fermata (Error / Cancelled / Offline)
  int get statusCode {
    final s = state.toLowerCase();
    if (s.contains('print') || s.contains('busy') || s.contains('running') || s.contains('stampa') || s.contains('in_esecuzione')) return 1;
    if (s.contains('pause') || s.contains('pausa')) return 2;
    if (s.contains('finish') || s.contains('complete') || s.contains('done') || s.contains('complet') || s.contains('finit')) return 3;
    if (s.contains('err') || s.contains('offline') || s.contains('cancel') || s.contains('abort') || s.contains('fallit') || s.contains('failed')) return 4;
    return 0; // idle / standby / attesa
  }

  bool get isPrinting => statusCode == 1;
  bool get isPaused => statusCode == 2;
  bool get isActive => statusCode == 1 || statusCode == 2;

  /// Stringa di telemetria compatta a basso consumo BLE (FASE 20, 26 & 32):
  /// `PRINT_DATA:<progress>:<rem_minutes>:<status_code>:<nozzle>:<bed>:<layer_cur>:<layer_tot>:<chamber>:<ams_temp>:<ams_hum>[:<subtask_name>[:<printer_name>]]`
  String toTelemetryString() {
    final cleanName = subtaskName.replaceAll(':', ' ').trim();
    final safeName = cleanName.length > 20 ? cleanName.substring(0, 20) : cleanName;
    final cleanPrnName = name.replaceAll(':', ' ').trim();
    final safePrnName = cleanPrnName.length > 20 ? cleanPrnName.substring(0, 20) : cleanPrnName;
    return "PRINT_DATA:$progress:$remainingMinutes:$statusCode:${nozzleTemp.round()}:${bedTemp.round()}:$currentLayer:$totalLayers:${chamberTemp.round()}:${amsTemp.round()}:${amsHumidity.round()}:$safeName:$safePrnName";
  }
}

