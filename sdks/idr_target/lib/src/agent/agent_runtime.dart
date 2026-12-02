import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:idr_telemetry/idr_telemetry.dart' show defaultLogRoot;
import 'package:path/path.dart' as p;

import '../config.dart';
import '../entitlement/agent_token_client.dart';
import '../errors.dart';
import '../internal/backoff.dart';
import '../internal/logging.dart';
import '../profiles/agent_control.dart';
import '../profiles/agent_launcher.dart';
import '../services/service_entry.dart';
import '../state/agent_runtime_status.dart';
import 'health_monitor.dart';
import 'identity_key_file.dart';
import 'process_manager.dart';
import 'toml_writer.dart';

/// Where the agent keeps Let's Encrypt certificates (and each domain's
/// `acme-status.json`) under the SDK config dir.
String acmeCertDir(Directory configDir) =>
    p.join(configDir.path, 'acme', 'certs');

/// Key for private browser services (`[web].access_key`), created on first
/// use in `web-access.key` under the SDK config dir.
Future<String> ensureWebAccessKey(Directory configDir) async {
  final f = File(p.join(configDir.path, 'web-access.key'));
  if (f.existsSync()) {
    final k = (await f.readAsString()).trim();
    if (k.length >= 16) return k;
  }
  final rnd = Random.secure();
  final key = base64Url
      .encode(List<int>.generate(24, (_) => rnd.nextInt(256)))
      .replaceAll('=', '');
  await f.parent.create(recursive: true);
  await f.writeAsString(key);
  return key;
}

/// Writes TOML, starts/stops `target-agent`, and runs the health monitor.
class AgentRuntime {
  AgentRuntime({
    required this.config,
    required this.configDir,
    this.requireSourcePolicy,
    this.customDomains,
    this.onStatus,
    this.onAttention,
    this.profile,
    ProcessManager? processManager,
  }) : _process = processManager;

  /// Set: this runtime drives the profile's own agent (ADR-0020), started
  /// detached and shared with the other app, held by a lease. Null: today's
  /// agent, a child process of this app.
  final AgentProfileBinding? profile;
  AgentLease? _lease;
  StreamSubscription<Map<String, dynamic>>? _leaseSub;

  /// This client is letting go of the lease (stop, detach): its end is expected.
  bool _releasing = false;
  final _crashes = <DateTime>[];

  final IdrTargetConfig config;
  final Directory Function() configDir;

  /// Written as `[webrtc.policy].require_source_policy`: refuse Sources
  /// without a Presence-verified policy. Read at each config write.
  final bool Function()? requireSourcePolicy;

  /// Verified custom domains for this Target (billing), written as
  /// `[acme].domains` so the agent gets Let's Encrypt certificates for them.
  /// Read at each config write; an empty list leaves ACME off.
  final Future<List<String>> Function(String verifiedFqhn)? customDomains;
  final void Function(AgentRuntimeStatus status)? onStatus;
  final void Function(IdrTargetAttention attention)? onAttention;

  final Map<String, String> injectEnv = {};

  ProcessManager? _process;
  StreamSubscription<String>? _logSub;
  HealthMonitor? _health;
  AgentRuntimeStatus status = AgentRuntimeStatus.stopped;
  String? _configPath;
  String? _jwtPath;

  Future<EntitlementToken?> Function()? _ensureFreshEntitlement;

  /// Fresh token before a crashed profile agent restarts, for an agent this
  /// app attached to rather than started (no [_ensureFreshEntitlement]).
  Future<EntitlementToken?> Function()? beforeRestart;

  void _setStatus(AgentRuntimeStatus s) {
    if (status != s) idrEvent('agent.status.changed', attrs: {'from': status.name, 'to': s.name});
    status = s;
    onStatus?.call(s);
  }

  /// Start agent with current services + entitlement JWT.
  ///
  /// [targetIdentityPem] / [targetIdentityPublicB64url] must be the same
  /// Ed25519 key bound into [entitlement] (`target_identity` claim).
  ///
  /// [dpIdentityJson] is optional `identity.dp.json` for Presence PEP mTLS.
  Future<void> start({
    required String verifiedFqhn,
    required String usingParty,
    required EntitlementToken entitlement,
    required List<IdrServiceEntry> services,
    required String targetIdentityPem,
    required String targetIdentityPublicB64url,
    String? dpIdentityJson,
    Future<EntitlementToken?> Function()? ensureFreshEntitlement,
  }) async {
    _ensureFreshEntitlement = ensureFreshEntitlement;

    if (!File(config.agentBinaryPath).existsSync()) {
      idrEvent('agent.binary.missing', errorType: 'agent_binary_missing');
      onAttention?.call(IdrTargetAttention(
        code: IdrTargetErrorCode.agentBinaryMissing,
        message: IdrTargetMessages.agentBinaryMissing(config.agentBinaryPath),
      ));
      return;
    }

    _setStatus(AgentRuntimeStatus.starting);
    final dir = configDir();
    final jwtPath = p.join(dir.path, 'entitlement.jwt');
    _jwtPath = jwtPath;
    await File(jwtPath).writeAsString(entitlement.token);
    // Agent KeyPair JSON (works with current release binary). Same public key
    // as entitlement JWT `target_identity`.
    final identityPath = p.join(dir.path, 'target.identity.key');
    await File(identityPath).writeAsString(
      agentIdentityKeyJson(
        privatePem: targetIdentityPem,
        publicB64url: targetIdentityPublicB64url,
      ),
    );
    // Remove failed PEM attempt from earlier wiring (if present).
    final stalePem = File(p.join(dir.path, 'target.identity.pem'));
    if (stalePem.existsSync()) {
      try {
        await stalePem.delete();
      } catch (_) {}
    }

    String? dpIdentityPath;
    if (dpIdentityJson != null && dpIdentityJson.trim().isNotEmpty) {
      dpIdentityPath = p.join(dir.path, 'identity.dp.json');
      await File(dpIdentityPath).writeAsString(dpIdentityJson);
    }

    final acmeDomains = await idrTimed('custom_domains', () async =>
        await customDomains?.call(verifiedFqhn) ?? const <String>[]);
    final writer = TomlWriter(
      fqhn: verifiedFqhn,
      agentRegion: config.agentRegion,
      usingParty: usingParty,
      discoveryUrl: config.discoveryUrl,
      discoveryKey: config.discoveryKey,
      services: services,
      httpUpstream: config.httpUpstream,
      tlsUpstream: config.tlsUpstream,
      insecureDev:
          config.insecureDev || config.mode == IdrTargetMode.development,
      entitlementJwtPath: jwtPath,
      identityKeyPath: identityPath,
      dpIdentityPath: dpIdentityPath,
      acmeEnabled: acmeDomains.isNotEmpty,
      acmeDomains: acmeDomains,
      acmeEmail: usingParty,
      acmeStaging: config.acmeStaging,
      acmeWebroot: p.join(dir.path, 'acme', 'webroot'),
      acmeCertDir: acmeCertDir(dir),
      requireSourcePolicy: requireSourcePolicy?.call() ?? false,
      fileTransferEnabled: config.fileTransfer.enabled,
      fileTransferReceiveDir: config.fileTransfer.resolvedReceiveDir(),
      fileTransferDataDir: p.join(dir.path, 'transfers'),
      fileTransferInteractive: config.fileTransfer.interactive,
      fileTransferPermittedDirs: config.fileTransfer.permittedDirs,
      webAccessKey:
          services.any((s) => s.onWeb) ? await ensureWebAccessKey(dir) : null,
      profile: profile == null
          ? null
          : ProfileAgentToml(
              flavor: profile!.launcher.flavor,
              profileId: profile!.profile.id,
              dataDir: p.join(dir.path, 'transfers'),
              workerThreads: profile!.workerThreads,
              idleShutdownSeconds: profile!.idleShutdownSeconds,
            ),
    );
    final toml = await idrTimed('config_write', () => writer.writeTo(dir));
    _configPath = toml.path;

    if (profile != null) {
      await idrTimed('agent_ensure', _ensureProfileAgent);
      return;
    }

    if (_process == null) {
      _process = ProcessManager();
      _logSub = _process!.logs.listen((line) {
        for (final part in line.split('\n')) {
          final t = part.trimRight();
          if (t.isNotEmpty) idrDebugLine('agent', t);
        }
      });
    }
    await idrTimed('process_spawn', () => _process!.start(
      binaryPath: config.agentBinaryPath,
      configPath: toml.path,
      workingDirectory: dir.path,
      injectEnv: injectEnv,
    ));
    
    final backoff = Backoff(
      initial: config.agentRestartInitialDelay,
      max: config.agentRestartMaxDelay,
    );
    await _health?.stop();
    _health = HealthMonitor(
      process: _process!,
      maxRestarts: config.maxAgentRestarts,
      backoff: backoff,
      onRestart: () async {
        _setStatus(AgentRuntimeStatus.reconnecting);
        final fresh = await _ensureFreshEntitlement?.call();
        if (fresh != null) {
          await File(jwtPath).writeAsString(fresh.token);
        }
        await _process!.start(
          binaryPath: config.agentBinaryPath,
          configPath: _configPath ?? toml.path,
          workingDirectory: dir.path,
          injectEnv: injectEnv,
        );
        _setStatus(AgentRuntimeStatus.running);
      },
      onBudgetExceeded: () {
        onAttention?.call(const IdrTargetAttention(
          code: IdrTargetErrorCode.agentCrashBudgetExceeded,
          message: IdrTargetMessages.agentCrashBudgetExceeded,
        ));
      },
    );
    _health!.start();
    _setStatus(AgentRuntimeStatus.running);
  }

  /// Rewrite TOML and restart the process when services change.
  Future<void> reloadConfig({
    required String verifiedFqhn,
    required String usingParty,
    required EntitlementToken entitlement,
    required List<IdrServiceEntry> services,
    required String targetIdentityPem,
    required String targetIdentityPublicB64url,
    String? dpIdentityJson,
    Future<EntitlementToken?> Function()? ensureFreshEntitlement,
  }) async {
    if (status == AgentRuntimeStatus.stopped) return;
    await stop();
    await start(
      verifiedFqhn: verifiedFqhn,
      usingParty: usingParty,
      entitlement: entitlement,
      services: services,
      targetIdentityPem: targetIdentityPem,
      targetIdentityPublicB64url: targetIdentityPublicB64url,
      dpIdentityJson: dpIdentityJson,
      ensureFreshEntitlement: ensureFreshEntitlement,
    );
  }

  /// Dart reminted the JWT: write it to the file the agent watches. The agent
  /// re-registers with Presence on its own; restarting it would drop every
  /// connected Source.
  Future<void> applyFreshEntitlement(EntitlementToken token) async {
    // A profile agent may be running for the other app: refresh it anyway.
    if (profile == null && status == AgentRuntimeStatus.stopped) return;
    final jwtPath = _jwtPath ?? (profile == null ? null : p.join(configDir().path, 'entitlement.jwt'));
    if (jwtPath == null) return;
    final tmp = File('$jwtPath.tmp');
    await tmp.writeAsString(token.token, flush: true);
    await tmp.rename(jwtPath);
    idrLog('agent: wrote refreshed entitlement JWT');
  }

  /// Intentional stop. A profile agent stops for every app using it.
  Future<void> stop() async {
    if (profile != null) {
      _releasing = true;
      await profile!.launcher.stop(profile!.profile);
      await _releaseLease();
      _setStatus(AgentRuntimeStatus.stopped);
      return;
    }
    await _health?.stop();
    _health = null;
    await _process?.stop();
    _setStatus(AgentRuntimeStatus.stopped);
  }

  /// This app is closing: a profile agent keeps running for others (or for
  /// its idle grace / keep flag). A child agent stops with the app, as today.
  Future<void> dispose() async {
    if (profile != null) {
      _releasing = true;
      await _releaseLease();
    } else {
      await stop();
    }
    await _logSub?.cancel();
    _logSub = null;
    await _process?.dispose();
    _process = null;
  }

  // ---- Profile agent ----------------------------------------------------------

  String? get _profileLogDir {
    final root = defaultLogRoot();
    return root == null ? null : p.join(root, 'profiles', profile!.profile.id);
  }

  Future<void> _ensureProfileAgent() async {
    _releasing = false;
    await profile!.launcher.start(profile!.profile, logDir: _profileLogDir);
    if (!await _attach()) _setStatus(AgentRuntimeStatus.stopped);
  }

  /// Attach to the profile's agent if one is already running (e.g. started by
  /// `idr start`), so this app shows its state without starting anything.
  Future<bool> attachIfRunning() async {
    if (profile == null) return false;
    if (_lease != null) return true;
    if (await profile!.launcher.client(profile!.profile).status() == null) return false;
    _releasing = false;
    return _attach();
  }

  Future<bool> _attach() async {
    if (_lease != null) return true;
    final lease = await profile!.launcher.client(profile!.profile).attach();
    if (lease == null) return false;
    _lease = lease;
    var stopping = false;
    _leaseSub = lease.events.listen(
      (e) {
        if (e['event'] == 'stopping') stopping = true;
      },
      onDone: () => _onLeaseEnded(intentional: stopping),
    );
    _setStatus(AgentRuntimeStatus.running);
    return true;
  }

  Future<void> _releaseLease() async {
    final lease = _lease;
    _lease = null;
    await _leaseSub?.cancel();
    _leaseSub = null;
    await lease?.release();
  }

  /// The connection ended. After `stopping` (the other app stopped it, or
  /// this one did), that's intentional: never restart. Otherwise it crashed.
  void _onLeaseEnded({required bool intentional}) {
    _lease = null;
    _leaseSub = null;
    if (_releasing) return;
    if (intentional) {
      _setStatus(AgentRuntimeStatus.stopped);
      return;
    }
    idrEvent('agent.lease.lost', errorType: 'agent_exited');
    _setStatus(AgentRuntimeStatus.reconnecting);
    unawaited(_restartAfterCrash());
  }

  /// Restart rule (ADR-0020): only while the registry still says `running`
  /// (re-read under `agent.lock`), with backoff, at most
  /// `maxAgentRestarts` times in ten minutes.
  Future<void> _restartAfterCrash() async {
    final now = DateTime.now();
    _crashes
      ..removeWhere((t) => now.difference(t) > const Duration(minutes: 10))
      ..add(now);
    final b = profile!;
    if (_crashes.length > config.maxAgentRestarts) {
      idrEvent('agent.restart.budget_exceeded', attrs: {'restarts': _crashes.length, 'exit_code': -1}, errorType: 'restart_budget_exceeded');
      await b.launcher.registry.setDesired(b.profile.id, desired: 'stopped');
      _setStatus(AgentRuntimeStatus.stopped);
      onAttention?.call(const IdrTargetAttention(
        code: IdrTargetErrorCode.agentCrashBudgetExceeded,
        message: IdrTargetMessages.agentCrashBudgetExceeded,
      ));
      return;
    }
    final n = _crashes.length - 1;
    var delay = config.agentRestartInitialDelay * (1 << (n < 10 ? n : 10));
    if (delay > config.agentRestartMaxDelay) delay = config.agentRestartMaxDelay;
    idrEvent('agent.restart.scheduled', attrs: {'attempt': _crashes.length, 'delay_ms': delay.inMilliseconds, 'exit_code': -1});
    await Future<void>.delayed(delay);
    if (_releasing) return;
    try {
      // The agent reads the JWT file at start; an expired one makes Presence
      // refuse every registration.
      final fresh = await (beforeRestart ?? _ensureFreshEntitlement)?.call();
      if (fresh != null) await applyFreshEntitlement(fresh);
      final s = await b.launcher.restartIfDesired(b.profile, logDir: _profileLogDir);
      if (s == null || !await _attach()) _setStatus(AgentRuntimeStatus.stopped);
    } catch (e) {
      _setStatus(AgentRuntimeStatus.stopped);
      onAttention?.call(IdrTargetAttention(
        code: IdrTargetErrorCode.agentCrashBudgetExceeded,
        message: '$e',
      ));
    }
  }
}
