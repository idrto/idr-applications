import 'package:idr_target/idr_target.dart' show IdrFlavor;
import 'package:material_ui/material_ui.dart';

import '../../theme/idr_theme.dart';

class IdrMark extends StatelessWidget {
  const IdrMark({super.key, this.size = 20});

  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: IdrColors.zinc900,
        borderRadius: BorderRadius.circular(
          size > 24 ? IdrRadius.lg : IdrRadius.sm,
        ),
      ),
      child: Text(
        'IDR',
        style: IdrText.display(
          size: size * 0.4,
          color: Colors.white,
          height: 1,
        ),
      ),
    );
  }
}

/// The IDR app icon. Each flavor names its own logo in its config file
/// ([IdrFlavor.iconAsset]); non-prod flavors (e.g. staging) ship a distinct
/// mark so their builds are unmistakable. Adding a flavor is config-only.
class IdrLogo extends StatelessWidget {
  const IdrLogo({super.key, this.size = 30});

  final double size;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(size * 0.25),
    child: Image.asset(
      IdrFlavor.current.iconAsset,
      width: size,
      height: size,
      // Tests and tools without the bundle still get a mark.
      errorBuilder: (_, _, _) => IdrMark(size: size),
    ),
  );
}

class IdrShellBar extends StatelessWidget {
  const IdrShellBar({
    super.key,
    required this.title,
    this.tag,
    this.onBack,
    this.userInitial,
    this.userLabel,
    this.orgLabel,
    this.trailing,
  });

  final String title;
  final String? tag;
  final VoidCallback? onBack;
  final String? userInitial;
  final String? userLabel;
  final String? orgLabel;

  /// Shown before the user, e.g. a profile switcher.
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 56,
      padding: const EdgeInsets.only(right: 12),
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(bottom: BorderSide(color: IdrColors.zinc200)),
      ),
      child: Row(
        children: [
          if (onBack != null) _BarButton(label: '← Back', onTap: onBack!),
          const SizedBox(width: 16),
          const IdrLogo(size: 30),
          const SizedBox(width: 10),
          Text('IDR', style: IdrText.display(size: 17)),
          const SizedBox(width: 6),
          Text(
            title,
            style: IdrText.body(size: 16, color: IdrColors.zinc600),
          ),
          if (tag != null) ...[
            const SizedBox(width: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: IdrColors.zinc100,
                borderRadius: BorderRadius.circular(IdrRadius.sm),
              ),
              child: Text(
                tag!,
                style: IdrText.body(
                  size: 12,
                  weight: FontWeight.w600,
                  color: IdrColors.zinc700,
                ),
              ),
            ),
          ],
          const Spacer(),
          if (trailing != null)
            trailing!
          else if (userLabel != null)
            // No account menu: still say who is signed in.
            Text(
              [userLabel!, ?orgLabel].join(' · '),
              overflow: TextOverflow.ellipsis,
              style: IdrText.body(size: 12, color: IdrColors.zinc600),
            ),
        ],
      ),
    );
  }
}

class _BarButton extends StatelessWidget {
  const _BarButton({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Container(
        height: 44,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        alignment: Alignment.center,
        decoration: const BoxDecoration(
          border: Border(right: BorderSide(color: IdrColors.zinc200)),
        ),
        child: Text(
          label,
          style: IdrText.body(size: 12, color: IdrColors.zinc500),
        ),
      ),
    );
  }
}

class IdrTag extends StatelessWidget {
  const IdrTag({super.key, required this.label, this.caps = true});

  final String label;

  /// Uppercase, semibold, muted label. When false, renders [label] as-is in
  /// regular weight (e.g. a service type badge).
  final bool caps;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: IdrColors.zinc100,
        borderRadius: BorderRadius.circular(IdrRadius.sm),
      ),
      child: Text(
        caps ? label.toUpperCase() : label,
        style: caps
            ? IdrText.body(
                size: 10,
                weight: FontWeight.w600,
                color: IdrColors.zinc400,
                letterSpacing: 0.4,
              )
            : IdrText.body(size: 10, color: IdrColors.zinc600),
      ),
    );
  }
}

class IdrPageHeader extends StatelessWidget {
  const IdrPageHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.actions,
  });

  final String title;
  final String? subtitle;
  final Widget? actions;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 24),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: IdrText.display()),
                if (subtitle != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    subtitle!,
                    style: IdrText.body(size: 12, color: IdrColors.zinc500),
                  ),
                ],
              ],
            ),
          ),
          if (actions != null) ...[const SizedBox(width: 16), actions!],
        ],
      ),
    );
  }
}

class IdrSectionTitle extends StatelessWidget {
  const IdrSectionTitle({super.key, required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Text(
        label.toUpperCase(),
        style: IdrText.body(
          size: 12,
          weight: FontWeight.w600,
          color: IdrColors.zinc500,
          letterSpacing: 0.8,
        ),
      ),
    );
  }
}

class IdrInfoRow extends StatelessWidget {
  const IdrInfoRow({
    super.key,
    required this.label,
    required this.value,
    this.mono = false,
    this.divider = false,
  });

  final String label;
  final Widget value;
  final bool mono;
  final bool divider;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 8),
      decoration: divider
          ? const BoxDecoration(
              border: Border(bottom: BorderSide(color: IdrColors.zinc100)),
            )
          : null,
      child: Row(
        children: [
          SizedBox(
            width: 144,
            child: Text(
              label,
              style: IdrText.body(size: 12, color: IdrColors.zinc500),
            ),
          ),
          Expanded(
            child: Align(
              alignment: Alignment.centerRight,
              child: DefaultTextStyle(
                style: mono
                    ? IdrText.mono(color: IdrColors.zinc800)
                    : IdrText.body(color: IdrColors.zinc800),
                textAlign: TextAlign.right,
                child: value,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class IdrInfoGroup extends StatelessWidget {
  const IdrInfoGroup({super.key, required this.rows});

  final List<IdrInfoRow> rows;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        for (var i = 0; i < rows.length; i++)
          IdrInfoRow(
            label: rows[i].label,
            value: rows[i].value,
            mono: rows[i].mono,
            divider: i != rows.length - 1,
          ),
      ],
    );
  }
}
