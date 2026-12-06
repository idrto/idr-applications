import 'package:idr_session/idr_session.dart' show TargetFqhn, TracedHttpClient;
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'transfer/agent_ipc.dart';
import 'transfer/target_transfers.dart';
import 'package:two_key_dart_sdk/two_key_headless.dart';

import 'agent/agent_runtime.dart';
import 'package:idr_dp_ffi/idr_dp_ffi.dart' show IdrCaBackupNative;
import 'registration/ca_backup_manager.dart';
import 'profiles/agent_control.dart' show profileAgentName;
import 'profiles/agent_launcher.dart';
import 'profiles/profile_registry.dart' show ProfileException;
import 'auth/auth.dart';
import 'auth/auth_manager.dart';
import 'auth/user_state.dart';
import 'auth/user_state_store.dart';
import 'config.dart';
import 'crypto/dp/idr_dp_crypto.dart';
import 'crypto/idr_crypto.dart';
import 'dp/identity_store.dart';
import 'entitlement/billing_commerce.dart';
import 'entitlement/entitlement_manager.dart';
import 'errors.dart';
import 'internal/logging.dart';
import 'plan/business_plan.dart';
import 'plan/role_availability.dart';
import 'registration/custom_domain_client.dart';
import 'registration/enroll_client.dart';
import 'registration/enrollment_manager.dart';
import 'registration/enrollment_models.dart';
import 'registration/registration.dart';
import 'registration/registration_client.dart';
import 'registration/registration_manager.dart';
import 'enterprise/enterprise_fqhn.dart';
import 'enterprise/enterprise_org_manager.dart';
import 'enterprise/enterprise_org_models.dart';
import 'services/scan_hit.dart';
import 'services/service_entry.dart';
import 'services/services_manager.dart';
import 'state/agent_runtime_status.dart';
import 'state/enrollment_snapshot.dart';
import 'state/ready_step.dart';
import 'state/target_state.dart';
import 'status.dart';
import 'tls/certificate_manager.dart';
import 'tls/tls_status.dart';

/// Production Target Agent facade (orchestrator over managers).
///
/// Developers drive [start] / [signIn] / [registerHost] / [stop] and observe
/// [stateStream] (plus legacy [statusStream] / [attentionStream]).
class IdrTarget {
  IdrTarget({
    required this.config,
    IdrCrypto? crypto,
    SessionStore? store,
    BillingAuthClient? authClient,
    Future<bool> Function(Uri url)? openUrl,
    List<IdrServiceEntry>? services,
    http.Client? httpClient,
    BillingCommerceClient? billingCommerce,
    this.profile,
  })  : _store = store ?? SessionStore(),
        _crypto = crypto,
        _openUrl = openUrl ?? LoopbackAuthSessionLauncher.openSystemBrowser {
    // All control-plane API clients share connections and one owned lifetime.
    _apiHttp = httpClient ?? TracedHttpClient();
    _ownsApiHttp = httpClient == null;
    final launcher = LoopbackAuthSessionLauncher(openBrowser: _openUrl);
    _authClient = authClient ??
        BillingAuthClient(
          billingBaseUrl: config.controlPlaneBase,
          deepLinkScheme: 'idr',
          storagePrefix: _store.prefix,
          storage: _store.storage,
          sessionLauncher: launcher.call,
          httpClient: httpClient,
          nativeSignIn: config.nativeSignIn,
        );
    _authClient.setOnline(false);
    _auth = AuthManager(client: _authClient, store: _store, launcher: launcher);
    _identity = DpIdentityStore(_store);
    _registrationClient = RegistrationClient(
      controlPlaneUrl: config.controlPlaneBase,
      store: _store,
      httpClient: _apiHttp,
    );
    _enrollClient = EnrollClient(
      controlPlaneUrl: config.controlPlaneBase,
      httpClient: _apiHttp,
    );
    _customDomainClient = CustomDomainClient(
      controlPlaneUrl: config.controlPlaneBase,
      httpClient: _apiHttp,
    );

    _enrollment = EnrollmentManager(
      enroll: _enrollClient,
      registration: _registrationClient,
      identity: _identity,
      requireCrypto: _requireCrypto,
    );
    _caBackup = CaBackupManager(
      enroll: _enrollClient,
      identity: _identity,
      requireNative: _requireCaBackupNative,
      pinnedPlatformSki: config.platformKeySki,
      allowUnpinned: config.insecureDev,
    );
    _registration = RegistrationManager(
      client: _registrationClient,
      enroll: _enrollClient,
      identity: _identity,
      requireCrypto: _requireCrypto,
      ensureAdminCa: ({
        required IdrAuthSession session,
        required String entityId,
      }) =>
          _enrollment.ensureAdminCa(
        session: session,
        entityId: entityId,
        ensureEmailEntity: _registrationClient.ensureEmailEntity,
        package: _dpPackage,
      ),
    );
    _entitlement = EntitlementManager(
      apiBaseUrl: config.controlPlaneBase,
      store: _store,
      requireCrypto: _requireCrypto,
      httpClient: _apiHttp,
    );
    _commerce = billingCommerce ??
        BillingCommerceClient(
          apiBaseUrl: config.controlPlaneBase,
          httpClient: _apiHttp,
        );
    _services = ServicesManager(
      store: _store,
      initial: services,
      onChange: _onServicesChanged,
    );
    _enterpriseOrg = EnterpriseOrgManager(
      store: _store,
      onChange: _publishState,
    );
    _agent = AgentRuntime(
      config: config,
      profile: profile,
      configDir: () => configDir,
      // Enterprise Targets serve only Presence-verified Sources, per zone policy.
      requireSourcePolicy: () => _dpPackage == 'enterprise',
      customDomains: _verifiedCustomDomains,
      onStatus: (s) {
        _agentStatus = s;
        switch (s) {
          case AgentRuntimeStatus.starting:
            _setStatus(IdrTargetStatus.starting);
          case AgentRuntimeStatus.running:
            _setStatus(IdrTargetStatus.running);
            _setAttention(null);
          case AgentRuntimeStatus.reconnecting:
            _setStatus(IdrTargetStatus.reconnecting);
          case AgentRuntimeStatus.stopped:
            // A shared profile agent stopped by the other app (or idle).
            if (profile != null &&
                (_status == IdrTargetStatus.running ||
                    _status == IdrTargetStatus.reconnecting ||
                    _status == IdrTargetStatus.starting)) {
              _setStatus(IdrTargetStatus.stopped);
            }
        }
        _publishState();
      },
      onAttention: _setAttention,
    );
    _agent.beforeRestart = () async {
      await _adoptRefresh();
      return _entitlement.ensureFresh();
    };
  }

  final IdrTargetConfig config;

  /// Set: this Target is one profile (ADR-0020). Its folder holds everything,
  /// and its agent runs on its own, shared with the other app: closing this
  /// app releases it instead of stopping it. Pass the profile's store too
  /// ([SessionStore.forProfileDir]).
  final AgentProfileBinding? profile;

  /// Holds `refresh.lock`: only one app refreshes a profile's token.
  RandomAccessFile? _refreshHold;
  Timer? _refreshRetry;

  /// Trial ended: one slow recheck (a purchase converts the trial and the
  /// next mint succeeds). No fast retry, configuration kept.
  Timer? _trialRecheck;
  static const trialRecheckInterval = Duration(minutes: 15);
  final SessionStore _store;
  late final http.Client _apiHttp;
  late final bool _ownsApiHttp;
  IdrCrypto? _crypto;
  late final BillingAuthClient _authClient;
  late final DpIdentityStore _identity;
  late final RegistrationClient _registrationClient;
  late final EnrollClient _enrollClient;
  late final CustomDomainClient _customDomainClient;
  late final AuthManager _auth;
  late final RegistrationManager _registration;
  late final EnrollmentManager _enrollment;
  late final CaBackupManager _caBackup;
  late final EntitlementManager _entitlement;
  late final BillingCommerceClient _commerce;
  late final ServicesManager _services;
  late final EnterpriseOrgManager _enterpriseOrg;
  late final AgentRuntime _agent;
  final Future<bool> Function(Uri url) _openUrl;

  /// Current [[services]] gateway entries (from [ServicesManager]).
  List<IdrServiceEntry> get services => _services.services;

  /// Local enterprise org graph (zones / admins / devices).
  EnterpriseOrgManager get enterpriseOrg => _enterpriseOrg;

  /// Env vars injected into the agent process (shared with [AgentRuntime]).
  Map<String, String> get injectEnv => _agent.injectEnv;

  final _statusCtrl = StreamController<IdrTargetStatus>.broadcast();
  final _attentionCtrl = StreamController<IdrTargetAttention?>.broadcast();
  final _tlsCtrl = StreamController<IdrTlsStatus>.broadcast();
  final _stateCtrl = StreamController<TargetState>.broadcast();

  IdrTargetStatus _status = IdrTargetStatus.initializing;
  IdrTargetAttention? _attention;
  IdrTlsStatus _tlsStatus = IdrTlsStatus.pending;
  IdrAuthSession? _authSession;
  String? _pendingCheckoutSessionId;
  IdrTargetRegistration? _registrationState;
  TargetUserState _userState = const TargetUserState();
  AgentRuntimeStatus _agentStatus = AgentRuntimeStatus.stopped;
  CertificateManager? _certs;
  TargetState _state = const TargetState(
    status: IdrTargetStatus.initializing,
    readyStep: SignInRequired(),
    user: TargetUserState(),
    tls: IdrTlsStatus.pending,
  );

  Stream<IdrTargetStatus> get statusStream => _statusCtrl.stream;
  Stream<IdrTargetAttention?> get attentionStream => _attentionCtrl.stream;
  Stream<IdrTlsStatus> get tlsStatusStream => _tlsCtrl.stream;
  Stream<TargetState> get stateStream => _stateCtrl.stream;

  TargetState get state => _state;
  IdrTargetStatus get status => _status;
  IdrTargetAttention? get attention => _attention;
  IdrTlsStatus get tlsStatus => _tlsStatus;
  IdrAuthSession? get session => _authSession;
  IdrTargetRegistration? get registration => _registrationState;

  Future<IdrAuthSession?>? _remint;

  /// The session for a billing call. The API JWT lives minutes, the Better Auth
  /// session cookie weeks: re-mint the JWT from the cookie once it is (nearly)
  /// expired. Concurrent callers share one mint; on failure the old one is kept.
  Future<IdrAuthSession?> _freshSession() async {
    final s = _authSession;
    if (s == null || !s.accessTokenLikelyExpired) return s;
    // A refresh just failed (Billing unreachable): reuse the session instead of waiting again.
    if (_auth.refreshRecentlyFailed) return s;
    return _remint ??= _auth.restore().then((fresh) {
      if (fresh != null && _authSession != null) _authSession = fresh;
      return _authSession;
    }).whenComplete(() => _remint = null);
  }

  /// First-run / plan / role choices persisted in the SDK secure store.
  TargetUserState get userState => _userState;

  /// End of the free trial covering this account, or null when a paid plan
  /// covers it (or nothing does). Set by [hydrateSubscription].
  DateTime? get trialEndsAt => _trialEndsAt;
  DateTime? _trialEndsAt;

  /// Next renewal of the paid plan covering this account (null on a trial,
  /// or when billing does not say). Set by [hydrateSubscription].
  DateTime? get renewsAt => _renewsAt;
  DateTime? _renewsAt;

  /// When the last trial ran out, while nothing covers this account.
  DateTime? get trialEndedAt => _trialEndedAt;
  DateTime? _trialEndedAt;

  /// Last successful [fetchLoginOptions] result for this process (in-memory).
  IdrLoginOptions? get loginOptions => _auth.loginOptions;

  void _publishState() {
    final pull = _registrationState?.enrollPullToken;
    _state = TargetState(
      status: _status,
      readyStep: TargetReadyStep.resolve(
        session: _authSession,
        userState: _userState,
        registration: _registrationState,
      ),
      attention: _attention,
      session: _authSession,
      loginOptions: _auth.loginOptions,
      user: _userState,
      registration: _registrationState,
      enrollment: EnrollmentSnapshot(
        awaitingAdmin: pull != null && pull.isNotEmpty,
        pullToken: pull,
        pending: _enrollment.pending,
      ),
      tls: _tlsStatus,
      services: List.unmodifiable(services),
      agent: _agentStatus,
    );
    if (!_stateCtrl.isClosed) _stateCtrl.add(_state);
  }

  /// Persist first-run / plan / role UI state (does not clear SSO).
  Future<void> saveUserState(TargetUserState state) async {
    _userState = state;
    await _store.saveUserState(state);
    _publishState();
  }

  Future<void> markOnboardingDone() async {
    await saveUserState(_userState.copyWith(onboardingDone: true));
  }

  Future<void> saveAccountPath(String path) async {
    await saveUserState(_userState.copyWith(accountPath: path));
  }

  /// Probe whether the personal Billing email entity already exists (lookup only).
  Future<({bool exists, String entityId})> probePersonalEntity() async {
    final session = await _freshSession();
    if (session == null) throw StateError('sign in first');
    return _registration.probePersonalEntity(session);
  }

  /// Admin vs Target path availability for [plan].
  ///
  /// Personal Admin exists only after Entity CA kickstart (DP), not after a
  /// Billing email row from Source host register.
  Future<RoleAvailability> resolveRoleAvailability(IdrBusinessPlan plan) async {
    try {
      var adminExists = false;
      final session = await _freshSession();
      if (plan == IdrBusinessPlan.personal && session != null) {
        final email = session.email.trim().toLowerCase();
        adminExists = email.isNotEmpty &&
            await _enrollClient.entityExists(
              session: session,
              entityId: email,
            );
      }
      return RoleAvailability.forPlan(
        plan: plan,
        personalAdminExists: adminExists,
      );
    } catch (_) {
      return RoleAvailability.fallback(plan);
    }
  }

  /// Entity this account's machines live under (`<host>--<entity>.idr.to`):
  /// the bound org's slug for Enterprise, the sign-in email otherwise
  /// (Personal, Service Provider). Null when signed out.
  String? get entityId {
    final s = _authSession;
    return s == null ? null : _entityOf(s);
  }

  String _entityOf(IdrAuthSession s) =>
      _userState.enterpriseEntity ?? s.email.trim().toLowerCase();

  /// Whether [entityId] (default: [entityId] of this account) already has a root CA,
  /// i.e. some admin machine set it up. Lookup only.
  Future<bool> entityRootExists([String? entityId]) async {
    final session = await _freshSession();
    if (session == null) throw StateError('sign in first');
    return _enrollClient.entityExists(
      session: session,
      entityId: entityId ?? _entityOf(session),
    );
  }

  Future<void> savePlanSelection({required String planCode}) async {
    await saveUserState(_userState.copyWith(planCode: planCode));
  }

  /// Refresh [TargetUserState.hasActivePlan] from Billing. Server is truth.
  Future<void> hydrateSubscription() async {
    final session = await _freshSession();
    if (session == null) return;
    try {
      final pendingSessionId = _pendingCheckoutSessionId;
      if (pendingSessionId != null) {
        await _commerce.fulfillCheckout(
          session: session,
          sessionId: pendingSessionId,
        );
      }
      final covering = await _commerce.fetchCovering(session) ??
          await _commerce.fetchTrialCoverage(session);
      if (covering != null) {
        _pendingCheckoutSessionId = null;
        _trialEndsAt = covering.trialEndsAt;
        _renewsAt = covering.renewsAt;
        _trialEndedAt = null;
        await saveUserState(
          _userState.copyWith(
            planCode: covering.planCode,
            hasActivePlan: true,
          ),
        );
        return;
      }
      _trialEndsAt = null;
      _renewsAt = null;
      _trialEndedAt = await _commerce.fetchTrialEndedAt(session);
      await saveUserState(_userState.copyWith(hasActivePlan: false));
    } on IdrTargetException catch (e) {
      if (e.code == IdrTargetErrorCode.authExpired ||
          e.code == IdrTargetErrorCode.authRequired) {
        await _auth.signOut();
        _authSession = null;
        _setStatus(IdrTargetStatus.signedOut);
        _setAttention(IdrTargetAttention(code: e.code, message: e.message));
        return;
      }
      _setAttention(IdrTargetAttention(code: e.code, message: e.message));
    } catch (e) {
      _setAttention(IdrTargetErrors.attentionFor(
        e,
        apiBase: config.controlPlaneBase,
        fallbackCode: IdrTargetErrorCode.billingUnavailable,
        context: 'billing',
      ));
    }
  }

  /// The free trial this account may start for [planCode] (null: none).
  Future<TrialOffer?> trialOffer(String planCode) async {
    final session = await _freshSession();
    if (session == null) return null;
    return _commerce.fetchTrialOffer(session, planCode);
  }

  /// Start the free trial for [planCode] here (no browser), then rehydrate.
  Future<void> startTrial(String planCode) async {
    final session = await _freshSession();
    if (session == null) {
      throw const IdrTargetException(
        code: IdrTargetErrorCode.authRequired,
        message: IdrTargetErrorMessages.authRequired,
      );
    }
    await _commerce.startTrial(session, planCode);
    await hydrateSubscription();
  }

  /// Open Billing/Stripe checkout for [planCode], then rehydrate.
  Future<void> startCheckout(String planCode) async {
    final session = await _freshSession();
    if (session == null) {
      throw const IdrTargetException(
        code: IdrTargetErrorCode.authRequired,
        message: IdrTargetErrorMessages.authRequired,
      );
    }
    final created = await _commerce.createCheckoutSession(
      session: session,
      planCode: planCode,
    );
    _pendingCheckoutSessionId =
        created.sessionId.isEmpty ? null : created.sessionId;
    final opened = await _openUrl(Uri.parse(created.url));
    if (!opened) {
      throw const IdrTargetException(
        code: IdrTargetErrorCode.billingUnavailable,
        message: IdrTargetErrorMessages.billingUnavailable,
      );
    }
  }

  Future<void> saveEnterpriseUiFlags({
    String? caRole,
    bool? entityConfirmed,
    String? entityRole,
    bool? adminAlsoTarget,
  }) async {
    await saveUserState(
      _userState.copyWith(
        enterpriseCaRole: caRole,
        enterpriseEntityConfirmed: entityConfirmed,
        entityRole: entityRole,
        adminAlsoTarget: adminAlsoTarget,
      ),
    );
  }

  /// Clear role after sign-out. Plan cache stays; next [start]/[signIn] rehydrates.
  Future<void> clearAccountUserState() async {
    await saveUserState(
      _userState.copyWith(
        onboardingDone: true,
        clearAccountPath: true,
        clearCaRole: true,
        clearEntityRole: true,
        enterpriseEntityConfirmed: false,
        adminAlsoTarget: false,
      ),
    );
  }

  /// Load configured sign-in methods from Auth (oauth-providers discovery).
  Future<IdrLoginOptions> fetchLoginOptions({bool force = false}) async {
    try {
      final options = await _auth.fetchLoginOptions(
        apiBase: config.controlPlaneBase,
        force: force,
      );
      _publishState();
      return options;
    } catch (e) {
      final attention = e is IdrTargetException
          ? IdrTargetAttention(code: e.code, message: e.message)
          : IdrTargetErrors.attentionFor(
              e,
              apiBase: config.controlPlaneBase,
              fallbackCode: IdrTargetErrorCode.configInvalid,
              context: 'login-options',
            );
      _setAttention(attention);
      if (e is IdrTargetException) rethrow;
      throw IdrTargetException(
        code: attention.code,
        message: attention.message,
        cause: e,
      );
    }
  }

  /// File transfer through the running agent (see [IdrFileTransferConfig]).
  /// One instance per [IdrTarget], so its agent connection is reused.
  late final TargetTransfers transfers = TargetTransfers(
    agentBinaryPath: config.agentBinaryPath,
    configPath: p.join(configDir.path, 'target.local.toml'),
    dataDir: p.join(configDir.path, 'transfers'),
    agent: profile == null
        ? 'target-agent'
        : profileAgentName(profile!.launcher.flavor, profile!.profile.id),
  );

  Directory get configDir {
    if (profile != null) return Directory(profile!.profile.dir);
    if (config.configDirectory != null) {
      return Directory(config.configDirectory!);
    }
    return defaultTargetDirectory;
  }

  final _stateClock = Stopwatch()..start();

  void _setStatus(IdrTargetStatus s) {
    final from = _status;
    if (from != s) {
      idrEvent('target.state.changed', attrs: {'from': from.name, 'to': s.name, 'since_ms': _stateClock.elapsedMilliseconds});
      _stateClock
        ..reset()
        ..start();
    }
    _status = s;
    if (!_statusCtrl.isClosed) _statusCtrl.add(s);
    _publishState();
  }

  void _setAttention(IdrTargetAttention? a) {
    if (a != null) {
      idrEvent('target.attention.raised', attrs: {'code': a.code.wire, 'status': _status.name, 'agent_status': _agentStatus.name}, errorType: a.code.wire);
    } else if (_attention != null) {
      idrEvent('target.attention.cleared', attrs: {'code': _attention!.code.wire});
    }
    _attention = a;
    if (!_attentionCtrl.isClosed) _attentionCtrl.add(a);
    if (a != null) {
      _status = IdrTargetStatus.needsAttention;
      if (!_statusCtrl.isClosed) _statusCtrl.add(_status);
    }
    _publishState();
  }

  void _setTls(IdrTlsStatus s) {
    if (_tlsStatus != s) idrEvent('target.tls.changed', attrs: {'from': _tlsStatus.name, 'to': s.name});
    _tlsStatus = s;
    if (!_tlsCtrl.isClosed) _tlsCtrl.add(s);
    _publishState();
  }

  IdrCrypto _requireCrypto() {
    if (_crypto != null) return _crypto!;
    try {
      _crypto = IdrDpCrypto.open();
      return _crypto!;
    } catch (e) {
      _setAttention(const IdrTargetAttention(
        code: IdrTargetErrorCode.cryptoUnavailable,
        message: IdrTargetMessages.cryptoUnavailable,
      ));
      // Typed, so callers (e.g. registerHost) report this message instead of a
      // generic "something went wrong".
      throw IdrTargetException(
        code: IdrTargetErrorCode.cryptoUnavailable,
        message: IdrTargetMessages.cryptoUnavailable,
        cause: e,
      );
    }
  }

  /// Bind the session to billing org [slug] (`me` = personal) and rehydrate
  /// the subscription for that org. [role] is `owner` | `admin` | `member`.
  Future<({String slug, String name, String role})> bindOrganization(
    String slug,
  ) async {
    if (_authSession == null) {
      throw const IdrTargetException(
        code: IdrTargetErrorCode.authRequired,
        message: IdrTargetErrorMessages.authRequired,
      );
    }
    final bound = await _auth.bindOrganization(slug);
    _authSession = bound.session;
    await saveUserState(slug.trim() == 'me'
        ? _userState.copyWith(clearOrgSlug: true)
        : _userState.copyWith(orgSlug: bound.slug));
    await hydrateSubscription();
    return (slug: bound.slug, name: bound.name, role: bound.role);
  }

  /// Create an organization the signed-in user owns (Enterprise / Service
  /// Provider entity). Returns the stored slug; bind it with
  /// [bindOrganization].
  Future<String> createOrganization({
    required String name,
    required String slug,
  }) {
    if (_authSession == null) {
      throw const IdrTargetException(
        code: IdrTargetErrorCode.authRequired,
        message: IdrTargetErrorMessages.authRequired,
      );
    }
    return _auth.createOrganization(name: name, slug: slug);
  }

  Future<List<OrgMember>> listOrganizationMembers() =>
      _auth.listOrganizationMembers();

  Future<List<OrgInvitation>> listOrganizationInvitations() =>
      _auth.listOrganizationInvitations();

  /// [expiresInDays]: 1, 7 or 30; null = billing's default (48 hours).
  Future<void> inviteOrganizationMember({
    required String email,
    String role = 'member',
    int? expiresInDays,
  }) =>
      _auth.inviteOrganizationMember(
          email: email, role: role, expiresInDays: expiresInDays);

  Future<void> updateOrganizationMemberRole({
    required String memberId,
    required String role,
  }) =>
      _auth.updateOrganizationMemberRole(memberId: memberId, role: role);

  Future<void> removeOrganizationMember({required String memberIdOrEmail}) =>
      _auth.removeOrganizationMember(memberIdOrEmail: memberIdOrEmail);

  /// Signed-in billing portal URL for [redirectPath] (e.g. `/shop/idr_personal_bundle`).
  ///
  /// [orgSlug] preselects that org in the portal's account picker.
  /// Falls back to the plain portal URL (portal asks to sign in) when the
  /// one-time-token handoff is unavailable.
  Future<Uri> billingPortalUrl({
    required String portalBaseUrl,
    String redirectPath = '/',
    String? orgSlug,
  }) async {
    try {
      return await _authClient.createPortalHandoffUrl(
        portalBaseUrl: portalBaseUrl,
        redirectPath: redirectPath,
        orgSlug: orgSlug,
      );
    } catch (e) {
      idrLog('billingPortalUrl: handoff unavailable ($e)');
      final base = portalBaseUrl.replaceAll(RegExp(r'/$'), '');
      return Uri.parse('$base$redirectPath');
    }
  }

  /// Restore session / registration / UI state and advance when possible.
  ///
  /// [launchAgent] false restores and hydrates state only (CLI read commands).
  /// [refreshAttached]: when attaching to a running profile agent, keep its
  /// token fresh (long-running apps such as the GUI; not one-shot CLI reads).
  Future<void> start({bool launchAgent = true, bool refreshAttached = false}) async {
    final startupClock = Stopwatch()..start();
    _setStatus(IdrTargetStatus.initializing);
    _setAttention(null);
    idrEvent('target.start.begun', attrs: {'mode': config.mode.toString(), 'insecure_dev': config.insecureDev});
    try {
      await configDir.create(recursive: true);
      _userState = await _store.loadUserState();
      await _services.load();
      await _enterpriseOrg.load();
      _publishState();
      _authSession = await idrTimed('auth_restore', _auth.restore);
      // A sign-in from before profiles: record whose profile this is.
      final restored = _authSession;
      if (restored != null && profile != null && profile!.profile.email == null) {
        await _bindProfileAccount(restored);
      }
      if (_authSession == null) {
        idrLog('start: stop — no auth session (Presence not started)');
        _setStatus(IdrTargetStatus.signedOut);
        _setAttention(const IdrTargetAttention(
          code: IdrTargetErrorCode.authRequired,
          message: IdrTargetMessages.signInRequired,
        ));
        return;
      }
      // Billing could not be reached for the token refresh: the subscription call would fail
      // the same way after another wait, so report it now and skip that step.
      final refreshError = _auth.lastRefreshError;
      final offline = refreshError != null &&
          IdrTargetErrors.attentionFor(refreshError, apiBase: config.controlPlaneBase).code ==
              IdrTargetErrorCode.networkUnavailable;
      if (offline) {
        idrEvent('target.start.billing_unreachable');
        _setAttention(IdrTargetErrors.attentionFor(
          refreshError,
          apiBase: config.controlPlaneBase,
          fallbackCode: IdrTargetErrorCode.billingUnavailable,
          context: 'billing',
        ));
      } else {
        await idrTimed('subscription', hydrateSubscription);
      }
      if (_authSession == null) return;
      _registrationState = await idrTimed('registration_load', _registration.load);
      if (_registrationState == null) {
        idrLog('start: stop — no host registration (Presence not started)');
        // Admin-only Ready is gated by [TargetReadyStep]; do not fake agent running.
        _setStatus(IdrTargetStatus.registering);
        _setAttention(const IdrTargetAttention(
          code: IdrTargetErrorCode.hostNotRegistered,
          message: IdrTargetMessages.hostRegistrationRequired,
        ));
        return;
      }
      idrEvent('target.start.registration_ready');
      final pull = _registrationState!.enrollPullToken;
      if (pull != null && pull.isNotEmpty) {
        await _tryPullEnrollment(pull);
      }
      if (!launchAgent) {
        // A profile agent another app started: show its real state.
        if (profile != null && await _agent.attachIfRunning()) {
          if (refreshAttached) unawaited(_adoptRefresh());
          return;
        }
        _setStatus(IdrTargetStatus.stopped);
        return;
      }
      await idrTimed('agent_prepare', _continueAfterRegistration);
      unawaited(_reportServiceCatalog());
      idrEvent('target.start.completed', attrs: {'status': '$_status', 'agent_status': '$_agentStatus', 'attention': _attention?.code.wire});
    } catch (e) {
      idrEvent('target.start.failed', errorType: 'start_failed', error: e);
      _setStatus(IdrTargetStatus.failed);
      _setAttention(IdrTargetErrors.attentionFor(
        e,
        apiBase: config.controlPlaneBase,
        fallbackCode: IdrTargetErrorCode.configInvalid,
        context: 'startup',
      ));
    } finally {
      idrEvent('app.startup.completed', attrs: {'duration_ms': startupClock.elapsedMilliseconds});
    }
  }

  // --- Services (gateway [[services]]) ------------------------------------

  Future<String?> addService(IdrServiceEntry entry) => _services.add(entry);

  Future<String?> addServiceFromForm({
    required String name,
    required String type,
    required String endpoint,
    required String credentialMode,
    required bool requireTls,
    String? label,
  }) =>
      _services.addFromForm(
        name: name,
        type: type,
        endpoint: endpoint,
        credentialMode: credentialMode,
        requireTls: requireTls,
        label: label,
      );

  Future<void> removeService(String name) => _services.remove(name);

  Future<void> toggleService(String name) => _services.toggle(name);

  /// Open [name] in browsers (both null = off): as the whole custom domain
  /// [host], or at [path] on this Target's web addresses ([root]: the app runs
  /// at `/` after opening [path]). [access] is `private` (key) or `public`.
  Future<String?> setServiceWeb(String name,
          {String? path,
          String? host,
          bool root = false,
          String access = 'private'}) =>
      _services.setWeb(name,
          path: path, host: host, root: root, access: access);

  /// Key that opens private browser services (created on first use).
  Future<String> webAccessKey() => ensureWebAccessKey(configDir);

  Future<List<ScanHit>> scanExposableServices() => _services.scanExposable();

  Future<int> exposeScanHits(Iterable<ScanHit> hits) =>
      _services.exposeHits(hits);

  void _onServicesChanged() {
    _publishState();
    unawaited(_reloadAgentIfRunning());
    unawaited(_reportServiceCatalog());
  }

  /// Rename a service; it keeps its ID and therefore its grants.
  Future<String?> renameService(String from, String to) =>
      _services.rename(from, to);

  Future<void> _reloadAgentIfRunning() async {
    if (_agentStatus != AgentRuntimeStatus.running) return;
    final reg = _registrationState;
    final session = await _freshSession();
    final ent = _entitlement.entitlement;
    if (reg == null || session == null || ent == null) return;
    final targetId = await _identity.ensureTargetIdentity(_requireCrypto());
    await _agent.reloadConfig(
      verifiedFqhn: reg.verifiedFqhn,
      usingParty: session.email,
      entitlement: ent,
      services: services,
      targetIdentityPem: targetId.privatePem,
      targetIdentityPublicB64url: targetId.publicB64url,
      ensureFreshEntitlement: _entitlement.ensureFresh,
    );
  }

  // --- Enterprise org (local graph) ---------------------------------------

  List<EnterpriseZone> get enterpriseZones => _enterpriseOrg.zones;
  List<EnterpriseZoneAdmin> get enterpriseZoneAdmins =>
      _enterpriseOrg.zoneAdmins;
  List<EnterpriseTargetDevice> get enterpriseDevices => _enterpriseOrg.devices;

  Future<void> createZone({
    required String zoneName,
    required String adminEmail,
  }) =>
      _enterpriseOrg.createZoneWithAdmin(
        zoneName: zoneName,
        adminEmail: adminEmail,
      );

  Future<void> addEnterpriseZone({
    required List<String> path,
    required String displayName,
  }) =>
      _enterpriseOrg.addZone(path: path, displayName: displayName);

  Future<void> inviteZoneAdmin({
    required String zonePathRaw,
    required String email,
  }) =>
      _enterpriseOrg.inviteZoneAdmin(zonePathRaw: zonePathRaw, email: email);

  Future<EnterpriseTargetDevice?> addEnterpriseDevice({
    required String label,
    List<String> zonePath = const [],
  }) =>
      _enterpriseOrg.addDevice(label: label, zonePath: zonePath);

  Future<void> configureEnterpriseDeviceFqhn({
    required String deviceId,
    required String hostLabel,
    String? brandName,
  }) =>
      _enterpriseOrg.configureDeviceFqhn(
        deviceId: deviceId,
        hostLabel: hostLabel,
        brandName: brandName,
      );

  Future<void> syncEnterpriseOrgFromControlPlane() =>
      _enterpriseOrg.syncFromControlPlane();

  Future<void> signIn({bool launchAgent = true}) async {
    _setAttention(null);
    _setStatus(IdrTargetStatus.authenticating);
    try {
      _authSession = await _auth.signInWithGoogle();
      await _bindProfileAccount(_authSession!);
      await hydrateSubscription();
      if (_authSession == null) return;
      _setStatus(IdrTargetStatus.registering);
      final existing = await _registration.load();
      if (existing != null) {
        _registrationState = existing;
        if (launchAgent) await _continueAfterRegistration();
      } else {
        _setAttention(const IdrTargetAttention(
          code: IdrTargetErrorCode.hostNotRegistered,
          message: IdrTargetMessages.hostRegistrationRequired,
        ));
      }
    } catch (e) {
      idrEvent('auth.sign_in.failed', errorType: 'sign_in_failed', error: e);
      _setAttention(IdrTargetErrors.attentionFor(
        e,
        apiBase: config.controlPlaneBase,
        fallbackCode: IdrTargetErrorCode.authRequired,
        context: 'sign-in',
      ));
    }
  }

  /// A profile belongs to one account (ADR-0020 §6): a sign-in as someone
  /// else is undone, so its keys and registration never pass to them.
  Future<void> _bindProfileAccount(IdrAuthSession s) async {
    final b = profile;
    if (b == null) return;
    try {
      await b.launcher.registry.bindAccount(b.profile.id, userId: s.userId, email: s.email);
    } on ProfileException catch (e) {
      // Not signOut(): that would end the account's other profiles' sessions.
      await _auth.forgetSession();
      _authSession = null;
      throw IdrTargetException(code: IdrTargetErrorCode.authInvalid, message: e.message);
    }
  }

  Future<void> signOut() async {
    await stop();
    await _auth.signOut();
    await _registration.clear();
    await clearAccountUserState();
    _authSession = null;
    _registrationState = null;
    _auth.clearLoginOptions();
    _setStatus(IdrTargetStatus.signedOut);
    _setAttention(const IdrTargetAttention(
      code: IdrTargetErrorCode.authRequired,
      message: IdrTargetMessages.signedOut,
    ));
  }

  /// Whether [hostLabel] (in [zone]) is free under [entityId] (defaults to
  /// this account's [entityId]).
  Future<({bool available, String verifiedFqhn})> isHostAvailable({
    required String hostLabel,
    String? entityId,
    String? zone,
  }) async {
    final session = await _freshSession();
    if (session == null) throw StateError('sign in first');
    return _registration.isHostAvailable(
      session: session,
      hostLabel: hostLabel,
      entityId: entityId ?? _entityOf(session),
      zone: zone,
    );
  }

  /// Register personal entity (email) + host label + CSR enroll.
  /// Verified FQHN is `host--entity` from the control plane.
  Future<IdrTargetRegistration> registerHost({
    required String label,
    String? payingPartyId,
    String? joinEntityId,
    String? zone,
  }) async {
    final session = await _freshSession();
    if (session == null) {
      throw StateError('sign in first');
    }
    _setStatus(IdrTargetStatus.registering);
    _setAttention(null);
    try {
      final withEnroll = await _registration.registerHost(
        session: session,
        label: label,
        payingPartyId: payingPartyId,
        joinEntityId: joinEntityId,
        orgEntityId: _userState.enterpriseEntity,
        zone: zone,
      );
      _registrationState = withEnroll;
      _publishState();

      final pullToken = withEnroll.enrollPullToken;
      if (pullToken != null) {
        await _tryPullEnrollment(pullToken);
      }
      await _continueAfterRegistration();
      return withEnroll;
    } catch (e) {
      idrEvent('registration.host.failed', errorType: 'register_host_failed', error: e);
      final attention = IdrTargetErrors.attentionFor(
        e,
        apiBase: config.controlPlaneBase,
        fallbackCode: IdrTargetErrorCode.hostNotRegistered,
        context: 'host registration',
      );
      _setAttention(attention);
      throw IdrTargetException(
        code: attention.code,
        message: attention.message,
        cause: e,
      );
    }
  }

  /// DP package for the entity root: Enterprise plans get `enterprise`
  /// (can issue zone authorities), everything else `personal`.
  String get _dpPackage => IdrBusinessPlan.fromPlanCode(_userState.planCode) ==
          IdrBusinessPlan.enterprise
      ? 'enterprise'
      : 'personal';

  /// Ensure DP entity + local admin CA keys (for Join approve).
  ///
  /// [package] defaults to the selected plan's DP package.
  Future<void> ensureAdminCa({String? entityId, String? package}) async {
    final session = await _freshSession();
    if (session == null) throw StateError('sign in first');
    final id = (entityId ?? _entityOf(session)).trim().toLowerCase();
    if (id.isEmpty) throw StateError('entityId required');
    await _enrollment.ensureAdminCa(
      session: session,
      entityId: id,
      ensureEmailEntity: _registrationClient.ensureEmailEntity,
      package: package ?? _dpPackage,
    );
  }

  // --- CA backup and recovery (ADR-0021) ------------------------------------

  IdrCaBackupNative _requireCaBackupNative() {
    final Object c = _requireCrypto();
    if (c is IdrCaBackupNative) return c;
    throw const IdrTargetException(
      code: IdrTargetErrorCode.cryptoUnavailable,
      message: IdrTargetMessages.cryptoUnavailable,
    );
  }

  /// This machine holds a root or zone CA key.
  Future<bool> holdsCa() => _caBackup.holdsCa();

  /// This machine holds the entity root CA key.
  Future<bool> holdsRootCa() async =>
      (await _identity.loadAdminCa())?['issuerSki'] is String;

  /// This machine holds a device CA (V1 R1/R2): an Enterprise admin machine
  /// that signs zones and machines without the root key.
  Future<bool> holdsDeviceCa() async =>
      (await _identity.loadDeviceCa())?['ski'] is String;

  /// V1 R2: make this machine an additional Enterprise admin. The root CA is
  /// read from the backup at [path] only to sign this machine's own device
  /// CA, then dropped: it is never stored here. Revoking that device CA later
  /// cuts off everything it signed, without touching the root.
  Future<void> enrollAdditionalRootAdmin({
    required String path,
    required String password,
  }) async {
    final session = await _freshSession();
    if (session == null) throw StateError('sign in first');
    if (await holdsDeviceCa()) return;
    final entityId = _entityOf(session);
    final root = await _caBackup.openRoot(
      File(path),
      session: session,
      password: password,
      accountEntityId: entityId,
    );
    await _enrollment.issueDeviceCa(
      session: session,
      rootSki: root['issuerSki'] as String,
      rootPrivateJwk: Map<String, dynamic>.from(root['privateJwk'] as Map),
      rootCertPem: root['caCertPem'] as String,
      entityId: root['entityId'] as String? ?? entityId,
    );
    await saveAccountPath('rootAdmin');
    await saveEnterpriseUiFlags(entityRole: 'adminCa', caRole: 'root');
    _publishState();
  }

  /// A CA key here has never been exported: show the backup warning.
  Future<bool> needsCaBackup() => _caBackup.needsBackup();

  /// Last export of a CA key held here (null: never exported).
  Future<DateTime?> lastCaBackupAt() => _caBackup.lastBackupAt();

  /// The account already has a root CA on another machine and this one has
  /// none: offer Import CA Backup instead of generating a new root.
  Future<bool> needsCaRecovery() async =>
      !await holdsRootCa() && !await holdsDeviceCa() && await entityRootExists();

  /// Write an encrypted backup of this machine's CAs to [path].
  Future<void> exportCaBackup({
    required String path,
    required String password,
  }) async {
    final session = await _freshSession();
    if (session == null) throw StateError('sign in first');
    final root = await _identity.loadAdminCa();
    await _caBackup.exportTo(
      File(path),
      entityId: root?['entityId'] as String? ??
          _registrationState?.entityId ??
          _entityOf(session),
      package: root?['package'] as String? ??
          (root == null ? 'enterprise' : _dpPackage),
      password: password,
    );
  }

  /// What a backup file holds (no password needed).
  Future<CaBackupHeader> inspectCaBackup(String path) async =>
      _caBackup.inspect(await File(path).readAsString());

  /// Validate a backup against the control plane and restore its CAs. A
  /// restored root makes this the admin machine again.
  Future<CaBackupHeader> restoreCaBackup({
    required String path,
    required String password,
  }) async {
    final session = await _freshSession();
    if (session == null) throw StateError('sign in first');
    final header = _caBackup.inspect(await File(path).readAsString());
    final restored = await _caBackup.restoreFrom(
      File(path),
      session: session,
      password: password,
      // Roots are created for this account's entity; zone keys are bound to
      // the org by the server (token), so only roots are checked locally.
      accountEntityId: header.hasRoot ? _entityOf(session) : '',
      package: header.hasRoot ? _dpPackage : 'enterprise',
    );
    if (restored.hasRoot) {
      await saveAccountPath('rootAdmin');
      await saveEnterpriseUiFlags(
        entityRole: 'adminCa',
        caRole: restored.package == 'enterprise' ? 'root' : null,
      );
    }
    _publishState();
    return restored;
  }

  /// Forget this machine's local root CA keys. Dev reset only: the server
  /// root must be cleared too, or the next [ensureAdminCa] cannot re-register.
  Future<void> forgetAdminCa() async {
    await _identity.clearAdminCa();
    await _identity.clearDeviceCa();
  }

  /// Admin: list pending CSR enrollments for [entityId].
  Future<List<EnrollmentRequest>> listPendingEnrollments(
    String entityId,
  ) async {
    final session = await _freshSession();
    if (session == null) throw StateError('sign in first');
    // Zone admins sign with a zone key; only the root machine has a root CA. A machine that already
    // holds a complete root CA has nothing to set up, so a poll skips the entity-ensure request.
    final ca = await _identity.loadAdminCa();
    final hasCa = ca != null &&
        (ca['issuerSki'] as String?)?.isNotEmpty == true &&
        ca['privateJwk'] is Map &&
        (ca['caCertPem'] as String?)?.contains('BEGIN CERTIFICATE') == true;
    if (!hasCa &&
        !await holdsDeviceCa() &&
        ((await _identity.loadZoneCas()).isEmpty || ca != null)) {
      await ensureAdminCa(entityId: entityId);
    }
    final list = await _enrollment.listPending(
      session: session,
      entityId: entityId,
    );
    _publishState();
    return list;
  }

  /// Admin: reject a pending enrollment.
  Future<void> rejectEnrollment(String enrollId) async {
    final session = await _freshSession();
    if (session == null) throw StateError('sign in first');
    await _enrollment.reject(session: session, enrollId: enrollId);
  }

  /// Admin: approve enrollment — signs CSR with local admin CA when PEMs omitted.
  Future<void> approveEnrollment({
    required String enrollId,
    String? entityId,
    CertSignKind kind = CertSignKind.leaf,
    String? leafPem,
    String? chainPem,
    Map<String, dynamic>? credential,
    String? issuerSki,
    Map<String, dynamic>? issuerPrivateJwk,
    String? payingPartyId,
    String? zone,
    SourceTargetAccess? access,
  }) async {
    final session = await _freshSession();
    if (session == null) throw StateError('sign in first');
    final eid = (entityId ??
            _registrationState?.entityId ??
            _entityOf(session))
        .trim()
        .toLowerCase();
    if (eid.isEmpty) throw StateError('entityId required');
    await _enrollment.approve(
      session: session,
      enrollId: enrollId,
      entityId: eid,
      kind: kind,
      leafPem: leafPem,
      chainPem: chainPem,
      credential: credential,
      issuerSki: issuerSki,
      issuerPrivateJwk: issuerPrivateJwk,
      payingPartyId: payingPartyId ?? _registrationState?.payingPartyId,
      zone: zone,
      access: access,
    );
    _publishState();
    // Same device is admin and target. Sign does not dial Presence;
    // the agent starts only after this device pulls the signed enroll.
    final token = _registrationState?.enrollPullToken;
    if (token != null && token.isNotEmpty) {
      final status = await _tryPullEnrollment(token);
      if (status == 'approved') {
        await _continueAfterRegistration();
      }
    }
  }

  /// Change which Targets an approved Source reaches (owner or zone admin).
  Future<void> setSourceAccess({
    required String source,
    required SourceTargetAccess access,
  }) async {
    final session = await _freshSession();
    if (session == null) throw StateError('sign in first');
    await _enrollClient.setSourceAccess(
      session: session,
      source: source,
      access: access,
    );
  }

  /// A Target's service access policy and the Sources it applies to.
  /// [catalog]: the Target's services as billing knows them ({id: name}).
  Future<
      ({
        TargetServicePolicy policy,
        Map<String, String> catalog,
        List<TargetServiceSource> sources
      })> targetServices(String target) async {
    final session = await _freshSession();
    if (session == null) throw StateError('sign in first');
    return _enrollClient.targetServices(session: session, target: target);
  }

  /// Save a Target's service access policy (owner, zone admin, Target owner).
  Future<void> setTargetServices(
    String target,
    TargetServicePolicy policy,
  ) async {
    final session = await _freshSession();
    if (session == null) throw StateError('sign in first');
    await _enrollClient.setTargetServices(
      session: session,
      target: target,
      policy: policy,
      catalog: _isThisTarget(target) ? serviceCatalog : null,
    );
  }

  /// This Target's services by permanent ID: {id: name}.
  Map<String, String> get serviceCatalog => {for (final s in services) s.id: s.name};

  bool _isThisTarget(String target) {
    final mine = _registrationState?.verifiedFqhn;
    if (mine == null) return false;
    return TargetFqhn.tryCanonical(target) == TargetFqhn.tryCanonical(mine);
  }

  /// Tell billing which services this Target has, so grants can name their
  /// IDs. Best effort: Targets billing does not manage refuse it.
  Future<void> _reportServiceCatalog() async {
    final fqhn = _registrationState?.verifiedFqhn;
    // Only Enterprise Targets have service policies.
    if (fqhn == null || _userState.enterpriseEntity == null) return;
    final session = await _freshSession();
    if (session == null) return;
    try {
      await _enrollClient.setTargetServiceCatalog(
        session: session,
        target: fqhn,
        catalog: serviceCatalog,
      );
    } catch (e) {
      idrEvent('target.service_catalog_report_failed',
          errorType: 'catalog_report_failed', error: e);
    }
  }

  /// Enterprise root admin: issue the zone CA for [path] under the root and
  /// record it on the local org graph (adding the zone if needed).
  ///
  /// Nothing is added locally unless billing accepted the zone authority.
  Future<EnterpriseZone> createZoneAuthority({
    required List<String> path,
    required String displayName,
  }) async {
    final session = await _freshSession();
    if (session == null) throw StateError('sign in first');
    if (IdrBusinessPlan.fromPlanCode(_userState.planCode) !=
        IdrBusinessPlan.enterprise) {
      throw const IdrTargetException(
        code: IdrTargetErrorCode.configInvalid,
        message: 'Zone certificates are an Enterprise feature.',
      );
    }
    if (path.isEmpty) throw StateError('zone path required');
    final issued = await _enrollment.issueZoneAuthority(
      session: session,
      zone: path.join('.'),
    );
    final zone = await _enterpriseOrg.attachAuthority(
      path: path,
      displayName: displayName,
      ski: issued.ski,
      issuedAt: issued.issuedAt,
    );
    _publishState();
    return zone;
  }

  /// Zones where the signed-in user has a role (from billing): `owner`,
  /// `entityId`, `zones: [{zone, exists, role, membersApprove,
  /// adminsCreateSubzones, key: {ski, status}?}]`.
  Future<Map<String, dynamic>> myZones() async {
    final session = await _freshSession();
    if (session == null) throw StateError('sign in first');
    return _enrollClient.myZones(session: session);
  }

  /// Give [email] a role in [zone]: `admin`, `member`, `none` (remove), or
  /// null (admin if the zone has none yet, else member).
  Future<Map<String, dynamic>> setZoneRole({
    required String zone,
    required String email,
    String? role,
  }) async {
    final session = await _freshSession();
    if (session == null) throw StateError('sign in first');
    return _enrollClient.setZoneRole(
      session: session,
      zone: zone,
      email: email.trim().toLowerCase(),
      role: role,
    );
  }

  /// Block (or unblock) one Source on one Target; it keeps the zone's others.
  Future<Map<String, dynamic>> setTargetBlock({
    required String target,
    required String source,
    bool blocked = true,
  }) async {
    final session = await _freshSession();
    if (session == null) throw StateError('sign in first');
    return _enrollClient.setTargetBlock(
      session: session,
      target: target,
      source: source,
      blocked: blocked,
    );
  }

  Future<Map<String, dynamic>> setZoneSettings({
    required String zone,
    bool? membersApprove,
    bool? adminsCreateSubzones,
  }) async {
    final session = await _freshSession();
    if (session == null) throw StateError('sign in first');
    return _enrollClient.setZoneSettings(
      session: session,
      zone: zone,
      membersApprove: membersApprove,
      adminsCreateSubzones: adminsCreateSubzones,
    );
  }

  /// Zone admin: make [zone]'s key on this machine and ask the root admin to
  /// sign it (or a new sub-zone). `approved` once usable, else `pending`.
  /// [renew]: drop the key held here first (signed for a revoked zone).
  Future<String> requestZoneKey({
    required String zone,
    required String entityId,
    bool renew = false,
  }) async {
    final session = await _freshSession();
    if (session == null) throw StateError('sign in first');
    return _enrollment.requestZoneKey(
      session: session,
      entityId: entityId.trim().toLowerCase(),
      zone: zone,
      renew: renew,
    );
  }

  /// Fetch [zone]'s key if the root signed it: `approved`, `rejected`,
  /// `pending`, or `none` (never asked).
  Future<String> pullZoneKey(String zone) =>
      _enrollment.pullZoneKey(zone.trim().toLowerCase());

  /// Zone keys asked for on this machine and not signed yet.
  Future<List<String>> zoneKeyRequests() => _enrollment.zoneKeyRequests();

  /// Zone CAs whose keys are held on this machine.
  Future<List<ZoneAuthority>> zoneAuthorities() =>
      _enrollment.localZoneAuthorities();

  /// Enterprise root admin: set which services zone [path]'s members may use
  /// (`['*']` = all). Re-signs the zone credential; members don't re-enroll.
  Future<({String zone, List<String> allowedServices, int policyVersion})>
      setZonePolicy({
    required List<String> path,
    required List<String> services,
  }) async {
    final session = await _freshSession();
    if (session == null) throw StateError('sign in first');
    if (IdrBusinessPlan.fromPlanCode(_userState.planCode) !=
        IdrBusinessPlan.enterprise) {
      throw const IdrTargetException(
        code: IdrTargetErrorCode.configInvalid,
        message: 'Zone policies are an Enterprise feature.',
      );
    }
    return _enrollment.setZonePolicy(
      session: session,
      zone: path.join('.'),
      services: services,
    );
  }

  /// The org's active zone authorities as billing records them.
  Future<List<Map<String, dynamic>>> fetchZoneAuthorities() async {
    final session = await _freshSession();
    if (session == null) throw StateError('sign in first');
    return _enrollClient.listDelegates(session: session);
  }

  /// Account owner (Personal or Enterprise): issued credentials as billing
  /// records them, with owner, seat status and seat funding.
  Future<List<Map<String, dynamic>>> listCredentials() async {
    final session = await _freshSession();
    if (session == null) throw StateError('sign in first');
    return _enrollClient.listCredentials(session: session);
  }

  /// [listCredentials] plus the org's seat usage `{limit, used, funding}`
  /// (null from older billing).
  Future<
      ({
        List<Map<String, dynamic>> credentials,
        Map<String, dynamic>? seats,
      })> credentialList() async {
    final session = await _freshSession();
    if (session == null) throw StateError('sign in first');
    return _enrollClient.credentialList(session: session);
  }

  /// Account owner (Personal or Enterprise): revoke a credential by [ski] and
  /// release its machine seat (idempotent; a retry frees a seat still held).
  /// Its next Presence session is denied. Refuses this machine's root CA.
  Future<({String ski, String status, String reason})> revokeCredential(
    String ski, {
    String? reason,
  }) async {
    final session = await _freshSession();
    if (session == null) throw StateError('sign in first');
    final root = await _identity.loadAdminCa();
    if (root != null && root['issuerSki'] == ski) {
      throw ArgumentError('That is this machine\'s root CA; revoking it '
          'would cut off the whole org.');
    }
    final r = await _enrollClient.revokeCredential(
      session: session,
      ski: ski,
      reason: reason,
    );
    return (
      ski: r['ski'] as String? ?? ski,
      status: r['status'] as String? ?? 'revoked',
      reason: r['reason'] as String? ?? reason ?? 'other',
    );
  }

  /// Enterprise root admin: revoke zone [path]'s certificate. Its members
  /// are denied from their next session. The local zone CA key is dropped,
  /// so `createZoneAuthority` issues a fresh one; the zone itself stays.
  Future<({String ski, String status, String reason})> revokeZone(
    List<String> path, {
    String? reason,
  }) async {
    final key = path.join('.');
    String? ski;
    for (final z in enterpriseZones) {
      if (z.pathKey == key) ski = z.authoritySki;
    }
    ski ??= (await _identity.loadZoneCa(key))?['ski'] as String?;
    if (ski == null) {
      for (final z in await fetchZoneAuthorities()) {
        if (z['zone'] == key) ski = z['ski'] as String?;
      }
    }
    if (ski == null) throw ArgumentError('No certificate for zone $key.');
    final result = await revokeCredential(ski, reason: reason);
    await _identity.deleteZoneCa(key);
    await _enterpriseOrg.detachAuthority(path);
    _publishState();
    return result;
  }

  /// Device: poll enroll-pull using stored pull token.
  /// Returns `approved`, `rejected`, or `pending`.
  Future<String> refreshEnrollmentPull() async {
    final token = _registrationState?.enrollPullToken;
    if (token == null) return 'pending';
    return _tryPullEnrollment(token);
  }

  Future<String> _tryPullEnrollment(String pullToken) async {
    final result = await _enrollment.pull(
      pullToken: pullToken,
      registration: _registrationState,
      onRegistrationUpdated: (next) async {
        _registrationState = next;
        _publishState();
      },
    );
    // Active now: billing needs the catalog before any name-based zone
    // ceiling can map to this Target's service IDs (fail closed otherwise).
    if (result == 'approved') unawaited(_reportServiceCatalog());
    return result;
  }

  /// Clear local Target enroll wait after reject (admin dual-role reset).
  Future<void> clearPendingTargetEnrollment() async {
    _registrationState =
        await _enrollment.clearPendingTargetEnrollment(_registrationState);
    _publishState();
  }

  /// Signed, complete machine credential for minting; null when enrollment is needed.
  Future<Map<String, dynamic>?> _signedCredential(
    IdrTargetRegistration reg,
    Ed25519KeyMaterial machine,
  ) async {
    final identity = await idrTimed('machine_identity_load', _identity.loadMachineIdentity);
    var credential = Map<String, dynamic>.from(
      (identity?['credential'] as Map?)?.cast<String, dynamic>() ?? {},
    );
    if (credential.isEmpty || credential['ski'] == null) return null;
    credential['host'] = reg.verifiedFqhn;
    credential['publicJwk'] ??= machine.publicJwk;
    credential['entityId'] ??= reg.entityId;
    final signed = await idrTimed('credential_sign', () => _enrollment.ensureSignedMachineCredential(credential));
    if (!identical(signed, credential)) {
      credential = signed;
      await _identity.saveMachineIdentity(
        privatePem: machine.privatePem,
        publicB64url: machine.publicB64url,
        publicJwk: machine.publicJwk,
        credential: credential,
        fqhn: reg.verifiedFqhn,
        ski: credential['ski'] as String?,
      );
    }
    return EnrollmentManager.isCompleteMachineCredential(credential) ? credential : null;
  }

  /// A running profile agent this app attached to (started earlier, or by
  /// another app that has since quit): mint now and keep its token fresh,
  /// unless another app already refreshes it. Without this nobody refreshes,
  /// and the agent's next restart or re-registration fails on an expired JWT.
  Future<void> _adoptRefresh() async {
    final reg = _registrationState;
    if (profile == null || reg == null || _entitlement.refreshing) return;
    final session = await _freshSession();
    if (session == null || !await _holdRefresh()) return;
    final crypto = _requireCrypto();
    final machine = await _identity.ensureMachineKey(crypto);
    final targetId = await _identity.ensureTargetIdentity(crypto);
    final credential = await _signedCredential(reg, machine);
    if (credential == null) return;
    try {
      await idrTimed('entitlement_mint', () => _entitlement.mint(
            credential: credential,
            privatePem: machine.privatePem,
            targetIdentityB64url: targetId.publicB64url,
            sessionCookie: session.sessionCookie,
          ));
    } catch (e) {
      idrEvent('entitlement.agent_token.failed', errorType: 'agent_token_failed', error: e);
      if (_isTrialExpired(e)) await _onTrialExpired(e as IdrTargetException);
      return;
    }
    if (_attention?.code == IdrTargetErrorCode.trialExpired) _setAttention(null);
    await _agent.applyFreshEntitlement(_entitlement.entitlement!);
    _entitlement.startRefresher(
      credential: credential,
      privatePem: machine.privatePem,
      targetIdentityB64url: targetId.publicB64url,
      sessionCookie: session.sessionCookie,
      onRefreshed: _agent.applyFreshEntitlement,
      onTrialExpired: (e) => unawaited(_onTrialExpired(e)),
    );
  }

  static bool _isTrialExpired(Object e) =>
      e is IdrTargetException && e.code == IdrTargetErrorCode.trialExpired;

  /// The trial ended: stop refreshing, keep the agent and all configuration
  /// (P2P sessions opened before the end continue; Presence admits nothing
  /// new), show the message, and recheck every 15 minutes. A purchase
  /// converts the trial, the recheck's mint succeeds and the agent gets a
  /// fresh token (or starts, when it never did).
  Future<void> _onTrialExpired(IdrTargetException e) async {
    _entitlement.stop();
    _setAttention(IdrTargetAttention(code: e.code, message: e.message));
    _trialRecheck?.cancel();
    _trialRecheck = Timer(trialRecheckInterval, () {
      _trialRecheck = null;
      unawaited(_agentStatus == AgentRuntimeStatus.running
          ? _adoptRefresh()
          : _continueAfterRegistration());
    });
  }

  Future<void> _continueAfterRegistration() async {
    final session = await _freshSession();
    final reg = _registrationState;
    if (session == null || reg == null) {
      idrLog('continue: stop — missing session/registration');
      return;
    }

    _setStatus(IdrTargetStatus.enrolling);
    final crypto = _requireCrypto();
    final machine = await idrTimed('machine_key', () => _identity.ensureMachineKey(crypto));
    final targetId = await idrTimed('target_identity', () => _identity.ensureTargetIdentity(crypto));
    final credential = await _signedCredential(reg, machine);
    if (credential == null) {
      idrLog('continue: stop — machine credential incomplete (enroll required)');
      _setAttention(const IdrTargetAttention(
        code: IdrTargetErrorCode.enrollmentRequired,
        message: IdrTargetMessages.enrollmentRequired,
      ));
      return;
    }

    _setStatus(IdrTargetStatus.authenticating);
    try {
      await idrTimed('entitlement_mint', () => _entitlement.mint(
            credential: credential,
            privatePem: machine.privatePem,
            targetIdentityB64url: targetId.publicB64url,
            sessionCookie: session.sessionCookie,
          ));
    } catch (e) {
      idrEvent('entitlement.agent_token.failed', errorType: 'agent_token_failed', error: e);
      if (_isTrialExpired(e)) {
        await _onTrialExpired(e as IdrTargetException);
        return;
      }
      _setAttention(IdrTargetErrors.attentionFor(
        e,
        apiBase: config.controlPlaneBase,
        fallbackCode: IdrTargetErrorCode.enrollmentRequired,
        context: 'entitlement',
      ));
      return;
    }

    final ent = _entitlement.entitlement!;
    if (ent.targetFqhn != null && ent.targetFqhn != reg.verifiedFqhn) {
      idrLog(
        'continue: stop — FQHN mismatch jwt=${ent.targetFqhn} '
        'reg=${reg.verifiedFqhn}',
      );
      _setAttention(IdrTargetAttention(
        code: IdrTargetErrorCode.fqhnUnverified,
        message: IdrTargetMessages.fqhnUnverified(
          ent.targetFqhn!,
          reg.verifiedFqhn,
        ),
      ));
      return;
    }

    void startRefresher() => _entitlement.startRefresher(
          credential: credential,
          privatePem: machine.privatePem,
          targetIdentityB64url: targetId.publicB64url,
          sessionCookie: session.sessionCookie,
          onRefreshed: _agent.applyFreshEntitlement,
          onTrialExpired: (e) => unawaited(_onTrialExpired(e)),
        );
    _refreshRetry?.cancel();
    if (await _holdRefresh()) {
      startRefresher();
    } else {
      // The other app refreshes this profile; take over if it goes away.
      _refreshRetry = Timer.periodic(const Duration(seconds: 60), (t) async {
        if (await _holdRefresh()) {
          t.cancel();
          startRefresher();
        }
      });
    }

    await idrTimed('tls', ensureTls);
    idrEvent('target.agent.launching');
    await idrTimed('agent_start', _startAgent);
  }

  /// Phase 1: skip leaf for native `*.idr.to`. Phase 2: Entity-CA when enabled.
  Future<void> ensureTls() async {
    final reg = _registrationState;
    final session = await _freshSession();
    if (reg == null) return;

    _setStatus(IdrTargetStatus.securingTls);
    final crypto = _requireCrypto();
    final certDir = config.tls.certDir ?? p.join(configDir.path, 'certs');
    _certs = CertificateManager(
      crypto: crypto,
      terminator: config.tls.terminator,
      certDir: certDir,
      apiBaseUrl: config.controlPlaneBase,
    );

    if (_certs!.isNativeIdrFqhn(reg.verifiedFqhn) &&
        !config.tls.enableEntityCaLeaf) {
      final s = await _certs!.ensurePhase1Native(reg.verifiedFqhn);
      _setTls(s);
      return;
    }

    if (config.tls.enableEntityCaLeaf && session != null) {
      try {
        var pem = await _identity.loadTlsPrivatePem();
        if (pem == null || pem.isEmpty) {
          final mat = crypto.generateEd25519();
          pem = mat.privatePem;
          await _identity.saveTlsPrivatePem(pem);
        }
        final s = await _certs!.ensureEntityCaLeaf(
          session: session,
          registration: reg,
          privatePem: pem,
        );
        _setTls(s);
      } catch (e) {
        _setTls(IdrTlsStatus.needsAttention);
        _setAttention(_certs!.attentionForError(e));
      }
      return;
    }

    _setTls(IdrTlsStatus.notRequired);
  }

  Future<void> _startAgent() async {
    final reg = _registrationState;
    final session = await _freshSession();
    final ent = _entitlement.entitlement;
    if (reg == null || session == null || ent == null) {
      idrLog(
        'startAgent: stop — reg=${reg != null} session=${session != null} '
        'ent=${ent != null}',
      );
      return;
    }
    // The GUI and `idr` share this Target: only one of them runs its agent.
    // (A profile agent is shared instead: its launcher attaches to it.)
    if (profile == null && await agentRunningElsewhere()) {
      idrLog('startAgent: stop — target-agent already running (GUI or idr)');
      _setAttention(const IdrTargetAttention(
        code: IdrTargetErrorCode.agentAlreadyRunning,
        message: IdrTargetMessages.agentAlreadyRunning,
      ));
      return;
    }

    idrLog(
      'startAgent: fqhn=${reg.verifiedFqhn} discovery=${config.discoveryUrl}',
    );
    final targetId = await _identity.ensureTargetIdentity(_requireCrypto());
    await _agent.start(
      verifiedFqhn: reg.verifiedFqhn,
      usingParty: session.email,
      entitlement: ent,
      services: services,
      targetIdentityPem: targetId.privatePem,
      targetIdentityPublicB64url: targetId.publicB64url,
      dpIdentityJson: await _identity.loadAgentDeviceIdentityJson(),
      ensureFreshEntitlement: _entitlement.ensureFresh,
    );
    idrLog('startAgent: agent status=${_agent.status}');
  }

  /// Profile mode: show this profile's agent when the other app starts it
  /// after we did (no-op while attached). False when none runs.
  Future<bool> attachAgent() async {
    final ok = profile != null && _registrationState != null && await _agent.attachIfRunning();
    if (ok) unawaited(_adoptRefresh());
    return ok;
  }

  /// Whether a target-agent this SDK did not start (e.g. `idr start` while the
  /// GUI is open) already answers on its local IPC. False while ours runs.
  /// ponytail: the IPC endpoint exists only with file transfer on; with it
  /// off a second agent isn't detected.
  Future<bool> agentRunningElsewhere() async {
    if (_agent.status != AgentRuntimeStatus.stopped) return false;
    final ipc = AgentIpc(
      agent: 'target-agent',
      dataDir: p.join(configDir.path, 'transfers'),
    );
    try {
      await ipc.call({'cmd': 'peers'});
      return true;
    } on AgentIpcException catch (e) {
      // Another account holds the endpoint: our agent couldn't serve either.
      return e.kind == 'agent_untrusted';
    } catch (_) {
      return false;
    } finally {
      await ipc.close();
    }
  }

  /// Verified custom domains for [targetFqhn]; empty (ACME off) when billing
  /// can't say, so a billing hiccup never blocks the agent.
  Future<List<String>> _verifiedCustomDomains(String targetFqhn) async {
    final session = await _freshSession();
    if (session == null) return const [];
    try {
      final domains = await _customDomainClient.verifiedDomains(
        session: session,
        targetFqhn: targetFqhn,
      );
      if (domains.isNotEmpty) idrLog('agent: ACME for $domains');
      return domains;
    } catch (e) {
      idrLog('agent: no custom domains for ACME ($e)');
      return const [];
    }
  }

  // ---------------------------------------------------------------------------
  // Custom domains (customer CNAME → this Target; Let's Encrypt via the agent)
  // ---------------------------------------------------------------------------

  Future<({IdrAuthSession session, String fqhn})> _registeredTarget() async {
    final session = await _freshSession();
    if (session == null) throw StateError('sign in first');
    final fqhn = registration?.verifiedFqhn;
    if (fqhn == null || fqhn.isEmpty) {
      throw StateError('register this machine as a Target first');
    }
    return (session: session, fqhn: fqhn);
  }

  /// Add [domain] to this Target. Billing returns the CNAME target to give
  /// the customer and the first check result. Owners / admins of the bound org.
  Future<CustomDomain> addCustomDomain(String domain) async {
    final t = await _registeredTarget();
    return _customDomainClient.add(
      session: t.session,
      targetFqhn: t.fqhn,
      domain: domain,
    );
  }

  /// This Target's custom domains (removed ones left out).
  Future<List<CustomDomain>> customDomains() async {
    final t = await _registeredTarget();
    return _customDomainClient.list(session: t.session, targetFqhn: t.fqhn);
  }

  /// Check [domain]'s CNAME now. A newly verified domain gets its certificate
  /// on the agent's next start.
  Future<CustomDomain> verifyCustomDomain(String domain) async {
    final d = await _customDomainNamed(domain);
    return _customDomainClient.verify(
        session: (await _registeredTarget()).session, id: d.id);
  }

  Future<CustomDomain> removeCustomDomain(String domain) async {
    final d = await _customDomainNamed(domain);
    return _customDomainClient.remove(
        session: (await _registeredTarget()).session, id: d.id);
  }

  Future<CustomDomain> _customDomainNamed(String domain) async {
    final want = domain.trim().toLowerCase().replaceAll(RegExp(r'\.$'), '');
    for (final d in await customDomains()) {
      if (d.domain == want) return d;
    }
    throw CustomDomainException(
        404, 'NOT_FOUND', '$want is not on this Target.');
  }

  /// The agent's Let's Encrypt status for [domain] (null before its first try).
  AcmeDomainStatus? acmeStatus(String domain) {
    final file =
        File(p.join(acmeCertDir(configDir), domain, 'acme-status.json'));
    if (!file.existsSync()) return null;
    try {
      return AcmeDomainStatus.fromJson(
        jsonDecode(file.readAsStringSync()) as Map<String, dynamic>,
      );
    } catch (_) {
      return null;
    }
  }

  /// Stop serving. A profile agent stops for every app using it (an
  /// intentional stop: nobody restarts it).
  Future<void> stop() async {
    _trialRecheck?.cancel();
    _trialRecheck = null;
    await _agent.stop();
    _entitlement.stop();
    await _releaseRefresh();
    _agentStatus = AgentRuntimeStatus.stopped;
    _setStatus(IdrTargetStatus.stopped);
  }

  /// Non-blocking: true if this app now refreshes the profile's token.
  Future<bool> _holdRefresh() async {
    if (profile == null || _refreshHold != null) return true;
    final raf = await File(p.join(profile!.profile.dir, 'refresh.lock')).open(mode: FileMode.append);
    try {
      await raf.lock(FileLock.exclusive, 0, 1);
      _refreshHold = raf;
      return true;
    } on FileSystemException {
      await raf.close();
      return false;
    }
  }

  Future<void> _releaseRefresh() async {
    _refreshRetry?.cancel();
    _refreshRetry = null;
    final raf = _refreshHold;
    _refreshHold = null;
    try {
      await raf?.unlock(0, 1);
    } catch (_) {}
    await raf?.close();
  }

  /// Release this app's hold. A profile agent keeps running for the other
  /// app (or until its idle grace / keep flag says otherwise); today's child
  /// agent stops with the app.
  Future<void> dispose() async {
    await transfers.close();
    if (profile == null) {
      await stop();
    } else {
      _entitlement.stop();
      await _releaseRefresh();
    }
    await _agent.dispose();
    await _authClient.dispose();
    if (_ownsApiHttp) _apiHttp.close();
    await _statusCtrl.close();
    await _attentionCtrl.close();
    await _tlsCtrl.close();
    await _stateCtrl.close();
  }
}
