import 'package:material_ui/material_ui.dart';
import 'package:idr_target/idr_target.dart';

import '../../target/target_controller.dart';
import '../../ui/index.dart';

/// Approved devices as billing records them, with seat usage and Revoke
/// (revokes the certificate and releases the machine seat in one step).
/// Owners only: billing refuses everyone else. Personal and Enterprise use
/// the same list. No card of its own: the caller places it.
class ApprovedDevices extends StatefulWidget {
  const ApprovedDevices({
    super.key,
    required this.controller,
    this.machinesOnly = false,
    this.onChanged,
    this.onCount,
  });

  final TargetController controller;

  /// Targets and Sources only (no zone keys or admin roots).
  final bool machinesOnly;

  /// After a revoke: a seat may be free for a pending request.
  final VoidCallback? onChanged;

  /// Active devices after each load (a tab badge).
  final ValueChanged<int>? onCount;

  @override
  State<ApprovedDevices> createState() => _ApprovedDevicesState();
}

const _machineKinds = {'machine_target', 'machine_source'};

String _kindLabel(Object? kind) => switch (kind) {
  'machine_target' => 'Target',
  'machine_source' => 'Source',
  'zone_authority' => 'Zone key',
  'root_admin' || 'interim_admin' => 'Admin key',
  _ => '${kind ?? '-'}',
};

IconData kindIcon(Object? kind) => switch (kind) {
  'machine_target' => Icons.laptop_outlined,
  'machine_source' => Icons.desktop_windows_outlined,
  'zone_authority' => Icons.key_outlined,
  _ => Icons.admin_panel_settings_outlined,
};

/// `laptop--acme.idr.to` (or `laptop.acme…`) → `laptop`.
String shortDeviceName(String name) {
  final host = TargetFqhn.parts(name)?.host;
  if (host != null) return host.split('.').first;
  final dashes = name.indexOf('--');
  if (dashes > 0) return name.substring(0, dashes);
  final dot = name.indexOf('.');
  return dot > 0 ? name.substring(0, dot) : name;
}

String _seatLabel(Map<String, dynamic> d) => switch (d['seatStatus']) {
  'active' => switch (d['seatFunding']) {
    'trial' => 'In use (trial)',
    'paid' => 'In use (plan)',
    _ => 'In use',
  },
  'released' => 'Released',
  _ => '-',
};

class _ApprovedDevicesState extends State<ApprovedDevices> {
  List<Map<String, dynamic>>? _devices;
  Map<String, dynamic>? _seats;
  String? _error;
  final _open = <String>{};

  TargetController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await c.target.credentialList();
      if (!mounted) return;
      final devices = [
        for (final x in r.credentials)
          if (!widget.machinesOnly || _machineKinds.contains(x['kind'])) x,
      ];
      setState(() {
        _devices = devices;
        _seats = r.seats;
        _error = null;
      });
      widget.onCount?.call(
        devices.where((d) => d['status'] == 'active').length,
      );
    } catch (e) {
      final text = describeError(e);
      if (mounted) {
        setState(
          () => _error = text.contains('(HTTP 403)')
              ? 'Only the account owner can see and revoke devices'
                    '${c.org == null ? '' : ' (you are ${c.org!.role})'}.'
              : text.contains('NOT_REGISTERED')
              ? 'No machines are registered with billing yet. Approved devices appear here.'
              : text,
        );
      }
    }
  }

  bool _isThisMachine(Map<String, dynamic> d) {
    final ski = c.registration?.machineSki;
    return ski != null && d['ski'] == ski;
  }

  Future<void> _revoke(Map<String, dynamic> d) async {
    final name = d['friendlyName'] ?? d['host'] ?? d['ski'];
    final retry = d['status'] == 'revoked';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(retry ? 'Release the seat of $name?' : 'Revoke $name?'),
        content: Text(
          [
            if (!retry)
              'Its certificate is revoked and its seat is released, so you '
                  'can approve a replacement.',
            if (retry) 'Its certificate is already revoked; this frees its seat.',
            'New connections are refused within about 5 minutes. '
                'Connections already open may continue until they close.',
            'Your trial or plan dates do not change.',
            if (_isThisMachine(d))
              'This is THIS machine: it stops accepting connections.',
          ].join('\n\n'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(retry ? 'Release seat' : 'Revoke'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await c.revokeCredential('${d['ski']}', reason: 'replaced');
    await _load();
    widget.onChanged?.call();
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: IdrAlert(
          tone: IdrTone.info,
          title: 'Devices unavailable',
          message: _error,
        ),
      );
    }
    final devices = _devices;
    if (devices == null) {
      return const Padding(
        padding: EdgeInsets.all(32),
        child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
      );
    }
    final seats = _seats;
    final limit = (seats?['limit'] as num?)?.toInt() ?? 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (limit > 0) ...[
          _SeatSummary(
            used: (seats!['used'] as num?)?.toInt() ?? 0,
            limit: limit,
            funding: seats['funding'] as String?,
          ),
          const Divider(height: 1, color: IdrColors.zinc200),
        ],
        if (devices.isEmpty)
          const IdrEmpty(
            icon: Icons.devices_other,
            title: 'No devices yet',
            description: 'Approved Targets and Sources appear here.',
          ),
        for (final (i, d) in devices.indexed) ...[
          if (i > 0) const Divider(height: 1, color: IdrColors.zinc200),
          _DeviceRow(
            device: d,
            thisDevice: _isThisMachine(d),
            open: _open.contains(d['ski']),
            busy: c.busy,
            onToggle: () => setState(() {
              final ski = '${d['ski']}';
              if (!_open.remove(ski)) _open.add(ski);
            }),
            onRevoke: () => _revoke(d),
          ),
        ],
      ],
    );
  }
}

/// "Device seats · 1 of 2 used" with a bar and what funds them.
class _SeatSummary extends StatelessWidget {
  const _SeatSummary({required this.used, required this.limit, this.funding});

  final int used;
  final int limit;
  final String? funding;

  @override
  Widget build(BuildContext context) {
    final full = used >= limit;
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Device seats',
                  style: IdrText.body(size: 13, color: IdrColors.zinc500),
                ),
                const SizedBox(height: 4),
                Text('$used of $limit used', style: IdrText.display(size: 18)),
              ],
            ),
          ),
          SizedBox(
            width: 128,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(3),
                  child: LinearProgressIndicator(
                    value: (used / limit).clamp(0, 1).toDouble(),
                    minHeight: 6,
                    backgroundColor: IdrColors.zinc200,
                    color: full ? IdrColors.warning : IdrColors.accent,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  switch (funding) {
                    'trial' => 'Trial plan',
                    'paid+trial' => 'Plan + trial',
                    _ => 'Paid plan',
                  },
                  style: IdrText.body(size: 12, color: IdrColors.zinc500),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// One device: name, kind and seat, status, ⋯ (details, revoke). Details
/// (full address, certificate, Key SKI) open below.
class _DeviceRow extends StatelessWidget {
  const _DeviceRow({
    required this.device,
    required this.thisDevice,
    required this.open,
    required this.busy,
    required this.onToggle,
    required this.onRevoke,
  });

  final Map<String, dynamic> device;
  final bool thisDevice;
  final bool open;
  final bool busy;
  final VoidCallback onToggle;
  final VoidCallback onRevoke;

  @override
  Widget build(BuildContext context) {
    final d = device;
    final revoked = d['status'] == 'revoked';
    final active = d['status'] == 'active';
    final seatHeld = d['seatStatus'] == 'active';
    final host = d['host'] as String?;
    final name = shortDeviceName('${d['friendlyName'] ?? host ?? '-'}');
    // A revoked device still holding a seat (an interrupted revoke) gets
    // Release seat: the same call, retried.
    final action = revoked ? (seatHeld ? 'Release seat' : null) : 'Revoke';
    final muted = revoked ? IdrColors.zinc400 : IdrColors.zinc900;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 10, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: IdrColors.zinc100,
                  borderRadius: BorderRadius.circular(IdrRadius.lg),
                ),
                child: Icon(
                  kindIcon(d['kind']),
                  size: 20,
                  color: revoked ? IdrColors.zinc400 : IdrColors.zinc700,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text.rich(
                      TextSpan(
                        text: name,
                        style: IdrText.display(size: 15, color: muted),
                        children: [
                          if (thisDevice)
                            TextSpan(
                              text: '  (This device)',
                              style: IdrText.body(
                                size: 12,
                                weight: FontWeight.w600,
                                color: IdrColors.zinc400,
                              ),
                            ),
                        ],
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '${_kindLabel(d['kind'])} · '
                      '${seatHeld ? 'Uses 1 seat' : 'No seat used'}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: IdrText.body(size: 12, color: IdrColors.zinc500),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              if (active) ...[
                Container(
                  width: 6,
                  height: 6,
                  decoration: const BoxDecoration(
                    color: IdrColors.online,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 6),
              ],
              Text(
                active
                    ? 'Active'
                    : revoked
                    ? 'Revoked'
                    : '${d['status'] ?? '-'}',
                style: IdrText.body(
                  size: 13,
                  color: active ? IdrColors.green700 : IdrColors.zinc500,
                ),
              ),
              PopupMenuButton<String>(
                tooltip: 'Device actions',
                icon: const Icon(
                  Icons.more_horiz,
                  size: 18,
                  color: IdrColors.zinc500,
                ),
                color: Colors.white,
                surfaceTintColor: Colors.transparent,
                position: PopupMenuPosition.under,
                onSelected: (v) => v == 'details' ? onToggle() : onRevoke(),
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: 'details',
                    child: Text(open ? 'Hide details' : 'Show details'),
                  ),
                  if (action != null)
                    PopupMenuItem(
                      value: 'revoke',
                      enabled: !busy,
                      child: Text(
                        action,
                        style: const TextStyle(color: IdrColors.red600),
                      ),
                    ),
                ],
              ),
            ],
          ),
          if (open)
            Padding(
              padding: const EdgeInsets.fromLTRB(58, 8, 8, 0),
              child: IdrInfoGroup(
                rows: [
                  if (host != null)
                    IdrInfoRow(
                      label: 'Address',
                      value: SelectableText(dnsFqhn(host)),
                      mono: true,
                    ),
                  IdrInfoRow(
                    label: 'Owner',
                    value: Text('${d['owner'] ?? '-'}'),
                  ),
                  IdrInfoRow(
                    label: 'Certificate',
                    value: Text('${d['status'] ?? '-'}'),
                  ),
                  IdrInfoRow(label: 'Seat', value: Text(_seatLabel(d))),
                  if (d['zone'] != null)
                    IdrInfoRow(label: 'Zone', value: Text('${d['zone']}')),
                  IdrInfoRow(
                    label: 'Key SKI',
                    value: SelectableText('${d['ski'] ?? '-'}'),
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
