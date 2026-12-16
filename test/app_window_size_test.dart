import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:kuraku/app/core/app_setting.dart';
import 'package:window_manager/legacy.dart';

class _Window extends Fake implements WindowManager {
  final calls = <Object>[];
  var size = const Size(560, 450);
  var fullscreen = false;
  var maximized = false;
  WindowOptions? startupOptions;

  @override
  Future<void> ensureInitialized() async {}

  @override
  Future<void> waitUntilReadyToShow([WindowOptions? options, VoidCallback? callback]) async {
    startupOptions = options;
  }

  @override
  Future<void> show({bool inactive = false}) async {}

  @override
  Future<void> focus() async {}

  @override
  Future<bool> isFullScreen() async {
    calls.add('isFullScreen');
    return fullscreen;
  }

  @override
  Future<bool> isMaximized() async {
    calls.add('isMaximized');
    return maximized;
  }

  @override
  Future<Size> getSize() async => size;

  @override
  Future<void> setSize(Size value, {bool animate = false}) async {
    size = value;
    calls.add(('setSize', value));
  }

  @override
  Future<void> setMinimumSize(Size value) async => calls.add(('setMinimumSize', value));

  @override
  Future<void> center({bool animate = false}) async => calls.add(('center', size));

  @override
  Future<void> unmaximize() async {
    maximized = false;
    calls.add('unmaximize');
  }

  @override
  Future<void> setFullScreen(bool value) async {
    fullscreen = value;
    calls.add(('setFullScreen', value));
  }
}

void main() {
  late _Window window;
  late AppSettingService settings;

  setUp(() {
    window = _Window();
    settings = AppSettingService(desktopWindow: window);
  });

  test('desktop startup leaves the draggable native title bar in place on macOS', () async {
    await settings.setupDesktop();
    expect(window.startupOptions, isNotNull);
    expect(window.startupOptions!.titleBarStyle, Platform.isMacOS ? isNull : TitleBarStyle.normal);
  });

  test('standalone playback expands and centers the compact window', () async {
    await settings.setupStandalonePlayerWindow();
    expect(window.size, const Size(1100, 700));
    expect(window.calls, ['isFullScreen', 'isMaximized', ('setSize', const Size(1100, 700)), ('center', const Size(1100, 700))]);
  });

  test('standalone playback preserves larger dimensions without shrinking the window', () async {
    window.size = const Size(1200, 600);
    await settings.setupStandalonePlayerWindow();
    expect(window.size, const Size(1200, 700));
    window.calls.clear();
    await settings.setupStandalonePlayerWindow();
    expect(window.calls, ['isFullScreen', 'isMaximized']);
  });

  test('standalone playback leaves fullscreen and maximized windows alone', () async {
    window.fullscreen = true;
    await settings.setupStandalonePlayerWindow();
    expect(window.calls, ['isFullScreen']);
    window.calls.clear();
    window.fullscreen = false;
    window.maximized = true;
    await settings.setupStandalonePlayerWindow();
    expect(window.calls, ['isFullScreen', 'isMaximized']);
  });

  test('returning home restores and centers the default compact window', () async {
    window.size = const Size(1100, 700);
    await settings.setupStandaloneHomeWindow();
    expect(window.size, const Size(560, 450));
    expect(window.calls.last, ('center', const Size(560, 450)));
  });

  test('returning home unmaximizes before restoring the default size', () async {
    window.maximized = true;
    window.size = const Size(1440, 850);
    await settings.setupStandaloneHomeWindow();
    expect(window.calls, ['isFullScreen', 'isMaximized', 'unmaximize', ('setSize', const Size(560, 450)), ('center', const Size(560, 450))]);
    expect(window.size, const Size(560, 450));
  });

  test('returning home exits native fullscreen before restoring compact bounds', () async {
    window.fullscreen = true;
    window.size = const Size(1440, 900);
    await settings.setupStandaloneHomeWindow();
    expect(window.calls, ['isFullScreen', ('setFullScreen', false)]);
    expect(window.size, const Size(1440, 900));
    await settings.setupStandaloneHomeWindow();
    expect(window.size, const Size(560, 450));
  });

  test('unlock expands the compact player then centers its new size', () async {
    await settings.setupLibraryWindow();
    expect(window.calls, [('setMinimumSize', const Size(746, 700)), ('setSize', const Size(746, 700)), ('center', const Size(746, 700))]);
  });

  test('unlock preserves a player window that the user has enlarged', () async {
    window.size = const Size(1000, 800);
    await settings.setupLibraryWindow();
    expect(window.size, const Size(1000, 800));
    expect(window.calls.last, ('center', const Size(1000, 800)));
  });
}
