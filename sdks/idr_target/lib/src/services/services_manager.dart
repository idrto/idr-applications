import '../auth/session_store.dart';
import 'port_scanner.dart';
import 'scan_hit.dart';
import 'service_entry.dart';

/// Local [[services]] list: persist, validate, scan, and expose.
class ServicesManager {
  ServicesManager({
    required SessionStore store,
    List<IdrServiceEntry>? initial,
    void Function()? onChange,
  })  : _store = store,
        _onChange = onChange,
        _services = List.of(initial ?? const []);

  static const _storeKey = 'services';

  final SessionStore _store;
  final void Function()? _onChange;
  final List<IdrServiceEntry> _services;

  List<IdrServiceEntry> get services => List.unmodifiable(_services);

  Future<void> load() async {
    final j = await _store.readJson(_storeKey);
    if (j == null) {
      if (_services.isNotEmpty) await persist();
      return;
    }
    final raw = j['entries'];
    if (raw is! List) return;
    final maps = raw.whereType<Map>().map((e) => e.cast<String, dynamic>());
    _services
      ..clear()
      ..addAll(maps.map(IdrServiceEntry.fromJson));
    // Entries saved before service IDs get theirs now, once, and keep it.
    if (maps.any((m) => (m['id'] as String?)?.isNotEmpty != true)) {
      await persist();
    }
  }

  /// Rename [from] to [to]. The service keeps its ID, so its grants and
  /// policies stay with it. Returns null on success, else the message.
  Future<String?> rename(String from, String to) async {
    final s = _services.where((e) => e.name == from).firstOrNull;
    if (s == null) return 'Unknown service';
    final n = to.trim();
    if (n == from) return null;
    final err = validateName(n);
    if (err != null) return err;
    s.name = n;
    await persist();
    _onChange?.call();
    return null;
  }

  Future<void> persist() async {
    await _store.writeJson(_storeKey, {
      'entries': _services.map((e) => e.toJson()).toList(),
    });
  }

  String? validateName(String name) {
    final n = name.trim();
    if (n.isEmpty) return 'Name is required';
    if (_services.any((s) => s.name == n)) return 'Name already used';
    return null;
  }

  String? validateEndpoint({
    required String type,
    required String endpoint,
  }) {
    final e = endpoint.trim();
    if (e.isEmpty) return 'Endpoint is required';
    if (type == 'tcp' && !e.contains(':')) {
      return 'Use host:port for TCP';
    }
    return null;
  }

  Future<String?> add(IdrServiceEntry entry) async {
    final err = validateName(entry.name);
    if (err != null) return err;
    _services.add(entry);
    await persist();
    _onChange?.call();
    return null;
  }

  Future<String?> addFromForm({
    required String name,
    required String type,
    required String endpoint,
    required String credentialMode,
    required bool requireTls,
    String? label,
  }) async {
    final nameErr = validateName(name);
    if (nameErr != null) return nameErr;
    final endpointErr = validateEndpoint(type: type, endpoint: endpoint);
    if (endpointErr != null) return endpointErr;

    final trimmed = endpoint.trim();
    String? baseUrl;
    String? host;
    int? port;
    if (type == 'tcp') {
      final parts = trimmed.split(':');
      host = parts.first.trim();
      port = int.tryParse(parts.length > 1 ? parts.last.trim() : '') ?? 0;
    } else {
      baseUrl = trimmed;
    }

    _services.add(
      IdrServiceEntry(
        name: name.trim(),
        type: type,
        baseUrl: baseUrl,
        host: host,
        port: port,
        credentialMode: credentialMode,
        requireUpstreamTls: requireTls,
        label: label,
      ),
    );
    await persist();
    _onChange?.call();
    return null;
  }

  Future<void> remove(String name) async {
    final before = _services.length;
    _services.removeWhere((s) => s.name == name);
    if (_services.length == before) return;
    await persist();
    _onChange?.call();
  }

  Future<void> toggle(String name) async {
    for (final s in _services) {
      if (s.name == name) {
        s.enabled = !s.enabled;
        await persist();
        _onChange?.call();
        return;
      }
    }
  }

  /// Serve [name] to browsers (both null = off). HTTP services only.
  /// [host]: a whole custom domain for this service. Else [path] on the
  /// shared domain; [root] moves the browser to `/` for apps that can't run
  /// under a sub-path. Returns null on success, else the validation message.
  Future<String?> setWeb(String name,
      {String? path,
      String? host,
      bool root = false,
      String access = 'private'}) async {
    final s = _services.where((e) => e.name == name).firstOrNull;
    if (s == null) return 'Unknown service';
    if (host != null) {
      host = host.trim().toLowerCase();
      if (!isHostname(host)) return 'Use a domain like ollama.example.com';
      if (s.type != 'http' || !(s.baseUrl ?? '').startsWith('http://')) {
        return 'Browser access needs an http:// endpoint';
      }
      if (_services.any((e) => e.name != name && e.webHost == host)) {
        return '$host is already used by another service';
      }
      path = null;
    } else if (path != null) {
      if (s.type != 'http') {
        return 'Only HTTP services can be opened in a browser';
      }
      if (!(s.baseUrl ?? '').startsWith('http://')) {
        return 'Browser access needs an http:// endpoint';
      }
      final norm = normalizeWebPath(path);
      if (norm == null) return 'Use a path like / or /ollama';
      if (_services.any((e) => e.name != name && e.webPath == norm)) {
        return '$norm is already used by another service';
      }
      path = norm;
    }
    if (access != 'private' && access != 'public') return 'Unknown access';
    s
      ..webPath = path
      ..webHost = host
      ..webRoot = path != null && path != '/' && root
      ..webAccess = access;
    await persist();
    _onChange?.call();
    return null;
  }

  /// Plain DNS name with at least one dot (same rule as the agent's `web_host`).
  static bool isHostname(String h) =>
      h.length <= 253 &&
      h.contains('.') &&
      h.split('.').every((l) => RegExp(
            r'^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$',
          ).hasMatch(l));

  /// `ollama`, `/ollama/` -> `/ollama`; empty -> `/`. Null when invalid
  /// (same rule as the agent's `web_path`).
  static String? normalizeWebPath(String raw) {
    final t = raw.trim().replaceAll(RegExp(r'^/+|/+$'), '');
    if (t.isEmpty) return '/';
    final parts = t.split('/');
    if (!RegExp(r'^[A-Za-z0-9._/-]+$').hasMatch(t) ||
        parts.any((p) => p.isEmpty || p == '.' || p == '..')) {
      return null;
    }
    return '/$t';
  }

  /// Scan listening loopback ports; omit hits already configured.
  Future<List<ScanHit>> scanExposable() async {
    final hits = await PortScanner.scanListening();
    return hits.where((h) => !_alreadyConfigured(h)).toList();
  }

  /// Add selected scan hits as [IdrServiceEntry]s. Returns how many were added.
  Future<int> exposeHits(Iterable<ScanHit> hits) async {
    var added = 0;
    for (final hit in hits) {
      if (_alreadyConfigured(hit)) continue;
      final name = _uniqueName(hit.presetName);
      _services.add(IdrServiceEntry.fromScanHit(hit, name: name));
      added++;
    }
    if (added > 0) {
      await persist();
      _onChange?.call();
    }
    return added;
  }

  bool _alreadyConfigured(ScanHit hit) {
    for (final s in _services) {
      if (s.port == hit.port &&
          (s.host ?? '127.0.0.1') == hit.host &&
          s.type == hit.type) {
        return true;
      }
      if (s.name == hit.presetName && s.port == hit.port) return true;
    }
    return false;
  }

  String _uniqueName(String base) {
    if (!_services.any((s) => s.name == base)) return base;
    var i = 2;
    while (_services.any((s) => s.name == '$base-$i')) {
      i++;
    }
    return '$base-$i';
  }
}
