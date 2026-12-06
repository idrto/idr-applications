import '../profiles/profile_registry.dart' show newProfileId;
import 'scan_hit.dart';

/// One Target [[services]] gateway entry.
class IdrServiceEntry {
  IdrServiceEntry({
    String? id,
    required this.name,
    this.type = 'http',
    this.baseUrl,
    this.host,
    this.port,
    this.enabled = true,
    this.authEnvVar,
    this.authHeaderName = 'Authorization',
    this.authPrefix = 'Bearer ',
    this.credentialMode = 'source',
    this.requireUpstreamTls,
    this.label,
    this.webPath,
    this.webRoot = false,
    this.webHost,
    this.webAccess = 'private',
  }) : id = (id == null || id.isEmpty) ? newProfileId() : id.toLowerCase();

  /// Permanent service ID (UUID). Grants and policies name this, never
  /// [name]: renaming keeps it, delete-and-recreate gets a new one.
  final String id;

  String name;
  String type;
  String? baseUrl;
  String? host;
  int? port;
  bool enabled;
  String? authEnvVar;
  String authHeaderName;
  String authPrefix;
  String credentialMode;
  bool? requireUpstreamTls;

  /// Optional human display label (e.g. `Ollama`); [name] remains the stream id.
  String? label;

  /// Browser path on this Target's web address (`/` or `/name`); null = not on the web.
  String? webPath;

  /// With [webPath]: opening the path moves the browser to `/` and the app
  /// runs at the domain root (for apps that can't live under a sub-path).
  bool webRoot;

  /// Whole custom domain for this service (`ollama.example.com`); wins over [webPath].
  String? webHost;

  /// `private` (access key required) or `public` (anyone with the link).
  String webAccess;

  bool get onWeb => webPath != null || webHost != null;

  String get endpoint {
    if (type == 'tcp') {
      return '${host ?? '127.0.0.1'}:${port ?? 0}';
    }
    return baseUrl ?? '—';
  }

  factory IdrServiceEntry.fromScanHit(ScanHit hit, {String? name}) {
    return IdrServiceEntry(
      name: name ?? hit.presetName,
      type: hit.type,
      baseUrl: hit.type == 'http' ? 'http://${hit.host}:${hit.port}' : null,
      host: hit.host,
      port: hit.port,
      credentialMode: hit.credentialMode,
      requireUpstreamTls: hit.requireUpstreamTls,
      label: hit.label,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'type': type,
        if (baseUrl != null) 'baseUrl': baseUrl,
        if (host != null) 'host': host,
        if (port != null) 'port': port,
        'enabled': enabled,
        if (authEnvVar != null) 'authEnvVar': authEnvVar,
        'authHeaderName': authHeaderName,
        'authPrefix': authPrefix,
        'credentialMode': credentialMode,
        if (requireUpstreamTls != null)
          'requireUpstreamTls': requireUpstreamTls,
        if (label != null) 'label': label,
        if (webPath != null) 'webPath': webPath,
        if (webRoot) 'webRoot': true,
        if (webHost != null) 'webHost': webHost,
        'webAccess': webAccess,
      };

  factory IdrServiceEntry.fromJson(Map<String, dynamic> j) => IdrServiceEntry(
        id: j['id'] as String?,
        name: j['name'] as String? ?? '',
        type: j['type'] as String? ?? 'http',
        baseUrl: j['baseUrl'] as String?,
        host: j['host'] as String?,
        port: j['port'] as int?,
        enabled: j['enabled'] as bool? ?? true,
        authEnvVar: j['authEnvVar'] as String?,
        authHeaderName: j['authHeaderName'] as String? ?? 'Authorization',
        authPrefix: j['authPrefix'] as String? ?? 'Bearer ',
        credentialMode: j['credentialMode'] as String? ?? 'source',
        requireUpstreamTls: j['requireUpstreamTls'] as bool?,
        label: j['label'] as String?,
        webPath: j['webPath'] as String?,
        webRoot: j['webRoot'] as bool? ?? false,
        webHost: j['webHost'] as String?,
        webAccess: j['webAccess'] as String? ?? 'private',
      );
}
