import 'package:args/command_runner.dart';
import 'package:idr_cli_core/idr_cli_core.dart';
import 'package:idr_target/idr_target.dart';

import 'target.dart';

/// `idr profiles` — this machine's Target profiles (ADR-0020): one account
/// and role each, each with its own agent.
class ProfilesCommand extends Command<int> {
  ProfilesCommand() {
    addSubcommand(_List());
    addSubcommand(_Add());
    addSubcommand(_Use());
    addSubcommand(_Rename());
    addSubcommand(_Remove());
    addSubcommand(_StopLegacy());
  }

  @override
  String get name => 'profiles';

  @override
  String get description => 'List, add, switch, rename or remove profiles (pick one per run with --profile).';
}

Future<TargetProfile> _find(String idOrLabel) async {
  await cliProfiles.registry.migrate();
  final x = await cliProfiles.registry.resolve(idOrLabel);
  if (x == null) {
    throw CliError(CliExit.usage, 'No profile "$idOrLabel".', hint: 'See `idr profiles`.', code: 'PROFILE_NOT_FOUND');
  }
  return x;
}

String _arg(Command<int> c, String what) {
  final rest = c.argResults!.rest;
  if (rest.isEmpty) throw CliError(CliExit.usage, 'Missing $what.', code: 'MISSING_ARGUMENT');
  return rest.join(' ');
}

Future<T> _profileErrors<T>(Future<T> Function() body) async {
  try {
    return await body();
  } on ProfileException catch (e) {
    throw CliError(CliExit.usage, e.message, code: 'PROFILE_${e.code.toUpperCase()}');
  }
}

class _List extends Command<int> {
  @override
  String get name => 'list';

  @override
  String get description => 'List profiles and whether each agent is running.';

  @override
  Future<int> run() async {
    await cliProfiles.registry.migrate();
    final all = await cliProfiles.registry.list();
    final selected = await cliProfiles.selection.saved();
    final rows = [
      for (final x in all)
        {
          'id': x.id,
          'label': x.label,
          'account': x.email,
          'plan': x.plan,
          'org': x.orgSlug,
          'selected': x.id == selected,
          'agent': (await cliProfiles.launcher.client(x).status()) == null ? 'stopped' : 'running',
        },
    ];
    ui.result(rows, human: () {
      if (rows.isEmpty) return ui.info('No profiles yet (`idr profiles add <label>`).');
      for (final r in rows) {
        ui.info('${r['selected'] == true ? '*' : ' '} ${r['label']}  '
            '${r['account'] ?? '(not signed in)'}  agent ${r['agent']}');
      }
    });
    return CliExit.ok;
  }
}

class _Add extends Command<int> {
  @override
  String get name => 'add';

  @override
  String get description => 'Create a profile: `idr profiles add <label>`.';

  @override
  Future<int> run() => _profileErrors(() async {
        await cliProfiles.registry.migrate();
        final x = await cliProfiles.registry.create(_arg(this, '<label>'));
        ui.result({'id': x.id, 'label': x.label}, human: () {
          ui.success('Created profile ${x.label}.');
          ui.hint('Sign in with `idr --profile "${x.label}" login`.');
        });
        return CliExit.ok;
      });
}

class _Use extends Command<int> {
  @override
  String get name => 'use';

  @override
  String get description => 'Make a profile the CLI default: `idr profiles use <label>`.';

  @override
  Future<int> run() async {
    final x = await _find(_arg(this, '<label>'));
    await cliProfiles.selection.save(x.id);
    ui.result({'selected': x.id}, human: () => ui.success('The CLI now uses ${x.label}.'));
    return CliExit.ok;
  }
}

class _Rename extends Command<int> {
  @override
  String get name => 'rename';

  @override
  String get description => 'Rename a profile: `idr profiles rename <label> <new label>`.';

  @override
  Future<int> run() => _profileErrors(() async {
        final rest = argResults!.rest;
        if (rest.length < 2) throw const CliError(CliExit.usage, 'Usage: idr profiles rename <label> <new label>', code: 'MISSING_ARGUMENT');
        final x = await _find(rest.first);
        final y = await cliProfiles.registry.rename(x.id, rest.skip(1).join(' '));
        ui.result({'id': y.id, 'label': y.label}, human: () => ui.success('Renamed to ${y.label}.'));
        return CliExit.ok;
      });
}

class _Remove extends Command<int> {
  _Remove() {
    argParser.addFlag('delete-files', help: 'Also delete its folder (sign-in, keys, registration).');
  }

  @override
  String get name => 'remove';

  @override
  String get description => 'Stop a profile\'s agent and remove it: `idr profiles remove <label>`.';

  @override
  Future<int> run() => _profileErrors(() async {
        final x = await _find(_arg(this, '<label>'));
        final deleteFiles = argResults!['delete-files'] as bool;
        if (ui.interactive && !ui.confirm('Remove ${x.label}${deleteFiles ? ' and delete its files' : ''}?')) {
          return CliExit.ok;
        }
        await cliProfiles.launcher.stop(x);
        await cliProfiles.registry.remove(x.id, deleteFiles: deleteFiles);
        if (await cliProfiles.selection.saved() == x.id) await cliProfiles.selection.clear();
        ui.result({'removed': x.id}, human: () => ui.success('Removed ${x.label}.'));
        return CliExit.ok;
      });
}

/// The CLI's "Stop it" for a pre-profile agent that blocks migration or the
/// migrated profile (ADR-0020 Migration). Running it is the user's request;
/// an interactive terminal still confirms.
class _StopLegacy extends Command<int> {
  @override
  String get name => 'stop-legacy';

  @override
  String get description => 'Stop a Target agent left running by the previous (pre-profile) version.';

  @override
  Future<int> run() async {
    final old = await findLegacyAgent(cliProfiles.registry.legacyDir);
    if (old == null) {
      ui.result({'stopped': false}, human: () => ui.info('No older Target agent is running.'));
      return CliExit.ok;
    }
    if (ui.interactive &&
        !ui.confirm('Stop the older Target agent (process ${old.pid})? It stops serving this machine '
            'until this version starts it again.')) {
      return CliExit.ok;
    }
    if (!await stopLegacyAgent(old)) {
      throw CliError(CliExit.failure, 'The older Target agent (process ${old.pid}) did not stop.',
          hint: 'End it from Task Manager.', code: 'LEGACY_AGENT_RUNNING');
    }
    ui.result({'stopped': true, 'pid': old.pid},
        human: () => ui.success('Stopped the older Target agent (process ${old.pid}).'));
    return CliExit.ok;
  }
}
