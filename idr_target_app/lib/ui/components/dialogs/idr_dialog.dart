import 'package:material_ui/material_ui.dart';

import '../../theme/idr_theme.dart';
import '../buttons/idr_button.dart';

/// [content] in the shared frame; [actions] (if any) sit bottom right.
/// An action pops with `Navigator.pop(context, value)`.
Future<T?> showIdrDialog<T>({
  required BuildContext context,
  required String title,
  required Widget content,
  IconData? icon,
  List<Widget> Function(BuildContext context)? actions,
  double maxWidth = 448,
}) =>
    showDialog<T>(
      context: context,
      barrierColor: const Color(0x33000000),
      builder: (ctx) => IdrFormDialog(
        title: title,
        icon: icon,
        width: maxWidth,
        body: [content],
        actions: actions?.call(ctx) ?? const [],
      ),
    );

/// Cancel / [action] question: true when the user picked [action], false for
/// [secondary], null for Cancel or ×. [destructive] shows the icon and the
/// action in red.
Future<bool?> showIdrConfirm(
  BuildContext context, {
  required String title,
  required String message,
  required String action,
  IconData? icon,
  bool destructive = false,
  String? secondary,
  Widget? extra,
}) =>
    showDialog<bool>(
      context: context,
      barrierColor: const Color(0x33000000),
      builder: (ctx) => IdrFormDialog(
        title: title,
        icon: icon ?? (destructive ? Icons.warning_amber_rounded : Icons.help_outline),
        destructive: destructive,
        width: 400,
        body: [
          Text(message, style: IdrText.body(size: 13, color: IdrColors.zinc600, height: 1.5)),
          ?extra,
        ],
        actions: [
          IdrButton(
            label: 'Cancel',
            variant: IdrButtonVariant.ghost,
            onPressed: () => Navigator.pop(ctx),
          ),
          if (secondary != null)
            IdrButton(
              label: secondary,
              variant: IdrButtonVariant.secondary,
              onPressed: () => Navigator.pop(ctx, false),
            ),
          IdrButton(
            label: action,
            variant: destructive ? IdrButtonVariant.destructive : IdrButtonVariant.primary,
            onPressed: () => Navigator.pop(ctx, true),
          ),
        ],
      ),
    );

/// The app's one dialog frame (Add / Rename profile look): white, zinc-200
/// border, icon + title + ×, optional line, body, actions on the right.
class IdrFormDialog extends StatelessWidget {
  const IdrFormDialog({
    super.key,
    required this.title,
    required this.body,
    required this.actions,
    this.subtitle,
    this.icon,
    this.destructive = false,
    this.width = 440,
  });

  final String title;
  final String? subtitle;
  final List<Widget> body;
  final List<Widget> actions;

  /// Left of the title: accent blue, or red when [destructive].
  final IconData? icon;
  final bool destructive;
  final double width;

  @override
  Widget build(BuildContext context) => Dialog(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        insetPadding: const EdgeInsets.all(16),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(IdrRadius.xl),
          side: const BorderSide(color: IdrColors.zinc200),
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: width,
            maxHeight: MediaQuery.sizeOf(context).height * 0.9,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 14, 12, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(children: [
                  if (icon != null) ...[
                    Icon(icon, size: 20, color: destructive ? IdrColors.red600 : IdrColors.accent),
                    const SizedBox(width: 8),
                  ],
                  Expanded(child: Text(title, style: IdrText.display(size: 17))),
                  IconButton(
                    tooltip: 'Close',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close, size: 18, color: IdrColors.zinc500),
                  ),
                ]),
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (subtitle != null) ...[
                        const SizedBox(height: 2),
                        Text(subtitle!, style: IdrText.body(size: 13, color: IdrColors.zinc500, height: 1.4)),
                      ],
                      const SizedBox(height: 10),
                      ...body,
                      if (actions.isNotEmpty) ...[
                        const SizedBox(height: 16),
                        Wrap(
                          alignment: WrapAlignment.end,
                          spacing: 8,
                          runSpacing: 8,
                          children: actions,
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
}
