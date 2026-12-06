import 'package:material_ui/material_ui.dart';
import 'package:idr_target/idr_target.dart';

import 'package:flutter/services.dart';

import '../../target/target_controller.dart';
import '../../ui/index.dart';
import '../../widgets/common.dart';
import 'service_access_card.dart';

class ServicesSection extends StatefulWidget {
  const ServicesSection({super.key, required this.controller, this.onRegister});

  final TargetController controller;

  /// Opens the registration form (shown while this device is no Target).
  final VoidCallback? onRegister;

  @override
  State<ServicesSection> createState() => _ServicesSectionState();
}

class _ServicesSectionState extends State<ServicesSection> {
  TargetController get controller => widget.controller;

  /// Verified custom domains (browser addresses) and the private-access key.
  List<String> _webDomains = const [];
  String? _accessKey;

  @override
  void initState() {
    super.initState();
    _loadWeb();
  }

  Future<void> _loadWeb() async {
    final domains = await controller.domains() ?? const [];
    final key = await controller.target.webAccessKey();
    if (!mounted) return;
    setState(() {
      _webDomains = [
        for (final d in domains)
          if (d.verified) d.domain,
      ];
      _accessKey = key;
    });
  }

  /// Verified domains no service owns as its own domain (shared by path services).
  List<String> get _sharedDomains => [
    for (final d in _webDomains)
      if (!controller.state.services.any((s) => s.webHost == d)) d,
  ];

  /// Browser link for [s]; private links carry the key once (it becomes a cookie).
  String? _link(IdrServiceEntry s) {
    final String base;
    if (s.webHost != null) {
      base = 'https://${s.webHost}/';
    } else if (s.webPath != null && _sharedDomains.isNotEmpty) {
      final path = s.webPath == '/' ? '/' : '${s.webPath}/';
      base = 'https://${_sharedDomains.first}$path';
    } else {
      return null;
    }
    return s.webAccess == 'private' && _accessKey != null
        ? '$base?idr_key=$_accessKey'
        : base;
  }

  /// No Target yet: nothing to scan or add, one way forward.
  Widget _notRegistered(TargetController c) {
    final admin = c.isAdminMachine;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const IdrPageHeader(
          title: 'Services',
          subtitle: 'Manage services shared with approved Sources.',
        ),
        IdrCard(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 28),
          child: Column(
            children: [
              Container(
                width: 56,
                height: 56,
                decoration: BoxDecoration(
                  color: IdrColors.blue50,
                  borderRadius: BorderRadius.circular(IdrRadius.xl),
                ),
                child: const Icon(Icons.dns_outlined, size: 26, color: IdrColors.accent),
              ),
              const SizedBox(height: 16),
              Text(
                'Register this device as a Target',
                textAlign: TextAlign.center,
                style: IdrText.display(size: 17),
              ),
              const SizedBox(height: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 400),
                child: Text(
                  admin
                      ? 'This device is currently an Admin. Register it as a Target '
                            'to publish local applications and services.'
                      : 'Register it as a Target to publish local applications and services.',
                  textAlign: TextAlign.center,
                  style: IdrText.body(color: IdrColors.zinc500, height: 1.5),
                ),
              ),
              const SizedBox(height: 20),
              IdrButton(
                label: 'Register as Target',
                variant: IdrButtonVariant.primary,
                size: IdrButtonSize.lg,
                onPressed: c.busy ? null : widget.onRegister,
              ),
              if (admin) ...[
                const SizedBox(height: 14),
                Text(
                  'Your existing Admin permissions will remain unchanged.',
                  textAlign: TextAlign.center,
                  style: IdrText.body(size: 12, color: IdrColors.zinc400),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  IdrServiceKind _kind(IdrServiceEntry s) {
    final n = '${s.name} ${s.label ?? ''}'.toLowerCase();
    if (n.contains('ollama') || n.contains('lmstudio') || n.contains('llama')) {
      return IdrServiceKind.model;
    }
    return s.type == 'tcp' ? IdrServiceKind.database : IdrServiceKind.http;
  }

  @override
  Widget build(BuildContext context) {
    final c = controller;
    if (c.registration == null) return _notRegistered(c);
    final services = c.state.services;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        IdrPageHeader(
          title: 'Services',
          subtitle: 'Local apps this machine publishes to approved Sources',
          actions: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IdrButton(
                label: 'Scan this machine',
                icon: Icons.radar,
                size: IdrButtonSize.sm,
                onPressed: c.busy ? null : () => _scan(context),
              ),
              const SizedBox(width: 8),
              IdrButton(
                label: 'Add service',
                icon: Icons.add,
                variant: IdrButtonVariant.primary,
                size: IdrButtonSize.sm,
                onPressed: c.busy ? null : () => _add(context),
              ),
            ],
          ),
        ),
        if (services.any((s) => s.onWeb)) _browserCard(c),
        // Enterprise: who may use which service (enforced on connect).
        if (c.plan == IdrBusinessPlan.enterprise &&
            c.registration!.enrollPullToken == null)
          ServiceAccessCard(
            controller: c,
            target: c.registration!.verifiedFqhn,
            services: {for (final s in services) s.id: s.name},
          ),
        if (services.isEmpty)
          IdrCard(
            child: IdrEmpty(
              icon: Icons.dns_outlined,
              title: 'No services yet',
              description: 'Add a local app such as Ollama (http://127.0.0.1:11434). Nothing is reachable until a service is published.',
              action: IdrButton(
                label: 'Scan this machine',
                variant: IdrButtonVariant.primary,
                size: IdrButtonSize.sm,
                onPressed: c.busy ? null : () => _scan(context),
              ),
            ),
          ),
        for (final s in services)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: IdrCard(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      IdrServiceIcon(kind: _kind(s), size: 32),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Text(s.name, style: IdrText.display(size: 14)),
                                const SizedBox(width: 8),
                                IdrTag(
                                  label: s.type.toUpperCase(),
                                  caps: false,
                                ),
                              ],
                            ),
                            const SizedBox(height: 2),
                            Text(
                              s.endpoint,
                              style: IdrText.mono(
                                size: 11,
                                color: IdrColors.zinc500,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Text(
                        s.enabled ? 'Published' : 'Paused',
                        style: IdrText.body(size: 12, color: IdrColors.zinc500),
                      ),
                      const SizedBox(width: 8),
                      Switch(
                        value: s.enabled,
                        onChanged: c.busy
                            ? null
                            : (_) => c.toggleService(s.name),
                      ),
                      IconButton(
                        tooltip: 'Remove',
                        onPressed: c.busy ? null : () => _remove(context, s),
                        icon: const Icon(
                          Icons.delete_outline,
                          size: 18,
                          color: IdrColors.zinc400,
                        ),
                      ),
                    ],
                  ),
                  if (s.type == 'http') ...[
                    const SizedBox(height: 10),
                    _webRow(context, s),
                  ],
                ],
              ),
            ),
          ),
        if (services.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              c.agentRunning
                  ? 'Changes apply to the running agent.'
                  : 'Changes publish the next time you start serving.',
              style: IdrText.body(size: 12, color: IdrColors.zinc400),
            ),
          ),
      ],
    );
  }

  /// Address, access key and certificate state for browser access.
  Widget _browserCard(TargetController c) {
    final staging = _webDomains.any(
      (d) => c.target.acmeStatus(d)?.staging ?? false,
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: IdrCard(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Browser access', style: IdrText.display(size: 14)),
            const SizedBox(height: 4),
            Text(
              'Public services open for anyone with the link. Private services ask for the access key; copied private links include it.',
              style: IdrText.body(size: 12, color: IdrColors.zinc500),
            ),
            const SizedBox(height: 12),
            if (_webDomains.isEmpty)
              const IdrAlert(
                tone: IdrTone.warning,
                title: 'No verified custom domain yet',
                message: 'Add one under Domains to get a browser address.',
              )
            else
              for (final d in _webDomains)
                CopyValue(value: 'https://$d', label: 'Address'),
            if (_accessKey != null) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  Text(
                    'Access key  ',
                    style: IdrText.body(size: 12, color: IdrColors.zinc500),
                  ),
                  Flexible(
                    child: CopyValue(value: _accessKey!, label: 'Access key'),
                  ),
                ],
              ),
            ],
            if (staging) ...[
              const SizedBox(height: 12),
              const IdrAlert(
                tone: IdrTone.warning,
                title: 'Test certificate',
                message: 'The certificate is from Let\'s Encrypt staging, so browsers show a warning until a production certificate is issued.',
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// Off / Private / Public, the path, and Copy link for one HTTP service.
  Widget _webRow(BuildContext context, IdrServiceEntry s) {
    final c = controller;
    final mode = s.onWeb ? s.webAccess : 'off';
    final link = _link(s);
    return Row(
      children: [
        const Icon(Icons.public, size: 16, color: IdrColors.zinc400),
        const SizedBox(width: 8),
        Text(
          'Browser',
          style: IdrText.body(size: 12, color: IdrColors.zinc500),
        ),
        const SizedBox(width: 12),
        SizedBox(
          width: 150,
          child: IdrSelect<String>(
            value: mode,
            options: const [
              IdrOption(value: 'off', label: 'Off'),
              IdrOption(value: 'private', label: 'Private (key)'),
              IdrOption(value: 'public', label: 'Public'),
            ],
            onChanged: c.busy
                ? null
                : (v) => _setWeb(
                    context,
                    s,
                    path: v == 'off' || s.webHost != null
                        ? null
                        : (s.webPath ?? '/${s.name}'),
                    host: v == 'off' ? null : s.webHost,
                    root: s.webRoot,
                    access: v == 'off' ? s.webAccess : v,
                  ),
          ),
        ),
        if (s.onWeb) ...[
          const SizedBox(width: 12),
          Text(
            s.webHost ?? (s.webRoot ? '${s.webPath} → opens at /' : s.webPath!),
            style: IdrText.mono(size: 12),
          ),
          IconButton(
            tooltip: 'Change address',
            onPressed: c.busy ? null : () => _editAddress(context, s),
            icon: const Icon(
              Icons.edit_outlined,
              size: 16,
              color: IdrColors.zinc400,
            ),
          ),
        ],
        const Spacer(),
        if (link != null)
          TextButton.icon(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: link));
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('Link copied'),
                    duration: Duration(seconds: 1),
                  ),
                );
              }
            },
            icon: const Icon(Icons.link, size: 16),
            label: Text(
              s.webAccess == 'private' ? 'Copy private link' : 'Copy link',
            ),
          ),
      ],
    );
  }

  Future<void> _setWeb(
    BuildContext context,
    IdrServiceEntry s, {
    String? path,
    String? host,
    bool root = false,
    required String access,
  }) async {
    final err = await controller.setServiceWeb(
      s.name,
      path: path,
      host: host,
      root: root,
      access: access,
    );
    if (err != null && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(err)));
    }
  }

  /// Own domain, path that opens at the root, or plain path.
  Future<void> _editAddress(BuildContext context, IdrServiceEntry s) async {
    final freeDomains = [
      for (final d in _webDomains)
        if (d == s.webHost ||
            !controller.state.services.any((e) => e.webHost == d))
          d,
    ];
    var kind = s.webHost != null ? 'host' : (s.webRoot ? 'root' : 'path');
    var host = s.webHost ?? freeDomains.firstOrNull;
    final field = TextEditingController(text: s.webPath ?? '/${s.name}');
    const help = {
      'host':
          'Works for any app, as if it ran on its own server. Add the domain '
          '(for example ollama.example.com) under Domains first.',
      'root':
          'For apps that only work at / (Open WebUI and most single-page '
          'apps). Opening the path moves the browser to /. One such app at a '
          'time per browser.',
      'path':
          'Only for apps set up for a base path (for example Vite base and '
          'router basename). Use / for a website that gets every path no '
          'other service uses.',
    };
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text('Browser address for ${s.name}'),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                IdrSelect<String>(
                  value: kind,
                  options: const [
                    IdrOption(value: 'host', label: 'Own domain'),
                    IdrOption(value: 'root', label: 'Path, opens at root'),
                    IdrOption(value: 'path', label: 'Path'),
                  ],
                  onChanged: (v) => setLocal(() => kind = v),
                ),
                const SizedBox(height: 12),
                if (kind != 'host')
                  IdrTextField(
                    controller: field,
                    mono: true,
                    hint: '/${s.name}',
                  )
                else if (freeDomains.isEmpty)
                  const IdrAlert(
                    tone: IdrTone.warning,
                    title: 'No free verified domain',
                    message: 'Add a domain such as ollama.example.com under Domains, then come back.',
                  )
                else
                  IdrSelect<String>(
                    value: host ?? freeDomains.first,
                    options: [
                      for (final d in freeDomains)
                        IdrOption(value: d, label: d),
                    ],
                    onChanged: (v) => setLocal(() => host = v),
                  ),
                const SizedBox(height: 8),
                Text(
                  help[kind]!,
                  style: IdrText.body(size: 12, color: IdrColors.zinc500),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: kind == 'host' && freeDomains.isEmpty
                  ? null
                  : () => Navigator.pop(ctx, true),
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    final path = field.text;
    field.dispose();
    if (ok == true && context.mounted) {
      await _setWeb(
        context,
        s,
        host: kind == 'host' ? (host ?? freeDomains.firstOrNull) : null,
        path: kind == 'host' ? null : path,
        root: kind == 'root',
        access: s.webAccess,
      );
    }
  }

  Future<void> _remove(BuildContext context, IdrServiceEntry s) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Remove ${s.name}?'),
        content: const Text(
          'Sources can no longer reach it through this machine.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (ok == true) await controller.removeService(s.name);
  }

  Future<void> _add(BuildContext context) => showIdrDialog<void>(
    context: context,
    title: 'Add service',
    content: _AddServiceForm(controller: controller),
  );

  Future<void> _scan(BuildContext context) => showIdrDialog<void>(
    context: context,
    title: 'Scan this machine',
    content: _ScanList(controller: controller),
  );
}

class _AddServiceForm extends StatefulWidget {
  const _AddServiceForm({required this.controller});

  final TargetController controller;

  @override
  State<_AddServiceForm> createState() => _AddServiceFormState();
}

class _AddServiceFormState extends State<_AddServiceForm> {
  final _name = TextEditingController();
  final _endpoint = TextEditingController();
  String _type = 'http';
  bool _tls = false;
  String? _error;
  bool _saving = false;

  @override
  void dispose() {
    _name.dispose();
    _endpoint.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    final err = await widget.controller.addService(
      name: _name.text,
      type: _type,
      endpoint: _endpoint.text,
      requireTls: _tls,
    );
    if (!mounted) return;
    if (err == null) {
      Navigator.of(context).pop();
    } else {
      setState(() {
        _saving = false;
        _error = err;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        IdrField(
          label: 'Service name',
          required: true,
          hint: 'What access policies allow, e.g. ollama or lmstudio.',
          child: IdrTextField(controller: _name, hint: 'ollama'),
        ),
        const SizedBox(height: 12),
        IdrField(
          label: 'Type',
          child: IdrSelect<String>(
            value: _type,
            options: const [
              IdrOption(value: 'http', label: 'HTTP'),
              IdrOption(value: 'tcp', label: 'TCP'),
            ],
            onChanged: (v) => setState(() => _type = v),
          ),
        ),
        const SizedBox(height: 12),
        IdrField(
          label: 'Local endpoint',
          required: true,
          hint: _type == 'tcp'
              ? 'host:port, e.g. 127.0.0.1:5432'
              : 'e.g. http://127.0.0.1:11434',
          child: IdrTextField(
            controller: _endpoint,
            mono: true,
            hint: _type == 'tcp' ? '127.0.0.1:5432' : 'http://127.0.0.1:11434',
          ),
        ),
        if (_type == 'http')
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            dense: true,
            value: _tls,
            onChanged: (v) => setState(() => _tls = v ?? false),
            title: Text(
              'Require TLS to the service',
              style: IdrText.body(size: 12),
            ),
          ),
        if (_error != null) ...[
          const SizedBox(height: 8),
          IdrAlert(tone: IdrTone.error, title: _error!),
        ],
        const SizedBox(height: 16),
        IdrButton(
          label: 'Add service',
          variant: IdrButtonVariant.primary,
          loading: _saving,
          onPressed: _saving ? null : _save,
        ),
      ],
    );
  }
}

class _ScanList extends StatefulWidget {
  const _ScanList({required this.controller});

  final TargetController controller;

  @override
  State<_ScanList> createState() => _ScanListState();
}

class _ScanListState extends State<_ScanList> {
  List<ScanHit>? _hits;
  final _picked = <ScanHit>{};
  String? _error;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    widget.controller.target
        .scanExposableServices()
        .then((h) {
          if (mounted) setState(() => _hits = h);
        })
        .catchError((Object e) {
          if (mounted) setState(() => _error = describeError(e));
        });
  }

  Future<void> _expose() async {
    setState(() => _saving = true);
    try {
      await widget.controller.target.exposeScanHits(_picked);
      widget.controller.refresh();
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = describeError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) return IdrAlert(tone: IdrTone.error, title: _error!);
    final hits = _hits;
    if (hits == null) {
      return const Padding(
        padding: EdgeInsets.all(24),
        child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
      );
    }
    if (hits.isEmpty) {
      return const IdrEmpty(
        icon: Icons.radar,
        title: 'Nothing new found',
        description: 'No known app is listening on this machine that is not published yet. Add one by hand.',
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Select what to publish:',
          style: IdrText.body(size: 12, color: IdrColors.zinc500),
        ),
        const SizedBox(height: 8),
        for (final h in hits)
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            dense: true,
            value: _picked.contains(h),
            onChanged: (v) =>
                setState(() => v == true ? _picked.add(h) : _picked.remove(h)),
            title: Text(h.displayLabel, style: IdrText.body()),
          ),
        const SizedBox(height: 12),
        IdrButton(
          label: 'Publish ${_picked.length} service(s)',
          variant: IdrButtonVariant.primary,
          loading: _saving,
          onPressed: _picked.isEmpty || _saving ? null : _expose,
        ),
      ],
    );
  }
}
