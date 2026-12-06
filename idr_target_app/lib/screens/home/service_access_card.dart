import 'package:idr_target/idr_target.dart';
import 'package:material_ui/material_ui.dart';

import '../../target/target_controller.dart';
import '../../ui/index.dart';
import 'approved_devices.dart' show shortDeviceName;

/// Enterprise: which approved Sources may use which of this Target's
/// services. Global defaults for every authorized Source, then per-Source
/// Inherit / Allow / Deny. Billing stores it; Presence and the Target
/// enforce it on every connection (zone policies stay a ceiling).
class ServiceAccessCard extends StatefulWidget {
  const ServiceAccessCard({
    super.key,
    required this.controller,
    required this.target,
    required this.services,
  });

  final TargetController controller;

  /// This device's Target FQHN.
  final String target;

  /// Exposed service names on this Target.
  /// This Target's services: permanent ID → name. Grants are keyed by ID.
  final Map<String, String> services;

  @override
  State<ServiceAccessCard> createState() => _ServiceAccessCardState();
}

class _ServiceAccessCardState extends State<ServiceAccessCard> {
  TargetServicePolicy? _policy;
  List<TargetServiceSource> _sources = const [];
  String? _error;
  String? _saveError;
  bool _loading = true;
  bool _saving = false;
  bool _dirty = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final r = await widget.controller.target.targetServices(widget.target);
      if (!mounted) return;
      // Policies saved before service IDs: re-key names to IDs (no widening).
      final idByName = {for (final e in widget.services.entries) e.value: e.key};
      final migrated = r.policy.migrateNames(idByName);
      setState(() {
        _policy = r.policy;
        _sources = r.sources;
        _dirty = migrated;
      });
    } catch (e) {
      if (mounted) setState(() => _error = describeError(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _save() async {
    final p = _policy;
    if (p == null) return;
    setState(() {
      _saving = true;
      _saveError = null;
    });
    try {
      await widget.controller.target.setTargetServices(widget.target, p);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Service access saved')),
      );
      await _load();
    } catch (e) {
      // Keep the unsaved edits on screen; nothing was stored.
      if (mounted) setState(() => _saveError = describeError(e));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _edit(VoidCallback f) => setState(() {
        f();
        _dirty = true;
      });

  @override
  Widget build(BuildContext context) {
    final p = _policy;
    final services = widget.services;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: IdrCard(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text('Source access', style: IdrText.display(size: 14)),
                ),
                Tooltip(
                  message: 'Refresh',
                  child: IdrButton(
                    label: '',
                    icon: Icons.refresh,
                    size: IdrButtonSize.sm,
                    loading: _loading,
                    onPressed: _loading ? null : _load,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              'All Sources means only approved Sources allowed to reach this '
              'Target. Services not allowed here are denied. Zone policies '
              'always win.',
              style: IdrText.body(size: 12, color: IdrColors.zinc500),
            ),
            const SizedBox(height: 12),
            if (_error != null)
              IdrAlert(
                tone: IdrTone.error,
                title: 'Could not load service access',
                message: _error,
              )
            else if (p == null)
              const SizedBox(height: 24)
            else ...[
              IdrField(
                label: 'Global policy',
                child: IdrSelect<bool>(
                  value: p.all,
                  options: const [
                    IdrOption(value: false, label: 'Selected services'),
                    IdrOption(
                      value: true,
                      label: 'All current and future services',
                    ),
                  ],
                  onChanged: (v) => _edit(() => p.all = v),
                ),
              ),
              const SizedBox(height: 12),
              if (services.isEmpty)
                Text(
                  'Add a service to manage its access.',
                  style: IdrText.body(size: 12, color: IdrColors.zinc500),
                )
              else
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: _matrix(p, services),
                ),
              if (_sources.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    'No approved Sources reach this Target yet. New ones '
                    'follow the global policy.',
                    style: IdrText.body(size: 12, color: IdrColors.zinc500),
                  ),
                ),
              if (_saveError != null) ...[
                const SizedBox(height: 12),
                IdrAlert(
                  tone: IdrTone.error,
                  title: 'Not saved',
                  message: _saveError,
                ),
              ],
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerRight,
                child: IdrButton(
                  label: 'Save permissions',
                  variant: IdrButtonVariant.primary,
                  size: IdrButtonSize.sm,
                  loading: _saving,
                  onPressed: _dirty && !_saving ? _save : null,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _matrix(TargetServicePolicy p, Map<String, String> catalog) {
    final services = catalog.keys.toList()
      ..sort((a, b) => catalog[a]!.compareTo(catalog[b]!));
    final head = IdrText.body(size: 12, color: IdrColors.zinc500);
    TableRow row(List<Widget> cells) => TableRow(
          decoration: const BoxDecoration(
            border: Border(bottom: BorderSide(color: IdrColors.zinc200)),
          ),
          children: [
            for (final c in cells)
              Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
                child: c,
              ),
          ],
        );
    return Table(
      defaultColumnWidth: const IntrinsicColumnWidth(),
      defaultVerticalAlignment: TableCellVerticalAlignment.middle,
      children: [
        row([
          Text('Source', style: head),
          for (final s in services) Text(catalog[s]!, style: head),
        ]),
        row([
          _sourceCell('All Sources', 'Global default'),
          for (final s in services)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Checkbox(
                  value: p.all || p.services.contains(s),
                  onChanged: p.all
                      ? null
                      : (v) => _edit(() => v == true
                          ? p.services.add(s)
                          : p.services.remove(s)),
                ),
                Text('Allow', style: IdrText.body(size: 12)),
              ],
            ),
        ]),
        for (final src in _sources)
          row([
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _sourceCell(
                  shortDeviceName(src.host),
                  src.external
                      ? '${src.requestedBy ?? 'SSO user'} · outside the org'
                      : (src.requestedBy ?? 'Source-specific'),
                ),
                SizedBox(
                  width: 180,
                  child: IdrSelect<bool>(
                    value: p.source(src.ski).all,
                    options: const [
                      IdrOption(value: false, label: 'Individual rules'),
                      IdrOption(value: true, label: 'All current & future'),
                    ],
                    onChanged: (v) => _edit(() => p.source(src.ski).all = v),
                  ),
                ),
              ],
            ),
            for (final s in services) _ruleCell(p, src.ski, s),
          ]),
      ],
    );
  }

  Widget _sourceCell(String title, String subtitle) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: IdrText.body(
              size: 13,
              weight: FontWeight.w600,
              color: IdrColors.zinc800,
            ),
          ),
          Text(subtitle, style: IdrText.body(size: 12, color: IdrColors.zinc500)),
        ],
      );

  Widget _ruleCell(TargetServicePolicy p, String ski, String service) {
    final settings = p.source(ski);
    final allowed = p.allows(ski, service);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 112,
          child: IdrSelect<ServiceRule>(
            value: settings.rule(service),
            options: const [
              IdrOption(value: ServiceRule.inherit, label: 'Inherit'),
              IdrOption(value: ServiceRule.allow, label: 'Allow'),
              IdrOption(value: ServiceRule.deny, label: 'Deny'),
            ],
            onChanged: (v) => _edit(() => settings.rules[service] = v),
          ),
        ),
        const SizedBox(height: 2),
        Text(
          allowed ? 'Allowed' : 'Denied',
          style: IdrText.body(
            size: 12,
            weight: FontWeight.w600,
            color: allowed ? IdrColors.green600 : IdrColors.zinc500,
          ),
        ),
      ],
    );
  }
}
