import 'dart:io';

import 'package:idr_target/src/profiles/agent_launcher.dart';
import 'package:idr_target/src/profiles/profile_registry.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// An agent that never answers on its profile pipe (e.g. an older install
/// found on PATH) must not be left running: each retry would add another
/// copy, and copies of one host keep knocking each other off Presence.
void main() {
  late Directory tmp;
  late String exe;

  setUpAll(() async {
    tmp = Directory.systemTemp.createTempSync('idr_silent_agent_');
    exe = p.join(tmp.path, Platform.isWindows ? 'silent.exe' : 'silent');
    // `dart` from PATH: under `flutter test` the running executable is flutter_tester.
    final r = await Process.run('dart', ['compile', 'exe', 'test/fixtures/silent_agent.dart', '-o', exe], runInShell: true);
    expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
  });

  tearDownAll(() async {
    if (Platform.isWindows) await Process.run('taskkill', ['/F', '/IM', p.basename(exe)]);
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<int> running() async {
    if (!Platform.isWindows) {
      final r = await Process.run('pgrep', ['-f', exe]);
      return (r.stdout as String).trim().split('\n').where((l) => l.isNotEmpty).length;
    }
    final r = await Process.run('tasklist', ['/FI', 'IMAGENAME eq ${p.basename(exe)}', '/NH']);
    return RegExp(RegExp.escape(p.basename(exe))).allMatches(r.stdout as String).length;
  }

  test('a start that gets no answer stops what it started, and says why', () async {
    final reg = ProfileRegistry(
      file: File(p.join(tmp.path, 'profiles.json')),
      profilesRoot: Directory(p.join(tmp.path, 'profiles')),
      legacyDir: Directory(p.join(tmp.path, 'legacy')),
    );
    final x = await reg.create('Old');
    final launcher = ProfileAgentLauncher(
      registry: reg,
      binaryPath: exe,
      flavor: 'dev',
      startTimeout: const Duration(seconds: 2),
    );
    for (var i = 0; i < 3; i++) {
      await expectLater(launcher.start(x), throwsA(isA<StateError>().having((e) => e.message, 'message', contains('older'))));
    }
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(await running(), 0, reason: 'no copy may be left behind');
  }, timeout: const Timeout(Duration(minutes: 2)));
}
