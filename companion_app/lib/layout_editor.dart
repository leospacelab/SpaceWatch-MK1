import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'ble_manager.dart';
import 'settings_manager.dart';
import 'ha_models.dart';
import 'scrolling_text.dart';

class LayoutEditor extends StatefulWidget {
  const LayoutEditor({super.key});

  @override
  State<LayoutEditor> createState() => _LayoutEditorState();
}

class _LayoutEditorState extends State<LayoutEditor> {
  static const int wHaBase = 20; // Base index per gli slot domotica (20..35)

  bool _layoutLoaded = false;
  bool _isDeleteMode = false;
  int? _placingWidgetType;
  int? _selectedSlotIndex; // FASE 25.2: Slot selezionato per posizionamento / spostamento frecce direzionali
  List<List<int>> _localLayout = [];
  int _currentPageIndex = 0;
  int _homePageIndex = 0;

  /// FASE 25.2, 26, 28 & 32: Restituisce l'ingombro (spanCols, spanRows) per un dato tipo/packed di widget
  (int, int) _getWidgetSpan(int packed, [SettingsManager? settings]) {
    final int type = packed & 0xFF;
    if (type == 17) {
      final int c = (packed >> 16) & 0x0F;
      final int r = (packed >> 20) & 0x0F;
      if (c >= 1 && c <= 3 && r >= 1 && r <= 3) {
        return (c, r);
      }
      return (1, 2); // Default fallback rettangolare 1x2
    }
    if (type == 19) return (3, 2); // Orologio Gigante 3x2
    if (type == 18) return (1, 2); // Meteo 1x2
    if (type == 9 || type == 11 || type == 71 || type == 77) return (2, 1); // 2x1 Orizzontale (inclusi 71 Tempo e 77 Modello&Stato)
    if (type == 70) return (3, 1); // 3x1 Orizzontale (Modello 3D 70 intera riga)
    if (type == 76) return (1, 3); // 1x3 Verticale (Tutte le Temperature 3D 76)
    if (type == 16 || type == 15) return (3, 3); // 3x3 Fullscreen (LAN 16 o Cloud 15)
    if (type >= wHaBase && type < wHaBase + SettingsManager.maxHaSlots && settings != null) {
      final haWidget = settings.getHaWidgetBySlot(type - wHaBase);
      if (haWidget != null) {
        return (haWidget.spanCols, haWidget.spanRows);
      }
    }
    return (1, 1); // Standard 1x1 (inclusi 72 Temp, 73 Layer, 74 AMS Temp, 75 AMS Hum)
  }

  /// FASE 25.2 & 26: Spostamento tramite D-Pad frecce direzionali
  void _moveSelected(int dCol, int dRow, [SettingsManager? settings]) {
    int activePacked = _placingWidgetType ?? (_selectedSlotIndex != null ? _localLayout[_currentPageIndex][_selectedSlotIndex!] : 0);
    int activeType = activePacked & 0xFF;
    if (activeType == 0 || activeType == 10) return;
    final (spanCols, spanRows) = _getWidgetSpan(activePacked, settings);

    int curIdx = _selectedSlotIndex ?? 0;
    int curRow = curIdx ~/ 3;
    int curCol = curIdx % 3;

    int newRow = (curRow + dRow).clamp(0, 3 - spanRows);
    int newCol = (curCol + dCol).clamp(0, 3 - spanCols);
    if (spanCols == 3) newCol = 0; // Vincolo larghezza intera

    setState(() {
      _selectedSlotIndex = newRow * 3 + newCol;
    });
  }

  static const Map<int, String> widgetNames = {
    0: 'Vuoto',
    1: 'Orologio',
    2: 'Batteria',
    3: 'Data',
    4: 'Impost. (App)',
    5: 'Griglia (App)',
    7: 'Stat. (App)',
    8: 'Calcolatrice',
    9: 'Orologio Lungo',
    10: 'Nascosto',
    11: 'Giorno (Lungo)',
    12: 'Anno',
    13: 'Timer (App)',
    14: 'Crono (App)',
    15: 'Stampante 3D (Cloud 3x3)',
    16: 'Stampante 3D (LAN 3x3)',
    17: 'Orologio Analogico (1x2)',
    18: 'Meteo (1x2)',
    19: 'Orologio Gigante (3x2)',
    70: 'Modello 3D (3x1)',
    71: 'Tempo 3D (2x1)',
    72: 'Temp. 3D (1x1)',
    73: 'Layer 3D (1x1)',
    74: 'Temp. AMS (1x1)',
    75: 'Umidità AMS (1x1)',
    76: 'Tutte Temp. (1x3)',
    77: 'Modello & Stato 3D (2x1)',
    78: 'Batteria Solo Barra (1x1)',
    79: 'Batteria Solo % (1x1)',
  };

  static const Map<int, IconData> widgetIcons = {
    0: Icons.crop_free,
    1: Icons.access_time,
    2: Icons.battery_full,
    3: Icons.calendar_today,
    4: Icons.settings,
    5: Icons.apps,
    7: Icons.bar_chart,
    8: Icons.calculate,
    9: Icons.schedule,
    10: Icons.visibility_off,
    11: Icons.calendar_view_week,
    12: Icons.event,
    13: Icons.timer,
    14: Icons.timer_outlined,
    15: Icons.cloud_outlined,
    16: Icons.view_in_ar,
    17: Icons.watch_later_outlined,
    18: Icons.wb_sunny_outlined,
    19: Icons.access_alarm,
    70: Icons.precision_manufacturing,
    71: Icons.hourglass_bottom,
    72: Icons.device_thermostat,
    73: Icons.layers,
    74: Icons.thermostat_outlined,
    75: Icons.water_drop_outlined,
    76: Icons.view_headline,
    77: Icons.print,
    78: Icons.linear_scale,
    79: Icons.battery_charging_full,
  };

  static const Map<int, Map<String, dynamic>> widgetCatalogInfo = {
    1: {'name': 'Orologio Digitale', 'desc': 'Orario HH:MM standard su blocco singolo', 'badge': '1x1', 'color': Color(0xFF00E5FF)},
    2: {'name': 'Livello Batteria', 'desc': 'Percentuale e icona carica con gauge dinamico', 'badge': '1x1', 'color': Color(0xFF00E676)},
    3: {'name': 'Data del Giorno', 'desc': 'Giorno del mese e mese corrente', 'badge': '1x1', 'color': Color(0xFFFF9100)},
    4: {'name': 'Impostazioni', 'desc': 'Scorciatoia rapida menu impostazioni', 'badge': '1x1', 'color': Color(0xFFB0BEC5)},
    5: {'name': 'Statistiche Sistema', 'desc': 'RAM libera, uptime e stato connessione BLE', 'badge': '1x1', 'color': Color(0xFF7C4DFF)},
    7: {'name': 'Contapassi', 'desc': 'Passi giornalieri con barra di avanzamento', 'badge': '1x1', 'color': Color(0xFFFF4081)},
    8: {'name': 'Calcolatrice', 'desc': 'Scorciatoia applicazione calcolatrice', 'badge': '1x1', 'color': Color(0xFFFFD700)},
    9: {'name': 'Orologio Lungo', 'desc': 'Ora e minuti estesi orizzontali su 2 celle', 'badge': '2x1', 'color': Color(0xFF00E5FF)},
    11: {'name': 'Giorno Esteso', 'desc': 'Nome del giorno e data completi su 2 celle', 'badge': '2x1', 'color': Color(0xFFFFAB40)},
    12: {'name': 'Anno Corrente', 'desc': 'Visualizzazione anno a 4 cifre', 'badge': '1x1', 'color': Color(0xFF90A4AE)},
    13: {'name': 'Timer (App)', 'desc': 'Scorciatoia app timer e conto alla rovescia', 'badge': '1x1', 'color': Color(0xFFFF5252)},
    14: {'name': 'Cronometro (App)', 'desc': 'Scorciatoia app cronometro sportivo', 'badge': '1x1', 'color': Color(0xFF40C4FF)},
    17: {'name': 'Orologio Analogico (1x2)', 'desc': 'Quadrante verticale rettangolare con indici perimetrali', 'badge': '1x2', 'color': Color(0xFF00FFD0)},
    18: {'name': 'Meteo Verticale (1x2)', 'desc': 'Icona meteo, temperatura, min/max e condizioni', 'badge': '1x2', 'color': Color(0xFFFFB300)},
    19: {'name': 'Orologio Gigante (3x2)', 'desc': 'Ora gigante, secondi live, data e giorno allineati', 'badge': '3x2', 'color': Color(0xFF00E5FF)},
    16: {'name': 'Stampante 3D (LAN Mode)', 'desc': 'Dashboard completa con anteprima, telemetria e comandi Pausa/Stop', 'badge': '3x3', 'color': Color(0xFF00E5FF)},
    15: {'name': 'Stampante 3D (Monitor Cloud)', 'desc': 'Dashboard estesa 320x170 a pieno schermo senza comandi remoti', 'badge': '3x3', 'color': Color(0xFF00FFD0)},
    70: {'name': 'Modello 3D Panoramico', 'desc': 'Nome del file in stampa e barra di progresso (3x1)', 'badge': '3x1', 'color': Color(0xFF00E5FF)},
    71: {'name': 'Tempo Stampa Rimanente', 'desc': 'Conto alla rovescia ETA e stato stampante (2x1)', 'badge': '2x1', 'color': Color(0xFFFF9100)},
    72: {'name': 'Temperature Ugello/Piatto', 'desc': 'Temperature live ugello e piatto riscaldato (1x1)', 'badge': '1x1', 'color': Color(0xFFFF5252)},
    73: {'name': 'Livello Layer Stampa', 'desc': 'Altezza layer corrente su layer totale (1x1)', 'badge': '1x1', 'color': Color(0xFF00E676)},
    74: {'name': 'Temp. Interna AMS', 'desc': 'Temperatura interna box essiccatore AMS (1x1)', 'badge': '1x1', 'color': Color(0xFFFFB300)},
    75: {'name': 'Umidità Relativa AMS', 'desc': 'Umidità % RH con indicatore goccia/spunta (1x1)', 'badge': '1x1', 'color': Color(0xFF00E5FF)},
    76: {'name': 'Multi-Temp Verticale', 'desc': 'Nozzle, Bed, Camera, AMS Temp e Umidità in colonna (1x3)', 'badge': '1x3', 'color': Color(0xFFFF5252)},
    77: {'name': 'Modello & Stato 3D', 'desc': 'Nome file, avanzamento orizzontale e stato operativo (2x1)', 'badge': '2x1', 'color': Color(0xFF00FFD0)},
    78: {'name': 'Batteria Solo Barra', 'desc': 'Slot grafico batteria colorato più grande centrato senza testo (1x1)', 'badge': '1x1', 'color': Color(0xFF00E676)},
    79: {'name': 'Batteria Solo %', 'desc': 'Percentuale batteria grande centrata con fulmine in ricarica (1x1)', 'badge': '1x1', 'color': Color(0xFF00E676)},
  };

  StreamSubscription<void>? _layoutSub;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ble = Provider.of<BleManager>(context, listen: false);
      _layoutSub = ble.onLayoutReceived.listen((_) {
        if (mounted) {
          setState(() {
            _syncFromBle(ble, force: true);
          });
        }
      });
      if (ble.connectionState == BleConnectionState.connected) {
        if (ble.layoutPages.isNotEmpty) {
          _syncFromBle(ble, force: true);
        } else {
          ble.requestLayout();
        }
      }
    });
  }

  @override
  void dispose() {
    _layoutSub?.cancel();
    super.dispose();
  }

  /// FASE 21: Algoritmo di auto-riparazione e sanificazione della matrice 2D.
  /// Elimina i ghost orfani (10), garantisce la coerenza master-slave dei widget 2x1 (9, 11),
  /// 2x2 (17) e 3x3 (16). Eseguito automaticamente su sincronizzazione, salvataggio e tap.
  void _sanitizeAndRepairLayout() {
    for (int p = 0; p < _localLayout.length; p++) {
      final page = _localLayout[p];
      if (page.length != 9) continue;

      // 1. Stampa 3D a pieno schermo (3x3 - LAN 16 o Cloud 15)
      if (page[0] == 16 || page[0] == 15) {
        for (int i = 1; i < 9; i++) {
          page[i] = 10;
        }
        continue;
      }
      // Se 16 o 15 è presente altrove non in cella 0, sanifica
      for (int i = 1; i < 9; i++) {
        if ((page[i] & 0xFF) == 16 || (page[i] & 0xFF) == 15) {
          page[i] = 0;
        }
      }

      // 2. Traccia gli slave legittimi (10)
      final Set<int> legitimateSlaves = {};

      for (int i = 0; i < 9; i++) {
        int packed = page[i];
        int wType = packed & 0xFF;
        if (wType == 0 || wType == 10 || wType == 16 || wType == 15) continue;

        int row = i ~/ 3;
        int col = i % 3;
        final (spanCols, spanRows) = _getWidgetSpan(packed, Provider.of<SettingsManager>(context, listen: false));

        if (spanCols > 1 || spanRows > 1) {
          if (row + spanRows > 3 || col + spanCols > 3) {
            page[i] = 0; // Fuori dai limiti della griglia: elimina
          } else {
            for (int r = 0; r < spanRows; r++) {
              for (int c = 0; c < spanCols; c++) {
                if (r == 0 && c == 0) continue;
                int slaveIdx = (row + r) * 3 + (col + c);
                legitimateSlaves.add(slaveIdx);
                page[slaveIdx] = 10;
              }
            }
          }
        }
      }

      // 3. Purga di ogni ghost "10" orfano (Fix Bug "Blocchi Persi")
      for (int i = 0; i < 9; i++) {
        if ((page[i] & 0xFF) == 10 && !legitimateSlaves.contains(i)) {
          page[i] = 0; // Ripristina a cella vuota cliccabile
        }
      }
    }
  }

  /// FASE 21, 22, 26 & 28: Cancellazione atomica di un widget e di tutti i suoi blocchi slave o collegati.
  void _atomicClearWidgetAt(int blockIndex) {
    if (_localLayout.isEmpty || _currentPageIndex >= _localLayout.length) return;
    final page = _localLayout[_currentPageIndex];
    if (blockIndex < 0 || blockIndex >= page.length) return;

    int packed = page[blockIndex];
    int type = packed & 0xFF;

    // Se la pagina intera è monitor 3D (LAN 16 o Cloud 15)
    if (page[0] == 16 || page[0] == 15) {
      _localLayout[_currentPageIndex] = List.filled(9, 0);
      return;
    }

    final settings = Provider.of<SettingsManager>(context, listen: false);

    // Se è uno slave (10): trova il master che copre questa cella
    if (type == 10) {
      for (int i = 0; i < 9; i++) {
        int mPacked = page[i];
        int mType = mPacked & 0xFF;
        if (mType == 0 || mType == 10 || mType == 16 || mType == 15) continue;
        int mRow = i ~/ 3;
        int mCol = i % 3;
        final (spanCols, spanRows) = _getWidgetSpan(mPacked, settings);
        int targetRow = blockIndex ~/ 3;
        int targetCol = blockIndex % 3;
        if (targetRow >= mRow && targetRow < mRow + spanRows &&
            targetCol >= mCol && targetCol < mCol + spanCols) {
          _atomicClearWidgetAt(i);
          return;
        }
      }
      page[blockIndex] = 0;
      _sanitizeAndRepairLayout();
      return;
    }

    // Se è un master multi-blocco
    final (spanCols, spanRows) = _getWidgetSpan(packed, settings);
    if (spanCols > 1 || spanRows > 1) {
      int mRow = blockIndex ~/ 3;
      int mCol = blockIndex % 3;
      for (int r = 0; r < spanRows; r++) {
        for (int c = 0; c < spanCols; c++) {
          int idx = (mRow + r) * 3 + (mCol + c);
          if (idx < page.length) {
            page[idx] = 0;
          }
        }
      }
      _sanitizeAndRepairLayout();
      return;
    }

    // Qualsiasi widget 1x1 ordinario
    page[blockIndex] = 0;
    _sanitizeAndRepairLayout();
  }

  void _syncFromBle(BleManager ble, {bool force = false}) {
    if (ble.layoutPages.isNotEmpty && (!_layoutLoaded || force)) {
      _localLayout = List.from(ble.layoutPages.map((e) => List<int>.from(e)));
      _homePageIndex = ble.homeGridPage;
      _layoutLoaded = true;
      if (_currentPageIndex >= _localLayout.length) {
        _currentPageIndex = 0;
      }
      _sanitizeAndRepairLayout();
    }
  }

  Future<void> _saveLayout() async {
    _sanitizeAndRepairLayout();
    final ble = Provider.of<BleManager>(context, listen: false);
    final settings = Provider.of<SettingsManager>(context, listen: false);

    // 1. Invia la configurazione grafica (Sliders: rad, gap, alpha) - FASE 35.1
    await settings.sendBlockSettingsToWatch();
    await Future.delayed(const Duration(milliseconds: 30));

    // 2. Salva la struttura della griglia (SAVE_LAYOUT con attesa ACK) - FASE 35.3
    await ble.saveLayout(_localLayout, _homePageIndex);
    await Future.delayed(const Duration(milliseconds: 50));

    // 3. Rileva tutti gli slot domotica effettivamente usati nelle pagine
    final Set<int> usedSlotIds = {};
    for (var page in _localLayout) {
      for (var packed in page) {
        int wType = packed & 0xFF;
        if (wType >= wHaBase && wType < wHaBase + SettingsManager.maxHaSlots) {
          usedSlotIds.add(wType - wHaBase);
        }
      }
    }

    // 4. Invia i pacchetti HA_CFG:<slot_id>:<label>:<icon_id> per ciascuno slot usato con pacing controllato
    for (var slotId in usedSlotIds) {
      final haWidget = settings.getHaWidgetBySlot(slotId);
      if (haWidget != null) {
        await ble.sendHaSlotConfig(
          slotId: slotId,
          label: haWidget.label,
          iconId: haWidget.iconId,
          spanCols: haWidget.spanCols,
          spanRows: haWidget.spanRows,
          alignH: haWidget.alignH,
          alignV: haWidget.alignV,
        );
      }
    }

    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          usedSlotIds.isNotEmpty
              ? 'Layout salvato e ${usedSlotIds.length} slot domotica sincronizzati!'
              : 'Layout salvato sullo smartwatch con successo!',
        ),
        backgroundColor: const Color(0xFF008060),
      ),
    );
  }

  /// Converte l'iconId del firmware in IconData Flutter
  static IconData getHaIconData(int iconId) {
    switch (iconId) {
      case HaIcons.light: return Icons.lightbulb_outline;
      case HaIcons.switchPlug: return Icons.power_outlined;
      case HaIcons.coverUp: return Icons.arrow_upward;
      case HaIcons.coverDown: return Icons.arrow_downward;
      case HaIcons.coverStop: return Icons.stop;
      case HaIcons.climate: return Icons.thermostat_outlined;
      case HaIcons.scene: return Icons.star_border;
      case HaIcons.lock: return Icons.lock_outline;
      case HaIcons.fan: return Icons.mode_fan_off_outlined;
      case HaIcons.brightness: return Icons.brightness_6_outlined;
      case HaIcons.inching: return Icons.touch_app;
      case HaIcons.colorWheel: return Icons.color_lens_outlined;
      default: return Icons.touch_app_outlined;
    }
  }

  /// Recupera il nome leggibile da mostrare nel blocco della griglia
  String _getWidgetDisplayName(int wType, SettingsManager settings) {
    if (wType >= wHaBase && wType < wHaBase + SettingsManager.maxHaSlots) {
      final slotId = wType - wHaBase;
      final haWidget = settings.getHaWidgetBySlot(slotId);
      if (haWidget != null) {
        return haWidget.label;
      }
      return 'HA #$slotId';
    }
    return widgetNames[wType] ?? 'Sconosciuto';
  }

  /// Recupera l'icona da mostrare nel blocco della griglia
  IconData _getWidgetDisplayIcon(int wType, SettingsManager settings) {
    if (wType >= wHaBase && wType < wHaBase + SettingsManager.maxHaSlots) {
      final slotId = wType - wHaBase;
      final haWidget = settings.getHaWidgetBySlot(slotId);
      if (haWidget != null) {
        return getHaIconData(haWidget.iconId);
      }
      return Icons.home_outlined;
    }
    return widgetIcons[wType] ?? Icons.crop_free;
  }

  Future<void> _startPlacingWidget() async {
    final settings = Provider.of<SettingsManager>(context, listen: false);
    final haWidgets = settings.haWidgets;

    final int? selectedType = await showDialog<int>(
      context: context,
      builder: (BuildContext context) {
        return AlertDialog(
          title: const Text('Seleziona Widget'),
          content: SizedBox(
            width: double.maxFinite,
            child: ListView(
              shrinkWrap: true,
              children: [
                // 4.1 Sezione Widget Multi-Blocco & Speciali
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 6.0, horizontal: 8.0),
                  child: Text(
                    'WIDGET MULTI-BLOCCO',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.blueAccent),
                  ),
                ),
                // Orologio Gigante (3x2)
                _buildCatalogTile(19, context),
                // Orologio Analogico Verticale (1x2)
                _buildCatalogTile(17, context),
                // Meteo Verticale Multi-Canale (1x2)
                _buildCatalogTile(18, context),
                // Orologio Lungo (2x1)
                _buildCatalogTile(9, context),
                // Giorno Lungo (2x1)
                _buildCatalogTile(11, context),
                // Stampante 3D Fullscreen (LAN 16 e Cloud 15)
                _buildCatalogTile(16, context),
                _buildCatalogTile(15, context),

                const Divider(height: 20),

                // Sezione Widget Modulari Stampa 3D
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 6.0, horizontal: 8.0),
                  child: Text(
                    'WIDGET MODULARI STAMPA 3D',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.orangeAccent),
                  ),
                ),
                _buildCatalogTile(70, context),
                _buildCatalogTile(71, context),
                _buildCatalogTile(72, context),
                _buildCatalogTile(73, context),
                _buildCatalogTile(74, context),
                _buildCatalogTile(75, context),
                _buildCatalogTile(76, context),
                _buildCatalogTile(77, context),

                const Divider(height: 20),

                // 4.2 Sezione Widget Standard a Blocco Singolo (1x1)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 6.0, horizontal: 8.0),
                  child: Text(
                    'WIDGET A BLOCCO SINGOLO (1X1)',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.grey),
                  ),
                ),
                _buildCatalogTile(1, context),
                _buildCatalogTile(2, context),
                _buildCatalogTile(78, context),
                _buildCatalogTile(79, context),
                _buildCatalogTile(3, context),
                _buildCatalogTile(7, context),
                _buildCatalogTile(8, context),
                _buildCatalogTile(13, context),
                _buildCatalogTile(14, context),
                _buildCatalogTile(12, context),
                _buildCatalogTile(4, context),
                _buildCatalogTile(5, context),

                const Divider(height: 20),

                // 4.1 Sezione DOMOTICA: Contiene ESCLUSIVAMENTE i widget configurati dall'utente
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4.0, horizontal: 8.0),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        'I MIEI WIDGET DOMOTICA',
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.teal),
                      ),
                      Text(
                        '${haWidgets.length}/${SettingsManager.maxHaSlots}',
                        style: const TextStyle(fontSize: 11, color: Colors.grey),
                      ),
                    ],
                  ),
                ),
                if (haWidgets.isEmpty) ...[
                  const Padding(
                    padding: EdgeInsets.all(12.0),
                    child: Text(
                      'Nessun widget domotico configurato.\nVai nella scheda "Domotica" per scegliere i comandi desiderati.',
                      style: TextStyle(fontSize: 12, color: Colors.grey),
                    ),
                  ),
                ] else ...[
                  ...haWidgets.map((hw) {
                    final int widgetTypeValue = wHaBase + hw.slotId; // es. 20 + 0 = 20
                    return ListTile(
                      dense: true,
                      leading: CircleAvatar(
                        radius: 16,
                        backgroundColor: Colors.teal.withOpacity(0.2),
                        child: Icon(getHaIconData(hw.iconId), size: 18, color: Colors.teal),
                      ),
                      title: ScrollingText(
                        hw.label,
                        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                      ),
                      subtitle: ScrollingText(
                        '${hw.entityId} • Slot #${hw.slotId}',
                        style: const TextStyle(fontSize: 11, color: Colors.grey),
                      ),
                      trailing: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                        decoration: BoxDecoration(
                          color: Colors.teal.withOpacity(0.15),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: Colors.teal.withOpacity(0.5), width: 1.0),
                        ),
                        child: Text(
                          '${hw.spanCols}x${hw.spanRows}',
                          style: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                            color: Colors.tealAccent,
                          ),
                        ),
                      ),
                      onTap: () => Navigator.of(context).pop(widgetTypeValue),
                    );
                  }),
                ],
              ],
            ),
          ),
        );
      },
    );

    if (selectedType != null) {
      int packedToPlace = selectedType;

      if (selectedType == 17) {
        if (!mounted) return;
        final sizedPacked = await _showAnalogClockSizeDialog(context);
        if (sizedPacked == null) return;
        packedToPlace = sizedPacked;
      }

      if (selectedType == 16 || selectedType == 15 || (selectedType >= 70 && selectedType <= 76)) {
        if (mounted) {
          final settings = Provider.of<SettingsManager>(context, listen: false);
          if (settings.printers.length > 1) {
            await _showSelectPrinterDialog(context, settings);
          }
        }
      }

      if (selectedType == 16 || selectedType == 15) {
        // FASE 19.3 & 32.1: Occupazione dinamica della pagina intera per Monitor Stampa 3D (LAN 16 o Cloud 15)
        setState(() {
          _localLayout[_currentPageIndex] = [selectedType, 10, 10, 10, 10, 10, 10, 10, 10];
          _placingWidgetType = null;
          _selectedSlotIndex = null;
          _isDeleteMode = false;
        });
        if (mounted) {
          final modeStr = selectedType == 15 ? 'Monitor Cloud (3x3)' : 'LAN Mode (3x3)';
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Pagina ${_currentPageIndex + 1} impostata come Stampante 3D $modeStr!'),
              duration: const Duration(seconds: 2),
            ),
          );
        }
        return;
      }

      setState(() {
        _placingWidgetType = packedToPlace;
        _selectedSlotIndex = 0; // Seleziona slot 0 per preview e controllo frecce
        _isDeleteMode = false;
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Usa le 4 frecce o tocca una cella nella griglia per posizionarlo!')),
        );
      }
    }
  }

  /// FASE 28: Dialog per scegliere la dimensione personalizzata dell'Orologio Analogico (NxM)
  Future<int?> _showAnalogClockSizeDialog(BuildContext context) async {
    int selCols = 1;
    int selRows = 2; // Default 1x2

    return showDialog<int>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setDlgState) {
            return AlertDialog(
              backgroundColor: const Color(0xFF1E1E1E),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              title: const Row(
                children: [
                  Icon(Icons.watch_later_outlined, color: Color(0xFF00FFD0)),
                  SizedBox(width: 8),
                  Text('Dimensioni Orologio', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                ],
              ),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Scegli quanti blocchi deve occupare l\'orologio analogico sia in verticale che in orizzontale:',
                      style: TextStyle(fontSize: 12, color: Colors.grey),
                    ),
                    const SizedBox(height: 14),
                    const Text('PRESET RAPIDI', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.tealAccent)),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        _buildPresetChip('1x2 (Verticale)', 1, 2, selCols, selRows, () => setDlgState(() { selCols = 1; selRows = 2; })),
                        _buildPresetChip('2x2 (Quadrato)', 2, 2, selCols, selRows, () => setDlgState(() { selCols = 2; selRows = 2; })),
                        _buildPresetChip('2x1 (Orizzontale)', 2, 1, selCols, selRows, () => setDlgState(() { selCols = 2; selRows = 1; })),
                        _buildPresetChip('1x1 (Singolo)', 1, 1, selCols, selRows, () => setDlgState(() { selCols = 1; selRows = 1; })),
                        _buildPresetChip('3x2 (Grande)', 3, 2, selCols, selRows, () => setDlgState(() { selCols = 3; selRows = 2; })),
                        _buildPresetChip('3x3 (Full Screen)', 3, 3, selCols, selRows, () => setDlgState(() { selCols = 3; selRows = 3; })),
                      ],
                    ),
                    const SizedBox(height: 14),
                    const Divider(color: Colors.white12),
                    const SizedBox(height: 8),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text('Colonne (Orizzontale):', style: TextStyle(fontSize: 12)),
                        SegmentedButton<int>(
                          segments: const [
                            ButtonSegment(value: 1, label: Text('1')),
                            ButtonSegment(value: 2, label: Text('2')),
                            ButtonSegment(value: 3, label: Text('3')),
                          ],
                          selected: {selCols},
                          onSelectionChanged: (val) => setDlgState(() => selCols = val.first),
                          style: const ButtonStyle(visualDensity: VisualDensity.compact),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text('Righe (Verticale):', style: TextStyle(fontSize: 12)),
                        SegmentedButton<int>(
                          segments: const [
                            ButtonSegment(value: 1, label: Text('1')),
                            ButtonSegment(value: 2, label: Text('2')),
                            ButtonSegment(value: 3, label: Text('3')),
                          ],
                          selected: {selRows},
                          onSelectionChanged: (val) => setDlgState(() => selRows = val.first),
                          style: const ButtonStyle(visualDensity: VisualDensity.compact),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    Center(
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                        decoration: BoxDecoration(
                          color: const Color(0xFF00FFD0).withOpacity(0.15),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: const Color(0xFF00FFD0)),
                        ),
                        child: Text(
                          'Dimensione: ${selCols}x$selRows (${selCols * selRows} blocchi)',
                          style: const TextStyle(color: Color(0xFF00FFD0), fontWeight: FontWeight.bold, fontSize: 13),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, null),
                  child: const Text('Annulla', style: TextStyle(color: Colors.grey)),
                ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF00FFD0),
                    foregroundColor: Colors.black,
                  ),
                  onPressed: () {
                    final packed = (selRows << 20) | (selCols << 16) | 17;
                    Navigator.pop(ctx, packed);
                  },
                  child: const Text('Conferma e Posiziona', style: TextStyle(fontWeight: FontWeight.bold)),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Widget _buildPresetChip(String label, int c, int r, int currentC, int currentR, VoidCallback onSelect) {
    final bool isSel = (c == currentC && r == currentR);
    return ChoiceChip(
      label: Text(label, style: TextStyle(fontSize: 11, color: isSel ? Colors.black : Colors.white)),
      selected: isSel,
      selectedColor: const Color(0xFF00FFD0),
      backgroundColor: Colors.white10,
      onSelected: (_) => onSelect(),
    );
  }

  /// FASE 27.3: Dialog per selezionare quale stampante associare al widget
  Future<void> _showSelectPrinterDialog(BuildContext context, SettingsManager settings) async {
    final printers = settings.printers;
    if (printers.length <= 1) return;

    await showDialog(
      context: context,
      builder: (ctx) {
        return AlertDialog(
          backgroundColor: const Color(0xFF1E1E1E),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: const Row(
            children: [
              Icon(Icons.precision_manufacturing, color: Color(0xFF00FFD0)),
              SizedBox(width: 10),
              Text('Seleziona Stampante 3D', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            ],
          ),
          content: SizedBox(
            width: double.maxFinite,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.of(context).size.height * 0.45,
              ),
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: printers.length,
                separatorBuilder: (_, __) => const Divider(height: 1, color: Colors.white12),
                itemBuilder: (ctx, idx) {
                  final p = printers[idx];
                  final isSel = (p.id == settings.selectedPrinterId);
                  return ListTile(
                    contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    leading: Icon(
                      Icons.print,
                      color: isSel ? const Color(0xFF00FFD0) : Colors.grey,
                    ),
                    title: Text(
                      p.name,
                      style: TextStyle(
                        fontWeight: isSel ? FontWeight.bold : FontWeight.normal,
                        color: isSel ? const Color(0xFF00FFD0) : Colors.white,
                        fontSize: 14,
                      ),
                    ),
                    subtitle: Text(
                      '${p.brand} • ${p.state.toUpperCase()}',
                      style: const TextStyle(fontSize: 12, color: Colors.grey),
                    ),
                    trailing: isSel ? const Icon(Icons.check_circle, color: Color(0xFF00FFD0)) : null,
                    onTap: () {
                      settings.setSelectedPrinter(p.id);
                      Navigator.pop(ctx);
                    },
                  );
                },
              ),
            ),
          ),
        );
      },
    );
  }

  /// FASE 25.1: Elemento unificato del catalogo widget con avatar cromatico e chip dimensione
  Widget _buildCatalogTile(int type, BuildContext dialogContext) {
    final info = widgetCatalogInfo[type] ?? {
      'name': widgetNames[type] ?? 'Widget #$type',
      'desc': 'Widget personalizzato',
      'badge': '1x1',
      'color': const Color(0xFF00FFD0),
    };
    final Color color = info['color'] as Color? ?? const Color(0xFF00FFD0);
    final IconData icon = widgetIcons[type] ?? Icons.widgets;

    return ListTile(
      dense: true,
      leading: CircleAvatar(
        radius: 16,
        backgroundColor: color.withOpacity(0.18),
        child: Icon(icon, size: 18, color: color),
      ),
      title: Row(
        children: [
          Expanded(
            child: Text(
              info['name'] as String,
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
            ),
          ),
          if (type == 16)
            IconButton(
              icon: const Icon(Icons.help_outline, size: 18, color: Colors.amberAccent),
              padding: const EdgeInsets.all(4),
              constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
              tooltip: 'Cos\'è la LAN Mode?',
              onPressed: () => _showLanModeHelpDialog(dialogContext),
            ),
        ],
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (type == 16) ...[
            const Text(
              'LAN MODE RICHIESTA',
              style: TextStyle(color: Colors.redAccent, fontSize: 10, fontWeight: FontWeight.bold, letterSpacing: 0.5),
            ),
            const SizedBox(height: 1),
          ],
          Text(
            info['desc'] as String,
            style: const TextStyle(fontSize: 11, color: Colors.grey),
          ),
        ],
      ),
      trailing: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        decoration: BoxDecoration(
          color: color.withOpacity(0.15),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: color.withOpacity(0.5), width: 1.0),
        ),
        child: Text(
          info['badge'] as String,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.bold,
            color: color,
          ),
        ),
      ),
      onTap: () => Navigator.of(dialogContext).pop(type),
    );
  }

  void _onGridTap(int blockIndex) {
    if (_isDeleteMode) {
      setState(() {
        _atomicClearWidgetAt(blockIndex);
      });
      return;
    }

    if (_placingWidgetType == null) {
      final page = _localLayout[_currentPageIndex];
      int packed = page[blockIndex];
      int type = packed & 0xFF;
      if (type != 0 && type != 10 && type != 16 && type != 15) {
        setState(() {
          _selectedSlotIndex = blockIndex;
        });
        final name = _getWidgetDisplayName(type, Provider.of<SettingsManager>(context, listen: false));
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Selezionato "$name". Usa le frecce per spostarlo o premi "Sposta Qui".'),
            duration: const Duration(seconds: 2),
          ),
        );
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Tocca "Aggiungi Widget" per selezionare cosa posizionare o tocca un widget per spostarlo')),
      );
      return;
    }

    int packedPlacing = _placingWidgetType!;
    int type = packedPlacing & 0xFF;
    int row = blockIndex ~/ 3;
    int col = blockIndex % 3;

    // Se la pagina era occupata dal monitor 3D 3x3 (LAN 16 o Cloud 15), reimposta a vuota prima di piazzare il nuovo widget
    if (_localLayout[_currentPageIndex][0] == 16 || _localLayout[_currentPageIndex][0] == 15) {
      _localLayout[_currentPageIndex] = List.filled(9, 0);
    }

    final settings = Provider.of<SettingsManager>(context, listen: false);
    final (spanCols, spanRows) = _getWidgetSpan(packedPlacing, settings);

    if (spanCols == 3) {
      col = 0;
      blockIndex = row * 3;
    }

    // Controllo limiti spaziali
    if (col + spanCols > 3 || row + spanRows > 3) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Spazio insufficiente: il widget richiede ${spanCols}x$spanRows blocchi.')),
      );
      return;
    }

    setState(() {
      final page = _localLayout[_currentPageIndex];

      // Pulisce atomicamente tutte le celle coperte dallo span del widget
      for (int r = 0; r < spanRows; r++) {
        for (int c = 0; c < spanCols; c++) {
          _atomicClearWidgetAt((row + r) * 3 + (col + c));
        }
      }

      // Posiziona il widget principale
      page[blockIndex] = packedPlacing;

      // Assegna le celle slave (10)
      for (int r = 0; r < spanRows; r++) {
        for (int c = 0; c < spanCols; c++) {
          if (r == 0 && c == 0) continue;
          page[(row + r) * 3 + (col + c)] = 10;
        }
      }

      _sanitizeAndRepairLayout();
      _placingWidgetType = null;
      _selectedSlotIndex = null;
    });

    final placedName = _getWidgetDisplayName(type, settings);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Posizionato "$placedName" in cella ${blockIndex + 1} (Pagina ${_currentPageIndex + 1})'),
        duration: const Duration(seconds: 1),
      ),
    );
  }

  void _addPage() {
    final ble = Provider.of<BleManager>(context, listen: false);
    if (_localLayout.length < ble.maxPages) {
      setState(() {
        _localLayout.add(List.filled(9, 0));
        _currentPageIndex = _localLayout.length - 1;
      });
    }
  }

  void _removePage() {
    if (_localLayout.length > 1) {
      setState(() {
        _localLayout.removeAt(_currentPageIndex);
        if (_currentPageIndex >= _localLayout.length) {
          _currentPageIndex = _localLayout.length - 1;
        }
        if (_homePageIndex >= _localLayout.length) {
          _homePageIndex = _localLayout.length - 1;
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Consumer2<BleManager, SettingsManager>(
      builder: (context, ble, settings, child) {
        if (ble.connectionState != BleConnectionState.connected) {
          _layoutLoaded = false;
          return const Center(child: Text("Connetti lo smartwatch per modificare il layout"));
        }

        _syncFromBle(ble);

        if (!_layoutLoaded || _localLayout.isEmpty) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(24.0),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const CircularProgressIndicator(),
                  const SizedBox(height: 16),
                  const Text(
                    'Caricamento layout dallo smartwatch...',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w500),
                  ),
                  const SizedBox(height: 16),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.refresh),
                    label: const Text('Ricarica Layout'),
                    onPressed: () {
                      ble.requestLayout();
                    },
                  ),
                ],
              ),
            ),
          );
        }

        return SingleChildScrollView(
          child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 10.0),
              child: Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      IconButton(
                        icon: const Icon(Icons.arrow_back_ios),
                        onPressed: _currentPageIndex > 0
                            ? () => setState(() => _currentPageIndex--)
                            : null,
                      ),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text('Pagina ${_currentPageIndex + 1} di ${_localLayout.length}',
                              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                          if (_currentPageIndex == _homePageIndex) ...[
                            const SizedBox(width: 6),
                            const Icon(Icons.home, size: 18, color: Colors.amber),
                          ],
                        ],
                      ),
                      IconButton(
                        icon: const Icon(Icons.arrow_forward_ios),
                        onPressed: _currentPageIndex < _localLayout.length - 1
                            ? () => setState(() => _currentPageIndex++)
                            : null,
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  // Selettore Rapido a Chip per le 10 Pagine (FASE 23.2)
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: List.generate(_localLayout.length, (pIdx) {
                        final isCurrent = pIdx == _currentPageIndex;
                        final isHome = pIdx == _homePageIndex;
                        return Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 3.0),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(12),
                            onTap: () {
                              setState(() {
                                _currentPageIndex = pIdx;
                              });
                            },
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 200),
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                              decoration: BoxDecoration(
                                color: isCurrent
                                    ? Theme.of(context).colorScheme.primary
                                    : (isHome ? Colors.amber.withOpacity(0.15) : Colors.grey.withOpacity(0.15)),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: isCurrent
                                      ? Colors.white
                                      : (isHome ? Colors.amber : Colors.transparent),
                                  width: isCurrent || isHome ? 1.5 : 1.0,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (isHome) ...[
                                    Icon(
                                      Icons.home,
                                      size: 12,
                                      color: isCurrent ? Colors.white : Colors.amber,
                                    ),
                                    const SizedBox(width: 3),
                                  ],
                                  Text(
                                    '${pIdx + 1}',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: isCurrent ? FontWeight.bold : FontWeight.normal,
                                      color: isCurrent ? Colors.white : Colors.grey[300],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      }),
                    ),
                  ),
                ],
              ),
            ),

            // Watch preview frame
            Container(
              margin: const EdgeInsets.symmetric(horizontal: 32),
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: Colors.black,
                borderRadius: BorderRadius.circular(24),
                border: Border.all(color: Colors.grey, width: 4),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(18),
                child: AspectRatio(
                  aspectRatio: 320 / 170, // Physical aspect ratio
                  child: (_localLayout.isNotEmpty && (_localLayout[_currentPageIndex][0] == 16 || _localLayout[_currentPageIndex][0] == 15))
                      ? _build3dPrinterFullscreenPreview(settings, isCloud: _localLayout[_currentPageIndex][0] == 15)
                      : LayoutBuilder(
                          builder: (context, constraints) {
                            final totalW = constraints.maxWidth;
                            final totalH = constraints.maxHeight;
                            const double gap = 2.0;
                            final double cellW = (totalW - gap * 2) / 3;
                            final double cellH = (totalH - gap * 2) / 3;

                            final page = _localLayout.isNotEmpty ? _localLayout[_currentPageIndex] : List.filled(9, 0);
                            final Set<int> renderedIndices = {};
                            final List<Widget> children = [];

                            // 1. Render dei widget posizionati nella pagina
                            for (int i = 0; i < 9; i++) {
                              if (renderedIndices.contains(i)) continue;

                              int row = i ~/ 3;
                              int col = i % 3;
                              int packed = page[i];
                              int wType = packed & 0xFF;

                              if (wType == 10) {
                                // Blocco slave
                                continue;
                              }

                              final (spanCols, spanRows) = _getWidgetSpan(packed, settings);

                              for (int dr = 0; dr < spanRows; dr++) {
                                for (int dc = 0; dc < spanCols; dc++) {
                                  renderedIndices.add((row + dr) * 3 + (col + dc));
                                }
                              }

                              final left = col * (cellW + gap);
                              final top = row * (cellH + gap);
                              final width = spanCols * cellW + (spanCols - 1) * gap;
                              final height = spanRows * cellH + (spanRows - 1) * gap;

                              children.add(
                                Positioned(
                                  left: left,
                                  top: top,
                                  width: width,
                                  height: height,
                                  child: GestureDetector(
                                    onTap: () {
                                      if (_isDeleteMode) {
                                        setState(() {
                                          _atomicClearWidgetAt(i);
                                        });
                                      } else if (_placingWidgetType != null) {
                                        // Snap del bounding box sul blocco toccato
                                        final (pCols, pRows) = _getWidgetSpan(_placingWidgetType!, settings);
                                        int newRow = row.clamp(0, 3 - pRows);
                                        int newCol = pCols == 3 ? 0 : col.clamp(0, 3 - pCols);
                                        setState(() {
                                          _selectedSlotIndex = newRow * 3 + newCol;
                                        });
                                      } else {
                                        _onGridTap(i);
                                      }
                                    },
                                    child: Stack(
                                      children: [
                                        Container(
                                          width: double.infinity,
                                          height: double.infinity,
                                          margin: const EdgeInsets.all(0.5),
                                          decoration: BoxDecoration(
                                            color: const Color(0xFF262626),
                                            borderRadius: BorderRadius.circular(settings.blockRad.toDouble()),
                                            border: Border.all(color: Colors.white12, width: 1.0),
                                          ),
                                          child: ClipRRect(
                                            borderRadius: BorderRadius.circular(settings.blockRad.toDouble()),
                                            child: _buildWidgetLivePreview(wType, width, height, settings),
                                          ),
                                        ),
                                        if (_isDeleteMode && wType != 0)
                                          Positioned(
                                            top: 2,
                                            right: 2,
                                            child: Container(
                                              padding: const EdgeInsets.all(2),
                                              decoration: const BoxDecoration(color: Colors.red, shape: BoxShape.circle),
                                              child: const Icon(Icons.close, size: 12, color: Colors.white),
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                ),
                              );
                            }

                            // 2. Render delle celle vuote residue della griglia 3x3
                            for (int i = 0; i < 9; i++) {
                              if (renderedIndices.contains(i)) continue;

                              int row = i ~/ 3;
                              int col = i % 3;
                              final left = col * (cellW + gap);
                              final top = row * (cellH + gap);

                              children.add(
                                Positioned(
                                  left: left,
                                  top: top,
                                  width: cellW,
                                  height: cellH,
                                  child: GestureDetector(
                                    onTap: () {
                                      if (_placingWidgetType != null) {
                                        final (pCols, pRows) = _getWidgetSpan(_placingWidgetType!, settings);
                                        int newRow = row.clamp(0, 3 - pRows);
                                        int newCol = pCols == 3 ? 0 : col.clamp(0, 3 - pCols);
                                        setState(() {
                                          _selectedSlotIndex = newRow * 3 + newCol;
                                        });
                                      } else {
                                        _onGridTap(i);
                                      }
                                    },
                                    child: Container(
                                      width: double.infinity,
                                      height: double.infinity,
                                      margin: const EdgeInsets.all(0.5),
                                      decoration: BoxDecoration(
                                        color: const Color(0xFF1E1E1E),
                                        borderRadius: BorderRadius.circular(settings.blockRad.toDouble()),
                                        border: Border.all(color: Colors.white10, width: 1.0),
                                      ),
                                      child: const Center(
                                        child: Icon(Icons.crop_free, color: Colors.white24, size: 18),
                                      ),
                                    ),
                                  ),
                                ),
                              );
                            }

                            // 3. FASE 26: Overlay Bounding Box Cyan Unificato (Dimensione Reale + Live Preview)
                            final int activePacked = _placingWidgetType ?? (_selectedSlotIndex != null ? _localLayout[_currentPageIndex][_selectedSlotIndex!] : 0);
                            final int activeType = activePacked & 0xFF;
                            if ((_placingWidgetType != null || _selectedSlotIndex != null) && activeType != 0 && activeType != 10 && activeType != 16 && activeType != 15) {
                              final (spanCols, spanRows) = _getWidgetSpan(activePacked, settings);
                              final int selIdx = _selectedSlotIndex ?? 0;
                              final int selRow = (selIdx ~/ 3).clamp(0, 3 - spanRows);
                              final int selCol = spanCols == 3 ? 0 : (selIdx % 3).clamp(0, 3 - spanCols);

                              final selLeft = selCol * (cellW + gap);
                              final selTop = selRow * (cellH + gap);
                              final selWidth = spanCols * cellW + (spanCols - 1) * gap;
                              final selHeight = spanRows * cellH + (spanRows - 1) * gap;

                              children.add(
                                Positioned(
                                  left: selLeft,
                                  top: selTop,
                                  width: selWidth,
                                  height: selHeight,
                                  child: GestureDetector(
                                    onTap: () {
                                      if (_placingWidgetType != null) {
                                        _onGridTap(selRow * 3 + selCol);
                                      }
                                    },
                                    child: Container(
                                      margin: const EdgeInsets.all(0.5),
                                      decoration: BoxDecoration(
                                        color: const Color(0x3300FFD0),
                                        borderRadius: BorderRadius.circular(settings.blockRad.toDouble()),
                                        border: Border.all(color: const Color(0xFF00FFD0), width: 2.8),
                                      ),
                                      child: ClipRRect(
                                        borderRadius: BorderRadius.circular(settings.blockRad.toDouble()),
                                        child: Stack(
                                          children: [
                                            _buildWidgetLivePreview(activeType, selWidth, selHeight, settings),
                                            Positioned(
                                              top: 2,
                                              left: 4,
                                              child: Container(
                                                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                                                decoration: BoxDecoration(
                                                  color: Colors.black.withOpacity(0.75),
                                                  borderRadius: BorderRadius.circular(4),
                                                ),
                                                child: Text(
                                                  '${spanCols}x$spanRows',
                                                  style: const TextStyle(fontSize: 9, fontWeight: FontWeight.bold, color: Color(0xFF00FFD0)),
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              );
                            }

                            return Stack(children: children);
                          },
                        ),
                ),
              ),
            ),

            // D-Pad 4 Frecce Direzionali per posizionamento preciso (FASE 25.2)
            if (_placingWidgetType != null || _selectedSlotIndex != null) ...[
              _buildDirectionalController(settings),
            ],

            const SizedBox(height: 16),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16.0),
              child: Row(
                children: [
                   Expanded(
                    child: ElevatedButton.icon(
                      onPressed: _placingWidgetType == null 
                          ? _startPlacingWidget 
                          : () => setState(() {
                              _placingWidgetType = null;
                              _selectedSlotIndex = null;
                            }),
                      icon: const Icon(Icons.add_box),
                      label: Text(_placingWidgetType == null ? 'Aggiungi Widget' : 'Annulla'),
                      style: ElevatedButton.styleFrom(
                         backgroundColor: _placingWidgetType == null ? null : Colors.red,
                         foregroundColor: _placingWidgetType == null ? null : Colors.white,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: ElevatedButton.icon(
                      onPressed: () => setState(() {
                        _isDeleteMode = !_isDeleteMode;
                        _placingWidgetType = null;
                        _selectedSlotIndex = null;
                      }),
                      icon: Icon(_isDeleteMode ? Icons.edit : Icons.delete_forever),
                      label: Text(_isDeleteMode ? 'Esci Elimina' : 'Rimuovi Widget'),
                      style: ElevatedButton.styleFrom(
                         backgroundColor: _isDeleteMode ? Colors.orange : null,
                         foregroundColor: _isDeleteMode ? Colors.white : null,
                      ),
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 24),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                ElevatedButton.icon(
                  onPressed: _localLayout.length > 1 ? _removePage : null,
                  icon: const Icon(Icons.remove),
                  label: const Text('Rimuovi'),
                ),
                const SizedBox(width: 16),
                ElevatedButton.icon(
                  onPressed: _localLayout.length < ble.maxPages ? _addPage : null,
                  icon: const Icon(Icons.add),
                  label: const Text('Aggiungi'),
                ),
              ],
            ),
            
            SwitchListTile(
              title: const Text('Imposta come Pagina Home'),
              subtitle: const Text('Ritorna qui col tasto laterale o sblocco.'),
              value: _currentPageIndex == _homePageIndex,
              onChanged: (bool v) {
                if (v) {
                  setState(() {
                    _homePageIndex = _currentPageIndex;
                  });
                }
              },
            ),

            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Raggio Angoli: ${settings.blockRad} px', style: const TextStyle(fontWeight: FontWeight.bold)),
                  Slider(
                    value: settings.blockRad.toDouble(),
                    min: 0,
                    max: 15,
                    divisions: 15,
                    onChanged: (v) => settings.setBlockRad(v.toInt(), sendBle: false),
                  ),
                  const SizedBox(height: 8),
                  Text('Spaziatura: ${settings.blockGap} px', style: const TextStyle(fontWeight: FontWeight.bold)),
                  Slider(
                    value: settings.blockGap.toDouble(),
                    min: 1,
                    max: 6,
                    divisions: 5,
                    onChanged: (v) => settings.setBlockGap(v.toInt(), sendBle: false),
                  ),
                  const SizedBox(height: 8),
                  Text('Opacità Blocchi: ${(settings.blockAlpha / 255.0 * 100).toInt()}%', style: const TextStyle(fontWeight: FontWeight.bold)),
                  Slider(
                    value: settings.blockAlpha.toDouble(),
                    min: 0,
                    max: 255,
                    divisions: 15,
                    onChanged: (v) => settings.setBlockAlpha(v.toInt(), sendBle: false),
                  ),
                ],
              ),
            ),

            Padding(
              padding: const EdgeInsets.all(16.0),
              child: SizedBox(
                width: double.infinity,
                height: 50,
                child: FilledButton.icon(
                  onPressed: _saveLayout,
                  icon: const Icon(Icons.save),
                  label: const Text('Salva su Smartwatch', style: TextStyle(fontSize: 16)),
                ),
              ),
            )
          ],
        ));
      },
    );
  }

  /// FASE 19.3, 20.1 & 32.1: Rendering Preview Fullscreen 3x3 del Monitor Stampa 3D (LAN Mode vs Cloud Monitor)
  Widget _build3dPrinterFullscreenPreview(SettingsManager settings, {bool isCloud = false}) {
    final printer = settings.activePrinter;
    final isPrinting = printer?.isPrinting == true;
    final progress = printer?.progress ?? 0;
    final name = printer?.name ?? 'Stampante 3D';
    final modelName = (printer != null && printer.subtaskName.isNotEmpty) ? printer.subtaskName : name;
    final badge = printer != null && printer.name.isNotEmpty
        ? (printer.name.length > 5 ? printer.name.substring(0, 5).toUpperCase() : printer.name.toUpperCase())
        : '3D';
    final noz = printer?.nozzleTemp.round() ?? 0;
    final bed = printer?.bedTemp.round() ?? 0;
    final chamber = printer?.chamberTemp.round() ?? 0;
    final amsT = printer?.amsTemp.round() ?? 0;
    final amsH = printer?.amsHumidity.round() ?? 0;
    final curL = printer?.currentLayer ?? 0;
    final totL = printer?.totalLayers ?? 0;
    final etaMin = printer?.remainingMinutes ?? 0;
    final etaStr = etaMin > 60 ? '${etaMin ~/ 60}h ${etaMin % 60}m' : '${etaMin}m';

    final themeText = settings.themeTextColor;
    final themeLine = settings.themeLineColor;
    final themeBg = settings.themeBgColor;
    final double blockRadius = settings.blockRad.toDouble().clamp(0.0, 16.0);
    final double blockGap = settings.blockGap.toDouble().clamp(0.0, 16.0);
    final double blockAlpha = (settings.blockAlpha / 255.0).clamp(0.1, 1.0);

    return Stack(
      children: [
        Container(
          width: double.infinity,
          height: double.infinity,
          margin: EdgeInsets.all(blockGap),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          decoration: BoxDecoration(
            color: themeBg.withOpacity(blockAlpha),
            border: Border.all(color: themeLine, width: 1.5),
            borderRadius: BorderRadius.circular(blockRadius),
          ),
          child: Row(
            children: [
              // Riquadro sinistro 68x68 (thumbnail simulata + progresso circolare)
              Container(
                width: 68,
                height: 68,
                decoration: BoxDecoration(
                  color: Colors.black.withOpacity(0.5),
                  borderRadius: BorderRadius.circular((blockRadius * 0.7).clamp(4.0, 10.0)),
                  border: Border.all(color: themeLine.withOpacity(0.4)),
                ),
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    SizedBox(
                      width: 50,
                      height: 50,
                      child: CircularProgressIndicator(
                        value: progress > 0 ? progress / 100 : 0.0,
                        strokeWidth: 3.5,
                        color: isPrinting ? Colors.greenAccent : themeLine,
                        backgroundColor: Colors.white10,
                      ),
                    ),
                    Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          isCloud ? Icons.cloud_outlined : Icons.view_in_ar,
                          size: 18,
                          color: isPrinting ? Colors.greenAccent : themeLine,
                        ),
                        Text(
                          '$progress%',
                          style: TextStyle(
                            color: themeText,
                            fontSize: 10,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),

              // Riquadro destro (Telemetria, badge, layer e temperature unificati su themeText)
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                          decoration: BoxDecoration(
                            color: themeLine.withOpacity(0.2),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            badge,
                            style: TextStyle(fontSize: 8.5, fontWeight: FontWeight.bold, color: themeLine),
                          ),
                        ),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(
                            modelName,
                            style: TextStyle(
                              color: themeText,
                              fontSize: 10.5,
                              fontWeight: FontWeight.bold,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 4),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                          decoration: BoxDecoration(
                            color: (printer?.isActive == true ? Colors.green : Colors.grey).withOpacity(0.2),
                            borderRadius: BorderRadius.circular(5),
                            border: Border.all(
                              color: printer?.isActive == true ? Colors.greenAccent : Colors.grey,
                              width: 0.8,
                            ),
                          ),
                          child: Text(
                            printer?.state.toUpperCase() ?? 'PRONTA',
                            style: TextStyle(
                              fontSize: 7.5,
                              fontWeight: FontWeight.bold,
                              color: printer?.isActive == true ? Colors.greenAccent : Colors.grey,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    // Indicatori Telemetria Nozzle / Bed / Layer (unificati col colore del testo themeText)
                    Row(
                      children: [
                        Text('NOZ:$noz°', style: TextStyle(fontSize: 9.5, color: themeText, fontWeight: FontWeight.bold)),
                        const SizedBox(width: 6),
                        Text('BED:$bed°', style: TextStyle(fontSize: 9.5, color: themeText, fontWeight: FontWeight.bold)),
                        const SizedBox(width: 6),
                        Text('L:$curL/$totL', style: TextStyle(fontSize: 9, color: themeText.withOpacity(0.85))),
                      ],
                    ),
                    const SizedBox(height: 2),
                    // Riga Telemetria Camera / AMS / ETA (FASE 33.2 & 33.4: icona goccia/spunta)
                    Row(
                      children: [
                        if (chamber > 0) ...[
                          Text('C:$chamber°', style: TextStyle(fontSize: 9, color: themeText.withOpacity(0.85))),
                          const SizedBox(width: 5),
                        ],
                        if (amsT > 0) ...[
                          Text('AMS:$amsT°', style: TextStyle(fontSize: 9, color: themeText.withOpacity(0.85))),
                          const SizedBox(width: 5),
                        ],
                        if (amsH > 0) ...[
                          Icon(
                            amsH > 40 ? Icons.water_drop : Icons.check_circle_outline,
                            size: 10,
                            color: amsH > 40 ? Colors.redAccent : Colors.greenAccent,
                          ),
                          const SizedBox(width: 1),
                          Text(
                            '$amsH%',
                            style: TextStyle(
                              fontSize: 9,
                              color: amsH > 40 ? Colors.redAccent : themeText.withOpacity(0.85),
                              fontWeight: amsH > 40 ? FontWeight.bold : FontWeight.normal,
                            ),
                          ),
                          const SizedBox(width: 5),
                        ],
                        const Spacer(),
                        Text(etaStr, style: TextStyle(fontSize: 9, color: themeText, fontWeight: FontWeight.bold)),
                      ],
                    ),
                    const SizedBox(height: 3),
                    if (!isCloud) ...[
                      // LAN Mode: Dicitura "LAN MODE RICHIESTA" in rosso con help e tasti controlli rapidi simulati
                      Row(
                        children: [
                          const Text(
                            'LAN MODE RICHIESTA',
                            style: TextStyle(color: Colors.redAccent, fontSize: 7.5, fontWeight: FontWeight.bold),
                          ),
                          const SizedBox(width: 4),
                          GestureDetector(
                            onTap: () => _showLanModeHelpDialog(context),
                            child: const Icon(Icons.help_outline, size: 11, color: Colors.amberAccent),
                          ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Row(
                        children: [
                          Expanded(
                            child: Container(
                              padding: const EdgeInsets.symmetric(vertical: 2.5),
                              decoration: BoxDecoration(
                                color: Colors.amber.withOpacity(0.18),
                                borderRadius: BorderRadius.circular(4),
                                border: Border.all(color: Colors.amberAccent, width: 0.8),
                              ),
                              child: const Center(
                                child: Text(
                                  '⏸ PAUSA',
                                  style: TextStyle(fontSize: 8.5, fontWeight: FontWeight.bold, color: Colors.amberAccent),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Container(
                              padding: const EdgeInsets.symmetric(vertical: 2.5),
                              decoration: BoxDecoration(
                                color: Colors.red.withOpacity(0.18),
                                borderRadius: BorderRadius.circular(4),
                                border: Border.all(color: Colors.redAccent, width: 0.8),
                              ),
                              child: const Center(
                                child: Text(
                                  '⏹ STOP',
                                  style: TextStyle(fontSize: 8.5, fontWeight: FontWeight.bold, color: Colors.redAccent),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ] else ...[
                      // Cloud Monitor Mode: Barra di stato Cloud senza bottoni (senza overflow FASE 33.1 & 33.2)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                        decoration: BoxDecoration(
                          color: themeLine.withOpacity(0.1),
                          borderRadius: BorderRadius.circular(4),
                          border: Border.all(color: themeLine.withOpacity(0.3), width: 0.8),
                        ),
                        child: Row(
                          children: [
                            Icon(Icons.cloud_done, size: 10, color: themeLine),
                            const SizedBox(width: 4),
                            Expanded(
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerLeft,
                                child: Text('CLOUD MONITOR', style: TextStyle(fontSize: 8, color: themeLine, fontWeight: FontWeight.bold)),
                              ),
                            ),
                            const SizedBox(width: 4),
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  amsH > 40 ? Icons.water_drop : Icons.check_circle_outline,
                                  size: 10,
                                  color: amsH > 40 ? Colors.redAccent : Colors.greenAccent,
                                ),
                                const SizedBox(width: 2),
                                Text(
                                  'AMS: $amsH%',
                                  style: TextStyle(
                                    fontSize: 8,
                                    color: amsH > 40 ? Colors.redAccent : (amsH > 0 ? Colors.greenAccent : themeText.withOpacity(0.7)),
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
        if (_isDeleteMode)
          Positioned(
            top: 4,
            right: 4,
            child: GestureDetector(
              onTap: () {
                setState(() {
                  _localLayout[_currentPageIndex] = List.filled(9, 0);
                });
              },
              child: Container(
                padding: const EdgeInsets.all(4),
                decoration: const BoxDecoration(color: Colors.red, shape: BoxShape.circle),
                child: const Icon(Icons.close, size: 16, color: Colors.white),
              ),
            ),
          ),
      ],
    );
  }

  /// FASE 21: Preview dinamico dell'Orologio Analogico 2x2
  Widget _buildAnalogClockPreview(double width, double height) {
    return SizedBox(
      width: width,
      height: height,
      child: CustomPaint(
        painter: _AnalogClockPreviewPainter(
          themeLine: const Color(0xFF00FFD0),
          themeText: Colors.white,
        ),
      ),
    );
  }

  /// FASE 22: Preview dinamico del Widget Meteo 1x2 (verticale)
  Widget _buildWeather1x2Preview(double width, double height, SettingsManager settings) {
    final weather = settings.activeWeather;
    final city = weather?.city ?? 'Roma';
    final temp = weather != null ? '${weather.temp.round()}°' : '22°';
    final minMax = weather != null ? '${weather.tempMin.round()}° / ${weather.tempMax.round()}°' : '14° / 24°';
    final condName = weather?.conditionText.toUpperCase() ?? 'SERENO';
    final condId = weather?.conditionId ?? 1;

    IconData weatherIcon;
    Color iconColor;
    switch (condId) {
      case 1:
        weatherIcon = Icons.wb_sunny;
        iconColor = Colors.amber;
        break;
      case 2:
        weatherIcon = Icons.cloud_queue;
        iconColor = Colors.amberAccent;
        break;
      case 3:
        weatherIcon = Icons.cloud;
        iconColor = Colors.grey;
        break;
      case 4:
        weatherIcon = Icons.grain;
        iconColor = Colors.lightBlueAccent;
        break;
      case 5:
        weatherIcon = Icons.flash_on;
        iconColor = Colors.amber;
        break;
      case 6:
        weatherIcon = Icons.ac_unit;
        iconColor = Colors.lightBlueAccent;
        break;
      case 7:
        weatherIcon = Icons.blur_on;
        iconColor = Colors.grey;
        break;
      default:
        weatherIcon = Icons.wb_sunny;
        iconColor = Colors.amber;
        break;
    }

    return Container(
      width: width,
      height: height,
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          Text(
            city,
            style: const TextStyle(fontSize: 9, color: Colors.white70, fontWeight: FontWeight.bold),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          Icon(weatherIcon, color: iconColor, size: 18),
          Text(
            temp,
            style: const TextStyle(fontSize: 16, color: Colors.white, fontWeight: FontWeight.bold),
          ),
          Text(
            minMax,
            style: const TextStyle(fontSize: 8, color: Color(0xFF00FFD0), fontWeight: FontWeight.bold),
          ),
          Text(
            condName,
            style: const TextStyle(fontSize: 7.5, color: Colors.white54, fontWeight: FontWeight.w600),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }

  /// FASE 22 & 26: Preview dinamico dell'Orologio Digitale Gigante 3x2 (6 blocchi)
  Widget _buildDigital3x2Preview(double width, double height) {
    final now = DateTime.now();
    final fullTimeStr = '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}';
    final dateStr = '${now.day.toString().padLeft(2, '0')}/${now.month.toString().padLeft(2, '0')}/${now.year}';
    
    const daysIT = ['LUNEDI', 'MARTEDI', 'MERCOLEDI', 'GIOVEDI', 'VENERDI', 'SABATO', 'DOMENICA'];
    final dayName = daysIT[now.weekday - 1];

    return Container(
      width: width,
      height: height,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          // Barra superiore: Data a sinistra, Giorno a destra (stessa dimensione)
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(dateStr, style: const TextStyle(fontSize: 11, color: Colors.white70, fontWeight: FontWeight.bold)),
              Text(dayName, style: const TextStyle(fontSize: 11, color: Color(0xFF00FFD0), fontWeight: FontWeight.bold)),
            ],
          ),
          // Orario completo HH:MM:SS con font e grandezza identici su tutta la larghezza
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              fullTimeStr,
              style: const TextStyle(fontSize: 36, color: Colors.white, fontWeight: FontWeight.bold, letterSpacing: 1.5),
            ),
          ),
        ],
      ),
    );
  }

  /// FASE 26, 27 & 32.4: Preview Widget Modello 3D Panoramico (3x1) con Badge
  Widget _build3dModel3x1Preview(double width, double height, SettingsManager settings) {
    final printer = settings.activePrinter;
    final modelName = (printer != null && printer.subtaskName.isNotEmpty)
        ? printer.subtaskName
        : (printer?.name ?? 'Modello_Stampa.gcode');
    final progress = printer?.progress ?? 68;
    final badge = printer != null && printer.name.isNotEmpty
        ? (printer.name.length > 5 ? printer.name.substring(0, 5).toUpperCase() : printer.name.toUpperCase())
        : '3D';

    return Container(
      width: width,
      height: height,
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      alignment: Alignment.center,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: SizedBox(
          width: width > 12 ? width - 12 : width,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 1),
                    decoration: BoxDecoration(
                      color: const Color(0xFF00FFD0).withOpacity(0.15),
                      borderRadius: BorderRadius.circular(3),
                    ),
                    child: Text(
                      badge,
                      style: const TextStyle(fontSize: 8, color: Color(0xFF00FFD0), fontWeight: FontWeight.bold),
                    ),
                  ),
                  const SizedBox(width: 4),
                  const Icon(Icons.precision_manufacturing, size: 13, color: Color(0xFF00E5FF)),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      modelName,
                      style: const TextStyle(fontSize: 10, color: Colors.white, fontWeight: FontWeight.bold),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 4),
                  Text(
                    '$progress%',
                    style: const TextStyle(fontSize: 10, color: Color(0xFF00FFD0), fontWeight: FontWeight.bold),
                  ),
                ],
              ),
              const SizedBox(height: 3),
              ClipRRect(
                borderRadius: BorderRadius.circular(3),
                child: LinearProgressIndicator(
                  value: progress / 100.0,
                  minHeight: 4,
                  backgroundColor: Colors.white12,
                  valueColor: const AlwaysStoppedAnimation<Color>(Color(0xFF00FFD0)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// FASE 26, 27 & 32.4: Preview Widget Tempo Rimanente 3D (2x1) con Badge
  Widget _build3dEta2x1Preview(double width, double height, SettingsManager settings) {
    final printer = settings.activePrinter;
    final state = printer?.state.toUpperCase() ?? 'IN STAMPA';
    final progress = printer?.progress ?? 68;
    final badge = printer != null && printer.name.isNotEmpty
        ? (printer.name.length > 5 ? printer.name.substring(0, 5).toUpperCase() : printer.name.toUpperCase())
        : '3D';

    return Container(
      width: width,
      height: height,
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
      alignment: Alignment.center,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  badge,
                  style: const TextStyle(fontSize: 7.5, color: Color(0xFF00FFD0), fontWeight: FontWeight.bold),
                ),
                const SizedBox(width: 3),
                const Icon(Icons.hourglass_bottom, size: 11, color: Color(0xFFFF9100)),
                const SizedBox(width: 3),
                Text(
                  state,
                  style: const TextStyle(fontSize: 8.5, color: Colors.white70, fontWeight: FontWeight.bold),
                ),
              ],
            ),
            const SizedBox(height: 1),
            Text(
              '$progress%',
              style: const TextStyle(fontSize: 15, color: Color(0xFF00FFD0), fontWeight: FontWeight.bold),
            ),
          ],
        ),
      ),
    );
  }

  /// FASE 26, 27 & 32.4: Preview Widget Temperature 3D (1x1) con Badge
  Widget _build3dTemps1x1Preview(double width, double height, SettingsManager settings) {
    final printer = settings.activePrinter;
    final noz = (printer != null) ? printer.nozzleTemp.round() : 220;
    final bed = (printer != null) ? printer.bedTemp.round() : 60;
    final badge = printer != null && printer.name.isNotEmpty
        ? (printer.name.length > 4 ? printer.name.substring(0, 4).toUpperCase() : printer.name.toUpperCase())
        : '3D';

    return Container(
      width: width,
      height: height,
      padding: const EdgeInsets.all(2),
      alignment: Alignment.center,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              badge,
              style: const TextStyle(fontSize: 7, color: Color(0xFF00FFD0), fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 1),
            Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(Icons.device_thermostat, size: 10, color: Colors.redAccent),
                Text('$noz°', style: const TextStyle(fontSize: 9, color: Colors.white, fontWeight: FontWeight.bold)),
              ],
            ),
            const SizedBox(height: 1),
            Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(Icons.layers, size: 10, color: Colors.blueAccent),
                Text('$bed°', style: const TextStyle(fontSize: 9, color: Colors.white70, fontWeight: FontWeight.bold)),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// FASE 26, 27 & 32.4: Preview Widget Layer 3D (1x1) con Badge
  Widget _build3dLayer1x1Preview(double width, double height, SettingsManager settings) {
    final printer = settings.activePrinter;
    final curL = printer != null && printer.currentLayer > 0 ? printer.currentLayer : 142;
    final totL = printer != null && printer.totalLayers > 0 ? printer.totalLayers : 350;
    final badge = printer != null && printer.name.isNotEmpty
        ? (printer.name.length > 4 ? printer.name.substring(0, 4).toUpperCase() : printer.name.toUpperCase())
        : '3D';

    return Container(
      width: width,
      height: height,
      padding: const EdgeInsets.all(2),
      alignment: Alignment.center,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  badge,
                  style: const TextStyle(fontSize: 7, color: Color(0xFF00FFD0), fontWeight: FontWeight.bold),
                ),
                const SizedBox(width: 2),
                const Icon(Icons.layers, size: 10, color: Color(0xFF00E676)),
              ],
            ),
            const SizedBox(height: 1),
            const Text('LAYER', style: TextStyle(fontSize: 7, color: Colors.grey, fontWeight: FontWeight.bold)),
            Text('$curL/$totL', style: const TextStyle(fontSize: 9, color: Colors.white, fontWeight: FontWeight.bold)),
          ],
        ),
      ),
    );
  }

  /// FASE 32.2 & 32.4: Preview Widget Temperatura AMS (1x1)
  Widget _build3dAmsTemp1x1Preview(double width, double height, SettingsManager settings) {
    final printer = settings.activePrinter;
    final amsT = (printer != null && printer.amsTemp > 0) ? printer.amsTemp.round() : 24;
    final badge = printer != null && printer.name.isNotEmpty
        ? (printer.name.length > 4 ? printer.name.substring(0, 4).toUpperCase() : printer.name.toUpperCase())
        : '3D';

    return Container(
      width: width,
      height: height,
      padding: const EdgeInsets.all(2),
      alignment: Alignment.center,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  badge,
                  style: const TextStyle(fontSize: 7, color: Color(0xFF00FFD0), fontWeight: FontWeight.bold),
                ),
                const SizedBox(width: 2),
                const Icon(Icons.thermostat, size: 10, color: Color(0xFFFFB300)),
              ],
            ),
            const SizedBox(height: 1),
            const Text('AMS TEMP', style: TextStyle(fontSize: 7, color: Colors.grey, fontWeight: FontWeight.bold)),
            Text('$amsT°C', style: const TextStyle(fontSize: 10, color: Colors.white, fontWeight: FontWeight.bold)),
          ],
        ),
      ),
    );
  }

  /// FASE 32.2, 32.4 & 33.2: Preview Widget Umidità AMS (1x1) con indicatore a icona
  Widget _build3dAmsHumidity1x1Preview(double width, double height, SettingsManager settings) {
    final printer = settings.activePrinter;
    final amsH = (printer != null && printer.amsHumidity > 0) ? printer.amsHumidity.round() : 18;
    final badge = printer != null && printer.name.isNotEmpty
        ? (printer.name.length > 4 ? printer.name.substring(0, 4).toUpperCase() : printer.name.toUpperCase())
        : '3D';
    final themeText = settings.themeTextColor;

    return Container(
      width: width,
      height: height,
      padding: const EdgeInsets.all(2),
      alignment: Alignment.center,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  badge,
                  style: const TextStyle(fontSize: 7, color: Color(0xFF00FFD0), fontWeight: FontWeight.bold),
                ),
                const SizedBox(width: 2),
                Icon(
                  amsH > 40 ? Icons.water_drop : Icons.check_circle_outline,
                  size: 10,
                  color: amsH > 40 ? Colors.redAccent : Colors.greenAccent,
                ),
              ],
            ),
            const SizedBox(height: 1),
            const Text('AMS HUM', style: TextStyle(fontSize: 7, color: Colors.grey, fontWeight: FontWeight.bold)),
            Text(
              '$amsH%',
              style: TextStyle(
                fontSize: 10,
                color: amsH > 40 ? Colors.redAccent : themeText,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// FASE 33.3: Preview Widget Modello & Stato 3D (2x1)
  Widget _build3dStatus2x1Preview(double width, double height, SettingsManager settings) {
    final printer = settings.activePrinter;
    final progress = printer?.progress ?? 45;
    final modelName = (printer != null && printer.subtaskName.isNotEmpty) ? printer.subtaskName : 'Bambu_Model.gcode';
    final badge = printer != null && printer.name.isNotEmpty
        ? (printer.name.length > 5 ? printer.name.substring(0, 5).toUpperCase() : printer.name.toUpperCase())
        : '3D';
    final statusStr = printer?.state.toUpperCase() ?? 'IN STAMPA';
    final isPrinting = printer?.isPrinting == true;
    final themeText = settings.themeTextColor;
    final themeLine = settings.themeLineColor;

    return Container(
      width: width,
      height: height,
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      alignment: Alignment.center,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                decoration: BoxDecoration(
                  color: themeLine.withOpacity(0.18),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  badge,
                  style: TextStyle(fontSize: 7.5, color: themeLine, fontWeight: FontWeight.bold),
                ),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  modelName,
                  style: TextStyle(fontSize: 9.5, color: themeText, fontWeight: FontWeight.bold),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          // Barra di avanzamento con percentuale
          Row(
            children: [
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(3),
                  child: LinearProgressIndicator(
                    value: progress / 100.0,
                    minHeight: 5,
                    backgroundColor: Colors.white12,
                    valueColor: AlwaysStoppedAnimation<Color>(
                      isPrinting ? themeLine : Colors.greenAccent,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Text(
                '$progress%',
                style: TextStyle(fontSize: 9.5, color: themeText, fontWeight: FontWeight.bold),
              ),
            ],
          ),
          // Badge Stato Operativo
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
            decoration: BoxDecoration(
              color: (isPrinting ? Colors.green : Colors.teal).withOpacity(0.15),
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: isPrinting ? Colors.greenAccent : Colors.tealAccent, width: 0.6),
            ),
            child: Text(
              statusStr,
              style: TextStyle(
                fontSize: 7.5,
                color: isPrinting ? Colors.greenAccent : Colors.tealAccent,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// FASE 33.5: Pop-up esplicativo LAN Mode per il layout editor
  void _showLanModeHelpDialog(BuildContext context) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Row(
          children: [
            Icon(Icons.info_outline, color: Color(0xFF00FFD0)),
            SizedBox(width: 8),
            Expanded(child: Text('Cos\'è la LAN Mode?', style: TextStyle(fontSize: 16))),
          ],
        ),
        content: const SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Perché è richiesta per i controlli?',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: Colors.white),
              ),
              SizedBox(height: 6),
              Text(
                'Le stampanti Bambu Lab in modalità Cloud standard non consentono l\'invio di comandi remoti esecutivi (come Pausa, Riprendi e Arresta) da integrazioni esterne per restrizioni di sicurezza del cloud Bambu.',
                style: TextStyle(fontSize: 12, color: Colors.white70, height: 1.3),
              ),
              SizedBox(height: 10),
              Text(
                'Come attivare la LAN Mode:',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: Colors.white),
              ),
              SizedBox(height: 6),
              Text(
                'Attivando la "LAN Only Mode" sullo schermo della stampante e configurando l\'integrazione Home Assistant con IP locale e codice di accesso LAN, viene abilitata la comunicazione MQTT/FTP diretta sulla rete di casa, sbloccando i comandi di controllo dallo smartwatch.',
                style: TextStyle(fontSize: 12, color: Colors.white70, height: 1.3),
              ),
              SizedBox(height: 10),
              Text(
                'Nota: Se utilizzi la modalità Cloud, scegli la variante "Cloud Monitor" per visualizzare tutte le telemetrie senza pulsanti di controllo.',
                style: TextStyle(fontSize: 11, fontStyle: FontStyle.italic, color: Colors.amberAccent),
              ),
            ],
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  /// FASE 32.3 & 32.4: Preview Widget Multi-Temperatura Verticale (1x3)
  Widget _build3dAllTempsVertical1x3Preview(double width, double height, SettingsManager settings) {
    final printer = settings.activePrinter;
    final noz = (printer != null) ? printer.nozzleTemp.round() : 220;
    final bed = (printer != null) ? printer.bedTemp.round() : 60;
    final chamber = (printer != null && printer.chamberTemp > 0) ? printer.chamberTemp.round() : 38;
    final amsT = (printer != null && printer.amsTemp > 0) ? printer.amsTemp.round() : 24;
    final amsH = (printer != null && printer.amsHumidity > 0) ? printer.amsHumidity.round() : 18;
    final badge = printer != null && printer.name.isNotEmpty
        ? (printer.name.length > 5 ? printer.name.substring(0, 5).toUpperCase() : printer.name.toUpperCase())
        : '3D';

    Widget buildTempRow(String label, String value, Color color, IconData icon) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 2.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 8, color: color),
                const SizedBox(width: 2),
                Text(
                  label,
                  style: TextStyle(fontSize: 7, color: color, fontWeight: FontWeight.bold, letterSpacing: 0.2),
                ),
              ],
            ),
            Text(
              value,
              style: const TextStyle(fontSize: 10, color: Colors.white, fontWeight: FontWeight.bold),
            ),
          ],
        ),
      );
    }

    return Container(
      width: width,
      height: height,
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
      alignment: Alignment.center,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
              decoration: BoxDecoration(
                color: const Color(0xFF00FFD0).withOpacity(0.15),
                borderRadius: BorderRadius.circular(4),
                border: Border.all(color: const Color(0xFF00FFD0).withOpacity(0.4), width: 0.6),
              ),
              child: Text(
                badge,
                style: const TextStyle(fontSize: 8, color: Color(0xFF00FFD0), fontWeight: FontWeight.bold),
              ),
            ),
            const SizedBox(height: 2),
            buildTempRow('NOZZLE', '$noz°C', Colors.redAccent, Icons.heat_pump_outlined),
            buildTempRow('BED', '$bed°C', Colors.blueAccent, Icons.table_restaurant_outlined),
            buildTempRow('CHAMBER', '$chamber°C', Colors.amberAccent, Icons.meeting_room_outlined),
            buildTempRow('AMS TEMP', '$amsT°C', Colors.pinkAccent, Icons.thermostat),
            buildTempRow('AMS HUM', '$amsH% RH', Colors.cyanAccent, Icons.water_drop),
          ],
        ),
      ),
    );
  }

  /// FASE 26 & 32: Dispatcher universale per preview live di qualsiasi widget
  Widget _buildWidgetLivePreview(int wType, double width, double height, SettingsManager settings) {
    if (wType == 17) return _buildAnalogClockPreview(width, height);
    if (wType == 18) return _buildWeather1x2Preview(width, height, settings);
    if (wType == 19) return _buildDigital3x2Preview(width, height);
    if (wType == 70) return _build3dModel3x1Preview(width, height, settings);
    if (wType == 71) return _build3dEta2x1Preview(width, height, settings);
    if (wType == 72) return _build3dTemps1x1Preview(width, height, settings);
    if (wType == 73) return _build3dLayer1x1Preview(width, height, settings);
    if (wType == 74) return _build3dAmsTemp1x1Preview(width, height, settings);
    if (wType == 75) return _build3dAmsHumidity1x1Preview(width, height, settings);
    if (wType == 76) return _build3dAllTempsVertical1x3Preview(width, height, settings);
    if (wType == 77) return _build3dStatus2x1Preview(width, height, settings);
    if (wType == 2) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: width * 0.6,
              height: 8,
              decoration: BoxDecoration(
                border: Border.all(color: const Color(0xFF00FFD0), width: 1),
                borderRadius: BorderRadius.circular(4),
              ),
              alignment: Alignment.centerLeft,
              padding: const EdgeInsets.all(1),
              child: FractionallySizedBox(
                widthFactor: 0.85,
                child: Container(
                  decoration: BoxDecoration(
                    color: const Color(0xFF00E676),
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 3),
            const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('85%', style: TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.bold)),
                SizedBox(width: 2),
                Icon(Icons.bolt, color: Colors.amberAccent, size: 12),
              ],
            ),
          ],
        ),
      );
    }
    if (wType == 78) {
      return Center(
        child: Container(
          width: width * 0.76,
          height: 14,
          decoration: BoxDecoration(
            border: Border.all(color: const Color(0xFF00FFD0), width: 1.2),
            borderRadius: BorderRadius.circular(7),
          ),
          alignment: Alignment.centerLeft,
          padding: const EdgeInsets.all(1.5),
          child: FractionallySizedBox(
            widthFactor: 0.85,
            child: Container(
              decoration: BoxDecoration(
                color: const Color(0xFF00E676),
                borderRadius: BorderRadius.circular(5),
              ),
            ),
          ),
        ),
      );
    }
    if (wType == 79) {
      return const Center(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: 4.0),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('85%', style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold)),
                SizedBox(width: 2),
                Icon(Icons.bolt, color: Colors.amberAccent, size: 16),
              ],
            ),
          ),
        ),
      );
    }

    if (wType >= wHaBase && wType < wHaBase + SettingsManager.maxHaSlots) {
      final slotId = wType - wHaBase;
      final hw = settings.getHaWidgetBySlot(slotId);
      final CrossAxisAlignment crossAlign = (hw?.alignH == 1)
          ? CrossAxisAlignment.start
          : (hw?.alignH == 2)
              ? CrossAxisAlignment.end
              : CrossAxisAlignment.center;
      final MainAxisAlignment mainAlign = (hw?.alignV == 1)
          ? MainAxisAlignment.start
          : (hw?.alignV == 2)
              ? MainAxisAlignment.end
              : MainAxisAlignment.center;
      final Alignment containerAlign = (hw?.alignH == 1 && hw?.alignV == 1)
          ? Alignment.topLeft
          : (hw?.alignH == 1 && hw?.alignV == 2)
              ? Alignment.bottomLeft
              : (hw?.alignH == 1)
                  ? Alignment.centerLeft
                  : (hw?.alignH == 2 && hw?.alignV == 1)
                      ? Alignment.topRight
                      : (hw?.alignH == 2 && hw?.alignV == 2)
                          ? Alignment.bottomRight
                          : (hw?.alignH == 2)
                              ? Alignment.centerRight
                              : (hw?.alignV == 1)
                                  ? Alignment.topCenter
                                  : (hw?.alignV == 2)
                                      ? Alignment.bottomCenter
                                      : Alignment.center;

      return Container(
        width: width,
        height: height,
        alignment: containerAlign,
        padding: const EdgeInsets.all(3.0),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: mainAlign,
            crossAxisAlignment: crossAlign,
            children: [
              Icon(
                _getWidgetDisplayIcon(wType, settings),
                color: Colors.tealAccent,
                size: 26,
              ),
              const SizedBox(height: 2),
              Text(
                _getWidgetDisplayName(wType, settings),
                style: const TextStyle(color: Colors.white, fontSize: 10),
                textAlign: (hw?.alignH == 1)
                    ? TextAlign.left
                    : (hw?.alignH == 2)
                        ? TextAlign.right
                        : TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
      );
    }

    return FittedBox(
      fit: BoxFit.scaleDown,
      child: Padding(
        padding: const EdgeInsets.all(4.0),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              _getWidgetDisplayIcon(wType, settings),
              color: const Color(0xFF00FFD0),
              size: 28,
            ),
            const SizedBox(height: 4),
            Text(
              _getWidgetDisplayName(wType, settings),
              style: const TextStyle(color: Colors.white, fontSize: 10),
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      ),
    );
  }
  /// FASE 25.2: Controller D-Pad 4 Frecce Direzionali per posizionamento fine dei widget
  Widget _buildDirectionalController(SettingsManager settings) {
    final int activePacked = _placingWidgetType ?? (_selectedSlotIndex != null ? _localLayout[_currentPageIndex][_selectedSlotIndex!] : 0);
    final int activeType = activePacked & 0xFF;
    final String widgetName = _getWidgetDisplayName(activeType, settings);
    final (spanCols, spanRows) = _getWidgetSpan(activePacked, settings);
    final int curIdx = _selectedSlotIndex ?? 0;
    final int curRow = curIdx ~/ 3;
    final int curCol = curIdx % 3;

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF1E2228),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFF00FFD0).withOpacity(0.4), width: 1.5),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF00FFD0).withOpacity(0.1),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Header: Nome widget e coordinate attuali
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Row(
                  children: [
                    Icon(
                      _placingWidgetType != null ? Icons.control_camera : Icons.open_with,
                      size: 18,
                      color: const Color(0xFF00FFD0),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        _placingWidgetType != null ? 'Posiziona: $widgetName' : 'Sposta: $widgetName',
                        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: Colors.white),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: Colors.white.withOpacity(0.08),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  '${spanCols}x$spanRows • R${curRow + 1}:C${curCol + 1}',
                  style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: Color(0xFF00FFD0)),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),

          // D-Pad Cross 4 Frecce Direzionali
          Column(
            children: [
              // Freccia SU
              IconButton(
                icon: const Icon(Icons.keyboard_arrow_up, size: 28),
                color: curRow > 0 ? const Color(0xFF00FFD0) : Colors.grey.withOpacity(0.3),
                style: IconButton.styleFrom(
                  backgroundColor: curRow > 0 ? Colors.white.withOpacity(0.08) : Colors.transparent,
                  padding: const EdgeInsets.all(4),
                ),
                onPressed: curRow > 0 ? () => _moveSelected(0, -1, settings) : null,
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  // Freccia SINISTRA
                  IconButton(
                    icon: const Icon(Icons.keyboard_arrow_left, size: 28),
                    color: curCol > 0 ? const Color(0xFF00FFD0) : Colors.grey.withOpacity(0.3),
                    style: IconButton.styleFrom(
                      backgroundColor: curCol > 0 ? Colors.white.withOpacity(0.08) : Colors.transparent,
                      padding: const EdgeInsets.all(4),
                    ),
                    onPressed: curCol > 0 ? () => _moveSelected(-1, 0, settings) : null,
                  ),
                  const SizedBox(width: 8),
                  // Indicatore centrale slot
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                      color: Colors.black.withOpacity(0.4),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Colors.white12),
                    ),
                    child: Text(
                      'Slot ${curIdx + 1}',
                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.white70),
                    ),
                  ),
                  const SizedBox(width: 8),
                  // Freccia DESTRA
                  IconButton(
                    icon: const Icon(Icons.keyboard_arrow_right, size: 28),
                    color: (curCol + spanCols - 1) < 2 ? const Color(0xFF00FFD0) : Colors.grey.withOpacity(0.3),
                    style: IconButton.styleFrom(
                      backgroundColor: (curCol + spanCols - 1) < 2 ? Colors.white.withOpacity(0.08) : Colors.transparent,
                      padding: const EdgeInsets.all(4),
                    ),
                    onPressed: (curCol + spanCols - 1) < 2 ? () => _moveSelected(1, 0, settings) : null,
                  ),
                ],
              ),
              // Freccia GIÙ
              IconButton(
                icon: const Icon(Icons.keyboard_arrow_down, size: 28),
                color: (curRow + spanRows - 1) < 2 ? const Color(0xFF00FFD0) : Colors.grey.withOpacity(0.3),
                style: IconButton.styleFrom(
                  backgroundColor: (curRow + spanRows - 1) < 2 ? Colors.white.withOpacity(0.08) : Colors.transparent,
                  padding: const EdgeInsets.all(4),
                ),
                onPressed: (curRow + spanRows - 1) < 2 ? () => _moveSelected(0, 1, settings) : null,
              ),
            ],
          ),

          const SizedBox(height: 6),

          // Pulsanti Azione (Conferma o Annulla)
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  icon: const Icon(Icons.check_circle_outline, size: 18),
                  label: Text(_placingWidgetType != null ? 'Conferma Posizione' : 'Sposta Qui'),
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFF00897B),
                    foregroundColor: Colors.white,
                  ),
                  onPressed: () {
                    final targetSlot = _selectedSlotIndex ?? 0;
                    if (_placingWidgetType != null) {
                      _onGridTap(targetSlot);
                    } else {
                      setState(() {
                        _atomicClearWidgetAt(curIdx);
                        _placingWidgetType = activeType;
                        _onGridTap(targetSlot);
                      });
                    }
                  },
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                child: const Text('Annulla'),
                onPressed: () {
                  setState(() {
                    _placingWidgetType = null;
                    _selectedSlotIndex = null;
                  });
                },
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// FASE 21 & 25.3: Painter personalizzato per il quadrante analogico 1x2 rettangolare perimetrale
class _AnalogClockPreviewPainter extends CustomPainter {
  final Color themeLine;
  final Color themeText;

  _AnalogClockPreviewPainter({
    this.themeLine = const Color(0xFF00FFD0),
    this.themeText = Colors.white,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final cx = size.width / 2;
    final cy = size.height / 2;
    final halfW = size.width / 2;
    final halfH = size.height / 2;
    if (halfW < 8 || halfH < 8) return;

    final paintLine = Paint()
      ..color = themeLine
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.3;

    final paintText = Paint()
      ..color = themeText
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8;

    // FASE 25.3: Nessun cerchio interno circolare! Usiamo direttamente
    // i bordi del blocco con gli indici perimetrali
    const inset = 4.0; // Distanza dai bordi del blocco

    // 12 indici orari (ticks) calcolati lungo il perimetro del rettangolo
    for (int a = 0; a < 12; a++) {
      final ang = a * (2 * math.pi / 12) - (math.pi / 2);
      final c = math.cos(ang);
      final s = math.sin(ang);
      final isMajor = (a % 3 == 0); // 12, 3, 6, 9

      // Calcolo intersezione del raggio angolare con il perimetro rettangolare
      final scaleX = c.abs() > 0.0001 ? (halfW - inset) / c.abs() : 999999.0;
      final scaleY = s.abs() > 0.0001 ? (halfH - inset) / s.abs() : 999999.0;
      final tOuter = math.min(scaleX, scaleY);
      final tickLen = isMajor ? 7.0 : 4.0;
      final tInner = math.max(0.0, tOuter - tickLen);

      final x0 = cx + c * tInner;
      final y0 = cy + s * tInner;
      final x1 = cx + c * tOuter;
      final y1 = cy + s * tOuter;

      final p = isMajor ? (paintText..strokeWidth = 2.0) : (paintLine..strokeWidth = 1.2);
      canvas.drawLine(Offset(x0, y0), Offset(x1, y1), p);
    }

    // Lancette (orario live locale)
    final now = DateTime.now();
    final hourAng = ((now.hour % 12) + now.minute / 60.0 + now.second / 3600.0) * (2 * math.pi / 12) - (math.pi / 2);
    final minAng = (now.minute + now.second / 60.0) * (2 * math.pi / 60) - (math.pi / 2);
    final secAng = now.second * (2 * math.pi / 60) - (math.pi / 2);

    final minDim = math.min(halfW, halfH);

    // Lancetta ore
    final hLen = minDim * 0.52;
    canvas.drawLine(
      Offset(cx, cy),
      Offset(cx + math.cos(hourAng) * hLen, cy + math.sin(hourAng) * hLen),
      Paint()..color = themeText..strokeWidth = 2.8..strokeCap = StrokeCap.round,
    );

    // Lancetta minuti
    final mLen = minDim * 0.80;
    canvas.drawLine(
      Offset(cx, cy),
      Offset(cx + math.cos(minAng) * mLen, cy + math.sin(minAng) * mLen),
      Paint()..color = themeText..strokeWidth = 1.8..strokeCap = StrokeCap.round,
    );

    // Lancetta secondi
    final sLen = minDim * 0.88;
    final tLen = minDim * 0.18;
    final secPaint = Paint()..color = const Color(0xFFFF5722)..strokeWidth = 1.4;
    canvas.drawLine(
      Offset(cx - math.cos(secAng) * tLen, cy - math.sin(secAng) * tLen),
      Offset(cx + math.cos(secAng) * sLen, cy + math.sin(secAng) * sLen),
      secPaint,
    );

    // Perno centrale
    canvas.drawCircle(Offset(cx, cy), 2.8, Paint()..color = themeText..style = PaintingStyle.fill);
    canvas.drawCircle(Offset(cx, cy), 1.4, Paint()..color = const Color(0xFFFF5722)..style = PaintingStyle.fill);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => true;
}
