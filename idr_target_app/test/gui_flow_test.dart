import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:idr_target/idr_target.dart';
import 'package:idr_target_app/main.dart';
import 'package:idr_target_app/screens/ca_backup_screens.dart';
import 'package:idr_target_app/screens/home/approvals_section.dart';
import 'package:idr_target_app/screens/home/org_section.dart';
import 'package:idr_target_app/screens/home/approved_devices.dart';
import 'package:idr_target_app/screens/home/home_screen.dart';
import 'package:idr_target_app/screens/home/service_access_card.dart';
import 'package:idr_target_app/screens/home/services_section.dart';
import 'package:idr_target_app/target/target_controller.dart';
import 'package:idr_target_app/ui/components/buttons/idr_button.dart';
import 'package:idr_target_app/ui/components/icons/google_logo.dart';
import 'package:idr_target_app/widgets/common.dart';

class _MemoryStorage implements BillingAuthStorage {
  final map = <String, String>{};

  @override
  Future<String?> getItem(String key) async => map[key];

  @override
  Future<void> setItem(String key, String value) async => map[key] = value;

  @override
  Future<void> removeItem(String key) async => map.remove(key);
}

http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

/// A controller over the real SDK, with billing/Auth answered in-process.
Future<TargetController> _controller({
  List<String> providers = const ['google'],
  bool signedIn = false,
  TargetUserState? user,
  bool covered = false,
  bool rootElsewhere = false,
  bool trial = false,
  bool trialOffered = false,
  List<String>? posted,
  List<String>? created,
  List<Map<String, dynamic>>? devices,
  List<String>? revoked,
  bool registered = false,
  bool trialExpired = false,
  String planName = 'IDR Personal bundle',
  TargetOrg? org,
  Map<String, dynamic>? myZones,
  Future<http.Response?> Function(http.Request req)? extra,
}) async {
  final store = SessionStore(storage: _MemoryStorage(), prefix: 't');
  if (org != null) {
    await store.writeJson('idrt.org', {'slug': org.slug, 'name': org.name, 'role': org.role});
  }
  if (signedIn) {
    await store.saveSession(
      const IdrAuthSession(token: 'tok', email: 'me@example.com'),
    );
  }
  if (registered) {
    await store.writeJson('registration', {
      'entityId': 'me-40example-2ecom',
      'hostLabel': 'laptop',
      'verifiedFqhn': 'laptop--me-40example-2ecom.idr.to',
    });
  }
  final client = MockClient((req) async {
    final hit = await extra?.call(req);
    if (hit != null) return hit;
    if (req.url.path == '/api/auth/.well-known/oauth-providers') {
      return _json({
        'providers': [
          for (final p in providers) {'id': p, 'enabled': true},
        ],
      });
    }
    if (req.url.path == '/api/auth/delegate-permissions/my-zones') {
      return myZones == null ? _json({'error': 'NOT_REGISTERED'}, 400) : _json(myZones);
    }
    if (req.url.path == '/api/auth/delegate-permissions/entity') {
      return _json({'exists': rootElsewhere});
    }
    if (req.url.path == '/api/v1/machine-authn/credential-list') {
      if (devices == null) return _json({'error': 'owner only'}, 403);
      final used = devices
          .where((d) => d['kind'] != 'zone_authority' && d['seatStatus'] == 'active')
          .length;
      return _json({
        'data': {
          'credentials': devices,
          'seats': {'limit': 3, 'used': used, 'funding': 'trial'},
        },
      });
    }
    if (req.url.path == '/api/v1/machine-authn/credential-revoke') {
      final ski = (jsonDecode(req.body) as Map)['ski'] as String;
      revoked?.add(ski);
      for (final d in devices ?? <Map<String, dynamic>>[]) {
        if (d['ski'] == ski) {
          d['status'] = 'revoked';
          d['seatStatus'] = 'released';
          d['seatFunding'] = null;
        }
      }
      return _json({
        'data': {'ski': ski, 'status': 'revoked', 'reason': 'replaced'},
      });
    }
    if (req.url.path == '/api/auth/organization/create') {
      created?.add(req.body);
      final slug = (jsonDecode(req.body) as Map)['slug'];
      return _json({'id': 'org-1', 'slug': slug, 'name': 'Acme'});
    }
    if (req.url.path == '/api/v1/trials/eligibility') {
      return _json({
        'data': trialOffered && !trial
            ? {'eligible': true, 'durationDays': 7, 'resources': {'machineSeats': 2}}
            : {'eligible': false, 'code': 'TRIAL_NOT_CONFIGURED'},
      });
    }
    if (req.url.path == '/api/v1/trials' && req.method == 'POST') {
      posted?.add(req.body);
      trial = true;
      return _json({'data': {'status': 'active'}}, 201);
    }
    if (req.url.path == '/api/v1/trials') {
      return _json({
        'data': [
          if (trial)
            {
              'status': 'active',
              'planCode': 'idr_personal_bundle',
              'endsAt': '2099-01-08T10:00:00.000Z',
            },
          if (trialExpired)
            {
              'status': 'expired',
              'planCode': 'idr_personal_bundle',
              'endsAt': '2026-12-10T10:00:00.000Z',
            },
        ],
      });
    }
    if (req.url.path == '/api/v1/subscriptions') {
      return _json({
        'data': covered
            ? [
                {
                  'subscriptionStatus': 'active',
                  'plan': {'name': planName},
                  'currentPeriodEnd': '2027-01-10T10:00:00.000Z',
                },
              ]
            : <Object>[],
      });
    }
    return _json({'error': 'not found'}, 404);
  });
  final target = IdrTarget(
    config: IdrTargetConfig(
      controlPlaneUrl: Uri.parse('http://127.0.0.1:3000'),
      agentBinaryPath: 'target-agent',
      mode: IdrTargetMode.development,
      configDirectory: Directory.systemTemp.createTempSync('idr_gui_').path,
    ),
    store: store,
    httpClient: client,
  );
  if (user != null) await target.saveUserState(user);
  return TargetController(target: target, store: store);
}

Future<void> _pumpApp(WidgetTester tester, TargetController c) async {
  await tester.binding.setSurfaceSize(const Size(1280, 800));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(TargetApp(controller: c));
  await tester.pumpAndSettle();
}

/// The setup page starts real async work (resumeSetup) and shows spinners,
/// so it never settles: let the work finish outside fake time, then pump.
Future<void> _pumpSetup(WidgetTester tester, TargetController c) async {
  await tester.binding.setSurfaceSize(const Size(1280, 800));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(TargetApp(controller: c));
  for (var i = 0; i < 20 && c.busy; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump();
  }
  await tester.runAsync(c.checkCaState);
  await tester.pump();
}

const _noSeats =
    'This plan has no remaining device seats. Buy another seat bundle, then try again.';

void main() {
  testWidgets('billing errors keep the message and offer Buy plan', (t) async {
    final c = (await t.runAsync(() => _controller(signedIn: true)))!;
    var bought = 0;
    Future<void> show() => t.pumpWidget(MaterialApp(
          home: Scaffold(
            body: ErrorBanner(controller: c, onBuyPlan: () => bought++),
          ),
        ));
    c
      ..error = _noSeats
      ..errorCode = IdrTargetErrorCode.quotaExceeded;
    await show();
    expect(find.text(_noSeats), findsOneWidget);
    await t.tap(find.widgetWithText(IdrButton, 'Buy plan'));
    expect(bought, 1);
    expect(c.error, isNotNull, reason: 'the reason stays visible');
    expect(find.widgetWithText(IdrButton, 'Dismiss'), findsOneWidget);

    c.errorCode = IdrTargetErrorCode.presenceUnavailable;
    await show();
    expect(find.widgetWithText(IdrButton, 'Buy plan'), findsNothing);
  });


  testWidgets('sign-in offers only what the SDK can run (Google)', (t) async {
    final c = (await t.runAsync(
      () => _controller(providers: ['google', 'microsoft', 'email']),
    ))!;
    await t.runAsync(c.boot);
    await _pumpApp(t, c);

    expect(find.text('Welcome to IDR'), findsOneWidget);
    expect(find.text('Sign in to get started'), findsOneWidget);
    expect(find.text('Use your Google account to continue.'), findsOneWidget);
    expect(find.text('Continue with Google'), findsOneWidget);
    expect(
      find.descendant(
        of: find.widgetWithText(IdrButton, 'Continue with Google'),
        matching: find.byType(GoogleLogo),
      ),
      findsOneWidget,
    );
    expect(find.textContaining('Microsoft'), findsNothing);
    // The Figma registration form does not exist in the real flow.
    expect(find.text('Create Account'), findsNothing);
    expect(find.text('Full name'), findsNothing);
    expect(find.textContaining('Terms of Service'), findsOneWidget);
  });

  testWidgets('mode: three cards, one Continue, no setup form below', (t) async {
    final c = (await t.runAsync(() => _controller(signedIn: true)))!;
    await t.runAsync(c.boot);
    await _pumpApp(t, c);

    expect(find.text('How will you use IDR?'), findsOneWidget);
    for (final x in ['Personal', 'Enterprise', 'Service Provider']) {
      expect(find.text(x), findsOneWidget);
    }
    expect(find.text(r'$10 / year'), findsOneWidget);
    expect(find.text(r'From $50 / year'), findsOneWidget);
    expect(find.text('Per Target seat'), findsOneWidget);
    expect(find.widgetWithText(IdrButton, 'Continue'), findsOneWidget);
    expect(find.text('Entity slug'), findsNothing);
    expect(find.text('Organization slug'), findsNothing);
    expect(find.text('Sign out'), findsOneWidget);
  });

  testWidgets('enterprise: create or join an entity, still in step 2', (t) async {
    final created = <String>[];
    final c = (await t.runAsync(
      () => _controller(signedIn: true, created: created),
    ))!;
    await t.runAsync(c.boot);
    await _pumpApp(t, c);

    await t.tap(find.text('Enterprise'));
    await t.pump();
    await t.tap(find.widgetWithText(IdrButton, 'Continue'));
    await t.pumpAndSettle();

    expect(find.text('Set up your organization'), findsOneWidget);
    expect(find.text('Create an organization'), findsOneWidget);
    expect(find.text('Join an organization'), findsOneWidget);
    final cont = find.widgetWithText(IdrButton, 'Continue');
    expect(t.widget<IdrButton>(cont).onPressed, isNull, reason: 'needs a name');

    await t.enterText(find.byType(TextField).first, 'Acme Technologies');
    await t.pump();
    expect(
      t.widget<TextField>(find.byType(TextField).last).controller!.text,
      'acme-technologies',
    );
    expect(find.text('laptop--acme-technologies.idr.to'), findsOneWidget);
    expect(t.widget<IdrButton>(cont).onPressed, isNotNull);

    // Slug rules stay: spaces are refused.
    await t.enterText(find.byType(TextField).last, 'acme tech');
    await t.pump();
    expect(find.textContaining('has no spaces'), findsOneWidget);
    expect(t.widget<IdrButton>(cont).onPressed, isNull);
    await t.enterText(find.byType(TextField).last, 'acme-technologies');
    await t.pump();

    await t.tap(cont);
    for (var i = 0; i < 40 && (i < 3 || c.busy); i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await t.pump();
    }
    expect(created.single, contains('"slug":"acme-technologies"'));
    expect(created.single, contains('"name":"Acme Technologies"'));

    // Join: slug only.
    await t.tap(find.text('Join an organization'));
    await t.pump();
    expect(find.text('Organization name'), findsNothing);
    expect(find.text('Entity slug'), findsOneWidget);

    // The error banner from the failed create pushes the buttons down.
    await t.drag(find.byType(ListView).first, const Offset(0, -400));
    await t.pumpAndSettle();
    await t.tap(find.text('Change mode'));
    await t.pumpAndSettle();
    expect(find.text('How will you use IDR?'), findsOneWidget);
  });

  testWidgets('service provider uses provider wording', (t) async {
    final c = (await t.runAsync(() => _controller(signedIn: true)))!;
    await t.runAsync(c.boot);
    await _pumpApp(t, c);
    await t.tap(find.text('Service Provider'));
    await t.pump();
    await t.tap(find.widgetWithText(IdrButton, 'Continue'));
    await t.pumpAndSettle();
    expect(find.text('Set up your service provider'), findsOneWidget);
    expect(find.text('Create a provider'), findsOneWidget);
    expect(find.text('Provider name'), findsOneWidget);
  });

  testWidgets('personal with a plan skips Activation', (t) async {
    final c = (await t.runAsync(
      () => _controller(signedIn: true, covered: true),
    ))!;
    await t.runAsync(c.boot);
    await _pumpApp(t, c);
    await t.tap(find.widgetWithText(IdrButton, 'Continue'));
    for (var i = 0; i < 20 && (c.busy || c.plan == null); i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await t.pump();
    }
    await t.pump();
    expect(c.covered, isTrue);
    expect(find.text('Get started with Personal'), findsNothing);
  });

  testWidgets('chosen mode without a subscription lands on billing', (t) async {
    final c = (await t.runAsync(
      () => _controller(
        signedIn: true,
        user: const TargetUserState(
          planCode: 'idr_personal_bundle',
          accountPath: 'joinTarget',
        ),
      ),
    ))!;
    await t.runAsync(c.boot);
    await _pumpApp(t, c);

    // Trials off in billing: only the plan, as the one primary action.
    expect(find.text('Get started with Personal'), findsOneWidget);
    expect(find.text('Free trial'), findsNothing);
    final buy = find.widgetWithText(IdrButton, 'Buy Personal plan');
    expect(buy, findsOneWidget);
    expect(t.widget<IdrButton>(buy).variant, IdrButtonVariant.primary);
    expect(find.text('Activation'), findsOneWidget);
    expect(find.text('Change mode'), findsOneWidget);
    expect(find.text('Sign out'), findsOneWidget);
    expect(find.textContaining('I have completed'), findsNothing);
  });

  testWidgets('an offered trial starts here and finishes activation', (t) async {
    final posted = <String>[];
    final c = (await t.runAsync(
      () => _controller(
        signedIn: true,
        trialOffered: true,
        posted: posted,
        user: const TargetUserState(
          planCode: 'idr_personal_bundle',
          accountPath: 'joinTarget',
        ),
      ),
    ))!;
    await t.runAsync(c.boot);
    await _pumpApp(t, c);

    expect(find.text('Free trial'), findsOneWidget);
    expect(find.text('7 days'), findsOneWidget);
    expect(find.text('Up to 2 machines'), findsOneWidget);
    final start = find.widgetWithText(IdrButton, 'Start free trial');
    expect(t.widget<IdrButton>(start).variant, IdrButtonVariant.primary);
    expect(
      t.widget<IdrButton>(find.widgetWithText(IdrButton, 'Buy Personal plan')).variant,
      IdrButtonVariant.secondary,
    );

    await t.tap(start);
    for (var i = 0; i < 20 && (c.busy || !c.covered); i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await t.pump();
    }
    expect(posted.single, contains('"productCode":"IDR"'));
    expect(posted.single, contains('"planCode":"idr_personal_bundle"'));
    expect(c.covered, isTrue);
    expect(c.trialEndsAt, isNotNull);
  });

  Map<String, dynamic> dev(String host, String kind, {String status = 'active', String? seat = 'active'}) => {
    'ski': 'ski-$host',
    'host': host,
    'kind': kind,
    'status': status,
    'owner': 'me@example.com',
    'seatStatus': seat,
    'seatFunding': seat == 'active' ? 'trial' : null,
  };

  testWidgets('approved devices: revoke frees a seat; half-done revokes retry', (t) async {
    final devices = [
      dev('laptop', 'machine_target'),
      dev('desktop', 'machine_source'),
      dev('old', 'machine_source', status: 'revoked', seat: 'active'),
      dev('zone', 'zone_authority'),
    ];
    final revoked = <String>[];
    final c = (await t.runAsync(
      () => _controller(signedIn: true, devices: devices, revoked: revoked),
    ))!;
    await t.runAsync(c.boot);
    await t.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => t.binding.setSurfaceSize(null));
    var changed = 0;
    Future<void> settle() async {
      for (var i = 0; i < 5; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await t.pump();
      }
    }
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ApprovedDevices(
          controller: c,
          machinesOnly: true,
          onChanged: () => changed++,
        ),
      ),
    ));
    await settle();
    expect(find.text('Zone key'), findsNothing, reason: 'machines only');
    expect(find.text('Target · Uses 1 seat'), findsOneWidget);
    expect(find.text('Source · Uses 1 seat'), findsNWidgets(2));
    expect(find.text('Active'), findsNWidgets(2));
    expect(find.text('Revoked'), findsOneWidget);
    expect(find.text('3 of 3 used'), findsOneWidget);
    expect(find.text('Trial plan'), findsOneWidget);
    // Full address and Key SKI stay in the details.
    expect(find.text('ski-laptop'), findsNothing);

    Future<void> menu(int row, String item) async {
      await t.tap(find.byTooltip('Device actions').at(row));
      await t.pumpAndSettle();
      await t.tap(find.text(item).last);
      await t.pumpAndSettle();
    }

    await menu(0, 'Show details');
    expect(find.text('ski-laptop'), findsOneWidget);
    expect(find.text('me@example.com'), findsOneWidget);
    expect(find.text('In use (trial)'), findsOneWidget);

    await menu(1, 'Revoke');
    expect(find.textContaining('Connections already open may continue'), findsOneWidget);
    expect(find.textContaining('trial or plan dates do not change'), findsOneWidget);
    await t.tap(find.widgetWithText(IdrButton, 'Revoke'));
    await settle();
    expect(revoked, ['ski-desktop']);
    expect(changed, 1);
    expect(find.text('Revoked'), findsNWidgets(2));
    expect(find.text('Source · No seat used'), findsOneWidget);

    // The revoked device still holding a seat gets Release seat.
    await menu(2, 'Release seat');
    await t.tap(find.widgetWithText(IdrButton, 'Release seat'));
    await settle();
    expect(revoked, ['ski-desktop', 'ski-old']);
    expect(find.text('Source · No seat used'), findsNWidgets(2));
    await t.tap(find.byTooltip('Device actions').at(2));
    await t.pumpAndSettle();
    expect(find.text('Release seat'), findsNothing);
  });

  testWidgets('review dialog: short facts, identity on demand, compact actions', (
    t,
  ) async {
    final r = EnrollmentRequest(
      id: 'req-1',
      hostLabel: 'desktop-2dhx',
      requesterEmail: '',
      csrPem: '',
      submittedAt: DateTime.now(),
      verifiedFqhn: 'desktop-2dhx--me-40example-2ecom.idr.to',
      subjectSki: 'ab:cd:ef',
      kind: 'machine_source',
      target: 'laptop--me-40example-2ecom.idr.to',
    );
    Object? result;
    await t.binding.setSurfaceSize(const Size(1280, 900));
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.pumpWidget(MaterialApp(
      home: Builder(
        builder: (ctx) => TextButton(
          onPressed: () async => result = await showDialog<Object>(
            context: ctx,
            builder: (_) => ReviewRequestDialog(request: r),
          ),
          child: const Text('open'),
        ),
      ),
    ));
    await t.tap(find.text('open'));
    await t.pumpAndSettle();

    expect(find.text('Review access request'), findsOneWidget);
    expect(find.text('Source device'), findsOneWidget);
    expect(find.text('Pending'), findsOneWidget);
    expect(find.text('laptop'), findsOneWidget, reason: 'short Target name');
    expect(find.text('Not provided'), findsOneWidget);
    expect(find.textContaining('Today, '), findsOneWidget);
    expect(find.text('1 seat'), findsOneWidget);
    expect(find.text('Only approve devices you recognise'), findsOneWidget);
    expect(find.text('ab:cd:ef'), findsNothing, reason: 'details start closed');

    await t.tap(find.text('Device identity details'));
    await t.pumpAndSettle();
    expect(find.text('ab:cd:ef'), findsOneWidget);
    expect(find.text('req-1'), findsOneWidget);

    await t.tap(find.text('Approve device'));
    await t.pumpAndSettle();
    expect(result, (access: null, action: 'approve', zone: ''));
  });

  testWidgets('approved devices: non-owners see why, and no actions', (t) async {
    final c = (await t.runAsync(() => _controller(signedIn: true)))!;
    await t.runAsync(c.boot);
    await t.pumpWidget(MaterialApp(
      home: Scaffold(body: ApprovedDevices(controller: c, machinesOnly: true)),
    ));
    for (var i = 0; i < 5; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump();
    }
    expect(find.textContaining('Only the account owner'), findsOneWidget);
    expect(find.byTooltip('Device actions'), findsNothing);
  });

  group('billing tab', () {
    Future<TargetController> show(
      WidgetTester t, {
      bool trial = false,
      bool covered = false,
      bool trialExpired = false,
    }) async {
      final devices = [
        dev('laptop', 'machine_target'),
        dev('old', 'machine_source', status: 'revoked', seat: 'released'),
      ];
      final c = (await t.runAsync(
        () => _controller(
          signedIn: true,
          trial: trial,
          covered: covered,
          trialExpired: trialExpired,
          devices: devices,
          user: const TargetUserState(planCode: 'idr_personal_bundle'),
        ),
      ))!;
      await t.runAsync(c.boot);
      await t.binding.setSurfaceSize(const Size(1000, 800));
      addTearDown(() => t.binding.setSurfaceSize(null));
      await t.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: BillingSection(controller: c, onManageDevices: () {}),
          ),
        ),
      ));
      for (var i = 0; i < 5; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await t.pump();
      }
      return c;
    }

    testWidgets('free trial: end date and Subscribe (buys its plan)', (t) async {
      final c = await show(t, trial: true);
      expect(c.trialEndsAt, DateTime.utc(2099, 1, 8, 10));
      expect(find.text('Personal'), findsOneWidget);
      expect(find.text('Free trial'), findsOneWidget);
      expect(find.text('Trial ends on'), findsOneWidget);
      expect(find.text('8 January 2099'), findsOneWidget);
      expect(find.widgetWithText(IdrButton, 'Subscribe'), findsOneWidget);
      expect(find.text('Manage subscription'), findsNothing);
      expect(find.textContaining('idr_personal_bundle'), findsNothing, reason: 'no plan IDs');
      expect(c.portalPaths.subscribe, '/shop/idr_personal_bundle');
      // Device usage: seats from billing, live Targets and Sources.
      expect(find.text('Device usage'), findsOneWidget);
      expect(find.text('2 available'), findsOneWidget, reason: 'fake: 3 seats, 1 used');
      expect(find.text('1 Target'), findsOneWidget);
      expect(find.text('0 Sources'), findsOneWidget);
      expect(find.text('Manage devices'), findsOneWidget);
    });

    testWidgets('active: next renewal and Manage subscription', (t) async {
      await show(t, covered: true);
      expect(find.text('Active'), findsOneWidget);
      expect(find.text('Next renewal'), findsOneWidget);
      expect(find.text('10 January 2027'), findsOneWidget);
      expect(find.widgetWithText(IdrButton, 'Manage subscription'), findsOneWidget);
      expect(find.widgetWithText(IdrButton, 'Subscribe'), findsNothing);
    });

    testWidgets('expired: end date, Subscribe and why', (t) async {
      final c = await show(t, trialExpired: true);
      expect(c.covered, isFalse);
      expect(find.text('Expired'), findsOneWidget);
      expect(find.text('Expired on'), findsOneWidget);
      expect(find.text('10 December 2026'), findsOneWidget);
      expect(find.widgetWithText(IdrButton, 'Subscribe'), findsOneWidget);
      expect(find.textContaining('Your trial has ended'), findsOneWidget);
      expect(find.text('Trial seat allowance has expired.'), findsOneWidget);
      expect(find.textContaining('seats used'), findsNothing);
    });
  });

  testWidgets('paid Target without a host registers this machine', (t) async {
    final c = (await t.runAsync(
      () => _controller(
        signedIn: true,
        covered: true,
        user: const TargetUserState(
          planCode: 'idr_personal_bundle',
          accountPath: 'joinTarget',
        ),
      ),
    ))!;
    await t.runAsync(c.boot);
    await _pumpApp(t, c);

    expect(find.text('Register this machine'), findsOneWidget);
    final register = find.widgetWithText(IdrButton, 'Register');
    expect(register, findsOneWidget);

    // Invalid host names are caught before anything is submitted.
    await t.enterText(find.byType(TextFormField).first, 'Bad Name');
    await t.pump();
    // Register stays disabled until the name is valid.
    expect(t.widget<IdrButton>(register).onPressed, isNull);
    await t.enterText(find.byType(TextFormField).first, 'laptop');
    await t.pump();
    expect(t.widget<IdrButton>(register).onPressed, isNotNull);
    expect(TargetController.hostProblem('Bad Name'), isNotNull);
    expect(TargetController.hostProblem('laptop'), isNull);
  });

  // ADR-0021: the root key is made only from this page, before registration.
  testWidgets('paid admin without a CA sees Generate Root Key, not register', (
    t,
  ) async {
    final c = (await t.runAsync(
      () => _controller(
        signedIn: true,
        covered: true,
        user: const TargetUserState(
          planCode: 'idr_personal_bundle',
          accountPath: 'rootAdmin',
        ),
      ),
    ))!;
    await t.runAsync(c.boot);
    await _pumpSetup(t, c);

    expect(find.text('Register this machine'), findsNothing);
    expect(find.widgetWithText(IdrButton, 'Generate Root Key'), findsOneWidget);
    expect(find.text('Backup required'), findsOneWidget);
    // Software keys: never claim TPM / Secure Enclave.
    expect(find.textContaining('Secure Enclave'), findsNothing);
    expect(find.textContaining('TPM'), findsNothing);
  });

  group('overview page', () {
    Future<TargetController> show(WidgetTester t, {bool registered = true, int? pending = 1}) async {
      final c = (await t.runAsync(
        () => _controller(
          signedIn: true,
          covered: true,
          registered: registered,
          user: const TargetUserState(planCode: 'idr_personal_bundle'),
        ),
      ))!;
      await t.runAsync(c.boot);
      await t.binding.setSurfaceSize(const Size(1000, 1000));
      addTearDown(() => t.binding.setSurfaceSize(null));
      await t.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: OverviewSection(controller: c, onGoto: (_) {}, pendingApprovals: pending),
          ),
        ),
      ));
      await t.pump();
      return c;
    }

    testWidgets('registered and stopped: one device card, summaries, details', (t) async {
      final c = await show(t);
      expect(find.text('Overview'), findsOneWidget);
      expect(find.text(c.registration!.hostLabel), findsOneWidget);
      expect(find.text('Device address'), findsOneWidget);
      expect(find.byTooltip('Copy address'), findsOneWidget);
      expect(find.descendant(of: find.byKey(const Key('device_status')), matching: find.text('Stopped')), findsOneWidget);
      expect(find.text('Start Target'), findsOneWidget);
      expect(find.text('Published services'), findsOneWidget);
      expect(find.text('Pending request'), findsOneWidget);
      expect(find.text('Review requests'), findsOneWidget);
      expect(find.text('Active'), findsOneWidget);
      expect(find.text('Personal plan'), findsOneWidget);
      expect(find.text('Publish your first service'), findsOneWidget, reason: 'no services yet');
      expect(find.text('Relay discovery'), findsNothing, reason: 'technical details start collapsed');
      await t.tap(find.text('Technical details'));
      await t.pump();
      expect(find.text('Relay discovery'), findsOneWidget);
      expect(find.text('Billing API'), findsOneWidget);
      expect(find.text('TLS certificate'), findsOneWidget);
    });

    testWidgets('non-approver sees no Approvals card', (t) async {
      await show(t, pending: null);
      expect(find.text('Review requests'), findsNothing);
      expect(find.text('View billing'), findsOneWidget);
    });

    testWidgets('unregistered: Registration required, no summaries', (t) async {
      await show(t, registered: false);
      expect(find.text('Registration required'), findsOneWidget);
      expect(find.text('Device address'), findsNothing);
      expect(find.text('View billing'), findsNothing);
    });
  });

  group('enterprise overview', () {
    Future<TargetController> show(
      WidgetTester t, {
      required bool registered,
      required String path,
      String orgRole = 'owner',
      List<Map<String, dynamic>>? zones,
    }) async {
      final c = (await t.runAsync(
        () => _controller(
          signedIn: true,
          covered: true,
          registered: registered,
          planName: 'IDR Enterprise bundle',
          org: (slug: 'acme', name: 'Acme', role: orgRole),
          myZones: zones == null ? null : {'entityId': 'acme', 'owner': false, 'zones': zones},
          user: TargetUserState(
            planCode: IdrBusinessPlan.enterprise.planCode,
            accountPath: path,
            enterpriseCaRole: 'root',
          ),
        ),
      ))!;
      await t.runAsync(c.boot);
      await t.binding.setSurfaceSize(const Size(1000, 1000));
      addTearDown(() => t.binding.setSurfaceSize(null));
      await t.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: OverviewSection(controller: c, onGoto: (_) {})),
        ),
      ));
      await t.pump();
      return c;
    }

    Future<void> openDialog(WidgetTester t, String button) async {
      await t.tap(find.text(button));
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await t.pumpAndSettle();
    }

    Map<String, dynamic> zone(String z, String role) => {'zone': z, 'role': role, 'exists': true};

    testWidgets('root admin: admin device ready, Target optional, host name only', (t) async {
      await show(t, registered: false, path: 'rootAdmin');
      expect(find.text('No zones yet'), findsOneWidget);
      expect(find.text('Create zone'), findsOneWidget);
      expect(find.text('Certificate authority'), findsOneWidget);
      expect(find.text('Admin device ready'), findsOneWidget);
      expect(find.textContaining('Host name', findRichText: true), findsNothing, reason: 'no inline registration form');
      expect(find.text('Published services'), findsNothing, reason: 'no statistic cards');
      await openDialog(t, 'Use this device as a Target');
      expect(find.text('Register this device'), findsOneWidget);
      expect(find.textContaining('Host name', findRichText: true), findsOneWidget);
      expect(find.text('Zone'), findsNothing, reason: 'root scope is automatic');
      expect(find.textContaining('Join entity'), findsNothing);
      expect(find.text('ADVANCED SETTINGS'), findsNothing);
    });

    testWidgets('member in one zone: zone used automatically', (t) async {
      await show(t, registered: false, path: 'joinTarget', orgRole: 'member', zones: [zone('fin', 'member')]);
      await openDialog(t, 'Register device');
      expect(find.text('Zone'), findsNothing);
      expect(find.text('workstation.fin--acme.idr.to'), findsOneWidget);
    });

    testWidgets('member in several zones: selector limited to them, no root', (t) async {
      await show(
        t,
        registered: false,
        path: 'joinTarget',
        orgRole: 'member',
        zones: [zone('fin', 'member'), zone('ops', 'admin'), {'zone': 'new', 'role': 'admin', 'exists': false}],
      );
      // Admin of `ops`: a zone admin's home, no host needed (registering is optional).
      expect(find.text('Your zones'), findsOneWidget);
      expect(find.text('Zone admin device'), findsOneWidget);
      await openDialog(t, 'Use this device as a Target');
      expect(find.text('Zone'), findsOneWidget);
      expect(find.text('fin (member)'), findsOneWidget);
      expect(find.text('Organization root'), findsNothing);
    });

    testWidgets('member without a zone: told why, cannot register', (t) async {
      await show(t, registered: false, path: 'joinTarget', orgRole: 'member', zones: []);
      await openDialog(t, 'Register device');
      expect(find.text('No zone yet'), findsOneWidget);
      await t.enterText(find.byType(TextFormField).first, 'laptop');
      await t.pump();
      expect(t.widget<IdrButton>(find.widgetWithText(IdrButton, 'Register device').last).onPressed, isNull);
    });

    testWidgets('registerMachine refuses the org root for a zone member', (t) async {
      final c = await show(t, registered: false, path: 'joinTarget', orgRole: 'member', zones: [zone('fin', 'member')]);
      await t.runAsync(() => c.registerMachine('laptop'));
      expect(c.error, contains('organization owners and admins'));
      await t.runAsync(() => c.registerMachine('laptop', zone: 'ops'));
      expect(c.error, contains('no role in zone ops'));
    });

    testWidgets('registered Target: status instead of Register, no Create zone', (t) async {
      await show(t, registered: true, path: 'joinTarget');
      expect(find.text('Register device'), findsNothing);
      expect(find.byKey(const Key('device_status')), findsOneWidget);
      expect(find.text('Create zone'), findsNothing);
      expect(find.text('Certificate authority'), findsNothing);
    });
  });

  testWidgets('diagnostics page: four checks, not run until asked', (t) async {
    await t.binding.setSurfaceSize(const Size(1000, 1000));
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.pumpWidget(const MaterialApp(
      home: Scaffold(body: SingleChildScrollView(child: DiagnosticsSection())),
    ));
    for (final name in ['Billing API', 'Relay server', 'Target agent', 'Certificate library']) {
      expect(find.text(name), findsOneWidget);
    }
    expect(find.text('Not checked'), findsNWidgets(5));
    expect(find.text('Run checks'), findsOneWidget);
    expect(find.text('Report an issue'), findsOneWidget);
  });

  group('CA backup page', () {
    Future<TargetController> show(WidgetTester t, {required bool due, DateTime? last}) async {
      final c = (await t.runAsync(() => _controller(signedIn: true)))!;
      c
        ..holdsCa = true
        ..caBackupDue = due
        ..caLastBackupAt = last;
      await t.binding.setSurfaceSize(const Size(1000, 900));
      addTearDown(() => t.binding.setSurfaceSize(null));
      await t.pumpWidget(MaterialApp(
        home: Scaffold(body: SingleChildScrollView(child: CaBackupSection(controller: c))),
      ));
      return c;
    }

    testWidgets('backup required: warning, Never exported, Create backup', (t) async {
      await show(t, due: true);
      expect(find.text('Backup required'), findsOneWidget);
      expect(find.text('Never exported'), findsOneWidget);
      expect(find.text('Protect your certificate authority'), findsOneWidget);
      expect(find.widgetWithText(IdrButton, 'Create backup'), findsOneWidget);
      expect(find.widgetWithText(IdrButton, 'Restore backup'), findsOneWidget);
      // No inline forms or file paths on the page.
      expect(find.byType(TextFormField), findsNothing);
    });

    testWidgets('backup exported: date, Export again, no warning', (t) async {
      await show(t, due: false, last: DateTime(2026, 12, 3, 20, 15));
      expect(find.text('Backup exported'), findsOneWidget);
      expect(find.text('3 December 2026, 8:15 PM'), findsOneWidget);
      expect(find.text('Protect your certificate authority'), findsNothing);
      expect(find.widgetWithText(IdrButton, 'Export again'), findsOneWidget);
    });

    testWidgets('create dialog: 12+ characters, matching, warning kept', (t) async {
      await show(t, due: true);
      await t.tap(find.widgetWithText(IdrButton, 'Create backup'));
      await t.pumpAndSettle();
      expect(find.text('Create encrypted backup'), findsOneWidget);
      expect(find.text('Remember your password'), findsOneWidget);
      final save = find.widgetWithText(IdrButton, 'Save backup');
      expect(t.widget<IdrButton>(save).onPressed, isNull);
      final fields = find.byType(TextFormField);
      await t.enterText(fields.at(0), 'short');
      await t.pump();
      expect(find.textContaining('At least 12 characters'), findsOneWidget);
      await t.enterText(fields.at(0), 'correct horse battery');
      await t.enterText(fields.at(1), 'correct horse battery!');
      await t.pump();
      expect(find.text('The passwords do not match.'), findsOneWidget);
      expect(t.widget<IdrButton>(save).onPressed, isNull);
      await t.enterText(fields.at(1), 'correct horse battery');
      await t.pump();
      expect(t.widget<IdrButton>(save).onPressed, isNotNull);
    });

    testWidgets('restore dialog: file first, existing CA warned', (t) async {
      await show(t, due: false);
      await t.tap(find.widgetWithText(IdrButton, 'Restore backup'));
      await t.pumpAndSettle();
      expect(find.text('Restore CA backup'), findsOneWidget);
      expect(find.text('Existing CA key detected'), findsOneWidget);
      expect(find.textContaining('never replaced'), findsOneWidget);
      final verify = find.widgetWithText(IdrButton, 'Verify backup');
      expect(t.widget<IdrButton>(verify).onPressed, isNull, reason: 'no file yet');
    });
  });

  testWidgets('admin whose root lives elsewhere is offered Import CA Backup', (
    t,
  ) async {
    final c = (await t.runAsync(
      () => _controller(
        signedIn: true,
        covered: true,
        rootElsewhere: true,
        user: const TargetUserState(
          planCode: 'idr_personal_bundle',
          accountPath: 'rootAdmin',
        ),
      ),
    ))!;
    await t.runAsync(c.boot);
    await _pumpSetup(t, c);

    expect(c.caRecovery, isTrue);
    expect(find.widgetWithText(IdrButton, 'Import CA Backup'), findsOneWidget);
    expect(find.widgetWithText(IdrButton, 'Generate Root Key'), findsNothing);
  });

  testWidgets('services: unregistered device gets one Register as Target action', (
    t,
  ) async {
    final c = (await t.runAsync(
      () => _controller(
        signedIn: true,
        user: const TargetUserState(accountPath: 'rootAdmin'),
      ),
    ))!;
    var opened = false;
    await t.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ServicesSection(controller: c, onRegister: () => opened = true),
        ),
      ),
    );
    await t.pump();
    expect(find.text('Register this device as a Target'), findsOneWidget);
    expect(find.textContaining('currently an Admin'), findsOneWidget);
    expect(find.text('Scan this machine'), findsNothing);
    expect(find.text('Add service'), findsNothing);
    expect(c.error, isNull, reason: 'no domain lookup before registration');
    await t.tap(find.widgetWithText(IdrButton, 'Register as Target'));
    expect(opened, isTrue);
  });

  testWidgets('services: add, reject duplicate, toggle and remove', (t) async {
    final c = (await t.runAsync(
      () => _controller(signedIn: true, registered: true),
    ))!;
    await t.runAsync(c.boot);
    expect(c.registration, isNotNull);
    await t.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AnimatedBuilder(
            animation: c,
            builder: (_, _) =>
                SingleChildScrollView(child: ServicesSection(controller: c)),
          ),
        ),
      ),
    );
    expect(find.text('No services yet'), findsOneWidget);

    Future<void> addOllama() async {
      await t.tap(find.text('Add service').first);
      await t.pumpAndSettle();
      final fields = find.byType(TextFormField);
      await t.enterText(fields.at(0), 'ollama');
      await t.enterText(fields.at(1), 'http://127.0.0.1:11434');
      await t.tap(find.text('Add service').last);
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      await t.pumpAndSettle();
    }

    await addOllama();
    expect(c.state.services.map((s) => s.name), ['ollama']);
    expect(find.text('ollama'), findsOneWidget);

    // Same name again: the SDK's validation message reaches the form.
    await addOllama();
    expect(find.text('Name already used'), findsOneWidget);
    expect(c.state.services, hasLength(1));

    // Close the form that still shows the error, then pause and remove.
    await t.tap(find.byIcon(Icons.close));
    await t.pumpAndSettle();
    await t.tap(find.byType(Switch));
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await t.pumpAndSettle();
    expect(c.state.services.single.enabled, isFalse);
    await t.tap(find.byIcon(Icons.delete_outline));
    await t.pumpAndSettle();
    await t.tap(find.text('Remove').last);
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await t.pumpAndSettle();
    expect(c.state.services, isEmpty);
    expect(find.text('No services yet'), findsOneWidget);
  });

  test('org slug and host validation mirror the CLI', () {
    expect(TargetController.orgSlugProblem(''), isNotNull);
    expect(TargetController.orgSlugProblem('has space'), isNotNull);
    expect(TargetController.orgSlugProblem('me'), isNotNull);
    expect(TargetController.orgSlugProblem('acme.com'), isNull);
    expect(canBill('owner'), isTrue);
    expect(canBill('admin'), isTrue);
    expect(canBill('member'), isFalse);
  });

  group('Enterprise V1 widgets', () {
    Future<Object?> review(
      WidgetTester t,
      EnrollmentRequest r, {
      required List<({String host, String? zone})> targets,
      required Future<void> Function() act,
    }) async {
      Object? result;
      await t.binding.setSurfaceSize(const Size(1280, 1000));
      addTearDown(() => t.binding.setSurfaceSize(null));
      await t.pumpWidget(MaterialApp(
        home: Builder(
          builder: (ctx) => TextButton(
            onPressed: () async => result = await showDialog<Object>(
              context: ctx,
              builder: (_) => ReviewRequestDialog(
                request: r,
                targets: targets,
                enterprise: true,
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ));
      await t.tap(find.text('open'));
      await t.pumpAndSettle();
      await act();
      return result;
    }

    EnrollmentRequest source() => EnrollmentRequest(
          id: 'req-9',
          hostLabel: 'pc',
          requesterEmail: 'x@partner.com',
          csrPem: '',
          submittedAt: DateTime.now(),
          verifiedFqhn: 'pc--x-40partner-2ecom.idr.to',
          subjectSki: 'aa:bb',
          kind: 'machine_source',
          zonePath: const ['fin'],
          target: 't1.fin--acme.idr.to',
        );
    const targets = [
      (host: 't1.fin--acme.idr.to', zone: 'fin'),
      (host: 't2.fin--acme.idr.to', zone: 'fin'),
      (host: 't3.ops--acme.idr.to', zone: 'ops'),
    ];

    testWidgets('W-17 Source approval: requested Target by default', (t) async {
      final result = await review(t, source(), targets: targets, act: () async {
        expect(find.text('Target access'), findsOneWidget);
        expect(find.text('All Targets in zone fin'), findsOneWidget);
        expect(find.text('Includes current and future Targets, not sub-zones.'), findsOneWidget);
        await t.tap(find.text('Approve device'));
        await t.pumpAndSettle();
      });
      final r = result as ({SourceTargetAccess? access, String action, String zone});
      expect(r.action, 'approve');
      expect(r.zone, 'fin', reason: 'a zoned request is signed in its own zone');
      expect(r.access!.mode, SourceTargetMode.requested);
    });

    testWidgets('W-17 selected Targets: requested pre-picked, cross-zone explicit, empty refused', (t) async {
      final result = await review(t, source(), targets: targets, act: () async {
        await t.tap(find.text('Selected Targets'));
        await t.pumpAndSettle();
        expect(find.text('Other zones (explicit cross-zone access)'), findsOneWidget);
        expect(find.text('t3.ops--acme.idr.to'), findsOneWidget);
        // Untick the pre-picked requested Target: nothing selected is refused.
        await t.ensureVisible(find.text('t1.fin--acme.idr.to'));
        await t.tap(find.text('t1.fin--acme.idr.to'));
        await t.pumpAndSettle();
        await t.ensureVisible(find.text('Approve device'));
        await t.tap(find.text('Approve device'));
        await t.pumpAndSettle();
        expect(find.text('Select at least one Target.'), findsOneWidget);
        expect(find.text('Review access request'), findsOneWidget, reason: 'no false success');
        await t.ensureVisible(find.text('t2.fin--acme.idr.to'));
        await t.tap(find.text('t2.fin--acme.idr.to'));
        await t.pumpAndSettle();
        await t.ensureVisible(find.text('Approve device'));
        await t.tap(find.text('Approve device'));
        await t.pumpAndSettle();
      });
      final r = result as ({SourceTargetAccess? access, String action, String zone});
      expect(r.access!.mode, SourceTargetMode.selected);
      expect(r.access!.targets, ['t2.fin--acme.idr.to']);
    });

    testWidgets('W-17 whole zone and reject carry no access', (t) async {
      var result = await review(t, source(), targets: targets, act: () async {
        await t.tap(find.text('All Targets in zone fin'));
        await t.pumpAndSettle();
        await t.tap(find.text('Approve device'));
        await t.pumpAndSettle();
      });
      expect((result as dynamic).access.mode, SourceTargetMode.zone);
      result = await review(t, source(), targets: targets, act: () async {
        await t.tap(find.text('Reject'));
        await t.pumpAndSettle();
      });
      expect((result as dynamic).action, 'reject');
      expect((result as dynamic).access, isNull);
    });

    group('W-18/W-19/W-22 service permissions', () {
      Future<List<Map<String, dynamic>>> show(
        WidgetTester t, {
        int loadStatus = 200,
        int saveStatus = 200,
      }) async {
        final saved = <Map<String, dynamic>>[];
        final c = (await t.runAsync(() => _controller(
              signedIn: true,
              extra: (req) async {
                if (req.url.path != '/api/auth/delegate-permissions/target-services') {
                  return null;
                }
                if (req.method == 'POST') {
                  if (saveStatus != 200) return _json({'error': 'POLICY_FORBIDDEN'}, saveStatus);
                  saved.add(jsonDecode(req.body) as Map<String, dynamic>);
                  return _json({'ok': true});
                }
                if (loadStatus != 200) return _json({'error': 'TARGET_NOT_FOUND'}, loadStatus);
                return _json({
                  'policy': {
                    'all': false,
                    // Stored by permanent service ID (fix 2); the card shows names.
                    'services': ['id-ssh'],
                    'version': 3,
                    'sources': {
                      'ski-a': {'all': false, 'rules': {'id-ssh': 'deny', 'id-pg': 'allow'}},
                    },
                  },
                  'sources': [
                    {'ski': 'ski-a', 'host': 'pc-a--x-40partner-2ecom.idr.to', 'requestedBy': 'x@partner.com', 'external': true},
                    {'ski': 'ski-b', 'host': 'pc-b.fin--acme.idr.to'},
                  ],
                });
              },
            )))!;
        await t.runAsync(c.boot);
        await t.binding.setSurfaceSize(const Size(1400, 1000));
        addTearDown(() => t.binding.setSurfaceSize(null));
        await t.pumpWidget(MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ServiceAccessCard(
                controller: c,
                target: 't1.fin--acme.idr.to',
                services: const {'id-ssh': 'ssh', 'id-pg': 'postgresql'},
              ),
            ),
          ),
        ));
        for (var i = 0; i < 5; i++) {
          await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
          await t.pump();
        }
        return saved;
      }

      testWidgets('W-18 global + per-Source rules show effective access', (t) async {
        await show(t);
        expect(find.text('Global policy'), findsOneWidget);
        expect(find.text('Selected services'), findsOneWidget);
        expect(find.textContaining('outside the org'), findsOneWidget, reason: 'external SSO Source marked');
        // ski-a: ssh denied (explicit deny beats global allow), postgresql allowed.
        // ski-b: inherits: ssh allowed, postgresql denied.
        expect(find.text('Allowed'), findsNWidgets(2));
        expect(find.text('Denied'), findsNWidgets(2));
        expect(
          t.widget<IdrButton>(find.widgetWithText(IdrButton, 'Save permissions')).onPressed,
          isNull,
          reason: 'nothing to save before an edit',
        );
      });

      testWidgets('W-19 save posts the edited policy', (t) async {
        final saved = await show(t);
        await t.tap(find.byType(Checkbox).first); // global: allow postgresql
        await t.pump();
        await t.tap(find.text('Save permissions'));
        for (var i = 0; i < 5; i++) {
          await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
          await t.pump();
        }
        expect(saved, hasLength(1));
        final policy = saved.single['policy'] as Map;
        expect(policy['services'], ['id-pg', 'id-ssh']);
        expect((policy['sources'] as Map)['ski-a']['rules'], {'id-ssh': 'deny', 'id-pg': 'allow'});
        expect(find.text('Service access saved'), findsOneWidget);
      });

      testWidgets('W-19 save failure keeps edits, says not saved', (t) async {
        final saved = await show(t, saveStatus: 403);
        await t.tap(find.byType(Checkbox).first);
        await t.pump();
        await t.tap(find.text('Save permissions'));
        for (var i = 0; i < 5; i++) {
          await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
          await t.pump();
        }
        expect(saved, isEmpty);
        expect(find.text('Not saved'), findsOneWidget);
        expect(find.text('Global policy'), findsOneWidget, reason: 'matrix and edits stay');
        expect(t.widget<Checkbox>(find.byType(Checkbox).first).value, isTrue);
        expect(find.text('Service access saved'), findsNothing, reason: 'no false success');
      });

      testWidgets('W-22 load failure: error, no fabricated matrix', (t) async {
        await show(t, loadStatus: 404);
        expect(find.text('Could not load service access'), findsOneWidget);
        expect(find.text('Global policy'), findsNothing);
        expect(find.text('Allowed'), findsNothing);
      });
    });
  });

  testWidgets('invite dialog: checks the email inline and stays open until sent', (t) async {
    final sent = <Map<String, dynamic>>[];
    final c = (await t.runAsync(
      () => _controller(
        signedIn: true,
        org: (slug: 'acme', name: 'Acme', role: 'owner'),
        extra: (req) async {
          final p = req.url.path;
          if (p == '/api/auth/organization/list-members') {
            return _json({
              'members': [
                {'id': 'm1', 'role': 'owner', 'user': {'email': 'boss@acme.com'}},
              ],
            });
          }
          if (p == '/api/auth/organization/get-full-organization') {
            return _json({'invitations': [
              {
                'id': 'i1',
                'email': 'pending@acme.com',
                'role': 'member',
                'status': 'pending',
                'expiresAt': DateTime.now().add(const Duration(days: 3, hours: 1)).toIso8601String(),
              },
            ]});
          }
          if (p == '/api/auth/organization/invite-member') {
            final body = jsonDecode(req.body) as Map<String, dynamic>;
            if (body['email'] == 'blocked@acme.com') {
              return _json({'message': 'You are not allowed to invite users to this organization'}, 403);
            }
            sent.add(body);
            return _json({'id': 'i2', ...body});
          }
          return null;
        },
      ),
    ))!;
    await t.runAsync(c.boot);
    await t.binding.setSurfaceSize(const Size(1000, 1000));
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: OrganizationSection(controller: c)))));
    await t.tap(find.text('Members'));
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await t.pumpAndSettle();
    expect(find.text('in 3 days'), findsOneWidget, reason: 'Expires column');

    await t.tap(find.text('Invite'));
    await t.pumpAndSettle();
    final email = find.byType(TextFormField).first;
    Future<void> send(String text) async {
      await t.enterText(email, text);
      await t.tap(find.widgetWithText(IdrButton, 'Send invitation'));
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await t.pumpAndSettle();
    }

    await send('');
    expect(find.text('Enter an email address.'), findsOneWidget);
    await send('not-an-email');
    expect(find.textContaining('Enter a valid email address'), findsOneWidget);
    await send('Boss@acme.com');
    expect(find.text('boss@acme.com is already a member of this organization.'), findsOneWidget);
    await send('pending@acme.com');
    expect(find.textContaining('already has a pending invitation (expires in 3 days)'), findsOneWidget);
    expect(sent, isEmpty, reason: 'nothing sent while the form is wrong');

    // Billing refuses: the dialog stays open and says why.
    await send('blocked@acme.com');
    expect(find.text('Invitation not sent'), findsOneWidget);
    expect(find.textContaining('not allowed to invite'), findsOneWidget);
    expect(find.text('Invite to organization'), findsOneWidget);

    // Typing clears the error; a good address goes out with the chosen lifetime.
    await t.enterText(email, 'new@acme.com');
    await t.pump();
    expect(find.text('Invitation not sent'), findsNothing);
    await t.tap(find.text('7 days'));
    await t.pumpAndSettle();
    await t.tap(find.text('30 days').last);
    await t.pumpAndSettle();
    await send('new@acme.com');
    expect(sent.single, containsPair('email', 'new@acme.com'));
    expect(sent.single, containsPair('expiresInDays', 30));
    expect(find.text('Invite to organization'), findsNothing, reason: 'closed after sending');
  });
}
