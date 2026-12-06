import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:idr_target/idr_target.dart';
import 'package:path/path.dart' as p;

import 'target_env.dart';

/// Billing org this machine is bound to (Enterprise / Provider); null = personal.
typedef TargetOrg = ({String slug, String name, String role});

/// A customer tenant a Service Provider runs Targets for (local to this machine).
typedef Tenant = ({String id, String name, String? org});

/// Outcome of a setup step: done, or the user must pay first.
enum SetupResult { done, needsBilling }

/// Org `owner` / `admin` can buy and register hosts; `member` cannot.
bool canBill(String role) => role == 'owner' || role == 'admin';

/// A zone the user may register a Target into (from billing `my-zones`).
typedef ZoneChoice = ({String zone, String role, bool signs, bool staleKey});

/// [TargetController.registrationScope]: `root` = the org root is allowed.
typedef RegisterScope = ({String? entityId, bool root, List<ZoneChoice> zones});

/// User-facing text for anything the SDK, billing or the OS can throw.
String describeError(Object e) {
  if (e is IdrTargetException) return e.message;
  if (e is CustomDomainException) return e.message;
  if (e is StateError) return e.message;
  if (e is ArgumentError) return '${e.message}';
  if (e is CaBackupException) return caBackupMessage(e);
  return '$e';
}

/// Thin presentation-side orchestration over [IdrTarget].
///
/// All business operations (auth, registration, enrollment, CA, billing,
/// services, domains, agent) are SDK calls. This class only sequences them the
/// way the tested `idr` CLI does (`personal|enterprise|provider setup`,
/// `register`, `approve`, `domain`, `start`), keeps the few settings the CLI
/// keeps outside the SDK (bound org, provider tenants) and exposes busy/error
/// state to widgets.
class TargetController extends ChangeNotifier {
  TargetController({IdrTarget? target, SessionStore? store})
    : store = store ?? SessionStore(),
      _sharedStore = store == null,
      _injected = target {
    this.target =
        _injected ?? IdrTarget(config: buildConfig(), store: this.store);
  }

  /// One profile's Target (ADR-0020): its own store and its own agent,
  /// shared with `idr --profile`.
  TargetController.forProfile(
    TargetProfiles this.profiles,
    TargetProfile this.profile,
  ) : store = SessionStore.forProfileDir(profile.dir),
      _sharedStore = true,
      _injected = null {
    target = profiles!.open(profile!, buildConfig(), store: store);
  }

  /// Set in profile mode.
  TargetProfiles? profiles;
  TargetProfile? profile;

  File get _storeFile => profile == null
      ? targetStoreFile
      : File(p.join(profile!.dir, 'secure', 'auth.json'));

  final SessionStore store;

  /// [store] is the machine's Target store, shared with `idr`.
  final bool _sharedStore;
  final IdrTarget? _injected;
  late final IdrTarget target;
  StreamSubscription<TargetState>? _sub;
  StreamSubscription<FileSystemEvent>? _storeWatch;
  Timer? _storeChanged;
  Timer? _agentPoll;

  static const _orgKey = 'idrt.org';
  static const _providerKey = 'idrt.provider';
  static const _setupKey = 'idrg.setup';

  bool booted = false;
  String? busyLabel;
  String? error;

  /// SDK code of [error], when it came from the SDK (picks the banner action).
  IdrTargetErrorCode? errorCode;
  TargetOrg? org;
  IdrLoginOptions? loginOptions;
  String? loginOptionsError;
  List<Tenant> tenants = const [];
  String? machineTenant;
  bool _adminCaReady = false;

  /// This admin machine holds its root CA (or setup is past that point).
  bool get adminCaReady => _adminCaReady;

  /// A target-agent this app did not start (`idr start`) is serving.
  bool agentElsewhere = false;

  bool get busy => busyLabel != null;
  TargetState get state => target.state;
  IdrAuthSession? get session => target.session;
  IdrTargetRegistration? get registration => target.registration;
  TargetUserState get user => target.userState;
  IdrBusinessPlan? get plan => IdrBusinessPlan.fromPlanCode(user.planCode);
  bool get isAdminMachine => user.accountPath == 'rootAdmin';

  /// Enterprise member who is admin of a zone: home without a host.
  bool get isZoneAdmin => user.accountPath == 'zoneAdmin';

  /// Zone admin: the zones billing gives a role in, and the zone keys still
  /// waiting for the root admin's signature (null = not checked yet).
  List<ZoneChoice> myZoneRoles = const [];
  Set<String>? zoneKeysPending;

  /// Root CA admin machine: issues zone certificates ([addZone]).
  bool get canIssueZones => isAdminMachine && user.enterpriseCaRole == 'root';
  bool get covered => user.hasActivePlan;

  /// Covered by a free trial, not a paid plan: billing actions buy the plan.
  DateTime? get trialEndsAt => covered ? target.trialEndsAt : null;
  DateTime? get renewsAt => covered ? target.renewsAt : null;
  DateTime? get trialEndedAt => covered ? null : target.trialEndedAt;
  bool get awaitingApproval => state.enrollment.awaitingAdmin;
  bool get agentRunning =>
      state.agent == AgentRuntimeStatus.running ||
      state.agent == AgentRuntimeStatus.reconnecting ||
      agentElsewhere;

  /// This app started the agent, so quitting it stops serving.
  bool get ownsAgent => state.agent != AgentRuntimeStatus.stopped;

  /// Setup is complete when the paid plan is active and, for admin machines,
  /// the local CA exists. Checked before registration, which needs the CA.
  bool get setupPending =>
      covered && ((isAdminMachine && !_adminCaReady) || showBackupStep);

  // --- Lifecycle -------------------------------------------------------------

  Future<void> boot() async {
    if (booted) return;
    _sub = target.stateStream.listen((_) => notifyListeners());
    try {
      if (_sharedStore) {
        _watchSharedStore();
        _agentPoll = Timer.periodic(
          const Duration(seconds: 5),
          (_) => _checkAgentElsewhere(),
        );
      }
      await target.start(launchAgent: false, refreshAttached: true);
      await _loadLocal();
      if (session == null) await loadLoginOptions();
      await checkZoneAdmin();
    } catch (e) {
      _fail(e);
    }
    booted = true;
    notifyListeners();
    if (_sharedStore) await _checkAgentElsewhere();
  }

  /// `idr start` runs its own agent; show it as serving here.
  Future<void> _checkAgentElsewhere() async {
    if (profile != null) {
      // The same profile's agent, started by `idr`: attach and show it.
      if (state.agent == AgentRuntimeStatus.stopped && !busy) {
        await target.attachAgent();
      }
      return;
    }
    final now = registration != null && await target.agentRunningElsewhere();
    if (now == agentElsewhere) return;
    agentElsewhere = now;
    notifyListeners();
  }

  /// `idr login` / `logout` / `register` change the shared store under us:
  /// reload when the account or registration there differs from ours.
  void _watchSharedStore() {
    final dir = _storeFile.parent..createSync(recursive: true);
    _storeWatch = dir.watch().listen((e) {
      if (p.basename(e.path) != p.basename(_storeFile.path)) return;
      _storeChanged?.cancel();
      _storeChanged = Timer(
        const Duration(milliseconds: 300),
        _reloadIfChanged,
      );
    });
  }

  Future<void> _reloadIfChanged() async {
    // Our own writes happen inside run(); a running agent keeps what it started with.
    if (busy || target.status == IdrTargetStatus.running) return;
    final s = await store.loadSession();
    final reg = await store.readJson('registration');
    if (s?.email == session?.email && (reg != null) == (registration != null)) {
      return;
    }
    try {
      await target.start(launchAgent: false, refreshAttached: true);
      await _loadLocal();
      if (session == null) await loadLoginOptions();
    } catch (e) {
      _fail(e);
    }
    notifyListeners();
  }

  Future<void> _loadLocal() async {
    final o = await store.readJson(_orgKey);
    org = o == null
        ? null
        : (
            slug: o['slug'] as String,
            name: o['name'] as String? ?? '',
            role: o['role'] as String? ?? 'member',
          );
    final p = await store.readJson(_providerKey);
    tenants = [
      for (final t in (p?['tenants'] as List? ?? const []).cast<Map>())
        (
          id: t['id'] as String,
          name: t['name'] as String,
          org: t['org'] as String?,
        ),
    ];
    machineTenant = p?['machineTenant'] as String?;
    _adminCaReady = (await store.readJson(_setupKey))?['adminCa'] == true;
    if (session != null) unawaited(checkCaState());
  }

  /// Runs [body] once at a time; any failure lands in [error].
  Future<T?> run<T>(String label, Future<T> Function() body) async {
    if (busy) return null;
    busyLabel = label;
    error = null;
    errorCode = null;
    notifyListeners();
    try {
      return await body();
    } catch (e) {
      _fail(e);
      return null;
    } finally {
      busyLabel = null;
      notifyListeners();
    }
  }

  /// Rebuild listeners after a change made through [target] directly.
  void refresh() => notifyListeners();

  void _fail(Object e) {
    error = describeError(e);
    errorCode = e is IdrTargetException ? e.code : null;
  }

  void clearError() {
    error = null;
    errorCode = null;
    notifyListeners();
  }

  /// Completes when [dispose] has released the agent (a switch waits for it).
  Future<void> closed = Future<void>.value();

  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    unawaited(_sub?.cancel());
    unawaited(_storeWatch?.cancel());
    _storeChanged?.cancel();
    _agentPoll?.cancel();
    closed = target.dispose();
    super.dispose();
  }

  // --- Sign-in ---------------------------------------------------------------

  Future<void> loadLoginOptions({bool force = false}) async {
    try {
      loginOptions = await target.fetchLoginOptions(force: force);
      loginOptionsError = null;
    } catch (e) {
      loginOptionsError = describeError(e);
    }
    notifyListeners();
  }

  Future<void> signIn() => run('Waiting for sign-in in your browser', () async {
    await target.signIn(launchAgent: false);
    if (session == null) {
      throw StateError(
        'Sign-in failed: ${target.attention?.message ?? 'unknown error'}',
      );
    }
    await _loadLocal();
  });

  Future<void> signOut() => run('Signing out', () async {
    await target.signOut();
    await store.deleteSecret(_orgKey);
    await store.deleteSecret(_providerKey);
    await store.deleteSecret(_setupKey);
    org = null;
    tenants = const [];
    machineTenant = null;
    _adminCaReady = false;
    await loadLoginOptions(force: true);
  });

  // --- Mode setup (idr personal|enterprise|provider setup) --------------------

  Future<void> _saveOrg(TargetOrg o) async {
    org = o;
    await store.writeJson(_orgKey, {
      'slug': o.slug,
      'name': o.name,
      'role': o.role,
    });
  }

  Future<void> _clearOrg() async {
    org = null;
    await store.deleteSecret(_orgKey);
  }

  /// Paid plan of a different mode blocks this one (one subscription per org).
  void _requireNoOtherPlan(IdrBusinessPlan want, String who) {
    final paid = user.hasActivePlan ? plan : null;
    if (paid != null && paid != want) {
      throw StateError(
        '$who has an active ${paid.title} subscription, not ${want.title}.',
      );
    }
  }

  /// Forget the chosen mode (only before this machine is registered).
  Future<void> changeMode() => run('Resetting mode', () async {
    if (registration != null) {
      throw StateError(
        'This machine is already registered. Sign out to start over.',
      );
    }
    if (org != null) {
      await target.bindOrganization('me');
      await _clearOrg();
    }
    await target.saveUserState(
      user.copyWith(
        clearPlan: true,
        clearAccountPath: true,
        clearCaRole: true,
        clearEntityRole: true,
        enterpriseEntityConfirmed: false,
        adminAlsoTarget: false,
      ),
    );
    await target.hydrateSubscription();
  });

  Future<SetupResult> _afterPlanChosen() async {
    await target.hydrateSubscription();
    if (!covered) return SetupResult.needsBilling;
    await finishSetup();
    return SetupResult.done;
  }

  /// Personal: the first machine for this email is the admin.
  Future<void> setupPersonal() => run('Setting up Personal', () async {
    if (org != null) {
      await target.bindOrganization('me');
      await _clearOrg();
    }
    _requireNoOtherPlan(IdrBusinessPlan.personal, 'Your account');
    await target.savePlanSelection(planCode: IdrBusinessPlan.personal.planCode);
    if (user.accountPath == null) {
      final roles = await target.resolveRoleAvailability(
        IdrBusinessPlan.personal,
      );
      final admin = roles.adminPathEnabled;
      await target.saveAccountPath(admin ? 'rootAdmin' : 'joinTarget');
      await target.saveEnterpriseUiFlags(
        entityRole: admin ? 'adminCa' : 'enrollTarget',
      );
    }
    await _afterPlanChosen();
  });

  /// Whether the org has no admin machine yet (decides the default role).
  Future<bool?> orgHasAdminMachine() async {
    try {
      return await target.entityRootExists();
    } catch (_) {
      return null;
    }
  }

  /// Enterprise: bind the billing org, pick admin or Target role.
  /// [admin] null = decide like the CLI (first machine of the org's owner
  /// becomes admin, otherwise Target).
  Future<void> setupEnterprise({
    required String slug,
    bool? admin,
    String? brand,
  }) => run('Setting up Enterprise', () async {
    final problem = orgSlugProblem(slug);
    if (problem != null) throw StateError(problem);
    final bound = await _bindOrg(slug);
    if (!canBill(bound.role)) return _setupInZone(bound);
    _requireNoOtherPlan(IdrBusinessPlan.enterprise, bound.name);
    await target.savePlanSelection(
      planCode: IdrBusinessPlan.enterprise.planCode,
    );
    if (user.accountPath == null) {
      final isAdmin =
          admin ??
          (bound.role == 'owner' && await orgHasAdminMachine() == false);
      await target.saveAccountPath(isAdmin ? 'rootAdmin' : 'joinTarget');
      await target.saveEnterpriseUiFlags(
        entityRole: isAdmin ? 'adminCa' : 'enrollTarget',
      );
    } else if (admin == true && !isAdminMachine) {
      await _promoteToAdmin(bound);
    }
    final b = brand?.trim();
    await target.enterpriseOrg.setBrandName(
      b != null && b.isNotEmpty
          ? b
          : target.enterpriseOrg.brandName ?? bound.name,
    );
    await _afterPlanChosen();
  });

  /// Zone-only org members (role `member`), like `idr enterprise setup`:
  /// billing lists the zones they hold a role in. Without one there is
  /// nothing to register into yet, so the session goes back to personal.
  Future<void> _setupInZone(TargetOrg bound) async {
    final scope = await registrationScope();
    if (scope.zones.isEmpty || scope.entityId == null) {
      await target.bindOrganization('me');
      await _clearOrg();
      throw StateError(
        'You are a ${bound.role} of ${bound.name} with no zone yet. Ask the '
        'organization owner or a zone admin to add you to a zone, then try again.',
      );
    }
    await target.savePlanSelection(planCode: IdrBusinessPlan.enterprise.planCode);
    final zoneAdmin = scope.zones.any((z) => z.role == 'admin');
    if (user.accountPath == null || (zoneAdmin && !isZoneAdmin)) {
      await target.saveAccountPath(zoneAdmin ? 'zoneAdmin' : 'joinTarget');
    }
    await target.saveEnterpriseUiFlags(entityRole: 'enrollTarget', entityConfirmed: true);
    await _requestZoneKeys(scope);
    await _afterPlanChosen();
  }

  /// Zone admins (and members allowed to approve) sign with their own zone
  /// key; the root admin signs that key once. Best effort, as in the CLI.
  Future<void> _requestZoneKeys(RegisterScope scope) async {
    myZoneRoles = scope.zones;
    for (final z in scope.zones.where((z) => z.signs)) {
      try {
        await target.requestZoneKey(
          zone: z.zone,
          entityId: scope.entityId!,
          renew: z.staleKey,
        );
      } catch (_) {}
    }
    await refreshZoneKeys();
  }

  /// A member set up before zone admins had their own home (or made admin
  /// since): switch to it, and renew zone keys billing calls stale (the zone
  /// was revoked and issued again). Members with no admin zone stay as they
  /// are. Never raises.
  Future<void> checkZoneAdmin() async {
    if (plan != IdrBusinessPlan.enterprise || session == null) return;
    if (isAdminMachine || (org != null && canBill(org!.role))) return;
    if (user.accountPath != 'joinTarget' && !isZoneAdmin) return;
    final scope = await registrationScope();
    if (!scope.zones.any((z) => z.role == 'admin') || scope.entityId == null) {
      return;
    }
    if (!isZoneAdmin) {
      await target.saveAccountPath('zoneAdmin');
      await target.saveEnterpriseUiFlags(entityConfirmed: true);
    }
    await _requestZoneKeys(scope);
  }

  /// Fetch zone keys the root admin has signed since; the rest stay pending.
  /// Never raises (called from timers).
  Future<void> refreshZoneKeys() async {
    final pending = <String>{};
    final rejected = <String>[];
    try {
      for (final z in await target.zoneKeyRequests()) {
        switch (await target.pullZoneKey(z)) {
          case 'pending':
            pending.add(z);
          case 'rejected':
            rejected.add(z);
        }
      }
    } catch (_) {
      return; // Offline: keep the last known state.
    }
    final changed = zoneKeysPending == null ||
        zoneKeysPending!.length != pending.length ||
        !zoneKeysPending!.containsAll(pending);
    zoneKeysPending = pending;
    if (rejected.isNotEmpty) {
      error = 'The root admin rejected the zone key for ${rejected.join(', ')}. '
          'Ask them, then sign in again to request it.';
      errorCode = null;
    }
    if (changed) await checkCaState();
    if (!_disposed) notifyListeners();
  }

  /// Where this machine may register as an Enterprise Target. The root admin
  /// machine: the org root only. Everyone else: the zones billing says they
  /// hold a role in, plus the root for org owners and admins. Billing checks
  /// the same on enroll; this only decides what the UI offers.
  Future<RegisterScope> registrationScope() async {
    if (isAdminMachine) return (entityId: null, root: true, zones: const <ZoneChoice>[]);
    final root = org != null && canBill(org!.role);
    try {
      final j = await target.myZones();
      return (
        entityId: j['entityId'] as String?,
        root: root,
        zones: [
          for (final z in (j['zones'] as List? ?? const []).cast<Map>())
            if (z['exists'] != false && z['role'] is String)
              (
                zone: z['zone'] as String,
                role: z['role'] as String,
                // A parent zone's key already signs here (inherited admin).
                signs: z['inherited'] != true &&
                    (z['role'] == 'admin' || z['membersApprove'] == true),
                // The zone was revoked and issued again: the key held for
                // it no longer counts.
                staleKey: (z['key'] as Map?)?['status'] == 'stale',
              ),
        ],
      );
    } catch (_) {
      // Org without Machine AuthN yet, or billing unreachable: no zones.
      return (entityId: null, root: root, zones: const <ZoneChoice>[]);
    }
  }

  Future<TargetOrg> _bindOrg(String slug) async {
    try {
      final o = await target.bindOrganization(slug.trim());
      await _saveOrg(o);
      return o;
    } on IdrTargetException catch (e) {
      if (!e.message.contains('Organization not found')) rethrow;
      throw StateError(
        'No organization has the slug "${slug.trim()}". Create it in the '
        'billing portal or check the slug there.',
      );
    }
  }

  /// A Target whose org has no admin machine can never be approved: make it
  /// the admin instead of starting over (same rule as the CLI).
  Future<void> _promoteToAdmin(TargetOrg o) async {
    final me = target.entityId!;
    final entity = registration?.entityId.trim().toLowerCase() ?? me;
    if (entity != me) {
      throw StateError(
        'This machine joined $entity; that account\'s admin machine approves it.',
      );
    }
    if (await target.entityRootExists(entity)) {
      throw StateError(
        '${o.name} already has an admin machine. Approve this machine there.',
      );
    }
    await target.saveAccountPath('rootAdmin');
    await target.saveEnterpriseUiFlags(entityRole: 'adminCa');
  }

  /// Service Provider: bind the provider org. Provider machines are Targets.
  Future<void> setupProvider(String slug) =>
      run('Setting up Provider', () async {
        final problem = orgSlugProblem(slug);
        if (problem != null) throw StateError(problem);
        final bound = await _bindBilling(slug, fallback: 'me');
        _requireNoOtherPlan(IdrBusinessPlan.serviceProvider, bound.name);
        await target.savePlanSelection(
          planCode: IdrBusinessPlan.serviceProvider.planCode,
        );
        await _saveOrg(bound);
        if (user.accountPath == null) {
          await target.saveAccountPath('joinTarget');
          await target.saveEnterpriseUiFlags(entityRole: 'enrollTarget');
        }
        await _saveProvider();
        await _afterPlanChosen();
      });

  /// Bind to [slug] and require owner/admin there; on failure bind back.
  Future<TargetOrg> _bindBilling(
    String slug, {
    required String fallback,
  }) async {
    final bound = await target.bindOrganization(slug.trim());
    if (!canBill(bound.role)) {
      await target.bindOrganization(fallback);
      throw StateError(
        'You are a ${bound.role} of ${bound.name}; a provider needs owner or '
        'admin there to buy seats and register Targets.',
      );
    }
    return bound;
  }

  /// Create a new Enterprise or Service Provider entity (a billing
  /// organization this user owns), then set it up exactly like joining it.
  Future<void> createEntity(
    IdrBusinessPlan plan, {
    required String name,
    required String slug,
  }) async {
    final problem = name.trim().isEmpty
        ? 'Enter a name.'
        : orgSlugProblem(slug);
    if (problem != null) {
      error = problem;
      errorCode = null;
      notifyListeners();
      return;
    }
    final created = await run(
      'Creating ${name.trim()}',
      () => target.createOrganization(name: name, slug: slug),
    );
    if (created == null) return;
    if (plan == IdrBusinessPlan.serviceProvider) {
      await setupProvider(created);
    } else {
      await setupEnterprise(slug: created, brand: name);
    }
  }

  /// A slug suggested from a name: what billing would store for it
  /// (lowercase, spaces to hyphens), without characters addresses can't use.
  static String slugFromName(String name) => name
      .trim()
      .toLowerCase()
      .replaceAll(RegExp(r'\s+'), '-')
      .replaceAll(RegExp(r'[^a-z0-9.-]'), '')
      .replaceAll(RegExp(r'-{2,}'), '-')
      .replaceAll(RegExp(r'^[-.]+|[-.]+$'), '');

  /// Billing slugs are names, domains or emails, never blank or spaced.
  static String? orgSlugProblem(String slug) {
    final s = slug.trim();
    if (s.isEmpty) {
      return 'Enter the organization slug from the billing portal.';
    }
    if (RegExp(r'\s').hasMatch(s)) {
      return 'An organization slug has no spaces (e.g. acme or acme.com); '
          'copy it from the billing portal.';
    }
    if (s == 'me' || s == 'personal') {
      return 'That is your personal account: choose Personal instead.';
    }
    return null;
  }

  /// After billing passes: the CLI finishes setup by creating the admin CA.
  Future<void> finishSetup({bool generateCa = false}) async {
    final p = plan;
    if (p == null || !covered || user.accountPath == null) return;
    if (p == IdrBusinessPlan.enterprise) {
      await target.saveEnterpriseUiFlags(
        entityConfirmed: true,
        caRole: isAdminMachine ? 'root' : null,
      );
    }
    if (isAdminMachine && !_adminCaReady) {
      // The root key is made only from the Generate Root Key page, after the
      // user has seen the backup warning, and never when the account already
      // has a root on another machine (that one is restored instead).
      if (await target.holdsRootCa()) {
        await _adminCaDone(); // made earlier, e.g. by `idr`
      } else if (!generateCa) {
        await checkCaState();
        return;
      }
      if (!_adminCaReady) {
        await target.ensureAdminCa(
          package: p == IdrBusinessPlan.enterprise ? 'enterprise' : null,
        );
      }
      if (!await target.holdsRootCa()) {
        // The server already had a root: kickstart stored nothing here.
        caRecovery = true;
        notifyListeners();
        return;
      }
      if (!_adminCaReady) {
        await _adminCaDone();
        showBackupStep = true;
      }
    }
    await target.markOnboardingDone();
    await checkCaState();
  }

  Future<void> _adminCaDone() async {
    _adminCaReady = true;
    await store.writeJson(_setupKey, {'adminCa': true});
  }

  // --- CA backup and recovery (ADR-0021) --------------------------------------

  /// The account has a root CA elsewhere and none here: offer import.
  bool caRecovery = false;

  /// A CA key on this machine was never exported.
  bool caBackupDue = false;

  /// This machine holds a root or zone CA key.
  bool holdsCa = false;

  /// Last export of a CA key here, or null (never).
  DateTime? caLastBackupAt;

  /// Right after generating the root key: show the export step once.
  bool showBackupStep = false;

  Future<void> checkCaState() async {
    try {
      holdsCa = await target.holdsCa();
      caBackupDue = await target.needsCaBackup();
      caLastBackupAt = await target.lastCaBackupAt();
      caRecovery =
          isAdminMachine && !_adminCaReady && await target.needsCaRecovery();
    } catch (_) {
      // Offline: keep the last known state.
    }
    // Runs unawaited from boot: the controller may be gone (profile switch).
    if (!_disposed) notifyListeners();
  }

  Future<void> generateRootKey() =>
      run('Generating root key', () => finishSetup(generateCa: true));

  /// Write an encrypted backup. Returns true when written.
  Future<bool> exportCaBackup(String path, String password) async =>
      await run('Encrypting backup', () async {
        await target.exportCaBackup(path: path, password: password);
        showBackupStep = false;
        await checkCaState();
        return true;
      }) ??
      false;

  /// Plaintext header of a backup file, or null with [error] set.
  Future<CaBackupHeader?> inspectCaBackup(String path) =>
      run('Reading backup', () => target.inspectCaBackup(path));

  /// Validate and restore a backup. A restored root finishes admin setup.
  Future<bool> restoreCaBackup(String path, String password) async =>
      await run('Verifying and restoring backup', () async {
        final h = await target.restoreCaBackup(path: path, password: password);
        if (h.hasRoot) {
          await _adminCaDone();
          caRecovery = false;
          await target.markOnboardingDone();
        }
        await checkCaState();
        return true;
      }) ??
      false;

  void skipBackupStep() {
    showBackupStep = false;
    notifyListeners();
  }

  /// No backup of the root: use this machine as a Target that the admin
  /// machine approves, instead of the admin.
  Future<void> continueAsTarget() => run('Switching to Target', () async {
    await target.saveAccountPath('joinTarget');
    await target.saveEnterpriseUiFlags(entityRole: 'enrollTarget');
    caRecovery = false;
    await finishSetup();
  });

  /// Gate hook: resume setup after the app restarted mid-way or billing passed.
  Future<void> resumeSetup() => run('Finishing setup', finishSetup);

  // --- Billing -----------------------------------------------------------------

  ({String subscribe, String manage, String trial}) get portalPaths => (
    subscribe: '/shop/${plan?.planCode ?? IdrBusinessPlan.personal.planCode}',
    manage: '/subscriptions',
    // Free trial (no card): billing decides eligibility; owners start it there.
    trial:
        '/trial?product=IDR&plan=${plan?.planCode ?? IdrBusinessPlan.personal.planCode}',
  );

  /// Opens the portal (already signed in when possible). Returns the plain URL
  /// shown to the user when no browser could be opened.
  Future<String?> openPortal(String path, {String? orgSlug}) async {
    if (portalBaseUrl.isEmpty) {
      throw StateError(
        'Set IDR_BILLING_PORTAL_URL to the billing portal origin.',
      );
    }
    final url = await target.billingPortalUrl(
      portalBaseUrl: portalBaseUrl,
      redirectPath: path,
      orgSlug: orgSlug ?? org?.slug,
    );
    final opened = await LoopbackAuthSessionLauncher.openSystemBrowser(url);
    return opened ? null : '$portalBaseUrl$path';
  }

  /// Start the free trial here (no browser); setup continues when it covers.
  Future<void> startTrial() => run('Starting your free trial', () async {
    await target.startTrial(plan?.planCode ?? IdrBusinessPlan.personal.planCode);
    if (covered) await finishSetup();
  });

  Future<void> refreshSubscription() => run('Checking subscription', () async {
    await target.hydrateSubscription();
    if (covered) await finishSetup();
  });

  // --- Register this machine (idr <mode> register) ----------------------------

  static String? hostProblem(String label) {
    final host = label.trim().toLowerCase();
    if (EnterpriseFqhn.isValidHostLabel(host)) return null;
    final fixed = host
        .replaceAll(RegExp(r'[^a-z0-9-]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    return 'Use lowercase letters, digits and -.'
        '${fixed.isEmpty ? '' : ' Try "$fixed".'}';
  }

  /// Whether the host label is free. Null on an invalid label.
  Future<({bool available, String fqhn})?> checkHost(
    String label, {
    String? zone,
    String? entityId,
  }) async {
    if (hostProblem(label) != null) return null;
    try {
      final r = await target.isHostAvailable(
        hostLabel: label.trim().toLowerCase(),
        zone: zone,
        entityId: entityId,
      );
      return (available: r.available, fqhn: r.verifiedFqhn);
    } catch (_) {
      return null;
    }
  }

  /// Register this machine as a Target, then approve it here when this machine
  /// can (admin machines): same sequence as the CLI's `registerThisMachine`.
  Future<void> registerMachine(
    String label, {
    String? zone,
    String? entityId,
    String? tenantId,
  }) => run('Registering this machine', () async {
    final problem = hostProblem(label);
    if (problem != null) throw StateError('Invalid host name. $problem');
    if (registration != null) return;
    final host = label.trim().toLowerCase();
    if (plan == IdrBusinessPlan.enterprise) {
      // The org and zone come from the user's role, never from free input.
      final scope = await registrationScope();
      final allowed = zone == null
          ? scope.root
          : scope.zones.any((z) => z.zone == zone);
      if (!allowed) {
        throw StateError(
          zone == null
              ? 'Only organization owners and admins register Targets at the organization root. Pick one of your zones.'
              : 'You have no role in zone $zone.',
        );
      }
      entityId = scope.entityId;
    }
    final Tenant? tenant = tenantId == null
        ? null
        : tenants.firstWhere((t) => t.id == tenantId);
    if (tenant != null) await _bindTenantBilling(tenant);
    final check = await target.isHostAvailable(
      hostLabel: host,
      entityId: entityId,
      zone: zone,
    );
    if (!check.available) {
      throw StateError(
        '${dnsFqhn(check.verifiedFqhn)} is taken. Pick another host name.',
      );
    }
    try {
      await target.registerHost(
        label: host,
        joinEntityId: entityId,
        zone: zone,
      );
    } on IdrTargetException catch (e) {
      if (tenant != null && e.code == IdrTargetErrorCode.quotaExceeded) {
        throw StateError(
          '${org?.name ?? 'The billing org'} has no free Target seat. Add a '
          'seat in the billing portal, then try again.',
        );
      }
      rethrow;
    }
    if (isAdminMachine) {
      await target.saveEnterpriseUiFlags(adminAlsoTarget: true);
    }
    if (plan == IdrBusinessPlan.enterprise) {
      await target.addEnterpriseDevice(
        label: host,
        zonePath: zone == null ? const [] : EnterpriseFqhn.parseZonePath(zone),
      );
    }
    if (tenant != null) {
      machineTenant = tenant.id;
      await _saveProvider();
    }
    if (await isApprover()) await approveSelfIfPending(zone: zone);
  });

  Future<void> _bindTenantBilling(Tenant t) async {
    final slug = t.org ?? org!.slug;
    if (org?.slug != slug) {
      final fallback = org?.slug ?? 'me';
      final bound = await _bindBilling(slug, fallback: fallback);
      await _saveOrg(bound);
    }
    _requireNoOtherPlan(IdrBusinessPlan.serviceProvider, org!.name);
    if (!covered) {
      throw StateError(
        'No active Service Provider subscription for ${org!.name}. Open '
        'Billing to add a Target seat.',
      );
    }
  }

  // --- Approvals (idr <mode> pending|approve|reject) --------------------------

  /// Admin machines, or a machine holding a zone key, review enrollments.
  Future<bool> isApprover() async {
    if (plan == IdrBusinessPlan.serviceProvider) return true;
    return isAdminMachine || (await target.zoneAuthorities()).isNotEmpty;
  }

  String get approverEntity =>
      (registration?.entityId ?? target.entityId!).trim().toLowerCase();

  Future<List<EnrollmentRequest>> pendingRequests() async => [
    for (final r in await target.listPendingEnrollments(approverEntity))
      if (r.isPending) r,
  ];

  Future<Set<String>> zoneKeysHere() async => {
    for (final z in await target.zoneAuthorities()) z.zone,
  };

  /// Admin machine: approve this machine's own pending Target registration.
  Future<bool> approveSelfIfPending({String? zone}) async {
    final reg = registration;
    if (reg == null || !awaitingApproval) return false;
    final mine =
        (await target.listPendingEnrollments(reg.entityId.trim().toLowerCase()))
            .where(
              (r) =>
                  r.isPending &&
                  ((reg.machineSki != null && r.subjectSki == reg.machineSki) ||
                      r.verifiedFqhn == reg.verifiedFqhn),
            );
    if (mine.isEmpty) return false;
    await target.approveEnrollment(enrollId: mine.first.id, zone: zone);
    return true;
  }

  /// A zone key held here signs its zone and the zones below it; the SDK
  /// picks it (or the root, for the owner) and refuses when it holds none.
  Future<void> approve(
    EnrollmentRequest r, {
    String? zone,
    SourceTargetAccess? access,
  }) =>
      run('Approving ${r.hostLabel}', () async {
        await target.approveEnrollment(
          enrollId: r.id,
          zone: zone,
          access: access,
        );
      });

  Future<void> reject(EnrollmentRequest r) =>
      run('Rejecting ${r.hostLabel}', () => target.rejectEnrollment(r.id));

  /// Target waiting for its admin: poll the enroll-pull once.
  Future<String?> refreshEnrollment() => run('Checking approval', () async {
    final status = await target.refreshEnrollmentPull();
    if (status == 'rejected') {
      await target.clearPendingTargetEnrollment();
      throw StateError('The admin rejected this machine. Register again.');
    }
    return status;
  });

  /// Silent poll while this Target waits for its admin; starts serving once
  /// approved. Never raises (called from a timer).
  Future<void> pollEnrollment() async {
    if (busy || !awaitingApproval) return;
    try {
      final status = await target.refreshEnrollmentPull();
      if (status == 'approved') {
        await startServing();
      } else if (status == 'rejected') {
        await target.clearPendingTargetEnrollment();
        error = 'The admin rejected this machine. Register it again.';
        errorCode = null;
        notifyListeners();
      }
    } catch (_) {
      // Offline or admin not reachable yet: try again on the next tick.
    }
  }

  // --- Agent (idr start) -------------------------------------------------------

  Future<void> startServing() => run('Starting the Target agent', _start);

  /// Stop + start in one busy step, so the agent re-reads its custom domains
  /// and requests their certificates.
  Future<void> restartForCertificates() =>
      run('Restarting the agent to request the certificate', () async {
        await target.stop();
        await _start();
      });

  Future<void> _start() async {
    await target.hydrateSubscription();
    if (!covered) return;
    await target.start();
    final s = target.status;
    if (s != IdrTargetStatus.running && s != IdrTargetStatus.starting) {
      final a = target.attention;
      throw StateError(
        'The Target agent did not start (${s.name})'
        '${a == null ? '' : ': ${a.message}'}',
      );
    }
  }

  Future<void> stopServing() => run('Stopping the Target agent', target.stop);

  // --- Services (idr services) -----------------------------------------------

  /// Null on success, else the validation message.
  Future<String?> addService({
    required String name,
    required String type,
    required String endpoint,
    required bool requireTls,
  }) async {
    final err = await target.addServiceFromForm(
      name: name,
      type: type,
      endpoint: endpoint,
      credentialMode: 'source',
      requireTls: requireTls,
    );
    notifyListeners();
    return err;
  }

  Future<void> removeService(String name) =>
      run('Removing $name', () => target.removeService(name));

  Future<void> toggleService(String name) =>
      run('Updating $name', () => target.toggleService(name));

  /// Browser access for [name]: [host] and [path] null = off. Null on success, else why not.
  Future<String?> setServiceWeb(
    String name, {
    String? path,
    String? host,
    bool root = false,
    String access = 'private',
  }) async {
    final err = await target.setServiceWeb(
      name,
      path: path,
      host: host,
      root: root,
      access: access,
    );
    notifyListeners();
    return err;
  }

  // --- Custom domains (idr provider domain) ------------------------------------

  Future<List<CustomDomain>?> domains() async {
    // Domains belong to a registered Target: nothing to load (or fail) yet.
    if (registration == null) return const [];
    try {
      return await target.customDomains();
    } catch (e) {
      _fail(e);
      notifyListeners();
      return null;
    }
  }

  // --- Provider tenants (local to this machine) ---------------------------------

  Future<void> _saveProvider() => store.writeJson(_providerKey, {
    'org': org?.slug,
    'orgName': org?.name,
    'tenants': [
      for (final t in tenants) {'id': t.id, 'name': t.name, 'org': t.org},
    ],
    'machineTenant': machineTenant,
  });

  Future<void> addTenant(String id, {String? name, String? billingOrg}) => run(
    'Adding tenant',
    () async {
      final tid = id.trim().toLowerCase();
      if (!EnterpriseFqhn.isValidZoneLabel(tid)) {
        throw StateError('Tenant id must be lowercase letters, digits and -.');
      }
      if (tenants.any((t) => t.id == tid)) {
        throw StateError('Tenant $tid already exists.');
      }
      final bo = billingOrg?.trim();
      String? tenantOrg;
      if (bo != null && bo.isNotEmpty && bo != org?.slug) {
        // Verify the provider can bill there, then restore this machine's org.
        final current = org?.slug ?? 'me';
        final bound = await _bindBilling(bo, fallback: current);
        await target.bindOrganization(current);
        tenantOrg = bound.slug;
      }
      final n = name?.trim();
      tenants = [
        ...tenants,
        (id: tid, name: n == null || n.isEmpty ? tid : n, org: tenantOrg),
      ];
      await _saveProvider();
    },
  );

  Future<void> removeTenant(String id) => run('Removing tenant', () async {
    if (id == machineTenant && registration != null) {
      throw StateError('This machine serves that tenant. Sign out first.');
    }
    tenants = [...tenants.where((t) => t.id != id)];
    await _saveProvider();
  });

  // --- Enterprise org (zones, policy, revoke, members) --------------------------

  Future<void> addZone(
    String pathRaw,
    String name,
  ) => run('Issuing zone certificate', () async {
    if (!canIssueZones) {
      throw StateError(
        'Only the root CA admin machine issues zone certificates.',
      );
    }
    final path = EnterpriseFqhn.parseZonePath(pathRaw.trim().toLowerCase());
    if (path.isEmpty || !path.every(EnterpriseFqhn.isValidZoneLabel)) {
      throw StateError(
        'Use lowercase letters, digits and -, with dots between levels.',
      );
    }
    // Leaf-first like the FQHN: `game.fin` is a sub-zone of `fin`.
    if (path.length > 1 &&
        !target.enterpriseZones.any(
          (z) => z.pathKey == path.sublist(1).join('.'),
        )) {
      throw StateError(
        'Add the parent zone ${path.sublist(1).join('.')} first.',
      );
    }
    await target.createZoneAuthority(
      path: path,
      displayName: name.trim().isEmpty ? path.last : name.trim(),
    );
  });

  Future<void> setZonePolicy(String zone, List<String> services) =>
      run('Signing zone policy', () async {
        await target.setZonePolicy(
          path: EnterpriseFqhn.parseZonePath(zone),
          services: services,
        );
      });

  Future<void> revokeZone(String zone, {String? reason}) =>
      run('Revoking zone', () async {
        await target.revokeZone(
          EnterpriseFqhn.parseZonePath(zone),
          reason: reason,
        );
      });

  Future<void> revokeCredential(String ski, {String? reason}) =>
      run('Revoking credential', () async {
        await target.revokeCredential(ski, reason: reason);
      });

  /// Add [email] to [zone] (admin if the zone has none yet, else member).
  Future<void> addToZone(String zone, String email, {String? role}) =>
      run('Adding $email to $zone', () async {
        await target.setZoneRole(zone: zone, email: email, role: role);
      });
}
