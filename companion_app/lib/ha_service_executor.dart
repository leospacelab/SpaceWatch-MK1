import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'ha_models.dart';

/// Gestore delle comunicazioni REST verso l'istanza Home Assistant.
/// Usa [HttpClient] nativo di `dart:io` per evitare dipendenze esterne
/// e garantire massime performance di esecuzione con timeout rigorosi.
class HaServiceExecutor {
  /// Timeout predefinito per le chiamate REST verso Home Assistant.
  /// In 4G/5G Tailscale può passare da relay DERP e la prima connessione
  /// richiede spesso più di 2.5s: usiamo 8s.
  static const Duration defaultTimeout = Duration(seconds: 8);

  /// Esegue un servizio Home Assistant inviando una richiesta HTTP POST a:
  /// `<baseUrl>/api/services/<domain>/<service>`
  ///
  /// Restituisce `true` se la chiamata ha avuto successo (status code 200..299).
  static Future<bool> executeService({
    required String baseUrl,
    required String token,
    required String domain,
    required String service,
    required String entityId,
    Map<String, dynamic>? extraServiceData,
    Duration timeout = defaultTimeout,
  }) async {
    // Un tentativo + 1 retry (il primo può fallire mentre Tailscale
    // ristabilisce il tunnel dopo il cambio di rete WiFi -> dati).
    for (int attempt = 0; attempt < 2; attempt++) {
      final ok = await _executeServiceOnce(
        baseUrl: baseUrl,
        token: token,
        domain: domain,
        service: service,
        entityId: entityId,
        extraServiceData: extraServiceData,
        timeout: timeout,
      );
      if (ok) return true;
      if (attempt == 0) {
        await Future.delayed(const Duration(milliseconds: 200));
      }
    }
    return false;
  }

  static Future<bool> _executeServiceOnce({
    required String baseUrl,
    required String token,
    required String domain,
    required String service,
    required String entityId,
    Map<String, dynamic>? extraServiceData,
    required Duration timeout,
  }) async {
    final cleanUrl = _normalizeUrl(baseUrl);
    if (cleanUrl.isEmpty || token.trim().isEmpty) {
      return false;
    }

    final endpoint = Uri.parse('$cleanUrl/api/services/$domain/$service');
    HttpClient? client;

    try {
      client = createHttpClient(timeout);

      final request = await client.postUrl(endpoint).timeout(timeout);
      
      // Header di autenticazione e formato JSON
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${token.trim()}');
      request.headers.set(HttpHeaders.contentTypeHeader, 'application/json; charset=utf-8');

      // Payload del comando: include sempre entity_id ed eventuali parametri extra
      final Map<String, dynamic> body = {
        'entity_id': entityId,
        if (extraServiceData != null) ...extraServiceData,
      };

      final bodyBytes = utf8.encode(jsonEncode(body));
      request.contentLength = bodyBytes.length;
      request.add(bodyBytes);

      final response = await request.close().timeout(timeout);
      final isSuccess = response.statusCode >= 200 && response.statusCode < 300;

      // Consuma lo stream per rilasciare la connessione
      await response.drain().timeout(timeout);

      if (!isSuccess) {
        debugPrint('[HaServiceExecutor] executeService HTTP ${response.statusCode} su $endpoint');
      }
      return isSuccess;
    } catch (e) {
      // In caso di errore o timeout, logga e consente eventuale retry
      debugPrint('[HaServiceExecutor] executeService errore su $endpoint: $e');
      return false;
    } finally {
      client?.close(force: true);
    }
  }

  /// Esegue il comando associato a un widget specifico dell'orologio ([HaWatchWidget]).
  static Future<bool> executeWidgetCommand({
    required String baseUrl,
    required String token,
    required HaWatchWidget widget,
    Duration timeout = defaultTimeout,
  }) {
    return executeService(
      baseUrl: baseUrl,
      token: token,
      domain: widget.domain,
      service: widget.service,
      entityId: widget.entityId,
      extraServiceData: widget.serviceData,
      timeout: timeout,
    );
  }

  /// Verifica la raggiungibilità e la validità del token Home Assistant con `GET /api/`
  static Future<bool> testConnection({
    required String baseUrl,
    required String token,
    Duration timeout = defaultTimeout,
  }) async {
    final cleanUrl = _normalizeUrl(baseUrl);
    if (cleanUrl.isEmpty || token.trim().isEmpty) return false;

    final endpoint = Uri.parse('$cleanUrl/api/');
    HttpClient? client;

    try {
      client = createHttpClient(timeout);

      final request = await client.getUrl(endpoint).timeout(timeout);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${token.trim()}');

      final response = await request.close().timeout(timeout);
      final isSuccess = response.statusCode == 200;
      await response.drain().timeout(timeout);

      return isSuccess;
    } catch (_) {
      return false;
    } finally {
      client?.close(force: true);
    }
  }

  /// Scarica l'elenco degli stati da `GET /api/states` e restituisce i dispositivi parsati
  static Future<List<HaDevice>> fetchDevices({
    required String baseUrl,
    required String token,
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final cleanUrl = _normalizeUrl(baseUrl);
    if (cleanUrl.isEmpty || token.trim().isEmpty) return [];

    final endpoint = Uri.parse('$cleanUrl/api/states');
    HttpClient? client;

    try {
      client = createHttpClient(timeout);

      final request = await client.getUrl(endpoint).timeout(timeout);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${token.trim()}');

      final response = await request.close().timeout(timeout);
      if (response.statusCode != 200) {
        await response.drain().timeout(timeout);
        return [];
      }

      final responseBody = await response.transform(utf8.decoder).join();
      final List<dynamic> jsonList = jsonDecode(responseBody) as List<dynamic>;

      return HaParser.parseStates(jsonList);
    } catch (_) {
      return [];
    } finally {
      client?.close(force: true);
    }
  }

  /// FASE 19.1: Recupera l'elenco delle stampanti 3D rilevate in Home Assistant
  static Future<List<HaPrinter>> fetchPrinters({
    required String baseUrl,
    required String token,
    List<String>? customPrefixes,
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final cleanUrl = _normalizeUrl(baseUrl);
    if (cleanUrl.isEmpty || token.trim().isEmpty) return [];

    final endpoint = Uri.parse('$cleanUrl/api/states');
    HttpClient? client;

    try {
      client = createHttpClient(timeout);

      final request = await client.getUrl(endpoint).timeout(timeout);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${token.trim()}');

      final response = await request.close().timeout(timeout);
      if (response.statusCode != 200) {
        await response.drain().timeout(timeout);
        debugPrint('[HaServiceExecutor] fetchPrinters HTTP status: ${response.statusCode}');
        return [];
      }

      final responseBody = await response.transform(utf8.decoder).join();
      final List<dynamic> jsonList = jsonDecode(responseBody) as List<dynamic>;

      final result = HaParser.parsePrinters(jsonList, customPrefixes: customPrefixes);
      debugPrint('[HaServiceExecutor] fetchPrinters trovate: ${result.length} stampanti');
      return result;
    } catch (e) {
      debugPrint('[HaServiceExecutor] fetchPrinters eccezione: $e');
      return [];
    } finally {
      client?.close(force: true);
    }
  }

  /// FASE 27.6: Recupera la lista grezza di stati da Home Assistant per diagnostica entità
  static Future<List<Map<String, dynamic>>> fetchRawStates({
    required String baseUrl,
    required String token,
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final cleanUrl = _normalizeUrl(baseUrl);
    if (cleanUrl.isEmpty || token.trim().isEmpty) return [];

    final endpoint = Uri.parse('$cleanUrl/api/states');
    HttpClient? client;

    try {
      client = createHttpClient(timeout);

      final request = await client.getUrl(endpoint).timeout(timeout);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${token.trim()}');

      final response = await request.close().timeout(timeout);
      if (response.statusCode != 200) {
        await response.drain().timeout(timeout);
        return [];
      }

      final responseBody = await response.transform(utf8.decoder).join();
      final List<dynamic> jsonList = jsonDecode(responseBody) as List<dynamic>;
      return jsonList.whereType<Map<String, dynamic>>().toList();
    } catch (e) {
      debugPrint('[HaServiceExecutor] fetchRawStates error: $e');
      return [];
    } finally {
      client?.close(force: true);
    }
  }

  /// FASE 19.2: Download bytes immagine copertina/thumbnail da Home Assistant
  static Future<Uint8List?> fetchImageBytes({
    required String baseUrl,
    required String token,
    required String imagePath,
    Duration timeout = const Duration(seconds: 8),
  }) async {
    final cleanUrl = _normalizeUrl(baseUrl);
    if (cleanUrl.isEmpty || token.trim().isEmpty || imagePath.isEmpty) return null;

    final fullUrl = imagePath.startsWith('http')
        ? imagePath
        : '$cleanUrl${imagePath.startsWith('/') ? '' : '/'}$imagePath';
    final endpoint = Uri.parse(fullUrl);
    HttpClient? client;

    try {
      client = createHttpClient(timeout);

      final request = await client.getUrl(endpoint).timeout(timeout);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${token.trim()}');

      final response = await request.close().timeout(timeout);
      if (response.statusCode != 200) {
        await response.drain().timeout(timeout);
        debugPrint('[HaServiceExecutor] fetchImageBytes HTTP status non-200: ${response.statusCode}');
        return null;
      }

      final bytes = await _consolidateBytes(response);
      return bytes;
    } catch (e) {
      debugPrint('[HaServiceExecutor] fetchImageBytes errore: $e');
      return null;
    } finally {
      client?.close(force: true);
    }
  }

  static Future<Uint8List> _consolidateBytes(HttpClientResponse response) async {
    final List<List<int>> chunks = [];
    int totalLength = 0;
    await for (final chunk in response) {
      chunks.add(chunk);
      totalLength += chunk.length;
    }
    final Uint8List result = Uint8List(totalLength);
    int offset = 0;
    for (final chunk in chunks) {
      result.setRange(offset, offset + chunk.length, chunk);
      offset += chunk.length;
    }
    return result;
  }

  /// FASE 19.1: Esecuzione pressione pulsante (Pausa, Riprendi, Stop)
  static Future<bool> pressButton({
    required String baseUrl,
    required String token,
    required String entityId,
    Duration timeout = defaultTimeout,
  }) {
    final domain = entityId.contains('.') ? entityId.split('.').first : 'button';
    final service = (domain == 'button' || domain == 'input_button') ? 'press' : 'turn_on';
    return executeService(
      baseUrl: baseUrl,
      token: token,
      domain: domain,
      service: service,
      entityId: entityId,
      timeout: timeout,
    );
  }

  /// Verifica se l'host appartiene a una rete locale, privata o subnet Tailscale (100.64.0.0/10).
  /// Consente certificati self-signed solo su reti locali/VPN private, proteggendo gli host HTTPS pubblici.
  static bool isTrustedPrivateHost(String host) {
    final lower = host.trim().toLowerCase();
    if (lower == 'localhost' ||
        lower.endsWith('.local') ||
        lower.endsWith('.lan') ||
        lower.endsWith('.home')) {
      return true;
    }
    final parts = lower.split('.');
    if (parts.length == 4) {
      final a = int.tryParse(parts[0]);
      final b = int.tryParse(parts[1]);
      final c = int.tryParse(parts[2]);
      final d = int.tryParse(parts[3]);
      if (a != null &&
          b != null &&
          c != null &&
          d != null &&
          a >= 0 &&
          a <= 255 &&
          b >= 0 &&
          b <= 255 &&
          c >= 0 &&
          c <= 255 &&
          d >= 0 &&
          d <= 255) {
        if (a == 10 || a == 127) return true;
        if (a == 192 && b == 168) return true;
        if (a == 172 && b >= 16 && b <= 31) return true;
        if (a == 100 && b >= 64 && b <= 127) return true;
      }
    }
    return false;
  }

  /// Crea un [HttpClient] con timeout configurato e tolleranza self-signed limitata ad host locali/VPN privati.
  static HttpClient createHttpClient(Duration timeout) {
    final client = HttpClient()..connectionTimeout = timeout;
    client.badCertificateCallback =
        (X509Certificate cert, String host, int port) => isTrustedPrivateHost(host);
    return client;
  }

  /// Normalizza l'URL rimuovendo slash finali o spazi
  static String _normalizeUrl(String raw) {
    var url = raw.trim();
    while (url.endsWith('/')) {
      url = url.substring(0, url.length - 1);
    }
    return url;
  }
}
