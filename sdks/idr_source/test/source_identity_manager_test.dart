import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:idr_dp_ffi/idr_dp_ffi.dart';
import 'package:idr_source/idr_source.dart';
import 'package:test/test.dart';

class _MemStorage implements BillingAuthStorage {
  final m = <String, String>{};
  @override
  Future<String?> getItem(String key) async => m[key];
  @override
  Future<void> setItem(String key, String value) async => m[key] = value;
  @override
  Future<void> removeItem(String key) async => m.remove(key);
}

// RFC 8410 Ed25519 test key (seed D4EE...); public x is arbitrary here.
const _pem = '-----BEGIN PRIVATE KEY-----\n'
    'MC4CAQAwBQYDK2VwBCIEINTuctv5E1hK1bbY8fdp+K06/nwoy/HU++CXqI9EdVhC\n'
    '-----END PRIVATE KEY-----';

class _FakeCrypto implements IdrCrypto {
  @override
  Ed25519KeyMaterial generateEd25519() => const Ed25519KeyMaterial(
        privatePem: _pem,
        publicPem: '',
        publicB64url: 'pub',
        publicJwk: {'kty': 'OKP', 'crv': 'Ed25519', 'x': 'eHh4'},
        ski: 'SKI1',
      );
  @override
  String ski(String publicB64url) => 'SKI1';
  @override
  String buildCsr({required String privatePem, required String fqhn}) =>
      'CSR($fqhn)';
  @override
  String sign({required String privatePem, required List<int> message}) =>
      throw UnimplementedError();
  @override
  String signJson({required String privatePem, required String json}) =>
      throw UnimplementedError();
  @override
  String caCertPemFromPrivateJwk({
    required Map<String, dynamic> privateJwk,
    required String commonName,
  }) =>
      throw UnimplementedError();
  @override
  SignedLeaf signCsr({
    required String csrPem,
    required Map<String, dynamic> caPrivateJwk,
    required String issuerSki,
    String? host,
    String? issuerChainPem,
  }) =>
      throw UnimplementedError();

  @override
  String signIntermediateCa({
    required Map<String, dynamic> childPublicJwk,
    required String childCommonName,
    required Map<String, dynamic> parentPrivateJwk,
    required String parentCommonName,
    int pathLen = 0,
  }) =>
      throw UnimplementedError();
}

void main() {
  test('entityIdFromFqhn', () {
    expect(SourceIdentityManager.entityIdFromFqhn('pc--me@x.com.idr.to'),
        'me@x.com');
    expect(SourceIdentityManager.entityIdFromFqhn('PC--Acme'), 'acme');
    expect(() => SourceIdentityManager.entityIdFromFqhn('example.com'),
        throwsA(isA<IdrSourceException>()));
  });

  test('enroll: create → pending → approved → DeviceIdentityJson', () async {
    var pulls = 0;
    final calls = <String>[];
    final client = MockClient((req) async {
      calls.add(req.url.path);
      if (req.url.path.endsWith('/enroll-create')) {
        final body = jsonDecode(req.body) as Map;
        expect(body['kind'], 'machine_source');
        expect(body['host'], 'laptop--me@x.com');
        expect(req.headers['cookie'], 'better-auth.session_token=abc');
        return http.Response(
            jsonEncode({'enrollId': 'e1', 'pullToken': 'pt'}), 200);
      }
      if (req.url.path.endsWith('/enroll-pull')) {
        pulls++;
        if (pulls == 1)
          return http.Response(jsonEncode({'status': 'pending'}), 200);
        return http.Response(
          jsonEncode({
            'status': 'approved',
            'ski': 'SKI1',
            'certPem': 'LEAF',
            'chainPem': 'CHAIN',
            'credential': {
              'issuerSki': 'CA',
              'signature': 'sig',
              'certPem': 'x'
            },
          }),
          200,
        );
      }
      return http.Response('nope', 404);
    });
    final storage = _MemStorage();
    final mgr = SourceIdentityManager(
      storage: storage,
      enroll: DelegatePermissionsClient(
        billingBaseUrl: 'http://billing.test',
        sessionCookie: () async => 'better-auth.session_token=abc',
        httpClient: client,
      ),
      crypto: _FakeCrypto.new,
    );

    expect(await mgr.approvedIdentityJson(), isNull);
    final host = await mgr.enroll(
      targetFqhn: 'pc--me@x.com.idr.to',
      sourceLabel: 'Laptop',
    );
    expect(host, 'laptop--me@x.com');
    expect(pulls, 2);

    final json = jsonDecode((await mgr.approvedIdentityJson())!) as Map;
    expect(json['ski'], 'SKI1');
    expect(json['private_jwk']['d'], isNotEmpty);
    expect(json['credential'], {'issuerSki': 'CA', 'signature': 'sig'});
    expect(json['cert_pem'], 'LEAF');
    // The native engine signs the session's source_proof with this chain.
    expect(json['chain_pem'], 'CHAIN');
    expect(json.containsKey('pull_token'), isFalse);

    // Idempotent: second call does not re-create, only checks for a revoke.
    calls.clear();
    expect(await mgr.enroll(targetFqhn: 'pc--me@x.com', sourceLabel: 'laptop'),
        host);
    expect(calls, ['/api/auth/delegate-permissions/enroll-pull']);
  });

  test('an approval given while away is picked up by one check', () async {
    var status = 'pending';
    final client = MockClient((req) async {
      if (req.url.path.endsWith('/enroll-create')) {
        return http.Response(
            jsonEncode({'enrollId': 'e1', 'pullToken': 'pt'}), 200);
      }
      if (status == 'offline') throw http.ClientException('offline');
      return http.Response(
        jsonEncode({
          'status': status,
          'ski': 'SKI1',
          'certPem': 'LEAF',
          'credential': {'issuerSki': 'CA', 'signature': 'sig'},
        }),
        200,
      );
    });
    final mgr = SourceIdentityManager(
      storage: _MemStorage(),
      enroll: DelegatePermissionsClient(
        billingBaseUrl: 'http://billing.test',
        sessionCookie: () async => 'c',
        httpClient: client,
      ),
      crypto: _FakeCrypto.new,
    );
    // The first run gives up while the admin hasn't decided (CLI quit).
    await expectLater(
      mgr.enroll(
        targetFqhn: 'pc--me@x.com',
        sourceLabel: 'laptop',
        pullTimeout: Duration.zero,
      ),
      throwsA(isA<IdrSourceException>()),
    );
    expect(await mgr.pendingEnrollment(),
        (host: 'laptop--me@x.com', target: 'pc--me@x.com'));

    status = 'offline';
    expect(await mgr.checkPendingEnrollment(), isNull);
    status = 'pending';
    expect(await mgr.checkPendingEnrollment(), isNull);

    status = 'approved';
    expect(await mgr.checkPendingEnrollment(), 'laptop--me@x.com');
    expect(await mgr.pendingEnrollment(), isNull);
    expect(await mgr.approvedIdentityJson(), isNotNull);
  });
  test('a revoked Source sends a new request with a new key', () async {
    var status = 'approved';
    var creates = 0;
    final client = MockClient((req) async {
      if (req.url.path.endsWith('/enroll-create')) {
        creates++;
        status = 'pending';
        return http.Response(
            jsonEncode({'enrollId': 'e$creates', 'pullToken': 'pt$creates'}),
            200);
      }
      if (status == 'offline') throw http.ClientException('offline');
      return http.Response(
        jsonEncode({
          'status': status,
          'ski': 'SKI1',
          'certPem': 'LEAF',
          'credential': {'issuerSki': 'CA', 'signature': 'sig'},
        }),
        200,
      );
    });
    final mgr = SourceIdentityManager(
      storage: _MemStorage(),
      enroll: DelegatePermissionsClient(
        billingBaseUrl: 'http://billing.test',
        sessionCookie: () async => 'c',
        httpClient: client,
      ),
      crypto: _FakeCrypto.new,
    );
    Future<String> enroll({bool renew = false}) => mgr.enroll(
          targetFqhn: 'pc--me@x.com',
          sourceLabel: 'laptop',
          pullTimeout: Duration.zero,
          renew: renew,
        );

    status = 'approved';
    await expectLater(enroll(), throwsA(isA<IdrSourceException>()));
    status = 'approved';
    expect(await mgr.checkPendingEnrollment(), 'laptop--me@x.com');
    expect(creates, 1);

    // Still approved (or offline): nothing changes.
    expect(await mgr.checkRevoked(), isFalse);
    status = 'offline';
    expect(await mgr.checkRevoked(), isFalse);
    expect(await mgr.approvedIdentityJson(), isNotNull);

    // Revoked: the key is dropped, the request can be sent again.
    status = 'rejected';
    expect(await mgr.checkRevoked(), isTrue);
    expect(await mgr.approvedIdentityJson(), isNull);
    expect(await mgr.revokedEnrollment(),
        (host: 'laptop--me@x.com', target: 'pc--me@x.com'));
    await expectLater(enroll(), throwsA(isA<IdrSourceException>()));
    expect(creates, 2);
    expect(await mgr.revokedEnrollment(), isNull);
    expect(await mgr.pendingEnrollment(),
        (host: 'laptop--me@x.com', target: 'pc--me@x.com'));

    // Revoked while this CLI never checked: enroll itself notices.
    status = 'approved';
    expect(await mgr.checkPendingEnrollment(), 'laptop--me@x.com');
    status = 'rejected';
    await expectLater(enroll(), throwsA(isA<IdrSourceException>()));
    expect(creates, 3);

    // --new: a new request even while approved.
    status = 'approved';
    expect(await mgr.checkPendingEnrollment(), 'laptop--me@x.com');
    expect(await enroll(), 'laptop--me@x.com'); // approved: no new request
    expect(creates, 3);
    await expectLater(enroll(renew: true), throwsA(isA<IdrSourceException>()));
    expect(creates, 4);
  });
}
