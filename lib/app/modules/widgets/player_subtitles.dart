import 'dart:async';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../core/app_pref.dart';
import '../../core/app_translations.dart';
import 'player_menu.dart';
import 'widget_surfaces.dart';

const _subtitleDefaults = SubtitleViewConfiguration();

SubtitleViewConfiguration loadPlayerSubtitleConfiguration() {
  final (fontSize, background) = AppPref.getPlayerSubtitleAppearance();
  return _subtitleConfiguration(
    fontSize?.clamp(AppPref.minSubtitleFontSize, AppPref.maxSubtitleFontSize).toDouble() ?? _subtitleDefaults.style.fontSize!,
    background ?? true,
  );
}

SubtitleViewConfiguration _subtitleConfiguration(double fontSize, bool background) {
  return SubtitleViewConfiguration(style: _subtitleDefaults.style.copyWith(
    fontSize: fontSize,
    backgroundColor: background ? _subtitleDefaults.style.backgroundColor : Colors.transparent,
  ));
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

  void _updatePadding() {
    if (_barHeight == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final bottom = widget.controlsVisible ? _barHeight! + 8 : 24.0;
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
    required this.onOpen, required this.onClose,
  });

  final VideoState videoState;
  final Future<void> Function() pickSubtitle;
  final Future<void> Function(SubtitleTrack) selectSubtitle;
  final VoidCallback onOpen;
  final VoidCallback onClose;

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
                PlayerMenuItem('Subtitle settings…'.tr, icon: CupertinoIcons.gear, onPressed: () => _showSettings(context)),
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

  Future<void> _showSettings(BuildContext context) async {
    final configuration = videoState.mounted
        ? videoState.videoViewParametersNotifier.value.subtitleViewConfiguration
        : loadPlayerSubtitleConfiguration();
    final initialFontSize = configuration.style.fontSize ?? _subtitleDefaults.style.fontSize!;
    final initialBackground = configuration.style.backgroundColor != Colors.transparent;
    var fontSize = initialFontSize;
    var background = initialBackground;
    var saving = false;
    var saveFailed = false;

    await showDialog<void>(
      context: context,
      builder: (context) => StatefulBuilder(builder: (context, setState) {
        void apply() {
          saveFailed = false;
          if (!videoState.mounted) return;
          videoState.update(subtitleViewConfiguration: _subtitleConfiguration(fontSize, background));
        }

        Future<void> close() async {
          if (saving) return;
          if (fontSize != initialFontSize || background != initialBackground) {
            setState(() => saving = true);
            try {
              await AppPref.setPlayerSubtitleAppearance(fontSize, background);
            } catch (e) {
              debugPrint('Failed to save subtitle settings: $e');
              if (videoState.mounted) videoState.update(subtitleViewConfiguration: loadPlayerSubtitleConfiguration());
              if (context.mounted) {
                setState(() {
                  fontSize = initialFontSize;
                  background = initialBackground;
                  saving = false;
                  saveFailed = true;
                });
              }
              return;
            }
          }
          if (context.mounted) Navigator.of(context).pop();
        }

        final dialog = AppDialog(
          maxWidth: AppDialog.compactWidth,
          icon: Icons.subtitles_outlined,
          subtitle: 'Adjust how subtitles look during playback.'.tr,
          title: 'Subtitle settings'.tr,
          content: AppPanel(bordered: true, child: Column(mainAxisSize: MainAxisSize.min, children: [
            Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
              Text('Subtitle text size'.tr),
              Text(fontSize.round().toString()),
            ]),
            Slider(
              value: fontSize, min: AppPref.minSubtitleFontSize, max: AppPref.maxSubtitleFontSize, divisions: 22,
              semanticFormatterCallback: (value) => value.round().toString(),
              onChanged: saving ? null : (value) {
                setState(() => fontSize = value);
                apply();
              },
            ),
            Material(type: MaterialType.transparency, child: SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text('Subtitle background'.tr),
              value: background,
              onChanged: saving ? null : (value) {
                setState(() => background = value);
                apply();
              },
            )),
            if (saveFailed)
              Text('Failed to save subtitle settings. Please try again.'.tr, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ])),
          actions: [
            AppDialogAction(onPressed: saving ? null : () {
              setState(() {
                fontSize = _subtitleDefaults.style.fontSize!;
                background = true;
              });
              apply();
            }, child: Text('Reset'.tr)),
            AppDialogAction(isDefaultAction: true, onPressed: saving ? null : close, child: Text('Close'.tr)),
          ],
        );
        return PopScope<void>(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) unawaited(close());
          },
          child: CallbackShortcuts(
            bindings: {const SingleActivator(LogicalKeyboardKey.escape): () => unawaited(close())},
            child: Focus(autofocus: true, child: dialog),
          ),
        );
      }),
    );
  }
}
