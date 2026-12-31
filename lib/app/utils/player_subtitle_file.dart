import 'dart:io';

import 'package:get/get.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path/path.dart';

Future<void> selectPlayerSubtitleTrack(Player player, SubtitleTrack track) {
  final platform = player.platform;
  if (platform is! NativePlayer) return player.setSubtitleTrack(track);

  final playlist = player.state.playlist;
  return NativePlayer.lock.synchronized(() async {
    if (identical(playlist, player.state.playlist)) await _selectNativeSubtitleTrack(platform, track);
  });
}

Future<double> readSubtitleDelay(Player player) async {
  final platform = player.platform;
  if (platform is! NativePlayer) return 0;
  return double.tryParse(await platform.getProperty('sub-delay')) ?? 0;
}

/// Positive values show subtitles later. A null [delta] resets the delay.
Future<double> shiftSubtitleDelay(Player player, double? delta) async {
  final platform = player.platform;
  if (platform is! NativePlayer) return 0;
  final value = delta == null ? 0.0 : ((await readSubtitleDelay(player) + delta) * 10).round() / 10;
  await platform.setProperty('reset-on-next-file', 'sub-delay');
  await platform.setProperty('sub-delay', value.toStringAsFixed(1));
  return value;
}

String formatSubtitleDelay(double value) => '${value > 0 ? '+' : ''}${value.toStringAsFixed(1)}s';

Future<void> selectSubtitleFile(Player player, File file) async {
  final platform = player.platform;
  final uri = file.uri.toString();
  final title = basename(file.path);
  if (platform is! NativePlayer) {
    await player.setSubtitleTrack(SubtitleTrack.uri(uri, title: title));
    return;
  }

  final playlist = player.state.playlist;
  await NativePlayer.lock.synchronized(() async {
    if (!identical(playlist, player.state.playlist)) return;
    final previousCount = int.tryParse(await platform.getProperty('track-list/count')) ?? 0;
    var track = await _findSubtitleFile(platform, file, 0, previousCount);
    if (track == null) {
      // media_kit logs mpv command errors without throwing.
      await platform.command(['sub-add', uri, 'auto', title]);
      final count = int.tryParse(await platform.getProperty('track-list/count')) ?? 0;
      track = await _findSubtitleFile(platform, file, previousCount, count);
    }
    if (track == null) throw FileSystemException('Could not read subtitle file'.tr, file.path);
    await _selectNativeSubtitleTrack(platform, track);
  });
}

Future<SubtitleTrack?> _findSubtitleFile(NativePlayer platform, File file, int start, int count) async {
  final path = normalize(file.absolute.path);
  final uri = file.uri.toString();
  for (var index = start; index < count; index++) {
    final external = await platform.getProperty('track-list/$index/external-filename');
    if (external != uri && normalize(external) != path) continue;
    if (await platform.getProperty('track-list/$index/type') != 'sub') continue;
    final id = await platform.getProperty('track-list/$index/id');
    if (int.tryParse(id) != null) return SubtitleTrack(id, basename(file.path), null);
  }
  return null;
}

Future<void> _selectNativeSubtitleTrack(NativePlayer platform, SubtitleTrack track) async {
  if (platform.state.track.subtitle == track) return;
  final previous = platform.state.subtitle;
  await platform.setSubtitleTrack(track, synchronized: false);

  // media_kit clears every cue on selection, but mpv only emits changes in text.
  const properties = ['sub-text', 'secondary-sub-text'];
  for (var index = 0; index < properties.length; index++) {
    if (previous[index].isEmpty || (index == 0 && track.id == 'no')) continue;
    final text = await platform.getProperty(properties[index]);
    if (text != previous[index] || platform.state.subtitle[index].isNotEmpty) continue;
    final subtitle = [...platform.state.subtitle]..[index] = text;
    platform.state = platform.state.copyWith(subtitle: subtitle);
    if (!platform.subtitleController.isClosed) platform.subtitleController.add(subtitle);
  }
}
