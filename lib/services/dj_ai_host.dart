import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

/// Supported optional AI host backends for Muse DJ banter & prompt interpretation.
/// Default is [DjAiProvider.off] (100% local, offline-capable, zero keys required).
enum DjAiProvider { off, ollama, gemini, openai }

extension DjAiProviderMeta on DjAiProvider {
  String get label {
    switch (this) {
      case DjAiProvider.off:
        return 'Local Engine (Default)';
      case DjAiProvider.ollama:
        return 'Local Ollama';
      case DjAiProvider.gemini:
        return 'Google Gemini (BYOK)';
      case DjAiProvider.openai:
        return 'OpenAI-Compatible (BYOK)';
    }
  }

  String get defaultEndpoint {
    switch (this) {
      case DjAiProvider.off:
        return '';
      case DjAiProvider.ollama:
        return 'http://127.0.0.1:11434';
      case DjAiProvider.gemini:
        return 'https://generativelanguage.googleapis.com';
      case DjAiProvider.openai:
        return 'https://api.openai.com/v1';
    }
  }

  String get defaultModel {
    switch (this) {
      case DjAiProvider.off:
        return '';
      case DjAiProvider.ollama:
        return 'llama3.2';
      case DjAiProvider.gemini:
        return 'gemini-2.5-flash';
      case DjAiProvider.openai:
        return 'gpt-4o-mini';
    }
  }
}

/// Optional user-configured AI host settings persisted locally on device only.
class DjAiConfig {
  final DjAiProvider provider;
  final String endpoint;
  final String model;
  final String apiKey;

  const DjAiConfig({
    this.provider = DjAiProvider.off,
    this.endpoint = '',
    this.model = '',
    this.apiKey = '',
  });

  String get effectiveEndpoint =>
      endpoint.trim().isNotEmpty ? endpoint.trim() : provider.defaultEndpoint;

  String get effectiveModel =>
      model.trim().isNotEmpty ? model.trim() : provider.defaultModel;

  bool get isConfigured {
    switch (provider) {
      case DjAiProvider.off:
        return false;
      case DjAiProvider.ollama:
        return effectiveEndpoint.isNotEmpty && effectiveModel.isNotEmpty;
      case DjAiProvider.gemini:
      case DjAiProvider.openai:
        return apiKey.trim().isNotEmpty &&
            effectiveEndpoint.isNotEmpty &&
            effectiveModel.isNotEmpty;
    }
  }

  Map<String, dynamic> toJson() => {
    'provider': provider.name,
    'endpoint': endpoint,
    'model': model,
    'apiKey': apiKey,
  };

  factory DjAiConfig.fromJson(Map<String, dynamic> json) {
    final rawProv = (json['provider'] ?? 'off').toString();
    final prov = DjAiProvider.values.firstWhere(
      (p) => p.name == rawProv,
      orElse: () => DjAiProvider.off,
    );
    return DjAiConfig(
      provider: prov,
      endpoint: (json['endpoint'] ?? '').toString(),
      model: (json['model'] ?? '').toString(),
      apiKey: (json['apiKey'] ?? '').toString(),
    );
  }
}

/// Safe optional AI host client supporting local Ollama, Gemini, and OpenAI-compatible APIs.
/// Always enforces strict timeouts and falls back cleanly to the built-in local DJ engine.
class DjAiHost {
  static bool _isPrivateOrReservedIpv4Bytes(List<int> b) {
    if (b.length != 4) return true;
    final a = b[0];
    final c = b[1];
    if (a == 0 || a == 10 || a == 127) return true;
    if (a == 169 && c == 254) return true; // link-local / cloud metadata
    if (a == 192 && c == 168) return true; // RFC1918
    if (a == 172 && c >= 16 && c <= 31) return true; // RFC1918
    if (a == 100 && c >= 64 && c <= 127) return true; // CGNAT RFC6598
    return false;
  }

  static bool _isBlockedMetadataIpv4Bytes(List<int> b) {
    if (b.length != 4) return true;
    return b[0] == 0 || (b[0] == 169 && b[1] == 254);
  }

  static List<int>? _unwrapIpv4MappedIpv6(List<int> b) {
    if (b.length == 16 &&
        b.sublist(0, 10).every((v) => v == 0) &&
        b[10] == 0xff &&
        b[11] == 0xff) {
      return b.sublist(12, 16);
    }
    return null;
  }

  /// Rejects octal, hex, decimal-integer, or shorthand numeric IPv4 encodings
  /// (e.g. `2852039166`, `0x7f000001`, `0177.0.0.1`, `127.1`) that OS resolvers
  /// interpret as private/metadata IPs even when `InternetAddress.tryParse` returns null.
  static bool _isNonCanonicalNumericHost(String host) {
    if (RegExp(r'^\d+$').hasMatch(host)) return true;
    if (RegExp(r'^0x[0-9a-f]+$', caseSensitive: false).hasMatch(host)) {
      return true;
    }
    if (RegExp(
      r'^[0-9a-fx]+(?:\.[0-9a-fx]+)+$',
      caseSensitive: false,
    ).hasMatch(host)) {
      final parts = host.split('.');
      if (parts.length != 4) return true;
      for (final p in parts) {
        if (p.startsWith('0x') || p.startsWith('0X')) return true;
        if (p.length > 1 && p.startsWith('0')) return true;
        final v = int.tryParse(p);
        if (v == null || v < 0 || v > 255) return true;
      }
    }
    return false;
  }

  static bool _isAddressLoopbackOrPrivate(InternetAddress addr) {
    if (addr.isLoopback || addr.isLinkLocal) return true;
    final b = addr.rawAddress;
    if (addr.type == InternetAddressType.IPv4) {
      return _isPrivateOrReservedIpv4Bytes(b);
    }
    if (addr.type == InternetAddressType.IPv6) {
      if (b.every((v) => v == 0)) return true; // ::
      if ((b[0] & 0xfe) == 0xfc) {
        return true; // fc00::/7 ULA (incl. fd00:ec2::254)
      }
      final mapped = _unwrapIpv4MappedIpv6(b);
      if (mapped != null) return _isPrivateOrReservedIpv4Bytes(mapped);
    }
    return false;
  }

  static bool _isAddressBlockedMetadata(InternetAddress addr) {
    if (addr.isLinkLocal) return true;
    final b = addr.rawAddress;
    if (addr.type == InternetAddressType.IPv4) {
      return _isBlockedMetadataIpv4Bytes(b);
    }
    if (addr.type == InternetAddressType.IPv6) {
      if (b.every((v) => v == 0)) return true; // ::
      // AWS IMDSv2 IPv6 (fd00:ec2::/32 in any zero-padded notation)
      if (b.length == 16 &&
          b[0] == 0xfd &&
          b[1] == 0x00 &&
          b[2] == 0x0e &&
          b[3] == 0xc2) {
        return true;
      }
      final mapped = _unwrapIpv4MappedIpv6(b);
      if (mapped != null) {
        return _isBlockedMetadataIpv4Bytes(mapped);
      }
    }
    return false;
  }

  static bool _isLoopbackOrPrivateHost(String host) {
    if (host == 'localhost' || host.endsWith('.local')) return true;
    final addr = InternetAddress.tryParse(host);
    if (addr == null) return false;
    return _isAddressLoopbackOrPrivate(addr);
  }

  static bool _isBlockedMetadataOrUnspecified(String host) {
    if (host == 'metadata.google.internal' ||
        host.endsWith('.metadata.google.internal') ||
        host == 'metadata') {
      return true;
    }
    if (_isNonCanonicalNumericHost(host)) return true;
    final addr = InternetAddress.tryParse(host);
    if (addr == null) return false;
    return _isAddressBlockedMetadata(addr);
  }

  static bool isSafeEndpoint(DjAiProvider provider, String rawUrl) {
    final uri = Uri.tryParse(rawUrl.trim());
    if (uri == null || uri.host.isEmpty) return false;
    final host = uri.host.toLowerCase().replaceAll(RegExp(r'\.+$'), '');
    if (host.isEmpty || _isBlockedMetadataOrUnspecified(host)) {
      return false;
    }
    if (provider == DjAiProvider.ollama) {
      if (uri.scheme == 'http') {
        return _isLoopbackOrPrivateHost(host);
      }
      return uri.scheme == 'https';
    }
    // Remote cloud providers require public HTTPS strictly (no loopback/private/ULA SSRF)
    if (uri.scheme != 'https') return false;
    if (_isLoopbackOrPrivateHost(host)) return false;
    return true;
  }

  static Future<bool> _verifyResolvedAddresses(
    DjAiProvider provider,
    String rawUrl,
  ) async {
    final uri = Uri.tryParse(rawUrl.trim());
    if (uri == null || uri.host.isEmpty) return false;
    final host = uri.host.toLowerCase().replaceAll(RegExp(r'\.+$'), '');
    final direct = InternetAddress.tryParse(host);
    if (direct != null) {
      if (_isAddressBlockedMetadata(direct)) return false;
      if (provider != DjAiProvider.ollama &&
          _isAddressLoopbackOrPrivate(direct)) {
        return false;
      }
      return true;
    }
    try {
      final addrs = await InternetAddress.lookup(host)
          .timeout(const Duration(seconds: 3));
      if (addrs.isEmpty) return false;
      for (final a in addrs) {
        if (_isAddressBlockedMetadata(a)) return false;
        if (provider != DjAiProvider.ollama && _isAddressLoopbackOrPrivate(a)) {
          return false;
        }
        if (provider == DjAiProvider.ollama &&
            uri.scheme == 'http' &&
            !_isAddressLoopbackOrPrivate(a)) {
          return false;
        }
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  static Future<http.Response> _postNoRedirect(
    http.Client client,
    Uri uri,
    Map<String, String> headers,
    String body,
  ) async {
    final req = http.Request('POST', uri)
      ..followRedirects = false
      ..headers.addAll(headers)
      ..body = body;
    final streamed = await client.send(req).timeout(const Duration(seconds: 6));
    return http.Response.fromStream(streamed);
  }

  static String _sanitizeOutput(String raw) {
    var clean = raw
        .replaceAll('\u2014', ', ')
        .replaceAll('\u2013', '-')
        .replaceAll(RegExp(r'[\r\n]+'), ' ')
        .replaceAll(RegExp(r'^["\x27`]+|["\x27`]+$'), '')
        .replaceAll(RegExp(r'\s{2,}'), ' ')
        .trim();
    if (clean.length > 220) {
      clean = '${clean.substring(0, 217).trimRight()}...';
    }
    return clean;
  }

  /// Generates a short bespoke DJ host intro using the user's configured AI provider.
  /// Returns `null` on timeout, network error, or disabled config.
  static Future<String?> generateCommentary({
    required DjAiConfig config,
    required String personaName,
    required String personaStyle,
    required String setTitle,
    required String firstTrack,
    required List<String> sampleTracks,
    required String tasteSummary,
    String? userPrompt,
    http.Client? client,
  }) async {
    if (!config.isConfigured) return null;
    final endpoint = config.effectiveEndpoint.replaceAll(RegExp(r'/+$'), '');
    if (!isSafeEndpoint(config.provider, endpoint)) return null;
    if (client == null &&
        !await _verifyResolvedAddresses(config.provider, endpoint)) {
      return null;
    }

    final prompt =
        'You are $personaName, a concise music DJ inside the Muse studio player. '
        'Style: $personaStyle. '
        'Write 1 to 2 natural, warm sentences (max 34 words, no emojis, no em dashes, no quotes) '
        'introducing this set.\n'
        'Set: $setTitle\n'
        'Opening track: $firstTrack\n'
        'Other tracks: ${sampleTracks.take(4).join(", ")}\n'
        'Listener profile: $tasteSummary\n'
        '${userPrompt != null && userPrompt.isNotEmpty ? "Listener request: $userPrompt\n" : ""}';

    final ownClient = client == null;
    final httpClient = client ?? http.Client();
    try {
      String? raw;
      switch (config.provider) {
        case DjAiProvider.off:
          return null;
        case DjAiProvider.ollama:
          final res = await _postNoRedirect(
            httpClient,
            Uri.parse('$endpoint/api/generate'),
            {'content-type': 'application/json'},
            jsonEncode({
              'model': config.effectiveModel,
              'prompt': prompt,
              'stream': false,
              'options': {'num_predict': 90, 'temperature': 0.8},
            }),
          );
          if (res.statusCode == 200) {
            final data = jsonDecode(res.body) as Map<String, dynamic>;
            raw = data['response']?.toString();
          }
          break;
        case DjAiProvider.gemini:
          final uri = Uri.parse(
            '$endpoint/v1beta/models/${Uri.encodeComponent(config.effectiveModel)}:generateContent',
          );
          final res = await _postNoRedirect(
            httpClient,
            uri,
            {
              'content-type': 'application/json',
              'x-goog-api-key': config.apiKey.trim(),
            },
            jsonEncode({
              'contents': [
                {
                  'parts': [
                    {'text': prompt},
                  ],
                },
              ],
              'generationConfig': {'maxOutputTokens': 90, 'temperature': 0.8},
            }),
          );
          if (res.statusCode == 200) {
            final data = jsonDecode(res.body) as Map<String, dynamic>;
            final candidates = data['candidates'] as List?;
            if (candidates != null && candidates.isNotEmpty) {
              final parts =
                  (candidates.first as Map)['content']?['parts'] as List?;
              if (parts != null && parts.isNotEmpty) {
                raw = (parts.first as Map)['text']?.toString();
              }
            }
          }
          break;
        case DjAiProvider.openai:
          final res = await _postNoRedirect(
            httpClient,
            Uri.parse('$endpoint/chat/completions'),
            {
              'content-type': 'application/json',
              'authorization': 'Bearer ${config.apiKey.trim()}',
            },
            jsonEncode({
              'model': config.effectiveModel,
              'max_tokens': 90,
              'temperature': 0.8,
              'messages': [
                {'role': 'user', 'content': prompt},
              ],
            }),
          );
          if (res.statusCode == 200) {
            final data = jsonDecode(res.body) as Map<String, dynamic>;
            final choices = data['choices'] as List?;
            if (choices != null && choices.isNotEmpty) {
              raw = ((choices.first as Map)['message'] as Map?)?['content']
                  ?.toString();
            }
          }
          break;
      }
      if (raw == null || raw.trim().isEmpty) return null;
      final cleaned = _sanitizeOutput(raw);
      return cleaned.length >= 12 ? cleaned : null;
    } catch (_) {
      return null;
    } finally {
      if (ownClient) httpClient.close();
    }
  }
}
