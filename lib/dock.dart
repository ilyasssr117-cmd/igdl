/// Floating glass dock — same as NOIR/VXTUBE: a glass indicator
/// slides under the selected tab; drag across and selection follows
/// the finger, release selects.
library;

import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:material_ui/material_ui.dart';

import 'theme.dart';

enum IgdlTab { download, profile, library, settings }

class IgdlDock extends StatefulWidget {
  const IgdlDock({
    super.key,
    required this.selected,
    required this.onSelect,
    this.badge = 0,
  });

  final IgdlTab selected;
  final ValueChanged<IgdlTab> onSelect;

  /// Active downloads badge on the Library tab.
  final int badge;

  @override
  State<IgdlDock> createState() => _IgdlDockState();
}

class _IgdlDockState extends State<IgdlDock> {
  static const _tabs = <({IgdlTab tab, IconData icon, String label})>[
    (
      tab: IgdlTab.download,
      icon: CupertinoIcons.arrow_down_circle_fill,
      label: 'Download',
    ),
    (
      tab: IgdlTab.profile,
      icon: CupertinoIcons.person_crop_circle_fill,
      label: 'Profile',
    ),
    (
      tab: IgdlTab.library,
      icon: CupertinoIcons.collections_solid,
      label: 'Library',
    ),
    (tab: IgdlTab.settings, icon: CupertinoIcons.gear_solid, label: 'Settings'),
  ];

  final GlobalKey _barKey = GlobalKey();
  bool _dragging = false;
  IgdlTab? _hovered;
  double? _dragLeft;

  IgdlTab get _indicatorTab =>
      _dragging ? (_hovered ?? widget.selected) : widget.selected;

  void _beginDrag(Offset global) {
    final bar = _barKey.currentContext?.findRenderObject() as RenderBox?;
    if (bar == null || !bar.hasSize) return;
    final local = bar.globalToLocal(global);
    final w = bar.size.width / _tabs.length;
    final index = (local.dx / w).floor().clamp(0, _tabs.length - 1).toInt();
    setState(() {
      _dragging = true;
      _hovered = _tabs[index].tab;
      _dragLeft = (local.dx - w / 2).clamp(0.0, bar.size.width - w).toDouble();
    });
  }

  void _updateDrag(Offset global) {
    final bar = _barKey.currentContext?.findRenderObject() as RenderBox?;
    if (bar == null || !bar.hasSize) return;
    final local = bar.globalToLocal(global);
    final w = bar.size.width / _tabs.length;
    final index = (local.dx / w).floor().clamp(0, _tabs.length - 1).toInt();
    final next = _tabs[index].tab;
    if (next != _hovered) Haptics.selection();
    setState(() {
      _hovered = next;
      _dragLeft = (local.dx - w / 2).clamp(0.0, bar.size.width - w).toDouble();
    });
  }

  void _endDrag() {
    final target = _hovered;
    setState(() {
      _dragging = false;
      _hovered = null;
      _dragLeft = null;
    });
    if (target != null && target != widget.selected) {
      Haptics.light();
      widget.onSelect(target);
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottom = context.dockBottomGap;
    final width = math.min(MediaQuery.sizeOf(context).width - 40, 380.0);
    final reduce = MediaQuery.disableAnimationsOf(context);

    return SizedBox(
      height: N.dockBar + bottom,
      width: double.infinity,
      child: Align(
        alignment: Alignment.bottomCenter,
        child: Padding(
          padding: EdgeInsets.only(bottom: bottom),
          child: SizedBox(
            width: width,
            height: N.dockBar,
            child: GlassSurface(
              borderRadius: Radii.dock,
              padding: const EdgeInsets.all(5),
              child: LayoutBuilder(
                builder: (context, c) {
                  final w = c.maxWidth / _tabs.length;
                  final selIndex = _tabs
                      .indexWhere((t) => t.tab == _indicatorTab)
                      .clamp(0, _tabs.length - 1);
                  final left = _dragging
                      ? (_dragLeft ?? selIndex * w)
                      : selIndex * w;
                  return GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onPanStart: (d) => _beginDrag(d.globalPosition),
                    onPanUpdate: (d) => _updateDrag(d.globalPosition),
                    onPanEnd: (_) => _endDrag(),
                    onPanCancel: _endDrag,
                    onTapUp: (d) {
                      _beginDrag(d.globalPosition);
                      _endDrag();
                    },
                    child: SizedBox(
                      key: _barKey,
                      height: c.maxHeight,
                      child: Stack(
                        clipBehavior: Clip.none,
                        children: [
                          AnimatedPositioned(
                            duration: _dragging || reduce
                                ? Duration.zero
                                : const Duration(milliseconds: 230),
                            curve: Motion.curve,
                            left: left,
                            top: 0,
                            bottom: 0,
                            width: w,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 2,
                              ),
                              child: Container(
                                decoration: BoxDecoration(
                                  color: N.dark
                                      ? Colors.white.withValues(alpha: 0.14)
                                      : Colors.black.withValues(alpha: 0.07),
                                  borderRadius: BorderRadius.circular(23),
                                  border: Border.all(
                                    color: Colors.white.withValues(
                                      alpha: N.dark ? 0.14 : 0.0,
                                    ),
                                    width: 0.6,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          Row(
                            children: [
                              for (final t in _tabs)
                                SizedBox(
                                  width: w,
                                  child: _DockItem(
                                    icon: t.icon,
                                    label: t.label,
                                    selected: _indicatorTab == t.tab,
                                    badge: t.tab == IgdlTab.library
                                        ? widget.badge
                                        : 0,
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DockItem extends StatelessWidget {
  const _DockItem({
    required this.icon,
    required this.label,
    required this.selected,
    this.badge = 0,
  });
  final IconData icon;
  final String label;
  final bool selected;
  final int badge;

  @override
  Widget build(BuildContext context) {
    final color = selected ? N.red : N.sub;
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Stack(
          clipBehavior: Clip.none,
          children: [
            Icon(icon, size: 22, color: color),
            if (badge > 0)
              Positioned(
                right: -9,
                top: -5,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: N.redDark,
                    borderRadius: BorderRadius.circular(Radii.pill),
                  ),
                  child: Text(
                    '$badge',
                    style: const TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      color: Colors.white,
                    ),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 2),
        Text(
          label,
          style: TextStyle(
            fontSize: 10.5,
            fontWeight: FontWeight.w600,
            color: color,
          ),
        ),
      ],
    );
  }
}
