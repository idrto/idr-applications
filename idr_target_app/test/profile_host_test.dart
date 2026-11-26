import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idr_target/idr_target.dart';
import 'package:idr_target_app/target/profile_host.dart';
import 'package:path/path.dart' as p;

/// ADR-0020 §2 in the GUI: pick at start, switch, and keep the GUI's choice
/// apart from the CLI's. No agent runs (the binary doesn't exist).
void main() {
  late Directory tmp;
  late TargetProfiles profiles;

  setUpAll(() => IdrFlavor.init(['--flavor=dev']));

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('idr_gui_profiles_');
    final reg = ProfileRegistry(
      file: File(p.join(tmp.path, 'profiles.json')),
      profilesRoot: Directory(p.join(tmp.path, 'profiles')),
      legacyDir: Directory(p.join(tmp.path, 'legacy')),
    );
    profiles = TargetProfiles(app: 'gui', agentBinaryPath: p.join(tmp.path, 'none.exe'), registry: reg);
  });

  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('a first run gets Default and opens it', () async {
    final host = ProfileHost(profiles);
    await host.boot();
    expect(host.controller?.profile?.label, 'Default');
    host.dispose();
  });

  test('several profiles: the user picks, then switches; the CLI choice is untouched', () async {
    final work = await profiles.registry.create('Work');
    final home = await profiles.registry.create('Home');
    final cli = ProfileSelection(profiles.registry, File(p.join(tmp.path, 'selected-cli.json')));
    await cli.save(work.id);

    final host = ProfileHost(profiles);
    await host.boot();
    expect(host.controller, isNull);
    expect(host.choice!.map((x) => x.label), ['Work', 'Home']);

    await host.pick(work);
    expect(host.controller!.profile!.id, work.id);

    await host.switchTo(home, keepOld: true);
    expect(host.controller!.profile!.id, home.id);
    expect(await profiles.selection.saved(), home.id);
    expect(await cli.saved(), work.id);
    expect((await profiles.registry.get(work.id))!.keep, isFalse, reason: 'nothing was serving, so nothing to keep');
    host.dispose();
  });

  test("don't ask again: per profile wins over all, and survives a restart", () async {
    final work = await profiles.registry.create('Work');
    final home = await profiles.registry.create('Home');
    final host = ProfileHost(profiles);
    await host.boot();
    expect(host.rememberedSwitch(work.id), isNull);
    expect(host.hasRememberedSwitch, isFalse);

    await host.rememberSwitch(work.id, keep: false, forAll: false);
    expect(host.rememberedSwitch(work.id), isFalse);
    expect(host.rememberedSwitch(home.id), isNull, reason: 'only that profile');

    await host.rememberSwitch(home.id, keep: true, forAll: true);
    expect(host.rememberedSwitch(home.id), isTrue);
    expect(host.rememberedSwitch(work.id), isFalse, reason: "the profile's own choice wins");
    host.dispose();

    final again = ProfileHost(profiles);
    await again.boot();
    expect(again.rememberedSwitch(work.id), isFalse);
    expect(again.rememberedSwitch('other'), isTrue);
    await again.forgetSwitchChoices();
    expect(again.rememberedSwitch(work.id), isNull);
    expect(again.hasRememberedSwitch, isFalse);
    again.dispose();
  });
}
