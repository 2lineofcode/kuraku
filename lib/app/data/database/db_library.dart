import 'package:ex_kit/ex.dart';
import 'package:get/get.dart';
import 'package:sqflite/sqflite.dart';
import 'package:uuid/v4.dart';

import '../../core/app_logging.dart';
import '../../utils/video_file_identity.dart';
import '../models/library_entity.dart';
import '../models/videos_entity.dart';
import '_init_db.dart';
import 'db_videos.dart';
import 'package:path/path.dart' as p;
import '../../core/app_translations.dart';

mixin DBLibrary {
  static Database get _db => Get.find<DBService>().dbMain;
  static const _tableName = 'library';

  static List<Library> _toLibraries(List<Map<String, dynamic>> maps) {
    return List.generate(maps.length, (index) => Library.fromJson(maps[index]));
  }

  static Future<bool> add(Library library, {DatabaseExecutor? executor}) async {
    if ((library.rootFolder ?? '').trim().isEmpty) return false;
    library.id = UuidV4().generate();
    library.createdAt = library.updatedAt = DateTime.now().toStringEx();
    library.totalVideo ??= 0;
    library.alias ??= '';
    try {
      await (executor ?? _db).insert(_tableName, library.toJson());
      return true;
    } on DatabaseException catch (error) {
      if (!error.isUniqueConstraintError('library.root_folder')) rethrow;
      AppLog.logW('Failed add library, duplicate root folder');
      return false;
    }
  }

  static Future<void> update(Library library, {DatabaseExecutor? executor}) async {
    if ((library.rootFolder ?? '').trim().isEmpty) throw ArgumentError('Library root is required');
    final now = DateTime.now().toStringEx();
    final values = library.toJson()..['updated_at'] = now;
    final changed = await (executor ?? _db).update(_tableName, values, where: 'id = ?', whereArgs: [library.id]);
    if (changed == 0) throw StateError('Library no longer exists');
    library.updatedAt = now;
  }

  /// Records files that were moved (old path to new path) or disappeared.
  static Future<List<Map<String, String>>> applyFileMoves(Map<String, String?> ids, Map<String, String> paths,
      {List<String> missing = const []}) async {
    final libraries = await getAll();
    final roots = libraries.map((library) => library.rootFolder ?? '').where((root) => root.isNotEmpty).toList()
      ..sort((a, b) => b.length.compareTo(a.length));
    final moves = <Map<String, String>>[];
    for (final entry in paths.entries) {
      final existing = await DBVideos.getByVideoPath(entry.value);
      if (existing != null && existing.id != ids[entry.key]) {
        throw StateError('The destination is already in the library: @{value}'.trNamed({'value': entry.value}));
      }
      moves.add({
        'oldPath': entry.key,
        'newPath': entry.value,
        'newRoot': roots.firstWhere((root) => p.isWithin(root, entry.value), orElse: () => p.dirname(entry.value)),
      });
    }
    final snapshots = <Library>[];
    for (final library in libraries) {
      final previous = library.videos ?? <String>[];
      final next = previous.where((path) => !paths.containsKey(path) && !missing.contains(path)).toSet();
      next.addAll(moves.where((move) => move['newRoot'] == library.rootFolder).map((move) => move['newPath']!));
      if (next.length == previous.length && next.containsAll(previous)) continue;
      library.videos = next.toList();
      library.totalVideo = next.length;
      snapshots.add(library);
    }
    await commitScan(snapshots, moves: moves);
    return moves;
  }

  static Future<int> commitScan(List<Library> snapshots, {
    List<Videos> additions = const [], List<Map<String, String>> moves = const [],
    Map<String, FileIdentity> identities = const {},
    Map<String, String> pathRoots = const {},
    List<Videos> hide = const [],
    DatabaseExecutor? executor,
  }) async {
    final copies = snapshots.map((library) => Library.fromJson(library.toJson())..id = library.id).toList();
    Future<int> commit(DatabaseExecutor txn) async {
      for (final library in copies) {
        if ((library.id ?? '').isEmpty) {
          if (!await add(library, executor: txn)) throw StateError('Library root is already registered');
        } else {
          await update(library, executor: txn);
        }
      }
      final moved = await DBVideos.moveVideoPaths(moves, executor: txn);
      await DBVideos.addBulk(additions, executor: txn);
      for (final video in hide) {
        await txn.update('videos', {'is_deleted': 1, 'auto_hidden': 1},
          where: 'id = ? AND video_path = ? AND is_deleted = 0', whereArgs: [video.id, video.videoPath]);
      }
      for (final entry in identities.entries) {
        final identity = entry.value;
        await txn.rawInsert('''
          INSERT INTO video_file_identity(video_id, filesize, modified_at, fingerprint)
          SELECT id, ?, ?, ? FROM videos WHERE video_path = ?
          ON CONFLICT(video_id) DO UPDATE SET
            filesize = excluded.filesize, modified_at = excluded.modified_at, fingerprint = excluded.fingerprint
        ''', [identity.size, identity.modifiedAt, identity.fingerprint, entry.key]);
        await txn.rawUpdate('''
          UPDATE videos SET filesize = ?, root_path = COALESCE(?, root_path),
            is_deleted = CASE WHEN auto_hidden = 1 THEN 0 ELSE is_deleted END, auto_hidden = 0
          WHERE video_path = ?
        ''', [identity.size, pathRoots[entry.key], entry.key]);
      }
      return moved;
    }
    final moved = executor == null ? await _db.transaction(commit) : await commit(executor);
    for (var i = 0; i < snapshots.length; i++) {
      snapshots[i].id = copies[i].id;
      snapshots[i].createdAt = copies[i].createdAt;
      snapshots[i].updatedAt = copies[i].updatedAt;
    }
    return moved;
  }

  // Older scans hid the entire drive. Only restore paths present in its last successful snapshot.
  static Future<bool> restoreOfflineSnapshot(Iterable<String> roots) async {
    if (roots.isEmpty) return false;
    return _db.transaction((txn) async {
      var count = 0;
      for (final root in roots) {
        count += await txn.rawUpdate('''
          UPDATE videos SET is_deleted = 0, auto_hidden = 0
          WHERE root_path = ? AND auto_hidden = 1 AND video_path IN (
            SELECT file.value FROM library, json_each(library.videos) AS file WHERE library.root_folder = ?
          )
        ''', [root, root]);
      }
      return count > 0;
    });
  }

  static Future<void> delete(Library library) async {
    await _db.delete(_tableName, where: 'id = ?', whereArgs: [library.id]);
  }

  static Future<void> deleteWithVideos(Library library) async {
    await _db.transaction((txn) async {
      final current = await txn.query(_tableName, where: 'id = ?', whereArgs: [library.id]);
      if (current.isEmpty) return;
      await txn.delete('videos', where: 'root_path = ?', whereArgs: [current.single['root_folder']]);
      await txn.delete(_tableName, where: 'id = ?', whereArgs: [library.id]);
    });
  }

  static Future<List<Library>> getAll() async {
    final List<Map<String, dynamic>> maps = await _db.query(_tableName);
    return _toLibraries(maps);
  }

  static Future<List<Library>> getByID(String id) async {
    final List<Map<String, dynamic>> maps = await _db.query(_tableName, where: 'id = ?', whereArgs: [id]);
    return _toLibraries(maps);
  }

  static Future<List<Library>> getByRootFolder(String rootFolder) async {
    final List<Map<String, dynamic>> maps = await _db.query(_tableName, where: 'root_folder = ?', whereArgs: [rootFolder]);
    return _toLibraries(maps);
  }

  static Future<int> getCount() async {
    final maps = await _db.rawQuery('SELECT COUNT(*) AS total FROM $_tableName');
    return maps.isNotEmpty ? (maps.first['total'] as int? ?? 0) : 0;
  }

  static Future<void> deleteAll() async => await _db.delete(_tableName);
}
