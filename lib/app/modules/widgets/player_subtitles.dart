import 'dart:async';
import 'dart:ui' show ImageFilter;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:overlayment/overlayment.dart';

import '../../core/app_pref.dart';
import '../../core/app_translations.dart';
import '../../data/models/subtitle_appearance.dart';
import '../../utils/helper_opener.dart';
import '../../utils/helper_toast.dart';
import '../../utils/player_subtitle_file.dart';
import 'player_adjustments.dart';
import 'player_menu.dart';

const _subtitleDefaults = SubtitleViewConfiguration();

// Shared with PlayerSubtitlePadding, which owns the bottom padding
final _subtitleLift = ValueNotifier<double>(0);

SubtitleViewConfiguration loadPlayerSubtitleConfiguration() {
  final appearance = AppPref.getPlayerSubtitleAppearance();
  _subtitleLift.value = appearance.lift;
  return _subtitleConfiguration(appearance);
}

SubtitleViewConfiguration _subtitleConfiguration(SubtitleAppearance appearance) =>
    SubtitleViewConfiguration(style: _subtitleStyle(appearance));

TextStyle _subtitleStyle(SubtitleAppearance appearance) {
  final edge = appearance.fontSize / 20;
  return _subtitleDefaults.style.copyWith(
    fontSize: appearance.fontSize,
    color: Color(appearance.color),
    fontWeight: appearance.bold ? FontWeight.bold : FontWeight.normal,
    backgroundColor: Color.fromRGBO(0, 0, 0, appearance.background),
    shadows: !appearance.outline ? null : [
      for (final x in [-1, 0, 1])
        for (final y in [-1, 0, 1])
          if (x != 0 || y != 0) Shadow(offset: Offset(x * edge, y * edge), color: Colors.black),
    ],
  );
}

class PlayerSubtitlePadding extends StatefulWidget {
  const PlayerSubtitlePadding({super.key, required this.videoState, required this.controlsVisible, required this.child});

  final VideoState videoState;
  final bool controlsVisible;
  final Widget child;

  @override
  State<PlayerSubtitlePadding> createState() => _PlayerSubtitlePaddingState();
}

class _PlayerSubtitlePaddingState extends State<PlayerSubtitlePadding> {
  double? _barHeight;
  double? _bottomPadding;

  @override
  void initState() {
    super.initState();
    _subtitleLift.addListener(_updatePadding);
  }

  @override
  void dispose() {
    _subtitleLift.removeListener(_updatePadding);
    super.dispose();
  }

  void _updatePadding() {
    if (_barHeight == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final bottom = (widget.controlsVisible ? _barHeight! + 8 : 24.0) + _subtitleLift.value;
      if (bottom == _bottomPadding) return;
      _bottomPadding = bottom;
      widget.videoState.setSubtitleViewPadding(
        EdgeInsets.fromLTRB(16, 0, 16, bottom),
        duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 180),
      );
    });
  }

  void _onBarLayout(double height) {
    if (_barHeight == height) return;
    _barHeight = height;
    _updatePadding();
  }

  @override
  void didUpdateWidget(PlayerSubtitlePadding oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.videoState != widget.videoState) _bottomPadding = null;
    if (_bottomPadding == null || oldWidget.controlsVisible != widget.controlsVisible) _updatePadding();
  }

  @override
  Widget build(BuildContext context) => _PlayerBarLayout(onHeight: _onBarLayout, child: widget.child);
}

class _PlayerBarLayout extends SingleChildRenderObjectWidget {
  const _PlayerBarLayout({required this.onHeight, required super.child});

  final ValueChanged<double> onHeight;

  @override
  _RenderPlayerBarLayout createRenderObject(BuildContext context) => _RenderPlayerBarLayout(onHeight);

  @override
  void updateRenderObject(BuildContext context, _RenderPlayerBarLayout renderObject) {
    renderObject.onHeight = onHeight;
  }
}

class _RenderPlayerBarLayout extends RenderProxyBox {
  _RenderPlayerBarLayout(this.onHeight);

  ValueChanged<double> onHeight;

  @override
  void performLayout() {
    super.performLayout();
    onHeight(size.height);
  }
}

class PlayerSubtitleMenu extends StatelessWidget {
  const PlayerSubtitleMenu({
    super.key, required this.videoState, required this.pickSubtitle, required this.selectSubtitle,
    required this.onOpen, required this.onClose, required this.onPanelClosed, required this.searchOnline,
  });

  final VideoState videoState;
  final Future<void> Function() pickSubtitle;
  final Future<void> Function(SubtitleTrack) selectSubtitle;
  final VoidCallback onOpen;
  final VoidCallback onClose;
  final VoidCallback onPanelClosed;
  final Future<void> Function() searchOnline;

  @override
  Widget build(BuildContext context) {
    final player = videoState.mounted ? videoState.widget.controller.player : null;
    return StreamBuilder<Track>(
      stream: player?.stream.track,
      initialData: player?.state.track,
      builder: (context, selection) {
        final selected = selection.data?.subtitle ?? SubtitleTrack.auto();
        return StreamBuilder<Tracks>(
          stream: player?.stream.tracks,
          initialData: player?.state.tracks,
          builder: (context, available) {
            final tracks = [
              SubtitleTrack.auto(),
              SubtitleTrack.no(),
              for (final track in (available.data ?? const Tracks()).subtitle)
                if (track.id != 'auto' && track.id != 'no') track,
              if (selected.uri) selected,
            ];
            return PlayerMenu(
              tooltip: 'Subtitles'.tr,
              onOpen: onOpen,
              onClose: onClose,
              child: const Icon(CupertinoIcons.captions_bubble, color: Colors.white, size: 16),
              items: [
                for (final track in tracks)
                  PlayerMenuItem(
                    _trackLabel(track),
                    selected: track == selected,
                    onPressed: () async {
                      if (track != selected) await selectSubtitle(track);
                    },
                  ),
                PlayerMenu.divider,
                PlayerMenuItem('Load subtitle file…'.tr, icon: CupertinoIcons.folder, onPressed: pickSubtitle),
                PlayerMenuItem('Search online…'.tr, icon: CupertinoIcons.search, onPressed: searchOnline),
                PlayerMenuItem('Subtitle settings…'.tr, icon: CupertinoIcons.gear, onPressed: () => _showSubtitlePanel(context, videoState, onPanelClosed)),
              ],
            );
          },
        );
      },
    );
  }

  String _trackLabel(SubtitleTrack track) {
    if (track.id == 'auto') return 'Auto'.tr;
    if (track.id == 'no') return 'Off'.tr;
    final details = [track.title, track.language].whereType<String>().where((text) => text.trim().isNotEmpty);
    return details.isEmpty ? 'Track @{id}'.trNamed({'id': track.id}) : details.toSet().join(' · ');
  }
}

Future<void> _showSubtitlePanel(BuildContext context, VideoState videoState, VoidCallback onClosed) async {
  if (Overlayment.count > 0) await HelperOpener.dismissLastPanel();
  if (!videoState.mounted || !context.mounted) return;
  final player = videoState.widget.controller.player;
  final initial = AppPref.getPlayerSubtitleAppearance();
  final appearance = ValueNotifier(initial);
  final delay = ValueNotifier(await readSubtitleDelay(player));
  if (!context.mounted) return;
  final focus = FocusNode();

  void apply(SubtitleAppearance value) {
    appearance.value = value;
    _subtitleLift.value = value.lift;
    if (videoState.mounted) videoState.update(subtitleViewConfiguration: _subtitleConfiguration(value));
  }

  Future<void> shift(double? delta) async => delay.value = await shiftSubtitleDelay(player, delta);

  Future<void> save() async {
    try {
      await AppPref.setPlayerSubtitleAppearance(appearance.value);
    } catch (e) {
      debugPrint('Failed to save subtitle settings: $e');
      apply(initial);
      // The standalone player has no library app log
      await HelperToast.error('Failed to save subtitle settings. Please try again.'.tr, addToAppLog: false);
    }
  }

  WidgetsBinding.instance.scheduleFrame();
  await Overlayment.show(OverPanel(
    alignment: Alignment.centerRight,
    width: 300,
    color: Colors.transparent,
    animation: OverSlideAnimation(beginAlignment: Alignment.centerRight, reverseDurationMilliseconds: 100, durationMilliseconds: 400),
    actions: OverlayActions(
      onReady: () async => focus.requestFocus(),
      // Not awaited, so a slow disk never keeps the panel on screen
      onClose: (_) async {
        onClosed();
        if (appearance.value != initial) unawaited(save());
      },
    ),
    child: CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape, includeRepeats: false): HelperOpener.dismissLastPanel,
        const SingleActivator(LogicalKeyboardKey.keyZ): () => shift(-0.1),
        const SingleActivator(LogicalKeyboardKey.keyX): () => shift(0.1),
      },
      child: Focus(
        focusNode: focus,
        autofocus: true,
        child: _SubtitlePanel(appearance: appearance, delay: delay, onChanged: apply, onShift: shift),
      ),
    ),
  ), context: context);
  focus.dispose();
}

class _SubtitlePanel extends StatelessWidget {
  const _SubtitlePanel({required this.appearance, required this.delay, required this.onChanged, required this.onShift});

  final ValueNotifier<SubtitleAppearance> appearance;
  final ValueNotifier<double> delay;
  final ValueChanged<SubtitleAppearance> onChanged;
  final Future<void> Function(double?) onShift;

  static const _presets = <String, SubtitleAppearance>{
    'Default': SubtitleAppearance(),
    'Cinema': SubtitleAppearance(color: 0xffffeb3b, outline: true, background: 0),
    'Large': SubtitleAppearance(fontSize: 46, bold: true),
  };
  static const _colors = {'White': SubtitleAppearance.white, 'Yellow': 0xffffeb3b, 'Cyan': 0xff80deea, 'Green': 0xffb9f6ca};

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 48, 12, 12),
    child: CupertinoTheme(
      data: const CupertinoThemeData(brightness: Brightness.dark, primaryColor: Colors.white),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
          child: Material(
            color: const Color(0x941C1C1E),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: const BorderSide(color: Color(0x1FFFFFFF)),
            ),
            child: DefaultTextStyle(
              style: const TextStyle(fontFamily: 'CupertinoSystemText', fontSize: 12, color: Colors.white),
              child: ListenableBuilder(
                listenable: Listenable.merge([appearance, delay]),
                builder: (context, _) => _content(),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  Widget _content() {
    final value = appearance.value;
    return Column(mainAxisSize: MainAxisSize.min, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(14, 8, 6, 0),
        child: Row(children: [
          Expanded(child: Text('Subtitles'.tr, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold))),
          _icon(CupertinoIcons.arrow_clockwise, 'Reset'.tr, () {
            onChanged(const SubtitleAppearance());
            onShift(null);
          }),
          _icon(CupertinoIcons.xmark, 'Close'.tr, HelperOpener.dismissLastPanel),
        ]),
      ),
      Flexible(child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Container(
            margin: const EdgeInsets.only(top: 8),
            height: 64,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              gradient: const LinearGradient(colors: [Color(0xFF5B6770), Color(0xFF23272B)]),
            ),
            child: Text('Subtitle preview'.tr, style: _subtitleStyle(value.copyWith(fontSize: value.fontSize / 2))),
          ),
          PlayerAdjustmentSection(title: 'Timing'.tr, child: Column(children: [
            Row(children: [
              _step('-0.5', () => onShift(-0.5)),
              _step('-0.1', () => onShift(-0.1)),
              Expanded(child: Text(formatSubtitleDelay(delay.value), textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600))),
              _step('+0.1', () => onShift(0.1)),
              _step('+0.5', () => onShift(0.5)),
            ]),
            const SizedBox(height: 6),
            Text('Z: earlier · X: later'.tr, style: const TextStyle(fontSize: 10, color: Colors.white54)),
          ])),
          PlayerAdjustmentSection(title: 'Presets'.tr, child: PlayerPresetGrid(children: [
            for (final entry in _presets.entries)
              _chip(entry.key.tr, value == entry.value.copyWith(lift: value.lift),
                () => onChanged(entry.value.copyWith(lift: value.lift))),
          ])),
          PlayerAdjustmentSection(title: 'Text'.tr, child: Column(children: [
            _slider('Size'.tr, value.fontSize, SubtitleAppearance.minFontSize, SubtitleAppearance.maxFontSize,
              value.fontSize.round().toString(), (size) => onChanged(value.copyWith(fontSize: size.roundToDouble()))),
            Row(children: [
              Expanded(child: Text('Color'.tr)),
              for (final entry in _colors.entries) Tooltip(
                message: entry.key.tr,
                child: GestureDetector(
                  onTap: () => onChanged(value.copyWith(color: entry.value)),
                  child: Container(
                    width: 22, height: 22,
                    margin: const EdgeInsets.only(left: 8),
                    decoration: BoxDecoration(
                      color: Color(entry.value), shape: BoxShape.circle,
                      border: Border.all(color: value.color == entry.value ? Colors.blueAccent : Colors.white24, width: 3),
                    ),
                  ),
                ),
              ),
            ]),
            const SizedBox(height: 10),
            _toggle('Bold'.tr, value.bold, (bold) => onChanged(value.copyWith(bold: bold))),
            const SizedBox(height: 8),
            _toggle('Outline'.tr, value.outline, (outline) => onChanged(value.copyWith(outline: outline))),
          ])),
          PlayerAdjustmentSection(title: 'Background and position'.tr, child: Column(children: [
            _slider('Background'.tr, value.background, 0, 1, '${(value.background * 100).round()}%',
              (opacity) => onChanged(value.copyWith(background: opacity))),
            _slider('Height'.tr, value.lift, 0, SubtitleAppearance.maxLift, value.lift.round().toString(),
              (lift) => onChanged(value.copyWith(lift: lift.roundToDouble()))),
          ])),
        ]),
      )),
    ]);
  }

  Widget _icon(IconData icon, String tooltip, VoidCallback onPressed) => Tooltip(
    message: tooltip,
    child: CupertinoButton(padding: const EdgeInsets.all(8), minimumSize: const Size(32, 32),
      onPressed: onPressed, child: Icon(icon, size: 16, color: Colors.white)),
  );

  Widget _step(String label, VoidCallback onPressed) => Expanded(child: Padding(
    padding: const EdgeInsets.symmetric(horizontal: 2),
    child: _chip(label, false, onPressed, padding: 2),
  ));

  Widget _chip(String label, bool active, VoidCallback onPressed, {double padding = 8}) => CupertinoButton(
    padding: EdgeInsets.symmetric(horizontal: padding, vertical: 6),
    minimumSize: const Size(32, 28),
    borderRadius: BorderRadius.circular(8),
    color: active ? Colors.white : Colors.white.withValues(alpha: .08),
    onPressed: onPressed,
    child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis,
      style: TextStyle(color: active ? Colors.black : Colors.white, fontSize: 11, fontWeight: FontWeight.w600)),
  );

  Widget _slider(String label, double value, double min, double max, String text, ValueChanged<double> onChanged) => SizedBox(
    height: 30,
    child: Row(children: [
      SizedBox(width: 72, child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis)),
      Expanded(child: CupertinoSlider(value: value.clamp(min, max), min: min, max: max,
        activeColor: Colors.white, onChanged: onChanged)),
      SizedBox(width: 34, child: Text(text, textAlign: TextAlign.right)),
    ]),
  );

  Widget _toggle(String label, bool value, ValueChanged<bool> onChanged) => Row(children: [
    Expanded(child: Text(label)),
    PlayerAdjustmentSwitch(value: value, onChanged: onChanged),
  ]);
}
