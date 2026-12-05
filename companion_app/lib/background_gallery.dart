import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:image_picker/image_picker.dart';
import 'package:image/image.dart' as img;
import 'package:flutter_colorpicker/flutter_colorpicker.dart';
import 'ble_manager.dart';
import 'settings_manager.dart';
import 'background_editor.dart';
import 'background_cache_manager.dart';
import 'scrolling_text.dart';

// Runs in isolate: convert RGB565 pixel list to PNG bytes
Uint8List _rgb565ToPng(List<int> pixels) {
  const w = 320, h = 170;
  if (pixels.isEmpty) return Uint8List(0);
  final image = img.Image(width: w, height: h);
  final total = pixels.length;
  for (int y = 0; y < h; y++) {
    for (int x = 0; x < w; x++) {
      int idx = y * w + x;
      if (idx >= total) break;
      int p = pixels[idx];
      int r = ((p >> 11) & 0x1F) * 255 ~/ 31;
      int g = ((p >> 5) & 0x3F) * 255 ~/ 63;
      int b = (p & 0x1F) * 255 ~/ 31;
      image.setPixelRgba(x, y, r, g, b, 255);
    }
  }
  return Uint8List.fromList(img.encodePng(image));
}

// Runs in isolate: convert 80x42 RGBA thumbnail to 320x170 PNG bytes (Fallback di emergenza)
Uint8List _thumbRgbaToPng320(Uint8List rgba) {
  const tw = 80, th = 42;
  if (rgba.length < tw * th * 4) return Uint8List(0);
  final thumbImg = img.Image.fromBytes(
    width: tw,
    height: th,
    bytes: rgba.buffer,
    order: img.ChannelOrder.rgba,
  );
  final upscaled = img.copyResize(
    thumbImg,
    width: 320,
    height: 170,
    interpolation: img.Interpolation.linear,
  );
  return Uint8List.fromList(img.encodePng(upscaled));
}

class BackgroundGallery extends StatefulWidget {
  const BackgroundGallery({super.key});

  @override
  State<BackgroundGallery> createState() => _BackgroundGalleryState();
}

class _BackgroundGalleryState extends State<BackgroundGallery> {
  bool _loadingThumbs = false;
  bool _editorOpen = false;
  int _currentThumbIdx = 0;
  int _thumbLoadEpoch = 0;
  final Set<String> _failedThumbs = {};
  BleConnectionState? _lastConnState;
  BleManager? _bleRef;
  StreamSubscription<String>? _thumbSub;
  StreamSubscription<void>? _bgSub;
  Timer? _thumbTimeoutTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final ble = Provider.of<BleManager>(context, listen: false);
      _bleRef = ble;
      _lastConnState = ble.connectionState;
      ble.addListener(_onBleStateChanged);

      // Ascolta la ricezione dell'elenco sfondi per avviare il download delle miniature
      _bgSub?.cancel();
      _bgSub = ble.onBgListReceived.listen((_) {
        if (mounted && !_editorOpen) {
          _startSequentialThumbnailLoad();
        }
      });

      if (ble.connectionState == BleConnectionState.connected) {
        // Se gli sfondi sono già noti in memoria, inizia subito a richiedere le miniature
        if (ble.backgroundFiles.isNotEmpty) {
          _startSequentialThumbnailLoad();
        }
        // Richiedi subito l'elenco aggiornato via BLE
        await ble.requestBgList();
      }
    });
  }

  void _onBleStateChanged() {
    final ble = _bleRef;
    if (ble == null || !mounted) return;
    final prev = _lastConnState;
    final curr = ble.connectionState;
    _lastConnState = curr;
    if (prev != BleConnectionState.connected && curr == BleConnectionState.connected) {
      _failedThumbs.clear();
      Future.delayed(const Duration(milliseconds: 500), () async {
        if (!mounted || _editorOpen) return;
        if (ble.connectionState == BleConnectionState.connected) {
          await ble.requestBgList();
        }
      });
    } else if (curr != BleConnectionState.connected && _loadingThumbs) {
      _stopThumbnailLoad();
      setState(() {});
    }
  }

  @override
  void dispose() {
    _bleRef?.removeListener(_onBleStateChanged);
    _thumbTimeoutTimer?.cancel();
    _bgSub?.cancel();
    _thumbSub?.cancel();
    super.dispose();
  }

  void _stopThumbnailLoad() {
    _thumbLoadEpoch++;
    _thumbTimeoutTimer?.cancel();
    _thumbTimeoutTimer = null;
    _thumbSub?.cancel();
    _thumbSub = null;
    _loadingThumbs = false;
  }

  void _startSequentialThumbnailLoad({bool restart = false}) {
    final ble = Provider.of<BleManager>(context, listen: false);
    if (_editorOpen || ble.isTransferringBg || ble.connectionState != BleConnectionState.connected) {
      return;
    }
    if (_loadingThumbs) {
      if (!restart) return;
      _stopThumbnailLoad();
    }
    final int epoch = ++_thumbLoadEpoch;
    _currentThumbIdx = 0;
    _loadingThumbs = true;
    _thumbSub?.cancel();
    _thumbSub = ble.onThumbnailReceived.listen((target) {
      if (!mounted || epoch != _thumbLoadEpoch) return;
      _thumbTimeoutTimer?.cancel();
      if (ble.thumbnails.containsKey(target)) {
        _failedThumbs.remove(target);
      } else {
        _failedThumbs.add(target);
      }
      setState(() {});
      _currentThumbIdx++;
      _requestNextThumbnail(ble, epoch);
    });
    _requestNextThumbnail(ble, epoch);
  }

  Future<void> _requestNextThumbnail(BleManager ble, int epoch) async {
    _thumbTimeoutTimer?.cancel();
    if (!mounted || epoch != _thumbLoadEpoch) return;
    if (_editorOpen || ble.isTransferringBg || ble.connectionState != BleConnectionState.connected) {
      _stopThumbnailLoad();
      return;
    }
    while (_currentThumbIdx < ble.backgroundFiles.length) {
      if (!mounted || epoch != _thumbLoadEpoch) return;
      final fn = ble.backgroundFiles[_currentThumbIdx]['name'] as String;
      if (!ble.thumbnails.containsKey(fn) && !_failedThumbs.contains(fn)) {
        // 1. Prova prima dalla cache PNG locale (0 traffico BLE per sfondi caricati/modificati dal telefono)
        final localPath = await BackgroundCacheManager.getLocalBgPath(fn);
        if (!mounted || epoch != _thumbLoadEpoch) return;
        if (localPath != null) {
          try {
            final pngBytes = await File(localPath).readAsBytes();
            final rgba = await compute(thumbRgbaFromPng, pngBytes);
            if (!mounted || epoch != _thumbLoadEpoch) return;
            if (rgba != null) {
              ble.setThumbnail(fn, rgba);
              _failedThumbs.remove(fn);
              setState(() {});
              _currentThumbIdx++;
              continue;
            }
          } catch (_) {}
        }

        // 2. Fallback BLE: richiedi miniatura allo smartwatch
        if (_editorOpen || ble.isTransferringBg || ble.connectionState != BleConnectionState.connected) {
          _stopThumbnailLoad();
          return;
        }
        await ble.requestThumbnail(fn);
        if (!mounted || epoch != _thumbLoadEpoch) return;
        // Timeout di salvaguardia a 6s: registra fallimento temporaneo senza avvelenare ble.thumbnails
        _thumbTimeoutTimer = Timer(const Duration(seconds: 6), () {
          if (!mounted || epoch != _thumbLoadEpoch) return;
          if (_editorOpen || ble.isTransferringBg || ble.connectionState != BleConnectionState.connected) {
            _stopThumbnailLoad();
            return;
          }
          _failedThumbs.add(fn);
          _currentThumbIdx++;
          setState(() {});
          _requestNextThumbnail(ble, epoch);
        });
        return;
      }
      _currentThumbIdx++;
    }
    if (mounted && epoch == _thumbLoadEpoch) {
      setState(() => _loadingThumbs = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Consumer<BleManager>(
      builder: (context, ble, _) {
        final bgs = ble.backgroundFiles;
        final isConnected = ble.connectionState == BleConnectionState.connected;

        return Scaffold(
          appBar: AppBar(
            title: const Text('Sfondi Smartwatch'),
            actions: [
              if (isConnected)
                IconButton(
                  icon: const Icon(Icons.refresh),
                  onPressed: () async {
                    _stopThumbnailLoad();
                    _failedThumbs.clear();
                    ble.thumbnails.clear();
                    setState(() {});
                    await ble.requestBgList();
                  },
                ),
            ],
          ),
          body: !isConnected
              ? const Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.bluetooth_disabled, size: 64, color: Colors.grey),
                      SizedBox(height: 16),
                      Text('Connetti lo smartwatch per gestire gli sfondi'),
                    ],
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.all(12),
                  children: [
                    if (_loadingThumbs)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: LinearProgressIndicator(
                          value: bgs.isNotEmpty
                              ? (ble.thumbnails.length / bgs.length).clamp(0.0, 1.0)
                              : null,
                        ),
                      ),
                    
                    // --- Sezione Colore Solido ---
                    Consumer<SettingsManager>(
                      builder: (context, settings, _) {
                        final isSolidActive = !bgs.any((bg) => bg['active'] == true);
                        Color screenBgColor;
                        try {
                          screenBgColor = Color(int.parse('FF${settings.tSbgV2.replaceAll('#', '')}', radix: 16));
                        } catch (_) {
                          screenBgColor = Colors.black;
                        }

                        return Card(
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                            side: isSolidActive
                                ? const BorderSide(color: Colors.green, width: 3)
                                : const BorderSide(color: Colors.white24, width: 1),
                          ),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(12),
                            onTap: () => _openSolidColorDialog(context, ble, settings),
                            child: Padding(
                              padding: const EdgeInsets.all(12),
                              child: Row(
                                children: [
                                  Container(
                                    width: 48,
                                    height: 48,
                                    decoration: BoxDecoration(
                                      color: screenBgColor,
                                      borderRadius: BorderRadius.circular(10),
                                      border: Border.all(color: Colors.white54, width: 1.5),
                                    ),
                                    child: const Icon(Icons.palette, color: Colors.white70),
                                  ),
                                  const SizedBox(width: 14),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            const Expanded(
                                              child: ScrollingText(
                                                'Colore Solido',
                                                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                                              ),
                                            ),
                                            if (isSolidActive) ...[
                                              const SizedBox(width: 8),
                                              Container(
                                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                                decoration: BoxDecoration(
                                                  color: Colors.green,
                                                  borderRadius: BorderRadius.circular(8),
                                                ),
                                                child: const Text('ATTIVO', style: TextStyle(fontSize: 9, fontWeight: FontWeight.bold)),
                                              ),
                                            ],
                                          ],
                                        ),
                                        const SizedBox(height: 4),
                                        ScrollingText(
                                          'Sfondo senza immagine (${settings.tSbgV2})',
                                          style: const TextStyle(fontSize: 12, color: Colors.grey),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  FilledButton.tonalIcon(
                                    icon: const Icon(Icons.colorize, size: 18),
                                    label: Text(isSolidActive ? 'Modifica' : 'Imposta'),
                                    onPressed: () => _openSolidColorDialog(context, ble, settings),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),

                    const SizedBox(height: 16),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text(
                          'Immagini Caricate',
                          style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: Colors.blueAccent),
                        ),
                        Text(
                          '${bgs.length} immagini',
                          style: const TextStyle(fontSize: 12, color: Colors.grey),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),

                    if (bgs.isEmpty)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 32),
                        child: Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.image_not_supported, size: 48, color: Colors.grey),
                              SizedBox(height: 12),
                              Text('Nessuna immagine di sfondo presente'),
                              SizedBox(height: 4),
                              Text('Premi "+" in basso per caricarne una',
                                  style: TextStyle(color: Colors.grey, fontSize: 12)),
                            ],
                          ),
                        ),
                      )
                    else
                      GridView.builder(
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 2,
                          childAspectRatio: 320 / 200,
                          crossAxisSpacing: 10,
                          mainAxisSpacing: 10,
                        ),
                        itemCount: bgs.length,
                        itemBuilder: (context, index) {
                          final bg = bgs[index];
                          final name = bg['name'] as String;
                          final isActive = bg['active'] as bool;
                          final thumbData = ble.thumbnails[name];
                          return _BgCard(
                            name: name,
                            isActive: isActive,
                            thumbData: thumbData,
                            thumbFailed: _failedThumbs.contains(name) && !_loadingThumbs,
                            thumbW: 80,
                            thumbH: 42,
                            onActivate: () => ble.selectBackgroundSmart(name),
                            onDelete: () => _confirmDelete(context, ble, name),
                            onEdit: () => _editBg(context, ble, name),
                          );
                        },
                      ),
                  ],
                ),
          floatingActionButton: isConnected
              ? FloatingActionButton.extended(
                  onPressed: () => _pickImage(context, ble),
                  icon: const Icon(Icons.add_photo_alternate),
                  label: const Text('Carica Nuova'),
                )
              : null,
        );
      },
    );
  }

  void _openSolidColorDialog(BuildContext context, BleManager ble, SettingsManager settings) {
    showDialog(
      context: context,
      builder: (ctx) => _SolidColorDialog(ble: ble, settings: settings),
    );
  }

  void _confirmDelete(BuildContext context, BleManager ble, String name) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Rimuovere sfondo?'),
        content: Text('Eliminare "$name" dallo smartwatch?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
          FilledButton(
            onPressed: () {
              Navigator.pop(ctx);
              ble.deleteBackgroundSmart(name);
            },
            child: const Text('Rimuovi'),
          ),
        ],
      ),
    );
  }

  Future<void> _openEditor(
    BuildContext context,
    BleManager ble, {
    required String imagePath,
    String? targetFilename,
  }) async {
    _stopThumbnailLoad();
    _editorOpen = true;
    String? uploadedName;
    try {
      uploadedName = await Navigator.push<String>(
        context,
        MaterialPageRoute(
          builder: (_) => BackgroundEditor(
            imagePath: imagePath,
            bleManager: ble,
            targetFilename: targetFilename,
          ),
        ),
      );
    } finally {
      _editorOpen = false;
    }
    if (!mounted) return;
    if (uploadedName != null && uploadedName.isNotEmpty) {
      _failedThumbs.remove(uploadedName);
      setState(() {});
      // BackgroundEditor ha gia' popolato ble.thumbnails[uploadedName] e atteso BGLIST.
      // Richiedi GET_BG_LIST solo se la lista in memoria non riflette ancora il nuovo sfondo attivo.
      final alreadyListed = ble.backgroundFiles.any(
        (bg) => bg['name'] == uploadedName && bg['active'] == true,
      );
      if (!alreadyListed && ble.connectionState == BleConnectionState.connected) {
        await Future.delayed(const Duration(milliseconds: 120));
        if (!mounted) return;
        await ble.requestBgList();
      }
    } else {
      setState(() {});
    }
    if (mounted && ble.connectionState == BleConnectionState.connected) {
      await Future.delayed(const Duration(milliseconds: 150));
      if (mounted && !_editorOpen && ble.connectionState == BleConnectionState.connected) {
        _startSequentialThumbnailLoad(restart: true);
      }
    }
  }

  Future<void> _pickImage(BuildContext context, BleManager ble) async {
    final picker = ImagePicker();
    final XFile? picked = await picker.pickImage(source: ImageSource.gallery);
    if (picked == null || !context.mounted) return;

    await _openEditor(context, ble, imagePath: picked.path);
  }

  Future<void> _editBg(BuildContext context, BleManager ble, String filename) async {
    // 0. Se lo sfondo e' gia' memorizzato nella cache locale ad alta definizione, aprilo istantaneamente a 0 ms!
    final localPath = await BackgroundCacheManager.getLocalBgPath(filename);
    if (localPath != null && context.mounted) {
      await _openEditor(
        context,
        ble,
        imagePath: localPath,
        targetFilename: filename,
      );
      return;
    }
    if (!context.mounted) return;

    bool cancelled = false;
    BuildContext? dialogContext;
    _stopThumbnailLoad();

    // Mostra il popup di avanzamento download via Bluetooth
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        dialogContext = ctx;
        return Consumer<BleManager>(
          builder: (_, bleM, __) {
            final isDownloading = bleM.downloadProgress > 0;
            return AlertDialog(
              title: const Text('Scaricamento Sfondo (Bluetooth)...'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  LinearProgressIndicator(value: isDownloading ? bleM.downloadProgress : null),
                  const SizedBox(height: 12),
                  Text(
                    isDownloading
                        ? '${(bleM.downloadProgress * 100).toInt()}% completato'
                        : 'Ricezione dati in corso dallo smartwatch...',
                    style: const TextStyle(fontSize: 12),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () {
                    cancelled = true;
                    Navigator.pop(ctx);
                  },
                  child: const Text('Annulla'),
                ),
              ],
            );
          },
        );
      },
    );

    try {
      final pixels = await ble.downloadBackground(filename);

      if (!context.mounted) return;
      if (!cancelled && dialogContext != null && dialogContext!.mounted) {
        Navigator.pop(dialogContext!);
      }
      if (cancelled) {
        _startSequentialThumbnailLoad();
        return;
      }

      if (pixels.isNotEmpty) {
        // Converti pixel RGB565 in PNG ad alta risoluzione e salva in cache permanente
        final imgBytes = await compute(_rgb565ToPng, pixels);
        if (imgBytes.isNotEmpty) {
          await BackgroundCacheManager.saveLocalBg(filename, imgBytes);
          final dir = Directory.systemTemp;
          final tmpFile = File('${dir.path}/bg_edit_${DateTime.now().millisecondsSinceEpoch}.png');
          await tmpFile.writeAsBytes(imgBytes);

          if (!context.mounted) return;
          await _openEditor(
            context,
            ble,
            imagePath: tmpFile.path,
            targetFilename: filename,
          );
          return;
        }
      }

      // FALLBACK ISTANTANEO: Se il download BLE completo fallisce o e' incompleto,
      // usiamo la miniatura gia' memorizzata e la scaliamo a 320x170 cosi l'editor si apre SEMPRE!
      if (ble.thumbnails.containsKey(filename)) {
        final thumbData = ble.thumbnails[filename]!;
        final fallbackPng = await compute(_thumbRgbaToPng320, thumbData);
        if (fallbackPng.isNotEmpty) {
          final dir = Directory.systemTemp;
          final tmpFile = File('${dir.path}/bg_edit_thumb_${DateTime.now().millisecondsSinceEpoch}.png');
          await tmpFile.writeAsBytes(fallbackPng);

          if (!context.mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Download BLE non completato: aperta anteprima per la modifica.'),
              backgroundColor: Colors.orange,
              duration: Duration(seconds: 3),
            ),
          );
          await _openEditor(
            context,
            ble,
            imagePath: tmpFile.path,
            targetFilename: filename,
          );
          return;
        }
      }

      if (context.mounted) {
        _startSequentialThumbnailLoad();
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Download non riuscito. Verifica che lo smartwatch sia connesso via Bluetooth.'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } catch (e) {
      if (!context.mounted) return;
      if (!cancelled && dialogContext != null && dialogContext!.mounted) {
        Navigator.pop(dialogContext!);
      }
      _startSequentialThumbnailLoad();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Errore: $e'), backgroundColor: Colors.red),
      );
    }
  }
}

class _BgCard extends StatelessWidget {
  final String name;
  final bool isActive;
  final Uint8List? thumbData;
  final bool thumbFailed;
  final int thumbW;
  final int thumbH;
  final VoidCallback onActivate;
  final VoidCallback onDelete;
  final VoidCallback onEdit;

  const _BgCard({
    required this.name,
    required this.isActive,
    required this.thumbData,
    this.thumbFailed = false,
    required this.thumbW,
    required this.thumbH,
    required this.onActivate,
    required this.onDelete,
    required this.onEdit,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: isActive
            ? const BorderSide(color: Colors.green, width: 3)
            : BorderSide.none,
      ),
      child: InkWell(
        onTap: isActive ? null : onActivate,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (thumbData != null)
              _ThumbImage(rgba: thumbData!, width: thumbW, height: thumbH)
            else
              Container(
                color: Colors.grey[900],
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: thumbFailed
                        ? const [
                            Icon(Icons.broken_image_outlined, size: 22, color: Colors.white38),
                            SizedBox(height: 6),
                            Text('Anteprima assente', style: TextStyle(fontSize: 9, color: Colors.white54)),
                          ]
                        : const [
                            SizedBox(
                              width: 22,
                              height: 22,
                              child: CircularProgressIndicator(strokeWidth: 2, color: Colors.tealAccent),
                            ),
                            SizedBox(height: 6),
                            Text('Caricamento...', style: TextStyle(fontSize: 9, color: Colors.white70)),
                          ],
                  ),
                ),
              ),
            if (isActive)
              Positioned(
                top: 4, right: 4,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(color: Colors.green, borderRadius: BorderRadius.circular(8)),
                  child: const Text('ATTIVO', style: TextStyle(fontSize: 9, fontWeight: FontWeight.bold)),
                ),
              ),
            Positioned(
              bottom: 0, left: 0, right: 0,
              child: Container(
                color: Colors.black54,
                padding: const EdgeInsets.symmetric(vertical: 2, horizontal: 6),
                child: Row(
                  children: [
                    Expanded(
                      child: ScrollingText(
                        name,
                        style: const TextStyle(fontSize: 10, color: Colors.white70),
                      ),
                    ),
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: onEdit,
                      child: const Padding(
                        padding: EdgeInsets.all(6.0),
                        child: Icon(Icons.edit, size: 18, color: Colors.blueAccent),
                      ),
                    ),
                    if (!isActive)
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: onActivate,
                        child: const Padding(
                          padding: EdgeInsets.all(6.0),
                          child: Icon(Icons.check_circle, size: 18, color: Colors.green),
                        ),
                      ),
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: onDelete,
                      child: const Padding(
                        padding: EdgeInsets.all(6.0),
                        child: Icon(Icons.delete, size: 18, color: Colors.red),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ThumbImage extends StatefulWidget {
  final Uint8List rgba;
  final int width;
  final int height;

  const _ThumbImage({required this.rgba, required this.width, required this.height});

  @override
  State<_ThumbImage> createState() => _ThumbImageState();
}

class _ThumbImageState extends State<_ThumbImage> {
  ui.Image? _image;

  @override
  void initState() {
    super.initState();
    _decodeImage();
  }

  @override
  void didUpdateWidget(_ThumbImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.rgba != widget.rgba) _decodeImage();
  }

  Future<void> _decodeImage() async {
    try {
      final codec = await ui.ImmutableBuffer.fromUint8List(widget.rgba);
      final descriptor = ui.ImageDescriptor.raw(
        codec,
        width: widget.width,
        height: widget.height,
        pixelFormat: ui.PixelFormat.rgba8888,
      );
      final frame = await (await descriptor.instantiateCodec()).getNextFrame();
      if (mounted) setState(() => _image = frame.image);
    } catch (e) {
      debugPrint("ThumbImage decode error: $e");
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_image == null) {
      return Container(color: Colors.grey[900]);
    }
    return RawImage(image: _image, fit: BoxFit.cover);
  }
}

class _SolidColorDialog extends StatefulWidget {
  final BleManager ble;
  final SettingsManager settings;

  const _SolidColorDialog({required this.ble, required this.settings});

  @override
  State<_SolidColorDialog> createState() => _SolidColorDialogState();
}

class _SolidColorDialogState extends State<_SolidColorDialog> {
  late Color _currentColor;
  bool _saveAsCustom = false;
  final _nameController = TextEditingController();

  @override
  void initState() {
    super.initState();
    try {
      _currentColor = Color(int.parse('FF${widget.settings.tSbgV2.replaceAll('#', '')}', radix: 16));
    } catch (_) {
      _currentColor = Colors.black;
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  String _colorToHex(Color c) {
    return '#${c.red.toRadixString(16).padLeft(2, '0')}${c.green.toRadixString(16).padLeft(2, '0')}${c.blue.toRadixString(16).padLeft(2, '0')}'.toUpperCase();
  }

  Future<void> _applyColor() async {
    final hex = _colorToHex(_currentColor);

    // 1. Invia il comando atomico (Wi-Fi se attivo o BLE) per rimuovere l'immagine e impostare il colore solido
    await widget.ble.setSolidBackgroundSmart(hex);

    // 2. Aggiorna lo stato locale e salva nelle preferenze
    widget.settings.setColorSetting('t_sbg_v2', hex);
    widget.ble.updateActiveColor('t_sbg_v2', hex);

    // 3. Se l'utente ha scelto di salvarlo tra i colori personalizzati
    if (_saveAsCustom) {
      await Future.delayed(const Duration(milliseconds: 150));
      final name = _nameController.text.trim();
      final colorName = name.isNotEmpty ? name : 'Sfondo $hex';
      await widget.ble.sendCommand("ADD_COLOR:$colorName:$hex");
    }

    if (mounted) {
      Navigator.pop(context);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Colore solido impostato: $hex'),
          duration: const Duration(seconds: 2),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final savedColors = widget.ble.availableColors;

    return AlertDialog(
      title: const Text('Sfondo a Colore Solido'),
      content: SizedBox(
        width: 320,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Ruota colore ColorPicker
              ColorPicker(
                pickerColor: _currentColor,
                onColorChanged: (c) => setState(() => _currentColor = c),
                enableAlpha: false,
                hexInputBar: true,
                pickerAreaHeightPercent: 0.7,
              ),

              const SizedBox(height: 12),
              const Divider(),

              // Menu a tendina dei colori salvati
              if (savedColors.isNotEmpty) ...[
                const Text(
                  'Oppure scegli tra i colori salvati:',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.blueAccent),
                ),
                const SizedBox(height: 6),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: Colors.white24),
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      isExpanded: true,
                      hint: const Text('Seleziona un colore salvato', style: TextStyle(fontSize: 13)),
                      items: savedColors.map((c) {
                        final hex = c['hex'] ?? '#000000';
                        Color swatchColor;
                        try {
                          swatchColor = Color(int.parse('FF${hex.replaceAll('#', '')}', radix: 16));
                        } catch (_) {
                          swatchColor = Colors.grey;
                        }
                        return DropdownMenuItem<String>(
                          value: hex,
                          child: Row(
                            children: [
                              Container(
                                width: 20,
                                height: 20,
                                decoration: BoxDecoration(
                                  color: swatchColor,
                                  borderRadius: BorderRadius.circular(4),
                                  border: Border.all(color: Colors.white54, width: 1),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  '${c['name']} ($hex)',
                                  style: const TextStyle(fontSize: 13),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                          ),
                        );
                      }).toList(),
                      onChanged: (hex) {
                        if (hex != null) {
                          try {
                            setState(() {
                              _currentColor = Color(int.parse('FF${hex.replaceAll('#', '')}', radix: 16));
                            });
                          } catch (_) {}
                        }
                      },
                    ),
                  ),
                ),
                const SizedBox(height: 12),
              ],

              // Opzione di salvataggio colore
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: const Text('Salva anche nei colori personalizzati', style: TextStyle(fontSize: 13)),
                value: _saveAsCustom,
                onChanged: (v) => setState(() => _saveAsCustom = v ?? false),
              ),

              if (_saveAsCustom) ...[
                const SizedBox(height: 4),
                TextField(
                  controller: _nameController,
                  decoration: const InputDecoration(
                    labelText: 'Nome Colore (opzionale)',
                    hintText: 'Es. Blu Notte',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Annulla'),
        ),
        FilledButton(
          onPressed: _applyColor,
          child: const Text('Applica'),
        ),
      ],
    );
  }
}
