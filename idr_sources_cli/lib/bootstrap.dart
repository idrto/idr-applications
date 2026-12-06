import 'dart:async';
import 'dart:io';

import 'package:idr_cli_core/idr_cli_core.dart';
import 'package:idr_source/idr_source.dart';

import 'prefs/cli_prefs.dart';

const idrVersion = '0.2.0';
const idrSourceVersion = '0.1.0';

/// Restore state, run [body], always dispose (closes any live connection).
Future<T> withSource<T>(Future<T> Function(IdrSource source) body) async {
  final source = IdrSource(
    config: IdrSourceConfig.forFlavor(IdrFlavor.current),
    prefs: createCliPrefs(),
  );
  // While connected, Ctrl+C closes the native engine first: ending the
  // process under its running threads crashes idr_c_api.dll. Only then, so
  // line prompts before connecting keep the default Ctrl+C.
  StreamSubscription<ProcessSignal>? ctrlC;
  final watch = source.stateStream.listen((s) {
    if (s.connected && ctrlC == null) {
      ctrlC = ProcessSignal.sigint.watch().listen((_) async {
        stdout.writeln();
        await source.dispose().timeout(
              const Duration(seconds: 3),
              onTimeout: () {},
            );
        exit(130);
      });
    } else if (!s.connected) {
      unawaited(ctrlC?.cancel());
      ctrlC = null;
    }
  });
  try {
    await source.start();
    return await body(source);
  } finally {
    await watch.cancel();
    await ctrlC?.cancel();
    await source.dispose();
  }
}

/// Fails before any prompt when there is no session to use.
void requireSignedIn(IdrSource source) {
  if (source.state.session == null) {
    throw const CliError(CliExit.auth, 'Not signed in.',
        hint: 'Run `idrs login`.', code: 'AUTH_REQUIRED');
  }
}

void writeAttention(IdrSource source) {
  final a = source.state.attention;
  if (a != null) ui.warn(a.message);
}

/// Troubleshooting hints, matched against an error's code and message.
const _hints = <(String, String)>[
  (
    'ENROLLMENT_PENDING',
    'Ask the Target admin to approve it: `idr` > Pending approvals (or '
        '`idr enterprise pending`, then `idr enterprise approve <id>`). '
        'Then rerun `idrs enroll`.'
  ),
  ('ENROLLMENT_REJECTED', 'Run `idrs enroll` again if that was a mistake.'),
  ('not a member', 'The org owner adds you under Members in the billing portal.'),
  (
    'ZONE_MISMATCH',
    "The Target's name says its zone. Leave out --zone, or use that zone.",
  ),
  (
    'ZONE_NOT_FOUND',
    'Ask the zone admin for the exact zone name, or leave out --zone.'
  ),
  ('NOT_REGISTERED', 'Rerun with --org <slug>.'),
  ('ENTITY_NOT_FOUND', 'The admin runs `idr <mode> setup --role admin` first.'),
  (
    'only serves verified',
    'You are enrolled, but Presence sent no verified policy for this session. '
        'Operator: Presence needs PRESENCE_SERVICE_TOKEN (same as billing) and '
        '[auth].session_policy_url; its log shows "source_proof received but '
        '... not configured" when it is missing. Then `idrs disconnect` and retry.'
  ),
  (
    'policy_denied',
    'Your device or zone was revoked, or your zone allows no services. Ask '
        'the admin.'
  ),
  (
    'service not allowed',
    'Use an allowed service (`idrs services`), or ask for a policy change.'
  ),
  (
    'target_not_registered',
    'Check the Target runs `idr start`, then `idrs connect <correct-fqhn>`.'
  ),
  (
    'source_unverified',
    'Rebuild idr_c_api with `--features native`, and sync this machine\'s '
        'clock.'
  ),
  (
    'policy_unavailable',
    'Presence could not reach billing\'s policy check. Ask the admin.'
  ),
  (
    'signaling_failed',
    'Presence is unreachable or refused the session: check IDR_DISCOVERY_URL '
        '(`idrs doctor`).'
  ),
  ('LIBRARY_MISSING', 'Run `idrs doctor`; build idr_c_api or set IDR_C_API_LIB.'),
  (
    'Failed to load dynamic library',
    'Run `idrs doctor`: a native library is missing or cannot be loaded.'
  ),
  ('CRYPTO_UNAVAILABLE', 'Run `idrs doctor`; build idr_dp or set IDR_DP_LIB.'),
  ('401', 'Your session expired: run `idrs login --force`.'),
  ('AUTH', 'Run `idrs login` (or `idrs login --force` if it expired).'),
  ('CONNECT_FAILED', 'Run `idrs doctor --connect` to see which step fails.'),
];

/// [IdrSourceException] (and unwrapped HTTP errors) → exit code + hint.
CliError? translateSourceError(Object e) {
  if (e is! IdrSourceException) {
    return '$e'.contains('ClientException')
        ? CliError(CliExit.connect, 'Network error: $e',
            hint: 'Run `idrs doctor`.', code: 'NETWORK')
        : null;
  }
  final text = '${e.code} ${e.message}';
  final exit = switch (e.code) {
    _ when text.contains('401') || e.code.startsWith('AUTH') => CliExit.auth,
    _ when text.contains('Failed to load dynamic library') => CliExit.config,
    'LIBRARY_MISSING' || 'CRYPTO_UNAVAILABLE' => CliExit.config,
    'SERVICE_REQUIRED' || 'MODEL_REQUIRED' || 'ZONE_NOT_FOUND' || 'ZONE_MISMATCH' =>
      CliExit.usage,
    _ when text.contains('Cannot derive entity') => CliExit.usage,
    'ACTIVATE_FAILED' ||
    'MODELS_FAILED' ||
    'CHAT_FAILED' ||
    'SERVICE_UNSUPPORTED' =>
      CliExit.failure,
    _ => CliExit.connect,
  };
  final hint = _hints.where((h) => text.contains(h.$1)).firstOrNull?.$2;
  return CliError(exit, e.message, hint: hint, code: e.code);
}
