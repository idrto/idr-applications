import 'dart:convert';
import 'dart:io';

import 'package:idr_target/src/agent/toml_writer.dart';
import 'package:idr_target/src/profiles/agent_control.dart';
import 'package:idr_target/src/profiles/profile_registry.dart';
import 'package:idr_target/src/profiles/profile_selection.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// ADR-0020 profile registry, selection and profile TOML.
void main() {
  late Directory tmp;
  late ProfileRegistry reg;

  ProfileRegistry registryIn(Directory d) => ProfileRegistry(
        file: File(p.join(d.path, 'roaming', 'profiles.json')),
        profilesRoot: Directory(p.join(d.path, 'local', 'profiles')),
        legacyDir: Directory(p.join(d.path, 'roaming', 'idr_target')),
      );

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('idr_profiles_');
    reg = registryIn(tmp);
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  group('ids', () {
    test('profile ids are UUIDv7 and safe for pipe and file names', () {
      final id = newProfileId();
      expect(id, matches(RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$')));
      expect(newProfileId(), isNot(id));
    });
  });

  group('registry', () {
    test('create gives each profile its own folder and record', () async {
      final a = await reg.create('Personal');
      expect(Directory(a.dir).existsSync(), isTrue);
      expect(p.isWithin(reg.profilesRoot.path, a.dir), isTrue);
      final rec = jsonDecode(File(p.join(a.dir, 'profile.json')).readAsStringSync());
      expect(rec['id'], a.id);
      expect((await reg.list()).map((x) => x.id), [a.id]);
    });

    test('labels are unique, case-insensitive and trimmed (U9)', () async {
      final a = await reg.create('Acme');
      await expectLater(reg.create(' acme '), throwsA(isA<ProfileException>().having((e) => e.code, 'code', 'label_taken')));
      await expectLater(reg.create('   '), throwsA(isA<ProfileException>().having((e) => e.code, 'code', 'label_invalid')));
      final b = await reg.create('Personal');
      await expectLater(reg.rename(b.id, 'ACME'), throwsA(isA<ProfileException>()));
      expect((await reg.rename(a.id, 'Acme Corp')).label, 'Acme Corp');
      expect((await reg.resolve('acme corp'))!.id, a.id, reason: 'labels resolve case-insensitively');
      expect((await reg.resolve(b.id))!.id, b.id);
    });

    test('concurrent creates lose no entry', () async {
      final made = await Future.wait([for (var i = 0; i < 20; i++) reg.create('p$i')]);
      expect((await reg.list()).map((x) => x.id).toSet(), made.map((x) => x.id).toSet());
    });

    test('a profile keeps its account; another user is refused', () async {
      final a = await reg.create('Work');
      await reg.bindAccount(a.id, userId: 'u1', email: 'Me@Example.com', plan: 'enterprise', organizationId: 'o1', orgSlug: 'acme');
      // A renamed org slug or changed email keeps the same profile.
      final again = await reg.bindAccount(a.id, userId: 'u1', email: 'new@example.com', plan: 'enterprise', organizationId: 'o1', orgSlug: 'acme-inc');
      expect(again.orgSlug, 'acme-inc');
      expect(again.accountKey, 'u1|enterprise|o1|');
      await expectLater(
        reg.bindAccount(a.id, userId: 'u2', email: 'other@example.com'),
        throwsA(isA<ProfileException>().having((e) => e.code, 'code', 'account_mismatch')),
      );
    });

    test('two profiles cannot hold the same account and role', () async {
      final a = await reg.create('A');
      final b = await reg.create('B');
      await reg.bindAccount(a.id, userId: 'u1', email: 'me@example.com', plan: 'personal', organizationId: 'me1');
      await expectLater(
        reg.bindAccount(b.id, userId: 'u1', email: 'me@example.com', plan: 'personal', organizationId: 'me1'),
        throwsA(isA<ProfileException>().having((e) => e.code, 'code', 'account_exists')),
      );
      // Same user, another role: allowed.
      await reg.bindAccount(b.id, userId: 'u1', email: 'me@example.com', plan: 'enterprise', organizationId: 'o9');
    });

    test('sign-in (no role yet) lets one account open a second profile', () async {
      final a = await reg.create('Admin');
      final b = await reg.create('Zone');
      await reg.bindAccount(a.id, userId: 'u1', email: 'me@example.com');
      await reg.bindAccount(b.id, userId: 'u1', email: 'me@example.com');
      expect((await reg.get(b.id))!.userId, 'u1');
    });

    test('without a user id the email decides until one arrives', () async {
      final a = await reg.create('A');
      await reg.bindAccount(a.id, email: 'Me@Example.com', plan: 'personal');
      await reg.bindAccount(a.id, userId: 'u1', email: 'me@example.com', plan: 'personal');
      expect((await reg.get(a.id))!.userId, 'u1');
      await expectLater(reg.bindAccount(a.id, email: 'x@example.com'), throwsA(isA<ProfileException>()));
    });

    test('desired state and keep are recorded', () async {
      final a = await reg.create('A');
      await reg.setDesired(a.id, desired: 'running', keep: true);
      final x = (await reg.get(a.id))!;
      expect([x.desired, x.keep], ['running', true]);
    });

    test('remove keeps files unless asked, and leaves other profiles alone', () async {
      final a = await reg.create('A');
      final b = await reg.create('B');
      File(p.join(b.dir, 'keep.me')).writeAsStringSync('x');
      await reg.remove(a.id);
      expect(Directory(a.dir).existsSync(), isTrue);
      final c = await reg.create('C');
      await reg.remove(c.id, deleteFiles: true);
      expect(Directory(c.dir).existsSync(), isFalse);
      expect(File(p.join(b.dir, 'keep.me')).existsSync(), isTrue);
      expect((await reg.list()).map((x) => x.id), [b.id]);
    });

    test('a corrupt registry is rebuilt from the profile records', () async {
      final a = await reg.create('A');
      final b = await reg.create('B');
      reg.file.writeAsStringSync('{not json');
      expect((await reg.list()).map((x) => x.id).toSet(), {a.id, b.id});
    });

    test('a registry from a newer version is refused, not overwritten', () async {
      reg.file.parent.createSync(recursive: true);
      reg.file.writeAsStringSync(jsonEncode({'schema': 99, 'profiles': []}));
      await expectLater(reg.list(), throwsStateError);
      expect(jsonDecode(reg.file.readAsStringSync())['schema'], 99);
    });
  });

  group('migration', () {
    test('adopts the existing Target folder in place, once', () async {
      final legacy = reg.legacyDir;
      Directory(p.join(legacy.path, 'secure')).createSync(recursive: true);
      File(p.join(legacy.path, 'secure', 'auth.json')).writeAsStringSync('ENCRYPTED');
      File(p.join(legacy.path, 'target.identity.key')).writeAsStringSync('KEY');
      final before = {for (final f in legacy.listSync(recursive: true).whereType<File>()) f.path: f.readAsStringSync()};

      final x = await reg.migrate();
      expect(x, isNotNull);
      expect(x!.dir, legacy.path, reason: 'no files move');
      expect(x.legacy, isTrue);
      expect(x.label, 'Default');
      for (final e in before.entries) {
        expect(File(e.key).readAsStringSync(), e.value, reason: '${e.key} unchanged');
      }
      expect(await reg.migrate(), isNull, reason: 'idempotent');
      expect((await reg.list()).single.id, x.id);
    });

    test('a stale PID file does not block migration and is removed (K-4)', () async {
      final legacy = reg.legacyDir..createSync(recursive: true);
      File(p.join(legacy.path, 'target.local.toml')).writeAsStringSync('# legacy');
      final pidFile = File(p.join(legacy.path, 'target-agent.pid'))..writeAsStringSync('2147480000\n');
      expect(await reg.migrate(), isNotNull, reason: 'no such process: nothing runs');
      expect(pidFile.existsSync(), isFalse, reason: 'a reused PID can never match later');
    });

    test('a fresh machine gets an empty registry', () async {
      expect(await reg.migrate(), isNull);
      expect(await reg.list(), isEmpty);
      expect(reg.file.existsSync(), isTrue);
    });
  });

  group('agent status', () {
    test('reads serving work and superseded state; older agents default to none (A-1, A-7)', () {
      final now = AgentStatus({
        'relay_streams_active': 2,
        'acme_in_progress': true,
        'presence': [
          {'role': 'primary', 'connected': true, 'superseded': false},
          {'role': 'secondary', 'connected': false, 'superseded': true},
        ],
      });
      expect([now.relayStreamsActive, now.acmeInProgress, now.presenceSuperseded], [2, true, true]);
      final old = AgentStatus({'presence': [{'role': 'primary', 'connected': true}]});
      expect([old.relayStreamsActive, old.acmeInProgress, old.presenceSuperseded], [0, false, false]);
    });
  });

  group('selection', () {
    File prefs(String app) => File(p.join(tmp.path, '$app.json'));

    test('no profile, one profile, several profiles', () async {
      final gui = ProfileSelection(reg, prefs('gui'));
      expect(await gui.resolve(), isA<NoProfiles>());
      final a = await reg.create('A');
      final one = await gui.resolve();
      expect((one as Selected).profile.id, a.id);
      expect(await gui.saved(), a.id, reason: 'the only profile is saved');
      await reg.create('B');
      final cli = ProfileSelection(reg, prefs('cli'));
      expect(await cli.resolve(), isA<ChoiceRequired>(), reason: 'several and nothing saved: ask');
      expect((await gui.resolve() as Selected).profile.id, a.id, reason: 'saved choice restored');
    });

    test('each application keeps its own selection', () async {
      final a = await reg.create('A');
      final b = await reg.create('B');
      final gui = ProfileSelection(reg, prefs('gui'));
      final cli = ProfileSelection(reg, prefs('cli'));
      await gui.resolve(explicit: a.id);
      await cli.resolve(explicit: 'b');
      expect((await gui.resolve() as Selected).profile.id, a.id);
      expect((await cli.resolve() as Selected).profile.id, b.id);
    });

    test('a removed selection falls back, an unknown explicit one is reported', () async {
      final a = await reg.create('A');
      final b = await reg.create('B');
      final gui = ProfileSelection(reg, prefs('gui'));
      await gui.save(a.id);
      await reg.remove(a.id);
      expect((await gui.resolve() as Selected).profile.id, b.id);
      expect(await gui.resolve(explicit: 'nope'), isA<UnknownProfile>());
    });
  });

  group('profile TOML', () {
    TomlWriter writer({ProfileAgentToml? profile}) => TomlWriter(
          fqhn: 'laptop--me@example.com.idr.to',
          agentRegion: 'eu-central',
          usingParty: 'me@example.com',
          discoveryUrl: 'https://example.invalid/d.json',
          discoveryKey: 'k',
          services: const [],
          profile: profile,
        );

    test('without a profile the TOML is today\'s', () {
      final t = writer().toToml();
      expect(t, contains('metrics_listen = "127.0.0.1:9091"'));
      expect(t, isNot(contains('[ipc]')));
      expect(t, isNot(contains('[runtime]')));
    });

    test('a profile agent gets ipc, runtime and no metrics port', () {
      final t = writer(
        profile: const ProfileAgentToml(flavor: 'dev', profileId: 'abc-1', dataDir: r'C:\p\transfers'),
      ).toToml();
      expect(t, contains('metrics_listen = ""'));
      expect(t, contains('[ipc]\nflavor = "dev"\nprofile_id = "abc-1"'));
      expect(t, contains('worker_threads = ${ProfileAgentToml.defaultWorkerThreads}'));
      expect(t, contains('idle_shutdown_seconds = 60'));
      expect(t, contains(r'data_dir = "C:\\p\\transfers"'));
    });

    test('default workers are min(4, CPU count)', () {
      final n = Platform.numberOfProcessors;
      expect(ProfileAgentToml.defaultWorkerThreads, n >= 4 ? 4 : n);
    });
  });
}
