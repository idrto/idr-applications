import 'dart:async';

import '../errors/codes.dart';
import '../errors/exception.dart';
import 'agent_token_client.dart';

/// Refresh entitlement JWT before expiry.
class TokenRefresher {
  TokenRefresher({
    required this.client,
    required this.mint,
    this.refreshSkew = const Duration(minutes: 5),
    this.onRefreshed,
    this.onTrialExpired,
    this.minDelay = const Duration(seconds: 15),
  });

  final AgentTokenClient client;
  final Future<EntitlementToken> Function() mint;
  final Duration refreshSkew;
  final Future<void> Function(EntitlementToken token)? onRefreshed;

  /// The trial ended: refreshing stops (no fast retry); the owner rechecks later.
  final void Function(IdrTargetException error)? onTrialExpired;

  /// Floor between refresh attempts (see [refreshDelay]).
  final Duration minDelay;

  Timer? _timer;
  bool _running = false;
  EntitlementToken? current;

  void start(EntitlementToken token) {
    current = token;
    _running = true;
    _schedule(refreshDelay(token.expiresAt, skew: refreshSkew, minDelay: minDelay));
  }

  void _schedule(Duration delay) {
    _timer?.cancel();
    _timer = Timer(delay, () async {
      try {
        final next = await mint();
        if (!_running) return;
        current = next;
        await onRefreshed?.call(next);
        start(next);
      } catch (e) {
        if (e is IdrTargetException && e.code == IdrTargetErrorCode.trialExpired) {
          _running = false;
          onTrialExpired?.call(e);
          return;
        }
        // Facade maps to needsAttention. Keep trying: one failed mint (e.g. DNS
        // down during a network blip) used to end refreshing for good, so the
        // token expired and Presence refused every session until a restart.
        // Retries come at half the remaining lifetime, then every [minDelay].
        final last = current;
        if (_running && last != null) {
          _schedule(refreshDelay(last.expiresAt, skew: refreshSkew, minDelay: minDelay));
        }
      }
    });
  }

  void stop() {
    _running = false;
    _timer?.cancel();
    _timer = null;
  }

  Future<EntitlementToken> ensureFresh() async {
    final cached = current ?? await client.loadCached();
    if (cached != null && !cached.shouldRefresh(skew: refreshSkew)) {
      current = cached;
      return cached;
    }
    final t = await mint();
    start(t);
    return t;
  }
}

/// Wait until [expiresAt] minus [skew], but never fire immediately after mint.
/// Default skew is 5 minutes; agent JWTs default to 5 minutes, which used to
/// schedule `Duration.zero` and restart the agent in a tight loop.
Duration refreshDelay(
  DateTime expiresAt, {
  Duration skew = const Duration(minutes: 5),
  DateTime? now,
  Duration minDelay = const Duration(seconds: 15),
}) {
  final n = now ?? DateTime.now().toUtc();
  final ttl = expiresAt.difference(n);
  if (ttl <= Duration.zero) {
    return minDelay;
  }
  var wait = expiresAt.subtract(skew).difference(n);
  if (wait < minDelay) {
    final half = Duration(milliseconds: ttl.inMilliseconds ~/ 2);
    wait = half < minDelay ? minDelay : half;
  }
  return wait;
}
