import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:kuraku/app/core/app_setting.dart';
import 'package:kuraku/app/data/models/videos_entity.dart';
import 'package:kuraku/app/modules/standalone_player/standalone_player_controller.dart';
import 'package:kuraku/app/modules/standalone_player/standalone_player_controls.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:overlayment/overlayment.dart';

class _WindowedControlsState extends VideoState {
  @override
  bool isFullscreen() => false;
}

class _AdjustmentPlayer extends Fake implements Player {
  @override
  final _AdjustmentNativePlayer platform = _AdjustmentNativePlayer();
}

class _AdjustmentNativePlayer extends Fake implements NativePlayer {
  final properties = <String, String>{};

  @override
  Future<void> command(List<String> command, {bool waitForInitialization = true}) async {
    expect(command.take(2), ['change-list', 'glsl-shaders']);
    properties['glsl-shaders'] = command[2] == 'append' ? command[3] : '';
  }

  @override
  Future<String> getProperty(String property, {bool waitForInitialization = true}) async => properties[property] ?? '';

  @override
  Future<void> setProperty(String property, String value, {bool waitForInitialization = true}) async {
    properties[property] = value;
  }
}

class _Controller extends StandalonePlayerController {
  String? subtitle;
  int subtitlePicks = 0;
  int stops = 0;
  int videoPicks = 0;
  Future<void> Function()? fullscreenAction;

  @override
  Future<void> pickVideos() async { videoPicks++; }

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
    Get.put(AppSettingService());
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
      StandalonePlayerControls(controller: controller, videoState: _WindowedControlsState()),
    ])))));
    await tester.pumpAndSettle();
  }

  testWidgets('chapter menu seeks, navigates and marks the timeline without changing playlist', (tester) async {
    addTearDown(tester.view.reset);
    controller.infoAnimationController = AnimationController(vsync: tester);
    addTearDown(controller.infoAnimationController.dispose);
    controller.chapters.assignAll([
      const StandaloneChapter(title: 'Opening', start: Duration.zero),
      const StandaloneChapter(title: 'Second part', start: Duration(seconds: 60)),
      const StandaloneChapter(title: '', start: Duration(seconds: 120)),
    ]);
    await pump(tester);
    expect(find.byKey(const ValueKey('chapter-marker-60000000')), findsOneWidget);
    expect(find.byKey(const ValueKey('chapter-marker-120000000')), findsOneWidget);
    await tester.tap(find.byTooltip('Chapters'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('01:00  Second part'));
    await tester.pumpAndSettle();
    expect(controller.position.value, const Duration(seconds: 60));
    await tester.tap(find.byTooltip('Chapters'));
    await tester.pumpAndSettle();
    expect(find.descendant(
      of: find.widgetWithText(MenuItemButton, '01:00  Second part'),
      matching: find.byIcon(CupertinoIcons.check_mark),
    ), findsOneWidget);
    await tester.tap(find.text('Next chapter (Shift + 2)'));
    await tester.pumpAndSettle();
    expect(controller.position.value, const Duration(seconds: 120));
    await controller.nextChapter();
    expect(controller.position.value, const Duration(seconds: 120));
    await controller.previousChapter();
    expect(controller.position.value, const Duration(seconds: 60));
    expect(controller.currentIndexPlaying.value, 0);
    controller.chapters.clear();
    await tester.pumpAndSettle();
    expect(find.byTooltip('Chapters'), findsNothing);
  });

  testWidgets('Shift 1 and Shift 2 navigate chapters with digit and symbol key events', (tester) async {
    addTearDown(tester.view.reset);
    controller.infoAnimationController = AnimationController(vsync: tester);
    addTearDown(controller.infoAnimationController.dispose);
    controller.chapters.assignAll([
      const StandaloneChapter(title: 'First', start: Duration.zero),
      const StandaloneChapter(title: 'Second', start: Duration(seconds: 60)),
    ]);
    await pump(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
    for (final keys in [
      (LogicalKeyboardKey.digit1, LogicalKeyboardKey.digit2),
      (LogicalKeyboardKey.exclamation, LogicalKeyboardKey.at),
    ]) {
      controller.position.value = const Duration(seconds: 60);
      await tester.sendKeyEvent(keys.$1, physicalKey: PhysicalKeyboardKey.digit1);
      expect(controller.position.value, const Duration(seconds: 60));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(keys.$1, physicalKey: PhysicalKeyboardKey.digit1);
      expect(controller.position.value, Duration.zero);
      await tester.sendKeyEvent(keys.$2, physicalKey: PhysicalKeyboardKey.digit2);
      expect(controller.position.value, const Duration(seconds: 60));
      await tester.sendKeyEvent(keys.$2, physicalKey: PhysicalKeyboardKey.digit2);
      expect(controller.position.value, const Duration(seconds: 60));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    }
    await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
    controller.chapters.clear();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit1);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit2);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    expect(controller.currentIndexPlaying.value, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpAndSettle();
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('long chapter lists fit a narrow player and can scroll', (tester) async {
    addTearDown(tester.view.reset);
    controller.infoAnimationController = AnimationController(vsync: tester);
    addTearDown(controller.infoAnimationController.dispose);
    controller.chapters.assignAll(List.generate(40, (i) => StandaloneChapter(title: 'Part $i', start: Duration(seconds: i * 5))));
    await pump(tester, width: 380);
    await tester.tap(find.byTooltip('Chapters'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.drag(find.text('00:00  Part 0'), const Offset(0, -1200));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('standalone exposes playback controls and closes to its landing without library actions', (tester) async {
    addTearDown(tester.view.reset);
    controller = _Controller();
    controller.currentVideo.value = Videos(title: 'Local movie', videoPath: '/tmp/local.mp4');
    controller.playlist.assignAll([controller.currentVideo.value]);
    controller.isPlayerVisible.value = true;
    controller.duration.value = const Duration(minutes: 2);
    controller.infoAnimationController = AnimationController(vsync: tester);
    addTearDown(controller.infoAnimationController.dispose);
    await pump(tester);
    expect(find.byType(Slider), findsNWidgets(2));
    for (final tooltip in ['Play (Space)', 'Playlist (L)', 'Subtitles', 'Playback speed', 'Fullscreen', 'Open files']) {
      expect(find.byTooltip(tooltip), findsOneWidget);
    }
    for (final tooltip in ['Add To Cart (C)', 'Video Info (I)', 'Mini Player (P)']) {
      expect(find.byTooltip(tooltip), findsNothing);
    }
    expect(find.text('1 / 1  ·  Local movie'), findsOneWidget);
    expect(find.textContaining('Censored'), findsNothing);
    await tester.tap(find.byTooltip('Open files'));
    expect(controller.videoPicks, 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyP);
    await tester.pumpAndSettle();
    expect(controller.stops, 0);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyQ);
    await tester.pumpAndSettle();
    expect(controller.stops, 1);
    expect(find.byType(StandalonePlayerControls), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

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

  testWidgets('leaving fullscreen stops playback and keeps the standalone landing route', (tester) async {
    controller.isPlayerVisible.value = true;
    controller.infoAnimationController = AnimationController(vsync: tester);
    addTearDown(controller.infoAnimationController.dispose);
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(GetMaterialApp(navigatorKey: navigator, home: Scaffold(
      body: StandalonePlayerControls(controller: controller, videoState: _WindowedControlsState()),
    )));
    await tester.pumpAndSettle();
    controller.isFullScreen.value = true;
    controller.fullscreenAction = () async {
      expect(controller.stops, 0);
      controller.isFullScreen.value = false;
    };
    await tester.sendKeyEvent(LogicalKeyboardKey.keyQ);
    await tester.pumpAndSettle();
    expect(controller.stops, 1);
    expect(find.byType(StandalonePlayerControls), findsOneWidget);
    expect(navigator.currentState!.canPop(), isFalse);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('adjustments, saved presets and flip follow windowed and fullscreen controls', (tester) async {
    addTearDown(tester.view.reset);
    controller = _Controller()..currentVideo.value = Videos(title: 'Local movie', videoPath: '/tmp/local.mp4');
    final player = _AdjustmentPlayer();
    controller.player = player;
    controller.infoAnimationController = AnimationController(vsync: tester);
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(GetMaterialApp(navigatorKey: navigator, home: Scaffold(
      body: StandalonePlayerControls(controller: controller, videoState: _WindowedControlsState()),
    )));
    await tester.pumpAndSettle();

    Future<void> openAdjustments() async {
      await tester.tap(find.byTooltip('Video Adjustments (,)').hitTestable());
      await tester.pumpAndSettle();
    }
    List<double> adjustmentValues() => tester.widgetList<Slider>(find.descendant(
      of: find.byType(SingleChildScrollView), matching: find.byType(Slider),
    )).map((slider) => slider.value).toList();
    Future<void> closeAdjustments() async {
      final closing = Overlayment.dismissAll();
      await tester.pumpAndSettle();
      await closing;
    }

    final flipRow = find.widgetWithText(Row, 'Flip Horizontal');
    final flipToggle = find.descendant(of: flipRow, matching: find.byType(CupertinoSwitch));
    await openAdjustments();
    await tester.tap(find.text('Cinematic'));
    await tester.pumpAndSettle();
    expect(controller.videoAdjustments['brightness'], -8);
    expect(controller.adjustmentPreset, 'Cinematic');
    expect(tester.getTopLeft(flipRow).dy, greaterThan(tester.getTopLeft(find.text('Rotation')).dy));
    await tester.ensureVisible(flipToggle);
    await tester.pumpAndSettle();
    expect(flipToggle.hitTestable(), findsOneWidget);
    await tester.tap(flipToggle);
    await controller.horizontalFlip.pendingUpdate;
    await tester.pumpAndSettle();
    expect(controller.horizontalFlip.isEnabled.value, isTrue);
    expect(tester.widget<CupertinoSwitch>(flipToggle).value, isTrue);
    final shader = File(player.platform.properties['glsl-shaders']!);
    expect(shader.existsSync(), isTrue);
    await closeAdjustments();
    controller.isFullScreen.value = true;
    await tester.pumpAndSettle();
    await openAdjustments();
    expect(adjustmentValues(), [-8, 18, -12, 0, -6]);
    expect(tester.widget<CupertinoSwitch>(flipToggle).value, isTrue);
    await tester.tap(find.text('Save preset'));
    await tester.pumpAndSettle();
    expect(controller.customAdjustment!['brightness'], -8);
    await tester.tap(find.text('Vivid'));
    await tester.pumpAndSettle();
    await closeAdjustments();
    controller.isFullScreen.value = false;
    await tester.pumpAndSettle();
    await openAdjustments();
    expect(adjustmentValues(), [4, 16, 22, 0, 6]);
    expect(find.text('Update preset'), findsOneWidget);
    await tester.tap(find.text('Load preset'));
    await tester.pumpAndSettle();
    expect(adjustmentValues(), [-8, 18, -12, 0, -6]);
    expect(controller.adjustmentPreset, 'Saved');
    await tester.tap(find.byTooltip('Reset'));
    await tester.pumpAndSettle();
    expect(tester.widget<CupertinoSwitch>(flipToggle).value, isFalse);
    expect(player.platform.properties['glsl-shaders'], isEmpty);
    await closeAdjustments();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await controller.shutdown();
    expect(shader.existsSync(), isFalse);
  });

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
    final shortcuts = tester.widget<Shortcuts>(find.descendant(of: find.byType(StandalonePlayerControls), matching: find.byType(Shortcuts)).first);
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
    await tester.tap(find.text('1.50×'));
    await tester.pumpAndSettle();
    expect(controller.playbackSpeed.value, 1.5);
    expect(find.text('1.50×'), findsOneWidget, reason: 'the popover closes after selection');
    await tester.tap(find.byTooltip('Subtitles'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Off'));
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
