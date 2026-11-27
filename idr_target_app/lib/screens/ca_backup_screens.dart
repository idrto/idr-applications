import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:idr_target/idr_target.dart';
import 'package:path/path.dart' as p;

import '../target/native_dialogs.dart';
import '../target/target_controller.dart';
import '../ui/index.dart';

/// How CA keys are protected at rest on this platform. Honest on purpose:
/// they are software Ed25519 keys, not TPM / Secure Enclave keys (ADR-0021).
String caKeyStorageText() => Platform.isWindows
    ? 'Encrypted on this device (Windows DPAPI)'
    : 'In a file only your user account can read (not encrypted at rest)';

String _defaultBackupPath() {
  final home =
      Platform.environment['USERPROFILE'] ??
      Platform.environment['HOME'] ??
      Directory.current.path;
  final day = DateTime.now().toIso8601String().substring(0, 10);
  return p.join(home, 'Documents', 'idr-ca-backup-$day.idrca');
}

/// Admin setup page: generate the root key, export its backup, or restore it
/// from a backup when the account already has a root elsewhere.
class CaSetupPage extends StatelessWidget {
  const CaSetupPage({super.key, required this.controller});

  final TargetController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    if (c.caRecovery) return _RestoreRootPage(controller: c);
    if (c.showBackupStep) return _ExportStepPage(controller: c);
    return _GenerateRootPage(controller: c);
  }
}

class _GenerateRootPage extends StatelessWidget {
  const _GenerateRootPage({required this.controller});

  final TargetController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Generate root key', style: IdrText.display(size: 20)),
        const SizedBox(height: 6),
        Text(
          'This device becomes your Root Admin Device. It approves your '
          'other devices with this key.',
          style: IdrText.body(color: IdrColors.zinc500, height: 1.4),
        ),
        const SizedBox(height: 16),
        IdrCard(
          padding: const EdgeInsets.all(16),
          child: IdrInfoGroup(
            rows: [
              const IdrInfoRow(
                label: 'Key type',
                value: Text('Ed25519'),
                mono: true,
              ),
              IdrInfoRow(label: 'Storage', value: Text(caKeyStorageText())),
              IdrInfoRow(
                label: 'CA for',
                value: Text(c.session?.email ?? '-'),
                mono: true,
              ),
              const IdrInfoRow(
                label: 'Validity',
                value: Text('10 years'),
                mono: true,
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        const IdrAlert(
          tone: IdrTone.warning,
          title: 'Backup required',
          message:
              'The private key exists only on this device. After generating '
              'it, export an encrypted backup. If you lose this device '
              'without a backup, you cannot recover your identity: you would '
              'have to start a new account and approve every device again.',
        ),
        const SizedBox(height: 20),
        Align(
          alignment: Alignment.centerLeft,
          child: IdrButton(
            label: 'Generate Root Key',
            variant: IdrButtonVariant.primary,
            size: IdrButtonSize.lg,
            loading: c.busy,
            onPressed: c.busy ? null : c.generateRootKey,
          ),
        ),
      ],
    );
  }
}

class _ExportStepPage extends StatelessWidget {
  const _ExportStepPage({required this.controller});

  final TargetController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Export encrypted backup', style: IdrText.display(size: 20)),
        const SizedBox(height: 6),
        Text(
          'Your root key was created. Save an encrypted copy somewhere other '
          'than this device, such as a USB drive or a password manager.',
          style: IdrText.body(color: IdrColors.zinc500, height: 1.4),
        ),
        const SizedBox(height: 16),
        ExportBackupForm(controller: c),
        const SizedBox(height: 8),
        IdrButton(
          label: 'Later',
          variant: IdrButtonVariant.ghost,
          expand: true,
          onPressed: c.busy ? null : c.skipBackupStep,
        ),
        Text(
          'Until you export a backup, the home screen keeps warning you.',
          textAlign: TextAlign.center,
          style: IdrText.body(size: 12, color: IdrColors.zinc400),
        ),
      ],
    );
  }
}

class _RestoreRootPage extends StatelessWidget {
  const _RestoreRootPage({required this.controller});

  final TargetController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Import CA backup', style: IdrText.display(size: 20)),
        const SizedBox(height: 6),
        Text(
          'This account already has a root key on another device. Import its '
          'encrypted backup to make this device the root admin. No new key '
          'is created, so every device you already approved keeps working.',
          style: IdrText.body(color: IdrColors.zinc500, height: 1.4),
        ),
        const SizedBox(height: 16),
        ImportBackupForm(controller: c),
        const SizedBox(height: 16),
        IdrAccordion(
          label: 'I don\'t have a backup',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Without the backup, the root key cannot be recovered, by you '
                'or by IDR. If the original device still works, export a '
                'backup there (Settings > CA backup). Otherwise this device '
                'can join as a Target and be approved by your admin device.',
                style: IdrText.body(
                  size: 12,
                  color: IdrColors.zinc600,
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: IdrButton(
                  label: 'Use this device as a Target',
                  size: IdrButtonSize.sm,
                  onPressed: c.busy ? null : c.continueAsTarget,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Password + confirm + destination, then `exportCaBackup`.
class ExportBackupForm extends StatefulWidget {
  const ExportBackupForm({super.key, required this.controller});

  final TargetController controller;

  @override
  State<ExportBackupForm> createState() => _ExportBackupFormState();
}

class _ExportBackupFormState extends State<ExportBackupForm> {
  final _pw = TextEditingController();
  final _pw2 = TextEditingController();
  final _path = TextEditingController(text: _defaultBackupPath());
  String? _saved;

  TargetController get c => widget.controller;

  @override
  void dispose() {
    // Not secret-safe (Dart strings), but do not keep them around longer.
    _pw.clear();
    _pw2.clear();
    for (final t in [_pw, _pw2, _path]) {
      t.dispose();
    }
    super.dispose();
  }

  String? get _problem {
    if (_pw.text.characters.length < 12) {
      return 'At least 12 characters. A passphrase of several words works well.';
    }
    if (_pw2.text != _pw.text) return 'The passwords do not match.';
    if (_path.text.trim().isEmpty) return 'Choose where to save the backup.';
    return null;
  }

  void _browse() {
    final picked = NativeDialogs.saveFile(
      title: 'Save CA backup',
      fileName: p.basename(_path.text),
      extension: 'idrca',
    );
    if (picked != null) setState(() => _path.text = picked);
  }

  Future<void> _export() async {
    final path = _path.text.trim();
    await Directory(p.dirname(path)).create(recursive: true);
    if (await c.exportCaBackup(path, _pw.text)) {
      _pw.clear();
      _pw2.clear();
      if (mounted) setState(() => _saved = path);
    }
  }

  @override
  Widget build(BuildContext context) {
    final problem = _problem;
    final typed = _pw.text.isNotEmpty || _pw2.text.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        IdrField(
          label: 'Backup password',
          required: true,
          hint: typed && problem != null
              ? problem
              : 'IDR never stores this password and cannot reset it.',
          child: IdrTextField(
            controller: _pw,
            obscure: true,
            onChanged: (_) => setState(() {}),
          ),
        ),
        const SizedBox(height: 12),
        IdrField(
          label: 'Confirm password',
          required: true,
          child: IdrTextField(
            controller: _pw2,
            obscure: true,
            onChanged: (_) => setState(() {}),
          ),
        ),
        const SizedBox(height: 12),
        IdrField(
          label: 'Save to',
          child: Row(
            children: [
              Expanded(
                child: IdrTextField(
                  controller: _path,
                  mono: true,
                  onChanged: (_) => setState(() {}),
                ),
              ),
              if (NativeDialogs.available) ...[
                const SizedBox(width: 8),
                IdrButton(label: 'Browse…', onPressed: c.busy ? null : _browse),
              ],
            ],
          ),
        ),
        const SizedBox(height: 16),
        IdrButton(
          label: 'Export Encrypted Backup',
          variant: IdrButtonVariant.primary,
          size: IdrButtonSize.lg,
          expand: true,
          loading: c.busy,
          onPressed: c.busy || problem != null ? null : _export,
        ),
        if (_saved != null) ...[
          const SizedBox(height: 12),
          IdrAlert(
            tone: IdrTone.success,
            title: 'Backup saved',
            message:
                '$_saved\nMove it off this device and keep the password '
                'separately. Anyone with both can act as your root admin.',
          ),
        ],
      ],
    );
  }
}

/// Backup file + password, then `restoreCaBackup` (root or zone keys).
class ImportBackupForm extends StatefulWidget {
  const ImportBackupForm({super.key, required this.controller});

  final TargetController controller;

  @override
  State<ImportBackupForm> createState() => _ImportBackupFormState();
}

class _ImportBackupFormState extends State<ImportBackupForm> {
  final _path = TextEditingController();
  final _pw = TextEditingController();
  CaBackupHeader? _header;
  bool _done = false;

  TargetController get c => widget.controller;

  @override
  void dispose() {
    _pw.clear();
    _path.dispose();
    _pw.dispose();
    super.dispose();
  }

  Future<void> _inspect() async {
    final path = _path.text.trim();
    if (path.isEmpty || !File(path).existsSync()) {
      setState(() => _header = null);
      return;
    }
    final h = await c.inspectCaBackup(path);
    if (mounted) setState(() => _header = h);
  }

  void _browse() {
    final picked = NativeDialogs.pickFiles(
      title: 'Choose a CA backup (.idrca)',
    );
    if (picked == null) return;
    _path.text = picked.first;
    _inspect();
  }

  Future<void> _restore() async {
    if (await c.restoreCaBackup(_path.text.trim(), _pw.text)) {
      _pw.clear();
      if (mounted) setState(() => _done = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final h = _header;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        IdrField(
          label: 'Backup file',
          required: true,
          child: Row(
            children: [
              Expanded(
                child: IdrTextField(
                  controller: _path,
                  mono: true,
                  hint: 'idr-ca-backup-….idrca',
                  onChanged: (_) => _inspect(),
                ),
              ),
              if (NativeDialogs.available) ...[
                const SizedBox(width: 8),
                IdrButton(label: 'Browse…', onPressed: c.busy ? null : _browse),
              ],
            ],
          ),
        ),
        if (h != null) ...[
          const SizedBox(height: 12),
          IdrCard(
            padding: const EdgeInsets.all(12),
            child: IdrInfoGroup(
              rows: [
                IdrInfoRow(
                  label: 'Account',
                  value: Text(h.entityId),
                  mono: true,
                ),
                IdrInfoRow(
                  label: 'Contains',
                  value: Text(
                    [
                      if (h.hasRoot) 'Root CA',
                      for (final z in h.zones) 'zone $z',
                    ].join(', '),
                  ),
                ),
                if (h.createdAt != null)
                  IdrInfoRow(
                    label: 'Created',
                    value: Text(
                      h.createdAt!.toLocal().toString().substring(0, 16),
                    ),
                  ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 12),
        IdrField(
          label: 'Backup password',
          required: true,
          child: IdrTextField(
            controller: _pw,
            obscure: true,
            onChanged: (_) => setState(() {}),
          ),
        ),
        const SizedBox(height: 16),
        IdrButton(
          label: 'Import CA Backup',
          variant: IdrButtonVariant.primary,
          size: IdrButtonSize.lg,
          expand: true,
          loading: c.busy,
          onPressed: c.busy || h == null || _pw.text.isEmpty ? null : _restore,
        ),
        const SizedBox(height: 8),
        Text(
          'Before anything is stored, the backup is checked against IDR: '
          'co-signature, certificate chain, your account, your admin rights '
          'and revocation.',
          style: IdrText.body(size: 12, color: IdrColors.zinc400, height: 1.4),
        ),
        if (_done) ...[
          const SizedBox(height: 12),
          const IdrAlert(
            tone: IdrTone.success,
            title: 'CA restored',
            message: 'This device holds the original CA key again.',
          ),
        ],
      ],
    );
  }
}

/// Home > CA backup: export at any time, or restore (e.g. a zone admin key).
class CaBackupSection extends StatelessWidget {
  const CaBackupSection({super.key, required this.controller});

  final TargetController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const IdrPageHeader(
          title: 'CA backup',
          subtitle: 'Encrypted backup and recovery of this device\'s CA keys',
        ),
        IdrCard(
          padding: const EdgeInsets.all(16),
          child: IdrInfoGroup(
            rows: [
              IdrInfoRow(
                label: 'CA keys here',
                value: Text(c.holdsCa ? 'Yes' : 'None'),
              ),
              IdrInfoRow(label: 'Storage', value: Text(caKeyStorageText())),
              if (c.holdsCa)
                IdrInfoRow(
                  label: 'Backup',
                  value: IdrStatusBadge(
                    status: c.caBackupDue
                        ? IdrStatus.warning
                        : IdrStatus.active,
                    label: c.caBackupDue ? 'Not exported yet' : 'Exported',
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        if (c.holdsCa) ...[
          Text('Export', style: IdrText.display(size: 16)),
          const SizedBox(height: 8),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: ExportBackupForm(controller: c),
          ),
          const SizedBox(height: 24),
        ],
        IdrAccordion(
          label: 'Restore from a backup',
          initiallyOpen: !c.holdsCa,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: ImportBackupForm(controller: c),
          ),
        ),
      ],
    );
  }
}
