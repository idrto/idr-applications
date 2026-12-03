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

/// Why a backup password can't be used yet, or null.
String? backupPasswordProblem(String pw, String confirm) {
  if (pw.characters.length < 12) {
    return 'At least 12 characters. A passphrase of several words works well.';
  }
  if (confirm != pw) return 'The passwords do not match.';
  return null;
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

  String? get _problem =>
      backupPasswordProblem(_pw.text, _pw2.text) ??
      (_path.text.trim().isEmpty ? 'Choose where to save the backup.' : null);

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

const _months = [
  'January', 'February', 'March', 'April', 'May', 'June', 'July', 'August',
  'September', 'October', 'November', 'December',
];

/// "3 December 2026, 8:15 PM".
String _stamp(DateTime t) {
  final l = t.toLocal();
  final h = l.hour % 12 == 0 ? 12 : l.hour % 12;
  return '${l.day} ${_months[l.month - 1]} ${l.year}, '
      '$h:${l.minute.toString().padLeft(2, '0')} ${l.hour < 12 ? 'AM' : 'PM'}';
}

/// Tinted square with an icon (page and dialog headers).
Widget _tile(IconData icon, Color fg, Color bg, {double size = 44}) => Container(
  width: size,
  height: size,
  decoration: BoxDecoration(
    color: bg,
    borderRadius: BorderRadius.circular(IdrRadius.lg),
  ),
  child: Icon(icon, size: size * 0.46, color: fg),
);

/// Home > CA backup: the CA's status, then Create / Restore in dialogs.
class CaBackupSection extends StatelessWidget {
  const CaBackupSection({super.key, required this.controller});

  final TargetController controller;

  Future<void> _create(BuildContext context) => showDialog<void>(
    context: context,
    builder: (_) => CreateBackupDialog(controller: controller),
  );

  Future<void> _restore(BuildContext context) => showDialog<void>(
    context: context,
    builder: (_) => RestoreBackupDialog(controller: controller),
  );

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final due = c.holdsCa && c.caBackupDue;
    final last = c.caLastBackupAt;
    final (fg, bg) = !c.holdsCa
        ? (IdrColors.zinc500, IdrColors.zinc100)
        : due
        ? (IdrColors.amber600, IdrColors.amber50)
        : (IdrColors.green700, IdrColors.green50);
    Widget row(String label, Widget value) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        children: [
          Text(label, style: IdrText.body(size: 13, color: IdrColors.zinc500)),
          const Spacer(),
          value,
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const IdrPageHeader(
          title: 'CA backup',
          subtitle: 'Protect and recover your certificate authority.',
        ),
        IdrCard(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  _tile(
                    due ? Icons.gpp_maybe_outlined : Icons.verified_user_outlined,
                    fg,
                    bg,
                    size: 50,
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Certificate authority', style: IdrText.display(size: 17)),
                        const SizedBox(height: 3),
                        Text(
                          c.holdsCa
                              ? 'CA key stored on this device'
                              : 'No CA key on this device',
                          style: IdrText.body(size: 13, color: IdrColors.zinc500),
                        ),
                      ],
                    ),
                  ),
                  if (c.holdsCa)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: bg,
                        borderRadius: BorderRadius.circular(IdrRadius.sm),
                      ),
                      child: Text(
                        due ? 'Backup required' : 'Backup exported',
                        style: IdrText.body(size: 12, weight: FontWeight.w600, color: fg),
                      ),
                    ),
                ],
              ),
              if (c.holdsCa) ...[
                const Divider(height: 30, color: IdrColors.zinc200),
                row(
                  'Key storage',
                  Tooltip(
                    message: caKeyStorageText(),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Platform.isWindows ? Icons.lock_outline : Icons.lock_person_outlined,
                          size: 15,
                          color: IdrColors.green700,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          Platform.isWindows
                              ? 'Encrypted on this device'
                              : 'Readable only by your account',
                          style: IdrText.body(size: 13, color: IdrColors.zinc800),
                        ),
                      ],
                    ),
                  ),
                ),
                row(
                  'Last backup',
                  Text(
                    last == null ? 'Never exported' : _stamp(last),
                    style: IdrText.body(
                      size: 13,
                      weight: FontWeight.w600,
                      color: last == null ? IdrColors.amber600 : IdrColors.zinc900,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
        if (due) ...[
          const SizedBox(height: 12),
          const IdrAlert(
            tone: IdrTone.warning,
            title: 'Protect your certificate authority',
            message:
                'If this device is lost, you cannot recover your CA key '
                'without an encrypted backup.',
          ),
        ],
        const SizedBox(height: 12),
        IdrCard(
          child: Column(
            children: [
              if (c.holdsCa) ...[
                _ActionRow(
                  icon: Icons.download_outlined,
                  tint: true,
                  title: 'Create a backup',
                  body: 'Export a password-protected copy of your CA key.',
                  action: IdrButton(
                    label: due ? 'Create backup' : 'Export again',
                    variant: IdrButtonVariant.primary,
                    onPressed: c.busy ? null : () => _create(context),
                  ),
                ),
                const Divider(height: 1, color: IdrColors.zinc200),
              ],
              _ActionRow(
                icon: Icons.upload_outlined,
                title: 'Restore from backup',
                body: 'Recover your CA key from an existing encrypted backup.',
                action: IdrButton(
                  label: 'Restore backup',
                  // The page's one primary action: Restore when there is no key.
                  variant: c.holdsCa ? IdrButtonVariant.secondary : IdrButtonVariant.primary,
                  onPressed: c.busy ? null : () => _restore(context),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        Row(
          children: [
            const Icon(Icons.info_outline, size: 14, color: IdrColors.zinc500),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Keep your backup file and password in a safe location separate from this device.',
                style: IdrText.body(size: 12, color: IdrColors.zinc500),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _ActionRow extends StatelessWidget {
  const _ActionRow({
    required this.icon,
    required this.title,
    required this.body,
    required this.action,
    this.tint = false,
  });

  final IconData icon;
  final String title;
  final String body;
  final Widget action;
  final bool tint;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
    child: Row(
      children: [
        _tile(
          icon,
          tint ? IdrColors.accent : IdrColors.zinc700,
          tint ? IdrColors.blue50 : IdrColors.zinc100,
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: IdrText.body(size: 15, weight: FontWeight.w600, color: IdrColors.zinc900)),
              const SizedBox(height: 3),
              Text(body, style: IdrText.body(size: 13, color: IdrColors.zinc500)),
            ],
          ),
        ),
        const SizedBox(width: 12),
        action,
      ],
    ),
  );
}

/// Password with a show/hide eye.
class _PasswordField extends StatefulWidget {
  const _PasswordField({required this.controller, required this.hint, required this.onChanged});

  final TextEditingController controller;
  final String hint;
  final VoidCallback onChanged;

  @override
  State<_PasswordField> createState() => _PasswordFieldState();
}

class _PasswordFieldState extends State<_PasswordField> {
  bool _show = false;

  @override
  Widget build(BuildContext context) => IdrTextField(
    controller: widget.controller,
    hint: widget.hint,
    obscure: !_show,
    onChanged: (_) => widget.onChanged(),
    suffix: IconButton(
      tooltip: _show ? 'Hide password' : 'Show password',
      icon: Icon(
        _show ? Icons.visibility_off_outlined : Icons.visibility_outlined,
        size: 18,
        color: IdrColors.zinc500,
      ),
      onPressed: () => setState(() => _show = !_show),
    ),
  );
}

Widget _label(String text) => Padding(
  padding: const EdgeInsets.only(bottom: 6),
  child: Text(text, style: IdrText.body(size: 13, weight: FontWeight.w600, color: IdrColors.zinc800)),
);

/// Password + confirm, then the native Save dialog picks where the
/// encrypted file goes (the default path where there is none).
class CreateBackupDialog extends StatefulWidget {
  const CreateBackupDialog({super.key, required this.controller});

  final TargetController controller;

  @override
  State<CreateBackupDialog> createState() => _CreateBackupDialogState();
}

class _CreateBackupDialogState extends State<CreateBackupDialog> {
  final _pw = TextEditingController();
  final _pw2 = TextEditingController();
  String? _saved;

  TargetController get c => widget.controller;

  @override
  void dispose() {
    // Not secret-safe (Dart strings), but do not keep them around longer.
    _pw.clear();
    _pw2.clear();
    _pw.dispose();
    _pw2.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final fallback = _defaultBackupPath();
    final path = NativeDialogs.available
        ? NativeDialogs.saveFile(
            title: 'Save CA backup',
            fileName: p.basename(fallback),
            extension: 'idrca',
          )
        : fallback;
    if (path == null) return; // Save dialog cancelled.
    await Directory(p.dirname(path)).create(recursive: true);
    if (await c.exportCaBackup(path, _pw.text)) {
      _pw.clear();
      _pw2.clear();
      if (mounted) setState(() => _saved = path);
    }
  }

  @override
  Widget build(BuildContext context) {
    final saved = _saved;
    if (saved != null) {
      return IdrFormDialog(
        title: 'Backup saved',
        subtitle: 'Move it off this device and keep the password separately. '
            'Anyone with both can act as your root admin.',
        body: [
          Row(
            children: [
              _tile(Icons.task_outlined, IdrColors.green700, IdrColors.green50, size: 40),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      p.basename(saved),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: IdrText.body(weight: FontWeight.w600, color: IdrColors.zinc900),
                    ),
                    Tooltip(
                      message: saved,
                      child: Text(
                        p.dirname(saved),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: IdrText.body(size: 12, color: IdrColors.zinc500),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
        actions: [
          IdrButton(
            label: 'Done',
            variant: IdrButtonVariant.primary,
            size: IdrButtonSize.lg,
            onPressed: () => Navigator.pop(context),
          ),
        ],
      );
    }
    final problem = backupPasswordProblem(_pw.text, _pw2.text);
    final typed = _pw.text.isNotEmpty || _pw2.text.isNotEmpty;
    return IdrFormDialog(
      title: 'Create encrypted backup',
      subtitle: 'Protect your CA backup with a password.',
      body: [
        _label('Backup password'),
        _PasswordField(controller: _pw, hint: 'Enter password', onChanged: () => setState(() {})),
        const SizedBox(height: 14),
        _label('Confirm password'),
        _PasswordField(controller: _pw2, hint: 'Confirm password', onChanged: () => setState(() {})),
        if (typed && problem != null) ...[
          const SizedBox(height: 6),
          Text(problem, style: IdrText.body(size: 12, color: IdrColors.red700)),
        ],
        const SizedBox(height: 14),
        const IdrAlert(
          tone: IdrTone.warning,
          title: 'Remember your password',
          message: 'IDR does not store this password and cannot reset it.',
        ),
      ],
      actions: [
        IdrButton(
          label: 'Cancel',
          size: IdrButtonSize.lg,
          onPressed: c.busy ? null : () => Navigator.pop(context),
        ),
        IdrButton(
          label: 'Save backup',
          icon: Icons.download_outlined,
          variant: IdrButtonVariant.primary,
          size: IdrButtonSize.lg,
          loading: c.busy,
          onPressed: c.busy || problem != null ? null : _save,
        ),
      ],
    );
  }
}

/// Pick the .idrca with the native Open dialog, see what it holds, enter
/// its password, then `restoreCaBackup` (verified against IDR before
/// anything is stored; a different CA here is refused, never replaced).
class RestoreBackupDialog extends StatefulWidget {
  const RestoreBackupDialog({super.key, required this.controller});

  final TargetController controller;

  @override
  State<RestoreBackupDialog> createState() => _RestoreBackupDialogState();
}

class _RestoreBackupDialogState extends State<RestoreBackupDialog> {
  final _pw = TextEditingController();

  /// Typed path where there is no native picker.
  final _typed = TextEditingController();
  String? _path;
  CaBackupHeader? _header;
  bool _done = false;

  TargetController get c => widget.controller;

  @override
  void dispose() {
    _pw.clear();
    _pw.dispose();
    _typed.dispose();
    super.dispose();
  }

  Future<void> _use(String path) async {
    if (!File(path).existsSync()) {
      setState(() {
        _path = null;
        _header = null;
      });
      return;
    }
    final h = await c.inspectCaBackup(path);
    if (mounted) {
      setState(() {
        _path = path;
        _header = h;
      });
    }
  }

  void _browse() {
    final picked = NativeDialogs.pickFiles(title: 'Choose a CA backup (.idrca)');
    if (picked != null) _use(picked.first);
  }

  Future<void> _restore() async {
    if (await c.restoreCaBackup(_path!, _pw.text)) {
      _pw.clear();
      if (mounted) setState(() => _done = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_done) {
      return IdrFormDialog(
        title: 'CA restored',
        subtitle: 'This device holds the original CA key again.',
        body: const [],
        actions: [
          IdrButton(
            label: 'Done',
            variant: IdrButtonVariant.primary,
            size: IdrButtonSize.lg,
            onPressed: () => Navigator.pop(context),
          ),
        ],
      );
    }
    final h = _header;
    final path = _path;
    return IdrFormDialog(
      title: 'Restore CA backup',
      subtitle: 'Recover your certificate authority using an encrypted backup file.',
      body: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
          decoration: BoxDecoration(
            color: IdrColors.zinc50,
            border: Border.all(color: IdrColors.zinc300),
            borderRadius: BorderRadius.circular(IdrRadius.lg),
          ),
          child: Column(
            children: [
              Icon(
                h == null ? Icons.file_present_outlined : Icons.task_outlined,
                size: 26,
                color: h == null ? IdrColors.zinc600 : IdrColors.green700,
              ),
              const SizedBox(height: 8),
              Text(
                path == null ? 'Select your backup file' : p.basename(path),
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: IdrText.body(weight: FontWeight.w600, color: IdrColors.zinc800),
              ),
              const SizedBox(height: 4),
              Text(
                h == null
                    ? 'Encrypted IDR CA backup (.idrca)'
                    // What the file says it holds (read without the password).
                    : [
                        [if (h.hasRoot) 'Root CA', for (final z in h.zones) 'zone $z'].join(', '),
                        h.entityId,
                        if (h.createdAt != null) 'created ${_stamp(h.createdAt!)}',
                      ].join(' · '),
                textAlign: TextAlign.center,
                style: IdrText.body(size: 12, color: IdrColors.zinc500),
              ),
              const SizedBox(height: 12),
              if (NativeDialogs.available)
                IdrButton(
                  label: path == null ? 'Browse files' : 'Choose another file',
                  onPressed: c.busy ? null : _browse,
                )
              else
                IdrTextField(
                  controller: _typed,
                  mono: true,
                  hint: 'Path to the .idrca file',
                  onChanged: (v) => _use(v.trim()),
                ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        _label('Backup password'),
        _PasswordField(controller: _pw, hint: 'Enter backup password', onChanged: () => setState(() {})),
        const SizedBox(height: 14),
        IdrAlert(
          tone: IdrTone.warning,
          title: c.holdsCa ? 'Existing CA key detected' : 'Verified before restoring',
          message: c.holdsCa
              ? 'Verify that this backup belongs to your certificate authority '
                    'before restoring. A different CA is refused, never replaced.'
              : 'IDR checks the co-signature, certificate chain, your account, '
                    'your admin rights and revocation before anything is stored.',
        ),
      ],
      actions: [
        IdrButton(
          label: 'Cancel',
          size: IdrButtonSize.lg,
          onPressed: c.busy ? null : () => Navigator.pop(context),
        ),
        IdrButton(
          label: 'Verify backup',
          variant: IdrButtonVariant.primary,
          size: IdrButtonSize.lg,
          loading: c.busy,
          onPressed: c.busy || h == null || _pw.text.isEmpty ? null : _restore,
        ),
      ],
    );
  }
}
