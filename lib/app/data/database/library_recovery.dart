import 'dart:io';

import 'package:get/get.dart';
import 'package:path/path.dart' as p;

import '../../utils/helper_file_picker.dart';
import '../../utils/video_file_identity.dart';
import '../models/videos_entity.dart';
import '_init_db.dart';
import 'db_library.dart';
import 'db_videos.dart';
import 'library_availability.dart';

typedef RecoveryMatch = ({Videos source, String path, FileIdentity identity, String? destinationId, bool verified});

class LibraryRecovery {
  final matches = <RecoveryMatch>[];
  final candidates = <String, List<RecoveryMatch>>{};

  static Future<bool> replaced(String path) async {
    final rows = await Get.find<DBService>().dbMain.rawQuery('''
      SELECT i.filesize, i.modified_at, i.fingerprint, v.auto_hidden FROM video_file_identity i
      JOIN videos v ON v.id = i.video_id WHERE v.video_path = ?
    ''', [path]);
    if (rows.isEmpty) return false;
    return differs(path, rows.single, hidden: rows.single['auto_hidden'] == 1);
  }

  static Future<bool> differs(String path, Map<String, Object?> row, {required bool hidden}) async {
    final cached = (size: row['filesize'] as int, modifiedAt: row['modified_at'] as int,
      fingerprint: row['fingerprint'] as String);
    final current = await VideoFileIdentity.read(path, cached: hidden ? null : cached);
    return current != null && (current.size != cached.size || current.fingerprint != cached.fingerprint);
  }

  static Future<Map<String, String>> _keys() async {
    final rows = await Get.find<DBService>().dbMain.query('video_file_identity');
    return {for (final row in rows) row['video_id'] as String: '${row['filesize']}:${row['fingerprint']}'};
  }

  static Future<LibraryRecovery> search({String? folder, Videos? video, String? file, String? sourceRoot}) async {
    final result = LibraryRecovery();
    final keys = await _keys();
    final rows = await Get.find<DBService>().dbMain.query('videos',
      columns: ['id', 'video_path', 'root_path', 'filesize', 'is_deleted', 'auto_hidden']);
    final deleted = rows.where((row) => row['is_deleted'] == 1 && row['auto_hidden'] != 1).map((row) => row['id']).toSet();
    final stored = rows.map(Videos.fromJson).toList();
    final byPath = {for (final item in stored) item.videoPath!: item};
    final sources = <Videos>[];
    final owners = <String, int>{};
    for (final item in stored) {
      final key = keys[item.id];
      if (video != null && item.id != video.id && key != keys[video.id]) continue;
      if (await File(item.videoPath!).exists() &&
          (video == null || item.id != video.id || !await replaced(item.videoPath!))) continue;
      if (key != null) owners[key] = (owners[key] ?? 0) + 1;
      if (deleted.contains(item.id) || video != null && item.id != video.id) continue;
      if (sourceRoot != null && sourceRoot != item.rootPath) continue;
      if (video == null && (LibraryAvailability.offline(item.videoPath!) || !await Directory(item.rootPath!).exists())) continue;
      sources.add(item);
    }
    if (sources.isEmpty) return result;
    final paths = <String>{};
    if (file != null) {
      paths.add(file);
    } else if (folder != null) {
      paths.addAll((await HelperFilePicker.scanFolderAndSubFolder(folder))!.videos!);
    } else {
      for (final library in await DBLibrary.getAll()) {
        paths.addAll(library.videos ?? const []);
      }
    }
    final sizes = sources.map((item) => item.filesize).toSet();
    final destinations = <String, List<String>>{};
    final identities = <String, FileIdentity>{};
    for (final path in paths) {
      if (video?.videoPath == path) continue;
      if (!HelperFilePicker.isSupportedVideoPath(path) || HelperFilePicker.isTemporaryDownloadPath(path)) continue;
      if (deleted.contains(byPath[path]?.id) || LibraryAvailability.offline(path)) continue;
      final stat = await File(path).stat();
      if (file == null && !sizes.contains(stat.size) && !sizes.contains(0) && !sizes.contains(null)) continue;
      final identity = await VideoFileIdentity.read(path);
      if (identity == null) continue;
      final previous = keys[byPath[path]?.id];
      if (previous != null && previous != '${identity.size}:${identity.fingerprint}') continue;
      identities[path] = identity;
      destinations.putIfAbsent('${identity.size}:${identity.fingerprint}', () => []).add(path);
    }
    for (final source in sources) {
      final key = keys[source.id];
      final options = key == null ? identities.keys.where((path) =>
        (file != null || p.basename(path) == p.basename(source.videoPath!)) &&
        ((source.filesize ?? 0) == 0 || source.filesize == identities[path]!.size) && !byPath.containsKey(path))
        : destinations[key] ?? const <String>[];
      for (final path in options) {
        final match = (source: source, path: path, identity: identities[path]!,
          destinationId: byPath[path]?.id, verified: key != null);
        if (key != null && owners[key] == 1 && options.length == 1) {
          result.matches.add(match);
        } else {
          result.candidates.putIfAbsent(source.videoPath!, () => []).add(match);
        }
      }
    }
    return result;
  }

  static Future<void> reconnect(List<RecoveryMatch> selected) async {
    if (selected.isEmpty) return;
    final libraries = await DBLibrary.getAll();
    libraries.sort((a, b) => b.rootFolder!.length.compareTo(a.rootFolder!.length));
    final sources = <String>{};
    final moves = <Map<String, String>>[];
    final identities = <String, FileIdentity>{};
    final changed = <String>{};
    final keys = await _keys();
    for (final match in selected) {
      final source = match.source;
      final path = match.path;
      final key = keys[source.id];
      if (!sources.add(source.id!) || identities.containsKey(path) || LibraryAvailability.offline(path)
          || await File(source.videoPath!).exists() && !await replaced(source.videoPath!)
          || await VideoFileIdentity.read(path) != match.identity
          || key != null && key != '${match.identity.size}:${match.identity.fingerprint}') {
        throw StateError('Files changed. Search again.');
      }
      final root = libraries.map((item) => item.rootFolder!).firstWhere(
        (root) => p.isWithin(root, path), orElse: () => p.dirname(path));
      moves.add({'id': source.id!, 'oldPath': source.videoPath!, 'newPath': path, 'newRoot': root,
        if (match.destinationId != null) 'destinationId': match.destinationId!});
      identities[path] = match.identity;
      changed.addAll([source.rootPath!, root]);
    }
    final oldPaths = moves.map((move) => move['oldPath']).toSet();
    final snapshots = libraries.where((library) => changed.contains(library.rootFolder)).toList();
    for (final library in snapshots) {
      final paths = {...?library.videos}..removeAll(oldPaths);
      paths.addAll(moves.where((move) => move['newRoot'] == library.rootFolder).map((move) => move['newPath']!));
      library.videos = paths.toList();
      library.totalVideo = paths.length;
    }
    await Get.find<DBService>().dbMain.transaction((txn) async {
      for (final move in moves) {
        final path = move['newPath']!;
        final identity = identities[path]!;
        if (LibraryAvailability.offline(path) || await VideoFileIdentity.read(path, cached: identity) != identity) {
          throw StateError('Files changed. Search again.');
        }
        final rows = await txn.query('videos', columns: ['is_deleted', 'auto_hidden'], where: 'id = ? OR id = ?',
          whereArgs: [move['id'], move['destinationId']]);
        if (rows.any((row) => row['is_deleted'] != 0 && row['auto_hidden'] != 1)) throw StateError('Files changed. Search again.');
      }
      await DBLibrary.commitScan(snapshots, executor: txn, moves: moves, identities: identities);
    });
    DBVideos.revision.value++;
  }
}
