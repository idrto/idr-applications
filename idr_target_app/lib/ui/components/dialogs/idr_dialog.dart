import 'package:material_ui/material_ui.dart';

import '../../theme/idr_theme.dart';

Future<T?> showIdrDialog<T>({
  required BuildContext context,
  required String title,
  required Widget content,
  double maxWidth = 448,
}) {
  return showDialog<T>(
    context: context,
    barrierColor: const Color(0x33000000),
    builder: (context) {
      return Dialog(
        backgroundColor: Colors.white,
        insetPadding: const EdgeInsets.all(16),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(IdrRadius.xl),
          side: const BorderSide(color: IdrColors.zinc200),
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: maxWidth,
            maxHeight: MediaQuery.sizeOf(context).height * 0.9,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 12, 16),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(title, style: IdrText.display(size: 14)),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(
                        Icons.close,
                        size: 16,
                        color: IdrColors.zinc400,
                      ),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1, color: IdrColors.zinc200),
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(20),
                  child: content,
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

/// Dialog frame: title, ×, optional line, body, divider, actions on the right.
class IdrFormDialog extends StatelessWidget {
  const IdrFormDialog({
    super.key,
    required this.title,
    required this.body,
    required this.actions,
    this.subtitle,
    this.icon,
  });

  final String title;
  final String? subtitle;
  final List<Widget> body;
  final List<Widget> actions;

  /// Blue tile left of the title and subtitle; a line then separates the body.
  final IconData? icon;

  @override
  Widget build(BuildContext context) => Dialog(
    backgroundColor: Colors.white,
    surfaceTintColor: Colors.transparent,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(IdrRadius.xl)),
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 440),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (icon != null) ...[
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(color: IdrColors.blue50, borderRadius: BorderRadius.circular(IdrRadius.lg)),
                    child: Icon(icon, size: 20, color: IdrColors.accent),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(title, style: IdrText.display(size: 17)),
                        if (subtitle != null) ...[
                          const SizedBox(height: 2),
                          Text(subtitle!, style: IdrText.body(size: 13, color: IdrColors.zinc500, height: 1.4)),
                        ],
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close, size: 18, color: IdrColors.zinc500),
                  ),
                ],
              ),
              const Divider(height: 32, color: IdrColors.zinc200),
            ] else
            Row(
              children: [
                Expanded(child: Text(title, style: IdrText.display(size: 17))),
                IconButton(
                  tooltip: 'Close',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close, size: 18, color: IdrColors.zinc500),
                ),
              ],
            ),
            if (icon == null) ...[
              if (subtitle != null) ...[
                const SizedBox(height: 4),
                Text(subtitle!, style: IdrText.body(size: 13, color: IdrColors.zinc500, height: 1.4)),
              ],
              const SizedBox(height: 14),
            ],
            ...body,
            const Divider(height: 32, color: IdrColors.zinc200),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                for (final (i, a) in actions.indexed) ...[
                  if (i > 0) const SizedBox(width: 10),
                  a,
                ],
              ],
            ),
          ],
        ),
      ),
    ),
  );
}
