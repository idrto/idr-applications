import 'dart:convert';
import 'dart:io';

/// Which backend a run talks to, and where it keeps local state.
///
/// Every app has one entrypoint that calls [init] with its arguments:
/// `--flavor dev` (or `--flavor=dev`) picks `config/dev.json`; no flag means
/// [defaultName]. Env vars (`IDR_CONTROL_PLANE_URL`, `IDR_API_BASE_URL`,
/// `IDR_DISCOVERY_URL`, `IDR_BILLING_PORTAL_URL`) still override the file's
/// URLs for one run.
class IdrFlavor {
  const IdrFlavor({
    required this.name,
    this.controlPlane,
    this.discovery,
    this.billingPortal,
    this.isDev = false,
    this.nativeSignIn = true,
    this.agentConsoleLogs = false,
    this.icon,
    bool? acmeStaging,
  }) : acmeStaging = acmeStaging ?? isDev;

  /// Target agent asks Let's Encrypt's staging server (untrusted test
  /// certificates, loose rate limits) for custom-domain certificates.
  /// Defaults to [isDev] when the file omits it.
  final bool acmeStaging;

  /// `prod`, `dev`, `staging`, … (the config file's name).
  final String name;
  final String? controlPlane;
  final String? discovery;
  final String? billingPortal;

  /// Local stack: development mode, insecure Presence, Let's Encrypt staging.
  final bool isDev;

  /// Google SSO opens Billing's `GET /api/auth/native/sign-in/social` (needs
  /// `@2key/auth-native` with that endpoint) instead of the proxy link that
  /// Chrome's phishing check flags. Defaults to true when the file omits it.
  final bool nativeSignIn;

  /// Print the Target agent's own logs (INFO and above) on this process's console next to the
  /// app's, as `[agent] …` lines. Debug aid for `flutter run` / `dart run`; the agent writes
  /// its log files either way. Env: `IDR_AGENT_CONSOLE_LOGS=1|0` overrides the file for one run.
  final bool agentConsoleLogs;

  /// Icon file under `assets/icon/` for this flavor's in-app logo, e.g.
  /// `app_icon_staging.png`. Null uses the shared prod mark. A new flavor sets
  /// its own logo from its config file alone — no code change.
  final String? icon;

  /// The bundled in-app logo asset for this flavor (see [icon]).
  String get iconAsset => 'assets/icon/${icon ?? 'app_icon.png'}';

  /// [agentConsoleLogs] after the env override.
  bool get showAgentLogs {
    final v = _env('IDR_AGENT_CONSOLE_LOGS');
    return v == null ? agentConsoleLogs : v == '1' || v.toLowerCase() == 'true';
  }

  /// The flavor this process runs. Set by [init]; before that (tests) a prod
  /// flavor with no URLs, so anything needing one fails loudly.
  static IdrFlavor current = const IdrFlavor(name: 'prod');

  /// Appended to source/target folder names under `idr.to` so flavors on one
  /// machine never share a sign-in or a Target identity.
  String get stateSuffix => name == 'prod' ? '' : '-$name';

  /// The flavor without `--flavor`: `prod` in a compiled release build
  /// (`dart build cli`, `flutter build --release`), `dev` when run from source
  /// (`dart run`, `flutter run`), so local runs never touch prod state.
  static const defaultName =
      bool.fromEnvironment('dart.vm.product') ? 'prod' : 'dev';

  /// Takes `--flavor <name>` out of [args], loads `config/<name>.json` into
  /// [current] and returns the other arguments.
  static List<String> init(List<String> args) {
    var name = defaultName == 'prod'
        ? shippedFlavor(File(Platform.resolvedExecutable).parent) ?? 'prod'
        : defaultName;
    final rest = <String>[];
    for (var i = 0; i < args.length; i++) {
      final a = args[i];
      if (a.startsWith('--flavor=')) {
        name = a.substring('--flavor='.length);
      } else if (a == '--flavor' && i + 1 < args.length) {
        name = args[++i];
      } else {
        rest.add(a);
      }
    }
    current = load(name);
    return rest;
  }

  /// A release download ships exactly one `config/<name>.json` next to its
  /// exe (`staging` from /staging/download, `prod` from /download); that file
  /// is its default flavor. Null when there is none or more than one.
  static String? shippedFlavor(Directory exeDir) {
    final dir = Directory([exeDir.path, 'config'].join(Platform.pathSeparator));
    if (!dir.existsSync()) return null;
    final names = [
      for (final f in dir.listSync().whereType<File>())
        if (f.path.endsWith('.json'))
          f.uri.pathSegments.last.replaceFirst(RegExp(r'\.json$'), ''),
    ];
    return names.length == 1 ? names.single : null;
  }

  /// `config/<name>.json` next to the executable, else the first one found
  /// walking up from the working directory or the executable (repo checkout:
  /// `applications/apps/config/`).
  static IdrFlavor load(String name) {
    if (!RegExp(r'^[a-z0-9_-]+$').hasMatch(name)) {
      throw ArgumentError('Unknown flavor "$name".');
    }
    final exeDir = File(Platform.resolvedExecutable).parent;
    final tried = <String>[];
    for (final start in [exeDir, Directory.current]) {
      for (var dir = start.absolute; ; dir = dir.parent) {
        final f = File([dir.path, 'config', '$name.json'].join(Platform.pathSeparator));
        tried.add(f.path);
        if (f.existsSync()) return fromJson(name, jsonDecode(f.readAsStringSync()) as Map);
        if (dir.parent.path == dir.path) break;
      }
    }
    throw StateError('No config for flavor "$name" (looked for ${tried.first} and above).');
  }

  static IdrFlavor fromJson(String name, Map j) => IdrFlavor(
        name: name,
        controlPlane: j['controlPlane'] as String?,
        discovery: j['discovery'] as String?,
        billingPortal: j['billingPortal'] as String?,
        isDev: j['dev'] == true,
        nativeSignIn: j['nativeSignIn'] as bool? ?? true,
        agentConsoleLogs: j['agentConsoleLogs'] == true,
        icon: j['icon'] as String?,
        acmeStaging: j['acmeStaging'] as bool?,
      );

  /// Billing / control plane API base (env: `IDR_CONTROL_PLANE_URL`, or
  /// `IDR_API_BASE_URL` for the Source).
  String controlPlaneUrl([String env = 'IDR_CONTROL_PLANE_URL']) =>
      _url(env, controlPlane);

  /// Presence discovery document (env: `IDR_DISCOVERY_URL`).
  String get discoveryUrl => _url('IDR_DISCOVERY_URL', discovery);

  /// Billing web portal origin (env: `IDR_BILLING_PORTAL_URL`); empty when this
  /// flavor has none, which callers already report as "not configured".
  String get billingPortalUrl =>
      _env('IDR_BILLING_PORTAL_URL') ?? billingPortal ?? '';

  String _url(String env, String? value) {
    final v = _env(env) ?? value;
    if (v == null) {
      throw StateError('$env is not set and config/$name.json has no default.');
    }
    return v;
  }

  static String? _env(String key) {
    final v = Platform.environment[key]?.trim();
    return v == null || v.isEmpty ? null : v;
  }
}

/// The `idrs` (Source) state folder for [IdrFlavor.current]:
/// `%APPDATA%/idr.to/source` or `~/.config/idr.to/source` (`idr.to/source-dev`, …).
Directory get idrSourceDirectory => idrStateDirectory('source');

/// Where state folders live: `%APPDATA%` on Windows, else `~/.config`.
String get idrStateBase {
  final appData = Platform.environment['APPDATA'];
  if (appData != null && appData.isNotEmpty) return appData;
  return _join([Platform.environment['HOME'] ?? '.', '.config']);
}

/// `<idrStateBase>/idr.to/<name><flavor suffix>`.
/// Resolves the configured path without reading or moving existing state.
Directory idrStateDirectory(String name) => Directory(
      _join([idrStateBase, 'idr.to', '$name${IdrFlavor.current.stateSuffix}']),
    );

String _join(List<String> parts) => parts.join(Platform.pathSeparator);
