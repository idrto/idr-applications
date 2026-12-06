/// Production-ready Target Agent facade for IDR.
///
/// Manages SSO, entity/host registration (API-verified FQHN), DP entitlement
/// JWT, phased TLS, and `target-agent` lifecycle. Developers observe
/// [IdrTargetStatus] / [IdrTargetAttention] instead of handling routine errors.
library idr_target;

export 'package:idr_dp_ffi/idr_dp_ffi.dart' show dnsFqhn;
export 'package:idr_session/idr_session.dart' show TargetFqhn;

export 'package:two_key_dart_sdk/two_key_headless.dart'
    show
        BillingAuthClient,
        BillingAuthException,
        BillingAuthStorage,
        OrgInvitation,
        OrgMember,
        LoopbackAuthSessionLauncher,
        SecureBillingAuthStorage;

export 'src/auth/auth.dart';
export 'src/auth/user_state.dart';
export 'src/config.dart';
export 'src/crypto/idr_crypto.dart';
export 'src/crypto/dp/idr_dp_crypto.dart';
export 'src/enterprise/enterprise_fqhn.dart';
export 'src/enterprise/enterprise_org_manager.dart';
export 'src/enterprise/enterprise_org_models.dart';
export 'src/enterprise/enterprise_org_store.dart';
export 'src/errors/errors.dart';
export 'src/entitlement/billing_commerce.dart' show TrialOffer;
export 'src/idr_target.dart';
export 'src/plan/business_plan.dart';
// Profiles: one agent per account and role (ADR-0020).
export 'src/profiles/agent_control.dart'
    show AgentControlException, AgentLease, AgentStatus, ProfileAgentClient, profileAgentName;
export 'src/profiles/agent_launcher.dart';
export 'src/profiles/legacy_agent.dart' show LegacyAgent, LegacyAgentRunning, findLegacyAgent, stopLegacyAgent;
export 'src/profiles/profile_registry.dart';
export 'src/profiles/profile_selection.dart';
export 'src/profiles/target_profiles.dart';
export 'src/agent/toml_writer.dart' show ProfileAgentToml;
export 'src/plan/role_availability.dart';
export 'src/registration/custom_domain_client.dart'
    show AcmeDomainStatus, CustomDomain, CustomDomainException;
export 'src/registration/ca_backup_manager.dart'
    show CaBackupException, CaBackupHeader, caBackupMessage;
export 'src/registration/enrollment_models.dart';
export 'src/registration/registration.dart';
export 'src/services/exposable_services.dart';
export 'src/services/port_scanner.dart';
export 'src/services/scan_hit.dart';
export 'src/services/service_entry.dart';
export 'src/services/service_presets.dart';
export 'src/services/services_manager.dart';
export 'src/state/agent_runtime_status.dart';
export 'src/state/enrollment_snapshot.dart';
export 'src/state/ready_step.dart';
export 'src/state/target_state.dart';
export 'src/status.dart';
export 'src/tls/tls_status.dart';
export 'src/tls/terminator.dart';
export 'src/transfer/target_transfers.dart';
