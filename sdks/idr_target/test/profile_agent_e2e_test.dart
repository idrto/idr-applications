import 'dart:async';
import 'dart:io';

import 'package:idr_target/src/profiles/agent_launcher.dart';
import 'package:idr_target/src/profiles/legacy_agent.dart';
import 'package:idr_target/src/profiles/profile_registry.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// ADR-0020 against the real `target-agent` (opt-in: needs the binary and an
/// offline base config whose Presence is unreachable).
///
///   IDR_E2E_AGENT_BIN=…/target-agent.exe
///   IDR_E2E_BASE_TOML=…/base.toml   (no [file_transfer], [runtime], [ipc])
void main() {
  final bin = Platform.environment['IDR_E2E_AGENT_BIN'];
  final base = Platform.environment['IDR_E2E_BASE_TOML'];
  final skip = bin == null || base == null ? 'set IDR_E2E_AGENT_BIN and IDR_E2E_BASE_TOML' : null;

  late Directory tmp;
  late ProfileRegistry reg;
  late ProfileAgentLauncher launcher;

  /// Agents a test started itself (not through the launcher).
  final spawned = <Process>[];

  String esc(String s) => s.replaceAll(r'\', r'\\');

  Future<TargetProfile> profile(String label, {int idle = 60}) async {
    final x = await reg.create(label);
    File(ProfileAgentLauncher.configPath(x)).writeAsStringSync(
      '${File(base!).readAsStringSync()}\n'
      '[file_transfer]\nenabled = false\ndata_dir = "${esc(ProfileAgentLauncher.dataDir(x))}"\n\n'
      '[runtime]\nworker_threads = 2\nidle_shutdown_seconds = $idle\n\n'
      '[ipc]\nflavor = "dev"\nprofile_id = "${x.id}"\n',
    );
    return x;
  }

  String agentToml(String dataDir, {String? profileId}) =>
      '${File(base!).readAsStringSync()}\n'
      '[file_transfer]\nenabled = false\ndata_dir = "${esc(dataDir)}"\n\n'
      '[runtime]\nworker_threads = 2\n\n'
      '${profileId == null ? '' : '[ipc]\nflavor = "dev"\nprofile_id = "$profileId"\n'}';

  Future<Process> spawnAgent(String dir, String config) async {
    final proc = await Process.start(bin!, const [],
        workingDirectory: dir, environment: {...Platform.environment, 'IDR_CONFIG': config});
    unawaited(proc.stdout.drain<void>());
    unawaited(proc.stderr.drain<void>());
    spawned.add(proc);
    return proc;
  }

  /// The agent as the pre-profile SDK ran it: no `[ipc]` (old pipe name) and
  /// a `target-agent.pid` next to its config.
  Future<Process> startLegacy(Directory dir) async {
    dir.createSync(recursive: true);
    final cfg = File(p.join(dir.path, 'target.local.toml'))
      ..writeAsStringSync(agentToml(p.join(dir.path, 'transfers')));
    final proc = await spawnAgent(dir.path, cfg.path);
    File(p.join(dir.path, 'target-agent.pid')).writeAsStringSync('${proc.pid}\n');
    await Future<void>.delayed(const Duration(seconds: 2));
    return proc;
  }

  Future<void> eventually(Future<bool> Function() ok, {int seconds = 10}) async {
    final end = DateTime.now().add(Duration(seconds: seconds));
    while (DateTime.now().isBefore(end)) {
      if (await ok()) return;
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    fail('condition not met within $seconds s');
  }

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('idr_profile_e2e_');
    reg = ProfileRegistry(
      file: File(p.join(tmp.path, 'profiles.json')),
      profilesRoot: Directory(p.join(tmp.path, 'profiles')),
      legacyDir: Directory(p.join(tmp.path, 'legacy')),
    );
    launcher = ProfileAgentLauncher(registry: reg, binaryPath: bin ?? '', flavor: 'dev');
  });

  tearDown(() async {
    for (final x in await reg.list()) {
      await launcher.stop(x);
    }
    for (final proc in spawned) {
      proc.kill();
    }
    spawned.clear();
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('two apps starting one profile share one agent; leases, keep and stop', () async {
    final x = await profile('A');
    final cli = ProfileAgentLauncher(registry: reg, binaryPath: bin!, flavor: 'dev');
    final both = await Future.wait([launcher.start(x), cli.start(x)]);
    expect(both[0].pid, both[1].pid, reason: 'one agent for one profile');
    expect([both[0].flavor, both[0].profileId], ['dev', x.id]);
    expect((await reg.get(x.id))!.desired, 'running');

    final c = launcher.client(x);
    final a = (await c.attach())!;
    expect(a.initial.leases, 1);
    expect((await launcher.keep(x, true))!.keep, isTrue);
    await a.release();
    await eventually(() async => (await c.status())!.leases == 0);

    final watcher = (await c.attach())!;
    final seen = <String>[];
    final closed = Completer<void>();
    watcher.events.listen(
      (e) => seen.add(e['event'] == 'stopping' ? 'stopping:${e['reason']}' : '${e['event']}'),
      onDone: closed.complete,
    );
    final t0 = DateTime.now();
    expect(await launcher.stop(x), isTrue);
    await closed.future.timeout(const Duration(seconds: 5));
    expect(seen.last, 'stopping:requested', reason: 'stopping is the last event: $seen');
    expect(await c.status(), isNull);
    expect(DateTime.now().difference(t0).inSeconds, lessThan(5));
    final after = (await reg.get(x.id))!;
    expect([after.desired, after.keep], ['stopped', false]);
    await watcher.release();
  }, skip: skip, timeout: const Timeout(Duration(minutes: 2)));

  test('an unattached agent stops itself after the idle grace; desired stays running', () async {
    final x = await profile('Idle', idle: 3);
    await launcher.start(x);
    final c = launcher.client(x);
    await eventually(() async => await c.status() == null, seconds: 12);
    expect((await reg.get(x.id))!.desired, 'running', reason: 'idle exit is not a user stop');
  }, skip: skip, timeout: const Timeout(Duration(minutes: 1)));

  test('a held lease keeps it past the grace; releasing it lets it stop', () async {
    final x = await profile('Held', idle: 3);
    await launcher.start(x);
    final c = launcher.client(x);
    final lease = (await c.attach())!;
    await Future<void>.delayed(const Duration(seconds: 6));
    expect(await c.status(), isNotNull, reason: 'lease holds it');
    await lease.release();
    await eventually(() async => await c.status() == null, seconds: 12);
  }, skip: skip, timeout: const Timeout(Duration(minutes: 1)));

  test('profiles never see each other\'s agent', () async {
    final x = await profile('X');
    final y = await profile('Y');
    final sx = await launcher.start(x);
    expect(await launcher.client(y).status(), isNull);
    final sy = await launcher.start(y);
    expect(sy.pid, isNot(sx.pid));
    await launcher.stop(x);
    expect(await launcher.client(y).status(), isNotNull, reason: 'stopping X leaves Y running');
  }, skip: skip, timeout: const Timeout(Duration(minutes: 1)));

  test('agent_status reports serving work and superseded state (A-1, A-7)', () async {
    final x = await profile('Status');
    final s = await launcher.start(x);
    expect(s.raw['relay_streams_active'], 0);
    expect(s.raw['acme_in_progress'], isFalse);
    expect([for (final e in s.raw['presence'] as List) (e as Map).containsKey('superseded')], everyElement(isTrue));
    expect(s.presenceSuperseded, isFalse);
  }, skip: skip, timeout: const Timeout(Duration(minutes: 1)));

  test('a second agent on the same folder exits 3 even with another pipe name (A-8)', () async {
    final x = await profile('Folder');
    final first = await launcher.start(x);
    final other = File(p.join(x.dir, 'other.toml'))
      ..writeAsStringSync(agentToml(ProfileAgentLauncher.dataDir(x), profileId: 'other-pipe'));
    final second = await spawnAgent(x.dir, other.path);
    expect(await second.exitCode.timeout(const Duration(seconds: 20)), 3);
    expect((await launcher.client(x).status())?.pid, first.pid, reason: 'the first agent keeps serving');
  }, skip: skip, timeout: const Timeout(Duration(minutes: 1)));

  test('migration waits while a pre-profile agent serves the folder (K-4)', () async {
    final legacy = await startLegacy(reg.legacyDir);
    await expectLater(reg.migrate(), throwsA(isA<LegacyAgentRunning>()));
    expect(reg.file.existsSync(), isFalse, reason: 'nothing adopted while it runs');
    final old = (await findLegacyAgent(reg.legacyDir))!;
    expect(old.pid, legacy.pid);
    expect(await stopLegacyAgent(old), isTrue);
    expect(File(p.join(reg.legacyDir.path, 'target-agent.pid')).existsSync(), isFalse);
    expect((await reg.migrate())!.dir, reg.legacyDir.path);
  }, skip: skip, timeout: const Timeout(Duration(minutes: 1)));

  test('the migrated profile will not start next to a pre-profile agent (K-4)', () async {
    reg.legacyDir.createSync(recursive: true);
    File(p.join(reg.legacyDir.path, 'target.local.toml')).writeAsStringSync('# legacy');
    final x = (await reg.migrate())!;
    final legacy = await startLegacy(reg.legacyDir);
    await expectLater(launcher.start(x), throwsA(isA<LegacyAgentRunning>()));
    expect(await stopLegacyAgent(LegacyAgent(pid: legacy.pid, dir: x.dir)), isTrue);
    File(ProfileAgentLauncher.configPath(x))
        .writeAsStringSync(agentToml(ProfileAgentLauncher.dataDir(x), profileId: x.id));
    expect((await launcher.start(x)).profileId, x.id, reason: 'starts once the old agent is gone');
  }, skip: skip, timeout: const Timeout(Duration(minutes: 1)));
}
