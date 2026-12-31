import 'dart:io';

import 'package:path/path.dart' as p;

class MoveCancelled implements Exception {}

abstract class VideoFileMover {
  static const _chunkSize = 4 * 1024 * 1024;

  /// Subtitles named after the video, such as `name.srt` or `name.en.srt`.
  static Future<List<String>> sidecarSubtitles(String videoPath) async {
    final name = RegExp.escape(p.basenameWithoutExtension(videoPath));
    final pattern = RegExp('^$name(\\.[a-z]{2,3}(-\\d+)?)?\\.(srt|vtt|ass|ssa)\$', caseSensitive: false);
    return [
      await for (final entry in Directory(p.dirname(videoPath)).list())
        if (entry is File && pattern.hasMatch(p.basename(entry.path))) entry.path,
    ];
  }

  /// Moves a file without ever overwriting the target.
  static Future<void> move(String from, String to, {void Function(int bytes)? onProgress, bool Function()? cancelled}) async {
    await _ensureFree(to);
    try {
      await File(from).rename(to);
    } on FileSystemException catch (e) {
      // EXDEV on macOS/Linux, ERROR_NOT_SAME_DEVICE on Windows
      if (e.osError?.errorCode != (Platform.isWindows ? 17 : 18)) rethrow;
      await copyThenDelete(from, to, onProgress: onProgress, cancelled: cancelled);
    }
  }

  static Future<void> copyThenDelete(String from, String to, {void Function(int bytes)? onProgress, bool Function()? cancelled}) async {
    // The .part suffix keeps library scans away from the unfinished copy.
    final partial = File('$to.kuraku-move.part');
    try {
      final input = await File(from).open();
      try {
        final output = await partial.open(mode: FileMode.write);
        try {
          var copied = 0;
          while (true) {
            if (cancelled?.call() ?? false) throw MoveCancelled();
            final chunk = await input.read(_chunkSize);
            if (chunk.isEmpty) break;
            await output.writeFrom(chunk);
            onProgress?.call(copied += chunk.length);
          }
          await output.flush();
        } finally {
          await output.close();
        }
      } finally {
        await input.close();
      }

      if (await partial.length() != await File(from).length()) {
        throw FileSystemException('Copied file is incomplete', to);
      }
      await partial.setLastModified(await File(from).lastModified());
      await _ensureFree(to);
      await partial.rename(to);
    } catch (_) {
      if (await partial.exists()) await partial.delete();
      rethrow;
    }

    try {
      await File(from).delete();
    } catch (_) {
      await File(to).delete();
      rethrow;
    }
  }

  static Future<void> _ensureFree(String path) async {
    if (await FileSystemEntity.type(path) != FileSystemEntityType.notFound) {
      throw FileSystemException('A file with the same name already exists', path);
    }
  }
}
