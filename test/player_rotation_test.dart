import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:get_secure_storage/get_secure_storage.dart';
import 'package:kuraku/app/core/app_pref.dart';
import 'package:kuraku/app/core/app_setting.dart';
import 'package:kuraku/app/data/models/videos_entity.dart';
import 'package:kuraku/app/modules/player/player_controller.dart';
import 'package:kuraku/app/modules/player/player_controls.dart';
import 'package:kuraku/app/utils/player_subtitle_file.dart';
import 'package:kuraku/app/utils/semantic_search_service.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:overlayment/overlayment.dart';
// ignore: depend_on_referenced_packages
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:window_manager/legacy.dart';

class _SubtitlePicker with MockPlatformInterfaceMixin implements FilePickerPlatform {
  Future<PlatformFile?> result = Future.value(null);

  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName == #pickFile) {
      expect(invocation.namedArguments[#type], FileType.custom);
      expect(invocation.namedArguments[#initialDirectory], '/movies');
      expect(invocation.namedArguments[#allowedExtensions], ['srt', 'vtt', 'ass', 'ssa']);
      return result;
    }
    return super.noSuchMethod(invocation);
  }
}

final class _SubtitleFile extends PlatformFile {
  _SubtitleFile(this.path);

  @override
  final String path;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FullscreenWindow extends Fake implements WindowManager {
  final requests = <bool>[];

  @override
  Future<bool> isFullScreen() async => requests.lastOrNull ?? false;

  @override
  Future<void> setFullScreen(bool value) async => requests.add(value);
}

class _Preferences implements GetSecureStorage {
  final values = <String, dynamic>{};

  @override
  T? read<T>(String key) => values[key] as T?;

  @override
  Future<void> write(String key, dynamic value) async { values[key] = value; }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NativePlayer implements NativePlayer {
  final commands = <List<String>>[];
  final properties = <String, String>{};
  final subtitles = <SubtitleTrack>[];
  @override
  PlayerState state = const PlayerState(width: 1920, height: 1080);
  @override
  late final subtitleController = StreamController<List<String>>.broadcast();
  bool failRotation = false;
  bool failZoom = false;
  bool failPan = false;
  bool rejectVr = false;
  bool failVrRemoval = false;
  bool failHwdecRestore = false;
  bool rejectFlip = false;
  Completer<void>? flipCommand;
  bool rejectSubtitle = false;

  @override
  Future<void> setSubtitleTrack(SubtitleTrack track, {bool synchronized = true}) async {
    subtitles.add(track);
    state = state.copyWith(track: state.track.copyWith(subtitle: track), subtitle: const ['', '']);
  }

  @override
  Future<void> command(List<String> command, {bool waitForInitialization = true}) async {
    if (failRotation) throw StateError('Rotation failed');
    commands.add(command);
    if (command[0] == 'sub-add' && !rejectSubtitle) {
      final index = int.tryParse(properties['track-list/count'] ?? '') ?? 0;
      properties['track-list/count'] = '${index + 1}';
      properties['track-list/$index/external-filename'] = command[1];
      properties['track-list/$index/type'] = 'sub';
      properties['track-list/$index/id'] = '${index + 1}';
    }
    if (command[0] == 'change-list' && command[1] == 'glsl-shaders') {
      await flipCommand?.future;
      if (!rejectFlip) properties['glsl-shaders'] = command[2] == 'append' ? command[3] : '';
      return;
    }
    if (command[0] == 'vf') {
      if (command[1] == 'remove' && failVrRemoval) throw StateError('VR filter removal failed');
      if (command[1] == 'add' && !rejectVr) properties['vf'] = command[2];
      if (command[1] == 'remove') properties['vf'] = '';
    }
    if (command[0] == 'set') {
      if (command[1] == 'hwdec' && command[2] != 'auto-copy' && failHwdecRestore) throw StateError('Restore failed');
      properties[command[1]] = command[2];
    }
  }

  @override
  Future<String> getProperty(String property, {bool waitForInitialization = true}) async => properties[property] ?? '';

  @override
  Future<void> setProperty(String property, String value, {bool waitForInitialization = true}) async {
    if (property == 'video-pan-y' && failPan) throw StateError('Pan failed');
    if (property == 'video-zoom' && failZoom) throw StateError('Zoom failed');
    properties[property] = value;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Player implements Player {
  @override
  final _NativePlayer platform;

  @override
  PlayerState get state => platform.state;

  _Player(this.platform);

  List<SubtitleTrack> get subtitles => platform.subtitles;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('VR 360 verifies its filter, bounds direction and restores decoding when disabled', () async {
    Get.put(AppSettingService()..pref = _Preferences());
    addTearDown(Get.reset);
    final native = _NativePlayer()..properties['hwdec'] = 'auto-safe';
    final controller = PlayerController()..player = _Player(native);
    await controller.setVideoZoom(2);
    await controller.setVr360Enabled(true);
    expect(controller.isVr360Enabled.value, isTrue);
    expect(controller.videoZoom.value, 1);
    expect(native.properties['hwdec'], 'auto-copy');
    expect(native.properties['vf'], contains('v360=input=e:output=flat'));
    native.commands.clear();
    await controller.panVideo(const Offset(10000, 10000), const Size(800, 600));
    final yaw = double.parse(RegExp(r'yaw=([^:]+)').firstMatch(native.commands.single.last)!.group(1)!);
    expect(yaw, inInclusiveRange(-180, 180));
    expect(native.commands.single.last, contains('pitch=89.0'));
    expect(controller.videoPan.value, Offset.zero);
    await controller.setVideoZoom(2);
    expect(controller.videoZoom.value, 1);
    native.commands.clear();
    await controller.panVideo(const Offset(double.nan, 0), const Size(800, 600));
    await controller.panVideo(const Offset(20, 20), Size.zero);
    expect(native.commands, isEmpty);
    await controller.setVr360Enabled(false);
    expect(controller.isVr360Enabled.value, isFalse);
    expect(native.properties['vf'], isEmpty);
    expect(native.properties['hwdec'], 'auto-safe');
    await controller.setVideoZoom(2);
    await controller.panVideo(const Offset(20, 20), const Size(800, 600));
    expect(controller.videoPan.value.dx, greaterThan(0));
  });

  test('VR 360 rolls back unsupported filters and serializes rapid toggles', () async {
    Get.put(AppSettingService()..pref = _Preferences());
    addTearDown(Get.reset);
    final native = _NativePlayer()..properties['hwdec'] = 'no';
    final controller = PlayerController()..player = _Player(native);
    native.rejectVr = true;
    await controller.setVr360Enabled(true);
    expect(controller.isVr360Enabled.value, isFalse);
    expect(controller.isVr360Changing.value, isFalse);
    expect(native.properties['hwdec'], 'no');
    native.rejectVr = false;
    await Future.wait([controller.setVr360Enabled(true), controller.setVr360Enabled(false)]);
    expect(controller.isVr360Enabled.value, isFalse);
    expect(native.properties['vf'], isEmpty);
    expect(native.properties['hwdec'], 'no');
  });

  test('VR 360 restores decoding even when unsupported filter cleanup fails', () async {
    Get.put(AppSettingService()..pref = _Preferences());
    addTearDown(Get.reset);
    final native = _NativePlayer()..properties['hwdec'] = 'no';
    native.rejectVr = true;
    native.failVrRemoval = true;
    final controller = PlayerController()..player = _Player(native);
    await controller.setVr360Enabled(true);
    expect(controller.isVr360Enabled.value, isFalse);
    expect(controller.isVr360Changing.value, isFalse);
    expect(native.properties['hwdec'], 'no');
  });

  test('VR formats, FOV and recenter use a single-eye viewport and coalesce updates', () async {
    Get.put(AppSettingService()..pref = _Preferences());
    addTearDown(Get.reset);
    final native = _NativePlayer()..properties['hwdec'] = 'no';
    final controller = PlayerController()..player = _Player(native);
    await controller.setVr360Enabled(true);
    for (final projection in VrProjection.values) {
      for (final layout in VrLayout.values) {
        await controller.setVrFormat(projection: projection, layout: layout);
        final filter = native.properties['vf']!;
        expect(filter, contains('input=${projection == VrProjection.vr180 ? 'he' : 'e'}:'));
        expect(filter, contains('in_stereo=${['2d', 'sbs', 'tb'][layout.index]}:out_stereo=2d'));
      }
    }
    await controller.setVrFieldOfView(1);
    expect(controller.vrFieldOfView.value, 40);
    await controller.setVrFieldOfView(999);
    expect(controller.vrFieldOfView.value, 120);
    await controller.setVrFieldOfView(double.nan);
    expect(controller.vrFieldOfView.value, 120);
    native.commands.clear();
    await Future.wait(List.generate(100, (_) => controller.lookAroundVr360(const Offset(2, 1), const Size(800, 600))));
    expect(native.commands, hasLength(1));
    await controller.resetVrView();
    expect(native.properties['vf'], contains('h_fov=90.0'));
    expect(native.properties['vf'], contains('yaw=0.0:pitch=0.0'));
    native.failRotation = true;
    await controller.setVrFormat(projection: VrProjection.vr180, layout: VrLayout.mono);
    expect(controller.vrProjection.value, VrProjection.vr360);
    expect(controller.vrLayout.value, VrLayout.topBottom);
    native.failRotation = false;
    await controller.setVr360Enabled(false);
  });

  test('unchanged VR views and coalesced return drags do not rebuild the filter', () async {
    Get.put(AppSettingService()..pref = _Preferences());
    addTearDown(Get.reset);
    final native = _NativePlayer()..properties['hwdec'] = 'no';
    final controller = PlayerController()..player = _Player(native);
    await controller.setVr360Enabled(true);
    native.commands.clear();
    await controller.resetVrView();
    await controller.setVrFieldOfView(90);
    await controller.setVrFormat(projection: VrProjection.vr360, layout: VrLayout.mono);
    await Future.wait([
      controller.lookAroundVr360(const Offset(100, 0), const Size(800, 600)),
      controller.lookAroundVr360(const Offset(-100, 0), const Size(800, 600)),
    ]);
    expect(native.commands, isEmpty);
    await controller.lookAroundVr360(const Offset(100, 0), const Size(800, 600));
    expect(native.commands, hasLength(1));
    await controller.setVr360Enabled(false);
  });

  test('failed VR removal retains active state and failed decoding restore can be retried', () async {
    Get.put(AppSettingService()..pref = _Preferences());
    addTearDown(Get.reset);
    final native = _NativePlayer()..properties['hwdec'] = 'no';
    final controller = PlayerController()..player = _Player(native);
    await controller.setVr360Enabled(true);
    native.failVrRemoval = true;
    await controller.setVr360Enabled(false);
    expect(controller.isVr360Enabled.value, isTrue);
    native.failVrRemoval = false;
    native.failHwdecRestore = true;
    await controller.setVr360Enabled(false);
    expect(controller.isVr360Enabled.value, isFalse);
    expect(native.properties['vf'], isEmpty);
    native.failHwdecRestore = false;
    await controller.setVr360Enabled(false);
    expect(native.properties['hwdec'], 'no');
  });

  testWidgets('VR 360 switch changes mouse drag from flat pan to look controls', (tester) async {
    tester.view.physicalSize = const Size(1400, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Get.put(AppSettingService()..pref = _Preferences());
    addTearDown(Get.reset);
    final native = _NativePlayer()..properties['hwdec'] = 'auto-safe';
    final controller = PlayerController()..player = _Player(native);
    controller.currentVideo.value = Videos(videoCode: '', title: 'Test', videoPath: '');
    controller.infoAnimationController = AnimationController(vsync: tester);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: PlayerControls(controller: controller, videoState: VideoState()))));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.comma);
    await tester.pumpAndSettle();
    final vrSwitch = find.descendant(of: find.ancestor(of: find.text('VR'), matching: find.byType(Row)).first, matching: find.byType(CupertinoSwitch));
    await tester.ensureVisible(vrSwitch);
    await tester.tap(vrSwitch);
    await tester.pumpAndSettle();
    expect(controller.isVr360Enabled.value, isTrue);
    await tester.tap(find.text('180°'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('SBS'));
    await tester.pumpAndSettle();
    expect(controller.vrProjection.value, VrProjection.vr180);
    expect(controller.vrLayout.value, VrLayout.sideBySide);
    for (final width in [480.0, 1400.0]) {
      tester.view.physicalSize = Size(width, 1400);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
    await tester.tap(find.byTooltip('Close').last);
    await tester.pumpAndSettle();
    native.commands.clear();
    await tester.dragFrom(const Offset(700, 600), const Offset(100, 40));
    await tester.pumpAndSettle();
    expect(native.commands.where((command) => command[0] == 'vf' && command[1] == 'add'), isNotEmpty);
    expect(controller.videoPan.value, Offset.zero);
    await controller.setVr360Enabled(false);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    controller.infoAnimationController.dispose();
    expect(tester.takeException(), isNull);
  });

  test('subtitle picker handles cancellation, selection and a changed video', () async {
    Get.put(AppSettingService()..pref = _Preferences());
    addTearDown(Get.reset);
    final previousPicker = FilePickerPlatform.instance;
    final picker = _SubtitlePicker();
    FilePickerPlatform.instance = picker;
    addTearDown(() => FilePickerPlatform.instance = previousPicker);
    final directory = Directory.systemTemp.createTempSync('kuraku-subtitle-picker-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final file = File('${directory.path}/subtitle.srt')..writeAsStringSync('');
    final player = _Player(_NativePlayer());
    final controller = PlayerController()..player = player;
    controller.currentVideo.value = Videos(videoPath: '/movies/video.mp4');
    controller.isInitialized.value = true;
    controller.isPlayerVisible.value = true;

    await controller.pickSubtitle();
    expect(player.subtitles, isEmpty);
    picker.result = Future.value(_SubtitleFile(file.path));
    await controller.pickSubtitle();
    expect(player.subtitles.single.id, '1');
    final pending = Completer<PlatformFile?>();
    picker.result = pending.future;
    final selection = controller.pickSubtitle();
    controller.currentVideo.value = Videos(videoPath: '/movies/other.mp4');
    pending.complete(_SubtitleFile(file.path));
    await selection;
    expect(player.subtitles, hasLength(1));
    expect(controller.focusSignal.value, greaterThanOrEqualTo(3));
  });

  test('external subtitles are selected by verified track ID and can be disabled', () async {
    Get.put(AppSettingService()..pref = _Preferences());
    addTearDown(Get.reset);
    final directory = Directory.systemTemp.createTempSync('kuraku-subtitle-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final file = File('${directory.path}/English subtitle #1.SRT')..writeAsStringSync('1\n00:00:00,000 --> 00:00:01,000\nHello\n');
    final native = _NativePlayer();
    final player = _Player(native);
    final controller = PlayerController()..player = player;
    controller.currentVideo.value = Videos(videoPath: '/movies/video.mp4');
    controller.isInitialized.value = true;
    controller.isPlayerVisible.value = true;
    await controller.loadSubtitle(file.path);
    expect(native.commands.single, ['sub-add', file.uri.toString(), 'auto', 'English subtitle #1.SRT']);
    expect(player.subtitles.single.id, '1');
    expect(player.subtitles.single.title, 'English subtitle #1.SRT');
    expect(controller.currentVideo.value.videoPath, '/movies/video.mp4');
    await Future.wait([
      controller.loadSubtitle(file.path),
      controller.loadSubtitle(file.path),
    ]);
    expect(native.commands, hasLength(1));
    expect(player.subtitles, hasLength(1));

    native.state = native.state.copyWith(subtitle: const ['Hello', '']);
    native.properties['sub-text'] = 'Hello';
    addTearDown(native.subtitleController.close);
    final restored = native.subtitleController.stream.first;
    await controller.selectSubtitle(const SubtitleTrack('2', 'Identical cue', null));
    expect(await restored, ['Hello', '']);
    expect(player.state.subtitle, ['Hello', '']);

    final broken = File('${directory.path}/broken.srt')..writeAsStringSync('broken');
    native.rejectSubtitle = true;
    await expectLater(selectSubtitleFile(player, broken), throwsA(isA<FileSystemException>()));
    expect(player.subtitles, hasLength(2));
    await controller.selectSubtitle(SubtitleTrack.no());
    expect(player.subtitles.last.id, 'no');
    controller.isPlayerVisible.value = false;
    await controller.loadSubtitle(file.path);
    expect(player.subtitles, hasLength(3));
  });

  testWidgets('Permanent player only blocks visual search while visible', (tester) async {
    Get.put(AppSettingService()..pref = _Preferences());
    addTearDown(Get.reset);
    final controller = Get.put(PlayerController(), permanent: true);
    expect(SemanticSearchService.playbackActive, isFalse);
    SemanticSearchService.beginPlayback();
    controller.isPlayerVisible.value = false;
    expect(SemanticSearchService.playbackActive, isTrue);
    SemanticSearchService.endPlayback();
    controller.isPlayerVisible.value = true;
    expect(SemanticSearchService.playbackActive, isTrue);
    controller.isPlayerVisible.value = true;
    controller.isPlayerVisible.value = false;
    expect(SemanticSearchService.playbackActive, isFalse);
    SemanticSearchService.beginPlayback();
    controller.isPlayerVisible.value = true;
    controller.isPlayerVisible.value = false;
    expect(SemanticSearchService.playbackActive, isTrue);
    SemanticSearchService.endPlayback();
    expect(SemanticSearchService.playbackActive, isFalse);
    controller.isPlayerVisible.value = true;
    await Get.delete<PlayerController>(force: true);
    await tester.pump();
    expect(SemanticSearchService.playbackActive, isFalse);
  });

  testWidgets('trackpad pinch zooms video, clamps scale and resets without changing playback', (tester) async {
    Get.put(AppSettingService()..pref = _Preferences());
    addTearDown(Get.reset);
    final native = _NativePlayer();
    final controller = PlayerController()..player = _Player(native);
    controller.currentVideo.value = Videos(videoCode: '', title: 'Test', videoPath: '');
    controller.infoAnimationController = AnimationController(vsync: tester);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: PlayerControls(controller: controller, videoState: VideoState()))));
    await tester.pumpAndSettle();
    final pointer = TestPointer(1, PointerDeviceKind.trackpad);
    const center = Offset(400, 250);
    await tester.sendEventToBinding(pointer.panZoomStart(center));
    await tester.sendEventToBinding(pointer.panZoomUpdate(center, scale: 1.1));
    await tester.sendEventToBinding(pointer.panZoomUpdate(center, scale: 2));
    await tester.sendEventToBinding(pointer.panZoomEnd());
    await tester.pumpAndSettle();
    expect(controller.videoZoom.value, 2);
    expect(double.parse(native.properties['video-zoom']!), closeTo(1, 0.0001));
    expect(controller.isPlaying.value, isFalse);
    await tester.dragFrom(const Offset(400, 250), const Offset(80, 40));
    await tester.pumpAndSettle();
    expect(controller.videoPan.value.dx, greaterThan(0));
    expect(controller.videoPan.value.dy, greaterThan(0));
    expect(double.parse(native.properties['video-pan-x']!), controller.videoPan.value.dx);
    expect(controller.isPlaying.value, isFalse);
    final beforeTrackpadPan = controller.videoPan.value;
    final panning = TestPointer(2, PointerDeviceKind.trackpad);
    await tester.sendEventToBinding(panning.panZoomStart(center));
    await tester.sendEventToBinding(panning.panZoomUpdate(center, pan: const Offset(-20, -10)));
    await tester.sendEventToBinding(panning.panZoomEnd());
    await tester.pumpAndSettle();
    expect(controller.videoZoom.value, 2);
    expect(controller.videoPan.value.dx, lessThan(beforeTrackpadPan.dx));
    expect(controller.videoPan.value.dy, lessThan(beforeTrackpadPan.dy));
    await tester.tap(find.text('Zoom 200% · Reset'));
    await tester.pumpAndSettle();
    expect(controller.videoZoom.value, 1);
    expect(native.properties['video-zoom'], '0.0');
    expect(controller.videoPan.value, Offset.zero);
    expect(native.properties['video-pan-x'], '0.0');
    expect(native.properties['video-pan-y'], '0.0');

    await controller.setVideoZoom(20);
    expect(controller.videoZoom.value, 4);
    await controller.setVideoZoom(double.nan);
    expect(controller.videoZoom.value, 4);
    native.failZoom = true;
    await controller.setVideoZoom(2);
    expect(controller.videoZoom.value, 4);
    native.failZoom = false;
    await Future.wait([controller.setVideoZoom(3), controller.setVideoZoom(0.5)]);
    expect(controller.videoZoom.value, 1);
    expect(native.properties['video-zoom'], '0.0');
    await tester.pumpWidget(const SizedBox.shrink());
    controller.infoAnimationController.dispose();
    expect(tester.takeException(), isNull);
  });

  test('video pan is bounded, rejects invalid input and restores state after a native failure', () async {
    final native = _NativePlayer();
    final controller = PlayerController()..player = _Player(native);
    await controller.panVideo(const Offset(100, 100), const Size(800, 600));
    expect(controller.videoPan.value, Offset.zero);
    await controller.setVideoZoom(2);
    await controller.panVideo(const Offset(10000, -10000), const Size(800, 600));
    expect(controller.videoPan.value.dx, .25);
    expect(controller.videoPan.value.dy, closeTo(-1.0 / 6, .0001));
    await controller.setVideoZoom(1.2);
    expect(controller.videoPan.value.dy, 0, reason: 'letterboxed video stays centered when it fits vertically');
    controller.videoFit.value = BoxFit.fitHeight;
    await controller.setVideoZoom(2);
    await controller.panVideo(const Offset(10000, 10000), const Size(800, 600));
    expect(controller.videoPan.value.dx, closeTo(.3125, .0001));
    expect(controller.videoPan.value.dy, .25);
    final saved = controller.videoPan.value;
    await controller.panVideo(const Offset(double.nan, 0), const Size(800, 600));
    await controller.panVideo(const Offset(10, 10), Size.zero);
    expect(controller.videoPan.value, saved);
    native.failPan = true;
    await controller.setVideoPan(const Offset(.1, .1));
    expect(controller.videoPan.value, saved);
    expect(double.parse(native.properties['video-pan-x']!), saved.dx);
    native.failPan = false;
    await controller.setVideoZoom(1);
    expect(controller.videoPan.value, Offset.zero);
    expect(native.properties['video-pan-x'], '0.0');
    expect(native.properties['video-pan-y'], '0.0');
  });

  testWidgets('fullscreen transitions ignore repeat clicks and recover focus after layout', (tester) async {
    final controller = PlayerController();
    final window = _FullscreenWindow();
    final settings = Get.put(AppSettingService(desktopWindow: window));
    addTearDown(Get.reset);
    final entering = controller.toggleFullscreen();
    await tester.pump();
    await controller.toggleFullscreen();
    expect(window.requests, [true]);
    settings.onFullscreenChanged(true);
    await entering;
    expect(controller.isFullScreen.value, isTrue);
    final exiting = controller.toggleFullscreen();
    await tester.pump();
    expect(window.requests, [true, false]);
    settings.onFullscreenChanged(false);
    await exiting;
    expect(controller.isFullScreen.value, isFalse);
    expect(controller.focusSignal.value, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets('player shortcuts recover from empty scopes and respect active overlays and routes', (tester) async {
    tester.view.physicalSize = const Size(1400, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Get.put(AppSettingService()..pref = _Preferences());
    addTearDown(Get.reset);
    final controller = PlayerController()..player = _Player(_NativePlayer());
    controller.currentVideo.value = Videos(videoCode: '', title: 'Test', videoPath: '');
    controller.infoAnimationController = AnimationController(vsync: tester);
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
      navigatorKey: navigator,
      home: Scaffold(body: PlayerControls(controller: controller, videoState: VideoState())),
    ));
    await tester.pumpAndSettle();

    for (var i = 0; i < 3; i++) {
      FocusManager.instance.primaryFocus!.unfocus();
      await tester.pumpAndSettle();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
      await tester.sendKeyEvent(LogicalKeyboardKey.comma);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(Overlayment.count, 1);
      controller.requestFocusOnPlayer();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(Overlayment.count, 0);
    }

    final inputFocus = FocusNode();
    final input = TextEditingController();
    WidgetsBinding.instance.scheduleFrame();
    final panel = OverPanel(
      actions: OverlayActions(onReady: () async => inputFocus.requestFocus()),
      child: TextField(autofocus: true, focusNode: inputFocus, controller: input),
    );
    unawaited(Overlayment.show(panel, context: navigator.currentContext));
    await tester.pumpAndSettle();
    controller.requestFocusOnPlayer();
    controller.isPlaying.value = true;
    controller.isPlaying.value = false;
    await tester.pumpAndSettle();
    expect(inputFocus.hasFocus, isTrue);
    await tester.enterText(find.byType(TextField), 'search');
    expect(input.text, 'search');
    unawaited(Overlayment.dismiss(panel));
    await tester.pumpAndSettle();
    inputFocus.dispose();
    input.dispose();

    unawaited(navigator.currentState!.push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: TextField(autofocus: true)))));
    await tester.pumpAndSettle();
    final routeFocus = FocusManager.instance.primaryFocus;
    controller.requestFocusOnPlayer();
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus, same(routeFocus));
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.comma);
    await tester.pumpAndSettle();
    expect(Overlayment.count, 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    // A second player route must own focus while it is visible.
    unawaited(navigator.currentState!.push(MaterialPageRoute<void>(
      builder: (_) => Scaffold(body: PlayerControls(controller: controller, videoState: VideoState())),
    )));
    await tester.pumpAndSettle();
    controller.requestFocusOnPlayer();
    await tester.pumpAndSettle();
    expect(ModalRoute.of(FocusManager.instance.primaryFocus!.context!)!.isCurrent, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.comma);
    await tester.pumpAndSettle();
    expect(Overlayment.count, 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    navigator.currentState!.pop();
    controller.requestFocusOnPlayer();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.comma);
    await tester.pumpAndSettle();
    expect(Overlayment.count, 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    controller.requestFocusOnPlayer();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    controller.infoAnimationController.dispose();
    expect(tester.takeException(), isNull);
  });

  testWidgets('adjustments overlay updates controls and restores player shortcuts on dismiss', (tester) async {
    tester.view.physicalSize = const Size(1400, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Get.put(AppSettingService()..pref = _Preferences());
    addTearDown(Get.reset);
    await AppPref.setPlayerCustomAdjustment({});
    final native = _NativePlayer();
    final controller = PlayerController()..player = _Player(native);
    controller.currentVideo.value = Videos(videoCode: '', title: 'Test', videoPath: '');
    controller.infoAnimationController = AnimationController(vsync: tester);

    final showControls = ValueNotifier(true);
    addTearDown(showControls.dispose);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: ValueListenableBuilder<bool>(
      valueListenable: showControls,
      builder: (context, visible, child) => visible ? PlayerControls(controller: controller, videoState: VideoState()) : const SizedBox.shrink(),
    ))));
    Future<void> rotateWithShortcuts() async {
      await tester.sendKeyDownEvent((defaultTargetPlatform == TargetPlatform.macOS ? LogicalKeyboardKey.metaLeft : LogicalKeyboardKey.controlLeft));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyUpEvent((defaultTargetPlatform == TargetPlatform.macOS ? LogicalKeyboardKey.metaLeft : LogicalKeyboardKey.controlLeft));
      await tester.pumpAndSettle();
      expect(native.commands, [
        ['cycle-values', 'video-rotate', '0', '270', '180', '90'],
        ['cycle-values', 'video-rotate', '0', '90', '180', '270'],
      ]);
      native.commands.clear();
    }
    await tester.pumpAndSettle();
    await rotateWithShortcuts();
    await tester.sendKeyEvent(LogicalKeyboardKey.comma);
    await tester.pumpAndSettle();
    expect(Overlayment.count, 1);
    await rotateWithShortcuts();
    final brightnessSlider = find.descendant(
      of: find.ancestor(of: find.text('Brightness'), matching: find.byType(Column)).first,
      matching: find.byType(Slider),
    );
    expect(tester.widget<CupertinoButton>(find.widgetWithText(CupertinoButton, 'Load preset')).onPressed, isNull);
    expect(find.text('Flat').hitTestable(), findsOneWidget);
    await tester.tap(find.text('Cinematic'));
    await tester.pumpAndSettle();
    expect(tester.widget<Slider>(brightnessSlider).value, double.parse(native.properties['brightness']!));
    await tester.drag(brightnessSlider, const Offset(40, 0));
    await tester.pumpAndSettle();
    expect(tester.widget<Slider>(brightnessSlider).value.round(), int.parse(native.properties['brightness']!));
    final savedBrightness = tester.widget<Slider>(brightnessSlider).value;
    await tester.tap(find.text('Save preset'));
    await tester.pumpAndSettle();
    expect(find.text('Update preset'), findsOneWidget);
    expect(find.text('Custom preset saved'), findsOneWidget);
    await tester.tap(find.text('Vivid'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Load preset'));
    await tester.pumpAndSettle();
    expect(tester.widget<Slider>(brightnessSlider).value, savedBrightness);
    expect(find.text('Saved preset loaded'), findsOneWidget);
    await tester.tap(find.byTooltip('Rotate right 90°'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byTooltip('Rotate left 90°'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(native.commands, [
      ['cycle-values', 'video-rotate', '0', '90', '180', '270'],
      ['cycle-values', 'video-rotate', '0', '270', '180', '90'],
    ]);
    final flipRow = find.widgetWithText(Row, 'Flip Horizontal');
    final flipToggle = find.descendant(of: flipRow, matching: find.byType(CupertinoSwitch));
    expect(tester.getTopLeft(flipRow).dy, greaterThan(tester.getTopLeft(find.text('Rotation')).dy));
    await tester.ensureVisible(flipToggle);
    await tester.tap(flipToggle);
    await tester.pumpAndSettle();
    final shader = File(native.properties['glsl-shaders']!);
    expect(native.commands.last, ['change-list', 'glsl-shaders', 'append', shader.path]);
    expect(shader.readAsStringSync(), contains('//!HOOK OUTPUT'));
    expect(tester.widget<CupertinoSwitch>(flipToggle).value, isTrue);
    await tester.tap(flipToggle);
    await tester.pumpAndSettle();
    expect(native.commands.last, ['change-list', 'glsl-shaders', 'remove', shader.path]);
    expect(tester.widget<CupertinoSwitch>(flipToggle).value, isFalse);
    native.rejectFlip = true;
    await tester.tap(flipToggle);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Failed to flip video'), findsOneWidget);
    expect(tester.widget<CupertinoSwitch>(flipToggle).value, isFalse);
    native.rejectFlip = false;
    final flipCommand = native.flipCommand = Completer<void>();
    await tester.tap(flipToggle);
    await tester.pumpAndSettle();
    expect(controller.horizontalFlip.isChanging.value, isTrue);
    await tester.ensureVisible(find.byTooltip('Reset'));
    await tester.tap(find.byTooltip('Reset'));
    await tester.pump();
    flipCommand.complete();
    await tester.pump(const Duration(milliseconds: 400));
    expect(native.properties['video-rotate'], '0');
    expect(tester.widget<CupertinoSwitch>(flipToggle).value, isFalse);
    native.failRotation = true;
    await tester.tap(find.byTooltip('Rotate right 90°'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Failed to rotate video'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.comma);
    await tester.pumpAndSettle();
    expect(Overlayment.count, 0);
    await tester.sendKeyEvent(LogicalKeyboardKey.comma);
    await tester.pumpAndSettle();
    expect(Overlayment.count, 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(Overlayment.count, 0);
    await tester.sendKeyEvent(LogicalKeyboardKey.comma);
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(20, 600));
    await tester.pumpAndSettle();
    expect(Overlayment.count, 0);
    await tester.sendKeyEvent(LogicalKeyboardKey.comma);
    await tester.pumpAndSettle();
    showControls.value = false;
    await tester.pumpAndSettle();
    expect(Overlayment.count, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    await controller.onClose();
    expect(shader.existsSync(), isFalse);
  }, variant: TargetPlatformVariant({TargetPlatform.macOS, TargetPlatform.linux}));
}
