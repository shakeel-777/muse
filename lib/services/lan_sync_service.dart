import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:http/http.dart' as http;

import 'youtube_service.dart';

class LanSyncReport {
  final int playlistsMerged;
  final int tracksAdded;
  final int likedAdded;
  final int audioFilesDownloaded;

  const LanSyncReport({
    required this.playlistsMerged,
    required this.tracksAdded,
    required this.likedAdded,
    required this.audioFilesDownloaded,
  });
}

/// Zero-cloud local Wi-Fi sync between Laptop and Phone using dart:io HttpServer.
/// Protected by a 6-digit PIN, constant-time verification, per-IP rate limiting,
/// streaming body/file size limits, canonical path confinement, and idle timeout.
class LanSyncService {
  static const int defaultPort = 47892;
  static const int _maxMergeBodyBytes = 2 * 1024 * 1024; // 2 MB
  static const int _maxTransferFileBytes = 150 * 1024 * 1024; // 150 MB
  static const int _maxFailuresPerIp = 5;
  static const int _maxGlobalFailures = 15;
  static const Duration _ipLockoutDuration = Duration(seconds: 60);
  static const Duration _idleTimeout = Duration(minutes: 15);

  HttpServer? _server;
  String? _pin;
  int _port = defaultPort;
  String _hostAddress = '';
  List<String> _allAddresses = const [];
  bool _starting = false;
  Timer? _idleTimer;
  int _globalAuthFailures = 0;
  final Map<String, ({int failures, DateTime? blockedUntil})> _ipAuthState = {};
  void Function()? _onStopped;

  bool get isRunning => _server != null;
  String get pin => _pin ?? '';
  int get port => _port;
  String get address =>
      _hostAddress.isEmpty ? '127.0.0.1:$_port' : '$_hostAddress:$_port';
  List<String> get alternateAddresses => _allAddresses
      .where((ip) => ip != _hostAddress)
      .map((ip) => '$ip:$_port')
      .toList();

  static bool isPrivateOrLoopbackHost(String rawHost) {
    final host = rawHost.trim().toLowerCase().replaceAll(RegExp(r'\.+$'), '');
    if (host == 'localhost' || host == '127.0.0.1' || host == '::1') {
      return true;
    }
    if (host.startsWith('::ffff:')) {
      return isPrivateOrLoopbackHost(host.substring(7));
    }
    return _isPrivateLanIpv4(host);
  }

  static bool _isSafeMediaFileName(String name) {
    if (name.isEmpty ||
        name.length > 200 ||
        name.startsWith('.') ||
        name.contains('/') ||
        name.contains('\\') ||
        name.contains('..') ||
        RegExp(r'[:<>"|?*]').hasMatch(name)) {
      return false;
    }
    for (final unit in name.codeUnits) {
      if (unit < 0x20 || unit == 0x7f) return false;
    }
    final lower = name.toLowerCase();
    return lower.endsWith('.jpg') ||
        supportedAudioExtensions.any((ext) => lower.endsWith('.$ext'));
  }

  static String _basename(String path) =>
      path.replaceAll('\\', '/').split('/').last;

  static bool _isPrivateLanIpv4(String ip) {
    final parts = ip.split('.');
    if (parts.length != 4) return false;
    for (final p in parts) {
      if (p.isEmpty || (p.length > 1 && p.startsWith('0'))) return false;
    }
    final a = int.tryParse(parts[0]);
    final b = int.tryParse(parts[1]);
    final c = int.tryParse(parts[2]);
    final d = int.tryParse(parts[3]);
    if (a == null || b == null || c == null || d == null) return false;
    if (a < 0 ||
        a > 255 ||
        b < 0 ||
        b > 255 ||
        c < 0 ||
        c > 255 ||
        d < 0 ||
        d > 255) {
      return false;
    }
    if (a == 10) return true;
    if (a == 192 && b == 168) return true;
    if (a == 172 && b >= 16 && b <= 31) return true;
    return false;
  }

  static bool _isVirtualInterface(String name) {
    final n = name.toLowerCase();
    const virtualPrefixes = [
      'virbr',
      'docker',
      'br-',
      'veth',
      'podman',
      'tun',
      'tap',
      'wg',
      'tailscale',
      'vboxnet',
      'vmnet',
      'cni',
      'flannel',
      'kube',
      'lo',
    ];
    if (virtualPrefixes.any(n.startsWith)) return true;
    const virtualSubstrings = [
      'vethernet',
      'hyper-v',
      'wsl',
      'virtualbox',
      'vmware',
      'loopback',
      'nordlynx',
      'zerotier',
      'hamachi',
    ];
    return virtualSubstrings.any(n.contains);
  }

  /// Returns all private LAN IPv4 addresses sorted with Wi-Fi / physical NICs first.
  static Future<List<String>> detectLocalIps() async {
    try {
      final ifaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      final preferred = <String>[];
      final fallback = <String>[];
      for (final iface in ifaces) {
        if (_isVirtualInterface(iface.name)) continue;
        final lower = iface.name.toLowerCase();
        final isWifi =
            lower.startsWith('wl') ||
            lower.startsWith('ap') ||
            lower.startsWith('en0') ||
            lower.contains('wi-fi') ||
            lower.contains('wireless') ||
            lower.contains('wlan');
        for (final addr in iface.addresses) {
          final ip = addr.address;
          if (_isPrivateLanIpv4(ip)) {
            if (isWifi) {
              preferred.add(ip);
            } else {
              fallback.add(ip);
            }
          }
        }
      }
      final combined = <String>{...preferred, ...fallback}.toList();
      if (combined.isNotEmpty) return combined;
    } catch (_) {}
    return const ['127.0.0.1'];
  }

  /// Normalizes forgiving user input into canonical `(hostAndPort, pin)`.
  /// Handles pasted `"192.168.1.10:47892 PIN 123456"`, missing port
  /// (`"192.168.1.10"` -> `"192.168.1.10:47892"`), spaces, or an accidental
  /// dot instead of colon (`"192.168.1.10.47892"` -> `"192.168.1.10:47892"`).
  static ({String hostAndPort, String? extractedPin}) parsePeerInput(
    String rawHost, {
    String? rawPin,
  }) {
    var text = rawHost.trim();
    String? extractedPin = rawPin?.trim();

    final pinMatch = RegExp(
      r'\bpin[\s:=-]*(\d{6})\b',
      caseSensitive: false,
    ).firstMatch(text);
    if (pinMatch != null) {
      extractedPin ??= pinMatch.group(1);
      if (extractedPin == null || extractedPin.isEmpty) {
        extractedPin = pinMatch.group(1);
      }
      text = text.replaceFirst(pinMatch.group(0)!, '').trim();
    }

    text = text.replaceFirst(RegExp(r'^https?://', caseSensitive: false), '');
    text = text.replaceAll(RegExp(r'/+$'), '').trim();

    // Fix space-separated IP and port ("192.168.1.10 47892" or "192.168.1.10 :47892")
    text = text.replaceAll(RegExp(r'\s*:\s*'), ':');
    final spacePort = RegExp(r'^(\d{1,3}(?:\.\d{1,3}){3})\s+(\d{2,5})$')
        .firstMatch(text);
    if (spacePort != null) {
      text = '${spacePort.group(1)}:${spacePort.group(2)}';
    }

    // Fix accidental 5th dot segment on mobile keyboards ("192.168.1.10.47892")
    final dotPort = RegExp(r'^(\d{1,3}(?:\.\d{1,3}){3})\.(\d{2,5})$')
        .firstMatch(text);
    if (dotPort != null) {
      text = '${dotPort.group(1)}:${dotPort.group(2)}';
    }

    // Fix omitted colon directly before default port ("192.168.1.1047892")
    final gluedPort = RegExp(r'^(\d{1,3}(?:\.\d{1,3}){2}\.)(\d{1,3})(47892)$')
        .firstMatch(text);
    if (gluedPort != null) {
      final lastOctet = int.tryParse(gluedPort.group(2)!);
      if (lastOctet != null && lastOctet >= 0 && lastOctet <= 255) {
        text = '${gluedPort.group(1)}$lastOctet:${gluedPort.group(3)}';
      }
    }

    // Default port to 47892 when omitted on bare IPv4 or localhost
    if (RegExp(r'^\d{1,3}(?:\.\d{1,3}){3}$').hasMatch(text) ||
        text == 'localhost') {
      text = '$text:$defaultPort';
    }

    return (
      hostAndPort: text,
      extractedPin: (extractedPin != null && extractedPin.isNotEmpty)
          ? extractedPin
          : null,
    );
  }

  /// Validates that [hostAndPort] parses into a clean host and TCP port.
  static bool isValidHostAndPort(String hostAndPort) {
    final trimmed = hostAndPort.trim();
    if (trimmed.isEmpty || trimmed.contains(RegExp(r'\s'))) return false;
    final uri = Uri.tryParse('http://$trimmed');
    if (uri == null || uri.host.isEmpty || uri.port <= 0 || uri.port > 65535) {
      return false;
    }
    if (uri.path.isNotEmpty || uri.hasQuery || uri.hasFragment) return false;
    if (RegExp(r'^\d+(?:\.\d+)+$').hasMatch(uri.host)) {
      final octets = uri.host.split('.');
      if (octets.length != 4) return false;
      for (final o in octets) {
        if (o.isEmpty || (o.length > 1 && o.startsWith('0'))) return false;
        final v = int.tryParse(o);
        if (v == null || v < 0 || v > 255) return false;
      }
    }
    return true;
  }

  void _resetIdleTimer() {
    _idleTimer?.cancel();
    _idleTimer = Timer(_idleTimeout, () {
      stopServer();
    });
  }

  Future<void> startServer({
    required Map<String, dynamic> Function() getManifest,
    required Future<Map<String, int>> Function(Map<String, dynamic>) onMerge,
    required Future<String> Function() getMusicDirectory,
    void Function()? onStopped,
    int preferredPort = defaultPort,
  }) async {
    if (_starting) return;
    _starting = true;
    try {
      await stopServer();
      _onStopped = onStopped;
      final rng = Random.secure();
      _pin = (100000 + rng.nextInt(900000)).toString();
      _globalAuthFailures = 0;
      _ipAuthState.clear();
      _allAddresses = await detectLocalIps();
      _hostAddress = _allAddresses.first;

      try {
        _server = await HttpServer.bind(InternetAddress.anyIPv4, preferredPort);
      } catch (_) {
        _server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
      }
      _port = _server!.port;
      _resetIdleTimer();

      _server!.listen((req) async {
        try {
          final remoteIp =
              req.connectionInfo?.remoteAddress.address ?? 'unknown';
          if (!isPrivateOrLoopbackHost(remoteIp)) {
            req.response.statusCode = HttpStatus.forbidden;
            await req.response.close();
            return;
          }
          final now = DateTime.now();
          if (_ipAuthState.length > 256) {
            _ipAuthState.removeWhere(
              (_, st) =>
                  st.blockedUntil == null || now.isAfter(st.blockedUntil!),
            );
            if (_ipAuthState.length > 256) _ipAuthState.clear();
          }
          final ipState = _ipAuthState[remoteIp];
          if (ipState?.blockedUntil != null &&
              now.isBefore(ipState!.blockedUntil!)) {
            req.response
              ..statusCode = HttpStatus.tooManyRequests
              ..headers.contentType = ContentType.json
              ..write(
                jsonEncode({
                  'error': 'Too many invalid PIN attempts. Try again shortly.',
                }),
              );
            await req.response.close();
            return;
          }

          final suppliedPin = (req.headers.value('x-muse-pin') ?? '').trim();
          final activePin = _pin ?? '';
          if (activePin.isEmpty ||
              _globalAuthFailures >= _maxGlobalFailures ||
              !constantTimeEquals(suppliedPin, activePin)) {
            _globalAuthFailures++;
            final hitGlobalCap = _globalAuthFailures >= _maxGlobalFailures;
            if (hitGlobalCap) {
              _pin = null;
            }
            final prevFails = ipState?.failures ?? 0;
            final nextFails = prevFails + 1;
            _ipAuthState[remoteIp] = (
              failures: nextFails,
              blockedUntil: nextFails >= _maxFailuresPerIp
                  ? now.add(_ipLockoutDuration)
                  : null,
            );
            req.response
              ..statusCode = HttpStatus.unauthorized
              ..headers.contentType = ContentType.json
              ..write(jsonEncode({'error': 'Invalid pairing PIN'}));
            await req.response.close();
            if (hitGlobalCap) {
              await stopServer();
            }
            return;
          }

          // Valid PIN resets per-IP lockout state and extends idle timer post-auth
          _ipAuthState.remove(remoteIp);
          _resetIdleTimer();

          final path = req.uri.path;
          if (req.method == 'GET' && path == '/api/manifest') {
            final musicDir = await getMusicDirectory();
            final dir = Directory(musicDir);
            final files = <String>[];
            if (await dir.exists()) {
              await for (final entity in dir.list(followLinks: false)) {
                if (entity is File &&
                    !await FileSystemEntity.isLink(entity.path)) {
                  final name = _basename(entity.path);
                  if (_isSafeMediaFileName(name)) {
                    files.add(name);
                  }
                }
              }
            }
            final payload = Map<String, dynamic>.from(getManifest());
            payload['files'] = files;
            req.response
              ..statusCode = HttpStatus.ok
              ..headers.contentType = ContentType.json
              ..write(jsonEncode(payload));
            await req.response.close();
            return;
          }

          if (req.method == 'POST' && path == '/api/merge') {
            final bytes = <int>[];
            bool tooLarge = false;
            await for (final chunk in req) {
              if (bytes.length + chunk.length > _maxMergeBodyBytes) {
                tooLarge = true;
                break;
              }
              bytes.addAll(chunk);
            }
            if (tooLarge) {
              req.response
                ..statusCode = HttpStatus.requestEntityTooLarge
                ..headers.contentType = ContentType.json
                ..write(jsonEncode({'error': 'Sync payload too large'}));
              await req.response.close();
              return;
            }
            final rawBody = utf8.decode(bytes, allowMalformed: true);
            final decoded = jsonDecode(rawBody);
            if (decoded is! Map<String, dynamic>) {
              req.response
                ..statusCode = HttpStatus.badRequest
                ..headers.contentType = ContentType.json
                ..write(jsonEncode({'error': 'Invalid JSON manifest'}));
              await req.response.close();
              return;
            }
            final stats = await onMerge(decoded);
            req.response
              ..statusCode = HttpStatus.ok
              ..headers.contentType = ContentType.json
              ..write(jsonEncode(stats));
            await req.response.close();
            return;
          }

          if (req.method == 'GET' && path == '/api/file') {
            final name = req.uri.queryParameters['name'] ?? '';
            if (!_isSafeMediaFileName(name)) {
              req.response.statusCode = HttpStatus.badRequest;
              await req.response.close();
              return;
            }
            final musicDir = await getMusicDirectory();
            final file = File('$musicDir${Platform.pathSeparator}$name');
            if (!await file.exists() ||
                await FileSystemEntity.isLink(file.path)) {
              req.response.statusCode = HttpStatus.notFound;
              await req.response.close();
              return;
            }
            final canonicalRoot = await Directory(musicDir)
                .resolveSymbolicLinks();
            final canonicalFile = await file.resolveSymbolicLinks();
            if (!canonicalFile.startsWith(
              '$canonicalRoot${Platform.pathSeparator}',
            )) {
              req.response.statusCode = HttpStatus.forbidden;
              await req.response.close();
              return;
            }
            req.response
              ..statusCode = HttpStatus.ok
              ..headers.contentLength = await file.length()
              ..headers.contentType = ContentType.binary;
            await req.response.addStream(file.openRead());
            await req.response.close();
            return;
          }

          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
        } catch (_) {
          try {
            req.response.statusCode = HttpStatus.internalServerError;
            await req.response.close();
          } catch (_) {}
        }
      });
    } finally {
      _starting = false;
    }
  }

  Future<void> stopServer() async {
    _idleTimer?.cancel();
    _idleTimer = null;
    final s = _server;
    _server = null;
    _pin = null;
    final cb = _onStopped;
    _onStopped = null;
    if (s != null) {
      try {
        await s.close(force: true);
      } catch (_) {}
      cb?.call();
    }
  }

  /// Syncs playlists, liked songs, synced URLs, and optionally offline audio files
  /// against another Muse device running [startServer] on the same Wi-Fi network.
  static Future<LanSyncReport> syncWithPeer({
    required String hostAndPort,
    required String pin,
    required Map<String, dynamic> localManifest,
    required Future<Map<String, int>> Function(Map<String, dynamic>) onMerge,
    required bool transferAudioFiles,
    void Function(String status, double progress)? onProgress,
    String? localMusicDirOverride,
  }) async {
    final normalized = parsePeerInput(hostAndPort, rawPin: pin);
    final cleanHostPort = normalized.hostAndPort;
    final cleanPin = (normalized.extractedPin ?? pin).trim();
    if (cleanHostPort.isEmpty) {
      throw const FormatException(
        'Enter host address (e.g. 192.168.1.42:47892).',
      );
    }

    final parsedUri = Uri.tryParse('http://$cleanHostPort');
    if (parsedUri == null ||
        parsedUri.host.isEmpty ||
        !parsedUri.hasPort ||
        !isValidHostAndPort(cleanHostPort) ||
        !isPrivateOrLoopbackHost(parsedUri.host)) {
      throw const FormatException(
        'Enter a private local Wi-Fi IP:Port (e.g. 192.168.1.10:47892).',
      );
    }
    final base = 'http://${parsedUri.host}:${parsedUri.port}';
    final headers = {'x-muse-pin': cleanPin};
    final client = http.Client();

    Future<http.Response> sendNoRedirect(
      String method,
      Uri uri, {
      Map<String, String>? extraHeaders,
      String? body,
    }) async {
      final req = http.Request(method, uri)
        ..followRedirects = false
        ..headers.addAll(headers);
      if (extraHeaders != null) req.headers.addAll(extraHeaders);
      if (body != null) req.body = body;
      final streamed = await client
          .send(req)
          .timeout(const Duration(seconds: 10));
      return http.Response.fromStream(streamed);
    }

    try {
      onProgress?.call(
        'Connecting to ${parsedUri.host}:${parsedUri.port}...',
        0.05,
      );
      final manifestRes = await sendNoRedirect(
        'GET',
        Uri.parse('$base/api/manifest'),
      );

      if (manifestRes.statusCode == 401) {
        throw Exception(
          'Wrong pairing PIN. Check the 6-digit PIN on the host device.',
        );
      }
      if (manifestRes.statusCode == 429) {
        throw Exception(
          'Too many wrong PIN attempts. Wait 60 seconds and try again.',
        );
      }
      if (manifestRes.statusCode != 200) {
        throw Exception('Peer returned HTTP ${manifestRes.statusCode}.');
      }

      final remoteDecoded = jsonDecode(manifestRes.body);
      if (remoteDecoded is! Map<String, dynamic>) {
        throw Exception('Unexpected manifest response from peer.');
      }

      onProgress?.call('Merging playlists and liked songs...', 0.25);
      final mergeStats = await onMerge(remoteDecoded);

      final mergeRes = await sendNoRedirect(
        'POST',
        Uri.parse('$base/api/merge'),
        extraHeaders: {'content-type': 'application/json'},
        body: jsonEncode(localManifest),
      );
      if (mergeRes.statusCode != 200) {
        throw Exception(
          'Peer rejected library merge (HTTP ${mergeRes.statusCode}).',
        );
      }

      int filesDownloaded = 0;
      if (transferAudioFiles) {
        final remoteFiles = (remoteDecoded['files'] as List? ?? const [])
            .whereType<String>()
            .toList();
        final musicDir = localMusicDirOverride ?? await getMusicDir();
        final missing = <String>[];
        for (final name in remoteFiles) {
          if (!_isSafeMediaFileName(name)) continue;
          final f = File('$musicDir${Platform.pathSeparator}$name');
          if (!f.existsSync() || f.lengthSync() == 0) {
            missing.add(name);
          }
        }

        for (int i = 0; i < missing.length; i++) {
          final name = missing[i];
          onProgress?.call(
            'Transferring ${i + 1}/${missing.length}: $name',
            0.3 + 0.7 * ((i + 1) / missing.length),
          );
          final fileUri = Uri.parse(
            '$base/api/file?name=${Uri.encodeQueryComponent(name)}',
          );
          final partFile = File(
            '$musicDir${Platform.pathSeparator}$name.${DateTime.now().microsecondsSinceEpoch}.part',
          );
          final outFile = File('$musicDir${Platform.pathSeparator}$name');
          IOSink? sink;
          int written = 0;
          int sinceFlush = 0;
          try {
            final req = http.Request('GET', fileUri)
              ..followRedirects = false
              ..headers.addAll(headers);
            final streamed = await client
                .send(req)
                .timeout(const Duration(seconds: 30));
            if (streamed.statusCode != 200) {
              await streamed.stream.drain<void>().catchError((_) {});
              continue;
            }

            final expectedLen = streamed.contentLength;
            if (expectedLen != null && expectedLen > _maxTransferFileBytes) {
              await streamed.stream.drain<void>().catchError((_) {});
              continue;
            }

            sink = partFile.openWrite();
            await for (final chunk in streamed.stream.timeout(
              const Duration(seconds: 30),
            )) {
              written += chunk.length;
              sinceFlush += chunk.length;
              if (written > _maxTransferFileBytes) {
                throw Exception('File exceeded size limit');
              }
              sink.add(chunk);
              if (sinceFlush >= 1024 * 1024) {
                sinceFlush = 0;
                await sink.flush();
              }
            }
            await sink.flush();
            await sink.close();
            sink = null;

            final complete =
                written > 0 && (expectedLen == null || written == expectedLen);
            if (complete && await partFile.exists()) {
              await safeReplaceFile(partFile, outFile.path);
              if (!name.toLowerCase().endsWith('.jpg')) {
                filesDownloaded++;
              }
            } else if (await partFile.exists()) {
              await partFile.delete();
            }
          } catch (_) {
            if (sink != null) {
              try {
                await sink.close();
              } catch (_) {}
            }
            if (await partFile.exists()) {
              try {
                await partFile.delete();
              } catch (_) {}
            }
          }
        }
      }

      onProgress?.call('Sync complete', 1.0);
      return LanSyncReport(
        playlistsMerged: mergeStats['playlists'] ?? 0,
        tracksAdded: mergeStats['tracks'] ?? 0,
        likedAdded: mergeStats['liked'] ?? 0,
        audioFilesDownloaded: filesDownloaded,
      );
    } finally {
      client.close();
    }
  }
}
