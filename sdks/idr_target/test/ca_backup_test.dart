import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:idr_target/src/auth/auth.dart';
import 'package:idr_dp_ffi/idr_dp_ffi.dart';
import 'package:idr_target/src/dp/identity_store.dart';
import 'package:idr_target/src/registration/ca_backup_manager.dart';
import 'package:idr_target/src/registration/enroll_client.dart';
import 'package:idr_target/src/registration/enrollment_manager.dart';
import 'package:idr_target/src/registration/registration_client.dart';
import 'package:test/test.dart';

import 'support/memory_storage.dart';

/// End to end over the real Rust library: a root CA made by the real
/// kickstart on machine A is exported, then restored on machine B against a
/// fake control plane that co-signs like billing does (ADR-0021).
void main() {
  final available = File(IdrDpCrypto.resolveLibraryPath(null)).existsSync();
  const email = 'owner@example.com';
  const session = IdrAuthSession(token: 't', email: email);
  const password = 'a long backup password';

  late IdrDpCrypto crypto;
  late Ed25519KeyMaterial platform;
  late String platformRoot;
  Map<String, dynamic>? registered; // what kickstart sent to the "server"
  var rootStatus = 'active';

  String jws(Map<String, dynamic> body) {
    String b64(List<int> b) => base64Url.encode(b).replaceAll('=', '');
    final input = '${b64(utf8.encode('{"alg":"EdDSA"}'))}.'
        '${b64(utf8.encode(jsonEncode(body)))}';
    return '$input.${crypto.sign(privatePem: platform.privatePem, message: utf8.encode(input))}';
  }

  Map<String, dynamic> platformJwk() => ed25519PrivateJwk(
      privatePem: platform.privatePem, publicJwk: platform.publicJwk);

  http.Client server() => MockClient((req) async {
        if (req.url.path.endsWith('/kickstart-entity')) {
          registered = jsonDecode(req.body) as Map<String, dynamic>;
          return http.Response('{"exists":false}', 201);
        }
        final r = registered!;
        final rootCred = r['rootCredential'] as Map<String, dynamic>;
        final rootSki = rootCred['ski'] as String;
        return http.Response(
          jsonEncode({
            'entityId': email,
            'package': 'personal',
            'rootSki': rootSki,
            'caCertPem': r['caCertPem'],
            'platformEndorsementPem': crypto.signIntermediateCa(
              childPublicJwk: r['rootPublicJwk'] as Map<String, dynamic>,
              childCommonName: rootSki,
              parentPrivateJwk: platformJwk(),
              parentCommonName: 'IDR Platform CA',
            ),
            'platformRootPem': platformRoot,
            'credentials': [
              {
                'ski': rootSki,
                'kind': 'root_admin',
                'status': rootStatus,
                'credential': {
                  ...rootCred,
                  'platformCosign': {
                    'kid': platform.ski,
                    'signedAt': 'now',
                    'signature': jws({
                      'ski': rootSki,
                      'kind': 'entity_root',
                      'entityId': email,
                      'host': null,
                      'signedAt': 'now',
                    }),
                  },
                },
              },
            ],
            'caller': {'isOwner': true, 'rootAdmin': true},
          }),
          200,
        );
      });

  ({DpIdentityStore identity, CaBackupManager backup, EnrollmentManager enroll})
      machine() {
    final store = SessionStore(storage: MemoryStorage());
    final identity = DpIdentityStore(store);
    final enroll =
        EnrollClient(controlPlaneUrl: 'http://cp', httpClient: server());
    return (
      identity: identity,
      backup: CaBackupManager(
        enroll: enroll,
        identity: identity,
        requireNative: () => crypto,
        pinnedPlatformSki: platform.ski,
      ),
      enroll: EnrollmentManager(
        enroll: enroll,
        registration:
            RegistrationClient(controlPlaneUrl: 'http://cp', store: store),
        identity: identity,
        requireCrypto: () => crypto,
      ),
    );
  }

  if (!available) {
    test('CA backup', () {}, skip: 'idr_dp native library not built');
    return;
  }

  late Directory dir;
  setUp(() {
    crypto = IdrDpCrypto.open();
    platform = crypto.generateEd25519();
    platformRoot = crypto.caCertPemFromPrivateJwk(
        privateJwk: platformJwk(), commonName: 'IDR Platform CA');
    rootStatus = 'active';
    dir = Directory.systemTemp.createTempSync('idrca');
  });
  tearDown(() => dir.deleteSync(recursive: true));

  test('kickstarted root restores on a second machine as the same CA',
      () async {
    final a = machine();
    await a.enroll.kickstartEntity(session: session, entityId: email);
    expect(await a.backup.needsBackup(), isTrue);

    final file = File('${dir.path}/root.idrca');
    await a.backup.exportTo(file,
        entityId: email, package: 'personal', password: password);
    expect(await a.backup.needsBackup(), isFalse);
    final rootA = await a.identity.loadAdminCa();
    expect(file.readAsStringSync(),
        isNot(contains((rootA!['privateJwk'] as Map)['d'] as String)));

    final b = machine();
    await expectLater(
      b.backup.restoreFrom(file,
          session: session,
          password: 'wrong password!!',
          accountEntityId: email,
          package: 'personal'),
      throwsA(isA<CaBackupException>()
          .having((e) => e.code, 'code', 'wrong_password_or_damaged')),
    );
    expect(await b.identity.loadAdminCa(), isNull);

    final h = await b.backup.restoreFrom(file,
        session: session,
        password: password,
        accountEntityId: email,
        package: 'personal');
    expect(h.hasRoot, isTrue);
    final rootB = await b.identity.loadAdminCa();
    expect(rootB!['issuerSki'], rootA['issuerSki']);
    expect(rootB['caCertPem'], rootA['caCertPem']);
    expect(rootB['privateJwk'], rootA['privateJwk']);
    expect(await b.backup.needsBackup(), isFalse);
  });

  test('a revoked root is not restored', () async {
    final a = machine();
    await a.enroll.kickstartEntity(session: session, entityId: email);
    final file = File('${dir.path}/root.idrca');
    await a.backup.exportTo(file,
        entityId: email, package: 'personal', password: password);

    rootStatus = 'revoked';
    final b = machine();
    await expectLater(
      b.backup.restoreFrom(file,
          session: session,
          password: password,
          accountEntityId: email,
          package: 'personal'),
      throwsA(
          isA<CaBackupException>().having((e) => e.code, 'code', 'revoked')),
    );
    expect(await b.identity.loadAdminCa(), isNull);
  });
}
