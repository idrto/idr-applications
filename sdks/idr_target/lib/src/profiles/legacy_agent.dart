import 'dart:io';

import 'package:path/path.dart' as p;

/// A `target-agent` started by a pre-profile build (ADR-0020 "Migration"):
/// it serves the legacy folder through the old pipe name, so the profile
/// launcher can't see it, and a second agent for that folder would knock it
/// off Presence (same host, same identity).
class LegacyAgent {
  const LegacyAgent({required this.pid, required this.dir});

  final int pid;

  /// The folder it serves (the legacy `idr_target` folder).
  final String dir;
}

/// Thrown instead of adopting or starting [agent]'s folder while it runs.
/// Nothing is stopped automatically: the app asks the user first.
class LegacyAgentRunning implements Exception {
  const LegacyAgentRunning(this.agent);

  final LegacyAgent agent;

  @override
  String toString() =>
      'A Target agent from an older version (process ${agent.pid}) is still running for this '
      'machine. Stop it before continuing.';
}

/// The pre-profile agent running for [dir], if any. The old `ProcessManager`
/// wrote `target-agent.pid` there; the process must still exist and be a
/// `target-agent`, so a stale file or a reused PID never matches.
// ponytail: image name only, not start time; add the start-time check from
// ADR-0020 "Stop" if a reused PID ever lands on another target-agent.
Future<LegacyAgent?> findLegacyAgent(Directory dir) async {
  final file = File(p.join(dir.path, 'target-agent.pid'));
  if (!file.existsSync()) return null;
  final found = int.tryParse((await file.readAsString()).trim());
  if (found == null || found <= 0 || found == pid) return null;
  if (!await isTargetAgentProcess(found)) {
    // Stale (the agent exited without cleaning up): drop it, so a reused PID
    // can never match later.
    try {
      file.deleteSync();
    } catch (_) {}
    return null;
  }
  return LegacyAgent(pid: found, dir: dir.path);
}

/// Whether [pid] is a running `target-agent` process.
Future<bool> isTargetAgentProcess(int pid) async {
  try {
    if (Platform.isWindows) {
      final r = await Process.run('tasklist', ['/FI', 'PID eq $pid', '/FO', 'CSV', '/NH']);
      // "target-agent.exe","1234",...  (or "INFO: No tasks ..." when gone)
      return (r.stdout as String)
          .split(RegExp(r'\r?\n'))
          .any((l) => l.toLowerCase().startsWith('"target-agent.exe","$pid"'));
    }
    final r = await Process.run('ps', ['-p', '$pid', '-o', 'comm=']);
    return r.exitCode == 0 && (r.stdout as String).trim().endsWith('target-agent');
  } catch (_) {
    return false;
  }
}

/// Stops [agent] after the user agreed. A pre-profile agent has no
/// `agent_shutdown`, so this is the old hard stop. True once it is gone;
/// the stale PID file is removed then.
Future<bool> stopLegacyAgent(LegacyAgent agent, {Duration timeout = const Duration(seconds: 10)}) async {
  if (!await isTargetAgentProcess(agent.pid)) return true;
  Process.killPid(agent.pid);
  final end = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(end)) {
    if (!await isTargetAgentProcess(agent.pid)) {
      try {
        File(p.join(agent.dir, 'target-agent.pid')).deleteSync();
      } catch (_) {}
      return true;
    }
    await Future<void>.delayed(const Duration(milliseconds: 200));
  }
  return false;
}
