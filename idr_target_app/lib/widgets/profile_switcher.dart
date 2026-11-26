import 'package:material_ui/material_ui.dart';
import 'package:idr_target/idr_target.dart';

import '../target/profile_host.dart';

/// Gives the screens below it the app's [ProfileHost].
class ProfileScope extends InheritedNotifier<ProfileHost> {
  const ProfileScope({super.key, required ProfileHost host, required super.child}) : super(notifier: host);

  static ProfileHost? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ProfileScope>()?.notifier;
}

/// What happens to the old profile's agent on a switch.
enum _OnSwitch { keep, stop }

/// Top-bar menu: the current profile, the others, new and rename. Nothing
/// when the app runs without profiles (tests).
class ProfileSwitcher extends StatelessWidget {
  const ProfileSwitcher({super.key});

  @override
  Widget build(BuildContext context) {
    final host = ProfileScope.of(context);
    final current = host?.controller?.profile;
    if (host == null || current == null) return const SizedBox.shrink();
    return PopupMenuButton<Object>(
      tooltip: 'Switch profile',
      onSelected: (v) => switch (v) {
        TargetProfile x => _switch(context, host, x),
        'new' => _create(context, host),
        'rename' => _rename(context, host, current),
        _ => null,
      },
      itemBuilder: (_) => [
        for (final x in host.all)
          PopupMenuItem<Object>(
            value: x.id == current.id ? null : x,
            enabled: x.id != current.id,
            child: Row(children: [
              Icon(x.id == current.id ? Icons.check : Icons.person_outline, size: 16),
              const SizedBox(width: 8),
              Text(x.email == null ? x.label : '${x.label} · ${x.email}'),
            ]),
          ),
        const PopupMenuDivider(),
        const PopupMenuItem<Object>(value: 'new', child: Text('New profile…')),
        const PopupMenuItem<Object>(value: 'rename', child: Text('Rename this profile…')),
      ],
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        const Icon(Icons.switch_account_outlined, size: 16),
        const SizedBox(width: 6),
        Text(current.label, style: const TextStyle(fontSize: 12)),
        const Icon(Icons.arrow_drop_down, size: 18),
      ]),
    );
  }

  /// ADR-0020 §3: a serving agent is kept or stopped on purpose, never silently.
  static Future<void> _switch(BuildContext context, ProfileHost host, TargetProfile x) async {
    final c = host.controller!;
    var keep = true;
    if (c.agentRunning) {
      final choice = await showDialog<_OnSwitch>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Switch to ${x.label}?'),
          content: Text('${c.profile!.label} is serving. Keep it serving in the background, or stop it?'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            TextButton(onPressed: () => Navigator.pop(ctx, _OnSwitch.stop), child: const Text('Stop it')),
            FilledButton(
              autofocus: true,
              onPressed: () => Navigator.pop(ctx, _OnSwitch.keep),
              child: const Text('Keep serving'),
            ),
          ],
        ),
      );
      if (choice == null) return;
      keep = choice == _OnSwitch.keep;
    }
    await host.switchTo(x, keepOld: keep);
  }

  static Future<void> _create(BuildContext context, ProfileHost host) async {
    final label = await _askLabel(context, 'New profile', '');
    if (label == null || !context.mounted) return;
    try {
      final x = await host.create(label);
      if (context.mounted) await _switch(context, host, x);
    } on ProfileException catch (e) {
      if (context.mounted) _toast(context, e.message);
    }
  }

  static Future<void> _rename(BuildContext context, ProfileHost host, TargetProfile x) async {
    final label = await _askLabel(context, 'Rename profile', x.label);
    if (label == null || !context.mounted) return;
    try {
      await host.rename(x, label);
    } on ProfileException catch (e) {
      if (context.mounted) _toast(context, e.message);
    }
  }

  static void _toast(BuildContext context, String m) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  static Future<String?> _askLabel(BuildContext context, String title, String initial) {
    final text = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: text,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Label', hintText: 'e.g. Work, Personal'),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, text.text), child: const Text('Save')),
        ],
      ),
    ).whenComplete(text.dispose);
  }
}
