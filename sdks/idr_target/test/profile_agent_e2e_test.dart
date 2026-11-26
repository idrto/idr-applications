import 'dart:async';
import 'dart:io';

import 'package:idr_target/src/profiles/agent_launcher.dart';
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
}
