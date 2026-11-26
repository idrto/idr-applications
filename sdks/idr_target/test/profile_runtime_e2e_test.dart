import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:idr_target/src/agent/agent_runtime.dart';
import 'package:idr_target/src/config.dart';
import 'package:idr_target/src/entitlement/agent_token_client.dart';
import 'package:idr_target/src/profiles/agent_launcher.dart';
import 'package:idr_target/src/profiles/profile_registry.dart';
import 'package:idr_target/src/state/agent_runtime_status.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// ADR-0020: [AgentRuntime] in profile mode against the real `target-agent`
/// (opt-in, Presence unreachable):
///   IDR_E2E_AGENT_BIN=…/target-agent.exe
///   IDR_E2E_DISCOVERY_URL=http://127.0.0.1:<port>/d.json (local, unsigned)
void main() {
  final bin = Platform.environment['IDR_E2E_AGENT_BIN'];
  final discovery = Platform.environment['IDR_E2E_DISCOVERY_URL'];
  final skip = bin == null || discovery == null ? 'set IDR_E2E_AGENT_BIN and IDR_E2E_DISCOVERY_URL' : null;

  // RFC 8032 test vector 1: a public, consistent Ed25519 pair (test only).
  final seed = _hex('9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60');
  final pub = _hex('d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a');
  final pem = '-----BEGIN PRIVATE KEY-----\n'
      '${base64Encode([..._hex('302e020100300506032b657004220420'), ...seed])}\n'
      '-----END PRIVATE KEY-----\n';
  final pubB64 = base64Url.encode(pub).replaceAll('=', '');

  late Directory tmp;
  late ProfileRegistry reg;
  late ProfileAgentLauncher launcher;

  IdrTargetConfig config() => IdrTargetConfig(
        controlPlaneUrl: Uri.parse('http://127.0.0.1:1'),
        agentBinaryPath: bin ?? '',
        discoveryUrl: discovery,
        discoveryKey: '',
        agentRegion: 'eu-central',
        mode: IdrTargetMode.development,
        agentRestartInitialDelay: const Duration(milliseconds: 200),
      );

  /// One app's runtime for profile [x]; [statuses] records what it reports.
  AgentRuntime app(TargetProfile x, List<AgentRuntimeStatus> statuses, {int idle = 60}) => AgentRuntime(
        config: config(),
        configDir: () => Directory(x.dir),
        profile: AgentProfileBinding(profile: x, launcher: launcher, workerThreads: 2, idleShutdownSeconds: idle),
        onStatus: statuses.add,
      );

  Future<void> startIt(AgentRuntime r, {String token = 'h.p.s'}) => r.start(
        verifiedFqhn: 'laptop--e2e@example.com.idr.to',
        usingParty: 'e2e@example.com',
        entitlement: EntitlementToken(token: token, expiresAt: DateTime.now().add(const Duration(hours: 1))),
        services: const [],
        targetIdentityPem: pem,
        targetIdentityPublicB64url: pubB64,
      );

  Future<void> eventually(bool Function() ok, {int seconds = 15}) async {
    final end = DateTime.now().add(Duration(seconds: seconds));
    while (DateTime.now().isBefore(end)) {
      if (ok()) return;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    fail('condition not met within $seconds s');
  }

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('idr_runtime_e2e_');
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

  test('closing one app keeps the agent for the other; an explicit stop ends it for both', () async {
    final x = await reg.create('Shared');
    final guiStatus = <AgentRuntimeStatus>[];
    final cliStatus = <AgentRuntimeStatus>[];
    final gui = app(x, guiStatus);
    await startIt(gui);
    expect(gui.status, AgentRuntimeStatus.running);
    final pid = (await launcher.client(x).status())!.pid;

    final cli = app(x, cliStatus);
    expect(await cli.attachIfRunning(), isTrue, reason: 'the CLI sees the GUI\'s agent');
    expect(cli.status, AgentRuntimeStatus.running);

    await gui.dispose(); // GUI closes
    await Future<void>.delayed(const Duration(seconds: 1));
    final s = await launcher.client(x).status();
    expect(s?.pid, pid, reason: 'still the same agent, held by the CLI');
    expect(s!.leases, 1);

    await cli.stop(); // explicit stop from the CLI
    expect(await launcher.client(x).status(), isNull);
    expect(cli.status, AgentRuntimeStatus.stopped);
    expect((await reg.get(x.id))!.desired, 'stopped');
    await cli.dispose();
  }, skip: skip, timeout: const Timeout(Duration(minutes: 2)));

  test('a stop from the other app is never undone by a crash restart', () async {
    final x = await reg.create('Stopped');
    final statuses = <AgentRuntimeStatus>[];
    final gui = app(x, statuses);
    await startIt(gui);
    await launcher.stop(x); // the CLI stops it
    await eventually(() => gui.status == AgentRuntimeStatus.stopped);
    await Future<void>.delayed(const Duration(seconds: 2));
    expect(await launcher.client(x).status(), isNull, reason: 'not restarted');
    expect(statuses, isNot(contains(AgentRuntimeStatus.reconnecting)));
    await gui.dispose();
  }, skip: skip, timeout: const Timeout(Duration(minutes: 1)));

  test('a crashed agent is restarted while the user still wants it running', () async {
    final x = await reg.create('Crashy');
    final statuses = <AgentRuntimeStatus>[];
    final gui = app(x, statuses);
    await startIt(gui);
    final before = (await launcher.client(x).status())!.pid;
    Process.killPid(before, ProcessSignal.sigkill); // crash: no `stopping`
    await eventually(() => statuses.contains(AgentRuntimeStatus.reconnecting));
    await eventually(() => gui.status == AgentRuntimeStatus.running && statuses.last == AgentRuntimeStatus.running);
    final after = (await launcher.client(x).status())!.pid;
    expect(after, isNot(before), reason: 'a new agent');
    expect((await reg.get(x.id))!.desired, 'running');
    await gui.stop();
    await gui.dispose();
  }, skip: skip, timeout: const Timeout(Duration(minutes: 1)));

  test('a refreshed token reaches an agent another app started', () async {
    final x = await reg.create('Refresh');
    final gui = app(x, []);
    await startIt(gui, token: 'first.token.x');
    final cli = app(x, []);
    expect(await cli.attachIfRunning(), isTrue);
    await cli.applyFreshEntitlement(
      EntitlementToken(token: 'second.token.y', expiresAt: DateTime.now().add(const Duration(hours: 1))),
    );
    expect(File(p.join(x.dir, 'entitlement.jwt')).readAsStringSync(), 'second.token.y');
    await gui.stop();
    await gui.dispose();
    await cli.dispose();
  }, skip: skip, timeout: const Timeout(Duration(minutes: 1)));

  test('the profile TOML names the profile and caps the workers', () async {
    final x = await reg.create('Toml');
    final gui = app(x, []);
    await startIt(gui);
    final t = File(ProfileAgentLauncher.configPath(x)).readAsStringSync();
    expect(t, contains('[ipc]\nflavor = "dev"\nprofile_id = "${x.id}"'));
    expect(t, contains('worker_threads = 2'));
    expect(t, contains('metrics_listen = ""'));
    await gui.stop();
    await gui.dispose();
  }, skip: skip, timeout: const Timeout(Duration(minutes: 1)));
}

Uint8List _hex(String h) =>
    Uint8List.fromList([for (var i = 0; i < h.length; i += 2) int.parse(h.substring(i, i + 2), radix: 16)]);
