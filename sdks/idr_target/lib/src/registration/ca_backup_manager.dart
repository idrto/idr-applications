import 'dart:convert';
import 'dart:io';

import 'package:idr_dp_ffi/idr_dp_ffi.dart';

import '../auth/auth.dart';
import '../dp/identity_store.dart';
import '../internal/logging.dart';
import 'enroll_client.dart';

export 'package:idr_dp_ffi/idr_dp_ffi.dart' show CaBackupException;

/// What to tell the user for a refused export or restore (GUI and CLI).
String caBackupMessage(CaBackupException e) => switch (e.code) {
      'weak_password' => 'Use a backup password of at least 12 characters.',
      'nothing_to_back_up' => 'This machine holds no CA key to back up.',
      'wrong_password_or_damaged' =>
        'Wrong password, or the backup file is damaged.',
      'unsupported_format' =>
        'This is not an IDR CA backup, or it needs a newer app.',
      'kdf_params_out_of_range' ||
      'invalid_backup' =>
        'This backup file is damaged or was not made by IDR.',
      'key_cert_mismatch' ||
      'chain_invalid' =>
        "The backup's keys and certificates do not match. It cannot be used.",
      'no_platform_endorsement' =>
        "IDR has no endorsement for this account's CA. Contact support.",
      'platform_not_pinned' =>
        'This app build has no pinned IDR platform key, so it cannot verify a restore.',
      'cosign_invalid' =>
        "IDR's co-signature on this CA does not verify. Nothing was restored.",
      'identity_mismatch' => 'This backup belongs to a different account.',
      'hierarchy_mismatch' =>
        'This backup holds a different CA than the one registered for this account.',
      'revoked' => 'This CA has been revoked. It cannot be restored.',
      'not_authorized' =>
        'Your account no longer has admin rights for this CA.',
      'package_mismatch' =>
        'This backup is for a different plan (Personal vs Enterprise).',
      'local_conflict' =>
        'This machine already holds a different CA. Nothing was replaced.',
      _ => e.toString(),
    };

/// What a backup file holds, read without its password.
typedef CaBackupHeader = ({
  String entityId,
  String package,
  DateTime? createdAt,
  bool hasRoot,
  List<String> zones,
});

/// Encrypted CA backup and recovery (ADR-0021), shared by Personal root,
/// Enterprise root and zone admins. Rust (`idr_dp_ca_backup_*`) does all the
/// crypto and every validation decision; this class only moves bytes between
/// the store, the control plane and files.
class CaBackupManager {
  CaBackupManager({
    required EnrollClient enroll,
    required DpIdentityStore identity,
    required IdrCaBackupNative Function() requireNative,
    String? pinnedPlatformSki,
    bool allowUnpinned = false,
  })  : _enroll = enroll,
        _identity = identity,
        _native = requireNative,
        _pin = pinnedPlatformSki,
        _allowUnpinned = allowUnpinned;

  final EnrollClient _enroll;
  final DpIdentityStore _identity;
  final IdrCaBackupNative Function() _native;
  final String? _pin;
  final bool _allowUnpinned;

  /// The CAs this machine holds, in the store shapes Rust reads.
  Future<Map<String, dynamic>> _local() async => {
        'adminCa': await _identity.loadAdminCa(),
        'zoneCas': await _identity.loadZoneCas(),
      };

  Future<List<String>> _heldSkis() async => [
        if ((await _identity.loadAdminCa())?['issuerSki'] case final String s)
          s,
        for (final z in (await _identity.loadZoneCas()).values)
          if (z['ski'] case final String s) s,
      ];

  /// Whether this machine holds any CA key (root or zone).
  Future<bool> holdsCa() async => (await _heldSkis()).isNotEmpty;

  /// When a CA key held here was last exported, or null (never).
  Future<DateTime?> lastBackupAt() async {
    final done = await _identity.loadCaBackupState();
    DateTime? last;
    for (final s in await _heldSkis()) {
      final t = DateTime.tryParse(done[s] ?? '');
      if (t != null && (last == null || t.isAfter(last))) last = t;
    }
    return last;
  }

  /// A CA key on this machine has never been exported.
  Future<bool> needsBackup() async {
    final done = await _identity.loadCaBackupState();
    return (await _heldSkis()).any((s) => !done.containsKey(s));
  }

  /// Write an encrypted backup of every CA on this machine to [file].
  Future<void> exportTo(
    File file, {
    required String entityId,
    required String package,
    required String password,
  }) async {
    final text = _native().caBackupExport(
      requestJson: jsonEncode({
        'local': await _local(),
        'entityId': entityId,
        'package': package,
        'createdAt': DateTime.now().toUtc().toIso8601String(),
      }),
      password: password,
    );
    // Temp + rename: never leave a half-written backup behind.
    final tmp = File('${file.path}.part');
    await tmp.writeAsString(text, flush: true);
    await tmp.rename(file.path);
    final skis = await _heldSkis();
    await _identity.markCaBackedUp(skis);
    idrEvent('target.ca_backup.exported', attrs: {'count': skis.length});
  }

  /// The plaintext header of [text] (no password needed).
  CaBackupHeader inspect(String text) {
    final h = jsonDecode(_native().caBackupInspect(text)) as Map;
    final auth = (h['authorities'] as List).cast<Map>();
    return (
      entityId: h['entityId'] as String,
      package: h['package'] as String,
      createdAt: DateTime.tryParse(h['createdAt'] as String? ?? ''),
      hasRoot: auth.any((a) => a['role'] == 'entity_root'),
      zones: [
        for (final a in auth)
          if (a['zone'] case final String z) z,
      ],
    );
  }

  /// The root CA from a backup, validated like a restore but stored
  /// nowhere: for signing one device CA (V1 R2) and then forgetting it.
  Future<Map<String, dynamic>> openRoot(
    File file, {
    required IdrAuthSession session,
    required String password,
    required String accountEntityId,
  }) async {
    final text = await file.readAsString();
    final restored = _native().caBackupRestore(
      file: text,
      password: password,
      evidenceJson: await _enroll.caRecoveryEvidence(session: session),
      contextJson: jsonEncode({
        'accountEntityId': accountEntityId,
        'package': 'enterprise',
        'pinnedPlatformSki': _pin,
        'allowUnpinned': _allowUnpinned,
        // Nothing is restored here, so nothing local can conflict.
        'local': {'adminCa': null, 'zoneCas': <String, dynamic>{}},
      }),
    );
    final root = (jsonDecode(restored) as Map)['adminCa'];
    if (root is! Map || root['privateJwk'] is! Map) {
      throw const CaBackupException('no_root', 'This backup holds no root CA.');
    }
    return Map<String, dynamic>.from(root);
  }

  /// Validate [file] against the control plane and store its CAs. Returns
  /// what was restored. Nothing is written unless Rust accepts every check.
  Future<CaBackupHeader> restoreFrom(
    File file, {
    required IdrAuthSession session,
    required String password,
    required String accountEntityId,
    required String package,
  }) async {
    final text = await file.readAsString();
    final header = inspect(text);
    final String restored;
    try {
      restored = _native().caBackupRestore(
        file: text,
        password: password,
        evidenceJson: await _enroll.caRecoveryEvidence(session: session),
        contextJson: jsonEncode({
          'accountEntityId': accountEntityId,
          'package': package,
          'pinnedPlatformSki': _pin,
          'allowUnpinned': _allowUnpinned,
          'local': await _local(),
        }),
      );
    } on CaBackupException catch (e) {
      idrEvent('target.ca_backup.restore_failed',
          attrs: {'reason': e.code}, errorType: e.code);
      rethrow;
    }
    final cas = jsonDecode(restored) as Map<String, dynamic>;
    final zones = (cas['zoneCas'] as Map? ?? const {}).cast<String, dynamic>();
    // Zones first, root last: the root CA is what makes this the admin machine.
    for (final e in zones.entries) {
      await _identity.saveZoneCa(
          e.key, Map<String, dynamic>.from(e.value as Map));
    }
    if (cas['adminCa'] case final Map a) {
      await _identity.saveAdminCa(
        issuerSki: a['issuerSki'] as String,
        privateJwk: Map<String, dynamic>.from(a['privateJwk'] as Map),
        entityId: a['entityId'] as String?,
        caCertPem: a['caCertPem'] as String?,
        commonName: a['commonName'] as String?,
        package: a['package'] as String?,
      );
    }
    // Restored from a backup, so a backup of these keys exists.
    final skis = await _heldSkis();
    await _identity.markCaBackedUp(skis);
    idrEvent('target.ca_backup.restored', attrs: {'count': skis.length});
    return header;
  }
}
