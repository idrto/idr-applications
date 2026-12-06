import 'package:idr_session/idr_session.dart' show TargetFqhn, httpFailure;
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:idr_dp_ffi/idr_dp_ffi.dart';
import 'package:two_key_dart_sdk/two_key_headless.dart';

import '../errors.dart';

/// Source machine identity (`machine_source` DP enroll) → `idr_dp::DeviceIdentityJson`.
///
/// Stored as the exact JSON the Rust engine consumes
/// (`ski`, `private_jwk`, `credential`, `cert_pem`, `chain_pem`), plus `fqhn`
/// and `pull_token` (kept after approval to learn of a revoke).
class SourceIdentityManager {
  SourceIdentityManager({
    required BillingAuthStorage storage,
    required DelegatePermissionsClient enroll,
    IdrCrypto Function()? crypto,
  })  : _storage = storage,
        _enroll = enroll,
        _crypto = crypto ?? IdrDpCrypto.open;

  static const _key = 'idr.source.identity';

  final BillingAuthStorage _storage;
  final DelegatePermissionsClient _enroll;
  final IdrCrypto Function() _crypto;

  /// Approved identity JSON for `idr_engine_set_dp_identity`, else null.
  Future<String?> approvedIdentityJson() async {
    final j = await _load();
    if (j == null ||
        j['credential'] is! Map ||
        (j['credential'] as Map).isEmpty) {
      return null;
    }
    return jsonEncode(j..remove('pull_token'));
  }

  /// `label--entity` this identity was enrolled for (approved or pending).
  Future<String?> enrolledHost() async => (await _load())?['fqhn'] as String?;

  /// Whether billing revoked the approved identity kept here: one enroll-pull
  /// with the token kept since approval (`rejected` = revoked). Then the dead
  /// key is dropped, keeping only `(host, target)` for asking again. False
  /// when not approved, approved before tokens were kept, or offline.
  Future<bool> checkRevoked() async {
    final s = await _load();
    if (s == null || !await _revoked(s)) return false;
    await _save({
      'fqhn': s['fqhn'],
      if (s['target'] != null) 'target': s['target'],
      'revoked': true,
    });
    return true;
  }

  /// A Source the admin revoked (seen by [checkRevoked]): `(host, target)`.
  Future<({String host, String target})?> revokedEnrollment() async {
    final s = await _load();
    final host = s?['fqhn'];
    if (s?['revoked'] != true || host is! String) return null;
    final target = s!['target'];
    return (host: host, target: target is String ? target : '');
  }

  Future<bool> _revoked(Map<String, dynamic> s) async {
    final token = s['pull_token'];
    if (token is! String || (s['credential'] as Map?)?.isNotEmpty != true) {
      return false;
    }
    try {
      return await _enroll.enrollPull(pullToken: token) is EnrollPullRejected;
    } catch (_) {
      return false; // Offline: nothing known.
    }
  }

  /// Enroll this machine as a Source for the Target at [targetFqhn]
  /// (`label--entity[.zone]`); [sourceLabel] defaults to the OS hostname.
  ///
  /// Idempotent: a pending enroll for the same entity is polled, an approved one
  /// is returned. Throws `ENROLLMENT_PENDING` if the Admin has not approved yet.
  ///
  /// [zone]: ask to join that zone; its admin approves, and the Source then
  /// follows the zone's policy.
  ///
  /// An approved identity the admin has since revoked is replaced by a new
  /// request with a fresh key; [renew] does that whatever its status (also
  /// for identities approved before the status could be checked).
  Future<String> enroll({
    required String targetFqhn,
    String? sourceLabel,
    String? zone,
    Duration pullTimeout = const Duration(seconds: 10),
    bool renew = false,
  }) async {
    final entityId = entityIdFromFqhn(targetFqhn);
    final label = _hostLabel(sourceLabel ?? Platform.localHostname);
    final host = '$label--$entityId';

    var stored = await _load();
    if (stored != null &&
        (stored['fqhn'] != host ||
            stored['ski'] == null || // only the record of a revoked identity
            renew ||
            await _revoked(stored))) {
      stored = null;
    }

    if (stored == null) {
      IdrCrypto crypto;
      try {
        crypto = _crypto();
      } catch (e) {
        throw IdrSourceException(
          code: 'CRYPTO_UNAVAILABLE',
          message: 'Native idr_dp crypto not available: $e',
          cause: e,
        );
      }
      final keys = crypto.generateEd25519();
      final csr = crypto.buildCsr(privatePem: keys.privatePem, fqhn: host);
      final EnrollCreateResult created;
      try {
        created = await _enroll.enrollCreate(
          entityId: entityId,
          host: host,
          kind: 'machine_source',
          csrPem: csr,
          publicJwk: keys.publicJwk,
          subjectSki: keys.ski,
          zone: zone,
          target: targetFqhn,
        );
      } on MachineAuthnException catch (e) {
        if (e.body.contains('ZONE_MISMATCH')) {
          throw IdrSourceException(
            code: 'ZONE_MISMATCH',
            message: 'Source enroll refused: ${_serverError(e.body)}.',
            cause: e,
          );
        }
        if (zone != null && e.statusCode == 404) {
          throw IdrSourceException(
            code: 'ZONE_NOT_FOUND',
            message: 'Zone $zone does not exist in this organization.',
            cause: e,
          );
        }
        throw IdrSourceException(
          code: e.statusCode == 404 ? 'ENTITY_NOT_FOUND' : 'ENROLL_FAILED',
          message: httpFailure('Source enroll', e.statusCode, e.body),
          cause: e,
        );
      }
      stored = {
        'ski': keys.ski,
        'private_jwk': ed25519PrivateJwk(
          privatePem: keys.privatePem,
          publicJwk: keys.publicJwk,
        ),
        'public_jwk': keys.publicJwk,
        'credential': <String, dynamic>{},
        'fqhn': host,
        'pull_token': created.pullToken,
        // Lets a later run finish this enroll without being told the Target.
        'target': targetFqhn,
      };
      await _save(stored);
    }

    if ((stored['credential'] as Map).isNotEmpty) return host;

    final EnrollPullApproved approved;
    try {
      approved = await pullEnrollUntilApproved(
        pull: (token) => _enroll.enrollPull(pullToken: token),
        pullToken: stored['pull_token'] as String,
        pullInterval: const Duration(seconds: 2),
        pullTimeout: pullTimeout,
      );
    } on StateError {
      await _storage.removeItem(_key);
      throw const IdrSourceException(
        code: 'ENROLLMENT_REJECTED',
        message: 'The Target Admin rejected this Source device.',
      );
    } on TimeoutException {
      throw IdrSourceException(
        code: 'ENROLLMENT_PENDING',
        message: 'Source device $host is waiting for Target Admin approval. '
            'Run enroll again after approval.',
      );
    }

    await _saveApproved(stored, approved);
    return host;
  }

  /// An enroll left pending by an earlier run (the CLI quit, or this machine
  /// was offline when the admin approved): `(host, target)`, else null.
  Future<({String host, String target})?> pendingEnrollment() async {
    final s = await _load();
    final host = s?['fqhn'], target = s?['target'];
    if (s == null || s['pull_token'] == null || host is! String) return null;
    if ((s['credential'] as Map?)?.isNotEmpty == true) return null;
    return (host: host, target: target is String ? target : '');
  }

  /// Ask billing once about the pending enroll: the host once approved (now
  /// saved), null while still pending or unreachable. Throws
  /// `ENROLLMENT_REJECTED` (and forgets the request) when the admin refused.
  Future<String?> checkPendingEnrollment() async {
    final s = await _load();
    final token = s?['pull_token'];
    if (s == null || token is! String) return null;
    if ((s['credential'] as Map?)?.isNotEmpty == true) return null;
    final EnrollPullResult pulled;
    try {
      pulled = await _enroll.enrollPull(pullToken: token);
    } catch (_) {
      return null; // Offline: still pending as far as we know.
    }
    switch (pulled) {
      case EnrollPullApproved approved:
        await _saveApproved(s, approved);
        return s['fqhn'] as String?;
      case EnrollPullRejected():
        await _storage.removeItem(_key);
        throw const IdrSourceException(
          code: 'ENROLLMENT_REJECTED',
          message: 'The Target Admin rejected this Source device.',
        );
      case EnrollPullPending():
        return null;
    }
  }

  Future<void> _saveApproved(
    Map<String, dynamic> stored,
    EnrollPullApproved approved,
  ) async {
    // Cert material rides beside the credential; dp_rust's
    // CapabilityCredential only wants the signed claims.
    final cred = Map<String, dynamic>.from(approved.credential?.toJson() ?? {})
      ..removeWhere((k, _) => const {
            'certPem',
            'chainPem',
            'cert_pem',
            'chain_pem',
            'platformCertPem',
            'platformRootPem',
            'platformCertCosign',
          }.contains(k));
    // The pull token stays: later it tells this Source it was revoked.
    stored
      ..['credential'] = cred
      ..['ski'] = approved.ski ?? stored['ski'];
    if (approved.certPem != null) stored['cert_pem'] = approved.certPem;
    if (approved.chainPem != null) stored['chain_pem'] = approved.chainPem;
    await _save(stored);
  }

  Future<void> clear() => _storage.removeItem(_key);

  Future<Map<String, dynamic>?> _load() async {
    final raw = await _storage.getItem(_key);
    if (raw == null || raw.isEmpty) return null;
    final j = jsonDecode(raw);
    return j is Map ? Map<String, dynamic>.from(j) : null;
  }

  Future<void> _save(Map<String, dynamic> j) =>
      _storage.setItem(_key, jsonEncode(j));

  /// Raw entity (slug or email) of any spelling of a Target name:
  /// `laptop--me-40x-2ecom.idr.to` → `me@x.com`. Throws on a bare DNS name.
  static String entityIdFromFqhn(String fqhn) {
    final parts = TargetFqhn.parts(fqhn);
    if (parts == null) {
      throw IdrSourceException(
        code: 'ENROLL_FAILED',
        message: 'Cannot derive entity from "$fqhn" (expected label--entity).',
      );
    }
    return parts.entity;
  }

  static String _serverError(String body) =>
      RegExp(r'"error"\s*:\s*"([^"]+)"').firstMatch(body)?.group(1) ?? body;

  /// `laptop.fin--a@b.idr.to` → `fin`; a Target at the org root → null.
  static String? zoneFromFqhn(String fqhn) => TargetFqhn.zone(fqhn);

  static String _hostLabel(String raw) {
    final t = raw.trim().toLowerCase().replaceAll(RegExp(r'[^a-z0-9-]+'), '-');
    final label = t.replaceAll('--', '-').replaceAll(RegExp(r'^-+|-+$'), '');
    return label.isEmpty ? 'source' : label;
  }
}
