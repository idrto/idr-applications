import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'agent_control.dart';
import 'file_lock.dart';
import 'legacy_agent.dart';
import 'profile_registry.dart';

/// Starts and stops profile agents as processes of their own (ADR-0020 §3):
/// not children of the app, so closing the app doesn't kill them, and the
/// GUI and `idr` share one agent per profile.
///
/// Start, stop and switch for one profile are serialised across processes by
/// `<profile dir>/agent.lock`; the agent's IPC pipe is the second guard (a
/// duplicate exits with code 3).
class ProfileAgentLauncher {
  ProfileAgentLauncher({
    required this.registry,
    required this.binaryPath,
    required this.flavor,
    this.startTimeout = const Duration(seconds: 15),
    this.stopTimeout = const Duration(seconds: 20),
  });

  final ProfileRegistry registry;
  final String binaryPath;
  final String flavor;
  final Duration startTimeout;

  /// The agent's drain (up to its 10 s grace) plus margin.
  final Duration stopTimeout;

  /// The agent's `[file_transfer].data_dir`; the TOML must use the same.
  static String dataDir(TargetProfile x) => p.join(x.dir, 'transfers');

  static String configPath(TargetProfile x) => p.join(x.dir, 'target.local.toml');

  ProfileAgentClient client(TargetProfile x) =>
      ProfileAgentClient(flavor: flavor, profileId: x.id, dataDir: dataDir(x));

  Future<T> _locked<T>(TargetProfile x, Future<T> Function() body) =>
      withFileLock(File(p.join(x.dir, 'agent.lock')), body);

  /// Make sure [x]'s agent runs, starting it if needed, and record that the
  /// user wants it running. The TOML at [configPath] must already be written.
  Future<AgentStatus> start(TargetProfile x, {String? logDir}) => _locked(x, () async {
        await registry.setDesired(x.id, desired: 'running');
        return _spawn(x, logDir);
      });

  /// After a crash: start [x]'s agent again only if the user still wants it
  /// running. Read under `agent.lock`, so a stop from the other app always
  /// wins over this restart. Null = not wanted (or the profile is gone).
  Future<AgentStatus?> restartIfDesired(TargetProfile x, {String? logDir}) => _locked(x, () async {
        final now = await registry.get(x.id);
        if (now == null || now.desired != 'running') return null;
        return _spawn(x, logDir);
      });

  Future<AgentStatus> _spawn(TargetProfile x, String? logDir) async {
        final c = client(x);
        final running = await c.status();
        if (running != null) return running;
        final old = await legacyAgentFor(x);
        if (old != null) throw LegacyAgentRunning(old);
        if (!File(binaryPath).existsSync()) {
          throw StateError('target-agent binary not found: $binaryPath');
        }
        final env = <String, String>{
          ...Platform.environment,
          'IDR_CONFIG': configPath(x),
          if (logDir != null) 'IDR_LOG_DIR': logDir,
        }..remove('IDR_ENTITLEMENT_JWT');
        final proc = await Process.start(
          binaryPath,
          const [],
          workingDirectory: x.dir,
          environment: env,
          includeParentEnvironment: false,
          mode: ProcessStartMode.detached,
        );
        final deadline = DateTime.now().add(startTimeout);
        while (DateTime.now().isBefore(deadline)) {
          final s = await c.status();
          if (s != null) return s;
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
        // Never leave it running: the next start would add another copy, and
        // copies of one host knock each other off Presence.
        Process.killPid(proc.pid);
        throw StateError(
          'The Target agent at $binaryPath did not answer within '
          '${startTimeout.inSeconds} s, so it was stopped. It may be an older '
          'version without profile support; see its log.',
        );
  }

  /// The pre-profile agent still serving [x]'s folder, if [x] is the
  /// migrated profile. It uses the old pipe name, so `status()` can't see it,
  /// and a second agent there would knock it off Presence: callers refuse to
  /// start until the user stops it (ADR-0020 Migration).
  Future<LegacyAgent?> legacyAgentFor(TargetProfile x) async {
    if (!x.legacy) return null;
    final old = await findLegacyAgent(Directory(x.dir));
    if (old == null) return null;
    // A stale PID file whose PID now belongs to a profile agent.
    for (final other in await registry.list()) {
      if ((await client(other).status())?.pid == old.pid) return null;
    }
    return old;
  }

  /// Intentional stop: records `stopped` first, so no client restarts it,
  /// then asks the agent to drain and exit. Kills it only if it ignores that.
  /// True when an agent was running.
  Future<bool> stop(TargetProfile x) => _locked(x, () async {
        await registry.setDesired(x.id, desired: 'stopped', keep: false);
        final c = client(x);
        final s = await c.status();
        if (s == null) return false;
        await c.shutdown();
        final deadline = DateTime.now().add(stopTimeout);
        while (DateTime.now().isBefore(deadline)) {
          if (await c.status() == null) return true;
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
        // The pid comes from the live agent's own status, so it can't be a
        // reused pid from a stale file.
        Process.killPid(s.pid);
        return true;
      });

  /// Keep [x] serving with no app attached (or stop keeping it).
  Future<AgentStatus?> keep(TargetProfile x, bool on) => _locked(x, () async {
        await registry.setDesired(x.id, keep: on);
        return client(x).keep(on);
      });
}

/// Binds an [IdrTarget] to one profile: its folder, its own agent (started
/// detached, shared with the other app) and its registry entry.
class AgentProfileBinding {
  const AgentProfileBinding({
    required this.profile,
    required this.launcher,
    this.workerThreads,
    this.idleShutdownSeconds = 60,
  });

  final TargetProfile profile;
  final ProfileAgentLauncher launcher;

  /// `[runtime].worker_threads`; null = min(4, CPU count).
  final int? workerThreads;

  /// `[runtime].idle_shutdown_seconds`.
  final int idleShutdownSeconds;
}
