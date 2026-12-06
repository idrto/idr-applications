import 'package:idr_session/idr_session.dart';
import 'package:two_key_dart_sdk/two_key_headless.dart';

import '../errors.dart';
import '../internal/logging.dart';
import 'login_options.dart';
import 'session_store.dart';

/// Auth workflows over the billing SDK [BillingAuthClient]. Holds no Target status.
class AuthManager {
  AuthManager({
    required BillingAuthClient client,
    required SessionStore store,
    required LoopbackAuthSessionLauncher launcher,
  })  : _client = client,
        _store = store,
        _launcher = launcher;

  final BillingAuthClient _client;
  final SessionStore _store;
  final LoopbackAuthSessionLauncher _launcher;

  IdrLoginOptions? loginOptions;

  /// The last token refresh failure and when it happened. Billing is not asked again
  /// within [refreshBackoff] of a failure: on Windows each refused connection costs ~2 s,
  /// and start-up used to pay it twice (restore, then the subscription step).
  Object? lastRefreshError;
  DateTime? _lastRefreshFailedAt;
  static const refreshBackoff = Duration(seconds: 30);

  bool get refreshRecentlyFailed =>
      _lastRefreshFailedAt != null && DateTime.now().difference(_lastRefreshFailedAt!) < refreshBackoff;

  /// Reuse an unexpired API token; refresh expired/legacy sessions from Auth.
  /// Billing still validates the token and subscription on startup.
  Future<IdrAuthSession?> restore() async {
    final saved = await _store.loadSession();
    if (saved == null) return null;
    if (saved.accessExpiresAt != null && !saved.accessTokenLikelyExpired) {
      return saved;
    }
    if (refreshRecentlyFailed) return saved;
    final clock = Stopwatch()..start();
    try {
      final fresh = await _mint() ?? saved;
      lastRefreshError = null;
      _lastRefreshFailedAt = null;
      idrEvent('auth.token.refreshed', attrs: {'duration_ms': clock.elapsedMilliseconds});
      return fresh;
    } catch (e) {
      // Never clear here — wiping on refresh failure forced SignIn every launch.
      lastRefreshError = e;
      _lastRefreshFailedAt = DateTime.now();
      idrEvent('auth.token.refresh_failed', attrs: {'duration_ms': clock.elapsedMilliseconds}, errorType: 'token_refresh_failed', error: e);
      return saved;
    }
  }

  Future<IdrAuthSession> signInWithGoogle() async {
    try {
      final session = await signInLoopback(client: _client, launcher: _launcher);
      if (session == null) {
        throw const IdrTargetException(
          code: IdrTargetErrorCode.networkUnavailable,
          message: IdrTargetErrorMessages.signInTimeout,
        );
      }
      await _store.saveSession(session);
      return session;
    } on BillingAuthException catch (e) {
      throw _toTarget(e, IdrTargetErrorCode.authRequired);
    }
  }

  Future<void> signOut() async {
    try {
      await _client.signOut();
    } on BillingAuthException {
      // Local sign-out still proceeds when the server is unreachable.
    }
    await forgetSession();
  }

  /// Drop this device's session without calling `/sign-out`: billing's
  /// sign-out ends every session of the account (other profiles, `idr`).
  // ponytail: the dropped session row stays on the server until its TTL;
  // revoke it with `/revoke-session` once the billing SDK exposes that.
  Future<void> forgetSession() async {
    await _client.clearLocalAuthSession();
    await _store.clearSession();
  }

  /// Configured sign-in methods (`GET /api/auth/.well-known/oauth-providers`).
  Future<IdrLoginOptions> fetchLoginOptions({
    required String apiBase,
    bool force = false,
  }) async {
    if (!force && loginOptions != null) return loginOptions!;
    try {
      final options =
          IdrLoginOptions.fromDiscovery(await _client.fetchOAuthProviders());
      if (options.isEmpty) {
        throw const IdrTargetException(
          code: IdrTargetErrorCode.configInvalid,
          message: IdrTargetErrorMessages.noLoginProviders,
        );
      }
      loginOptions = options;
      return options;
    } on IdrTargetException {
      rethrow;
    } catch (e) {
      final attention = IdrTargetErrors.attentionFor(
        e,
        apiBase: apiBase,
        fallbackCode: IdrTargetErrorCode.configInvalid,
        context: 'login-options',
      );
      throw IdrTargetException(
        code: attention.code,
        message: attention.message,
        cause: e,
      );
    }
  }

  void clearLoginOptions() => loginOptions = null;

  /// Bind the session to org [slug] (`me` = personal) and re-mint the API JWT
  /// so billing calls are scoped to that org.
  Future<({IdrAuthSession session, String slug, String name, String role})>
      bindOrganization(String slug) async {
    try {
      final org = await _client.bindOrganization(slug: slug);
      final session = await _mint();
      if (session == null) {
        throw const IdrTargetException(
          code: IdrTargetErrorCode.authRequired,
          message: IdrTargetErrorMessages.authRequired,
        );
      }
      return (
        session: session,
        slug: org.slug,
        name: org.name,
        role: org.role,
      );
    } on BillingAuthException catch (e) {
      throw _toTarget(e, IdrTargetErrorCode.authInvalid);
    }
  }

  /// Create an organization the signed-in user owns; returns its slug.
  Future<String> createOrganization({
    required String name,
    required String slug,
  }) async {
    try {
      return await _client.createOrganization(name: name, slug: slug);
    } on BillingAuthException catch (e) {
      throw _toTarget(e, IdrTargetErrorCode.authInvalid);
    }
  }

  Future<List<OrgMember>> listOrganizationMembers() =>
      _org(() => _client.listOrganizationMembers());

  Future<List<OrgInvitation>> listOrganizationInvitations() =>
      _org(() => _client.listOrganizationInvitations());

  Future<void> inviteOrganizationMember({
    required String email,
    String role = 'member',
    int? expiresInDays,
  }) =>
      _org(() => _client.inviteOrganizationMember(
          email: email, role: role, expiresInDays: expiresInDays));

  Future<void> updateOrganizationMemberRole({
    required String memberId,
    required String role,
  }) =>
      _org(() => _client.updateOrganizationMemberRole(
            memberId: memberId,
            role: role,
          ));

  Future<void> removeOrganizationMember({required String memberIdOrEmail}) =>
      _org(() =>
          _client.removeOrganizationMember(memberIdOrEmail: memberIdOrEmail));

  Future<T> _org<T>(Future<T> Function() run) async {
    try {
      return await run();
    } on BillingAuthException catch (e) {
      throw _toTarget(e, IdrTargetErrorCode.authInvalid);
    }
  }

  Future<IdrAuthSession?> _mint() async {
    final session = await mintIdrSession(_client);
    if (session == null) return null;
    await _store.saveSession(session);
    return session;
  }

  static IdrTargetException _toTarget(
    BillingAuthException e,
    IdrTargetErrorCode fallback,
  ) =>
      IdrTargetException(
        code: IdrTargetErrorCode.tryParse(e.code ?? '') ?? fallback,
        message: e.message,
        cause: e,
      );
}
