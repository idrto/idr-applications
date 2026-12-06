import 'package:material_ui/material_ui.dart';
import 'package:idr_target/idr_target.dart';

import '../../target/target_controller.dart';
import '../../ui/index.dart';
import '../../widgets/common.dart';
import 'approved_devices.dart';

/// Enterprise org: zones (+ access policy, revoke), members, issued devices.
class OrganizationSection extends StatefulWidget {
  const OrganizationSection({super.key, required this.controller});

  final TargetController controller;

  @override
  State<OrganizationSection> createState() => _OrganizationSectionState();
}

class _OrganizationSectionState extends State<OrganizationSection> {
  String _tab = 'zones';

  TargetController get c => widget.controller;

  @override
  Widget build(BuildContext context) {
    final org = c.org;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        IdrPageHeader(
          title: org?.name ?? 'Organization',
          subtitle: org == null
              ? null
              : '${org.slug} · you are ${org.role} · ${c.isAdminMachine ? 'admin machine (${c.user.enterpriseCaRole ?? 'root'} CA)' : 'Target machine'}',
        ),
        IdrTabs(
          activeId: _tab,
          onChanged: (id) => setState(() => _tab = id),
          tabs: const [
            IdrTab(id: 'zones', label: 'Zones'),
            IdrTab(id: 'members', label: 'Members'),
            IdrTab(id: 'devices', label: 'Devices'),
          ],
        ),
        const SizedBox(height: 16),
        switch (_tab) {
          'members' => _MembersTab(controller: c),
          'devices' => IdrCard(child: ApprovedDevices(controller: c)),
          _ => _ZonesTab(controller: c),
        },
      ],
    );
  }
}

/// "Create zone": name, parent, live path preview, who manages it. Issues
/// the zone certificate (root admin machine only). Paths are leaf-first like
/// the FQHN: `game` under `fin` is `game.fin` (`m2.game.fin--acme.idr.to`).
Future<void> showAddZoneDialog(BuildContext context, TargetController c) =>
    showDialog<void>(
      context: context,
      builder: (_) => _CreateZoneDialog(controller: c),
    );

class _CreateZoneDialog extends StatefulWidget {
  const _CreateZoneDialog({required this.controller});

  final TargetController controller;

  @override
  State<_CreateZoneDialog> createState() => _CreateZoneDialogState();
}

class _CreateZoneDialogState extends State<_CreateZoneDialog> {
  final _name = TextEditingController();
  final _email = TextEditingController();
  String _parent = '';
  bool _delegate = false;
  String? _error; // billing refused
  String? _nameError;
  String? _emailError;
  bool _busy = false;

  TargetController get c => widget.controller;

  String get _path {
    final n = _name.text.trim().toLowerCase();
    return _parent.isEmpty ? n : '$n.$_parent';
  }

  @override
  void dispose() {
    _name.dispose();
    _email.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    final n = _name.text.trim().toLowerCase();
    final email = _email.text.trim().toLowerCase();
    setState(() {
      _error = null;
      _nameError = n.isEmpty
          ? 'Enter a zone name.'
          : !EnterpriseFqhn.isValidZoneLabel(n)
          ? 'Use lowercase letters, numbers and hyphens.'
          // A revoked zone (no certificate) is brought back with a new one.
          : c.target.enterpriseZones.any((z) => z.pathKey == _path && z.hasCertificate)
          ? 'Zone $_path already exists.'
          : null;
      _emailError = _delegate ? emailProblem(email) : null;
    });
    if (_nameError != null || _emailError != null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final path = _path;
    await c.addZone(path, n);
    if (c.error == null && _delegate) {
      await c.addToZone(path, email, role: 'admin');
    }
    if (!mounted) return;
    setState(() => _busy = false);
    if (c.error == null) {
      Navigator.pop(context);
    } else {
      setState(() => _error = c.error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final zones = c.target.enterpriseZones;
    final slug = c.org?.slug ?? 'org';
    final preview = _name.text.trim().isEmpty
        ? (_parent.isEmpty ? 'zone' : 'zone.$_parent')
        : _path;
    return IdrFormDialog(
      title: 'Create zone',
      subtitle: 'Organize devices and manage access.',
      icon: Icons.account_tree_outlined,
      body: [
        IdrField(
          label: 'Zone name',
          required: true,
          error: _nameError,
          child: IdrTextField(
            controller: _name,
            hint: 'e.g. fin',
            mono: true,
            autofocus: true,
            error: _nameError != null,
            onChanged: (_) => setState(() => _error = _nameError = null),
          ),
        ),
        const SizedBox(height: 12),
        IdrField(
          label: 'Parent zone',
          child: IdrSelect<String>(
            value: _parent,
            options: [
              const IdrOption(value: '', label: 'Root (no parent)'),
              for (final z in zones) IdrOption(value: z.pathKey, label: z.pathKey),
            ],
            onChanged: (v) => setState(() => _parent = v),
          ),
        ),
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(
            color: IdrColors.zinc50,
            border: Border.all(color: IdrColors.zinc200),
            borderRadius: BorderRadius.circular(IdrRadius.sm),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Zone path', style: IdrText.body(size: 12, color: IdrColors.zinc500)),
              SelectableText(
                preview,
                style: IdrText.mono(size: 13, color: IdrColors.accent),
              ),
              Text(
                'Devices: host.$preview--$slug.idr.to',
                style: IdrText.body(size: 12, color: IdrColors.zinc500),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Text(
          'Zone management',
          style: IdrText.body(size: 13, weight: FontWeight.w600, color: IdrColors.zinc800),
        ),
        const SizedBox(height: 6),
        IdrChoice(
          title: 'Manage myself',
          description: 'You keep managing this zone (default).',
          selected: !_delegate,
          onTap: () => setState(() => _delegate = false),
        ),
        IdrChoice(
          title: 'Assign a Zone Admin',
          description: 'Invite another administrator now. You keep parent authority.',
          selected: _delegate,
          onTap: () => setState(() => _delegate = true),
        ),
        if (_delegate) ...[
          const SizedBox(height: 4),
          IdrField(
            label: 'Administrator email',
            required: true,
            error: _emailError,
            child: IdrTextField(
              controller: _email,
              hint: 'admin@example.com',
              keyboardType: TextInputType.emailAddress,
              error: _emailError != null,
              onChanged: (_) => setState(() => _error = _emailError = null),
            ),
          ),
        ],
        if (_error != null) ...[
          const SizedBox(height: 12),
          IdrAlert(tone: IdrTone.error, title: 'Zone not created', message: _error),
        ],
      ],
      actions: [
        IdrButton(
          label: 'Cancel',
          size: IdrButtonSize.sm,
          onPressed: _busy ? null : () => Navigator.pop(context),
        ),
        IdrButton(
          label: 'Create zone',
          variant: IdrButtonVariant.primary,
          size: IdrButtonSize.sm,
          loading: _busy,
          onPressed: _busy ? null : _create,
        ),
      ],
    );
  }
}

class _ZonesTab extends StatefulWidget {
  const _ZonesTab({required this.controller});

  final TargetController controller;

  @override
  State<_ZonesTab> createState() => _ZonesTabState();
}

class _ZonesTabState extends State<_ZonesTab> {
  Map<String, Map<String, dynamic>>? _billing; // by zone path
  bool _billingUnknown = false;

  TargetController get c => widget.controller;
  bool get _root => c.canIssueZones;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final rows = await c.target.fetchZoneAuthorities();
      if (mounted) {
        setState(() {
          _billing = {
            for (final r in rows)
              if (r['zone'] is String) r['zone'] as String: r,
          };
          _billingUnknown = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _billingUnknown = true);
    }
  }

  String _policy(Map<String, dynamic>? r) {
    if (r == null) return _billingUnknown ? 'billing unreachable' : '-';
    final allowed = [
      for (final s in r['allowedServices'] as List? ?? const ['*']) '$s',
    ];
    return allowed.contains('*') ? 'all services' : allowed.join(', ');
  }

  Future<void> _addZone() async {
    await showAddZoneDialog(context, c);
    await _load();
  }

  Future<void> _policyDialog(EnterpriseZone z) async {
    final allow = TextEditingController(
      text: [
        for (final s
            in _billing?[z.pathKey]?['allowedServices'] as List? ?? const ['*'])
          '$s',
      ].join(', '),
    );
    final go = await showIdrDialog<bool>(
      context: context,
      title: 'Access policy for ${z.pathKey}',
      icon: Icons.policy_outlined,
      actions: (ctx) => [
        IdrButton(label: 'Cancel', variant: IdrButtonVariant.ghost, onPressed: () => Navigator.pop(ctx)),
        IdrButton(label: 'Sign policy', variant: IdrButtonVariant.primary, onPressed: () => Navigator.pop(ctx, true)),
      ],
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          IdrField(
            label: 'Services members may use',
            hint: 'Comma-separated service names, or * for all. Takes effect on the next session; nobody re-enrolls.',
            child: IdrTextField(
              controller: allow,
              mono: true,
              hint: 'ollama, lmstudio',
            ),
          ),
        ],
      ),
    );
    if (go == true) {
      final list = [
        for (final s in allow.text.split(','))
          if (s.trim().isNotEmpty) s.trim(),
      ];
      await c.setZonePolicy(z.pathKey, list.isEmpty ? ['*'] : list);
      await _load();
    }
    allow.dispose();
  }

  Future<void> _personDialog(EnterpriseZone z) async {
    final added = await showDialog<bool>(
      context: context,
      barrierColor: const Color(0x33000000),
      builder: (_) => _AddToZoneDialog(controller: c, zone: z.pathKey),
    );
    if (added == true) await _load();
  }

  Future<void> _revoke(EnterpriseZone z) async {
    final ok = await showIdrConfirm(
      context,
      title: 'Revoke zone ${z.pathKey}?',
      message: 'Every member of this zone is denied from their next session. The zone key is deleted from this machine. '
          'To bring the zone back you must issue a new certificate and each member must re-enroll.',
      action: 'Revoke',
      destructive: true,
    );
    if (ok == true) {
      await c.revokeZone(z.pathKey);
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final zones = c.target.enterpriseZones;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'Zones are departments. Each gets its own certificate under the root; members\' certificates chain member → zone → root.',
                style: IdrText.body(
                  size: 12,
                  color: IdrColors.zinc500,
                  height: 1.4,
                ),
              ),
            ),
            const SizedBox(width: 12),
            if (_root)
              IdrButton(
                label: 'Add zone',
                icon: Icons.add,
                variant: IdrButtonVariant.primary,
                size: IdrButtonSize.sm,
                onPressed: c.busy ? null : _addZone,
              ),
          ],
        ),
        const SizedBox(height: 12),
        if (!_root)
          const Padding(
            padding: EdgeInsets.only(bottom: 12),
            child: IdrAlert(
              tone: IdrTone.info,
              title: 'Zone certificates are issued on the root admin machine',
              message: 'This machine can view zones but not issue certificates or sign policies.',
            ),
          ),
        if (zones.isEmpty)
          const IdrCard(
            child: IdrEmpty(
              icon: Icons.account_tree_outlined,
              title: 'No zones yet',
              description: 'Without zones, every approved device sits directly under the root.',
            ),
          ),
        for (final z in zones)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: IdrCard(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        z.pathKey,
                        style: IdrText.mono(size: 13, weight: FontWeight.w600),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          z.displayName,
                          style: IdrText.body(color: IdrColors.zinc500),
                        ),
                      ),
                      IdrStatusBadge(
                        status: z.hasCertificate
                            ? IdrStatus.verified
                            : IdrStatus.inactive,
                        label: z.hasCertificate
                            ? 'Certificate'
                            : 'No certificate',
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  IdrInfoGroup(
                    rows: [
                      IdrInfoRow(
                        label: 'Certificate',
                        value: z.authoritySki == null
                            ? const Text('none')
                            : CopyValue(value: z.authoritySki!, label: 'SKI'),
                      ),
                      IdrInfoRow(
                        label: 'Policy',
                        value: Text(_policy(_billing?[z.pathKey])),
                      ),
                      IdrInfoRow(
                        label: 'Admins',
                        value: Text(
                          [
                            for (final e
                                in ((_billing?[z.pathKey]?['roles'] as Map?) ??
                                        const {})
                                    .entries)
                              if (e.value == 'admin') '${e.key}',
                          ].join(', ').ifEmpty('(none)'),
                        ),
                      ),
                    ],
                  ),
                  if (!z.hasCertificate && _root) ...[
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Revoked. Issue a new certificate to use this zone again; add its admins again, and members re-enroll.',
                            style: IdrText.body(size: 12, color: IdrColors.zinc500),
                          ),
                        ),
                        const SizedBox(width: 8),
                        IdrButton(
                          label: 'Issue new certificate',
                          size: IdrButtonSize.sm,
                          onPressed: c.busy
                              ? null
                              : () async {
                                  await c.addZone(z.pathKey, z.displayName);
                                  await _load();
                                },
                        ),
                      ],
                    ),
                  ],
                  if (z.hasCertificate && _root) ...[
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        IdrButton(
                          label: 'Access policy',
                          size: IdrButtonSize.sm,
                          onPressed: c.busy ? null : () => _policyDialog(z),
                        ),
                        const SizedBox(width: 8),
                        IdrButton(
                          label: 'Add person',
                          size: IdrButtonSize.sm,
                          onPressed: c.busy ? null : () => _personDialog(z),
                        ),
                        const Spacer(),
                        IdrButton(
                          label: 'Revoke zone',
                          variant: IdrButtonVariant.destructive,
                          size: IdrButtonSize.sm,
                          onPressed: c.busy ? null : () => _revoke(z),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
      ],
    );
  }
}

extension on String {
  String ifEmpty(String other) => isEmpty ? other : this;
}

class _MembersTab extends StatefulWidget {
  const _MembersTab({required this.controller});

  final TargetController controller;

  @override
  State<_MembersTab> createState() => _MembersTabState();
}

class _MembersTabState extends State<_MembersTab> {
  List<OrgMember>? _members;
  List<OrgInvitation> _invites = const [];
  String? _error;

  TargetController get c => widget.controller;
  bool get _manager => canBill(c.org?.role ?? 'member');

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final m = await c.target.listOrganizationMembers();
      var inv = <OrgInvitation>[];
      try {
        inv = await c.target.listOrganizationInvitations();
      } on IdrTargetException {
        // The roster is still useful if invitations are forbidden.
      }
      if (mounted) {
        setState(() {
          _members = m;
          _invites = inv.where((i) => i.status == 'pending').toList();
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = describeError(e));
    }
  }

  Future<void> _invite() async {
    final sent = await showDialog<bool>(
      context: context,
      barrierColor: const Color(0x33000000),
      builder: (_) => _InviteDialog(
        controller: c,
        members: {
          for (final m in _members ?? const <OrgMember>[])
            if (m.email != null) m.email!.toLowerCase(),
        },
        invited: {for (final i in _invites) i.email.toLowerCase(): i},
      ),
    );
    if (sent == true) await _load();
  }

  Future<void> _setRole(OrgMember m, String role) async {
    await c.run(
      'Updating role',
      () => c.target.updateOrganizationMemberRole(memberId: m.id, role: role),
    );
    await _load();
  }

  Future<void> _remove(OrgMember m) async {
    final ok = await showIdrConfirm(
      context,
      title: 'Remove ${m.email ?? m.name ?? m.id}?',
      message: 'They lose access to the organization.',
      action: 'Remove',
      destructive: true,
    );
    if (ok != true) return;
    await c.run(
      'Removing member',
      () => c.target.removeOrganizationMember(memberIdOrEmail: m.email ?? m.id),
    );
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      return IdrAlert(
        tone: IdrTone.error,
        title: 'Could not load members',
        message: _error,
      );
    }
    final members = _members;
    if (members == null) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    final me = c.session?.email.toLowerCase();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_manager)
          Align(
            alignment: Alignment.centerRight,
            child: IdrButton(
              label: 'Invite',
              icon: Icons.person_add_alt,
              variant: IdrButtonVariant.primary,
              size: IdrButtonSize.sm,
              onPressed: c.busy ? null : _invite,
            ),
          ),
        const SizedBox(height: 8),
        IdrCard(
          child: IdrTable(
            columns: const ['Email', 'Name', 'Role', ''],
            rows: [
              for (final m in members)
                IdrTableRow(
                  cells: [
                    Text(m.email ?? m.id),
                    Text(m.name ?? ''),
                    Text(m.role),
                    if (_manager &&
                        m.role != 'owner' &&
                        (m.email ?? '').toLowerCase() != me)
                      Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          IdrButton(
                            label: m.role == 'admin'
                                ? 'Make member'
                                : 'Make admin',
                            size: IdrButtonSize.xs,
                            onPressed: c.busy
                                ? null
                                : () => _setRole(
                                    m,
                                    m.role == 'admin' ? 'member' : 'admin',
                                  ),
                          ),
                          const SizedBox(width: 4),
                          IdrButton(
                            label: 'Remove',
                            variant: IdrButtonVariant.ghost,
                            size: IdrButtonSize.xs,
                            onPressed: c.busy ? null : () => _remove(m),
                          ),
                        ],
                      )
                    else
                      const SizedBox.shrink(),
                  ],
                ),
            ],
          ),
        ),
        if (_invites.isNotEmpty) ...[
          const SizedBox(height: 16),
          const IdrSectionTitle(label: 'Pending invitations'),
          IdrCard(
            child: IdrTable(
              columns: const ['Email', 'Role', 'Expires'],
              rows: [
                for (final i in _invites)
                  IdrTableRow(cells: [Text(i.email), Text(i.role), Text(_expires(i.expiresAt))]),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

/// Time left on an invitation: "in 6 days", "in 5 hours", "Expired".
String _expires(DateTime? at, [DateTime? now]) {
  if (at == null) return '—';
  final left = at.difference(now ?? DateTime.now());
  if (left <= Duration.zero) return 'Expired';
  if (left.inDays >= 1) return 'in ${left.inDays} day${left.inDays == 1 ? '' : 's'}';
  if (left.inHours >= 1) return 'in ${left.inHours} hour${left.inHours == 1 ? '' : 's'}';
  return 'in ${left.inMinutes.clamp(1, 59)} min';
}

final _emailPattern = RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@.]+$');

/// Problem with a typed email, or null when it can be sent.
String? emailProblem(String raw) {
  final e = raw.trim();
  if (e.isEmpty) return 'Enter an email address.';
  if (!_emailPattern.hasMatch(e)) return 'Enter a valid email address, like name@acme.com.';
  return null;
}

/// Invite: checked here first (format, already a member, already invited),
/// then sent; the dialog stays open while sending and shows billing's
/// refusal inline.
class _InviteDialog extends StatefulWidget {
  const _InviteDialog({required this.controller, required this.members, required this.invited});

  final TargetController controller;
  final Set<String> members;
  final Map<String, OrgInvitation> invited;

  @override
  State<_InviteDialog> createState() => _InviteDialogState();
}

class _InviteDialogState extends State<_InviteDialog> {
  final _email = TextEditingController();
  String _role = 'member';
  int _days = 7;
  String? _emailError;
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _email.dispose();
    super.dispose();
  }

  String? _check() {
    final email = _email.text.trim().toLowerCase();
    final problem = emailProblem(email);
    if (problem != null) return problem;
    if (widget.members.contains(email)) return '$email is already a member of this organization.';
    final pending = widget.invited[email];
    if (pending != null) {
      return '$email already has a pending invitation (expires ${_expires(pending.expiresAt)}).';
    }
    return null;
  }

  Future<void> _send() async {
    final problem = _check();
    setState(() {
      _emailError = problem;
      _error = null;
    });
    if (problem != null) return;
    setState(() => _busy = true);
    try {
      await widget.controller.target.inviteOrganizationMember(
        email: _email.text.trim().toLowerCase(),
        role: _role,
        expiresInDays: _days,
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) setState(() => _error = describeError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => IdrFormDialog(
        title: 'Invite to organization',
        icon: Icons.mail_outline,
        body: [
          IdrField(
            label: 'Email',
            required: true,
            error: _emailError,
            child: IdrTextField(
              controller: _email,
              hint: 'name@acme.com',
              keyboardType: TextInputType.emailAddress,
              autofocus: true,
              enabled: !_busy,
              error: _emailError != null,
              onChanged: (_) {
                if (_emailError != null || _error != null) {
                  setState(() => _emailError = _error = null);
                }
              },
              onSubmitted: (_) => _send(),
            ),
          ),
          const SizedBox(height: 12),
          IdrField(
            label: 'Role',
            hint: _role == 'admin'
                ? 'An org admin manages the whole organization. To give someone one zone only, add them to a zone.'
                : 'Members can enroll devices. Give them a zone under Zones.',
            child: IdrSelect<String>(
              value: _role,
              options: const [
                IdrOption(value: 'member', label: 'Member'),
                IdrOption(value: 'admin', label: 'Admin'),
              ],
              onChanged: (v) => setState(() => _role = v),
            ),
          ),
          const SizedBox(height: 12),
          IdrField(
            label: 'Invitation expires in',
            child: IdrSelect<int>(
              value: _days,
              options: const [
                IdrOption(value: 1, label: '24 hours'),
                IdrOption(value: 7, label: '7 days'),
                IdrOption(value: 30, label: '30 days'),
              ],
              onChanged: (v) => setState(() => _days = v),
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            IdrAlert(tone: IdrTone.error, title: 'Invitation not sent', message: _error),
          ],
        ],
        actions: [
          IdrButton(
            label: 'Cancel',
            variant: IdrButtonVariant.ghost,
            onPressed: _busy ? null : () => Navigator.pop(context),
          ),
          IdrButton(
            label: 'Send invitation',
            variant: IdrButtonVariant.primary,
            loading: _busy,
            onPressed: _busy ? null : _send,
          ),
        ],
      );
}

/// Add someone to a zone: email checked first, refusal shown inline.
class _AddToZoneDialog extends StatefulWidget {
  const _AddToZoneDialog({required this.controller, required this.zone});

  final TargetController controller;
  final String zone;

  @override
  State<_AddToZoneDialog> createState() => _AddToZoneDialogState();
}

class _AddToZoneDialogState extends State<_AddToZoneDialog> {
  final _email = TextEditingController();
  String _role = 'auto';
  String? _emailError;
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _email.dispose();
    super.dispose();
  }

  Future<void> _add() async {
    final problem = emailProblem(_email.text);
    setState(() {
      _emailError = problem;
      _error = null;
    });
    if (problem != null) return;
    setState(() => _busy = true);
    try {
      await widget.controller.target.setZoneRole(
        zone: widget.zone,
        email: _email.text.trim().toLowerCase(),
        role: _role == 'auto' ? null : _role,
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) setState(() => _error = describeError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => IdrFormDialog(
        title: 'Add someone to ${widget.zone}',
        icon: Icons.person_add_alt,
        body: [
          IdrField(
            label: 'Email',
            required: true,
            error: _emailError,
            child: IdrTextField(
              controller: _email,
              hint: 'name@acme.com',
              keyboardType: TextInputType.emailAddress,
              autofocus: true,
              enabled: !_busy,
              error: _emailError != null,
              onChanged: (_) {
                if (_emailError != null || _error != null) {
                  setState(() => _emailError = _error = null);
                }
              },
              onSubmitted: (_) => _add(),
            ),
          ),
          const SizedBox(height: 12),
          IdrField(
            label: 'Role',
            hint: 'Only the organization owner makes admins.',
            child: IdrSelect<String>(
              value: _role,
              options: const [
                IdrOption(value: 'auto', label: 'Admin if the zone has none, else member'),
                IdrOption(value: 'admin', label: 'Zone admin'),
                IdrOption(value: 'member', label: 'Member'),
              ],
              onChanged: (v) => setState(() => _role = v),
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            IdrAlert(tone: IdrTone.error, title: 'Not added', message: _error),
          ],
        ],
        actions: [
          IdrButton(
            label: 'Cancel',
            variant: IdrButtonVariant.ghost,
            onPressed: _busy ? null : () => Navigator.pop(context),
          ),
          IdrButton(
            label: 'Add',
            variant: IdrButtonVariant.primary,
            loading: _busy,
            onPressed: _busy ? null : _add,
          ),
        ],
      );
}
