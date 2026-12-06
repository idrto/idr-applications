import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:idr_session/idr_session.dart' show IdrFlavor, idrStateDirectory;
import 'package:path/path.dart' as p;

import '../auth/session_store.dart' show defaultTargetDirectory, idrTargetStateDirectory;
import 'file_lock.dart';
import 'legacy_agent.dart';

/// One account in one role with at most one host registration (ADR-0020).
///
/// [id] never changes. [label] is the user's name for it. The account fields
/// come from billing: [userId] and [organizationId] are what identify the
/// account; [email] and [orgSlug] are display copies that may change.
class TargetProfile {
  const TargetProfile({
    required this.id,
    required this.label,
    required this.dir,
    required this.createdAt,
    this.userId,
    this.email,
    this.plan,
    this.organizationId,
    this.orgSlug,
    this.tenantId,
    this.desired = 'stopped',
    this.keep = false,
    this.legacy = false,
  });

  final String id;
  final String label;

  /// Everything this profile keeps: store, agent config, keys, database.
  final String dir;
  final DateTime createdAt;
  final String? userId;
  final String? email;
  final String? plan;
  final String? organizationId;
  final String? orgSlug;
  final String? tenantId;

  /// `running` or `stopped`: what the user last asked for. A client only
  /// restarts a crashed agent while this says `running`.
  final String desired;

  /// Keep serving with no app attached (background profile).
  final bool keep;

  /// The pre-profile Target folder, adopted in place by migration.
  final bool legacy;

  /// Stable identity of the account behind this profile; null until signed in.
  String? get accountKey {
    final who = userId ?? email?.trim().toLowerCase();
    if (who == null || who.isEmpty) return null;
    return [who, plan ?? '', organizationId ?? '', tenantId ?? ''].join('|');
  }

  TargetProfile copyWith({
    String? label,
    String? userId,
    String? email,
    String? plan,
    String? organizationId,
    String? orgSlug,
    String? tenantId,
    String? desired,
    bool? keep,
  }) =>
      TargetProfile(
        id: id,
        label: label ?? this.label,
        dir: dir,
        createdAt: createdAt,
        userId: userId ?? this.userId,
        email: email ?? this.email,
        plan: plan ?? this.plan,
        organizationId: organizationId ?? this.organizationId,
        orgSlug: orgSlug ?? this.orgSlug,
        tenantId: tenantId ?? this.tenantId,
        desired: desired ?? this.desired,
        keep: keep ?? this.keep,
        legacy: legacy,
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'label': label,
        'dir': dir,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'userId': userId,
        'email': email,
        'plan': plan,
        'organizationId': organizationId,
        'orgSlug': orgSlug,
        'tenantId': tenantId,
        'desired': desired,
        'keep': keep,
        'legacy': legacy,
      };

  static TargetProfile fromJson(Map<String, dynamic> j) => TargetProfile(
        id: j['id'] as String,
        label: j['label'] as String,
        dir: j['dir'] as String,
        createdAt: DateTime.tryParse(j['createdAt'] as String? ?? '') ?? DateTime.fromMillisecondsSinceEpoch(0),
        userId: j['userId'] as String?,
        email: j['email'] as String?,
        plan: j['plan'] as String?,
        organizationId: j['organizationId'] as String?,
        orgSlug: j['orgSlug'] as String?,
        tenantId: j['tenantId'] as String?,
        desired: j['desired'] as String? ?? 'stopped',
        keep: j['keep'] as bool? ?? false,
        legacy: j['legacy'] as bool? ?? false,
      );
}

/// Why a registry change was refused.
class ProfileException implements Exception {
  const ProfileException(this.code, this.message);

  /// `label_taken`, `label_invalid`, `account_mismatch`, `account_exists`, `not_found`.
  final String code;
  final String message;

  @override
  String toString() => message;
}

/// UUIDv7: time-ordered, random, safe in file and pipe names (`[a-f0-9-]`).
String newProfileId([Random? rnd]) {
  final r = rnd ?? Random.secure();
  final ms = DateTime.now().millisecondsSinceEpoch;
  final b = List<int>.generate(16, (_) => r.nextInt(256));
  for (var i = 0; i < 6; i++) {
    b[i] = (ms >> (8 * (5 - i))) & 0xff;
  }
  b[6] = (b[6] & 0x0f) | 0x70;
  b[8] = (b[8] & 0x3f) | 0x80;
  final h = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
  return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-'
      '${h.substring(16, 20)}-${h.substring(20)}';
}

/// `profiles.json`: the profiles of this machine's user, for one flavor,
/// shared by the GUI and `idr`. Every change runs under an OS lock and is
/// written atomically. Each profile also keeps its own record in
/// `<dir>/profile.json`, so a lost or corrupt registry can be rebuilt.
class ProfileRegistry {
  ProfileRegistry({File? file, Directory? profilesRoot, Directory? legacyDir})
      : file = file ?? File(p.join(idrTargetStateDirectory.path, 'profiles.json')),
        profilesRoot = profilesRoot ?? defaultProfilesRoot,
        legacyDir = legacyDir ?? defaultTargetDirectory;

  final File file;

  /// Where new profiles get their folder (LocalAppData on Windows, U6).
  final Directory profilesRoot;

  /// The pre-profile Target folder, adopted as `default` by [migrate].
  final Directory legacyDir;

  static const schema = 1;

  File get _lock => File('${file.path}.lock');

  Future<T> _locked<T>(Future<T> Function() body) => withFileLock(_lock, body);

  Future<List<TargetProfile>> _read() async {
    if (!file.existsSync()) return [];
    try {
      final j = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      final s = j['schema'] as int? ?? 0;
      if (s > schema) {
        throw StateError('profiles.json is from a newer IDR version (schema $s); update this app.');
      }
      return [
        for (final e in (j['profiles'] as List? ?? const []).cast<Map<String, dynamic>>())
          TargetProfile.fromJson(e),
      ];
    } on FormatException {
      return _rebuild();
    }
  }

  /// Registry unreadable: recover it from each profile's own `profile.json`.
  /// Profile folders are never deleted here.
  Future<List<TargetProfile>> _rebuild() async {
    final found = <TargetProfile>[];
    for (final root in [profilesRoot, legacyDir.parent]) {
      if (!root.existsSync()) continue;
      for (final d in root.listSync().whereType<Directory>()) {
        final f = File(p.join(d.path, 'profile.json'));
        if (!f.existsSync()) continue;
        try {
          found.add(TargetProfile.fromJson(jsonDecode(f.readAsStringSync()) as Map<String, dynamic>));
        } catch (_) {}
      }
    }
    if (legacyDir.existsSync() && !found.any((x) => x.legacy)) {
      final rec = File(p.join(legacyDir.path, 'profile.json'));
      if (rec.existsSync()) {
        try {
          found.add(TargetProfile.fromJson(jsonDecode(rec.readAsStringSync()) as Map<String, dynamic>));
        } catch (_) {}
      }
    }
    await _write(found);
    return found;
  }

  Future<void> _write(List<TargetProfile> all) async {
    await writeAtomically(
      file,
      const JsonEncoder.withIndent('  ').convert({
        'schema': schema,
        'profiles': [for (final x in all) x.toJson()],
      }),
    );
    for (final x in all) {
      final d = Directory(x.dir);
      if (d.existsSync()) {
        await writeAtomically(File(p.join(d.path, 'profile.json')), jsonEncode(x.toJson()));
      }
    }
  }

  Future<List<TargetProfile>> list() => _locked(_read);

  Future<TargetProfile?> get(String id) async {
    for (final x in await list()) {
      if (x.id == id) return x;
    }
    return null;
  }

  /// [idOrLabel] matches an id exactly or a label case-insensitively.
  Future<TargetProfile?> resolve(String idOrLabel) async {
    final all = await list();
    final key = _labelKey(idOrLabel);
    for (final x in all) {
      if (x.id == idOrLabel) return x;
    }
    for (final x in all) {
      if (_labelKey(x.label) == key) return x;
    }
    return null;
  }

  static String _labelKey(String l) => l.trim().toLowerCase();

  static void _checkLabel(String label, Iterable<TargetProfile> others) {
    final l = label.trim();
    if (l.isEmpty || l.length > 64) {
      throw const ProfileException('label_invalid', 'A profile name needs 1 to 64 characters.');
    }
    if (others.any((x) => _labelKey(x.label) == _labelKey(l))) {
      throw ProfileException('label_taken', 'Another profile is already called "$l".');
    }
  }

  /// A new, not yet signed-in profile with its own folder.
  Future<TargetProfile> create(String label) => _locked(() async {
        final all = await _read();
        _checkLabel(label, all);
        final id = newProfileId();
        final dir = Directory(p.join(profilesRoot.path, id));
        await dir.create(recursive: true);
        final x = TargetProfile(id: id, label: label.trim(), dir: dir.path, createdAt: DateTime.now().toUtc());
        await _write([...all, x]);
        return x;
      });

  Future<TargetProfile> rename(String id, String label) =>
      _update(id, (x, others) {
        _checkLabel(label, others);
        return x.copyWith(label: label.trim());
      });

  /// Record the account a sign-in or org bind returned.
  ///
  /// Refused when the profile already belongs to another user (its keys and
  /// registration must never pass silently to another account), or when
  /// another profile already holds this exact account and role.
  Future<TargetProfile> bindAccount(
    String id, {
    String? userId,
    required String email,
    String? plan,
    String? organizationId,
    String? orgSlug,
    String? tenantId,
  }) =>
      _update(id, (x, others) {
        final wasUser = x.userId;
        String norm(String? e) => (e ?? '').trim().toLowerCase();
        // Ids decide when both sides have one; otherwise the email must match
        // (a sign-in without a user id can't prove it's the same account).
        final sameUser = wasUser != null && userId != null
            ? userId == wasUser
            : x.email == null || norm(x.email) == norm(email);
        if (!sameUser) {
          throw const ProfileException(
            'account_mismatch',
            'This profile belongs to another account. Create a new profile for this one.',
          );
        }
        final next = x.copyWith(
          userId: userId,
          email: email,
          plan: plan,
          organizationId: organizationId,
          orgSlug: orgSlug,
          tenantId: tenantId,
        );
        // The role (plan/org) is unknown at sign-in: without it every profile
        // of one account would look like a duplicate.
        final key = next.plan == null ? null : next.accountKey;
        if (key != null && others.any((o) => o.accountKey == key)) {
          throw const ProfileException('account_exists', 'Another profile already uses this account and role.');
        }
        return next;
      });

  Future<TargetProfile> setDesired(String id, {String? desired, bool? keep}) =>
      _update(id, (x, _) => x.copyWith(desired: desired, keep: keep));

  /// Forget [id]. With [deleteFiles], its folder (keys, certificates,
  /// database, logs) goes too; that cannot be undone.
  Future<void> remove(String id, {bool deleteFiles = false}) => _locked(() async {
        final all = await _read();
        final x = all.where((e) => e.id == id).firstOrNull;
        if (x == null) return;
        await _write([...all.where((e) => e.id != id)]);
        if (deleteFiles && Directory(x.dir).existsSync()) {
          await Directory(x.dir).delete(recursive: true);
        }
      });

  Future<TargetProfile> _update(
    String id,
    TargetProfile Function(TargetProfile x, List<TargetProfile> others) change,
  ) =>
      _locked(() async {
        final all = await _read();
        final i = all.indexWhere((e) => e.id == id);
        if (i < 0) throw ProfileException('not_found', 'No profile $id.');
        final next = change(all[i], [...all]..removeAt(i));
        all[i] = next;
        await _write(all);
        return next;
      });

  /// First run after the upgrade: adopt the existing Target folder as profile
  /// `default`, in place. Nothing moves, so no path inside it changes and
  /// nothing can be lost to a half-finished move. Idempotent: a registry that
  /// exists is left alone. Returns the adopted profile, if any.
  ///
  /// Throws [LegacyAgentRunning] while an agent from the pre-profile build
  /// still serves that folder (ADR-0020 Migration step 1): nothing is adopted
  /// until the user stops it, so two agents never run for one host.
  Future<TargetProfile?> migrate() => _locked(() async {
        if (file.existsSync()) return null;
        final store = File(p.join(legacyDir.path, 'secure', 'auth.json'));
        final hasState = store.existsSync() ||
            File(p.join(legacyDir.path, 'target.local.toml')).existsSync();
        if (!hasState) {
          await _write([]);
          return null;
        }
        final running = await findLegacyAgent(legacyDir);
        if (running != null) throw LegacyAgentRunning(running);
        final x = TargetProfile(
          id: newProfileId(),
          label: 'Default',
          dir: legacyDir.path,
          createdAt: DateTime.now().toUtc(),
          legacy: true,
        );
        await _write([x]);
        return x;
      });
}

/// New profile folders: `%LOCALAPPDATA%/idr.to/target<flavor>/profiles` on
/// Windows (machine-specific, must not roam), else next to the registry.
Directory get defaultProfilesRoot {
  final local = Platform.environment['LOCALAPPDATA'];
  if (Platform.isWindows && local != null && local.isNotEmpty) {
    return Directory(p.join(local, 'idr.to', 'target${IdrFlavor.current.stateSuffix}', 'profiles'));
  }
  return Directory(p.join(idrStateDirectory('target').path, 'profiles'));
}
