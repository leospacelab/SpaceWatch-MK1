import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'settings_manager.dart';
import 'ble_manager.dart';
import 'ha_service_executor.dart';
import 'ha_models.dart';
import 'scrolling_text.dart';
import 'notification_listener_manager.dart';

class HaScreen extends StatefulWidget {
  const HaScreen({super.key});

  @override
  State<HaScreen> createState() => _HaScreenState();
}

class _HaScreenState extends State<HaScreen> {
  final TextEditingController _urlController = TextEditingController();
  final TextEditingController _tokenController = TextEditingController();

  bool _isObscureToken = true;
  bool _isTestingConnection = false;
  bool _isLoadingDevices = false;
  bool? _connectionSuccess;
  String? _connectionMessage;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final settings = Provider.of<SettingsManager>(context, listen: false);
      _urlController.text = settings.haUrl;
      _tokenController.text = settings.haToken;
    });
  }

  @override
  void dispose() {
    _urlController.dispose();
    _tokenController.dispose();
    super.dispose();
  }

  Future<void> _pasteToToken() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (data != null && data.text != null && data.text!.isNotEmpty) {
      setState(() {
        _tokenController.text = data.text!.trim();
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Token incollato dagli appunti!'),
            duration: Duration(seconds: 1),
          ),
        );
      }
    }
  }

  Future<void> _pasteToUrl() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (data != null && data.text != null && data.text!.isNotEmpty) {
      setState(() {
        _urlController.text = data.text!.trim();
      });
    }
  }

  Future<void> _saveConfig() async {
    final settings = Provider.of<SettingsManager>(context, listen: false);
    await settings.setHaConfig(
      url: _urlController.text,
      token: _tokenController.text,
    );
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Configurazione salvata con successo!'),
          duration: Duration(seconds: 1),
        ),
      );
    }
  }

  Future<void> _testConnection() async {
    final url = _urlController.text.trim();
    final token = _tokenController.text.trim();

    if (url.isEmpty || token.isEmpty) {
      setState(() {
        _connectionSuccess = false;
        _connectionMessage = 'Inserisci sia l\'URL che il Token prima del test.';
      });
      return;
    }

    setState(() {
      _isTestingConnection = true;
      _connectionSuccess = null;
      _connectionMessage = null;
    });

    // Salva automaticamente prima di testare
    final settings = Provider.of<SettingsManager>(context, listen: false);
    await settings.setHaConfig(url: url, token: token);

    final ok = await HaServiceExecutor.testConnection(
      baseUrl: url,
      token: token,
    );

    final isTailscale = url.contains('100.') ||
        url.toLowerCase().contains('tailscale') ||
        url.toLowerCase().contains('ts.net');

    if (mounted) {
      setState(() {
        _isTestingConnection = false;
        _connectionSuccess = ok;
        if (ok) {
          _connectionMessage = 'Connesso con successo a Home Assistant! ✅';
        } else if (isTailscale) {
          _connectionMessage = '⚠️ Home Assistant non risponde su Tailscale ($url). La VPN è attiva?';
        } else {
          _connectionMessage = 'Connessione fallita. Verifica Tailscale, URL o Token. ❌';
        }
      });

      // Se la connessione fallisce su endpoint Tailscale e l'utente ha abilitato l'avvio automatico, apri Tailscale
      if (!ok && isTailscale && settings.autoOpenTailscale) {
        NotificationListenerManager.openTailscale();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Consumer<SettingsManager>(
      builder: (context, settings, _) {
        return SingleChildScrollView(
          padding: const EdgeInsets.all(16.0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildConnectionCard(settings),
              const SizedBox(height: 16),
              _build3dPrintersCard(settings),
              const SizedBox(height: 16),
              _buildWidgetsCard(settings),
            ],
          ),
        );
      },
    );
  }

  /// 3.1 Sezione Configurazione & Connessione Home Assistant (con Tailscale Helper - FASE 23.3)
  Widget _buildConnectionCard(SettingsManager settings) {
    final currentUrl = _urlController.text.trim();
    final isTailscale = currentUrl.contains('100.') ||
        currentUrl.toLowerCase().contains('tailscale') ||
        currentUrl.toLowerCase().contains('ts.net');
    return Card(
      elevation: 3,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: Colors.blueAccent.withOpacity(0.2),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Icon(Icons.home_outlined, color: Colors.blueAccent),
                ),
                const SizedBox(width: 12),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Connessione Home Assistant',
                        style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                      ),
                      Text(
                        'CasaOS / Tailscale VPN Mesh',
                        style: TextStyle(fontSize: 12, color: Colors.grey),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const Divider(height: 24),

            // Campo URL
            TextField(
              controller: _urlController,
              decoration: InputDecoration(
                labelText: 'URL Home Assistant',
                hintText: 'es. http://100.x.y.z:8123',
                prefixIcon: const Icon(Icons.link),
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  icon: const Icon(Icons.paste, size: 20),
                  tooltip: 'Incolla URL',
                  onPressed: _pasteToUrl,
                ),
              ),
              keyboardType: TextInputType.url,
            ),
            const SizedBox(height: 12),

            // Campo Long-Lived Token
            TextField(
              controller: _tokenController,
              obscureText: _isObscureToken,
              decoration: InputDecoration(
                labelText: 'Long-Lived Access Token',
                hintText: 'Incolla qui il tuo token',
                prefixIcon: const Icon(Icons.key),
                border: const OutlineInputBorder(),
                suffixIcon: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      icon: Icon(
                        _isObscureToken ? Icons.visibility_off : Icons.visibility,
                        size: 20,
                      ),
                      tooltip: _isObscureToken ? 'Mostra' : 'Nascondi',
                      onPressed: () {
                        setState(() {
                          _isObscureToken = !_isObscureToken;
                        });
                      },
                    ),
                    IconButton(
                      icon: const Icon(Icons.paste, size: 20),
                      tooltip: 'Incolla Token',
                      onPressed: _pasteToToken,
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),

            // Banner esito test connessione (con diagnostica Tailscale - FASE 23.3)
            if (_connectionMessage != null) ...[
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: _connectionSuccess == true
                      ? Colors.green.withOpacity(0.2)
                      : (isTailscale ? Colors.orange.withOpacity(0.2) : Colors.red.withOpacity(0.2)),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: _connectionSuccess == true
                        ? Colors.green
                        : (isTailscale ? Colors.orange : Colors.red),
                    width: 1,
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Icon(
                          _connectionSuccess == true
                              ? Icons.check_circle
                              : (isTailscale ? Icons.warning_amber_rounded : Icons.error_outline),
                          color: _connectionSuccess == true
                              ? Colors.green
                              : (isTailscale ? Colors.orange : Colors.red),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _connectionMessage!,
                            style: TextStyle(
                              color: _connectionSuccess == true
                                  ? Colors.greenAccent
                                  : (isTailscale ? Colors.orangeAccent : Colors.redAccent),
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (_connectionSuccess == false && isTailscale) ...[
                      const SizedBox(height: 10),
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.blueAccent.shade700,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        ),
                        icon: const Icon(Icons.vpn_lock, size: 18),
                        label: const Text('🚀 Apri Tailscale'),
                        onPressed: () async {
                          final launched = await NotificationListenerManager.openTailscale();
                          if (!launched && mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('Reindirizzamento all\'app Tailscale...')),
                            );
                          }
                        },
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 16),
            ],

            // Pulsanti Azione (Salva e Test Connessione)
            Row(
              children: [
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  ),
                  icon: const Icon(Icons.save_outlined, size: 20),
                  label: const Text('Salva'),
                  onPressed: _saveConfig,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.blueAccent,
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                    ),
                    icon: _isTestingConnection
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.wifi_tethering, size: 20),
                    label: Text(
                      _isTestingConnection ? 'Verifica...' : 'Test Connessione',
                      overflow: TextOverflow.ellipsis,
                    ),
                    onPressed: _isTestingConnection ? null : _testConnection,
                  ),
                ),
              ],
            ),

            const SizedBox(height: 12),
            const Divider(),
            // Opzione Avvio Automatico Tailscale (FASE 23.3)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Avvio Automatico Tailscale', style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold)),
              subtitle: const Text('Se Home Assistant non risponde su Tailscale, avvia automaticamente l\'app VPN.', style: TextStyle(fontSize: 12)),
              value: settings.autoOpenTailscale,
              onChanged: (bool val) => settings.setAutoOpenTailscale(val),
            ),
          ],
        ),
      ),
    );
  }

  /// FASE 19.1: Sezione Dedicata "Stampanti 3D" nella Scheda Domotica
  Widget _build3dPrintersCard(SettingsManager settings) {
    final printers = settings.printers;
    final selectedId = settings.selectedPrinterId;

    return Card(
      elevation: 3,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: const Color(0x3300FFD0),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: const Icon(Icons.view_in_ar, color: Color(0xFF00FFD0)),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Stampanti 3D',
                              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                            ),
                            ScrollingText(
                              printers.isEmpty
                                  ? 'Nessuna stampante rilevata'
                                  : '${printers.length} rilevate • ${settings.activePrinter?.name ?? ''}',
                              style: const TextStyle(fontSize: 12, color: Colors.grey),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                IconButton(
                  icon: settings.isFetchingPrinters
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2, color: Colors.teal),
                        )
                      : const Icon(Icons.refresh, color: Colors.teal),
                  tooltip: 'Aggiorna stampanti da HA',
                  onPressed: settings.isFetchingPrinters
                      ? null
                      : () => settings.fetchPrinters(),
                ),
              ],
            ),
            const Divider(height: 24),

            if (settings.isFetchingPrinters && printers.isEmpty)
              const Center(
                child: Padding(
                  padding: EdgeInsets.symmetric(vertical: 24.0),
                  child: CircularProgressIndicator(),
                ),
              )
            else if (printers.isEmpty)
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: Colors.white.withOpacity(0.04),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.white12),
                ),
                child: Column(
                  children: [
                    const Icon(Icons.precision_manufacturing_outlined, size: 40, color: Colors.grey),
                    const SizedBox(height: 8),
                    const Text(
                      'Nessuna stampante 3D trovata in Home Assistant',
                      style: TextStyle(fontWeight: FontWeight.bold),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 4),
                    const Text(
                      'Supportate: Bambu Lab (ha-bambulab), Elegoo (SDCP), Moonraker/Klipper, OctoPrint, PrusaLink.',
                      style: TextStyle(fontSize: 12, color: Colors.grey),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      alignment: WrapAlignment.center,
                      children: [
                        OutlinedButton.icon(
                          onPressed: () => settings.fetchPrinters(),
                          icon: const Icon(Icons.sync, size: 18),
                          label: const Text('Cerca Dispositivi'),
                        ),
                        OutlinedButton.icon(
                          onPressed: () => _showUniversalPrinterSearchDialog(context, settings),
                          icon: const Icon(Icons.add_link, size: 18, color: const Color(0xFF00FFD0)),
                          label: const Text('Associa Entità'),
                          style: OutlinedButton.styleFrom(foregroundColor: const Color(0xFF00FFD0)),
                        ),
                        OutlinedButton.icon(
                          onPressed: () => _show3dPrinterDiagnosticsDialog(context, settings),
                          icon: const Icon(Icons.bug_report, size: 18, color: Colors.amberAccent),
                          label: const Text('Diagnostica HA'),
                          style: OutlinedButton.styleFrom(foregroundColor: Colors.amberAccent),
                        ),
                      ],
                    ),
                  ],
                ),
              )
            else ...[
              // FASE 32.5 & 33.1: Barra associazione rapida e prefissi custom (reattiva senza overflow)
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => _showUniversalPrinterSearchDialog(context, settings),
                      icon: const Icon(Icons.add_link, size: 16, color: Color(0xFF00FFD0)),
                      label: const FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text('Associa Stampante / Cerca', style: TextStyle(fontSize: 12)),
                      ),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: const Color(0xFF00FFD0),
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => _show3dPrinterDiagnosticsDialog(context, settings),
                      icon: const Icon(Icons.bug_report, size: 16, color: Colors.amberAccent),
                      label: const FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text('Diagnostica', style: TextStyle(fontSize: 12)),
                      ),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.amberAccent,
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                      ),
                    ),
                  ),
                ],
              ),
              if (settings.customPrinterPrefixes.isNotEmpty) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: settings.customPrinterPrefixes.map((pfx) {
                    return Chip(
                      label: Text(pfx, style: const TextStyle(fontSize: 11)),
                      backgroundColor: Colors.teal.withOpacity(0.15),
                      deleteIconColor: Colors.tealAccent,
                      onDeleted: () => settings.removeCustomPrinterPrefix(pfx),
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      visualDensity: VisualDensity.compact,
                    );
                  }).toList(),
                ),
              ],
              const SizedBox(height: 10),
              ...printers.map((printer) => _buildSinglePrinterCard(printer, settings, selectedId == printer.id)),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildSinglePrinterCard(HaPrinter printer, SettingsManager settings, bool isSelected) {
    Color brandColor = Colors.teal;
    if (printer.brand == 'Bambu Lab') brandColor = const Color(0xFF008060);
    if (printer.brand == 'Elegoo') brandColor = const Color(0xFF0066CC);
    if (printer.brand.contains('Moonraker') || printer.brand.contains('Klipper')) brandColor = const Color(0xFFD32F2F);

    Color statusColor = Colors.grey;
    if (printer.isPrinting) statusColor = Colors.greenAccent;
    if (printer.isPaused) statusColor = Colors.amberAccent;
    if (printer.statusCode == 4) statusColor = Colors.redAccent;

    String etaFormatted = '';
    if (printer.remainingMinutes >= 60) {
      final hours = printer.remainingMinutes ~/ 60;
      final mins = printer.remainingMinutes % 60;
      etaFormatted = '${hours}h ${mins.toString().padLeft(2, '0')}m';
    } else {
      etaFormatted = '${printer.remainingMinutes} min';
    }

    String etaText = '';
    if (printer.isPrinting) {
      if ((printer.remainingMinutes <= 5 && (printer.progress < 5 || printer.currentLayer == 0)) || printer.remainingMinutes <= 0) {
        etaText = 'In avvio...';
      } else {
        etaText = 'ETA: $etaFormatted';
      }
    } else if (printer.isPaused) {
      etaText = 'In Pausa';
    }

    // Costruzione URL proxy immagine con token per autenticazione sicura
    String? fullCoverUrl;
    if (printer.coverImageUrl != null && settings.haUrl.isNotEmpty) {
      fullCoverUrl = printer.coverImageUrl!.startsWith('http')
          ? printer.coverImageUrl!
          : '${settings.haUrl}${printer.coverImageUrl!.startsWith('/') ? '' : '/'}${printer.coverImageUrl!}';
      if (!fullCoverUrl.contains('token=') && settings.haToken.isNotEmpty) {
        fullCoverUrl += '${fullCoverUrl.contains('?') ? '&' : '?'}token=${settings.haToken}';
      }
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isSelected ? brandColor.withOpacity(0.12) : Colors.white.withOpacity(0.04),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isSelected ? brandColor : Colors.white12,
          width: isSelected ? 1.5 : 1.0,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Header stampante: Brand + Nome + Stato Live Chip
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: brandColor.withOpacity(0.2),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: brandColor, width: 0.8),
                ),
                child: Text(
                  printer.brand,
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.bold,
                    color: brandColor,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: ScrollingText(
                  printer.name,
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: statusColor.withOpacity(0.2),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: statusColor, width: 0.8),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CircleAvatar(radius: 3, backgroundColor: statusColor),
                    const SizedBox(width: 4),
                    Text(
                      printer.state.toUpperCase(),
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                        color: statusColor,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // Centro: Immagine Cover / Thumbnail + Dati Telemetria Live
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              // Thumbnail Box
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: Container(
                  width: 68,
                  height: 68,
                  decoration: BoxDecoration(
                    color: const Color(0xFF141414),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: printer.isPrinting ? const Color(0x4400FFD0) : Colors.white12,
                      width: 1.5,
                    ),
                  ),
                  child: (fullCoverUrl != null && fullCoverUrl.isNotEmpty)
                      ? Image.network(
                          fullCoverUrl,
                          headers: {'Authorization': 'Bearer ${settings.haToken}'},
                          fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) => _buildThumbnailPlaceholder(printer),
                        )
                      : _buildThumbnailPlaceholder(printer),
                ),
              ),
              const SizedBox(width: 12),

              // Barra progresso, Layer, Temperature, ETA
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Riga Nome Modello
                    Row(
                      children: [
                        const Icon(Icons.inventory_2_outlined, size: 13, color: Color(0xFF00FFD0)),
                        const SizedBox(width: 5),
                        Expanded(
                          child: Text(
                            printer.subtaskName.isNotEmpty ? printer.subtaskName : 'Nessun file selezionato',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 12.5,
                              color: printer.subtaskName.isNotEmpty ? Colors.white : Colors.grey,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 5),

                    // Riga Progresso + ETA (Nessun overflow grazie a Flexible)
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Flexible(
                          child: Text(
                            'Avanzamento: ${printer.progress}%',
                            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (etaText.isNotEmpty) ...[
                          const SizedBox(width: 6),
                          Text(
                            etaText,
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                              color: (printer.isPrinting && printer.remainingMinutes <= 1 && printer.progress < 5)
                                  ? Colors.orangeAccent
                                  : Colors.cyanAccent,
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 4),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        value: printer.progress / 100.0,
                        minHeight: 6,
                        backgroundColor: Colors.white10,
                        valueColor: AlwaysStoppedAnimation<Color>(
                          printer.isPrinting ? Colors.greenAccent : brandColor,
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),

                    // Griglia temperature e layer
                    Wrap(
                      spacing: 12,
                      runSpacing: 4,
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.heat_pump_outlined, size: 14, color: Colors.orangeAccent),
                            const SizedBox(width: 3),
                            Text(
                              'Ugello: ${printer.nozzleTemp.round()}°C',
                              style: const TextStyle(fontSize: 11),
                            ),
                          ],
                        ),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.table_restaurant_outlined, size: 14, color: Colors.blueAccent),
                            const SizedBox(width: 3),
                            Text(
                              'Piatto: ${printer.bedTemp.round()}°C',
                              style: const TextStyle(fontSize: 11),
                            ),
                          ],
                        ),
                        if (printer.totalLayers > 0)
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.layers_outlined, size: 14, color: Colors.purpleAccent),
                              const SizedBox(width: 3),
                              Text(
                                'Layer: ${printer.currentLayer}/${printer.totalLayers}',
                                style: const TextStyle(fontSize: 11),
                              ),
                            ],
                          ),
                        if (printer.chamberTemp > 0)
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.meeting_room_outlined, size: 14, color: Colors.amberAccent),
                              const SizedBox(width: 3),
                              Text(
                                'Camera: ${printer.chamberTemp.round()}°C',
                                style: const TextStyle(fontSize: 11),
                              ),
                            ],
                          ),
                        if (printer.amsTemp > 0)
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.thermostat_outlined, size: 14, color: Colors.lightGreenAccent),
                              const SizedBox(width: 3),
                              Text(
                                'AMS Temp: ${printer.amsTemp.round()}°C',
                                style: const TextStyle(fontSize: 11),
                              ),
                            ],
                          ),
                        if (printer.amsHumidity > 0)
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                printer.amsHumidity > 40 ? Icons.water_drop : Icons.check_circle_outline,
                                size: 14,
                                color: printer.amsHumidity > 40 ? Colors.redAccent : Colors.greenAccent,
                              ),
                              const SizedBox(width: 3),
                              Text(
                                'AMS Umidità: ${printer.amsHumidity.round()}%',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: printer.amsHumidity > 40 ? Colors.redAccent : Colors.white70,
                                  fontWeight: printer.amsHumidity > 40 ? FontWeight.bold : FontWeight.normal,
                                ),
                              ),
                            ],
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // Comandi Rapidi (Pausa, Riprendi, Stop) + Imposta come Widget 3x3 Orologio
          Wrap(
            spacing: 6,
            runSpacing: 6,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (printer.isPrinting && printer.pauseEntityId != null)
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    visualDensity: VisualDensity.compact,
                  ),
                  icon: const Icon(Icons.pause, size: 16),
                  label: const Text('Pausa', style: TextStyle(fontSize: 12)),
                  onPressed: () => settings.pausePrinter(printer),
                ),
              if (printer.isPaused && printer.resumeEntityId != null)
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: Colors.green,
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    visualDensity: VisualDensity.compact,
                  ),
                  icon: const Icon(Icons.play_arrow, size: 16),
                  label: const Text('Riprendi', style: TextStyle(fontSize: 12)),
                  onPressed: () => settings.resumePrinter(printer),
                ),
              if (printer.isActive && printer.stopEntityId != null)
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.redAccent,
                    side: const BorderSide(color: Colors.redAccent, width: 0.8),
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    visualDensity: VisualDensity.compact,
                  ),
                  icon: const Icon(Icons.stop, size: 16),
                  label: const Text('Stop', style: TextStyle(fontSize: 12)),
                  onPressed: () => _confirmStopPrinter(printer, settings),
                ),
              // Tasto "Imposta come Widget 3x3 sull'Orologio"
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFF00FFD0),
                  foregroundColor: Colors.black,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  visualDensity: VisualDensity.compact,
                ),
                icon: const Icon(Icons.watch, size: 16),
                label: const Text(
                  'Imposta come Widget 3x3',
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
                ),
                onPressed: () => _assignPrinterToWatchPage(printer, settings),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildThumbnailPlaceholder(HaPrinter printer) {
    return Container(
      width: 68,
      height: 68,
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 5),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            printer.isPrinting ? const Color(0xFF102824) : const Color(0xFF1E2226),
            const Color(0xFF121416),
          ],
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
        ),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            printer.isPrinting ? Icons.view_in_ar : Icons.precision_manufacturing,
            size: 26,
            color: printer.isPrinting ? const Color(0xFF00FFD0) : Colors.grey,
          ),
          const SizedBox(height: 3),
          Text(
            printer.subtaskName.isNotEmpty
                ? printer.subtaskName
                : (printer.isPrinting ? 'In Stampa' : 'Standby'),
            style: const TextStyle(
              fontSize: 8.5,
              color: Colors.white70,
              fontWeight: FontWeight.bold,
              height: 1.1,
            ),
            maxLines: 2,
            textAlign: TextAlign.center,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }

  Future<void> _confirmStopPrinter(HaPrinter printer, SettingsManager settings) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: Colors.redAccent),
            SizedBox(width: 8),
            Text('Conferma Interruzione'),
          ],
        ),
        content: Text(
          'Sei sicuro di voler interrompere definitivamente la stampa su "${printer.name}"?\nQuesta operazione non può essere annullata.',
        ),
        actions: [
          TextButton(
            child: const Text('Annulla'),
            onPressed: () => Navigator.of(ctx).pop(false),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            child: const Text('Arresta Stampa'),
            onPressed: () => Navigator.of(ctx).pop(true),
          ),
        ],
      ),
    );

    if (ok == true) {
      await settings.stopPrinter(printer);
    }
  }

  Future<void> _assignPrinterToWatchPage(HaPrinter printer, SettingsManager settings) async {
    final ble = Provider.of<BleManager>(context, listen: false);
    final int totalPages = (ble.layoutPages.isNotEmpty ? ble.layoutPages.length : 5).clamp(1, ble.maxPages);

    // FASE 32.1: Scelta della variante di visualizzazione (LAN Mode vs Cloud Monitor)
    final chosenMode = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Modalità Schermo Intero 3D', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const CircleAvatar(
                backgroundColor: Color(0x3300FFD0),
                child: Icon(Icons.lan, color: Color(0xFF00FFD0)),
              ),
              title: Row(
                children: [
                  const Expanded(
                    child: Text(
                      'LAN Mode (con controlli)',
                      style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.help_outline, size: 18, color: Colors.amberAccent),
                    padding: const EdgeInsets.all(4),
                    constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
                    tooltip: 'Cos\'è la LAN Mode?',
                    onPressed: () => _showLanModeHelpDialog(context),
                  ),
                ],
              ),
              subtitle: const Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'LAN MODE RICHIESTA',
                    style: TextStyle(color: Colors.redAccent, fontWeight: FontWeight.bold, fontSize: 10.5, letterSpacing: 0.5),
                  ),
                  SizedBox(height: 2),
                  Text('Layout con anteprima, telemetria e tasti touch [ || PAUSA ] e [ X ARRESTA ]', style: TextStyle(fontSize: 11)),
                ],
              ),
              onTap: () => Navigator.of(ctx).pop(W_3D_PRINTER_FULL),
            ),
            const Divider(),
            ListTile(
              leading: const CircleAvatar(
                backgroundColor: Color(0x3376FF03),
                child: Icon(Icons.cloud_done, color: Color(0xFF76FF03)),
              ),
              title: const Text('Cloud Monitor (senza controlli)', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
              subtitle: const Text('Layout espanso a tutto schermo (Nozzle, Bed, Chamber, AMS Temp & Umidità) senza comandi remoti', style: TextStyle(fontSize: 11)),
              onTap: () => Navigator.of(ctx).pop(W_3D_PRINTER_CLOUD),
            ),
          ],
        ),
      ),
    );

    if (chosenMode == null || !mounted) return;

    // Selezione della pagina desiderata dell'orologio (1..totalPages)
    final int? selectedPage = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Seleziona Pagina Orologio'),
        content: SizedBox(
          width: double.maxFinite,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(ctx).size.height * 0.45,
            ),
            child: ListView(
              shrinkWrap: true,
              children: [
                Text(
                  'Assegna "${printer.name}" (${chosenMode == W_3D_PRINTER_CLOUD ? "Cloud Monitor" : "LAN Mode"}) a pieno schermo sulla pagina:',
                  style: const TextStyle(fontSize: 13),
                ),
                const SizedBox(height: 12),
                ...List.generate(totalPages, (index) {
                  return ListTile(
                    dense: true,
                    leading: CircleAvatar(
                      radius: 12,
                      backgroundColor: Colors.teal.withOpacity(0.2),
                      child: Text('${index + 1}', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.tealAccent)),
                    ),
                    title: Text('Pagina ${index + 1}'),
                    onTap: () => Navigator.of(ctx).pop(index),
                  );
                }),
              ],
            ),
          ),
        ),
      ),
    );

    if (selectedPage != null) {
      // 1. Imposta la stampante attiva per lo smartwatch
      await settings.setSelectedPrinter(printer.id);

      // 2. Prepara il layout con tutti i 9 blocchi occupati dal widget (blocco 0=chosenMode, blocchi 1..8=10 ghost)
      List<List<int>> currentLayout = ble.layoutPages.isNotEmpty
          ? List.from(ble.layoutPages.map((p) => List<int>.from(p)))
          : List.generate(totalPages, (_) => List.filled(9, 0));

      while (currentLayout.length <= selectedPage) {
        currentLayout.add(List.filled(9, 0));
      }

      currentLayout[selectedPage] = [chosenMode, 10, 10, 10, 10, 10, 10, 10, 10];
      ble.saveLayout(currentLayout, ble.homeGridPage);

      if (mounted) {
        final modeLabel = chosenMode == W_3D_PRINTER_CLOUD ? "Monitor Cloud" : "LAN Mode";
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Monitor "$modeLabel" assegnato alla Pagina ${selectedPage + 1} dell\'orologio!'),
            backgroundColor: Colors.teal,
          ),
        );
      }
    }
  }

  /// FASE 33.5: Pop-up esplicativo LAN Mode (Bambu Lab) con tasto OK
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

  /// FASE 32.5: Dialog di ricerca e associazione universale per qualsiasi stampante 3D
  void _showUniversalPrinterSearchDialog(BuildContext context, SettingsManager settings) {
    final searchCtrl = TextEditingController();
    List<Map<String, dynamic>> allEntities = [];
    List<Map<String, dynamic>> filtered = [];
    bool isLoading = true;

    showDialog(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (dialogCtx, setDialogState) {
            void loadEntities() async {
              try {
                final list = await HaServiceExecutor.fetchRawStates(
                  baseUrl: settings.haUrl,
                  token: settings.haToken,
                );
                final candidateEntities = list.where((e) {
                  final entityId = (e['entity_id'] as String? ?? '').toLowerCase();
                  final domain = entityId.split('.').first;
                  return domain == 'sensor' || domain == 'binary_sensor' || domain == 'print';
                }).toList();

                setDialogState(() {
                  allEntities = candidateEntities;
                  filtered = candidateEntities;
                  isLoading = false;
                });
              } catch (_) {
                setDialogState(() {
                  isLoading = false;
                });
              }
            }

            if (isLoading && allEntities.isEmpty) {
              loadEntities();
            }

            void filter(String query) {
              final q = query.trim().toLowerCase();
              setDialogState(() {
                if (q.isEmpty) {
                  filtered = allEntities;
                } else {
                  filtered = allEntities.where((e) {
                    final id = (e['entity_id'] as String? ?? '').toLowerCase();
                    final fn = ((e['attributes']?['friendly_name'] as String?) ?? '').toLowerCase();
                    return id.contains(q) || fn.contains(q);
                  }).toList();
                }
              });
            }

            return AlertDialog(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              title: Row(
                children: const [
                  Icon(Icons.precision_manufacturing, color: Color(0xFF00FFD0)),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Associazione Stampante 3D',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                    ),
                  ),
                ],
              ),
              content: SizedBox(
                width: double.maxFinite,
                height: 420,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      'Inserisci il prefisso dell\'entità Home Assistant (es. klipper, ender3, voron, p2s) oppure cercala nella lista:',
                      style: TextStyle(fontSize: 12, color: Colors.grey),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: searchCtrl,
                            decoration: InputDecoration(
                              hintText: 'Prefisso entità (es. klipper)...',
                              isDense: true,
                              prefixIcon: const Icon(Icons.search, size: 20),
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                            onChanged: filter,
                          ),
                        ),
                        const SizedBox(width: 8),
                        FilledButton(
                          style: FilledButton.styleFrom(
                            backgroundColor: const Color(0xFF00FFD0),
                            foregroundColor: Colors.black,
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                          ),
                          onPressed: () async {
                            final val = searchCtrl.text.trim();
                            if (val.isNotEmpty) {
                              await settings.addCustomPrinterPrefix(val);
                              if (ctx.mounted) Navigator.of(ctx).pop();
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text('Prefisso "$val" associato con successo!'),
                                    backgroundColor: Colors.teal,
                                  ),
                                );
                              }
                            }
                          },
                          child: const Text('Salva', style: TextStyle(fontWeight: FontWeight.bold)),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'Entità Rilevate in Home Assistant (tocca per selezionare):',
                      style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.white70),
                    ),
                    const SizedBox(height: 6),
                    Expanded(
                      child: isLoading
                          ? const Center(child: CircularProgressIndicator())
                          : filtered.isEmpty
                              ? const Center(
                                  child: Text('Nessuna entità corrispondente', style: TextStyle(fontSize: 12, color: Colors.grey)),
                                )
                              : ListView.separated(
                                  itemCount: filtered.length > 50 ? 50 : filtered.length,
                                  separatorBuilder: (_, __) => const Divider(height: 1),
                                  itemBuilder: (c, idx) {
                                    final e = filtered[idx];
                                    final entityId = e['entity_id'] as String? ?? '';
                                    final fn = e['attributes']?['friendly_name'] as String? ?? entityId;
                                    final state = e['state']?.toString() ?? '';

                                    return ListTile(
                                      dense: true,
                                      visualDensity: VisualDensity.compact,
                                      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                                      title: Text(fn, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold), maxLines: 1, overflow: TextOverflow.ellipsis),
                                      subtitle: Text(entityId, style: const TextStyle(fontSize: 10, color: Colors.grey), maxLines: 1, overflow: TextOverflow.ellipsis),
                                      trailing: Text(state, style: const TextStyle(fontSize: 10, color: Colors.tealAccent)),
                                      onTap: () {
                                        String pfx = entityId;
                                        if (pfx.contains('.')) {
                                          pfx = pfx.split('.')[1];
                                        }
                                        searchCtrl.text = pfx;
                                        filter(pfx);
                                      },
                                    );
                                  },
                                ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(ctx).pop(),
                  child: const Text('Chiudi'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  /// 3.2 Sezione "I Miei Widget Orologio" (Lista Pulita)
  Widget _buildWidgetsCard(SettingsManager settings) {
    final widgets = settings.haWidgets;

    return Card(
      elevation: 3,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: Colors.orangeAccent.withOpacity(0.2),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: const Icon(Icons.watch_outlined, color: Colors.orangeAccent),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'I Miei Widget Orologio',
                              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                              overflow: TextOverflow.ellipsis,
                            ),
                            Text(
                              '${widgets.length} su ${SettingsManager.maxHaSlots} slot configurati',
                              style: const TextStyle(fontSize: 12, color: Colors.grey),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: widgets.isEmpty ? Colors.grey.withOpacity(0.2) : Colors.green.withOpacity(0.2),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    '${widgets.length}/16',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 12,
                      color: widgets.isEmpty ? Colors.grey : Colors.greenAccent,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),

            // 3.3 Pulsante su Richiesta "Cerca Dispositivi da Home Assistant"
            FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: Colors.teal,
                padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
              icon: _isLoadingDevices
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : const Icon(Icons.sync),
              label: Text(
                _isLoadingDevices
                    ? 'Interrogazione Home Assistant...'
                    : '🔄 Cerca Dispositivi da Home Assistant',
                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
              ),
              onPressed: _isLoadingDevices ? null : () => _fetchAndShowDeviceSelector(settings),
            ),
            const Divider(height: 24),

            if (widgets.isEmpty) ...[
              Container(
                padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 16),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: Colors.white.withOpacity(0.03),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.white.withOpacity(0.08)),
                ),
                child: const Column(
                  children: [
                    Icon(Icons.widgets_outlined, size: 40, color: Colors.grey),
                    SizedBox(height: 10),
                    Text(
                      'Nessun widget domotico configurato',
                      style: TextStyle(fontWeight: FontWeight.bold, color: Colors.grey),
                    ),
                    SizedBox(height: 4),
                    Text(
                      'Tocca "Cerca Dispositivi da Home Assistant" per aggiungere solo le funzioni che vuoi sullo smartwatch.',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 12, color: Colors.grey),
                    ),
                  ],
                ),
              ),
            ] else ...[
              ListView.separated(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: widgets.length,
                separatorBuilder: (context, index) => const Divider(height: 8, color: Colors.white10),
                itemBuilder: (context, index) {
                  final item = widgets[index];
                  return ListTile(
                    contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                    leading: CircleAvatar(
                      backgroundColor: Colors.blueAccent.withOpacity(0.2),
                      child: Icon(_getIconData(item.iconId), color: Colors.blueAccent),
                    ),
                    title: Row(
                      children: [
                        Expanded(
                          child: ScrollingText(
                            item.label,
                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: Colors.white12,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            'Slot #${item.slotId}',
                            style: const TextStyle(fontSize: 10, color: Colors.grey),
                          ),
                        ),
                      ],
                    ),
                    subtitle: ScrollingText(
                      '${item.entityId} • ${item.service}',
                      style: const TextStyle(fontSize: 12, color: Colors.grey),
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        // Tasto Modifica
                        IconButton(
                          icon: const Icon(Icons.edit_outlined, size: 20),
                          tooltip: 'Modifica etichetta e icona',
                          onPressed: () => _showEditWidgetDialog(item, settings),
                        ),
                        // Tasto Rimuovi
                        IconButton(
                          icon: const Icon(Icons.delete_outline, color: Colors.redAccent, size: 20),
                          tooltip: 'Rimuovi widget',
                          onPressed: () => _confirmDeleteWidget(item, settings),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// Converte l'iconId del firmware in IconData Flutter
  IconData _getIconData(int iconId) {
    switch (iconId) {
      case HaIcons.light:
        return Icons.lightbulb_outline;
      case HaIcons.switchPlug:
        return Icons.power_outlined;
      case HaIcons.coverUp:
        return Icons.arrow_upward;
      case HaIcons.coverDown:
        return Icons.arrow_downward;
      case HaIcons.coverStop:
        return Icons.stop;
      case HaIcons.climate:
        return Icons.thermostat_outlined;
      case HaIcons.scene:
        return Icons.star_border;
      case HaIcons.lock:
        return Icons.lock_outline;
      case HaIcons.fan:
        return Icons.mode_fan_off_outlined;
      case HaIcons.brightness:
        return Icons.brightness_6_outlined;
      case HaIcons.inching:
        return Icons.touch_app;
      case HaIcons.colorWheel:
        return Icons.color_lens_outlined;
      default:
        return Icons.touch_app_outlined;
    }
  }

  /// Dialogo per modificare nome breve (max 10-12 char), iconId e dimensioni di uno slot
  Future<void> _showEditWidgetDialog(HaWatchWidget item, SettingsManager settings) async {
    final labelCtrl = TextEditingController(text: item.label);
    int selectedIconId = item.iconId;
    int selectedSpanCols = item.spanCols;
    int selectedSpanRows = item.spanRows;

    int selectedAlignH = item.alignH;
    int selectedAlignV = item.alignV;

    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text('Modifica Slot #${item.slotId}'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: labelCtrl,
                  maxLength: 12,
                  decoration: const InputDecoration(
                    labelText: 'Etichetta Smartwatch',
                    hintText: 'es. Salotto (max 12)',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                const Text(
                  'Dimensioni Blocco Smartwatch:',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    {'label': '1x1 Singolo', 'c': 1, 'r': 1},
                    {'label': '2x1 Orizzontale', 'c': 2, 'r': 1},
                    {'label': '1x2 Verticale', 'c': 1, 'r': 2},
                    {'label': '3x1 Riga Intera', 'c': 3, 'r': 1},
                  ].map((opt) {
                    final isSel = selectedSpanCols == opt['c'] && selectedSpanRows == opt['r'];
                    return ChoiceChip(
                      label: Text(opt['label'] as String),
                      selected: isSel,
                      onSelected: (selected) {
                        if (selected) {
                          setDialogState(() {
                            selectedSpanCols = opt['c'] as int;
                            selectedSpanRows = opt['r'] as int;
                          });
                        }
                      },
                    );
                  }).toList(),
                ),
                const SizedBox(height: 12),
                const Text(
                  'Allineamento Orizzontale:',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: ChoiceChip(
                        avatar: const Icon(Icons.format_align_left, size: 16),
                        label: const Text('Sinistra'),
                        selected: selectedAlignH == 1,
                        onSelected: (sel) {
                          if (sel) setDialogState(() => selectedAlignH = 1);
                        },
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: ChoiceChip(
                        avatar: const Icon(Icons.format_align_center, size: 16),
                        label: const Text('Centro'),
                        selected: selectedAlignH == 0,
                        onSelected: (sel) {
                          if (sel) setDialogState(() => selectedAlignH = 0);
                        },
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: ChoiceChip(
                        avatar: const Icon(Icons.format_align_right, size: 16),
                        label: const Text('Destra'),
                        selected: selectedAlignH == 2,
                        onSelected: (sel) {
                          if (sel) setDialogState(() => selectedAlignH = 2);
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                const Text(
                  'Allineamento Verticale:',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: ChoiceChip(
                        avatar: const Icon(Icons.vertical_align_top, size: 16),
                        label: const Text('In alto'),
                        selected: selectedAlignV == 1,
                        onSelected: (sel) {
                          if (sel) setDialogState(() => selectedAlignV = 1);
                        },
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: ChoiceChip(
                        avatar: const Icon(Icons.vertical_align_center, size: 16),
                        label: const Text('Centro'),
                        selected: selectedAlignV == 0,
                        onSelected: (sel) {
                          if (sel) setDialogState(() => selectedAlignV = 0);
                        },
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: ChoiceChip(
                        avatar: const Icon(Icons.vertical_align_bottom, size: 16),
                        label: const Text('In basso'),
                        selected: selectedAlignV == 2,
                        onSelected: (sel) {
                          if (sel) setDialogState(() => selectedAlignV = 2);
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                const Text(
                  'Icona Display Orologio:',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: HaIcons.names.entries.map((entry) {
                    final isSel = selectedIconId == entry.key;
                    return ChoiceChip(
                      avatar: Icon(_getIconData(entry.key), size: 18),
                      label: Text(entry.value),
                      selected: isSel,
                      onSelected: (selected) {
                        if (selected) {
                          setDialogState(() {
                            selectedIconId = entry.key;
                          });
                        }
                      },
                    );
                  }).toList(),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              child: const Text('Annulla'),
              onPressed: () => Navigator.pop(ctx),
            ),
            FilledButton(
              child: const Text('Salva Modifiche'),
              onPressed: () async {
                final newLabel = labelCtrl.text.trim().isEmpty ? item.label : labelCtrl.text.trim();
                final updated = item.copyWith(
                  label: newLabel,
                  iconId: selectedIconId,
                  spanCols: selectedSpanCols,
                  spanRows: selectedSpanRows,
                  alignH: selectedAlignH,
                  alignV: selectedAlignV,
                );
                await settings.upsertHaWidget(updated);

                // Sincronizza immediatamente il nome e l'icona con lo smartwatch via BLE
                final ble = Provider.of<BleManager>(context, listen: false);
                if (ble.connectionState == BleConnectionState.connected) {
                  await ble.sendHaSlotConfig(
                    slotId: updated.slotId,
                    label: updated.label,
                    iconId: updated.iconId,
                    spanCols: updated.spanCols,
                    spanRows: updated.spanRows,
                    alignH: updated.alignH,
                    alignV: updated.alignV,
                  );
                }

                if (context.mounted) Navigator.pop(ctx);
              },
            ),
          ],
        ),
      ),
    );
  }

  /// Dialogo di conferma eliminazione widget
  Future<void> _confirmDeleteWidget(HaWatchWidget item, SettingsManager settings) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Rimuovere Widget?'),
        content: Text('Vuoi liberare lo Slot #${item.slotId} ("${item.label}")?'),
        actions: [
          TextButton(
            child: const Text('Annulla'),
            onPressed: () => Navigator.pop(ctx, false),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
            child: const Text('Rimuovi'),
            onPressed: () => Navigator.pop(ctx, true),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      await settings.removeHaWidget(item.slotId);

      // Ripristina l'etichetta predefinita e icona sullo smartwatch via BLE
      final ble = Provider.of<BleManager>(context, listen: false);
      if (ble.connectionState == BleConnectionState.connected) {
        await ble.sendHaSlotConfig(
          slotId: item.slotId,
          label: 'HA ${item.slotId}',
          iconId: 1,
          spanCols: 1,
          spanRows: 1,
        );
      }

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Slot #${item.slotId} liberato con successo')),
        );
      }
    }
  }

  /// 3.3 Scarica lo stato in tempo reale da Home Assistant e apre il selettore mirato
  Future<void> _fetchAndShowDeviceSelector(SettingsManager settings) async {
    final url = settings.haUrl.trim();
    final token = settings.haToken.trim();

    if (url.isEmpty || token.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Configura e salva prima URL e Token!')),
      );
      return;
    }

    final nextSlot = settings.getNextAvailableSlot();
    if (nextSlot == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Tutti i 16 slot disponibili per lo smartwatch sono occupati! Liberane uno per aggiungerne altri.'),
        ),
      );
      return;
    }

    setState(() {
      _isLoadingDevices = true;
    });

    final devices = await HaServiceExecutor.fetchDevices(
      baseUrl: url,
      token: token,
    );

    if (!mounted) return;

    setState(() {
      _isLoadingDevices = false;
    });

    if (devices.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Nessun dispositivo domotico trovato o connessione non riuscita.'),
        ),
      );
      return;
    }

    _showDeviceSelectionDialog(devices, settings);
  }

  /// Mostra la finestra modale con barra di ricerca, filtri categoria ed espansione funzioni
  void _showDeviceSelectionDialog(List<HaDevice> allDevices, SettingsManager settings) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => _DeviceSelectorModal(
        devices: allDevices,
        settings: settings,
        onAddFunction: (device, fn) {
          Navigator.pop(ctx);
          _showConfirmAddWidgetDialog(device, fn, settings);
        },
      ),
    );
  }

  /// Dialogo di conferma per personalizzare il nome breve (max 12 caratteri) e l'icona prima dell'aggiunta
  Future<void> _showConfirmAddWidgetDialog(
    HaDevice device,
    HaFunction fn,
    SettingsManager settings,
  ) async {
    final nextSlot = settings.getNextAvailableSlot();
    if (nextSlot == null) return;

    // Suggerisci un nome breve (es. "Salotto", o prime 2 parole max 12 caratteri)
    String suggestedLabel = device.friendlyName;
    if (suggestedLabel.length > 12) {
      suggestedLabel = suggestedLabel.substring(0, 12).trim();
    }
    final labelCtrl = TextEditingController(text: suggestedLabel);
    int selectedIconId = fn.defaultIconId;
    int selectedSpanCols = 1;
    int selectedSpanRows = 1;

    int selectedAlignH = 0;
    int selectedAlignV = 0;

    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Row(
            children: [
              const Icon(Icons.add_to_photos_outlined, color: Colors.teal),
              const SizedBox(width: 8),
              Text('Aggiungi allo Slot #$nextSlot'),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '${device.friendlyName} • ${fn.label}',
                  style: const TextStyle(color: Colors.grey, fontSize: 13),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: labelCtrl,
                  maxLength: 12,
                  decoration: const InputDecoration(
                    labelText: 'Nome breve sullo Smartwatch',
                    hintText: 'es. Luce Sala (max 12)',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                const Text(
                  'Dimensioni Blocco Smartwatch:',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    {'label': '1x1 Singolo', 'c': 1, 'r': 1},
                    {'label': '2x1 Orizzontale', 'c': 2, 'r': 1},
                    {'label': '1x2 Verticale', 'c': 1, 'r': 2},
                    {'label': '3x1 Riga Intera', 'c': 3, 'r': 1},
                  ].map((opt) {
                    final isSel = selectedSpanCols == opt['c'] && selectedSpanRows == opt['r'];
                    return ChoiceChip(
                      label: Text(opt['label'] as String),
                      selected: isSel,
                      onSelected: (selected) {
                        if (selected) {
                          setDialogState(() {
                            selectedSpanCols = opt['c'] as int;
                            selectedSpanRows = opt['r'] as int;
                          });
                        }
                      },
                    );
                  }).toList(),
                ),
                const SizedBox(height: 12),
                const Text(
                  'Allineamento Orizzontale:',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: ChoiceChip(
                        avatar: const Icon(Icons.format_align_left, size: 16),
                        label: const Text('Sinistra'),
                        selected: selectedAlignH == 1,
                        onSelected: (sel) {
                          if (sel) setDialogState(() => selectedAlignH = 1);
                        },
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: ChoiceChip(
                        avatar: const Icon(Icons.format_align_center, size: 16),
                        label: const Text('Centro'),
                        selected: selectedAlignH == 0,
                        onSelected: (sel) {
                          if (sel) setDialogState(() => selectedAlignH = 0);
                        },
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: ChoiceChip(
                        avatar: const Icon(Icons.format_align_right, size: 16),
                        label: const Text('Destra'),
                        selected: selectedAlignH == 2,
                        onSelected: (sel) {
                          if (sel) setDialogState(() => selectedAlignH = 2);
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                const Text(
                  'Allineamento Verticale:',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: ChoiceChip(
                        avatar: const Icon(Icons.vertical_align_top, size: 16),
                        label: const Text('In alto'),
                        selected: selectedAlignV == 1,
                        onSelected: (sel) {
                          if (sel) setDialogState(() => selectedAlignV = 1);
                        },
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: ChoiceChip(
                        avatar: const Icon(Icons.vertical_align_center, size: 16),
                        label: const Text('Centro'),
                        selected: selectedAlignV == 0,
                        onSelected: (sel) {
                          if (sel) setDialogState(() => selectedAlignV = 0);
                        },
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: ChoiceChip(
                        avatar: const Icon(Icons.vertical_align_bottom, size: 16),
                        label: const Text('In basso'),
                        selected: selectedAlignV == 2,
                        onSelected: (sel) {
                          if (sel) setDialogState(() => selectedAlignV = 2);
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                const Text(
                  'Icona Display Orologio:',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: HaIcons.names.entries.map((entry) {
                    final isSel = selectedIconId == entry.key;
                    return ChoiceChip(
                      avatar: Icon(_getIconData(entry.key), size: 18),
                      label: Text(entry.value),
                      selected: isSel,
                      onSelected: (selected) {
                        if (selected) {
                          setDialogState(() {
                            selectedIconId = entry.key;
                          });
                        }
                      },
                    );
                  }).toList(),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              child: const Text('Annulla'),
              onPressed: () => Navigator.pop(ctx),
            ),
            FilledButton.icon(
              style: FilledButton.styleFrom(backgroundColor: Colors.teal),
              icon: const Icon(Icons.check),
              label: const Text('Aggiungi Widget'),
              onPressed: () async {
                final chosenLabel = labelCtrl.text.trim().isEmpty ? suggestedLabel : labelCtrl.text.trim();
                final newWidget = HaWatchWidget(
                  slotId: nextSlot,
                  label: chosenLabel,
                  iconId: selectedIconId,
                  entityId: device.entityId,
                  domain: device.domain,
                  service: fn.service,
                  serviceData: fn.serviceData,
                  spanCols: selectedSpanCols,
                  spanRows: selectedSpanRows,
                  alignH: selectedAlignH,
                  alignV: selectedAlignV,
                );

                await settings.upsertHaWidget(newWidget);

                // Sincronizza immediatamente il nome e l'icona con lo smartwatch via BLE
                final ble = Provider.of<BleManager>(context, listen: false);
                if (ble.connectionState == BleConnectionState.connected) {
                  await ble.sendHaSlotConfig(
                    slotId: newWidget.slotId,
                    label: newWidget.label,
                    iconId: newWidget.iconId,
                    spanCols: newWidget.spanCols,
                    spanRows: newWidget.spanRows,
                    alignH: newWidget.alignH,
                    alignV: newWidget.alignV,
                  );
                }

                if (context.mounted) {
                  Navigator.pop(ctx);
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text('Widget "$chosenLabel" aggiunto e sincronizzato sullo Slot #$nextSlot!'),
                      backgroundColor: Colors.green,
                    ),
                  );
                }
              },
            ),
          ],
        ),
      ),
    );
  }

  /// FASE 27.6: Dialog di diagnostica avanzata entità 3D su Home Assistant
  Future<void> _show3dPrinterDiagnosticsDialog(BuildContext context, SettingsManager settings) async {
    showDialog(
      context: context,
      builder: (ctx) {
        return FutureBuilder<List<Map<String, dynamic>>>(
          future: HaServiceExecutor.fetchRawStates(baseUrl: settings.haUrl, token: settings.haToken),
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting) {
              return const AlertDialog(
                backgroundColor: Color(0xFF1E1E1E),
                content: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CircularProgressIndicator(color: Colors.amberAccent),
                    SizedBox(height: 16),
                    Text('Interrogazione Home Assistant in corso...'),
                  ],
                ),
              );
            }

            final states = snapshot.data ?? [];
            final printerEntities = states.where((e) {
              final eId = (e['entity_id'] as String? ?? '').toLowerCase();
              final fn = ((e['attributes'] as Map<String, dynamic>?)?['friendly_name'] as String? ?? '').toLowerCase();
              return eId.contains('p2s') || eId.contains('bambu') || eId.contains('p1') || eId.contains('x1') ||
                     eId.contains('a1') || eId.contains('print') || eId.contains('stampa') || eId.contains('ugello') ||
                     eId.contains('piatto') || eId.contains('bed') || eId.contains('ams') || fn.contains('p2s') ||
                     fn.contains('bambu') || fn.contains('stampante');
            }).toList();

            return AlertDialog(
              backgroundColor: const Color(0xFF1E1E1E),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              title: Row(
                children: [
                  const Icon(Icons.bug_report, color: Colors.amberAccent),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Diagnostica 3D (${printerEntities.length} trovate)',
                      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                    ),
                  ),
                ],
              ),
              content: SizedBox(
                width: double.maxFinite,
                height: 400,
                child: printerEntities.isEmpty
                    ? const Center(
                        child: Text(
                          'Nessuna entità relativa a stampanti 3D rilevata su Home Assistant.\nVerifica token e URL.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: Colors.grey),
                        ),
                      )
                    : ListView.separated(
                        itemCount: printerEntities.length,
                        separatorBuilder: (_, __) => const Divider(height: 1, color: Colors.white12),
                        itemBuilder: (context, index) {
                          final item = printerEntities[index];
                          final id = item['entity_id'] ?? '';
                          final state = item['state'] ?? '';
                          final attrs = item['attributes'] as Map<String, dynamic>? ?? {};
                          final fn = attrs['friendly_name'] ?? '';

                          return ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: Text(id, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Color(0xFF00FFD0))),
                            subtitle: Text('Nome: $fn\nStato: $state', style: const TextStyle(fontSize: 11, color: Colors.white70)),
                            isThreeLine: true,
                          );
                        },
                      ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Chiudi'),
                ),
                FilledButton.icon(
                  onPressed: () {
                    Navigator.pop(ctx);
                    settings.fetchPrinters();
                  },
                  icon: const Icon(Icons.refresh, size: 16),
                  label: const Text('Ricarica Stampanti'),
                ),
              ],
            );
          },
        );
      },
    );
  }
}

/// Widget modale per selezionare e filtrare dispositivi e funzioni con ricerca e chip
class _DeviceSelectorModal extends StatefulWidget {
  final List<HaDevice> devices;
  final SettingsManager settings;
  final void Function(HaDevice device, HaFunction fn) onAddFunction;

  const _DeviceSelectorModal({
    required this.devices,
    required this.settings,
    required this.onAddFunction,
  });

  @override
  State<_DeviceSelectorModal> createState() => _DeviceSelectorModalState();
}

class _DeviceSelectorModalState extends State<_DeviceSelectorModal> {
  String _searchQuery = '';
  String _selectedCategory = 'all'; // 'all', 'light', 'switch', 'cover', 'climate', 'scene'

  @override
  Widget build(BuildContext context) {
    final filtered = widget.devices.where((d) {
      if (_selectedCategory != 'all' && d.domain != _selectedCategory) {
        if (_selectedCategory == 'scene' && (d.domain == 'scene' || d.domain == 'script')) {
          // raggruppa scene e script insieme
        } else if (_selectedCategory == 'access' &&
            (d.domain == 'lock' || d.domain == 'button' || d.domain == 'input_button')) {
          // raggruppa serrature, citofoni e pulsanti
        } else {
          return false;
        }
      }
      if (_searchQuery.isNotEmpty) {
        final query = _searchQuery.toLowerCase();
        final matchName = d.friendlyName.toLowerCase().contains(query);
        final matchEntity = d.entityId.toLowerCase().contains(query);
        return matchName || matchEntity;
      }
      return true;
    }).toList();

    return DraggableScrollableSheet(
      initialChildSize: 0.85,
      minChildSize: 0.5,
      maxChildSize: 0.95,
      expand: false,
      builder: (context, scrollController) {
        return Column(
          children: [
            // Handle bar
            Container(
              margin: const EdgeInsets.symmetric(vertical: 8),
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.grey.withOpacity(0.4),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 4.0),
              child: Row(
                children: [
                  const Icon(Icons.hub_outlined, color: Colors.teal),
                  const SizedBox(width: 8),
                  const Text(
                    'Scegli Dispositivo e Funzione',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                  const Spacer(),
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
            ),

            // Barra di ricerca
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 4.0),
              child: TextField(
                decoration: InputDecoration(
                  hintText: 'Cerca per nome o stanza (es. sala, luce)...',
                  prefixIcon: const Icon(Icons.search),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                ),
                onChanged: (val) {
                  setState(() {
                    _searchQuery = val.trim();
                  });
                },
              ),
            ),

            // Filtro Categorie
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 6.0),
              child: Row(
                children: [
                  _buildCategoryChip('all', 'Tutti (${widget.devices.length})', Icons.apps),
                  _buildCategoryChip('light', '💡 Luci', Icons.lightbulb_outline),
                  _buildCategoryChip('switch', '🔌 Prese', Icons.power_outlined),
                  _buildCategoryChip('cover', '🪟 Tapparelle', Icons.roller_shades_outlined),
                  _buildCategoryChip('climate', '🌡️ Clima', Icons.thermostat_outlined),
                  _buildCategoryChip('scene', '⭐ Scene', Icons.star_border),
                  _buildCategoryChip('access', '🚪 Porte/Pulsanti', Icons.door_front_door_outlined),
                ],
              ),
            ),
            const Divider(height: 1),

            // Lista dispositivi filtrati con ExpansionTile per le funzioni
            Expanded(
              child: filtered.isEmpty
                  ? const Center(
                      child: Text(
                        'Nessun dispositivo corrisponde ai filtri',
                        style: TextStyle(color: Colors.grey),
                      ),
                    )
                  : ListView.builder(
                      controller: scrollController,
                      itemCount: filtered.length,
                      itemBuilder: (context, index) {
                        final dev = filtered[index];
                        return ExpansionTile(
                          leading: CircleAvatar(
                            backgroundColor: Colors.teal.withOpacity(0.15),
                            child: Icon(_getDomainIcon(dev.domain), color: Colors.teal),
                          ),
                          title: Text(
                            dev.friendlyName,
                            style: const TextStyle(fontWeight: FontWeight.bold),
                          ),
                          subtitle: Text(
                            '${dev.entityId} • Stato: ${dev.state}',
                            style: const TextStyle(fontSize: 12, color: Colors.grey),
                          ),
                          children: [
                            Container(
                              color: Colors.white.withOpacity(0.02),
                              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text(
                                    'Funzioni attivabili (seleziona per aggiungere allo smartwatch):',
                                    style: TextStyle(fontSize: 12, color: Colors.grey),
                                  ),
                                  const SizedBox(height: 6),
                                  ...dev.availableFunctions.map((fn) {
                                    return ListTile(
                                      dense: true,
                                      contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                                      leading: const Icon(Icons.radio_button_unchecked, size: 18, color: Colors.teal),
                                      title: Text(
                                        fn.label,
                                        style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
                                      ),
                                      trailing: FilledButton.tonal(
                                        child: const Text('Seleziona'),
                                        onPressed: () => widget.onAddFunction(dev, fn),
                                      ),
                                    );
                                  }),
                                ],
                              ),
                            ),
                          ],
                        );
                      },
                    ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildCategoryChip(String catId, String label, IconData icon) {
    final isSelected = _selectedCategory == catId;
    return Padding(
      padding: const EdgeInsets.only(right: 8.0),
      child: FilterChip(
        label: Text(label),
        selected: isSelected,
        onSelected: (val) {
          setState(() {
            _selectedCategory = catId;
          });
        },
      ),
    );
  }

  IconData _getDomainIcon(String domain) {
    switch (domain) {
      case 'light': return Icons.lightbulb_outline;
      case 'switch': return Icons.power_outlined;
      case 'cover': return Icons.roller_shades_outlined;
      case 'climate': return Icons.thermostat_outlined;
      case 'scene':
      case 'script': return Icons.star_border;
      case 'lock': return Icons.lock_outline;
      case 'button':
      case 'input_button': return Icons.door_front_door_outlined;
      default: return Icons.devices_other;
    }
  }
}



