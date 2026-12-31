import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:get_secure_storage/get_secure_storage.dart';
import 'package:kuraku/app/core/app_setting.dart';
import 'package:kuraku/app/data/models/videos_entity.dart';
import 'package:kuraku/app/modules/player/player_controller.dart';
import 'package:kuraku/app/modules/player/player_controls.dart';
import 'package:kuraku/app/modules/widgets/player_subtitles.dart';
import 'package:kuraku/app/modules/widgets/widget_video_properties.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:toastification/toastification.dart';

class _SubtitlePlayer extends PlatformPlayer {
  _SubtitlePlayer() : super(configuration: const PlayerConfiguration()) {
    state = const PlayerState(
      subtitle: ['A sample subtitle', ''],
      tracks: Tracks(subtitle: [SubtitleTrack('1', 'English CC', 'eng')]),
    );
  }

  void updateSubtitleTrack(SubtitleTrack track) {
    state = state.copyWith(track: state.track.copyWith(subtitle: track));
    trackController.add(state.track);
  }
}

class _SubtitleVideoController extends Fake implements VideoController {
  _SubtitleVideoController(this.player);

  @override
  final Player player;

  @override
  final notifier = ValueNotifier<PlatformVideoController?>(null);
}

class _Preferences implements GetSecureStorage {
  final values = <String, dynamic>{};
  Completer<void>? subtitleFlush;
  bool failSubtitleSave = false;

  @override
  final queue = GetQueue();

  @override
  T? read<T>(String key) => values[key] as T?;

  @override
  void writeInMemory(String key, dynamic value) => values[key] = value;

  @override
  Future<void> save() async {
    unawaited(queue.add<void>(() async {
      await subtitleFlush?.future;
      if (failSubtitleSave) throw const FileSystemException('Disk full');
    }));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Controller extends PlayerController {
  String? subtitle;
  int subtitlePicks = 0;
  int stops = 0;
  int infoOpens = 0;

  @override
  Future<void> openInfo() async { infoOpens++; }
  Future<void> Function()? fullscreenAction;

  @override
  Future<void> stopPlayback() async { stops++; }

  @override
  Future<void> toggleFullscreen() async { await fullscreenAction?.call(); }

  @override
  Future<void> togglePlayPause() async { isPlaying.toggle(); }

  @override
  Future<void> seek(Duration target) async { position.value = target; }

  @override
  Future<void> seekRelative(Duration offset) async { position.value += offset; }

  @override
  Future<void> setPlaybackRate(double value) async { playbackSpeed.value = value; }

  @override
  Future<void> setVolumeNormalized(double value) async { volume.value = value; }

  @override
  Future<void> mute() async { volume.value = 0; }

  @override
  Future<void> selectSubtitle(SubtitleTrack track) async { subtitle = track.id; }

  @override
  Future<void> pickSubtitle() async { subtitlePicks++; }
}

void main() {
  late _Controller controller;
  setUp(() {
    Get.put(AppSettingService()..pref = _Preferences());
    controller = _Controller();
    controller.currentVideo.value = Videos(videoCode: '', title: 'Waktu Yang Dinanti · UNGU', videoPath: '', viewCount: 6);
    controller.playlist.assignAll([controller.currentVideo.value]);
    controller.duration.value = const Duration(minutes: 4, seconds: 38);
    controller.position.value = const Duration(seconds: 37);
    controller.volume.value = .5;
  });
  tearDown(Get.reset);

  Future<void> pump(WidgetTester tester, {double width = 760, GlobalKey? boundary}) async {
    tester.view.physicalSize = Size(width, 600);
    tester.view.devicePixelRatio = 1;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: RepaintBoundary(key: boundary, child: Stack(children: [
      const Positioned.fill(child: DecoratedBox(decoration: BoxDecoration(gradient: LinearGradient(
        begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [Color(0xFF343E53), Color(0xFF17171D), Color(0xFF5A3655)],
      )))),
      PlayerControls(controller: controller, videoState: VideoState()),
    ])))));
    await tester.pumpAndSettle();
  }

  testWidgets('Cupertino player fits desktop and narrow windows with zero duration and long titles', (tester) async {
    addTearDown(tester.view.reset);
    controller.infoAnimationController = AnimationController(vsync: tester);
    addTearDown(controller.infoAnimationController.dispose);
    const font = String.fromEnvironment('VISUAL_QA_FONT');
    const output = String.fromEnvironment('PLAYER_QA_PATH');
    if (font.isNotEmpty) {
      await tester.runAsync(() async {
        await (FontLoader('CupertinoSystemText')..addFont(File(font).readAsBytes().then((bytes) => ByteData.sublistView(bytes)))).load();
        await (FontLoader('packages/${CupertinoIcons.iconFontPackage}/${CupertinoIcons.iconFont}')..addFont(rootBundle.load('packages/cupertino_icons/assets/CupertinoIcons.ttf'))).load();
      });
    }
    final boundary = GlobalKey();
    for (final width in [760.0, 480.0, 360.0]) {
      await pump(tester, width: width, boundary: boundary);
      expect(find.byType(CupertinoButton), findsWidgets);
      expect(find.byType(IconButton), findsNothing);
      expect(find.byType(Slider), findsNWidgets(2));
      final thumb = SliderTheme.of(tester.element(find.byType(Slider).first)).thumbShape!;
      expect(thumb.getPreferredSize(true, false), const Size(10, 10));
      expect(find.byType(BackdropFilter), findsNWidgets(3));
      expect(find.text('00:37'), findsOneWidget);
      expect(find.text('-04:01'), findsOneWidget);
      final play = tester.getCenter(find.byTooltip('Play (Space)'));
      expect(play.dx, closeTo(width / 2, .1));
      expect(tester.takeException(), isNull);
      controller.currentVideo.value = Videos(videoCode: '', title: 'Waktu Yang Dinanti · UNGU', videoPath: '/tmp/kuraku-preview-test-missing.mp4');
      await tester.pump();
      final mouse = await tester.createGesture(kind: ui.PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(find.byType(Slider).first));
      await tester.pump(const Duration(milliseconds: 50));
      final preview = find.byType(CompositedTransformFollower);
      expect(preview, findsOneWidget);
      expect(find.ancestor(of: preview, matching: find.byType(ClipRRect)), findsNothing);
      if (output.isNotEmpty) await tester.runAsync(() async {
        final rendered = await (boundary.currentContext!.findRenderObject() as RenderRepaintBoundary).toImage();
        final bytes = await rendered.toByteData(format: ui.ImageByteFormat.png);
        await File('$output-${width.toInt()}.png').writeAsBytes(bytes!.buffer.asUint8List());
        rendered.dispose();
      });
      await mouse.removePointer();
      await tester.pumpAndSettle();
    }
    controller.duration.value = Duration.zero;
    controller.currentVideo.value = Videos(title: 'A long title ' * 30, videoPath: '');
    await tester.pumpAndSettle();
    expect(tester.widget<Slider>(find.byType(Slider).first).onChanged, isNull);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final mini in [false, true]) {
    testWidgets('leaving fullscreen returns home with mini mode = $mini', (tester) async {
      controller.isPlayerVisible.value = true;
      controller.infoAnimationController = AnimationController(vsync: tester);
      addTearDown(controller.infoAnimationController.dispose);
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(GetMaterialApp(navigatorKey: navigator, home: const Scaffold(body: Text('Home'))));
      navigator.currentState!.push(MaterialPageRoute<void>(builder: (_) => Scaffold(
        body: PlayerControls(controller: controller, videoState: VideoState()),
      )));
      await tester.pumpAndSettle();
      controller.isFullScreen.value = true;
      controller.fullscreenAction = () async {
        expect(controller.stops, 0);
        controller.isFullScreen.value = false;
      };
      await tester.sendKeyEvent(mini ? LogicalKeyboardKey.keyP : LogicalKeyboardKey.keyQ);
      await tester.pumpAndSettle();
      expect(controller.stops, mini ? 0 : 1);
      expect(controller.isMiniMode.value, mini);
      expect(find.byType(PlayerControls), findsNothing);
      expect(find.text('Home'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('player tooltip survives resize and app reassembly', (tester) async {
    addTearDown(tester.view.reset);
    controller.infoAnimationController = AnimationController(vsync: tester);
    addTearDown(controller.infoAnimationController.dispose);
    await pump(tester);
    final mouse = await tester.createGesture(kind: ui.PointerDeviceKind.mouse);
    await mouse.addPointer(location: tester.getCenter(find.byTooltip('Fullscreen')));
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    for (final width in [360.0, 1400.0, 760.0]) {
      tester.view.physicalSize = Size(width, 600);
      final reassembly = tester.binding.reassembleApplication();
      await tester.pumpAndSettle();
      await reassembly;
      expect(tester.takeException(), isNull);
    }
    await mouse.removePointer();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('double-click and fullscreen button toggle the same window and keep shortcuts', (tester) async {
    addTearDown(tester.view.reset);
    controller.infoAnimationController = AnimationController(vsync: tester);
    addTearDown(controller.infoAnimationController.dispose);
    controller.fullscreenAction = () async => controller.isFullScreen.toggle();
    await pump(tester);
    final controls = tester.state(find.byType(PlayerControls));
    await tester.tapAt(const Offset(380, 250));
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tapAt(const Offset(380, 250));
    await tester.pumpAndSettle();
    expect(controller.isFullScreen.value, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    expect(controller.position.value.inSeconds, greaterThan(37));
    await tester.tap(find.byTooltip('Exit fullscreen'));
    await tester.pumpAndSettle();
    expect(controller.isFullScreen.value, isFalse);
    expect(tester.state(find.byType(PlayerControls)), same(controls));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Video clicks toggle controls without mouse hover revealing them', (tester) async {
    addTearDown(tester.view.reset);
    controller.infoAnimationController = AnimationController(vsync: tester);
    addTearDown(controller.infoAnimationController.dispose);
    await pump(tester);
    final mouse = await tester.createGesture(kind: ui.PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(380, 250));
    await tester.pumpAndSettle();
    for (final visible in [false, true, false]) {
      await mouse.down(const Offset(380, 250));
      await mouse.up();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Play (Space)').hitTestable(), visible ? findsOneWidget : findsNothing);
      expect(controller.isPlaying.value, isFalse);
    }
    await mouse.moveTo(const Offset(390, 250));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Play (Space)').hitTestable(), findsNothing);
    await mouse.moveTo(const Offset(-10, -10));
    await mouse.moveTo(const Offset(390, 250));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Play (Space)').hitTestable(), findsNothing);
    await mouse.down(const Offset(390, 250));
    await mouse.up();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Play (Space)').hitTestable(), findsOneWidget);
    await tester.tap(find.byTooltip('Play (Space)'));
    await tester.pumpAndSettle();
    expect(controller.isPlaying.value, isTrue);
    expect(find.byTooltip('Pause (Space)').hitTestable(), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Pause (Space)').hitTestable(), findsNothing);
    await mouse.moveTo(const Offset(400, 250));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Pause (Space)').hitTestable(), findsNothing);
    await mouse.down(const Offset(390, 250));
    await mouse.up();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Pause (Space)').hitTestable(), findsOneWidget);
    expect(controller.isPlaying.value, isTrue);
    await mouse.removePointer();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Cmd I opens current file properties and restores player shortcuts after closing', (tester) async {
    controller.infoAnimationController = AnimationController(vsync: tester);
    addTearDown(controller.infoAnimationController.dispose);
    controller.currentVideo.value = Videos(title: 'Current file', videoPath: '/tmp/kuraku-properties-shortcut-missing.mp4');
    await tester.pumpWidget(GetMaterialApp(home: Scaffold(body: PlayerControls(controller: controller, videoState: VideoState()))));
    await tester.pumpAndSettle();
    final modifier = defaultTargetPlatform == TargetPlatform.macOS ? LogicalKeyboardKey.metaLeft : LogicalKeyboardKey.controlLeft;
    await tester.sendKeyDownEvent(modifier);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyI);
    await tester.sendKeyUpEvent(modifier);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byType(VideoPropertiesDialog), findsOneWidget);
    expect(tester.widget<VideoPropertiesDialog>(find.byType(VideoPropertiesDialog)).path, controller.currentVideo.value.videoPath);
    expect(controller.infoOpens, 0);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(find.byType(VideoPropertiesDialog), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyI);
    await tester.pumpAndSettle();
    expect(controller.infoOpens, 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(controller.isPlaying.value, isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Cmd Option C disables only playback controls until toggled again', (tester) async {
    addTearDown(tester.view.reset);
    controller.infoAnimationController = AnimationController(vsync: tester);
    addTearDown(controller.infoAnimationController.dispose);
    await pump(tester);
    Future<void> toggle() async {
      await tester.sendKeyDownEvent((defaultTargetPlatform == TargetPlatform.macOS ? LogicalKeyboardKey.metaLeft : LogicalKeyboardKey.controlLeft));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyUpEvent((defaultTargetPlatform == TargetPlatform.macOS ? LogicalKeyboardKey.metaLeft : LogicalKeyboardKey.controlLeft));
      await tester.pumpAndSettle();
    }
    expect(find.byTooltip('Play (Space)').hitTestable(), findsOneWidget);
    final shortcuts = tester.widget<Shortcuts>(find.descendant(of: find.byType(PlayerControls), matching: find.byType(Shortcuts)).first);
    expect(shortcuts.shortcuts.containsKey(const SingleActivator(LogicalKeyboardKey.equal)), isFalse);
    expect(find.byTooltip('Fullscreen').hitTestable(), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.equal);
    await tester.sendKeyEvent(LogicalKeyboardKey.equal);
    await tester.pumpAndSettle();
    expect(controller.isFullScreen.value, isFalse);
    await toggle();
    expect(controller.showPlaybackControls.value, isFalse);
    expect(find.byTooltip('Play (Space)').hitTestable(), findsNothing);
    expect(find.byTooltip('Subtitles').hitTestable(), findsOneWidget);
    final mouse = await tester.createGesture(kind: ui.PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(380, 250));
    await mouse.moveTo(const Offset(390, 250));
    for (var i = 0; i < 2; i++) {
      await mouse.down(const Offset(390, 250));
      await mouse.up();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(controller.showPlaybackControls.value, isFalse);
      expect(find.byTooltip('Play (Space)').hitTestable(), findsNothing);
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(controller.position.value.inSeconds, greaterThan(37));
    expect(controller.isPlaying.value, isTrue);
    expect(find.byTooltip('Pause (Space)').hitTestable(), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    controller.currentVideo.value = Videos(title: 'Next video');
    await tester.pumpAndSettle();
    expect(find.byTooltip('Play (Space)').hitTestable(), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await pump(tester);
    expect(find.byTooltip('Play (Space)').hitTestable(), findsNothing, reason: 'new controls instances share the toggle');
    await toggle();
    expect(find.byTooltip('Play (Space)').hitTestable(), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Pause (Space)').hitTestable(), findsNothing, reason: 'auto-hide remains enabled');
    await mouse.removePointer();
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant({TargetPlatform.macOS, TargetPlatform.linux}));

  testWidgets('subtitles clear the controls, move smoothly, and use the selected appearance and track', (tester) async {
    tester.view.physicalSize = const Size(760, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    controller.infoAnimationController = AnimationController(vsync: tester);
    addTearDown(controller.infoAnimationController.dispose);
    final platform = _SubtitlePlayer();
    final player = Player(platformPlayer: platform);
    addTearDown(player.dispose);
    final video = _SubtitleVideoController(player);
    addTearDown(video.notifier.dispose);
    Future<void> openPlayer({bool fullscreen = false}) async {
      final surface = Video(
        controller: video,
        wakelock: false,
        subtitleViewConfiguration: loadPlayerSubtitleConfiguration(),
        controls: (state) => PlayerControls(controller: controller, videoState: state),
      );
      await tester.pumpWidget(ToastificationWrapper(child: GetMaterialApp(
        home: fullscreen ? Material(child: surface) : Scaffold(body: surface),
      )));
      await tester.pumpAndSettle();
    }

    await openPlayer();

    final subtitle = find.text('A sample subtitle');
    final subtitleWithControls = tester.getBottomLeft(subtitle).dy;
    expect(subtitleWithControls, lessThan(tester.getTopLeft(find.text(controller.currentVideo.value.title!).last).dy));

    controller.isPlaying.value = true;
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    final halfway = tester.getBottomLeft(subtitle).dy;
    expect(halfway, greaterThan(subtitleWithControls));
    expect(halfway, lessThan(576));
    await tester.pumpAndSettle();
    expect(tester.getBottomLeft(subtitle).dy, 576);

    controller.isPlaying.value = false;
    await tester.pumpAndSettle();
    expect(tester.getBottomLeft(subtitle).dy, subtitleWithControls);
    // A fullscreen refresh can invalidate the bar before subtitle padding is applied.
    tester.binding.addPostFrameCallback((_) {
      tester.renderObject<RenderBox>(find.byType(PlayerSubtitlePadding)).markNeedsLayout();
    });
    tester.view.physicalSize = const Size(420, 600);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(tester.getBottomLeft(subtitle).dy, lessThan(subtitleWithControls));
    controller.showPlaybackControls.value = false;
    await tester.pumpAndSettle();
    expect(tester.getBottomLeft(subtitle).dy, 576);

    await tester.tap(find.byTooltip('Subtitles'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('English CC · eng'));
    await tester.pumpAndSettle();
    expect(controller.subtitle, '1');
    platform.updateSubtitleTrack(const SubtitleTrack('1', 'English CC', 'eng'));
    await tester.pump();
    await tester.tap(find.byTooltip('Subtitles'));
    await tester.pumpAndSettle();
    expect(find.descendant(
      of: find.widgetWithText(MenuItemButton, 'English CC · eng'),
      matching: find.byIcon(CupertinoIcons.check_mark),
    ), findsOneWidget);
    Future<void> openSettings() async {
      await tester.tap(find.text('Subtitle settings…'));
      await tester.pumpAndSettle();
      expect(find.text('Subtitle preview'), findsOneWidget);
    }
    Future<void> reopenSettings() async {
      await tester.tap(find.byTooltip('Subtitles'));
      await tester.pumpAndSettle();
      await openSettings();
    }
    Future<void> tapInPanel(Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.pumpAndSettle();
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }
    Future<void> slide(String label, double value) async {
      final slider = find.descendant(of: find.widgetWithText(Row, label), matching: find.byType(CupertinoSlider));
      tester.widget<CupertinoSlider>(slider).onChanged!(value);
      await tester.pumpAndSettle();
    }
    TextStyle style() => tester.widget<Text>(subtitle).style!;
    const defaults = SubtitleViewConfiguration();

    await openSettings();
    await tapInPanel(find.text('Cinema'));
    expect(style().color, const Color(0xffffeb3b));
    expect(style().backgroundColor, Colors.transparent);
    expect(style().shadows, isNotEmpty);
    await tapInPanel(find.text('Default'));
    expect(style(), defaults.style);
    await slide('Size', 48);
    await slide('Background', 0);
    final beforeLift = tester.getBottomLeft(subtitle).dy;
    await slide('Height', 100);
    expect(tester.getBottomLeft(subtitle).dy, beforeLift - 100);

    final preferences = Get.find<AppSettingService>().pref as _Preferences;
    final flush = preferences.subtitleFlush = Completer<void>();
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(find.text('Subtitle preview'), findsNothing);
    flush.complete();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Subtitles'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Load subtitle file…'));
    await tester.pumpAndSettle();
    expect(controller.subtitlePicks, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    await openPlayer();
    expect(style().fontSize, 48);
    expect(style().backgroundColor, Colors.transparent);
    expect(tester.getBottomLeft(subtitle).dy, lessThan(576 - 99));

    await reopenSettings();
    await tester.tap(find.byTooltip('Reset'));
    await tester.pumpAndSettle();
    expect(style(), defaults.style);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('Subtitle preview'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await openPlayer(fullscreen: true);
    expect(style(), defaults.style);

    await reopenSettings();
    await slide('Size', 40);
    preferences.failSubtitleSave = true;
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(style(), defaults.style);
    expect(loadPlayerSubtitleConfiguration().style, defaults.style);
    toastification.dismissAll(delayForAnimation: false);
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Cupertino seeking and menus keep playback usable through auto-hide', (tester) async {
    addTearDown(tester.view.reset);
    controller.infoAnimationController = AnimationController(vsync: tester);
    addTearDown(controller.infoAnimationController.dispose);
    await pump(tester);
    final seek = find.byType(Slider).first;
    await tester.tapAt(tester.getTopLeft(seek) + Offset(tester.getSize(seek).width * .7, tester.getSize(seek).height / 2));
    await tester.pumpAndSettle();
    expect(controller.position.value.inSeconds, greaterThan(37));
    final clickedPosition = controller.position.value;
    final thumbDx = 22 + (tester.getSize(seek).width - 44) * clickedPosition.inMilliseconds / controller.duration.value.inMilliseconds;
    await tester.dragFrom(tester.getTopLeft(seek) + Offset(thumbDx, tester.getSize(seek).height / 2), const Offset(-60, 0));
    await tester.pumpAndSettle();
    expect(controller.position.value, lessThan(clickedPosition));
    await tester.tap(find.byTooltip('Play (Space)'));
    await tester.pump();
    expect(controller.isPlaying.value, isTrue);
    await tester.tap(find.byTooltip('Playback speed'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 3));
    expect(find.text('1.50×'), findsOneWidget);
    final panel = find.byWidgetPredicate((widget) => widget is Material && widget.color == const Color(0xFF1C1C1E));
    final lastSpeed = find.widgetWithText(MenuItemButton, '2.00×');
    expect(tester.getBottomLeft(panel).dy - tester.getBottomLeft(lastSpeed).dy, lessThanOrEqualTo(6));
    expect(find.descendant(
      of: find.widgetWithText(MenuItemButton, '1.00×'),
      matching: find.byIcon(CupertinoIcons.check_mark),
    ), findsOneWidget);
    await tester.tap(find.text('1.50×'));
    await tester.pumpAndSettle();
    expect(controller.playbackSpeed.value, 1.5);
    expect(find.text('1.50×'), findsOneWidget, reason: 'the popover closes after selection');
    await tester.tap(find.byTooltip('Subtitles'));
    await tester.pumpAndSettle();
    final off = find.widgetWithText(MenuItemButton, 'Off');
    expect(tester.getSize(off).width, lessThanOrEqualTo(200));
    final settings = find.widgetWithText(MenuItemButton, 'Subtitle settings…');
    expect(tester.getBottomLeft(panel).dy - tester.getBottomLeft(settings).dy, lessThanOrEqualTo(6));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(controller.subtitle, 'no');
    expect(find.text('Load subtitle file…'), findsNothing);
    await tester.tap(find.byTooltip('Subtitles'));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('Load subtitle file…'), findsNothing);
    final playPosition = tester.getCenter(find.byTooltip('Pause (Space)'));
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tapAt(playPosition);
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(controller.isPlaying.value, isTrue, reason: 'a hidden button only reveals the controls');
    await tester.tap(find.byTooltip('Pause (Space)'));
    await tester.pumpAndSettle();
    expect(controller.isPlaying.value, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
