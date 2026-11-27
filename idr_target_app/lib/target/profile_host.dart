import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:idr_target/idr_target.dart';
import 'package:path/path.dart' as p;

import 'target_controller.dart';
import 'target_env.dart';

/// The GUI's profiles (ADR-0020 §2): picks one at start and switches on
/// request. Each profile gets its own [TargetController]; the CLI's choice is
/// separate (`selected-cli.json`).
class ProfileHost extends ChangeNotifier {
  ProfileHost([TargetProfiles? profiles])
      : profiles = profiles ??
            TargetProfiles(app: 'gui', agentBinaryPath: resolveAgentBinary() ?? agentBinaryName);

  final TargetProfiles profiles;

  /// The selected profile's controller; null while the user must choose.
  TargetController? controller;

  /// Several profiles and no saved choice: the picker shows these.
  List<TargetProfile>? choice;

  List<TargetProfile> all = const [];
  String? error;

  /// An agent from the pre-profile version still serves the folder this app
  /// would adopt or open (ADR-0020 Migration). Nothing opens until the user
  /// stops it ([stopLegacyAgentAndRetry]).
  LegacyAgent? legacyAgent;

  /// Profile ids whose agent reports `presence[].superseded`: another agent
  /// with the same host identity runs somewhere.
  Set<String> superseded = const {};

  /// Profile ids whose agent answers (any app's), refreshed every 5 s.
  Set<String> serving = const {};
  Timer? _poll;

  Future<void> refreshServing() async {
    final now = <String>{};
    final dup = <String>{};
    for (final x in all) {
      final s = await profiles.launcher.client(x).status();
      if (s == null) continue;
      now.add(x.id);
      if (s.presenceSuperseded) dup.add(x.id);
    }
    if (setEquals(now, serving) && setEquals(dup, superseded)) return;
    serving = now;
    superseded = dup;
    notifyListeners();
  }

  /// Serving profiles, the current one included.
  List<TargetProfile> get servingProfiles => [for (final x in all) if (serving.contains(x.id)) x];

  /// Stops every serving agent (an intentional stop, for every app).
  Future<void> stopAll() async {
    for (final x in servingProfiles) {
      final c = controller;
      if (c != null && c.profile?.id == x.id) {
        await c.target.stop();
      } else {
        await profiles.launcher.stop(x);
      }
    }
    await refreshServing();
  }

  /// Quit, leaving serving agents up: their keep flag holds them once this
  /// app's leases are gone (they serve until their token expires, U1).
  Future<void> keepAllServing() async {
    for (final x in servingProfiles) {
      await profiles.launcher.keep(x, true);
    }
  }

  // --- Remembered switch choice ("Don't ask again") -------------------------

  /// `{"all": "keep"|"stop", "profiles": {"<id>": "keep"|"stop"}}`, GUI only.
  File get _switchFile => File(p.join(profiles.registry.file.parent.path, 'switch-gui.json'));
  Map<String, dynamic> _switch = const {};

  Future<void> _loadSwitch() async {
    try {
      _switch = jsonDecode(await _switchFile.readAsString()) as Map<String, dynamic>;
    } catch (_) {
      _switch = const {};
    }
  }

  /// What to do with [profileId]'s serving agent on a switch without asking:
  /// true keep, false stop, null ask. The profile's own choice wins.
  bool? rememberedSwitch(String profileId) {
    final v = (_switch['profiles'] as Map?)?[profileId] ?? _switch['all'];
    return v == null ? null : v == 'keep';
  }

  bool get hasRememberedSwitch =>
      _switch['all'] != null || ((_switch['profiles'] as Map?)?.isNotEmpty ?? false);

  Future<void> rememberSwitch(String profileId, {required bool keep, required bool forAll}) async {
    final v = keep ? 'keep' : 'stop';
    final next = {
      ..._switch,
      if (forAll) 'all': v,
      if (!forAll) 'profiles': {...?(_switch['profiles'] as Map?), profileId: v},
    };
    await _switchFile.writeAsString(jsonEncode(next));
    _switch = next;
    notifyListeners();
  }

  Future<void> forgetSwitchChoices() async {
    if (_switchFile.existsSync()) await _switchFile.delete();
    _switch = const {};
    notifyListeners();
  }

  Future<void> boot() async {
    await _loadSwitch();
    _poll ??= Timer.periodic(const Duration(seconds: 5), (_) => unawaited(refreshServing()));
    legacyAgent = null;
    error = null;
    try {
      final r = await profiles.select();
      all = await profiles.registry.list();
      switch (r) {
        case Selected(:final profile):
          await _open(profile);
        case ChoiceRequired(profiles: final list):
          choice = list;
        case NoProfiles() || UnknownProfile():
          error = 'No profile could be opened.';
      }
    } on LegacyAgentRunning catch (e) {
      legacyAgent = e.agent;
    } catch (e) {
      error = describeError(e);
    }
    notifyListeners();
    await refreshServing();
  }

  /// The user agreed to stop the pre-profile agent: stop it, then boot again.
  Future<void> stopLegacyAgentAndRetry() async {
    final old = legacyAgent;
    if (old == null) return;
    if (!await stopLegacyAgent(old)) {
      error = 'The older Target agent (process ${old.pid}) did not stop. '
          'Close it from Task Manager, then open this app again.';
      legacyAgent = null;
      notifyListeners();
      return;
    }
    await boot();
  }

  Future<void> _open(TargetProfile x) async {
    // The migrated folder may still be served by the pre-profile agent: open
    // nothing until the user stops it.
    final old = await profiles.launcher.legacyAgentFor(x);
    if (old != null) {
      legacyAgent = old;
      notifyListeners();
      return;
    }
    final c = TargetController.forProfile(profiles, x);
    controller = c;
    choice = null;
    notifyListeners();
    await c.boot();
  }

  /// Picker answer at start (nothing to keep or stop yet).
  Future<void> pick(TargetProfile x) async {
    await profiles.selection.save(x.id);
    await _open(x);
  }

  /// Switch the GUI to [x]. The old profile's agent keeps serving when
  /// [keepOld] (its keep flag holds it without this app), else it stops.
  Future<void> switchTo(TargetProfile x, {required bool keepOld}) async {
    final old = controller;
    if (old != null) {
      if (old.agentRunning) {
        if (keepOld) {
          await profiles.launcher.keep(old.profile!, true);
        } else {
          await old.target.stop();
        }
      }
      controller = null;
      notifyListeners();
      old.dispose();
      await old.closed;
    }
    await pick(x);
    all = await profiles.registry.list();
    notifyListeners();
  }

  Future<TargetProfile> create(String label) async {
    final x = await profiles.registry.create(label);
    all = await profiles.registry.list();
    notifyListeners();
    return x;
  }

  Future<void> rename(TargetProfile x, String label) async {
    final y = await profiles.registry.rename(x.id, label);
    all = await profiles.registry.list();
    if (controller?.profile?.id == y.id) controller!.profile = y;
    notifyListeners();
  }

  @override
  void dispose() {
    _poll?.cancel();
    controller?.dispose();
    super.dispose();
  }
}
