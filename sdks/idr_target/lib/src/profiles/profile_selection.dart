import 'dart:convert';
import 'dart:io';

import 'file_lock.dart';
import 'profile_registry.dart';

/// Outcome of [ProfileSelection.resolve].
sealed class SelectionResult {
  const SelectionResult();
}

/// Use this profile (already saved as the app's selection).
class Selected extends SelectionResult {
  const Selected(this.profile);
  final TargetProfile profile;
}

/// Several profiles and no usable saved choice: ask the user (an interactive
/// CLI shows a menu, the GUI a picker). A non-interactive CLI fails with
/// `PROFILE_REQUIRED` and lists [profiles]; it never guesses.
class ChoiceRequired extends SelectionResult {
  const ChoiceRequired(this.profiles);
  final List<TargetProfile> profiles;
}

/// No profile on this machine yet: offer to create one.
class NoProfiles extends SelectionResult {
  const NoProfiles();
}

/// An explicit `--profile` / `IDR_PROFILE` value that matches nothing.
class UnknownProfile extends SelectionResult {
  const UnknownProfile(this.requested);
  final String requested;
}

/// One application's selected profile (ADR-0020 §2). The GUI and the CLI each
/// pass their own [prefsFile], so switching in one never changes the other.
class ProfileSelection {
  ProfileSelection(this.registry, this.prefsFile);

  final ProfileRegistry registry;
  final File prefsFile;

  Future<String?> saved() async {
    if (!prefsFile.existsSync()) return null;
    try {
      return (jsonDecode(await prefsFile.readAsString()) as Map)['selected'] as String?;
    } catch (_) {
      return null;
    }
  }

  Future<void> save(String profileId) =>
      writeAtomically(prefsFile, jsonEncode({'selected': profileId}));

  Future<void> clear() async {
    if (prefsFile.existsSync()) await prefsFile.delete();
  }

  /// [explicit] (a flag, env var or GUI pick) wins; then the saved choice if
  /// that profile still exists; then the only profile; else the user chooses.
  Future<SelectionResult> resolve({String? explicit}) async {
    final all = await registry.list();
    final want = explicit?.trim();
    if (want != null && want.isNotEmpty) {
      final x = await registry.resolve(want);
      if (x == null) return UnknownProfile(want);
      await save(x.id);
      return Selected(x);
    }
    final id = await saved();
    for (final x in all) {
      if (x.id == id) return Selected(x);
    }
    if (id != null) await clear();
    if (all.isEmpty) return const NoProfiles();
    if (all.length == 1) {
      await save(all.single.id);
      return Selected(all.single);
    }
    return ChoiceRequired(all);
  }
}
