import 'package:material_ui/material_ui.dart';
import 'package:idr_target/idr_target.dart';

import '../target/profile_host.dart';
import '../ui/index.dart';

/// Gives the screens below it the app's [ProfileHost].
class ProfileScope extends InheritedNotifier<ProfileHost> {
  const ProfileScope({super.key, required ProfileHost host, required super.child}) : super(notifier: host);

  static ProfileHost? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ProfileScope>()?.notifier;
}

/// Keep or stop the serving profile, optionally without asking again.
class _SwitchDialog extends StatefulWidget {
  const _SwitchDialog({required this.from, required this.to});

  final String from;
  final String to;

  @override
  State<_SwitchDialog> createState() => _SwitchDialogState();
}

class _SwitchDialogState extends State<_SwitchDialog> {
  bool _thisProfile = false;
  bool _all = false;

  void _done(bool keep) => Navigator.pop(context, (keep: keep, thisProfile: _thisProfile, all: _all));

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text('Switch to ${widget.to}?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${widget.from} is connected. Keep its connection active in the background, or close it?'),
            const SizedBox(height: 12),
            CheckboxListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: _thisProfile,
              onChanged: _all ? null : (v) => setState(() => _thisProfile = v ?? false),
              title: Text("Don't ask again for ${widget.from}"),
            ),
            CheckboxListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: _all,
              onChanged: (v) => setState(() => _all = v ?? false),
              title: const Text("Don't ask again for any profile"),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          TextButton(onPressed: () => _done(false), child: const Text('Close connection')),
          FilledButton(autofocus: true, onPressed: () => _done(true), child: const Text('Keep active')),
        ],
      );
}

/// Top-bar menu: the current profile, the others, new and rename. Nothing
/// when the app runs without profiles (tests).
class ProfileSwitcher extends StatefulWidget {
  const ProfileSwitcher({super.key});

  @override
  State<ProfileSwitcher> createState() => _ProfileSwitcherState();

  /// ADR-0020 §3: a serving agent is kept or stopped on purpose, never
  /// silently: asked, or the choice the user asked us to remember.
  static Future<void> switchProfile(BuildContext context, ProfileHost host, TargetProfile x) async {
    final c = host.controller!;
    final from = c.profile!;
    var keep = true;
    if (c.agentRunning) {
      final remembered = host.rememberedSwitch(from.id);
      if (remembered != null) {
        keep = remembered;
      } else {
        final answer = await showDialog<({bool keep, bool thisProfile, bool all})>(
          context: context,
          builder: (_) => _SwitchDialog(from: from.label, to: x.label),
        );
        if (answer == null) return;
        keep = answer.keep;
        if (answer.all || answer.thisProfile) {
          await host.rememberSwitch(from.id, keep: keep, forAll: answer.all);
        }
      }
    }
    await host.switchTo(x, keepOld: keep);
  }

  static Future<void> _create(BuildContext context, ProfileHost host) async {
    final label = await showDialog<String>(
      context: context,
      builder: (_) => const _LabelDialog(
        title: 'Create profile',
        icon: Icons.person_add_alt_outlined,
        action: 'Create',
      ),
    );
    if (label == null || !context.mounted) return;
    try {
      final x = await host.create(label);
      if (context.mounted) await switchProfile(context, host, x);
    } on ProfileException catch (e) {
      if (context.mounted) _toast(context, e.message);
    }
  }

  static Future<void> _rename(BuildContext context, ProfileHost host, TargetProfile x) async {
    final label = await showDialog<String>(
      context: context,
      builder: (_) => _LabelDialog(
        title: 'Rename profile',
        icon: Icons.edit_outlined,
        action: 'Save',
        initial: x.label,
      ),
    );
    if (label == null || !context.mounted) return;
    try {
      await host.rename(x, label);
    } on ProfileException catch (e) {
      if (context.mounted) _toast(context, e.message);
    }
  }

  static void _toast(BuildContext context, String m) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
}

String _initial(String label) => label.trim().isEmpty ? '?' : label.trim().characters.first.toUpperCase();

class _ProfileSwitcherState extends State<ProfileSwitcher> {
  bool _open = false;

  void _closed() => setState(() => _open = false);

  @override
  Widget build(BuildContext context) {
    final host = ProfileScope.of(context);
    final current = host?.controller?.profile;
    if (host == null || current == null) return const SizedBox.shrink();
    // The Material gives the button its rounded shape: the hover ink is
    // painted on it and clipped to it.
    return Material(
      color: _open ? IdrColors.blue50 : Colors.white,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: const BorderSide(color: IdrColors.zinc200),
      ),
      child: _menu(context, host, current),
    );
  }

  Widget _menu(BuildContext context, ProfileHost host, TargetProfile current) {
    return PopupMenuButton<Object>(
      tooltip: 'Switch profile',
      onOpened: () => setState(() => _open = true),
      onCanceled: _closed,
      color: Colors.white,
      surfaceTintColor: Colors.transparent,
      elevation: 6,
      position: PopupMenuPosition.under,
      constraints: const BoxConstraints.tightFor(width: 320),
      menuPadding: const EdgeInsets.symmetric(vertical: 8),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: IdrColors.zinc200),
      ),
      onSelected: (v) {
        _closed();
        switch (v) {
          case TargetProfile x:
            ProfileSwitcher.switchProfile(context, host, x);
          case 'new':
            ProfileSwitcher._create(context, host);
          case 'rename':
            ProfileSwitcher._rename(context, host, current);
          case 'ask':
            host.forgetSwitchChoices();
        }
      },
      itemBuilder: (_) => [
        // Header: the button pops the menu with 'new', like an item would.
        PopupMenuItem<Object>(
          enabled: false,
          height: 40,
          padding: const EdgeInsets.fromLTRB(16, 0, 8, 0),
          child: Builder(
            builder: (menu) => Row(children: [
              Expanded(
                child: Text('Profiles', style: IdrText.body(size: 13, weight: FontWeight.w600, color: IdrColors.zinc600)),
              ),
              TextButton.icon(
                onPressed: () => Navigator.pop(menu, 'new'),
                icon: const Icon(Icons.add, size: 16),
                label: const Text('New'),
                style: TextButton.styleFrom(
                  foregroundColor: IdrColors.accent,
                  textStyle: IdrText.body(size: 13, weight: FontWeight.w600),
                ),
              ),
            ]),
          ),
        ),
        for (final x in host.all)
          PopupMenuItem<Object>(
            // The current row isn't a switch target; its ⋮ still works.
            value: x.id == current.id ? null : x,
            enabled: x.id != current.id,
            height: 60,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: _ProfileRow(
              profile: x,
              current: x.id == current.id,
              askAgain: host.hasRememberedSwitch,
            ),
          ),
      ],
      child: Padding(
        padding: const EdgeInsets.fromLTRB(6, 5, 8, 5),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          CircleAvatar(
            radius: 12,
            backgroundColor: IdrColors.blue100,
            child: Text(
              _initial(current.label),
              style: IdrText.body(size: 12, weight: FontWeight.w600, color: IdrColors.blue700),
            ),
          ),
          const SizedBox(width: 8),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 160),
            child: Text(
              current.label,
              overflow: TextOverflow.ellipsis,
              style: IdrText.body(size: 13, weight: FontWeight.w600, color: IdrColors.zinc900),
            ),
          ),
          const SizedBox(width: 6),
          Icon(
            _open ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down,
            size: 18,
            color: IdrColors.zinc500,
          ),
        ]),
      ),
    );
  }
}

/// One profile in the menu: initial, label, and "Current profile" or the
/// email. The current one is highlighted and has ⋮ (rename, ask again).
class _ProfileRow extends StatelessWidget {
  const _ProfileRow({required this.profile, required this.current, required this.askAgain});

  final TargetProfile profile;
  final bool current;
  final bool askAgain;

  @override
  Widget build(BuildContext context) {
    final x = profile;
    final initial = _initial(x.label);
    final sub = current ? 'Current profile' : (x.email ?? 'Not signed in');
    return Container(
      padding: const EdgeInsets.fromLTRB(8, 8, 0, 8),
      decoration: BoxDecoration(
        color: current ? IdrColors.blue50 : null,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(children: [
        CircleAvatar(
          radius: 17,
          backgroundColor: current ? IdrColors.blue100 : IdrColors.zinc100,
          child: Text(
            initial,
            style: IdrText.body(weight: FontWeight.w600, color: current ? IdrColors.blue700 : IdrColors.zinc800),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(x.label,
                  overflow: TextOverflow.ellipsis,
                  style: IdrText.body(weight: FontWeight.w600, color: IdrColors.zinc900)),
              Text(sub,
                  overflow: TextOverflow.ellipsis,
                  style: IdrText.body(size: 12, color: IdrColors.zinc500)),
            ],
          ),
        ),
        if (current) ...[
          const Icon(Icons.check, size: 18, color: IdrColors.accent),
          PopupMenuButton<String>(
            tooltip: 'Profile actions',
            icon: const Icon(Icons.more_vert, size: 18, color: IdrColors.zinc600),
            // Close the profiles menu too, handing it the choice.
            onSelected: (v) => Navigator.pop(context, v),
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'rename', child: Text('Rename…')),
              if (askAgain) const PopupMenuItem(value: 'ask', child: Text('Ask again when switching')),
            ],
          ),
        ] else
          const SizedBox(width: 8),
      ]),
    );
  }
}

/// Owns its controller: disposing it when showDialog's future completes is
/// too early — the dialog still rebuilds during its exit animation.
/// Create and Rename share it: icon + title + ×, "Profile name" field, and
/// Cancel / [action], which stays disabled until the name is non-empty and
/// changed.
class _LabelDialog extends StatefulWidget {
  const _LabelDialog({required this.title, required this.icon, required this.action, this.initial = ''});

  final String title;
  final IconData icon;
  final String action;
  final String initial;

  @override
  State<_LabelDialog> createState() => _LabelDialogState();
}

class _LabelDialogState extends State<_LabelDialog> {
  late final _text = TextEditingController(text: widget.initial)
    ..selection = TextSelection(baseOffset: 0, extentOffset: widget.initial.length);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  String get _name => _text.text.trim();
  bool get _ready => _name.isNotEmpty && _name != widget.initial.trim();
  void _submit() {
    if (_ready) Navigator.pop(context, _name);
  }

  @override
  Widget build(BuildContext context) => Dialog(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(IdrRadius.xl),
          side: const BorderSide(color: IdrColors.zinc200),
        ),
        child: SizedBox(
          width: 360,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 12, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(children: [
                  Icon(widget.icon, size: 20, color: IdrColors.accent),
                  const SizedBox(width: 8),
                  Expanded(child: Text(widget.title, style: IdrText.display(size: 17))),
                  IconButton(
                    tooltip: 'Close',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close, size: 18, color: IdrColors.zinc500),
                  ),
                ]),
                const SizedBox(height: 10),
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text('Profile name',
                          style: IdrText.body(size: 13, weight: FontWeight.w600, color: IdrColors.zinc700)),
                      const SizedBox(height: 6),
                      TextField(
                        controller: _text,
                        autofocus: true,
                        style: IdrText.body(color: IdrColors.text),
                        cursorColor: IdrColors.accent,
                        decoration: idrInputDecoration(hint: 'Enter profile name').copyWith(
                          contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                          border: _border(IdrColors.zinc300),
                          enabledBorder: _border(IdrColors.zinc300),
                          focusedBorder: _border(IdrColors.accent),
                        ),
                        onChanged: (_) => setState(() {}),
                        onSubmitted: (_) => _submit(),
                      ),
                      const SizedBox(height: 16),
                      Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                        IdrButton(
                          label: 'Cancel',
                          variant: IdrButtonVariant.ghost,
                          onPressed: () => Navigator.pop(context),
                        ),
                        const SizedBox(width: 8),
                        IdrButton(
                          label: widget.action,
                          variant: IdrButtonVariant.primary,
                          onPressed: _ready ? _submit : null,
                        ),
                      ]),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );

  static OutlineInputBorder _border(Color c) => OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide(color: c),
      );
}
