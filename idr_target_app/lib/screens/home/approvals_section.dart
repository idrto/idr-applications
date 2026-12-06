import 'package:material_ui/material_ui.dart';
import 'package:idr_target/idr_target.dart';

import '../../target/target_controller.dart';
import '../../ui/index.dart';
import 'approved_devices.dart';

/// Pending enrollments an admin machine reviews (`idr <mode> pending|approve|reject`).
class ApprovalsSection extends StatefulWidget {
  const ApprovalsSection({super.key, required this.controller, this.onChanged});

  final TargetController controller;
  final VoidCallback? onChanged;

  @override
  State<ApprovalsSection> createState() => _ApprovalsSectionState();
}

class _ApprovalsSectionState extends State<ApprovalsSection> {
  List<EnrollmentRequest>? _pending;
  Set<String> _keys = const {};
  String? _loadError;
  bool _loading = false;
  int _devicesKey = 0;
  String _tab = 'pending';
  int? _approvedCount;

  TargetController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final p = await c.pendingRequests();
      final k = await c.zoneKeysHere();
      if (mounted) {
        setState(() {
          _pending = p;
          _keys = k;
          _devicesKey++;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _loadError = describeError(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _review(EnrollmentRequest r) async {
    // Sources: the Targets this admin may grant (billing scopes the list).
    var targets = const <({String host, String? zone})>[];
    if (r.kind == 'machine_source' && c.plan == IdrBusinessPlan.enterprise) {
      try {
        targets = [
          for (final d in (await c.target.credentialList()).credentials)
            if (d['kind'] == 'machine_target' &&
                d['status'] == 'active' &&
                d['host'] is String)
              (host: d['host'] as String, zone: d['zone'] as String?),
        ];
      } catch (_) {
        // Requested Target only stays available.
      }
    }
    if (!mounted) return;
    final decision = await showDialog<
        ({String action, String zone, SourceTargetAccess? access})>(
      context: context,
      builder: (_) => ReviewRequestDialog(
        request: r,
        zones: c.plan == IdrBusinessPlan.enterprise &&
                r.zone == null &&
                !r.isZoneKey
            ? _keys
            : const {},
        targets: targets,
        enterprise: c.plan == IdrBusinessPlan.enterprise,
      ),
    );
    if (decision == null) return;
    if (decision.action == 'approve') {
      await c.approve(
        r,
        zone: decision.zone.isEmpty ? null : decision.zone,
        access: decision.access,
      );
    } else {
      await c.reject(r);
    }
    await _load();
    widget.onChanged?.call();
  }

  @override
  Widget build(BuildContext context) {
    final pending = _pending;
    final reg = c.registration;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        IdrPageHeader(
          title: 'Approvals',
          subtitle: 'Manage device requests and access.',
          actions: Tooltip(
            message: 'Refresh',
            child: IdrButton(
              label: '',
              icon: Icons.refresh,
              size: IdrButtonSize.md,
              loading: _loading,
              onPressed: _loading ? null : _load,
            ),
          ),
        ),
        if (_loadError != null) ...[
          IdrAlert(
            tone: IdrTone.error,
            title: 'Could not load requests',
            message: _loadError,
          ),
          const SizedBox(height: 12),
        ],
        IdrCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 6, 8, 0),
                child: IdrTabs(
                  tabs: [
                    IdrTab(
                      id: 'pending',
                      label: 'Pending requests',
                      count: pending?.length,
                    ),
                    IdrTab(
                      id: 'approved',
                      label: 'Approved devices',
                      count: _approvedCount,
                    ),
                  ],
                  activeId: _tab,
                  onChanged: (id) => setState(() => _tab = id),
                ),
              ),
              // Both stay built: the Approved count shows on its tab, and a
              // revoke there (a freed seat) refreshes Pending.
              Offstage(
                offstage: _tab != 'pending',
                child: pending == null
                    ? const Padding(
                        padding: EdgeInsets.all(32),
                        child: Center(
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      )
                    : pending.isEmpty
                    ? IdrEmpty(
                        icon: Icons.verified_user_outlined,
                        title: 'No pending requests',
                        description: reg == null
                            ? 'Nobody can enroll yet. Register this machine as a Target first.'
                            : 'People appear here after they run: idrs enroll ${dnsFqhn(reg.verifiedFqhn)}'
                                  '${c.plan == IdrBusinessPlan.enterprise ? ' --org <org-slug>' : ''}',
                      )
                    : Column(
                        children: [
                          for (final (i, r) in pending.indexed) ...[
                            if (i > 0)
                              const Divider(height: 1, color: IdrColors.zinc200),
                            _RequestRow(
                              request: r,
                              onReview: c.busy ? null : () => _review(r),
                            ),
                          ],
                        ],
                      ),
              ),
              Offstage(
                offstage: _tab != 'approved',
                // Owners free a seat here (revoke an old device), then
                // approve the replacement. Separate from trial conversion.
                child: ApprovedDevices(
                  key: ValueKey(_devicesKey),
                  controller: c,
                  machinesOnly: true,
                  onChanged: _load,
                  onCount: (n) {
                    if (mounted && n != _approvedCount) {
                      setState(() => _approvedCount = n);
                    }
                  },
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

String _kindName(EnrollmentRequest r) => switch (r.kind) {
  'zone_authority' => 'Zone key',
  'machine_source' => 'Source',
  _ => 'Target',
};

/// "Source · Requests access to laptop" and the like.
String _requestLine(EnrollmentRequest r) => switch (r.kind) {
  'zone_authority' => 'Zone key · ${r.zone ?? 'root'}',
  'machine_source' =>
    'Source · ${r.target == null ? 'Requests access' : 'Requests access to ${shortDeviceName(r.target!)}'}',
  _ => 'Target · Requests to join${r.zone == null ? '' : ' ${r.zone}'}',
};

/// "Just now", "5 min ago", "3 h ago", then the date.
String _ago(DateTime t) {
  final d = DateTime.now().difference(t);
  if (d.inMinutes < 1) return 'Just now';
  if (d.inHours < 1) return '${d.inMinutes} min ago';
  if (d.inDays < 1) return '${d.inHours} h ago';
  return _when(t);
}

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/// "Today, 7:55 PM", "Yesterday, 9:02 AM", "Dec 1, 9:02 AM".
String _when(DateTime utc) {
  final t = utc.toLocal();
  final now = DateTime.now();
  final days = DateTime(now.year, now.month, now.day)
      .difference(DateTime(t.year, t.month, t.day))
      .inDays;
  final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
  final time = '$h:${t.minute.toString().padLeft(2, '0')} ${t.hour < 12 ? 'AM' : 'PM'}';
  final day = switch (days) {
    0 => 'Today',
    1 => 'Yesterday',
    _ => '${_months[t.month - 1]} ${t.day}',
  };
  return '$day, $time';
}

Widget _deviceTile(IconData icon, {double size = 44}) => Container(
  width: size,
  height: size,
  decoration: BoxDecoration(
    color: IdrColors.blue50,
    borderRadius: BorderRadius.circular(IdrRadius.lg),
  ),
  child: Icon(icon, size: size * 0.45, color: IdrColors.accent),
);

class _RequestRow extends StatelessWidget {
  const _RequestRow({required this.request, required this.onReview});

  final EnrollmentRequest request;
  final VoidCallback? onReview;

  @override
  Widget build(BuildContext context) {
    final r = request;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Row(
        children: [
          _deviceTile(kindIcon(r.kind)),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  r.hostLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: IdrText.display(size: 15),
                ),
                const SizedBox(height: 3),
                Text(
                  _requestLine(r),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: IdrText.body(size: 12, color: IdrColors.zinc500),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Text(
            _ago(r.submittedAt),
            style: IdrText.body(size: 13, color: IdrColors.zinc500),
          ),
          const SizedBox(width: 14),
          IdrButton(
            label: 'Review',
            variant: IdrButtonVariant.primary,
            size: IdrButtonSize.md,
            onPressed: onReview,
          ),
        ],
      ),
    );
  }
}

/// Review access request: who and what, identity details on demand, the
/// warning, then Reject / Approve device. Pops `(action, zone)`.
class ReviewRequestDialog extends StatefulWidget {
  const ReviewRequestDialog({
    super.key,
    required this.request,
    this.zones = const {},
    this.targets = const [],
    this.enterprise = false,
  });

  final EnrollmentRequest request;

  /// Active Targets this admin may grant a Source (Enterprise).
  final List<({String host, String? zone})> targets;
  final bool enterprise;

  /// Enterprise: zone keys this machine can sign under (empty: no choice).
  final Set<String> zones;

  @override
  State<ReviewRequestDialog> createState() => _ReviewRequestDialogState();
}

class _ReviewRequestDialogState extends State<ReviewRequestDialog> {
  // A zoned request is signed in its own zone (billing refuses another).
  late String _zone = widget.request.zone ?? '';
  bool _details = false;
  SourceTargetMode _mode = SourceTargetMode.requested;
  final Set<String> _picked = {};
  String? _error;

  EnrollmentRequest get r => widget.request;

  @override
  void initState() {
    super.initState();
    // Pre-pick the requested Target once; the admin may untick it.
    _picked.addAll(widget.targets.map((t) => t.host).where(_isRequested));
  }

  bool get _isSource => r.kind == 'machine_source';

  /// Same Target as the request (names may differ only in `.idr.to`).
  bool _isRequested(String host) =>
      r.target != null &&
      host.replaceAll(RegExp(r'\.idr\.to$'), '') ==
          r.target!.replaceAll(RegExp(r'\.idr\.to$'), '');

  void _done(String action) {
    SourceTargetAccess? access;
    if (action == 'approve' && _isSource && widget.enterprise) {
      if (_mode == SourceTargetMode.selected && _picked.isEmpty) {
        setState(() => _error = 'Select at least one Target.');
        return;
      }
      access = SourceTargetAccess(_mode, _picked.toList());
    }
    Navigator.pop(context, (action: action, zone: _zone, access: access));
  }

  /// Requested Target only (default) / selected / every Target in the zone.
  List<Widget> _targetAccess() {
    final zone = r.zone;
    final inZone = [
      for (final t in widget.targets)
        if (t.zone == zone || _isRequested(t.host)) t.host,
    ];
    final others = [
      for (final t in widget.targets)
        if (!inZone.contains(t.host)) t.host,
    ];
    Widget pick(String host) => IdrChoice(
          title: dnsFqhn(host),
          mono: true,
          checkbox: true,
          selected: _picked.contains(host),
          onTap: () => setState(() {
            _error = null;
            _picked.contains(host) ? _picked.remove(host) : _picked.add(host);
          }),
        );
    return [
      const SizedBox(height: 10),
      Text(
        'Target access',
        style: IdrText.body(
          size: 13,
          weight: FontWeight.w600,
          color: IdrColors.zinc800,
        ),
      ),
      const SizedBox(height: 6),
      IdrChoice(
        title: 'Requested Target only',
        description: 'Default · one Target',
        selected: _mode == SourceTargetMode.requested,
        onTap: r.target == null
            ? null
            : () => setState(() => _mode = SourceTargetMode.requested),
      ),
      IdrChoice(
        title: 'Selected Targets',
        description: 'Choose specific Targets you manage.',
        selected: _mode == SourceTargetMode.selected,
        onTap: () => setState(() => _mode = SourceTargetMode.selected),
      ),
      if (_mode == SourceTargetMode.selected)
        Padding(
          padding: const EdgeInsets.only(left: 22),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final h in inZone) pick(h),
              if (others.isNotEmpty) ...[
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Text(
                    'Other zones (explicit cross-zone access)',
                    style: IdrText.body(size: 12, color: IdrColors.zinc500),
                  ),
                ),
                for (final h in others) pick(h),
              ],
              if (widget.targets.isEmpty)
                Text(
                  'No other Targets you manage.',
                  style: IdrText.body(size: 12, color: IdrColors.zinc500),
                ),
            ],
          ),
        ),
      IdrChoice(
        title: 'All Targets in ${zone == null ? 'the organization root' : 'zone $zone'}',
        description: 'Includes current and future Targets, not sub-zones.',
        selected: _mode == SourceTargetMode.zone,
        onTap: () => setState(() => _mode = SourceTargetMode.zone),
      ),
      if (_error != null)
        Text(_error!, style: IdrText.body(size: 12, color: IdrColors.red600)),
      const SizedBox(height: 4),
      Text(
        'Service-level permissions still apply (Services page).',
        style: IdrText.body(size: 12, color: IdrColors.zinc500),
      ),
    ];
  }

  Widget _row(String label, Widget value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: Row(
      children: [
        Text(label, style: IdrText.body(size: 13, color: IdrColors.zinc500)),
        const SizedBox(width: 16),
        Expanded(
          child: Align(
            alignment: Alignment.centerRight,
            child: DefaultTextStyle(
              style: IdrText.body(size: 13, color: IdrColors.zinc800),
              textAlign: TextAlign.right,
              child: value,
            ),
          ),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final email = r.requesterEmail;
    return Dialog(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(16),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(IdrRadius.xl),
        side: const BorderSide(color: IdrColors.zinc200),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Review access request',
                      style: IdrText.display(size: 17),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close, size: 18, color: IdrColors.zinc500),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  _deviceTile(kindIcon(r.kind), size: 48),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          r.hostLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: IdrText.display(size: 17),
                        ),
                        Text(
                          r.isZoneKey ? 'Zone key' : '${_kindName(r)} device',
                          style: IdrText.body(size: 13, color: IdrColors.zinc500),
                        ),
                      ],
                    ),
                  ),
                  Text(
                    'Pending',
                    style: IdrText.body(
                      size: 12,
                      weight: FontWeight.w600,
                      color: IdrColors.amber600,
                    ),
                  ),
                ],
              ),
              const Divider(height: 28, color: IdrColors.zinc200),
              if (r.target != null)
                _row(
                  'Requesting access to',
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.laptop_outlined, size: 14, color: IdrColors.zinc600),
                      const SizedBox(width: 4),
                      Text(
                        shortDeviceName(r.target!),
                        style: IdrText.body(size: 13, weight: FontWeight.w600, color: IdrColors.zinc900),
                      ),
                    ],
                  ),
                ),
              _row(
                'Requested by',
                Text(
                  email.isEmpty
                      ? 'Not provided'
                      : r.external
                          ? '$email · outside the organization'
                          : email,
                  style: email.isEmpty
                      ? IdrText.body(size: 13, color: IdrColors.zinc500)
                      : null,
                ),
              ),
              if (r.kind != 'zone_authority')
                _row('Zone', Text(r.zone ?? 'Root (no zone)')),
              _row('Requested at', Text(_when(r.submittedAt))),
              _row(
                'Device seats required',
                Text(
                  r.isZoneKey ? 'None' : '1 seat',
                  style: IdrText.body(size: 13, weight: FontWeight.w600, color: IdrColors.zinc900),
                ),
              ),
              if (widget.zones.isNotEmpty && r.zone == null) ...[
                const SizedBox(height: 8),
                IdrField(
                  label: 'Sign under zone',
                  child: IdrSelect<String>(
                    value: _zone,
                    options: [
                      const IdrOption(
                        value: '',
                        label: 'No zone (directly under the root)',
                      ),
                      for (final z in widget.zones) IdrOption(value: z, label: z),
                    ],
                    onChanged: (v) => setState(() => _zone = v),
                  ),
                ),
              ],
              if (_isSource && widget.enterprise) ..._targetAccess(),
              const SizedBox(height: 10),
              _IdentityDetails(
                request: r,
                open: _details,
                onToggle: () => setState(() => _details = !_details),
              ),
              const SizedBox(height: 12),
              const IdrAlert(
                tone: IdrTone.warning,
                title: 'Only approve devices you recognise',
                message:
                    'Approval issues a certificate and uses one device seat. '
                    'Verify the device identity before approving.',
              ),
              const Divider(height: 32, color: IdrColors.zinc200),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  _RejectButton(onPressed: () => _done('reject')),
                  const SizedBox(width: 10),
                  IdrButton(
                    label: 'Approve device',
                    icon: Icons.check,
                    variant: IdrButtonVariant.primary,
                    size: IdrButtonSize.lg,
                    onPressed: () => _done('approve'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Outlined, red text: a clear but secondary choice.
class _RejectButton extends StatelessWidget {
  const _RejectButton({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => OutlinedButton(
    onPressed: onPressed,
    style: OutlinedButton.styleFrom(
      foregroundColor: IdrColors.red600,
      side: const BorderSide(color: IdrColors.red200),
      minimumSize: const Size(0, 36),
      padding: const EdgeInsets.symmetric(horizontal: 18),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(IdrRadius.sm),
      ),
      textStyle: IdrText.body(weight: FontWeight.w600),
    ),
    child: const Text('Reject'),
  );
}

/// Collapsible: full address, zone, Key SKI, request ID.
class _IdentityDetails extends StatelessWidget {
  const _IdentityDetails({
    required this.request,
    required this.open,
    required this.onToggle,
  });

  final EnrollmentRequest request;
  final bool open;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final r = request;
    return Container(
      decoration: BoxDecoration(
        border: Border.all(color: IdrColors.zinc200),
        borderRadius: BorderRadius.circular(IdrRadius.lg),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: onToggle,
            borderRadius: BorderRadius.circular(IdrRadius.lg),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Row(
                children: [
                  const Icon(Icons.fingerprint, size: 18, color: IdrColors.zinc500),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Device identity details',
                      style: IdrText.body(size: 13, weight: FontWeight.w600, color: IdrColors.zinc700),
                    ),
                  ),
                  Icon(
                    open ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down,
                    size: 18,
                    color: IdrColors.zinc500,
                  ),
                ],
              ),
            ),
          ),
          if (open)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
              child: IdrInfoGroup(
                rows: [
                  IdrInfoRow(
                    label: 'Address',
                    value: SelectableText(
                      r.verifiedFqhn == null ? r.hostLabel : dnsFqhn(r.verifiedFqhn!),
                    ),
                    mono: true,
                  ),
                  if (r.target != null)
                    IdrInfoRow(
                      label: 'For Target',
                      value: SelectableText(dnsFqhn(r.target!)),
                      mono: true,
                    ),
                  IdrInfoRow(label: 'Zone', value: Text(r.zone ?? '(root)')),
                  if (r.subjectSki != null)
                    IdrInfoRow(
                      label: 'Key SKI',
                      value: SelectableText(r.subjectSki!),
                      mono: true,
                    ),
                  IdrInfoRow(
                    label: 'Request ID',
                    value: SelectableText(r.id),
                    mono: true,
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
