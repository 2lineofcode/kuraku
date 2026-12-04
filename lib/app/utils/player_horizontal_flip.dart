import 'dart:io';

import 'package:get/get.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path/path.dart';

import '../core/app_logging.dart';

class PlayerHorizontalFlip {
  final isEnabled = false.obs;
  final isChanging = false.obs;
  Directory? _shaderDirectory;
  Future<void> _update = Future<void>.value();

  Future<void> get pendingUpdate => _update;

  Future<void> setEnabled(PlatformPlayer? platform, bool enabled) {
    if (platform is! NativePlayer || isChanging.value || isEnabled.value == enabled) return _update;
    isChanging.value = true;
    return _update = _update.then((_) async {
      try {
        final directory = _shaderDirectory ??= Directory.systemTemp.createTempSync('kuraku_flip_');
        final shader = File(join(directory.path, 'horizontal_flip.glsl'));
        if (enabled && !shader.existsSync()) {
          shader.writeAsStringSync('''
//!HOOK OUTPUT
//!BIND HOOKED
vec4 hook() { return HOOKED_tex(vec2(1.0 - HOOKED_pos.x, HOOKED_pos.y)); }
''');
        }
        // Flip the rendered image after rotation, without a decoder filter.
        await platform.command(['change-list', 'glsl-shaders', enabled ? 'append' : 'remove', shader.path]);
        isEnabled.value = (await platform.getProperty('glsl-shaders')).contains(shader.path);
      } catch (e) {
        AppLog.logW('Horizontal flip failed: $e');
      } finally {
        isChanging.value = false;
      }
    });
  }

  void dispose() {
    try { _shaderDirectory?.deleteSync(recursive: true); }
    catch (e) { AppLog.logW('Failed to clean up horizontal flip shader: $e'); }
  }
}
