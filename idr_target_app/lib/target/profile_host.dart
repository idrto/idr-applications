import 'package:flutter/foundation.dart';
import 'package:idr_target/idr_target.dart';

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

  Future<void> boot() async {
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
    } catch (e) {
      error = describeError(e);
    }
    notifyListeners();
  }

  Future<void> _open(TargetProfile x) async {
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
    controller?.dispose();
    super.dispose();
  }
}
