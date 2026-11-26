import 'dart:io';

import 'package:idr_session/idr_session.dart' show IdrFlavor;
import 'package:path/path.dart' as p;

import '../auth/session_store.dart';
import '../config.dart';
import '../idr_target.dart';
import 'agent_launcher.dart';
import 'profile_registry.dart';
import 'profile_selection.dart';

/// What one app (`gui` or `cli`) needs to work with profiles (ADR-0020): the
/// shared registry, this app's own selection, and one launcher.
class TargetProfiles {
  TargetProfiles({required String app, required String agentBinaryPath, ProfileRegistry? registry})
      : registry = registry ?? ProfileRegistry() {
    selection = ProfileSelection(this.registry, File(p.join(this.registry.file.parent.path, 'selected-$app.json')));
    launcher = ProfileAgentLauncher(registry: this.registry, binaryPath: agentBinaryPath, flavor: IdrFlavor.current.name);
  }

  final ProfileRegistry registry;
  late final ProfileSelection selection;
  late final ProfileAgentLauncher launcher;

  /// Adopts the pre-profile folder on first run, then resolves this app's
  /// profile. A machine with no profile at all gets `Default`, so a first
  /// run needs no extra step.
  Future<SelectionResult> select({String? explicit}) async {
    await registry.migrate();
    if ((explicit == null || explicit.trim().isEmpty) && (await registry.list()).isEmpty) {
      await registry.create('Default');
    }
    return selection.resolve(explicit: explicit);
  }

  /// [x]'s Target: its own store and its own shared agent. Pass [store] to
  /// share one instance with the app's own reads and writes.
  IdrTarget open(TargetProfile x, IdrTargetConfig config, {SessionStore? store}) => IdrTarget(
        config: config,
        store: store ?? SessionStore.forProfileDir(x.dir),
        profile: AgentProfileBinding(profile: x, launcher: launcher),
      );
}
