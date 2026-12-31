import 'package:flutter/cupertino.dart';

class PlayerAdjustmentSection extends StatelessWidget {
  const PlayerAdjustmentSection({super.key, required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 14),
    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.only(left: 2, bottom: 6),
        child: Text(title.toUpperCase(), style: const TextStyle(
          color: Color(0x8AFFFFFF), fontSize: 10, fontWeight: FontWeight.w700, letterSpacing: .8)),
      ),
      DecoratedBox(
        decoration: BoxDecoration(color: const Color(0x0FFFFFFF), borderRadius: BorderRadius.circular(12)),
        child: Padding(padding: const EdgeInsets.all(10), child: child),
      ),
    ]),
  );
}

class PlayerPresetGrid extends StatelessWidget {
  const PlayerPresetGrid({super.key, required this.children});

  static const _columns = 3;
  static const _spacing = 6.0;

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, constraints) {
    final width = (constraints.maxWidth - _spacing * (_columns - 1)) / _columns;
    return Wrap(spacing: _spacing, runSpacing: _spacing, children: [
      for (final child in children) SizedBox(width: width, child: child),
    ]);
  });
}

class PlayerAdjustmentSwitch extends StatelessWidget {
  const PlayerAdjustmentSwitch({super.key, required this.value, required this.onChanged});

  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 24,
    child: FittedBox(child: CupertinoSwitch(value: value, onChanged: onChanged)),
  );
}
