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
  Widget build(BuildContext context) => IdrFormDialog(
        title: 'Switch to ${widget.to}?',
        icon: Icons.swap_horiz,
        width: 420,
        body: [
          Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${widget.from} is connected. Keep its connection active in the background, or close it?',
              style: IdrText.body(size: 13, color: IdrColors.zinc600, height: 1.5),
            ),
            const SizedBox(height: 8),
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
        ],
        actions: [
          IdrButton(label: 'Cancel', variant: IdrButtonVariant.ghost, onPressed: () => Navigator.pop(context)),
          IdrButton(label: 'Close connection', variant: IdrButtonVariant.secondary, onPressed: () => _done(false)),
          IdrButton(label: 'Keep active', variant: IdrButtonVariant.primary, onPressed: () => _done(true)),
        ],
      );
}

/// Top-bar account and profile menu: the signed-in account, the profiles
/// (switch, add, rename), and Sign out. Without profiles (tests) it shows
/// the account part only.
class ProfileSwitcher extends StatefulWidget {
  const ProfileSwitcher({super.key, this.email, this.org, this.onSignOut});

  final String? email;
  final String? org;
  final VoidCallback? onSignOut;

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

class _ProfileSwitcherState extends State<ProfileSwitcher> {
  bool _open = false;

  void _closed() => setState(() => _open = false);

  @override
  Widget build(BuildContext context) {
    final host = ProfileScope.of(context);
    final current = host?.controller?.profile;
    if (current == null && widget.email == null) return const SizedBox.shrink();
    // The Material gives the button its rounded shape: the hover ink is
    // painted on it and clipped to it.
    return Material(
      color: _open ? IdrColors.blue50 : Colors.white,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(IdrRadius.lg),
        side: BorderSide(color: _open ? IdrColors.accent : IdrColors.zinc200),
      ),
      child: _menu(context, current == null ? null : host, current),
    );
  }

  Widget _menu(BuildContext context, ProfileHost? host, TargetProfile? current) {
    final email = widget.email;
    return PopupMenuButton<Object>(
      tooltip: 'Account and profiles',
      onOpened: () => setState(() => _open = true),
      onCanceled: _closed,
      color: Colors.white,
      surfaceTintColor: Colors.transparent,
      elevation: 6,
      position: PopupMenuPosition.under,
      constraints: const BoxConstraints.tightFor(width: 300),
      menuPadding: const EdgeInsets.symmetric(vertical: 6),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(IdrRadius.xl),
        side: const BorderSide(color: IdrColors.zinc200),
      ),
      onSelected: (v) {
        _closed();
        switch (v) {
          case TargetProfile x when host != null:
            ProfileSwitcher.switchProfile(context, host, x);
          case 'new' when host != null:
            ProfileSwitcher._create(context, host);
          case 'rename' when host != null && current != null:
            ProfileSwitcher._rename(context, host, current);
          case 'ask':
            host?.forgetSwitchChoices();
          case 'signout':
            widget.onSignOut?.call();
        }
      },
      itemBuilder: (_) => [
        if (email != null) ...[
          PopupMenuItem<Object>(
            enabled: false,
            height: 56,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Row(children: [
              const _Tile(icon: Icons.person_outline, size: 36, round: true),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Signed-in account',
                        style: IdrText.body(size: 13, weight: FontWeight.w600, color: IdrColors.zinc900)),
                    Text(
                      [email, ?widget.org].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: IdrText.body(size: 12, color: IdrColors.zinc500),
                    ),
                  ],
                ),
              ),
            ]),
          ),
          const PopupMenuDivider(height: 9),
        ],
        if (host != null && current != null) ...[
          PopupMenuItem<Object>(
            enabled: false,
            height: 28,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Text('PROFILES',
                style: IdrText.body(size: 11, weight: FontWeight.w600, color: IdrColors.zinc400, letterSpacing: 0.6)),
          ),
          for (final x in host.all)
            PopupMenuItem<Object>(
              // The current row isn't a switch target.
              value: x.id == current.id ? null : x,
              enabled: x.id != current.id,
              height: 38,
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: _ProfileRow(profile: x, current: x.id == current.id),
            ),
          _item('new', Icons.add, 'Add profile'),
          const PopupMenuDivider(height: 9),
          _item('rename', Icons.edit_outlined, 'Rename profile'),
          if (host.hasRememberedSwitch)
            _item('ask', Icons.settings_outlined, 'Ask again when switching'),
        ],
        if (widget.onSignOut != null)
          _item('signout', Icons.logout, 'Sign out', color: IdrColors.red600),
      ],
      child: Padding(
        padding: const EdgeInsets.fromLTRB(6, 5, 8, 5),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          const _Tile(icon: Icons.person_outline, size: 30),
          const SizedBox(width: 8),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 160),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(current == null ? 'Account' : 'Profile',
                    style: IdrText.body(size: 11, color: IdrColors.zinc500, height: 1.2)),
                Text(
                  current?.label ?? email ?? '',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: IdrText.body(size: 13, weight: FontWeight.w600, color: IdrColors.zinc900, height: 1.2),
                ),
              ],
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

  static PopupMenuItem<Object> _item(String value, IconData icon, String label,
          {Color color = IdrColors.zinc700}) =>
      PopupMenuItem<Object>(
        value: value,
        height: 36,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        child: Row(children: [
          Icon(icon, size: 16, color: color),
          const SizedBox(width: 10),
          Text(label, style: IdrText.body(size: 13, color: color)),
        ]),
      );
}

/// Tinted square with a person icon: the account mark.
class _Tile extends StatelessWidget {
  const _Tile({required this.icon, required this.size, this.round = false});

  final IconData icon;
  final double size;
  final bool round;

  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: IdrColors.blue50,
          borderRadius: BorderRadius.circular(round ? size / 2 : IdrRadius.lg),
        ),
        child: Icon(icon, size: size * 0.55, color: IdrColors.accent),
      );
}

/// One profile in the menu: icon, label, and a check on the current one.
class _ProfileRow extends StatelessWidget {
  const _ProfileRow({required this.profile, required this.current});

  final TargetProfile profile;
  final bool current;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 34,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: current ? IdrColors.blue50 : null,
        borderRadius: BorderRadius.circular(IdrRadius.lg),
      ),
      child: Row(children: [
        Icon(Icons.layers_outlined, size: 16, color: current ? IdrColors.accent : IdrColors.zinc500),
        const SizedBox(width: 10),
        Expanded(
          child: Text(profile.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: IdrText.body(
                  size: 13,
                  weight: current ? FontWeight.w600 : FontWeight.w400,
                  color: current ? IdrColors.accent : IdrColors.zinc800)),
        ),
        if (current) const Icon(Icons.check, size: 16, color: IdrColors.accent),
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
