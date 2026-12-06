import 'dart:convert';

import 'package:idr_session/idr_session.dart' show httpFailure, TracedHttpClient;
import 'package:http/http.dart' as http;

import '../auth/auth.dart';
import '../errors.dart';
import 'enrollment_models.dart';

/// Better Auth DP enroll CSR inbox on the control plane.
class EnrollClient {
  EnrollClient({
    required this.controlPlaneUrl,
    http.Client? httpClient,
  }) : _http = httpClient ?? TracedHttpClient();

  final String controlPlaneUrl;
  final http.Client _http;

  String get _base => controlPlaneUrl.replaceAll(RegExp(r'/$'), '');

  Map<String, String> _headers(IdrAuthSession session, {bool jsonBody = false}) =>
      BaHeaders.forSession(session, jsonBody: jsonBody);

  /// Ensure DP entity root exists (server keygen in non-production).
  /// Returns rootAdmin ski + privateJwk when newly created / returned.
  Future<Map<String, dynamic>> kickstartEntity({
    required IdrAuthSession session,
    required String entityId,
    String package = 'personal',
    Map<String, dynamic>? rootPublicJwk,
    Map<String, dynamic>? adminPublicJwk,
    Map<String, dynamic>? rootCredential,
    Map<String, dynamic>? adminCredential,
    String? caCertPem,
  }) async {
    final res = await _http.post(
      Uri.parse('$_base/api/auth/delegate-permissions/kickstart-entity'),
      headers: _headers(session, jsonBody: true),
      body: jsonEncode({
        'entityId': entityId,
        'package': package,
        if (rootPublicJwk != null) 'rootPublicJwk': rootPublicJwk,
        if (adminPublicJwk != null) 'adminPublicJwk': adminPublicJwk,
        if (rootCredential != null) 'rootCredential': rootCredential,
        if (adminCredential != null) 'adminCredential': adminCredential,
        if (caCertPem != null) 'caCertPem': caCertPem,
      }),
    );
    if (res.statusCode == 409) {
      return {'entityId': entityId, 'exists': true};
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError(
        httpFailure('kickstart-entity', res.statusCode, res.body),
      );
    }
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  /// Whether the DP Entity CA exists (Admin kickstart). Not a Billing email row.
  Future<bool> entityExists({
    required IdrAuthSession session,
    required String entityId,
  }) async {
    final id = entityId.trim().toLowerCase();
    if (id.isEmpty) {
      throw StateError('entityId required');
    }
    final uri = Uri.parse(
      '$_base/api/auth/delegate-permissions/entity',
    ).replace(queryParameters: {'entityId': id});
    final res = await _http.get(uri, headers: _headers(session));
    if (res.statusCode == 200) {
      final decoded = jsonDecode(res.body);
      if (decoded is Map && decoded['exists'] is bool) {
        return decoded['exists'] as bool;
      }
      return decoded is Map && decoded['entityId'] != null;
    }
    if (res.statusCode == 404) {
      return false;
    }
    throw StateError(
      httpFailure('entity lookup', res.statusCode, res.body),
    );
  }

  /// Create pending CSR enroll. Returns enrollId + pullToken.
  Future<Map<String, dynamic>> create({
    required IdrAuthSession session,
    required String entityId,
    String? host,
    required String csrPem,
    required Map<String, dynamic> publicJwk,
    String kind = 'machine_target',
    String? subjectSki,
    String? zone,
  }) async {
    final res = await _http.post(
      Uri.parse('$_base/api/auth/delegate-permissions/enroll-create'),
      headers: _headers(session, jsonBody: true),
      body: jsonEncode({
        'entityId': entityId,
        if (host != null) 'host': host,
        'kind': kind,
        'csrPem': csrPem,
        'publicJwk': publicJwk,
        if (subjectSki != null) 'subjectSki': subjectSki,
        if (zone != null) 'zone': zone,
      }),
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError(
        httpFailure('enroll-create', res.statusCode, res.body),
      );
    }
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  Future<List<Map<String, dynamic>>> listPending({
    required IdrAuthSession session,
    required String entityId,
  }) async {
    final uri = Uri.parse(
      '$_base/api/auth/delegate-permissions/enroll-list',
    ).replace(queryParameters: {
      'entityId': entityId,
      'status': 'pending',
    });
    final res = await _http.get(uri, headers: _headers(session));
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError(
        httpFailure('enroll-list', res.statusCode, res.body),
      );
    }
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    final list = body['enrollments'] as List? ?? const [];
    return list.map((e) => Map<String, dynamic>.from(e as Map)).toList();
  }

  Future<Map<String, dynamic>> approve({
    required IdrAuthSession session,
    required String enrollId,
    required String leafPem,
    required String chainPem,
    Map<String, dynamic>? credential,
    String? issuerSki,
    String? payingPartyId,
    SourceTargetAccess? access,
  }) async {
    // No private key is ever sent: the credential is signed by the caller.
    final res = await _http.post(
      Uri.parse('$_base/api/auth/delegate-permissions/enroll-approve'),
      headers: _headers(session, jsonBody: true),
      body: jsonEncode({
        'enrollId': enrollId,
        'leafPem': leafPem,
        'chainPem': chainPem,
        if (credential != null) 'credential': credential,
        if (issuerSki != null) 'issuerSki': issuerSki,
        if (payingPartyId != null) 'payingPartyId': payingPartyId,
        if (access != null) 'access': access.toJson(),
      }),
    );
    if (res.body.contains('device_seat_limit')) {
      throw IdrTargetException.forCode(IdrTargetErrorCode.quotaExceeded);
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError(
        httpFailure('enroll-approve', res.statusCode, res.body),
      );
    }
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  /// Change which Targets an approved Source reaches (no re-issue).
  Future<void> setSourceAccess({
    required IdrAuthSession session,
    required String source,
    required SourceTargetAccess access,
  }) =>
      _postJson(session, 'source-access', {
        'source': source,
        'access': access.toJson(),
      });

  /// A Target's service policy and the Sources it applies to.
  Future<
      ({
        TargetServicePolicy policy,
        Map<String, String> catalog,
        List<TargetServiceSource> sources
      })> targetServices({
    required IdrAuthSession session,
    required String target,
  }) async {
    final res = await _http.get(
      Uri.parse('$_base/api/auth/delegate-permissions/target-services')
          .replace(queryParameters: {'target': target}),
      headers: _headers(session),
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError(httpFailure('target-services', res.statusCode, res.body));
    }
    final j = jsonDecode(res.body) as Map<String, dynamic>;
    final list = j['sources'] as List? ?? const [];
    return (
      policy: TargetServicePolicy.fromJson(j['policy']),
      catalog: {
        for (final e in ((j['catalog'] as Map?) ?? const {}).entries)
          e.key.toString(): e.value.toString(),
      },
      sources: [
        for (final s in list)
          TargetServiceSource.fromJson(Map<String, dynamic>.from(s as Map)),
      ],
    );
  }

  Future<void> setTargetServices({
    required IdrAuthSession session,
    required String target,
    required TargetServicePolicy policy,
    Map<String, String>? catalog,
  }) =>
      _postJson(session, 'target-services', {
        'target': target,
        'policy': {...policy.toJson(), if (catalog != null) 'catalog': catalog},
      });

  /// The Target reports its services ({id: name}) so policies can name IDs.
  Future<void> setTargetServiceCatalog({
    required IdrAuthSession session,
    required String target,
    required Map<String, String> catalog,
  }) =>
      _postJson(session, 'target-services', {
        'target': target,
        'catalog': catalog,
      });

  Future<Map<String, dynamic>> reject({
    required IdrAuthSession session,
    required String enrollId,
  }) async {
    final res = await _http.post(
      Uri.parse('$_base/api/auth/delegate-permissions/enroll-reject'),
      headers: _headers(session, jsonBody: true),
      body: jsonEncode({'enrollId': enrollId}),
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError(httpFailure('enroll-reject', res.statusCode, res.body));
    }
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  /// Register a root-signed zone authority (credential + zone CA cert).
  ///
  /// Org and member come from [session] server-side; the credential is sent
  /// as signed, since the signature covers its exact fields.
  Future<Map<String, dynamic>> issueDelegate({
    required IdrAuthSession session,
    required String issuerSki,
    required Map<String, dynamic> credential,
    String? zone,
    required String zoneCertPem,
    String kind = 'zone_authority',
  }) async {
    final res = await _http.post(
      Uri.parse('$_base/api/auth/delegate-permissions/issue-delegate'),
      headers: _headers(session, jsonBody: true),
      body: jsonEncode({
        'kind': kind,
        'issuerSki': issuerSki,
        'credential': credential,
        if (zone != null) 'zone': zone,
        'zoneCertPem': zoneCertPem,
      }),
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError(
        httpFailure('issue-delegate', res.statusCode, res.body),
      );
    }
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  /// Replace a zone's policy with a root-signed zone credential. Returns
  /// `allowedServices` + `policyVersion` as billing stored them.
  Future<Map<String, dynamic>> setZonePolicy({
    required IdrAuthSession session,
    required Map<String, dynamic> credential,
  }) async {
    final res = await _http.post(
      Uri.parse('$_base/api/auth/delegate-permissions/zone-policy'),
      headers: _headers(session, jsonBody: true),
      body: jsonEncode({'credential': credential}),
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError(
        httpFailure('zone-policy', res.statusCode, res.body),
      );
    }
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  /// Active zone authorities of the session's org.
  Future<List<Map<String, dynamic>>> listDelegates({
    required IdrAuthSession session,
  }) async {
    final res = await _http.get(
      Uri.parse('$_base/api/auth/delegate-permissions/delegates'),
      headers: _headers(session),
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError(
        httpFailure('delegates', res.statusCode, res.body),
      );
    }
    final zones = (jsonDecode(res.body) as Map)['zones'] as List? ?? const [];
    return [for (final z in zones) Map<String, dynamic>.from(z as Map)];
  }

  /// Revoke a credential (member, Target or zone authority) by SKI; org
  /// owner only. Returns `ski`, `status`, `reason`.
  Future<Map<String, dynamic>> revokeCredential({
    required IdrAuthSession session,
    required String ski,
    String? reason,
  }) async {
    final res = await _http.post(
      Uri.parse('$_base/api/v1/machine-authn/credential-revoke'),
      headers: _headers(session, jsonBody: true),
      body: jsonEncode({'ski': ski, if (reason != null) 'reason': reason}),
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError(
        httpFailure('credential-revoke', res.statusCode, res.body),
      );
    }
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    return Map<String, dynamic>.from(body['data'] as Map? ?? body);
  }

  /// The org's issued credentials (members, Targets, zone authorities) as
  /// billing records them; org owner only. Each has `ski`, `host`, `kind`,
  /// `status`, `seatId`.
  Future<List<Map<String, dynamic>>> listCredentials({
    required IdrAuthSession session,
  }) async =>
      (await credentialList(session: session)).credentials;

  /// Credentials plus the org's seat usage `{limit, used, funding}`
  /// (funding: `paid`, `trial`, `paid+trial` or null). Seats are null from
  /// billing builds that do not report them.
  Future<
      ({
        List<Map<String, dynamic>> credentials,
        Map<String, dynamic>? seats,
      })> credentialList({required IdrAuthSession session}) async {
    final res = await _http.get(
      Uri.parse('$_base/api/v1/machine-authn/credential-list'),
      headers: _headers(session),
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError(
        httpFailure('credential-list', res.statusCode, res.body),
      );
    }
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    final data = body['data'] as Map? ?? body;
    final list = data['credentials'] as List? ?? const [];
    final seats = data['seats'];
    return (
      credentials: [for (final c in list) Map<String, dynamic>.from(c as Map)],
      seats: seats is Map ? Map<String, dynamic>.from(seats) : null,
    );
  }

  /// The caller's zones: `{owner, entityId, zones: [{zone, exists, role,
  /// membersApprove, adminsCreateSubzones, key: {ski, status}?}]}`.
  Future<Map<String, dynamic>> myZones({
    required IdrAuthSession session,
  }) async {
    final res = await _http.get(
      Uri.parse('$_base/api/auth/delegate-permissions/my-zones'),
      headers: _headers(session),
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError(
        httpFailure('my-zones', res.statusCode, res.body),
      );
    }
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  /// CA recovery evidence (ADR-0021), returned as the raw JSON body: it goes
  /// to Rust untouched.
  Future<String> caRecoveryEvidence({required IdrAuthSession session}) async {
    final res = await _http.get(
      Uri.parse('$_base/api/auth/delegate-permissions/ca-recovery-evidence'),
      headers: _headers(session),
    );
    if (res.statusCode == 404) {
      throw StateError('CA recovery needs a newer IDR server.');
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError(
        httpFailure('ca-recovery-evidence', res.statusCode, res.body),
      );
    }
    return res.body;
  }

  /// Give [email] a role in [zone] (`admin`, `member`, `none`; null = admin
  /// when the zone has none yet, else member).
  Future<Map<String, dynamic>> setZoneRole({
    required IdrAuthSession session,
    required String zone,
    required String email,
    String? role,
  }) =>
      _postJson(session, 'zone-role', {
        'zone': zone,
        'email': email,
        if (role != null) 'role': role,
      });

  Future<Map<String, dynamic>> setZoneSettings({
    required IdrAuthSession session,
    required String zone,
    bool? membersApprove,
    bool? adminsCreateSubzones,
  }) =>
      _postJson(session, 'zone-settings', {
        'zone': zone,
        if (membersApprove != null) 'membersApprove': membersApprove,
        if (adminsCreateSubzones != null)
          'adminsCreateSubzones': adminsCreateSubzones,
      });

  /// Block (or unblock) one Source ([source]: SKI or host) on one Target.
  Future<Map<String, dynamic>> setTargetBlock({
    required IdrAuthSession session,
    required String target,
    required String source,
    required bool blocked,
  }) =>
      _postJson(session, 'target-block', {
        'target': target,
        'source': source,
        'blocked': blocked,
      });

  Future<Map<String, dynamic>> _postJson(
    IdrAuthSession session,
    String path,
    Map<String, dynamic> body,
  ) async {
    Future<http.Response> send() => _http.post(
      Uri.parse('$_base/api/auth/delegate-permissions/$path'),
      headers: _headers(session, jsonBody: true),
      body: jsonEncode(body),
    );
    http.Response res;
    try {
      res = await send();
    } on http.ClientException {
      // A kept-alive socket the server closed while the user sat on a
      // prompt fails the write. These calls are idempotent: send once more.
      res = await send();
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError(httpFailure(path, res.statusCode, res.body));
    }
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  /// Pull approved enrollment by pullToken (no session required).
  Future<Map<String, dynamic>> pull({required String pullToken}) async {
    final res = await _http.post(
      Uri.parse('$_base/api/auth/delegate-permissions/enroll-pull'),
      headers: {
        'content-type': 'application/json',
        'accept': 'application/json',
        'flutter-origin': BaHeaders.flutterOrigin,
      },
      body: jsonEncode({'pullToken': pullToken}),
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw StateError(httpFailure('enroll-pull', res.statusCode, res.body));
    }
    return jsonDecode(res.body) as Map<String, dynamic>;
  }
}
