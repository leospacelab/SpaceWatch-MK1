import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;
import 'ble_manager.dart';
import 'background_cache_manager.dart';

// Isolate-safe processing parameters
class _ProcessParams {
  final Uint8List imageBytes;
  final double zoom;
  final double rotation;
  final double brightness;
  final double saturation;
  final double offsetX;
  final double offsetY;

  _ProcessParams({
    required this.imageBytes,
    this.zoom = 1.0,
    this.rotation = 0.0,
    this.brightness = 0.0,
    this.saturation = 1.0,
    this.offsetX = 0.0,
    this.offsetY = 0.0,
  });
}

// Run in isolate — heavy image processing
Uint8List _processImage(_ProcessParams p) {
  const int targetW = 320;
  const int targetH = 170;

  img.Image? src = img.decodeImage(p.imageBytes);
  if (src == null) return Uint8List(0);

  img.Image result = src;

  // Apply rotation
  if (p.rotation.abs() > 0.5) {
    result = img.copyRotate(result, angle: p.rotation);
  }

  // Step 1: Cover-crop to target aspect ratio (320:170 ≈ 1.882:1)
  // This ensures the image is never stretched
  double targetAspect = targetW / targetH;
  double srcAspect = result.width / result.height;

  int coverW, coverH;
  if (srcAspect > targetAspect) {
    // Source is wider — crop width
    coverH = result.height;
    coverW = (result.height * targetAspect).round();
  } else {
    // Source is taller — crop height
    coverW = result.width;
    coverH = (result.width / targetAspect).round();
  }

  // Step 2: Apply zoom (zoom into the cover-cropped area)
  int cropW = (coverW / p.zoom).round().clamp(1, coverW);
  int cropH = (coverH / p.zoom).round().clamp(1, coverH);

  // Step 3: Apply pan offset within available space
  int maxOffsetX = result.width - cropW;
  int maxOffsetY = result.height - cropH;
  int cx = ((result.width - cropW) / 2 + p.offsetX * maxOffsetX)
      .round().clamp(0, maxOffsetX);
  int cy = ((result.height - cropH) / 2 + p.offsetY * maxOffsetY)
      .round().clamp(0, maxOffsetY);

  result = img.copyCrop(result, x: cx, y: cy, width: cropW, height: cropH);

  // Step 4: Resize to exact target (proportional since we already cropped to ratio)
  result = img.copyResize(result,
      width: targetW,
      height: targetH,
      interpolation: img.Interpolation.average);

  // Apply brightness
  if (p.brightness.abs() > 0.01) {
    int b = (p.brightness * 255).round();
    result = img.adjustColor(result, brightness: b / 255.0);
  }

  // Apply saturation
  if ((p.saturation - 1.0).abs() > 0.01) {
    result = img.adjustColor(result, saturation: p.saturation);
  }

  return Uint8List.fromList(img.encodePng(result));
}

// Convert processed image to RGB565 in isolate
Uint8List _toRgb565(Uint8List pngBytes) {
  const int targetW = 320;
  const int targetH = 170;
  img.Image? image = img.decodePng(pngBytes);
  if (image == null) return Uint8List(0);

  // Ensure correct size
  if (image.width != targetW || image.height != targetH) {
    image = img.copyResize(image, width: targetW, height: targetH);
  }

  final data = Uint8List(targetW * targetH * 2);
  int idx = 0;
  for (int y = 0; y < image.height; y++) {
    for (int x = 0; x < image.width; x++) {
      final pixel = image.getPixel(x, y);
      int r = pixel.r.toInt();
      int g = pixel.g.toInt();
      int b = pixel.b.toInt();
      int rgb565 = ((r & 0xF8) << 8) | ((g & 0xFC) << 3) | (b >> 3);
      data[idx++] = rgb565 & 0xFF;
      data[idx++] = (rgb565 >> 8) & 0xFF;
    }
  }
  return data;
}

/// Converts a 320x170 little-endian RGB565 buffer into an 80x42 RGBA8888 thumbnail.
Uint8List thumbRgbaFromRgb565(Uint8List rgb565) {
  const int srcW = 320;
  const int tw = 80;
  const int th = 42;
  final rgba = Uint8List(tw * th * 4);
  for (int ty = 0; ty < th; ty++) {
    final int sy = ty * 4;
    for (int tx = 0; tx < tw; tx++) {
      final int sx = tx * 4;
      final int byteIdx = (sy * srcW + sx) * 2;
      if (byteIdx + 1 >= rgb565.length) continue;
      final int p = rgb565[byteIdx] | (rgb565[byteIdx + 1] << 8);
      final int outIdx = (ty * tw + tx) * 4;
      rgba[outIdx] = ((p >> 11) & 0x1F) * 255 ~/ 31;
      rgba[outIdx + 1] = ((p >> 5) & 0x3F) * 255 ~/ 63;
      rgba[outIdx + 2] = (p & 0x1F) * 255 ~/ 31;
      rgba[outIdx + 3] = 255;
    }
  }
  return rgba;
}

/// Decodes a cached PNG image into an 80x42 RGBA8888 thumbnail.
Uint8List? thumbRgbaFromPng(Uint8List pngBytes) {
  final decoded = img.decodePng(pngBytes);
  if (decoded == null) return null;
  final resized = (decoded.width == 80 && decoded.height == 42)
      ? decoded
      : img.copyResize(decoded, width: 80, height: 42, interpolation: img.Interpolation.average);
  const int tw = 80;
  const int th = 42;
  final rgba = Uint8List(tw * th * 4);
  for (int y = 0; y < th; y++) {
    for (int x = 0; x < tw; x++) {
      final px = resized.getPixel(x, y);
      final int outIdx = (y * tw + x) * 4;
      rgba[outIdx] = px.r.toInt();
      rgba[outIdx + 1] = px.g.toInt();
      rgba[outIdx + 2] = px.b.toInt();
      rgba[outIdx + 3] = 255;
    }
  }
  return rgba;
}

class BackgroundEditor extends StatefulWidget {
  final String imagePath;
  final BleManager bleManager;
  final String? targetFilename; // If set, overwrites this file on the watch

  const BackgroundEditor({
    super.key,
    required this.imagePath,
    required this.bleManager,
    this.targetFilename,
  });

  @override
  State<BackgroundEditor> createState() => _BackgroundEditorState();
}

class _BackgroundEditorState extends State<BackgroundEditor> {
  double _zoom = 1.0;
  double _rotation = 0.0;
  double _brightness = 0.0;
  double _saturation = 1.0;
  double _offsetX = 0.0;
  double _offsetY = 0.0;
  bool _overwriteOriginal = false;

  Uint8List? _sourceBytes;
  Uint8List? _preview;
  bool _processing = false;
  bool _isUploading = false;
  double _uploadProgress = 0.0;
  String _statusText = 'Caricamento...';

  @override
  void initState() {
    super.initState();
    if (widget.targetFilename != null && widget.targetFilename!.isNotEmpty) {
      _overwriteOriginal = true;
    }
    _loadAndProcess();
  }

  Future<void> _loadAndProcess() async {
    final bytes = await File(widget.imagePath).readAsBytes();
    _sourceBytes = bytes;
    setState(() => _statusText = 'Elaborazione...');
    _refreshPreview();
  }

  Future<void> _refreshPreview() async {
    if (_sourceBytes == null || _processing) return;
    setState(() => _processing = true);

    final params = _ProcessParams(
      imageBytes: _sourceBytes!,
      zoom: _zoom,
      rotation: _rotation,
      brightness: _brightness,
      saturation: _saturation,
      offsetX: _offsetX,
      offsetY: _offsetY,
    );

    final result = await compute(_processImage, params);

    if (mounted) {
      setState(() {
        _preview = result;
        _processing = false;
        _statusText = 'Regola e carica';
      });
    }
  }

  Future<void> _upload() async {
    if (_preview == null) return;

    if (widget.bleManager.connectionState != BleConnectionState.connected) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Smartwatch non connesso via BLE. Riconnetti l\'orologio prima di caricare.'),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    setState(() {
      _isUploading = true;
      _uploadProgress = 0;
      _statusText = 'Conversione immagine...';
    });

    // Convert PNG preview to RGB565 in isolate
    final rgb565 = await compute(_toRgb565, _preview!);
    if (rgb565.isEmpty) {
      if (mounted) {
        setState(() {
          _isUploading = false;
          _statusText = 'Errore conversione';
        });
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Errore durante la conversione RGB565 dell\'immagine.'),
            backgroundColor: Colors.red,
          ),
        );
      }
      return;
    }

    final rawName = (widget.targetFilename != null && _overwriteOriginal)
        ? widget.targetFilename!
        : "bg_${DateTime.now().millisecondsSinceEpoch ~/ 1000}.bin";
    final filename = rawName.replaceAll('/', '').trim();

    // Salva l'anteprima PNG perfetta a piena risoluzione in cache locale permanente
    if (_preview != null && _preview!.isNotEmpty) {
      await BackgroundCacheManager.saveLocalBg(filename, _preview!);
    }

    // Invio diretto garantito via Bluetooth (BLE)
    setState(() {
      _isUploading = true;
      _statusText = 'Inizializzazione invio Bluetooth...';
      _uploadProgress = 0.0;
    });

    widget.bleManager.isTransferringBg = true;

    try {
      final startOk = await widget.bleManager.startBackgroundUpload(filename, rgb565.length);
      if (startOk) {
        const int pixelsPerChunk = 100;
        final int totalPixels = rgb565.length ~/ 2;
        bool chunkSuccess = true;
        for (int i = 0; i < totalPixels; i += pixelsPerChunk) {
          if (!mounted || !_isUploading) {
            chunkSuccess = false;
            break;
          }
          final int count = (i + pixelsPerChunk > totalPixels) ? (totalPixels - i) : pixelsPerChunk;
          final sb = StringBuffer();
          for (int j = 0; j < count; j++) {
            final int idx = (i + j) * 2;
            final int px = rgb565[idx] | (rgb565[idx + 1] << 8);
            sb.write(px.toRadixString(16).padLeft(4, '0').toUpperCase());
          }
          final ok = await widget.bleManager.sendUploadChunk("$i:${sb.toString()}");
          if (!ok) {
            chunkSuccess = false;
            break;
          }
          if (mounted) {
            setState(() {
              _uploadProgress = (i + count) / totalPixels;
              _statusText = 'Invio Bluetooth: ${((i + count) / totalPixels * 100).toInt()}%';
            });
          }
        }
        if (chunkSuccess) {
          final endOk = await widget.bleManager.endBackgroundUpload();
          if (endOk && mounted) {
            final localThumb = thumbRgbaFromRgb565(rgb565);
            widget.bleManager.setThumbnail(filename, localThumb);

            // OK:BG_SET attiva automaticamente requestBgList() in BleManager;
            // inviamo un GET_BG_LIST esplicito solo come fallback se non arriva entro 650ms.
            final autoListFuture = widget.bleManager.onBgListReceived
                .map((_) => true)
                .first
                .timeout(const Duration(milliseconds: 650), onTimeout: () => false);
            await widget.bleManager.sendCommand("SET_BG:$filename");
            final gotAutoList = await autoListFuture;
            if (!gotAutoList && mounted) {
              await widget.bleManager.requestBgList();
              await widget.bleManager.onBgListReceived.first
                  .timeout(const Duration(milliseconds: 700))
                  .catchError((_) {});
            }
            if (!mounted) return;
            setState(() {
              _isUploading = false;
              _statusText = 'Caricato con successo!';
            });
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text('Sfondo "$filename" salvato e impostato!'),
                backgroundColor: Colors.green,
              ),
            );
            Navigator.pop(context, filename);
            return;
          }
        }
      }

      if (mounted) {
        setState(() {
          _isUploading = false;
          _statusText = 'Errore invio sfondo';
        });
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Impossibile completare il caricamento dello sfondo. Riprova.'),
            backgroundColor: Colors.red,
            duration: Duration(seconds: 4),
          ),
        );
      }
    } finally {
      widget.bleManager.isTransferringBg = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Editor Sfondo'),
        actions: [
          if (!_isUploading && _preview != null)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: FilledButton.icon(
                onPressed: _upload,
                icon: const Icon(Icons.cloud_upload, size: 18),
                label: const Text('Carica'),
              ),
            ),
        ],
      ),
      body: _sourceBytes == null
          ? const Center(child: CircularProgressIndicator())
          : SingleChildScrollView(
              child: Column(
                children: [
                  // Preview
                  Container(
                    margin: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      border: Border.all(color: Colors.white24, width: 2),
                      borderRadius: BorderRadius.circular(8),
                      color: Colors.black,
                    ),
                    child: AspectRatio(
                      aspectRatio: 320 / 170,
                      child: _preview != null
                          ? Stack(
                              fit: StackFit.expand,
                              children: [
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(6),
                                  child: Image.memory(
                                    _preview!,
                                    fit: BoxFit.contain,
                                    gaplessPlayback: true,
                                  ),
                                ),
                                if (_processing)
                                  const Center(
                                    child: CircularProgressIndicator(strokeWidth: 2),
                                  ),
                              ],
                            )
                          : const Center(child: CircularProgressIndicator()),
                    ),
                  ),

                  // Upload progress
                  if (_isUploading)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: Column(children: [
                        LinearProgressIndicator(value: _uploadProgress),
                        const SizedBox(height: 8),
                        Text(_statusText),
                        const SizedBox(height: 16),
                      ]),
                    ),

                  // Opzione sovrascrittura se si sta modificando uno sfondo esistente
                  if (widget.targetFilename != null && !_isUploading)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                      child: Container(
                        decoration: BoxDecoration(
                          color: _overwriteOriginal ? Colors.amber.withOpacity(0.12) : Colors.white.withOpacity(0.05),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: _overwriteOriginal ? Colors.amberAccent : Colors.white24,
                          ),
                        ),
                        child: SwitchListTile(
                          dense: true,
                          title: Text(
                            _overwriteOriginal ? 'Sovrascrivi "${widget.targetFilename}"' : 'Salva come nuova copia',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.bold,
                              color: _overwriteOriginal ? Colors.amberAccent : Colors.white,
                            ),
                          ),
                          subtitle: Text(
                            _overwriteOriginal
                                ? 'Attenzione: sostituirà il file originale sullo smartwatch'
                                : 'Verrà creato un nuovo sfondo senza modificare l\'originale',
                            style: const TextStyle(fontSize: 11, color: Colors.white70),
                          ),
                          value: _overwriteOriginal,
                          activeColor: Colors.amberAccent,
                          onChanged: (val) => setState(() => _overwriteOriginal = val),
                        ),
                      ),
                    ),

                  // Controls — only process on slider release
                  if (!_isUploading) ...[
                    _buildSlider(
                      icon: Icons.zoom_in,
                      label: 'Zoom',
                      value: _zoom,
                      min: 1.0,
                      max: 4.0,
                      valueLabel: '${_zoom.toStringAsFixed(1)}x',
                      onChanged: (v) => setState(() => _zoom = v),
                      onChangeEnd: (_) => _refreshPreview(),
                    ),
                    _buildSlider(
                      icon: Icons.rotate_right,
                      label: 'Rotazione',
                      value: _rotation,
                      min: -180,
                      max: 180,
                      valueLabel: '${_rotation.toInt()}°',
                      onChanged: (v) => setState(() => _rotation = v),
                      onChangeEnd: (_) => _refreshPreview(),
                    ),
                    _buildSlider(
                      icon: Icons.brightness_6,
                      label: 'Luminosità',
                      value: _brightness,
                      min: -1.0,
                      max: 1.0,
                      valueLabel: '${(_brightness * 100).toInt()}%',
                      onChanged: (v) => setState(() => _brightness = v),
                      onChangeEnd: (_) => _refreshPreview(),
                    ),
                    _buildSlider(
                      icon: Icons.color_lens,
                      label: 'Saturazione',
                      value: _saturation,
                      min: 0.0,
                      max: 2.0,
                      valueLabel: '${(_saturation * 100).toInt()}%',
                      onChanged: (v) => setState(() => _saturation = v),
                      onChangeEnd: (_) => _refreshPreview(),
                    ),
                    _buildSlider(
                      icon: Icons.swap_horiz,
                      label: 'Posizione X',
                      value: _offsetX,
                      min: -0.5,
                      max: 0.5,
                      valueLabel: '${(_offsetX * 100).toInt()}',
                      onChanged: (v) => setState(() => _offsetX = v),
                      onChangeEnd: (_) => _refreshPreview(),
                    ),
                    _buildSlider(
                      icon: Icons.swap_vert,
                      label: 'Posizione Y',
                      value: _offsetY,
                      min: -0.5,
                      max: 0.5,
                      valueLabel: '${(_offsetY * 100).toInt()}',
                      onChanged: (v) => setState(() => _offsetY = v),
                      onChangeEnd: (_) => _refreshPreview(),
                    ),
                    // Reset button
                    Padding(
                      padding: const EdgeInsets.all(16),
                      child: OutlinedButton.icon(
                        onPressed: () {
                          setState(() {
                            _zoom = 1.0;
                            _rotation = 0;
                            _brightness = 0;
                            _saturation = 1.0;
                            _offsetX = 0;
                            _offsetY = 0;
                          });
                          _refreshPreview();
                        },
                        icon: const Icon(Icons.restart_alt),
                        label: const Text('Reset'),
                      ),
                    ),
                  ],
                  const SizedBox(height: 32),
                ],
              ),
            ),
    );
  }

  Widget _buildSlider({
    required IconData icon,
    required String label,
    required double value,
    required double min,
    required double max,
    required String valueLabel,
    required ValueChanged<double> onChanged,
    required ValueChanged<double> onChangeEnd,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
      child: Row(
        children: [
          Icon(icon, size: 20),
          const SizedBox(width: 8),
          SizedBox(width: 75, child: Text(label, style: const TextStyle(fontSize: 13))),
          Expanded(
            child: Slider(
              value: value,
              min: min,
              max: max,
              onChanged: onChanged,
              onChangeEnd: onChangeEnd,
            ),
          ),
          SizedBox(
              width: 45,
              child: Text(valueLabel,
                  textAlign: TextAlign.right,
                  style: const TextStyle(fontSize: 12))),
        ],
      ),
    );
  }
}
