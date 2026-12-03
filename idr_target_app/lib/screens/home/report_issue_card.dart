import 'dart:io';

import 'package:flutter/services.dart';
import 'package:idr_target/idr_target.dart' show IdrFlavor;
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../diagnostics/issue_report.dart';
import '../../ui/index.dart';

const _appVersion = '1.0.0+1';

enum _Act { reveal, email, subject, message, path, delete }

/// "Report an issue": a dialog builds a diagnostic ZIP, then the user opens their mail
/// program with a prefilled message. Nothing is attached or sent by the app (04 §4.2a, D15).
/// The last report stays listed in the card until it is deleted or replaced.
class ReportIssueCard extends StatefulWidget {
  const ReportIssueCard({super.key, this.launch, this.build, this.reveal});

  /// Test hooks.
  final Future<bool> Function(Uri uri)? launch;
  final Future<ReportResult> Function(String description, Duration window)? build;
  final Future<void> Function(Directory dir)? reveal;

  @override
  State<ReportIssueCard> createState() => _ReportIssueCardState();
}

class _ReportIssueCardState extends State<ReportIssueCard> {
  ReportResult? _report;
  String? _body;
  String? _status;

  void _ready(ReportResult r, String description) {
    final id = r.bundle.reportId;
    final details = reportDetails(
      reportId: id,
      zipName: r.bundle.file.uri.pathSegments.last,
      zipBytes: r.bytes,
      appVersion: _appVersion,
      flavor: IdrFlavor.current.name,
    );
    setState(() {
      _report = r;
      _body = reportBody(description: description, details: details, reportId: id);
      _status = null;
    });
  }

  Future<String> _openMail() async {
    final r = _report!;
    final uri = Uri.parse(mailtoLink(reportSubject(r.bundle.reportId), _body!));
    var ok = false;
    try {
      ok = await (widget.launch ?? launchUrl)(uri);
    } on Object {
      ok = false;
    }
    if (ok) {
      logMailOpened();
    } else {
      logMailLaunchFailed('launch_failed');
    }
    await _reveal();
    return ok
        ? 'Your email program was opened. Attach the ZIP file, then send the email.'
        : 'No email program was found. Use ⋯ to copy the address, subject and message.';
  }

  Future<void> _reveal() async {
    final dir = _report!.bundle.file.parent;
    try {
      final reveal = widget.reveal ?? (Directory d) async {
        await launchUrl(Uri.file(d.path));
      };
      await reveal(dir);
    } on Object {
      // "Copy ZIP path" remains available.
    }
  }

  /// Runs a ⋯ menu action; returns the line to show, if any.
  Future<String?> _act(_Act a) async {
    final r = _report!;
    String copy(String what, String text) {
      Clipboard.setData(ClipboardData(text: text));
      return '$what copied.';
    }

    switch (a) {
      case _Act.reveal:
        await _reveal();
        return null;
      case _Act.email:
        return copy('Email address', reportRecipient);
      case _Act.subject:
        return copy('Subject', reportSubject(r.bundle.reportId));
      case _Act.message:
        return copy('Message', _body!);
      case _Act.path:
        return copy('Path', r.bundle.file.path);
      case _Act.delete:
        try {
          r.bundle.file.deleteSync();
        } on Object {
          // already gone
        }
        logReportDeleted();
        setState(() {
          _report = null;
          _body = null;
        });
        return 'Report deleted.';
    }
  }

  Future<void> _create() async {
    setState(() => _status = null);
    await showDialog<void>(
      context: context,
      builder: (_) => _ReportIssueDialog(
        build: widget.build ?? (d, w) => buildReport(description: d, window: w),
        onReady: _ready,
        openMail: _openMail,
        onAction: _act,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final r = _report;
    final status = _status == null
        ? null
        : Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text(
              _status!,
              key: const Key('report_status'),
              style: IdrText.body(size: 12, color: IdrColors.zinc500),
            ),
          );
    if (r == null) {
      return IdrCard(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                _tile(Icons.feedback_outlined, IdrColors.zinc700, IdrColors.zinc100),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Report an issue', style: IdrText.display(size: 15)),
                      const SizedBox(height: 3),
                      Text(
                        'Create a diagnostic report to help troubleshoot a problem.',
                        style: IdrText.body(size: 13, color: IdrColors.zinc500),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                IdrButton(label: 'Create report  →', onPressed: _create),
              ],
            ),
            ?status,
          ],
        ),
      );
    }
    return IdrCard(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: Text('Report an issue', style: IdrText.display(size: 15))),
              TextButton(
                onPressed: _create,
                child: Text(
                  'Create new report',
                  style: IdrText.body(size: 13, weight: FontWeight.w600, color: IdrColors.accent),
                ),
              ),
            ],
          ),
          const Divider(height: 24, color: IdrColors.zinc200),
          Row(
            children: [
              _tile(Icons.task_outlined, IdrColors.green700, IdrColors.green50),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Tooltip(
                      message: r.bundle.file.path,
                      child: Text(
                        'Diagnostic report',
                        style: IdrText.body(size: 14, weight: FontWeight.w600, color: IdrColors.zinc900),
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(_summary(r), style: IdrText.body(size: 12, color: IdrColors.zinc500)),
                    const SizedBox(height: 2),
                    Text('Ready to share', style: IdrText.body(size: 12, color: IdrColors.green700)),
                  ],
                ),
              ),
              IdrButton(
                label: 'Open email',
                icon: Icons.mail_outline,
                size: IdrButtonSize.sm,
                onPressed: () async {
                  final s = await _openMail();
                  if (mounted) setState(() => _status = s);
                },
              ),
              const SizedBox(width: 4),
              _menu((a) async {
                final s = await _act(a);
                if (mounted && s != null) setState(() => _status = s);
              }),
            ],
          ),
          ?status,
        ],
      ),
    );
  }
}

/// Create a report, then (same dialog) show it with Open email.
class _ReportIssueDialog extends StatefulWidget {
  const _ReportIssueDialog({
    required this.build,
    required this.onReady,
    required this.openMail,
    required this.onAction,
  });

  final Future<ReportResult> Function(String description, Duration window) build;
  final void Function(ReportResult r, String description) onReady;
  final Future<String> Function() openMail;
  final Future<String?> Function(_Act a) onAction;

  @override
  State<_ReportIssueDialog> createState() => _ReportIssueDialogState();
}

class _ReportIssueDialogState extends State<_ReportIssueDialog> {
  final _text = TextEditingController();
  bool _day = false;
  bool _busy = false;
  ReportResult? _report;
  String? _problem;
  String? _status;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    if (_text.text.trim().isEmpty) {
      setState(() => _problem = 'Please describe the problem first.');
      return;
    }
    setState(() {
      _busy = true;
      _problem = null;
    });
    try {
      final r = await widget.build(_text.text, _day ? const Duration(hours: 24) : const Duration(hours: 2));
      widget.onReady(r, _text.text);
      if (mounted) setState(() => _report = r);
    } on Object catch (e) {
      if (mounted) setState(() => _problem = 'Could not build the report: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => _report == null ? _form() : _done(_report!);

  Widget _choice(String label, bool day) => InkWell(
    onTap: _busy ? null : () => setState(() => _day = day),
    borderRadius: BorderRadius.circular(IdrRadius.sm),
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Icon(
            _day == day ? Icons.radio_button_checked : Icons.radio_button_unchecked,
            size: 20,
            color: _day == day ? IdrColors.zinc900 : IdrColors.zinc300,
          ),
          const SizedBox(width: 10),
          Flexible(child: Text(label, style: IdrText.body(size: 14, color: IdrColors.zinc800))),
        ],
      ),
    ),
  );

  Widget _form() => IdrFormDialog(
    title: 'Report an issue',
    subtitle: 'Help us understand what went wrong.',
    body: [
      Text('Describe the problem', style: IdrText.body(size: 13, weight: FontWeight.w600, color: IdrColors.zinc700)),
      const SizedBox(height: 8),
      TextField(
        key: const Key('report_description'),
        controller: _text,
        enabled: !_busy,
        minLines: 4,
        maxLines: 6,
        maxLength: maxDescriptionChars,
        style: IdrText.body(size: 14),
        decoration: idrInputDecoration(hint: 'What happened? What did you expect?'),
      ),
      if (_problem != null)
        Text(_problem!, key: const Key('report_problem'), style: IdrText.body(size: 12, color: IdrColors.red600)),
      const SizedBox(height: 10),
      Text('Diagnostic log period', style: IdrText.body(size: 13, weight: FontWeight.w600, color: IdrColors.zinc700)),
      const SizedBox(height: 4),
      _choice('Last 2 hours (Recommended)', false),
      _choice('Last 24 hours', true),
      const SizedBox(height: 12),
      Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: IdrColors.zinc50,
          border: Border.all(color: IdrColors.zinc200),
          borderRadius: BorderRadius.circular(IdrRadius.lg),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.verified_user_outlined, size: 16, color: IdrColors.zinc700),
                const SizedBox(width: 8),
                Text('Your privacy matters', style: IdrText.body(size: 13, weight: FontWeight.w600, color: IdrColors.zinc800)),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              'The diagnostic ZIP is created locally. Nothing is sent automatically. '
              'Sensitive values are removed; review the report before attaching it to your email.',
              style: IdrText.body(size: 12, color: IdrColors.zinc500, height: 1.4),
            ),
            const SizedBox(height: 6),
            Text('Do not include passwords or access tokens.', style: IdrText.body(size: 12, color: IdrColors.zinc500)),
          ],
        ),
      ),
    ],
    actions: [
      IdrButton(label: 'Cancel', onPressed: _busy ? null : () => Navigator.pop(context)),
      IdrButton(
        label: 'Create report',
        icon: Icons.note_add_outlined,
        variant: IdrButtonVariant.primary,
        loading: _busy,
        onPressed: _busy ? null : _create,
      ),
    ],
  );

  Widget _done(ReportResult r) => IdrFormDialog(
    title: 'Report an issue',
    body: [
      Center(
        child: Container(
          width: 60,
          height: 60,
          decoration: const BoxDecoration(color: IdrColors.green50, shape: BoxShape.circle),
          child: const Icon(Icons.check_circle_outline, size: 30, color: IdrColors.green700),
        ),
      ),
      const SizedBox(height: 12),
      Text('Diagnostic report ready', textAlign: TextAlign.center, style: IdrText.display(size: 17)),
      const SizedBox(height: 4),
      Text(
        'Your report has been created successfully.',
        textAlign: TextAlign.center,
        style: IdrText.body(size: 13, color: IdrColors.zinc500),
      ),
      const SizedBox(height: 16),
      Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: IdrColors.zinc50,
          border: Border.all(color: IdrColors.zinc200),
          borderRadius: BorderRadius.circular(IdrRadius.lg),
        ),
        child: Row(
          children: [
            _tile(Icons.folder_zip_outlined, IdrColors.accent, IdrColors.blue50),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Tooltip(
                    message: r.bundle.file.path,
                    child: Text(
                      'Diagnostic report.zip',
                      style: IdrText.body(size: 14, weight: FontWeight.w600, color: IdrColors.zinc900),
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(_summary(r), style: IdrText.body(size: 12, color: IdrColors.zinc500)),
                ],
              ),
            ),
            _menu((a) async {
              final s = await widget.onAction(a);
              if (!mounted) return;
              if (a == _Act.delete) {
                Navigator.pop(context);
              } else if (s != null) {
                setState(() => _status = s);
              }
            }, boxed: true),
          ],
        ),
      ),
      const SizedBox(height: 14),
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(top: 2),
            child: Icon(Icons.info_outline, size: 15, color: IdrColors.zinc500),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Open your email application, attach the diagnostic ZIP file, and send it to support. '
              'Nothing is sent automatically.',
              style: IdrText.body(size: 13, color: IdrColors.zinc500, height: 1.4),
            ),
          ),
        ],
      ),
      if (_status != null) ...[
        const SizedBox(height: 10),
        Text(_status!, key: const Key('report_dialog_status'), style: IdrText.body(size: 12, color: IdrColors.zinc700)),
      ],
    ],
    actions: [
      IdrButton(label: 'Done', onPressed: () => Navigator.pop(context)),
      IdrButton(
        label: 'Open email',
        icon: Icons.mail_outline,
        variant: IdrButtonVariant.primary,
        onPressed: () async {
          final s = await widget.openMail();
          if (mounted) setState(() => _status = s);
        },
      ),
    ],
  );
}

String _summary(ReportResult r) {
  final span = r.window.inHours >= 1 ? '${r.window.inHours} hours' : '${r.window.inMinutes} minutes';
  return '${(r.bytes / 1024).round()} KiB · Last $span'
      '${r.reduced ? ' (shortened to fit the 25 MiB email limit)' : ''}';
}

Widget _tile(IconData icon, Color fg, Color bg) => Container(
  width: 40,
  height: 40,
  decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(IdrRadius.lg)),
  child: Icon(icon, size: 20, color: fg),
);

Widget _menu(Future<void> Function(_Act a) on, {bool boxed = false}) {
  final menu = PopupMenuButton<_Act>(
    tooltip: 'Report actions',
    icon: const Icon(Icons.more_horiz, size: 18, color: IdrColors.zinc500),
    onSelected: on,
    itemBuilder: (_) => [
      const PopupMenuItem(value: _Act.reveal, child: Text('Show in folder')),
      const PopupMenuItem(value: _Act.email, child: Text('Copy email address')),
      const PopupMenuItem(value: _Act.subject, child: Text('Copy subject')),
      const PopupMenuItem(value: _Act.message, child: Text('Copy message')),
      const PopupMenuItem(value: _Act.path, child: Text('Copy ZIP path')),
      const PopupMenuDivider(),
      PopupMenuItem(
        value: _Act.delete,
        child: Text('Delete report', style: IdrText.body(size: 14, color: IdrColors.red600)),
      ),
    ],
  );
  if (!boxed) return menu;
  return Container(
    decoration: BoxDecoration(
      color: Colors.white,
      border: Border.all(color: IdrColors.zinc200),
      borderRadius: BorderRadius.circular(IdrRadius.sm),
    ),
    child: menu,
  );
}
