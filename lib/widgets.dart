/// Shared building blocks in the NOIR/VXTUBE language.
library;

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:material_ui/material_ui.dart';

import 'theme.dart';

/// Pressable with a subtle scale-down (no Material ripple).
class Pressable extends StatefulWidget {
  const Pressable({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
  });
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  @override
  State<Pressable> createState() => _PressableState();
}

class _PressableState extends State<Pressable> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: widget.onTap == null
          ? null
          : (_) => setState(() => _down = true),
      onTapUp: widget.onTap == null
          ? null
          : (_) => setState(() => _down = false),
      onTapCancel: () => setState(() => _down = false),
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      child: AnimatedScale(
        scale: _down ? 0.97 : 1,
        duration: Motion.quick,
        curve: Motion.curve,
        child: widget.child,
      ),
    );
  }
}

/// Primary red pill button.
class RedButton extends StatelessWidget {
  const RedButton({
    super.key,
    required this.label,
    this.icon,
    this.onTap,
    this.busy = false,
  });
  final String label;
  final IconData? icon;
  final VoidCallback? onTap;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null && !busy;
    return Pressable(
      onTap: enabled ? onTap : null,
      child: Container(
        height: 52,
        decoration: BoxDecoration(
          color: enabled ? N.redDark : N.surface2,
          borderRadius: BorderRadius.circular(Radii.button),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (busy)
              const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                  strokeWidth: 2.2,
                  color: Colors.white,
                ),
              )
            else if (icon != null)
              Icon(icon, size: 19, color: Colors.white),
            if (busy || icon != null) const SizedBox(width: 8),
            Text(
              label,
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: Colors.white,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Secondary grouped-surface button.
class SoftButton extends StatelessWidget {
  const SoftButton({
    super.key,
    required this.label,
    this.icon,
    this.onTap,
    this.danger = false,
  });
  final String label;
  final IconData? icon;
  final VoidCallback? onTap;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final color = danger ? N.red : N.text;
    return Pressable(
      onTap: onTap,
      child: Container(
        height: 48,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        decoration: BoxDecoration(
          color: N.fill,
          borderRadius: BorderRadius.circular(Radii.button),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) Icon(icon, size: 18, color: color),
            if (icon != null) const SizedBox(width: 7),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: color,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Section header: red overline + title.
class SectionHead extends StatelessWidget {
  const SectionHead(this.overline, this.title, {super.key, this.trailing});
  final String overline;
  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(overline.toUpperCase(), style: N.overline),
              const SizedBox(height: 3),
              Text(title, style: N.title),
            ],
          ),
        ),
        ?trailing,
      ],
    );
  }
}

/// Grouped card (Settings/Library rows live inside one of these).
class GroupCard extends StatelessWidget {
  const GroupCard({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: N.surface,
        borderRadius: BorderRadius.circular(Radii.card),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(children: children),
    );
  }
}

class GroupRow extends StatelessWidget {
  const GroupRow({
    super.key,
    required this.icon,
    required this.label,
    this.detail,
    this.trailing,
    this.onTap,
    this.danger = false,
    this.divider = true,
  });
  final IconData icon;
  final String label;
  final String? detail;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool danger;
  final bool divider;

  @override
  Widget build(BuildContext context) {
    final color = danger ? N.red : N.text;
    return Pressable(
      onTap: onTap,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: Row(
              children: [
                Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    color: danger ? N.red.withValues(alpha: 0.14) : N.surface2,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(icon, size: 16, color: color),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(label, style: TextStyle(fontSize: 15, color: color)),
                      if (detail != null) Text(detail!, style: N.caption),
                    ],
                  ),
                ),
                if (trailing != null) trailing!,
                if (onTap != null && trailing == null)
                  Icon(CupertinoIcons.chevron_right, size: 15, color: N.sub),
              ],
            ),
          ),
          if (divider)
            Padding(
              padding: const EdgeInsets.only(left: 56),
              child: Divider(height: 0.5, thickness: 0.5, color: N.line),
            ),
        ],
      ),
    );
  }
}

/// Segmented control (glass-free solid, red selection).
class Segments<T> extends StatelessWidget {
  const Segments({
    super.key,
    required this.values,
    required this.selected,
    required this.labelOf,
    required this.onSelect,
  });
  final List<T> values;
  final T selected;
  final String Function(T) labelOf;
  final ValueChanged<T> onSelect;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: N.fill,
        borderRadius: BorderRadius.circular(13),
      ),
      child: Row(
        children: [
          for (final value in values)
            Expanded(
              child: Pressable(
                onTap: () {
                  Haptics.selection();
                  onSelect(value);
                },
                child: AnimatedContainer(
                  duration: Motion.normal,
                  curve: Motion.curve,
                  height: 34,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: value == selected ? N.redDark : Colors.transparent,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    labelOf(value),
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: value == selected ? Colors.white : N.sub,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Chip used for counts / routes / kinds.
class Tag extends StatelessWidget {
  const Tag(this.label, {super.key, this.red = false});
  final String label;
  final bool red;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: red ? N.redDark : N.surface2,
        borderRadius: BorderRadius.circular(Radii.pill),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: red ? Colors.white : N.sub,
        ),
      ),
    );
  }
}

class EmptyState extends StatelessWidget {
  const EmptyState({
    super.key,
    required this.icon,
    required this.title,
    required this.body,
  });
  final IconData icon;
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 48, horizontal: 32),
      child: Column(
        children: [
          Icon(icon, size: 44, color: N.sub),
          const SizedBox(height: 14),
          Text(title, style: N.head, textAlign: TextAlign.center),
          const SizedBox(height: 6),
          Text(body, style: N.body, textAlign: TextAlign.center),
        ],
      ),
    );
  }
}

/// Thin red progress bar; negative value = indeterminate shimmer bar.
class ThinProgress extends StatelessWidget {
  const ThinProgress(this.value, {super.key});
  final double value;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(3),
      child: SizedBox(
        height: 5,
        child: value < 0
            ? LinearProgressIndicator(backgroundColor: N.surface2, color: N.red)
            : LinearProgressIndicator(
                value: value.clamp(0, 1),
                backgroundColor: N.surface2,
                color: N.red,
              ),
      ),
    );
  }
}
