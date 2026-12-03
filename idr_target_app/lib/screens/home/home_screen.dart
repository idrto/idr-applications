import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:idr_target/idr_target.dart';

import '../../target/target_controller.dart';
import '../../target/target_env.dart';
import '../../ui/index.dart';
import '../../widgets/common.dart';
import '../ca_backup_screens.dart';
import '../flow_screens.dart';
import 'approvals_section.dart';
import 'report_issue_card.dart';
import 'domains_section.dart';
import 'org_section.dart';
import 'services_section.dart';
import 'transfers_section.dart';


class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.controller});

  final TargetController controller;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  String _section = 'overview';
  int _pending = 0;
  bool _approver = false;
  Timer? _timer;

  TargetController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    _tick();
    _timer = Timer.periodic(const Duration(minutes: 5), (_) => _tick());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  /// Keeps the approvals badge fresh and polls a Target waiting for its admin.
  Future<void> _tick() async {
    await c.pollEnrollment();
    if (c.registration == null && !c.isAdminMachine) return;
    try {
      final approver = await c.isApprover();
      final pending = approver ? (await c.pendingRequests()).length : 0;
      if (mounted) {
        setState(() {
          _approver = approver;
          _pending = pending;
        });
      }
    } catch (_) {
      // Billing unreachable: keep the last known count.
    }
  }

  @override
  Widget build(BuildContext context) {
    final plan = c.plan;
    final s = c.session;
    final reg = c.registration;
    final items = <IdrDashItem>[
      const IdrDashItem('overview', 'Overview', Icons.dashboard_outlined),
      const IdrDashItem('services', 'Services', Icons.dns_outlined),
      const IdrDashItem('transfers', 'Transfers', Icons.swap_vert_outlined),
      if (_approver)
        IdrDashItem(
          'approvals',
          'Approvals',
          Icons.verified_user_outlined,
          badge: _pending,
        ),
      if (plan == IdrBusinessPlan.serviceProvider) ...const [
        IdrDashItem('tenants', 'Tenants', Icons.apartment_outlined),
        IdrDashItem('domains', 'Custom domains', Icons.language),
      ],
      if (plan == IdrBusinessPlan.enterprise)
        const IdrDashItem(
          'organization',
          'Organization',
          Icons.account_tree_outlined,
        ),
    ];
    final body = switch (_section) {
      'services' => ServicesSection(
        controller: c,
        onRegister: () => setState(() => _section = 'overview'),
      ),
      'transfers' => TransfersSection(transfers: c.target.transfers),
      'approvals' => ApprovalsSection(controller: c, onChanged: _tick),
      'tenants' => TenantsSection(controller: c),
      'domains' => DomainsSection(controller: c),
      'organization' => OrganizationSection(controller: c),
      'billing' => BillingSection(
        controller: c,
        onManageDevices: _approver
            ? () => setState(() => _section = 'approvals')
            : plan == IdrBusinessPlan.enterprise
            ? () => setState(() => _section = 'organization')
            : null,
      ),
      'diagnostics' => const DiagnosticsSection(),
      'ca-backup' => CaBackupSection(controller: c),
      _ => OverviewSection(
        controller: c,
        onGoto: (id) => setState(() => _section = id),
        pendingApprovals: _approver ? _pending : null,
      ),
    };
    return BusyOverlay(
      controller: c,
      child: IdrDashboard(
        title: 'Target',
        tag: plan?.title ?? 'Desktop',
        barTrailing: ProfileSwitcher(
          email: s?.email,
          org: c.org?.name,
          onSignOut: c.busy ? null : () => _confirmSignOut(context),
        ),
        navTitle: reg?.hostLabel ?? 'This device',
        navIcon: Icons.desktop_windows_outlined,
        navSubtitle: c.isAdminMachine ? 'Admin device' : 'Target device',
        // Unregistered admin: the CA is what this device does, and it's up.
        navDot: reg == null && c.isAdminMachine
            ? IdrColors.online
            : IdrStatusStyle.of(_statusOf(c)).color,
        nav: [
          IdrDashGroup('Target', items),
          IdrDashGroup('Account', [
            const IdrDashItem('billing', 'Billing', Icons.credit_card_outlined),
            // Service Provider machines hold no CA (ADR-0021).
            if (c.holdsCa || plan != IdrBusinessPlan.serviceProvider)
              IdrDashItem(
                'ca-backup',
                'CA backup',
                Icons.key_outlined,
                badge: c.caBackupDue ? 1 : 0,
              ),
            const IdrDashItem(
              'diagnostics',
              'Diagnostics',
              Icons.monitor_heart_outlined,
            ),
          ]),
        ],
        section: _section,
        onSection: (id) => setState(() => _section = id),
        userInitial: s == null || s.email.isEmpty
            ? null
            : s.email[0].toUpperCase(),
        userLabel: s?.email,
        orgLabel: c.org?.name,
        footer: IdrButton(
          label: 'Sign out',
          variant: IdrButtonVariant.ghost,
          size: IdrButtonSize.sm,
          icon: Icons.logout,
          onPressed: c.busy ? null : () => _confirmSignOut(context),
        ),
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ErrorBanner(
              controller: c,
              // The error stays on screen, so the user still sees why.
              onBuyPlan: _section == 'billing'
                  ? null
                  : () => setState(() => _section = 'billing'),
            ),
            if (c.caBackupDue && _section != 'ca-backup') ...[
              _CaBackupBanner(
                onBackUp: () => setState(() => _section = 'ca-backup'),
              ),
              const SizedBox(height: 12),
            ],
            body,
          ],
        ),
      ),
    );
  }

  Future<void> _confirmSignOut(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Sign out?'),
        content: const Text(
          'This stops the agent and forgets this machine\'s host registration and bound organization. '
          'Registering again needs a new approval.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Sign out'),
          ),
        ],
      ),
    );
    if (ok == true) await c.signOut();
  }
}

IdrStatus _statusOf(TargetController c) {
  if (c.awaitingApproval) return IdrStatus.warning;
  if (c.agentElsewhere) return IdrStatus.online;
  return switch (c.state.status) {
    IdrTargetStatus.running => IdrStatus.online,
    IdrTargetStatus.starting ||
    IdrTargetStatus.enrolling ||
    IdrTargetStatus.authenticating ||
    IdrTargetStatus.securingTls ||
    IdrTargetStatus.registering => IdrStatus.connecting,
    IdrTargetStatus.reconnecting ||
    IdrTargetStatus.needsAttention => IdrStatus.warning,
    IdrTargetStatus.failed => IdrStatus.offline,
    _ => IdrStatus.inactive,
  };
}

/// The device card's state: Running, Connecting, Stopped, Disconnected,
/// Registration required, plus approval and attention states.
({String label, String body, Color color, IconData? icon}) _deviceState(TargetController c) {
  if (c.registration == null) {
    return (label: 'Registration required', body: 'This device is not registered as a Target.', color: IdrColors.zinc500, icon: Icons.desktop_windows_outlined);
  }
  if (c.awaitingApproval) {
    return (label: 'Awaiting approval', body: c.isAdminMachine ? 'Approve this device under Approvals.' : 'Waiting for an admin to approve this device.', color: IdrColors.amber600, icon: Icons.hourglass_empty);
  }
  if (c.agentElsewhere) {
    return (label: 'Running', body: 'Running from the idr command line.', color: IdrColors.green600, icon: null);
  }
  return switch (c.state.status) {
    IdrTargetStatus.running => (label: 'Running', body: 'Running and ready for configured services.', color: IdrColors.green600, icon: null),
    IdrTargetStatus.starting ||
    IdrTargetStatus.enrolling ||
    IdrTargetStatus.authenticating ||
    IdrTargetStatus.securingTls ||
    IdrTargetStatus.registering => (label: 'Connecting', body: 'Establishing connectivity with IDR.', color: IdrColors.accent, icon: null),
    IdrTargetStatus.reconnecting => (label: 'Disconnected', body: 'The agent is running but cannot reach the IDR Relay. Retrying.', color: IdrColors.amber600, icon: Icons.wifi_off),
    IdrTargetStatus.needsAttention => (label: 'Needs attention', body: c.state.attention?.message ?? 'The agent needs attention.', color: IdrColors.amber600, icon: Icons.error_outline),
    IdrTargetStatus.failed => (label: 'Stopped', body: 'The agent stopped after an error. Start it again.', color: IdrColors.red600, icon: null),
    _ => (label: 'Stopped', body: 'Start the Target to make this device available.', color: IdrColors.zinc400, icon: null),
  };
}

String _tlsLabel(IdrTlsStatus t) => switch (t) {
  IdrTlsStatus.relayTerminated => 'Handled by the Relay',
  IdrTlsStatus.notRequired => 'Not required',
  IdrTlsStatus.pending => 'Pending',
  IdrTlsStatus.issuing => 'Issuing',
  IdrTlsStatus.ready => 'Ready',
  IdrTlsStatus.renewing => 'Renewing',
  IdrTlsStatus.needsAttention => 'Needs attention',
};

class OverviewSection extends StatelessWidget {
  const OverviewSection({
    super.key,
    required this.controller,
    required this.onGoto,
    this.pendingApprovals,
  });

  final TargetController controller;
  final ValueChanged<String> onGoto;

  /// Pending enrollment requests; null when this user can't approve.
  final int? pendingApprovals;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final reg = c.registration;
    final a = c.state.attention;
    final agentMissing = resolveAgentBinary() == null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const IdrPageHeader(title: 'Overview', subtitle: 'Manage this device and its connectivity.'),
        if (agentMissing) ...[
          IdrAlert(
            tone: IdrTone.error,
            title: 'target-agent was not found',
            message: 'Build it (cargo build --release -p target-agent --features webrtc), put it next to this app, or set IDR_TARGET_AGENT.',
            actions: IdrButton(
              label: 'Diagnostics',
              size: IdrButtonSize.sm,
              onPressed: () => onGoto('diagnostics'),
            ),
          ),
          const SizedBox(height: 12),
        ],
        if (c.awaitingApproval && !c.isAdminMachine) ...[
          IdrAlert(
            tone: IdrTone.warning,
            title: 'Waiting for admin approval',
            message: 'Ask your admin to approve ${reg == null ? 'this device' : dnsFqhn(reg.verifiedFqhn)}. This page checks automatically.',
            actions: IdrButton(
              label: 'Check now',
              size: IdrButtonSize.sm,
              onPressed: c.busy ? null : c.pollEnrollment,
            ),
          ),
          const SizedBox(height: 12),
        ],
        if (a != null &&
            a.code != IdrTargetErrorCode.authRequired &&
            a.code != IdrTargetErrorCode.hostNotRegistered) ...[
          IdrAlert(
            tone: IdrTone.warning,
            title: a.code.wire,
            message: a.message,
            actions: billingErrorCodes.contains(a.code)
                ? IdrButton(
                    label: 'Billing',
                    size: IdrButtonSize.sm,
                    onPressed: () => onGoto('billing'),
                  )
                : null,
          ),
          const SizedBox(height: 12),
        ],
        _deviceCard(context),
        const SizedBox(height: 14),
        if (reg == null) ...[
          if (c.isAdminMachine) ...[
            const _CaStatusCard(),
            const SizedBox(height: 12),
          ],
          IdrCard(
            padding: const EdgeInsets.all(20),
            child: RegisterForm(controller: c),
          ),
        ] else ...[
          _summaryCards(),
          if (c.state.services.isEmpty) ...[
            const SizedBox(height: 14),
            _firstService(),
          ],
          const SizedBox(height: 14),
          _TechnicalDetails(controller: c),
        ],
      ],
    );
  }

  Widget _deviceCard(BuildContext context) {
    final c = controller;
    final reg = c.registration;
    final st = _deviceState(c);
    final connecting = st.label == 'Connecting';
    final roles = [if (c.isAdminMachine) 'Admin', if (reg != null) 'Target'];
    return IdrCard(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _iconTile(Icons.laptop_outlined, size: 44),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(reg?.hostLabel ?? 'This device', style: IdrText.display(size: 18)),
                    const SizedBox(height: 2),
                    Text(
                      roles.isEmpty ? 'Not registered' : roles.join(' · '),
                      style: IdrText.body(size: 13, color: IdrColors.zinc500),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Row(
                  key: const Key('device_status'),
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (connecting)
                      const SizedBox(width: 10, height: 10, child: CircularProgressIndicator(strokeWidth: 1.6))
                    else if (st.icon != null)
                      Icon(st.icon, size: 14, color: st.color)
                    else
                      Container(width: 7, height: 7, decoration: BoxDecoration(color: st.color, shape: BoxShape.circle)),
                    const SizedBox(width: 6),
                    Text(
                      st.label,
                      style: IdrText.body(
                        size: 13,
                        weight: FontWeight.w600,
                        color: st.label == 'Stopped' && st.color == IdrColors.zinc400 ? IdrColors.zinc500 : st.color,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (reg != null) ...[
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
              decoration: BoxDecoration(
                color: IdrColors.zinc50,
                border: Border.all(color: IdrColors.zinc200),
                borderRadius: BorderRadius.circular(IdrRadius.lg),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Device address', style: IdrText.body(size: 11, color: IdrColors.zinc500)),
                        const SizedBox(height: 4),
                        SelectableText(dnsFqhn(reg.verifiedFqhn), style: IdrText.body(size: 14, color: IdrColors.zinc900)),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Copy address',
                    icon: const Icon(Icons.copy_outlined, size: 16, color: IdrColors.zinc500),
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(text: dnsFqhn(reg.verifiedFqhn)));
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('Address copied'), duration: Duration(seconds: 1)),
                        );
                      }
                    },
                  ),
                ],
              ),
            ),
            const Divider(height: 32, color: IdrColors.zinc200),
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Target agent', style: IdrText.body(size: 14, weight: FontWeight.w600, color: IdrColors.zinc900)),
                      const SizedBox(height: 2),
                      Text(st.body, style: IdrText.body(size: 12, color: IdrColors.zinc500)),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                _agentAction(),
              ],
            ),
          ] else ...[
            const SizedBox(height: 10),
            Text(st.body, style: IdrText.body(size: 12, color: IdrColors.zinc500)),
          ],
        ],
      ),
    );
  }

  Widget _agentAction() {
    final c = controller;
    if (c.awaitingApproval) {
      return c.isAdminMachine
          ? IdrButton(label: 'Approvals', onPressed: () => onGoto('approvals'))
          : const SizedBox.shrink();
    }
    if (c.agentElsewhere) {
      // The agent belongs to the `idr start` terminal; stop it there.
      return const IdrButton(label: 'Stop with Ctrl+C in idr', icon: Icons.terminal, onPressed: null);
    }
    if (c.agentRunning || c.state.status == IdrTargetStatus.starting) {
      return IdrButton(
        label: 'Stop Target',
        icon: Icons.stop_outlined,
        onPressed: c.busy ? null : c.stopServing,
      );
    }
    return IdrButton(
      label: 'Start Target',
      variant: IdrButtonVariant.primary,
      icon: Icons.play_circle_outline,
      loading: c.busy,
      onPressed: c.busy ? null : c.startServing,
    );
  }

  Widget _summaryCards() {
    final c = controller;
    final services = c.state.services;
    final published = services.where((s) => s.enabled).length;
    final pending = pendingApprovals;
    final trialEnds = c.trialEndsAt;
    final cards = [
      _SummaryCard(
        icon: Icons.dns_outlined,
        title: 'Services',
        value: '$published',
        caption: services.length == published ? 'Published services' : 'Published of ${services.length} configured',
        link: services.isEmpty ? 'Add service' : 'Manage services',
        onTap: () => onGoto('services'),
      ),
      if (pending != null)
        _SummaryCard(
          icon: Icons.verified_user_outlined,
          title: 'Approvals',
          value: '$pending',
          caption: pending == 1 ? 'Pending request' : 'Pending requests',
          link: pending == 0 ? 'View devices' : 'Review requests',
          onTap: () => onGoto('approvals'),
        ),
      _SummaryCard(
        icon: Icons.credit_card_outlined,
        title: 'Subscription',
        value: trialEnds != null ? 'Free trial' : c.covered ? 'Active' : 'Inactive',
        valueColor: c.covered ? IdrColors.green700 : IdrColors.amber600,
        caption: trialEnds != null
            ? 'Ends ${_longDate(trialEnds)}'
            : c.covered
            ? '${c.plan?.title ?? 'Current'} plan'
            : 'No active subscription',
        link: 'View billing',
        onTap: () => onGoto('billing'),
      ),
    ];
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, card) in cards.indexed) ...[
            if (i > 0) const SizedBox(width: 12),
            Expanded(child: card),
          ],
        ],
      ),
    );
  }

  Widget _firstService() => IdrCard(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
    child: Row(
      children: [
        _iconTile(Icons.dns_outlined, size: 40, fg: IdrColors.accent, bg: IdrColors.blue50),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Publish your first service', style: IdrText.body(size: 14, weight: FontWeight.w600, color: IdrColors.zinc900)),
              const SizedBox(height: 2),
              Text(
                'Make a local application accessible to approved Sources.',
                style: IdrText.body(size: 12, color: IdrColors.zinc500),
              ),
            ],
          ),
        ),
        _Link('Get started', () => onGoto('services')),
      ],
    ),
  );
}

Widget _iconTile(IconData icon, {double size = 40, Color fg = IdrColors.zinc700, Color bg = IdrColors.zinc100}) => Container(
  width: size,
  height: size,
  decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(IdrRadius.lg)),
  child: Icon(icon, size: size * 0.46, color: fg),
);

/// Blue text link with an arrow.
class _Link extends StatelessWidget {
  const _Link(this.label, this.onTap);

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    borderRadius: BorderRadius.circular(IdrRadius.sm),
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label, style: IdrText.body(size: 13, weight: FontWeight.w600, color: IdrColors.accent)),
          const SizedBox(width: 4),
          const Icon(Icons.arrow_forward, size: 13, color: IdrColors.accent),
        ],
      ),
    ),
  );
}

class _SummaryCard extends StatelessWidget {
  const _SummaryCard({
    required this.icon,
    required this.title,
    required this.value,
    required this.caption,
    required this.link,
    required this.onTap,
    this.valueColor = IdrColors.zinc900,
  });

  final IconData icon;
  final String title;
  final String value;
  final Color valueColor;
  final String caption;
  final String link;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => IdrCard(
    padding: const EdgeInsets.all(14),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icon, size: 15, color: IdrColors.zinc500),
            const SizedBox(width: 6),
            Text(title, style: IdrText.body(size: 13, color: IdrColors.zinc700)),
          ],
        ),
        const SizedBox(height: 12),
        Text(value, style: IdrText.display(size: 22, color: valueColor)),
        const SizedBox(height: 4),
        Text(caption, style: IdrText.body(size: 12, color: IdrColors.zinc500)),
        const Spacer(),
        const SizedBox(height: 10),
        _Link(link, onTap),
      ],
    ),
  );
}

/// Collapsible: account, Relay discovery, billing API, TLS.
class _TechnicalDetails extends StatefulWidget {
  const _TechnicalDetails({required this.controller});

  final TargetController controller;

  @override
  State<_TechnicalDetails> createState() => _TechnicalDetailsState();
}

class _TechnicalDetailsState extends State<_TechnicalDetails> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final tls = c.state.tls;
    final tlsColor = switch (tls) {
      IdrTlsStatus.ready || IdrTlsStatus.relayTerminated => IdrColors.green700,
      IdrTlsStatus.needsAttention => IdrColors.red600,
      IdrTlsStatus.notRequired => IdrColors.zinc800,
      _ => IdrColors.amber600,
    };
    Widget row(String label, String value, {Color color = IdrColors.zinc800, String? tip}) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Text(label, style: IdrText.body(size: 13, color: IdrColors.zinc500)),
          const SizedBox(width: 16),
          Expanded(
            child: Tooltip(
              message: tip ?? '',
              child: SelectableText(value, textAlign: TextAlign.right, style: IdrText.body(size: 13, color: color)),
            ),
          ),
        ],
      ),
    );
    return IdrCard(
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: () => setState(() => _open = !_open),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              child: Row(
                children: [
                  const Icon(Icons.tune, size: 15, color: IdrColors.zinc500),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text('Technical details', style: IdrText.body(size: 13, weight: FontWeight.w600, color: IdrColors.zinc800)),
                  ),
                  Icon(_open ? Icons.expand_less : Icons.expand_more, size: 18, color: IdrColors.zinc500),
                ],
              ),
            ),
          ),
          if (_open) ...[
            const Divider(height: 1, color: IdrColors.zinc200),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
              child: Column(
                children: [
                  row('Account', c.session?.email ?? '-'),
                  if (c.org != null) row('Organization', '${c.org!.name} (${c.org!.role})'),
                  // Presence runs inside the Relay; this is where the agent finds it.
                  row('Relay discovery', c.target.config.discoveryUrl, tip: 'Signed Relay (Presence) discovery document'),
                  row('Billing API', c.target.config.controlPlaneBase),
                  row('TLS certificate', _tlsLabel(tls), color: tlsColor),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

const _monthNames = [
  'January', 'February', 'March', 'April', 'May', 'June', 'July', 'August',
  'September', 'October', 'November', 'December',
];

/// "10 December 2026".
String _longDate(DateTime t) {
  final l = t.toLocal();
  return '${l.day} ${_monthNames[l.month - 1]} ${l.year}';
}

/// Two cards: the subscription (trial, active or expired, its date and one
/// action) and device usage (seats, Targets and Sources).
class BillingSection extends StatefulWidget {
  const BillingSection({super.key, required this.controller, this.onManageDevices});

  final TargetController controller;

  /// Opens the device list (Approvals or Organization), when there is one.
  final VoidCallback? onManageDevices;

  @override
  State<BillingSection> createState() => _BillingSectionState();
}

class _BillingSectionState extends State<BillingSection> {
  String? _fallbackUrl;

  /// Owner's seat usage and devices; null until loaded or when billing
  /// refuses (non-owners): the usage card is then left out.
  ({List<Map<String, dynamic>> credentials, Map<String, dynamic>? seats})?
  _usage;

  TargetController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    _loadUsage();
  }

  Future<void> _loadUsage() async {
    try {
      final u = await c.target.credentialList();
      if (mounted) setState(() => _usage = u);
    } catch (_) {
      if (mounted) setState(() => _usage = null);
    }
  }

  Future<void> _refresh() async {
    await c.refreshSubscription();
    await _loadUsage();
  }

  Future<void> _open(String path) async {
    final url = await c.run('Opening billing portal', () => c.openPortal(path));
    setState(() => _fallbackUrl = url);
  }

  @override
  Widget build(BuildContext context) {
    final usage = _usage;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        IdrPageHeader(
          title: 'Billing',
          subtitle: 'Manage your subscription and device seats.',
          actions: Tooltip(
            message: 'Refresh',
            child: IdrButton(
              label: '',
              icon: Icons.refresh,
              onPressed: c.busy ? null : _refresh,
            ),
          ),
        ),
        _subscriptionCard(),
        if (_fallbackUrl != null) ...[
          const SizedBox(height: 12),
          IdrAlert(
            tone: IdrTone.info,
            title: 'Could not open a browser',
            message: 'Visit: $_fallbackUrl',
          ),
        ],
        if (usage != null) ...[
          const SizedBox(height: 12),
          _usageCard(usage.credentials, usage.seats),
        ],
      ],
    );
  }

  Widget _subscriptionCard() {
    final org = c.org;
    final canManage = org == null || canBill(org.role);
    final trialEnds = c.trialEndsAt;
    final trial = trialEnds != null;
    final active = c.covered && !trial;
    final expired = !c.covered;
    final ended = c.trialEndedAt;
    final (badge, badgeColor, badgeBg) = trial
        ? ('Free trial', IdrColors.green700, IdrColors.green50)
        : active
        ? ('Active', IdrColors.green700, IdrColors.green50)
        : ('Expired', IdrColors.red700, IdrColors.red50);
    final (dateLabel, date) = trial
        ? ('Trial ends on', trialEnds)
        : active
        ? ('Next renewal', c.renewsAt)
        : ('Expired on', ended);
    // A trial has no subscription to manage: Subscribe buys its plan.
    final action = !canManage
        ? null
        : active
        ? IdrButton(
            label: 'Manage subscription',
            icon: Icons.north_east,
            size: IdrButtonSize.lg,
            onPressed: c.busy ? null : () => _open(c.portalPaths.manage),
          )
        : IdrButton(
            label: 'Subscribe',
            icon: Icons.north_east,
            variant: IdrButtonVariant.primary,
            size: IdrButtonSize.lg,
            onPressed: c.busy ? null : () => _open(c.portalPaths.subscribe),
          );
    return IdrCard(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Current plan', style: IdrText.body(size: 12, color: IdrColors.zinc500)),
                    const SizedBox(height: 4),
                    Text(
                      c.plan?.title ?? 'No plan',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: IdrText.display(size: 20),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: badgeBg,
                  borderRadius: BorderRadius.circular(IdrRadius.sm),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 6,
                      height: 6,
                      decoration: BoxDecoration(color: badgeColor, shape: BoxShape.circle),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      badge,
                      style: IdrText.body(size: 12, weight: FontWeight.w600, color: badgeColor),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const Divider(height: 32, color: IdrColors.zinc200),
          Row(
            children: [
              Expanded(
                child: date == null
                    ? Text(
                        expired ? 'No active subscription' : 'Covered by your plan',
                        style: IdrText.body(color: IdrColors.zinc600),
                      )
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(dateLabel, style: IdrText.body(size: 12, color: IdrColors.zinc500)),
                          const SizedBox(height: 4),
                          Text(
                            _longDate(date),
                            style: IdrText.body(size: 16, weight: FontWeight.w600, color: IdrColors.zinc900),
                          ),
                        ],
                      ),
              ),
              if (action != null)
                action
              else
                Text(
                  'Managed by organization owners',
                  style: IdrText.body(size: 12, color: IdrColors.zinc500),
                ),
            ],
          ),
          if (expired) ...[
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                color: IdrColors.red50,
                borderRadius: BorderRadius.circular(IdrRadius.lg),
              ),
              child: Row(
                children: [
                  const Icon(Icons.error_outline, size: 16, color: IdrColors.red700),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      ended != null
                          ? 'Your trial has ended. Subscribe to restore access to paid features.'
                          : 'No active subscription. Subscribe to register and connect devices.',
                      style: IdrText.body(size: 12, color: IdrColors.red700),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _usageCard(
    List<Map<String, dynamic>> credentials,
    Map<String, dynamic>? seats,
  ) {
    final live = credentials.where((d) => d['status'] == 'active');
    final targets = live.where((d) => d['kind'] == 'machine_target').length;
    final sources = live.where((d) => d['kind'] == 'machine_source').length;
    final limit = (seats?['limit'] as num?)?.toInt() ?? 0;
    final used = (seats?['used'] as num?)?.toInt() ?? 0;
    final free = limit - used;
    final numStyle = IdrText.display(size: 20);
    final unitStyle = IdrText.body(size: 14, weight: FontWeight.w600, color: IdrColors.zinc500);
    Widget count(IconData icon, int n, String one, String many) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 15, color: IdrColors.zinc500),
        const SizedBox(width: 6),
        Text('$n ${n == 1 ? one : many}', style: IdrText.body(size: 13, color: IdrColors.zinc600)),
      ],
    );
    return IdrCard(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: Text('Device usage', style: IdrText.display(size: 16))),
              if (widget.onManageDevices != null)
                InkWell(
                  onTap: widget.onManageDevices,
                  borderRadius: BorderRadius.circular(IdrRadius.sm),
                  child: Padding(
                    padding: const EdgeInsets.all(2),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'Manage devices',
                          style: IdrText.body(weight: FontWeight.w600, color: IdrColors.accent),
                        ),
                        const SizedBox(width: 6),
                        const Icon(Icons.arrow_forward, size: 14, color: IdrColors.accent),
                      ],
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 14),
          // Nothing covers the account: no seats to count, only devices.
          if (limit > 0 && c.covered) ...[
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text.rich(
                  TextSpan(
                    text: '$used',
                    style: numStyle,
                    children: [TextSpan(text: ' / $limit seats used', style: unitStyle)],
                  ),
                ),
                const Spacer(),
                Text(
                  free > 0 ? '$free available' : 'All seats in use',
                  style: IdrText.body(
                    size: 12,
                    color: free > 0 ? IdrColors.zinc500 : IdrColors.amber600,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: (used / limit).clamp(0, 1).toDouble(),
                minHeight: 8,
                backgroundColor: IdrColors.zinc200,
                color: free > 0 ? IdrColors.accent : IdrColors.warning,
              ),
            ),
          ] else ...[
            Text.rich(
              TextSpan(
                text: '${targets + sources}',
                style: numStyle,
                children: [
                  TextSpan(
                    text: targets + sources == 1 ? ' registered device' : ' registered devices',
                    style: unitStyle,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            Text(
              c.trialEndedAt != null
                  ? 'Trial seat allowance has expired.'
                  : 'No device seats. Subscribe to add devices.',
              style: IdrText.body(size: 12, color: IdrColors.red700),
            ),
          ],
          const SizedBox(height: 14),
          Row(
            children: [
              count(Icons.desktop_windows_outlined, targets, 'Target', 'Targets'),
              Container(
                width: 1,
                height: 16,
                margin: const EdgeInsets.symmetric(horizontal: 14),
                color: IdrColors.zinc200,
              ),
              count(Icons.laptop_outlined, sources, 'Source', 'Sources'),
            ],
          ),
        ],
      ),
    );
  }
}

/// Environment checks equivalent to `idr doctor` (run on demand).
class DiagnosticsSection extends StatefulWidget {
  const DiagnosticsSection({super.key});

  @override
  State<DiagnosticsSection> createState() => _DiagnosticsSectionState();
}

/// One System health row: (ok, status label, detail).
typedef _Check = (bool, String, String);

class _DiagnosticsSectionState extends State<DiagnosticsSection> {
  static const _rows = [
    ('billing', Icons.credit_card_outlined, 'Billing API', 'Account and subscription connectivity'),
    ('relay', Icons.account_tree_outlined, 'Relay server', 'Connection to the IDR network'),
    ('agent', Icons.memory_outlined, 'Target agent', 'Local Target background process'),
    ('crypto', Icons.verified_user_outlined, 'Certificate library', 'Local cryptographic components'),
  ];

  final _results = <String, _Check>{};
  bool _running = false;
  DateTime? _checkedAt;

  Future<(bool, String)> _http(String url) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 4);
    try {
      final req = await client.getUrl(Uri.parse(url));
      final res = await req.close().timeout(const Duration(seconds: 5));
      await res.drain<void>();
      return (res.statusCode < 500, 'HTTP ${res.statusCode}');
    } catch (e) {
      return (false, 'unreachable ($e)');
    } finally {
      client.close(force: true);
    }
  }

  Future<_Check> _billing(IdrTargetConfig cfg) async {
    final (ok, detail) = await _http(cfg.controlPlaneBase);
    if (portalBaseUrl.isEmpty) {
      return (false, 'Failed', '${cfg.controlPlaneBase}: $detail. IDR_BILLING_PORTAL_URL is not set.');
    }
    return (ok, ok ? 'Connected' : 'Failed', '${cfg.controlPlaneBase}: $detail');
  }

  Future<_Check> _relay(IdrTargetConfig cfg) async {
    final (ok, detail) = await _http(cfg.discoveryUrl);
    return (ok, ok ? 'Connected' : 'Failed', '${cfg.discoveryUrl}: $detail');
  }

  Future<_Check> _agent() async {
    final agent = resolveAgentBinary();
    if (agent == null || !File(agent).existsSync()) {
      return (false, 'Failed', 'target-agent not found (set IDR_TARGET_AGENT)');
    }
    try {
      final r = await Process.run(agent, ['version']).timeout(const Duration(seconds: 10));
      if (r.exitCode != 0) return (false, 'Failed', '$agent exited ${r.exitCode}');
      // The profile's agent answers on its own pipe (no metrics port).
      final c = mounted ? ProfileScope.of(context)?.controller : null;
      final x = c?.profile;
      final up = x != null && await c!.profiles!.launcher.client(x).status() != null;
      final version = '${r.stdout}'.trim().split('\n').first;
      return (true, up ? 'Running' : 'Not running', '$agent ($version)');
    } catch (e) {
      return (false, 'Failed', 'cannot run $agent ($e)');
    }
  }

  _Check _crypto() {
    try {
      IdrDpCrypto.open();
      return (true, 'Loaded', 'idr_dp library loaded');
    } catch (e) {
      return (false, 'Failed', 'idr_dp library not loaded ($e). Set IDR_DP_LIB.');
    }
  }

  Future<void> _run() async {
    setState(() {
      _running = true;
      _results.clear();
    });
    final cfg = buildConfig();
    final checks = <String, Future<_Check> Function()>{
      'billing': () => _billing(cfg),
      'relay': () => _relay(cfg),
      'agent': _agent,
      'crypto': () async => _crypto(),
    };
    for (final MapEntry(:key, :value) in checks.entries) {
      final r = await value();
      if (!mounted) return;
      setState(() => _results[key] = r);
    }
    setState(() {
      _running = false;
      _checkedAt = DateTime.now();
    });
  }

  @override
  Widget build(BuildContext context) {
    final failed = _results.values.where((r) => !r.$1).length;
    final (summary, summaryColor) = _running
        ? ('Checking…', IdrColors.zinc500)
        : _checkedAt == null
        ? ('Not checked', IdrColors.zinc400)
        : failed == 0
        ? ('All systems operational', IdrColors.green700)
        : ('$failed ${failed == 1 ? 'issue' : 'issues'} found', IdrColors.red600);
    final at = _checkedAt;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        IdrPageHeader(
          title: 'Diagnostics',
          subtitle: 'Check connectivity and troubleshoot issues.',
          actions: IdrButton(
            label: _checkedAt == null ? 'Run checks' : 'Run again',
            icon: Icons.sync,
            variant: IdrButtonVariant.primary,
            loading: _running,
            onPressed: _running ? null : _run,
          ),
        ),
        IdrCard(
          padding: EdgeInsets.zero,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 18, 18, 16),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('System health', style: IdrText.display(size: 15)),
                          const SizedBox(height: 4),
                          Text(
                            at == null
                                ? 'Run diagnostics to check your device.'
                                : 'Last checked ${TimeOfDay.fromDateTime(at).format(context)} · '
                                      '${buildConfig().mode.name} mode',
                            style: IdrText.body(size: 12, color: IdrColors.zinc500),
                          ),
                        ],
                      ),
                    ),
                    Text(
                      summary,
                      key: const Key('diag_summary'),
                      style: IdrText.body(size: 13, weight: FontWeight.w500, color: summaryColor),
                    ),
                  ],
                ),
              ),
              for (final (key, icon, title, subtitle) in _rows) ...[
                const Divider(height: 1, color: IdrColors.zinc200),
                _checkRow(icon, title, subtitle, _results[key], checking: _running && !_results.containsKey(key)),
              ],
            ],
          ),
        ),
        const SizedBox(height: 16),
        const ReportIssueCard(),
      ],
    );
  }

  Widget _checkRow(IconData icon, String title, String subtitle, _Check? r, {required bool checking}) {
    final (label, color) = checking
        ? ('Checking…', IdrColors.zinc500)
        : r == null
        ? ('Not checked', IdrColors.zinc400)
        : (r.$2, r.$1 ? IdrColors.green600 : IdrColors.red600);
    final status = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (checking)
          const SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 1.6))
        else
          Container(width: 12, height: 12, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
        const SizedBox(width: 7),
        Text(label, style: IdrText.body(size: 13, color: r == null ? IdrColors.zinc400 : IdrColors.zinc800)),
      ],
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(color: IdrColors.zinc100, borderRadius: BorderRadius.circular(IdrRadius.lg)),
            child: Icon(icon, size: 19, color: IdrColors.zinc700),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: IdrText.body(size: 14, weight: FontWeight.w600, color: IdrColors.zinc900)),
                const SizedBox(height: 2),
                Text(subtitle, style: IdrText.body(size: 12, color: IdrColors.zinc500)),
                if (r != null && !r.$1) ...[
                  const SizedBox(height: 4),
                  SelectableText(r.$3, style: IdrText.mono(size: 11, color: IdrColors.red600)),
                ],
              ],
            ),
          ),
          const SizedBox(width: 12),
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: r == null ? status : Tooltip(message: r.$3, child: status),
          ),
        ],
      ),
    );
  }
}

/// Amber notice: the CA key has no backup yet. One text action.
class _CaBackupBanner extends StatelessWidget {
  const _CaBackupBanner({required this.onBackUp});

  final VoidCallback onBackUp;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: IdrColors.amber50,
        borderRadius: BorderRadius.circular(IdrRadius.xl),
        border: Border.all(color: IdrColors.amber200),
      ),
      child: Row(
        children: [
          const Padding(
            padding: EdgeInsets.only(top: 1),
            child: Icon(Icons.gpp_maybe_outlined, size: 18, color: IdrColors.amber600),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Protect your CA key',
                  style: IdrText.body(weight: FontWeight.w600, color: _amberText),
                ),
                const SizedBox(height: 2),
                Text(
                  'Create an encrypted backup to recover your certificate '
                  'authority if this device is lost.',
                  style: IdrText.body(size: 12, color: _amberText, height: 1.4),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          InkWell(
            onTap: onBackUp,
            borderRadius: BorderRadius.circular(IdrRadius.sm),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'Back up now',
                    style: IdrText.body(weight: FontWeight.w600, color: _amberText),
                  ),
                  const SizedBox(width: 6),
                  const Icon(Icons.arrow_forward, size: 14, color: _amberText),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

const _amberText = Color(0xFF92400E); // amber-800

/// "Certificate authority · Ready" for the admin device.
class _CaStatusCard extends StatelessWidget {
  const _CaStatusCard();

  @override
  Widget build(BuildContext context) {
    return IdrCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: IdrColors.green50,
              borderRadius: BorderRadius.circular(IdrRadius.lg),
            ),
            child: const Icon(
              Icons.verified_user_outlined,
              size: 20,
              color: IdrColors.green700,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Certificate authority', style: IdrText.display(size: 15)),
                const SizedBox(height: 2),
                Text(
                  'This device can approve other devices.',
                  style: IdrText.body(size: 12, color: IdrColors.zinc500),
                ),
              ],
            ),
          ),
          Text(
            'Ready',
            style: IdrText.body(
              size: 12,
              weight: FontWeight.w600,
              color: IdrColors.green700,
            ),
          ),
        ],
      ),
    );
  }
}
