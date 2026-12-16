import 'package:flutter/cupertino.dart' show CupertinoButton, CupertinoIcons;
import 'package:flutter/material.dart';

class PlayerMenu extends StatelessWidget {
  const PlayerMenu({
    super.key, required this.tooltip, required this.onOpen, required this.onClose,
    required this.child, required this.items, this.width = 200,
  });

  final String tooltip;
  final VoidCallback onOpen;
  final VoidCallback onClose;
  final Widget child;
  final List<Widget> items;
  final double width;

  static const divider = Divider(height: 9, thickness: 1, indent: 6, endIndent: 6, color: Colors.white24);

  @override
  Widget build(BuildContext context) => MenuAnchor(
    onOpen: onOpen,
    onClose: onClose,
    alignmentOffset: const Offset(0, 8),
    crossAxisUnconstrained: false,
    style: MenuStyle(
      backgroundColor: const WidgetStatePropertyAll(Color(0xFF1C1C1E)),
      surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
      elevation: const WidgetStatePropertyAll(6),
      padding: const WidgetStatePropertyAll(EdgeInsets.all(4)),
      minimumSize: WidgetStatePropertyAll(Size(width, 0)),
      maximumSize: WidgetStatePropertyAll(Size(width, 320)),
      shape: const WidgetStatePropertyAll(RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(10)))),
      side: const WidgetStatePropertyAll(BorderSide(color: Colors.white24)),
    ),
    builder: (context, menu, _) => Tooltip(
      message: tooltip,
      child: CupertinoButton(
        padding: const EdgeInsets.all(8),
        minimumSize: const Size(32, 32),
        onPressed: () => menu.isOpen ? menu.close() : menu.open(),
        child: child,
      ),
    ),
    menuChildren: items,
  );
}

class PlayerMenuItem extends StatelessWidget {
  const PlayerMenuItem(this.label, {super.key, this.icon, this.selected = false, this.autofocus = false, required this.onPressed});

  final String label;
  final IconData? icon;
  final bool selected;
  final bool autofocus;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: double.infinity,
    child: MenuItemButton(
      autofocus: selected || autofocus,
      style: TextButton.styleFrom(
        foregroundColor: Colors.white,
        overlayColor: Colors.white,
        textStyle: const TextStyle(fontSize: 12),
        minimumSize: const Size(0, 30),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.standard,
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(5))),
      ),
      leadingIcon: SizedBox(width: 14, child: selected
          ? const Icon(CupertinoIcons.check_mark, size: 13)
          : icon == null ? null : Icon(icon, size: 13)),
      onPressed: onPressed,
      child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
    ),
  );
}
