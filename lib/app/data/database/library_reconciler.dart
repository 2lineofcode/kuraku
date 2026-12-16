import 'dart:io';

import 'package:get/get.dart';

import '../../utils/video_file_identity.dart';
import '../models/library_entity.dart';
import '../models/videos_entity.dart';
import '_init_db.dart';
import 'db_library.dart';
import 'library_health_check.dart';

typedef LibraryScanResult = ({int added, int moved, int missing, bool changed, bool retry});

mixin LibraryReconciler {
  static final _absentSince = Expando<Map<String, DateTime>>();

  static Future<LibraryScanResult> reconcile(List<Library> snapshots, {
    DateTime? now,
    required Future<List<Videos>> Function(Library) prepareVideos,
  }) async {
    final db = Get.find<DBService>().dbMain;
    final rows = await db.query('videos', columns: ['id', 'root_path', 'video_path', 'is_deleted', 'auto_hidden']);
    final hidden = rows.where((row) => row['auto_hidden'] == 1).map((row) => row['id']).toSet();
    final deleted = rows.where((row) => row['is_deleted'] == 1 && row['auto_hidden'] != 1).map((row) => row['id']).toSet();
    final stored = rows.map(Videos.fromJson).toList();
    final previousLibraries = {for (final library in await DBLibrary.getAll()) library.id: library};
    final byPath = {for (final video in stored) video.videoPath!: video};
    final cached = <String, FileIdentity>{};
    for (final row in await db.query('video_file_identity')) {
      cached[row['video_id'] as String] = (size: row['filesize'] as int,
        modifiedAt: row['modified_at'] as int, fingerprint: row['fingerprint'] as String);
    }
    final roots = snapshots.map((library) => library.rootFolder!).toSet();
    final paths = <String, String>{};
    final sorted = List<Library>.from(snapshots)
      ..sort((a, b) => a.rootFolder!.length.compareTo(b.rootFolder!.length));
    for (final library in sorted) {
      for (final path in library.videos ?? <String>[]) { paths[path] = library.rootFolder!; }
    }

    final identities = <String, FileIdentity>{};
    var retry = false;
    for (final path in paths.keys) {
      final id = byPath[path]?.id;
      final identity = await VideoFileIdentity.read(path, cached: hidden.contains(id) ? null : cached[id]);
      if (identity == null) { retry = true; continue; }
      identities[path] = identity;
    }

    // Only successful scans can establish that a source is missing; offline roots never match.
    final missing = <Videos>[];
    for (final video in stored) {
      if (roots.contains(video.rootPath) && !paths.containsKey(video.videoPath)
          && !await File(video.videoPath!).exists()) missing.add(video);
    }
    final activeMissing = missing.where((video) => !deleted.contains(video.id) && !hidden.contains(video.id)).length;
    final missingByIdentity = <String, List<Videos>>{};
    final liveByIdentity = <String, List<String>>{};
    String key(FileIdentity identity) => '${identity.size}:${identity.fingerprint}';
    for (final video in missing) {
      final identity = cached[video.id];
      if (identity != null) missingByIdentity.putIfAbsent(key(identity), () => []).add(video);
    }
    for (final entry in identities.entries) {
      liveByIdentity.putIfAbsent(key(entry.value), () => []).add(entry.key);
    }
    final moves = <Map<String, String>>[];
    final movedPaths = <String>{};
    for (final entry in missingByIdentity.entries) {
      final destinations = liveByIdentity[entry.key];
      if (entry.value.length != 1 || destinations == null || destinations.length != 1) continue;
      // An unscanned duplicate makes this match ambiguous too.
      if (stored.any((video) => !roots.contains(video.rootPath)
          && cached[video.id] != null && key(cached[video.id]!) == entry.key)) continue;
      final source = entry.value.single;
      final destination = destinations.single;
      final target = byPath[destination];
      if (target != null && (deleted.contains(source.id) || deleted.contains(target.id))) continue;
      final prior = cached[target?.id];
      // A growing destination may be an earlier partial copy. Never merge an unrelated hidden record.
      if (prior != null && key(prior) != entry.key &&
          (hidden.contains(target?.id) || prior.size >= identities[destination]!.size)) continue;
      moves.add({
        'id': source.id!, 'oldPath': source.videoPath!, 'newPath': destination, 'newRoot': paths[destination]!,
        if (byPath[destination] != null) 'destinationId': byPath[destination]!.id!,
      });
      movedPaths.add(destination);
    }

    final additions = <Videos>[];
    for (final root in roots) {
      final pending = paths.keys.where((path) => paths[path] == root && identities.containsKey(path)
        && !byPath.containsKey(path) && !movedPaths.contains(path)).toList();
      if (pending.isNotEmpty) additions.addAll(await prepareVideos(Library(rootFolder: root, videos: pending)));
    }
    // Metadata probing and file transfers may outlive the scan. Retry stale plans without writing them.
    for (final entry in identities.entries) {
      if (await VideoFileIdentity.read(entry.key, cached: entry.value) != entry.value) {
        return (added: 0, moved: 0, missing: activeMissing, changed: false, retry: true);
      }
    }
    for (final video in missing) {
      if (await File(video.videoPath!).exists()) {
        return (added: 0, moved: 0, missing: activeMissing, changed: false, retry: true);
      }
    }
    final external = snapshots.where((library) => LibraryHealthCheck.driveRoot(library.rootFolder!) != null).toList();
    if (external.isNotEmpty && (await LibraryHealthCheck.inspect(external, [])).isNotEmpty ||
        roots.any((root) => !Directory(root).existsSync())) {
      return (added: 0, moved: 0, missing: activeMissing, changed: false, retry: true);
    }
    final absent = _absentSince[db] ??= {};
    final checkedAt = now ?? DateTime.now();
    final movedIds = moves.map((move) => move['id']).toSet();
    final pending = {for (final video in missing)
      if (!deleted.contains(video.id) && !hidden.contains(video.id) && !movedIds.contains(video.id)) video.id!: video};
    final unscanned = {for (final video in stored) if (!roots.contains(video.rootPath)) video.id};
    absent.removeWhere((id, _) => !pending.containsKey(id) && !unscanned.contains(id));
    final hide = <Videos>[];
    for (final entry in pending.entries) {
      final first = absent.putIfAbsent(entry.key, () => checkedAt);
      if (checkedAt.difference(first) >= const Duration(seconds: 5)) {
        hide.add(entry.value);
      } else {
        retry = true;
      }
    }
    // Keep the original fingerprint when unrelated content replaces a tracked path.
    final changedIdentities = Map<String, FileIdentity>.from(identities)..removeWhere((path, identity) {
      if (movedPaths.contains(path)) return false;
      final original = cached[byPath[path]?.id];
      if (original != null && key(original) != key(identity)) return true;
      if (hidden.contains(byPath[path]?.id)) return false;
      return original == identity && byPath[path]?.rootPath == paths[path];
    });
    final restoring = changedIdentities.keys.any((path) => hidden.contains(byPath[path]?.id));
    final unverified = paths.keys.where((path) => hidden.contains(byPath[path]?.id)
      && !changedIdentities.containsKey(path)).toSet();
    for (final library in snapshots) {
      if (library.videos?.any(unverified.contains) != true) continue;
      library.videos = library.videos!.where((path) => !unverified.contains(path)).toList();
      library.totalVideo = library.videos!.length;
    }
    final changed = hide.isNotEmpty || additions.isNotEmpty || moves.isNotEmpty || snapshots.any((library) {
      if (!previousLibraries.containsKey(library.id)) return true;
      final previous = (previousLibraries[library.id]?.videos ?? <String>[]).toSet();
      final current = (library.videos ?? <String>[]).toSet();
      final previousImages = (previousLibraries[library.id]?.images ?? <String>[]).toSet();
      final currentImages = (library.images ?? <String>[]).toSet();
      final previousFolders = (previousLibraries[library.id]?.subFolder ?? <String>[]).toSet();
      final currentFolders = (library.subFolder ?? <String>[]).toSet();
      return previous.length != current.length || !previous.containsAll(current)
        || previousImages.length != currentImages.length || !previousImages.containsAll(currentImages)
        || previousFolders.length != currentFolders.length || !previousFolders.containsAll(currentFolders);
    });
    if (!changed && changedIdentities.isEmpty) {
      return (added: 0, moved: 0, missing: activeMissing, changed: false, retry: retry);
    }
    final moved = await DBLibrary.commitScan(snapshots, additions: additions, moves: moves,
      identities: changedIdentities, pathRoots: paths, hide: hide);
    for (final video in hide) { absent.remove(video.id); }
    return (added: additions.length, moved: moved, missing: pending.length - hide.length, changed: changed || restoring, retry: retry);
  }
}
