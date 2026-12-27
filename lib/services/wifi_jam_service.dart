import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'lan_sync_service.dart';
import 'youtube_service.dart';

typedef JamStateProvider = Map<String, dynamic> Function();
typedef JamSearchProvider = Future<List<Map<String, String>>> Function(
  String query,
);
typedef JamQueueCallback = bool Function(String entry, String guestName);
typedef JamVoteCallback = int Function(String entry, String guestId);

/// PIN-protected zero-install Wi-Fi Jam server ("Local Wi-Fi Jam").
/// Friends on the same Wi-Fi or mobile hotspot open `http://<host-ip>:47893`
/// in any phone browser to view Now Playing, upvote upcoming tracks, and
/// request songs directly onto the host speaker.
class WiFiJamService {
  static const int defaultPort = 47893;
  static const int _maxBodyBytes = 16 * 1024;
  static const int _maxWrongPinAttempts = 5;
  static const int _maxGlobalWrongPinAttempts = 15;
  static const Duration _lockoutDuration = Duration(seconds: 60);
  static const Duration _idleTimeout = Duration(minutes: 30);

  HttpServer? _server;
  bool _starting = false;
  String _pin = '';
  int _port = defaultPort;
  List<String> _ips = [];
  int _guestRequestCount = 0;
  int _globalWrongPinCount = 0;
  int _lastReportedGuestCount = 0;
  void Function()? _onStopped;
  final Map<String, DateTime> _activeGuests = {};
  final Map<String, int> _failedPinCounts = {};
  final Map<String, DateTime> _lockedUntil = {};
  final Map<String, List<DateTime>> _queueRateWindow = {};
  final Map<String, List<DateTime>> _searchRateWindow = {};
  final Map<String, List<DateTime>> _voteRateWindow = {};
  Timer? _idleTimer;

  bool get isRunning => _server != null;
  String get pin => _pin;
  int get port => _port;
  List<String> get ips => List.unmodifiable(_ips);
  int get guestRequestCount => _guestRequestCount;

  int get activeGuestCount {
    final cutoff = DateTime.now().subtract(const Duration(seconds: 45));
    _activeGuests.removeWhere((_, seen) => seen.isBefore(cutoff));
    return _activeGuests.length;
  }

  String get primaryUrl => _ips.isNotEmpty
      ? 'http://${_ips.first}:$_port'
      : 'http://127.0.0.1:$_port';

  static String _generatePin() {
    final rng = Random.secure();
    return List.generate(6, (_) => rng.nextInt(10)).join();
  }

  bool _allowRate(
    Map<String, List<DateTime>> bucket,
    String ip, {
    required int maxPerMinute,
  }) {
    final now = DateTime.now();
    if (bucket.length > 256) {
      bucket.removeWhere(
        (_, stamps) => stamps.every((t) => now.difference(t).inSeconds >= 60),
      );
      if (bucket.length > 256) bucket.clear();
    }
    final recent = (bucket[ip] ?? [])
        .where((t) => now.difference(t).inSeconds < 60)
        .toList();
    if (recent.length >= maxPerMinute) return false;
    recent.add(now);
    bucket[ip] = recent;
    return true;
  }

  void _touchIdleTimer() {
    _idleTimer?.cancel();
    _idleTimer = Timer(_idleTimeout, () {
      stop();
    });
  }

  Future<void> start({
    required JamStateProvider getState,
    required JamSearchProvider onSearch,
    required JamQueueCallback onQueueTrack,
    required JamVoteCallback onVoteTrack,
    void Function()? onActivity,
    void Function()? onStopped,
    int preferredPort = defaultPort,
  }) async {
    if (_starting) return;
    _starting = true;
    try {
      await stop();
      _onStopped = onStopped;
      _pin = _generatePin();
      _guestRequestCount = 0;
      _globalWrongPinCount = 0;
      _lastReportedGuestCount = 0;
      _activeGuests.clear();
      _failedPinCounts.clear();
      _lockedUntil.clear();
      _queueRateWindow.clear();
      _searchRateWindow.clear();
      _voteRateWindow.clear();
      _ips = await LanSyncService.detectLocalIps();

      try {
        _server = await HttpServer.bind(InternetAddress.anyIPv4, preferredPort);
      } catch (_) {
        _server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
      }
      _port = _server!.port;
      _touchIdleTimer();

      _server!.listen((req) {
        _handleRequest(
          req,
          getState: getState,
          onSearch: onSearch,
          onQueueTrack: onQueueTrack,
          onVoteTrack: onVoteTrack,
          onActivity: onActivity,
        );
      }, onError: (_) {});
    } finally {
      _starting = false;
    }
  }

  Future<void> stop() async {
    _idleTimer?.cancel();
    _idleTimer = null;
    final s = _server;
    _server = null;
    _pin = '';
    _activeGuests.clear();
    _lastReportedGuestCount = 0;
    final cb = _onStopped;
    _onStopped = null;
    if (s != null) {
      try {
        await s.close(force: true);
      } catch (_) {}
      cb?.call();
    }
  }

  Future<void> _handleRequest(
    HttpRequest req, {
    required JamStateProvider getState,
    required JamSearchProvider onSearch,
    required JamQueueCallback onQueueTrack,
    required JamVoteCallback onVoteTrack,
    void Function()? onActivity,
  }) async {
    final res = req.response;
    res.headers.set('X-Content-Type-Options', 'nosniff');
    res.headers.set('Cache-Control', 'no-store');
    final ip = req.connectionInfo?.remoteAddress.address ?? 'unknown';

    try {
      if (_server == null ||
          _pin.isEmpty ||
          _globalWrongPinCount >= _maxGlobalWrongPinAttempts) {
        res.statusCode = HttpStatus.serviceUnavailable;
        await res.close();
        return;
      }
      if (!LanSyncService.isPrivateOrLoopbackHost(ip)) {
        res.statusCode = HttpStatus.forbidden;
        await res.close();
        return;
      }
      final path = req.uri.path;
      if (req.method == 'GET' && (path == '/' || path == '/jam')) {
        res.statusCode = HttpStatus.ok;
        res.headers.contentType = ContentType.html;
        res.write(_jamWebPageHtml);
        await res.close();
        return;
      }

      // Prune stale lockout / failure maps periodically
      final now = DateTime.now();
      if (_lockedUntil.length > 256) {
        _lockedUntil.removeWhere((_, until) => now.isAfter(until));
      }
      if (_failedPinCounts.length > 256) {
        _failedPinCounts.clear();
      }

      // Check per-IP brute-force lockout
      final locked = _lockedUntil[ip];
      if (locked != null && now.isBefore(locked)) {
        res.statusCode = 429;
        res.headers.contentType = ContentType.json;
        res.write(
          jsonEncode({'error': 'Too many wrong PIN attempts. Wait 60s.'}),
        );
        await res.close();
        return;
      }

      final suppliedPin = (req.headers.value('x-muse-pin') ?? '').trim();
      final activePin = _pin;
      if (activePin.isEmpty ||
          _globalWrongPinCount >= _maxGlobalWrongPinAttempts ||
          !constantTimeEquals(suppliedPin, activePin)) {
        _globalWrongPinCount++;
        final hitCap = _globalWrongPinCount >= _maxGlobalWrongPinAttempts;
        if (hitCap) {
          _pin = '';
        }
        final fails = (_failedPinCounts[ip] ?? 0) + 1;
        _failedPinCounts[ip] = fails;
        if (fails >= _maxWrongPinAttempts) {
          _lockedUntil[ip] = now.add(_lockoutDuration);
          _failedPinCounts[ip] = 0;
        }
        res.statusCode = HttpStatus.unauthorized;
        res.headers.contentType = ContentType.json;
        res.write(jsonEncode({'error': 'Invalid Jam PIN'}));
        await res.close();
        if (hitCap) {
          await stop();
        }
        return;
      }
      _failedPinCounts.remove(ip);
      _activeGuests[ip] = now;
      final currentGuests = activeGuestCount;
      if (currentGuests != _lastReportedGuestCount) {
        _lastReportedGuestCount = currentGuests;
        onActivity?.call();
      }

      if (req.method == 'GET' && path == '/api/state') {
        final state = Map<String, dynamic>.from(getState());
        state['guestsCount'] = currentGuests;
        state['guestRequests'] = _guestRequestCount;
        res.statusCode = HttpStatus.ok;
        res.headers.contentType = ContentType.json;
        res.write(jsonEncode(state));
        await res.close();
        return;
      }

      if (req.method == 'GET' && path == '/api/search') {
        if (!_allowRate(_searchRateWindow, ip, maxPerMinute: 20)) {
          res.statusCode = 429;
          res.headers.contentType = ContentType.json;
          res.write(
            jsonEncode({'error': 'Search rate limit reached. Wait a moment.'}),
          );
          await res.close();
          return;
        }
        _touchIdleTimer();
        final q = (req.uri.queryParameters['q'] ?? '').trim();
        if (q.length < 2 || q.length > 100) {
          res.statusCode = HttpStatus.ok;
          res.headers.contentType = ContentType.json;
          res.write(jsonEncode({'results': const <Object>[]}));
          await res.close();
          return;
        }
        final results = await onSearch(q);
        res.statusCode = HttpStatus.ok;
        res.headers.contentType = ContentType.json;
        res.write(jsonEncode({'results': results}));
        await res.close();
        return;
      }

      if (req.method == 'POST' &&
          (path == '/api/queue' || path == '/api/vote')) {
        final bodyBytes = <int>[];
        await for (final chunk in req) {
          bodyBytes.addAll(chunk);
          if (bodyBytes.length > _maxBodyBytes) {
            res.statusCode = HttpStatus.requestEntityTooLarge;
            await res.close();
            return;
          }
        }
        final decoded = jsonDecode(utf8.decode(bodyBytes));
        if (decoded is! Map) {
          res.statusCode = HttpStatus.badRequest;
          await res.close();
          return;
        }

        if (path == '/api/queue') {
          if (!_allowRate(_queueRateWindow, ip, maxPerMinute: 15)) {
            res.statusCode = 429;
            res.headers.contentType = ContentType.json;
            res.write(
              jsonEncode({'error': 'Rate limit reached. Try again shortly.'}),
            );
            await res.close();
            return;
          }
          final entry = (decoded['entry'] ?? '').toString().trim();
          final guest = (decoded['guest'] ?? 'Guest').toString().trim();
          if (entry.isEmpty || entry.length > 260) {
            res.statusCode = HttpStatus.badRequest;
            await res.close();
            return;
          }
          final safeGuest = guest.isEmpty
              ? 'Guest'
              : (guest.length > 24 ? guest.substring(0, 24) : guest);
          _touchIdleTimer();
          final accepted = onQueueTrack(entry, safeGuest);
          if (accepted) {
            _guestRequestCount++;
            onActivity?.call();
          }
          res.statusCode = accepted ? HttpStatus.ok : HttpStatus.badRequest;
          res.headers.contentType = ContentType.json;
          res.write(jsonEncode({'ok': accepted}));
          await res.close();
          return;
        }

        if (path == '/api/vote') {
          if (!_allowRate(_voteRateWindow, ip, maxPerMinute: 30)) {
            res.statusCode = 429;
            res.headers.contentType = ContentType.json;
            res.write(jsonEncode({'error': 'Vote rate limit reached.'}));
            await res.close();
            return;
          }
          final entry = (decoded['entry'] ?? '').toString().trim();
          final rawGid = (decoded['guestId'] ?? '').toString().trim();
          final safeGid = rawGid.length > 24 ? rawGid.substring(0, 24) : rawGid;
          final voterKey = safeGid.isEmpty ? ip : '$ip:$safeGid';
          if (entry.isEmpty || entry.length > 260) {
            res.statusCode = HttpStatus.badRequest;
            await res.close();
            return;
          }
          _touchIdleTimer();
          final votes = onVoteTrack(entry, voterKey);
          onActivity?.call();
          res.statusCode = HttpStatus.ok;
          res.headers.contentType = ContentType.json;
          res.write(jsonEncode({'votes': votes}));
          await res.close();
          return;
        }
      }

      res.statusCode = HttpStatus.notFound;
      await res.close();
    } catch (_) {
      try {
        res.statusCode = HttpStatus.internalServerError;
        await res.close();
      } catch (_) {}
    }
  }

  static const String _jamWebPageHtml = '''<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1">
<title>Muse Wi-Fi Jam</title>
<style>
  :root{--bg:#0A0A0E;--surface:#15151C;--elev:#20202A;--border:#2B2B36;--ink:#F8F8FA;--muted:#9B9BA8;--amber:#F5B73B;--teal:#34D399;--coral:#F45B7A}
  *{box-sizing:border-box;font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,sans-serif}
  body{margin:0;background:var(--bg);color:var(--ink);padding:16px;max-width:520px;margin-inline:auto}
  .card{background:var(--surface);border:1px solid var(--border);border-radius:16px;padding:16px;margin-bottom:14px}
  h1{font-size:20px;margin:0 0 4px;letter-spacing:-.4px}
  .sub{font-size:12.5px;color:var(--muted)}
  .pill{display:inline-block;padding:3px 9px;border-radius:999px;font-size:11px;font-weight:700;background:rgba(245,183,59,.18);color:var(--amber)}
  .row{display:flex;gap:8px;align-items:center}
  input{width:100%;padding:11px 13px;border-radius:11px;border:1px solid var(--border);background:var(--elev);color:var(--ink);font-size:14px;outline:none}
  input:focus{border-color:var(--amber)}
  button{border:none;border-radius:999px;padding:10px 16px;font-weight:700;font-size:13px;cursor:pointer;background:var(--amber);color:#11100C;white-space:nowrap}
  button.sec{background:var(--elev);color:var(--ink);border:1px solid var(--border);padding:7px 12px;font-size:12px}
  button:disabled{opacity:.5}
  .track{display:flex;align-items:center;gap:10px;padding:10px 0;border-bottom:1px solid var(--border)}
  .track:last-child{border-bottom:none}
  .tinfo{flex:1;min-width:0}
  .ttitle{font-size:14px;font-weight:600;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
  .tartist{font-size:12px;color:var(--muted);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
  .err{color:var(--coral);font-size:12.5px;margin-top:8px}
  .ok{color:var(--teal);font-size:12.5px;margin-top:8px}
  .hide{display:none}
</style>
</head>
<body>
<div class="card">
  <div class="row" style="justify-content:space-between">
    <div>
      <h1>Muse Wi-Fi Jam</h1>
      <div class="sub" id="statusLine">Local party queue over Wi-Fi</div>
    </div>
    <span class="pill" id="guestPill">LIVE</span>
  </div>
</div>

<div class="card" id="pinCard">
  <div style="font-weight:700;margin-bottom:8px">Enter 6-digit Jam PIN</div>
  <div class="row">
    <input id="pinInput" type="tel" maxlength="6" placeholder="123456" autocomplete="off">
    <button id="joinBtn">Join Jam</button>
  </div>
  <div class="err" id="pinErr"></div>
</div>

<div id="jamApp" class="hide">
  <div class="card">
    <div class="sub" style="margin-bottom:4px">NOW PLAYING</div>
    <div id="npTitle" style="font-size:17px;font-weight:700">Nothing playing</div>
    <div id="npArtist" class="sub">Pick a song below to start</div>
  </div>

  <div class="card">
    <div style="font-weight:700;margin-bottom:8px">Request a song</div>
    <div class="row">
      <input id="searchInput" type="search" placeholder="Search artist or song...">
      <button id="searchBtn">Search</button>
    </div>
    <div id="searchMsg" class="ok"></div>
    <div id="searchResults" style="margin-top:8px"></div>
  </div>

  <div class="card">
    <div class="row" style="justify-content:space-between;margin-bottom:6px">
      <div style="font-weight:700">Up Next (Tap +1 to vote)</div>
      <span class="sub" id="qCount">0 tracks</span>
    </div>
    <div id="queueList"></div>
  </div>
</div>

<script>
const gid = sessionStorage.getItem('muse_gid') || ('g_' + Math.random().toString(36).slice(2, 10));
sessionStorage.setItem('muse_gid', gid);
let pin = sessionStorage.getItem('muse_jam_pin') || '';

function esc(s){return String(s||'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));}

async function api(path, opts={}){
  opts.headers = Object.assign({'x-muse-pin': pin}, opts.headers || {});
  const r = await fetch(path, opts);
  if (r.status === 401) { sessionStorage.removeItem('muse_jam_pin'); pin = ''; showPin('Wrong PIN. Try again.'); throw new Error('401'); }
  if (r.status === 429) { showPin('Too many attempts. Wait 60 seconds.'); throw new Error('429'); }
  const data = await r.json().catch(() => ({}));
  if (!r.ok) { throw new Error(data.error || ('HTTP ' + r.status)); }
  return data;
}

function showPin(msg){
  document.getElementById('pinCard').classList.remove('hide');
  document.getElementById('jamApp').classList.add('hide');
  document.getElementById('pinErr').textContent = msg || '';
}

async function refresh(){
  if (!pin) return;
  try {
    const s = await api('/api/state');
    document.getElementById('pinCard').classList.add('hide');
    document.getElementById('jamApp').classList.remove('hide');
    document.getElementById('guestPill').textContent = (s.guestsCount || 1) + ' online';
    document.getElementById('npTitle').textContent = s.nowPlayingTitle || 'Nothing playing';
    document.getElementById('npArtist').textContent = s.djSetTitle ? (s.djHost + ' DJ: ' + s.djSetTitle) : (s.nowPlayingArtist || 'Muse Studio');
    const q = s.queue || [];
    document.getElementById('qCount').textContent = q.length + ' tracks';
    const box = document.getElementById('queueList');
    if (!q.length) { box.innerHTML = '<div class="sub">Queue is empty. Request a song above.</div>'; return; }
    box.innerHTML = q.map(it =>
      '<div class="track"><div class="tinfo"><div class="ttitle">' + esc(it.title) + '</div><div class="tartist">' + esc(it.artist) + '</div></div>' +
      '<button class="sec" data-entry="' + esc(it.entry) + '">+1 (' + (it.votes || 0) + ')</button></div>'
    ).join('');
    box.querySelectorAll('button[data-entry]').forEach(btn => {
      btn.onclick = async () => {
        btn.disabled = true;
        await api('/api/vote', {method:'POST', headers:{'content-type':'application/json'}, body: JSON.stringify({entry: btn.dataset.entry, guestId: gid})});
        refresh();
      };
    });
  } catch(e){}
}

document.getElementById('joinBtn').onclick = () => {
  pin = document.getElementById('pinInput').value.trim();
  if (pin.length !== 6) { showPin('Enter all 6 digits.'); return; }
  sessionStorage.setItem('muse_jam_pin', pin);
  refresh();
};

async function runSearch(){
  const q = document.getElementById('searchInput').value.trim();
  if (q.length < 2) return;
  const msg = document.getElementById('searchMsg');
  const box = document.getElementById('searchResults');
  msg.textContent = 'Searching...';
  box.innerHTML = '';
  try {
    const data = await api('/api/search?q=' + encodeURIComponent(q));
    const list = data.results || [];
    msg.textContent = list.length ? '' : 'No matching songs found.';
    box.innerHTML = list.map(it =>
      '<div class="track"><div class="tinfo"><div class="ttitle">' + esc(it.title) + '</div><div class="tartist">' + esc(it.artist) + '</div></div>' +
      '<button class="sec" data-add="' + esc(it.entry) + '">Add</button></div>'
    ).join('');
    box.querySelectorAll('button[data-add]').forEach(btn => {
      btn.onclick = async () => {
        btn.disabled = true;
        try {
          await api('/api/queue', {method:'POST', headers:{'content-type':'application/json'}, body: JSON.stringify({entry: btn.dataset.add, guest: 'Jam Guest'})});
          btn.textContent = 'Added';
          msg.textContent = 'Added to the party queue.';
          refresh();
        } catch(e) {
          btn.disabled = false;
          msg.textContent = e.message || 'Could not queue song.';
        }
      };
    });
  } catch(e){ msg.textContent = 'Search failed.'; }
}

document.getElementById('searchBtn').onclick = runSearch;
document.getElementById('searchInput').addEventListener('keydown', e => { if (e.key === 'Enter') runSearch(); });

if (pin.length === 6) refresh();
setInterval(refresh, 3000);
</script>
</body>
</html>''';
}
