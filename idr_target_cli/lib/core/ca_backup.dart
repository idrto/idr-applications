import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:idr_cli_core/idr_cli_core.dart';
import 'package:idr_target/idr_target.dart';

import 'target.dart';

/// `idr ca export|import|status`: encrypted CA backup and recovery (ADR-0021).
class CaCommand extends Command<int> {
  CaCommand() {
    addSubcommand(_Export());
    addSubcommand(_Import());
    addSubcommand(_Status());
  }

  @override
  String get name => 'ca';

  @override
  String get description =>
      "Back up or restore this machine's CA keys (root or zone).";
}

Never _refused(CaBackupException e) => throw CliError(
  CliExit.usage,
  caBackupMessage(e),
  code: 'CA_${e.code.toUpperCase()}',
);

class _Export extends Command<int> {
  _Export() {
    argParser.addOption(
      'out',
      abbr: 'o',
      help: 'Backup file to write (e.g. D:/idr-ca.idrca).',
    );
  }

  @override
  String get name => 'export';

  @override
  String get description =>
      "Write a password-encrypted backup of this machine's CA keys.";

  @override
  Future<int> run() => withTarget((target) async {
    if (!await target.holdsCa()) {
      throw CliError(
        CliExit.usage,
        'This machine holds no CA key.',
        code: 'CA_NOTHING_TO_BACK_UP',
      );
    }
    final out = ui.ask(
      'Backup file',
      value: argResults!['out'] as String?,
      flag: '--out',
    );
    if (File(out).existsSync() && !ui.confirm('$out exists. Replace it?')) {
      return CliExit.usage;
    }
    final pw = ui.secret(
      'Backup password (12+ characters)',
      validate: (v) =>
          v.runes.length < 12 ? 'Use at least 12 characters.' : null,
    );
    ui.secret(
      'Repeat the password',
      validate: (v) => v == pw ? null : 'The passwords do not match.',
    );
    try {
      await ui.task(
        'Encrypting backup',
        () => target.exportCaBackup(path: out, password: pw),
      );
    } on CaBackupException catch (e) {
      _refused(e);
    }
    ui.result(
      {'exported': out},
      human: () {
        ui.success('Backup written to $out.');
        ui.hint(
          'Move it off this machine and keep the password '
          'separately: IDR cannot recover either.',
        );
      },
    );
    return CliExit.ok;
  });
}

class _Import extends Command<int> {
  @override
  String get name => 'import';

  @override
  String get description =>
      'Restore CA keys from a backup: import <file>. '
      'Checked against IDR before anything is stored.';

  @override
  Future<int> run() => withTarget((target) async {
    final rest = argResults!.rest;
    final file = ui.ask(
      'Backup file',
      value: rest.isEmpty ? null : rest.first,
      flag: '<file>',
    );
    try {
      final h = await target.inspectCaBackup(file);
      final parts = [
        if (h.hasRoot) 'root CA',
        for (final z in h.zones) 'zone $z',
      ];
      ui.info('Backup of ${h.entityId}: ${parts.join(', ')}.');
      final pw = ui.secret('Backup password');
      await ui.task(
        'Verifying and restoring',
        () => target.restoreCaBackup(path: file, password: pw),
      );
      if (h.hasRoot) await target.markOnboardingDone();
      ui.result(
        {'restored': true, 'root': h.hasRoot, 'zones': h.zones},
        human: () => ui.success(
          h.hasRoot
              ? 'Root CA restored. This machine is the root admin again.'
              : 'Zone key restored.',
        ),
      );
    } on CaBackupException catch (e) {
      _refused(e);
    }
    return CliExit.ok;
  });
}

class _Status extends Command<int> {
  @override
  String get name => 'status';

  @override
  String get description =>
      "Show whether this machine's CA keys are backed up.";

  @override
  Future<int> run() => withTarget((target) async {
    final holds = await target.holdsCa();
    final due = holds && await target.needsCaBackup();
    ui.result(
      {'holdsCa': holds, 'backupDue': due},
      human: () {
        if (!holds) {
          ui.info('This machine holds no CA key.');
        } else if (due) {
          ui.warn('A CA key here has no backup. Run `idr ca export`.');
        } else {
          ui.success('Every CA key here has been exported.');
        }
      },
    );
    return CliExit.ok;
  });
}

/// After `ensureAdminCa`: the account's root may live on another machine
/// (kickstart then stores nothing here). Point at recovery instead of going on
/// as an admin without a key; remind to back up a fresh key.
Future<void> requireLocalRootCa(IdrTarget target) async {
  if (!await target.holdsRootCa()) {
    throw CliError(
      CliExit.usage,
      'This account already has a root admin machine; its key is not here.',
      hint:
          'Restore it with `idr ca import <backup.idrca>`, or set this '
          'machine up as a Target.',
      code: 'CA_RECOVERY_REQUIRED',
    );
  }
  if (await target.needsCaBackup()) {
    ui.warn(
      'Your root key has no backup. If this machine is lost, it cannot '
      'be recovered. Run `idr ca export --out <file>` now.',
    );
  }
}
