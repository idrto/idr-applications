import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppExitResponse, AppExitType;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:idr_target/idr_target.dart';
import 'package:idr_telemetry/idr_telemetry.dart' show runGuarded;
import 'package:idr_telemetry_flutter/idr_telemetry_flutter.dart';

import 'screens/flow_screens.dart';
import 'screens/home/home_screen.dart';
import 'target/profile_host.dart';
import 'target/target_controller.dart';
import 'widgets/profile_switcher.dart';

import 'ui/index.dart'; // Theme used

/// `--flavor dev|staging|prod` picks `config/<name>.json`; without it a
/// release build uses the one config shipped next to it (staging or prod
/// download, [IdrFlavor.shippedFlavor]), else prod; `flutter run` is dev.
/// Matches pubspec `version:`; shown in every log record.
const _appVersion = '1.0.0+1';

Future<void> main(List<String> args) async {
  // Uncaught errors become crash records (docs/observability/04 §3). The
  // binding must be initialized in the same zone as runApp (Flutter's zone check).
  runGuarded(() async {
    WidgetsFlutterBinding.ensureInitialized();
    IdrFlavor.init(args);
    try {
      await TelemetryFlutter.init(service: 'idr_target_app', serviceVersion: _appVersion);
    } on Object {
      // Logging never stops the app.
    }
    runApp(const TargetApp());
  });
}

class TargetApp extends StatefulWidget {
  const TargetApp({super.key, this.controller});

  /// Injected by tests; the app builds its own SDK-backed controller otherwise.
  final TargetController? controller;

  @override
  State<TargetApp> createState() => _TargetAppState();
}

/// What closing the window does while this app's agent serves.
enum _OnClose { tray, stop }

class _TargetAppState extends State<TargetApp> {
  /// Production: the GUI's profiles. Tests inject [TargetApp.controller].
  ProfileHost? _host;
  TargetController? get _c => widget.controller ?? _host?.controller;
  final _nav = GlobalKey<NavigatorState>();

  /// Windows runner (flutter_window.cpp): `hideToTray`, `show`,
  /// `setTrayProfiles`; the tray calls `quit`, `stopAll`, `openProfile`.
  static const _window = MethodChannel('idr/window');
  late final AppLifecycleListener _life;

  @override
  void initState() {
    super.initState();
    if (widget.controller != null) {
      widget.controller!.boot();
    } else {
      _host = ProfileHost()
        ..addListener(_syncTray)
        ..boot();
    }
    _life = AppLifecycleListener(onExitRequested: _onExitRequested);
    _window.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'quit':
          await _quit();
        case 'stopAll':
          await _stopAll();
        case 'openProfile':
          await _openProfile(call.arguments as String);
      }
    });
  }

  @override
  void dispose() {
    _life.dispose();
    _host?.dispose();
    widget.controller?.dispose();
    super.dispose();
  }

  /// Closing the window would orphan the agent: ask whether to keep serving
  /// from the tray or stop it.
  Future<AppExitResponse> _onExitRequested() async {
    final c = _c;
    if (c == null || !c.ownsAgent) return AppExitResponse.exit;
    final ctx = _nav.currentContext;
    final choice = ctx == null
        ? _OnClose.stop
        : await showDialog<_OnClose>(
            context: ctx,
            builder: (ctx) => AlertDialog(
              title: const Text('Close idr Target?'),
              content: const Text(
                'The Target agent is serving this machine. Keep it running in '
                'the system tray, or stop it and exit?',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Cancel'),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(ctx, _OnClose.stop),
                  child: const Text('Stop agent and exit'),
                ),
                if (Platform.isWindows)
                  FilledButton(
                    autofocus: true,
                    onPressed: () => Navigator.pop(ctx, _OnClose.tray),
                    child: const Text('Keep running in tray'),
                  ),
              ],
            ),
          );
    switch (choice) {
      case _OnClose.tray:
        await _window.invokeMethod<void>('hideToTray');
        return AppExitResponse.cancel;
      case _OnClose.stop:
        await c.target.stop();
        return AppExitResponse.exit;
      case null:
        return AppExitResponse.cancel;
    }
  }

  /// The tray lists every profile and whether it serves (ADR-0020 §5).
  void _syncTray() {
    final h = _host;
    if (h == null || !Platform.isWindows) return;
    final current = h.controller?.profile?.id;
    unawaited(_window.invokeMethod<void>('setTrayProfiles', [
      for (final x in h.all)
        {'id': x.id, 'label': x.label, 'serving': h.serving.contains(x.id), 'current': x.id == current},
    ]).catchError((Object _) {}));
  }

  /// Tray > Quit: release this app's leases. Serving profiles are stopped or
  /// left running on purpose, never silently.
  Future<void> _quit() async {
    final h = _host;
    if (h == null) {
      await _c?.target.stop();
      return _exit();
    }
    await h.refreshServing();
    final serving = h.servingProfiles;
    if (serving.isNotEmpty) {
      final stop = await _ask(
        'Quit idr Target?',
        '${serving.map((x) => x.label).join(', ')} ${serving.length == 1 ? 'is' : 'are'} serving. '
            'Left running, they serve until their sign-in expires (about an hour) '
            'unless an idr app is open, including `idr start`.',
        yes: 'Stop and quit',
        no: 'Leave running',
      );
      if (stop == null) return;
      stop ? await h.stopAll() : await h.keepAllServing();
    }
    await _exit();
  }

  /// Tray > Stop all agents: one confirmation, then an intentional stop of
  /// each (also those the CLI uses).
  Future<void> _stopAll() async {
    final h = _host;
    if (h == null) return;
    await h.refreshServing();
    final serving = h.servingProfiles;
    if (serving.isEmpty) return;
    final ok = await _ask(
      'Stop all agents?',
      'Stops ${serving.map((x) => x.label).join(', ')} for every app on this machine, '
          '`idr start` included. Open sessions end.',
      yes: 'Stop all',
    );
    if (ok == true) await h.stopAll();
  }

  Future<void> _openProfile(String id) async {
    final h = _host;
    final ctx = _nav.currentContext;
    final x = h?.all.where((e) => e.id == id).firstOrNull;
    if (h == null || x == null || ctx == null || h.controller?.profile?.id == id) return;
    await ProfileSwitcher.switchProfile(ctx, h, x);
  }

  /// True for [yes], false for [no], null for Cancel. Shows the window first.
  Future<bool?> _ask(String title, String text, {required String yes, String? no}) async {
    await _window.invokeMethod<void>('show').catchError((Object _) {});
    final ctx = _nav.currentContext;
    if (ctx == null || !ctx.mounted) return null;
    return showDialog<bool>(
      context: ctx,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(text),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          if (no != null) TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(no)),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(yes)),
        ],
      ),
    );
  }

  Future<void> _exit() => ServicesBinding.instance.exitApplication(AppExitType.required);

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'idr',
      debugShowCheckedModeBanner: false,
      navigatorKey: _nav,
      theme: idrTheme(),
      navigatorObservers: [TelemetryFlutter.routeObserver],
      home: _host == null
          ? ListenableBuilder(
              listenable: _c!,
              builder: (_, _) => _Gate(controller: _c!),
            )
          : ProfileScope(
              host: _host!,
              child: ListenableBuilder(listenable: _host!, builder: (_, _) {
                final h = _host!;
                final c = h.controller;
                if (c != null) {
                  final gate = ListenableBuilder(
                    listenable: c,
                    builder: (_, _) => _Gate(controller: c),
                  );
                  if (!h.superseded.contains(c.profile?.id)) return gate;
                  return Column(children: [
                    const _SupersededBanner(),
                    Expanded(child: gate),
                  ]);
                }
                if (h.legacyAgent != null) return _LegacyAgentRunning(host: h);
                if (h.choice != null) return _PickProfile(host: h);
                if (h.error != null) {
                  return Scaffold(body: Center(child: Text(h.error!)));
                }
                return const SplashScreen();
              }),
            ),
    );
  }
}

/// Shows the screen for the SDK's readiness step ([TargetReadyStep]).
class _Gate extends StatelessWidget {
  const _Gate({required this.controller});

  final TargetController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    if (!c.booted) return const SplashScreen();
    return switch (c.state.readyStep) {
      SignInRequired() => SignInScreen(controller: c),
      PlanRequired() || RoleRequired() => ModeScreen(controller: c),
      BillingRequired() => BillingScreen(controller: c),
      _ when c.setupPending => FinishSetupScreen(controller: c),
      EnterpriseSetupRequired() => FinishSetupScreen(controller: c),
      RegistrationRequired() => RegisterScreen(controller: c),
      Ready() => HomeScreen(controller: c),
    };
  }
}

/// Another agent with this host's identity keeps taking its Presence
/// registration (ADR-0020): this one backs off, so it serves intermittently.
class _SupersededBanner extends StatelessWidget {
  const _SupersededBanner();

  @override
  Widget build(BuildContext context) => const Material(
        child: MaterialBanner(
          leading: Icon(Icons.warning_amber_rounded),
          content: Text(
            'Another Target agent for this host is running (on this machine or on a '
            'copy of this profile elsewhere). They keep replacing each other, so this '
            'one is only reachable part of the time. Stop the other one.',
          ),
          actions: [SizedBox.shrink()],
        ),
      );
}

/// The pre-profile agent still serves this profile's folder (ADR-0020
/// Migration): nothing opens until the user agrees to stop it.
class _LegacyAgentRunning extends StatelessWidget {
  const _LegacyAgentRunning({required this.host});

  final ProfileHost host;

  Future<void> _stop(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Stop the older Target agent?'),
        content: const Text(
          'It stops serving this machine until this version starts it again. '
          'Active remote sessions through it are disconnected.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Stop it')),
        ],
      ),
    );
    if (ok == true) await host.stopLegacyAgentAndRetry();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              const Text('An older Target agent is running',
                  style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600)),
              const SizedBox(height: 12),
              Text(
                'A Target agent from the previous version (process ${host.legacyAgent!.pid}) '
                'still serves this machine. Running both would make them knock each other '
                'offline, so this version waits until it stops.',
              ),
              const SizedBox(height: 20),
              FilledButton(onPressed: () => _stop(context), child: const Text('Stop it and continue')),
              const SizedBox(height: 8),
              TextButton(onPressed: host.boot, child: const Text('Check again')),
            ]),
          ),
        ),
      );
}

/// Several profiles and no saved choice: the user picks (ADR-0020 §2).
class _PickProfile extends StatelessWidget {
  const _PickProfile({required this.host});

  final ProfileHost host;

  @override
  Widget build(BuildContext context) => Scaffold(
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              const Text('Choose a profile', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600)),
              const SizedBox(height: 16),
              for (final x in host.choice!)
                ListTile(
                  leading: const Icon(Icons.person_outline),
                  title: Text(x.label),
                  subtitle: x.email == null ? null : Text(x.email!),
                  onTap: () => host.pick(x),
                ),
            ]),
          ),
        ),
      );
}
