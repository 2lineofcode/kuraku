import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:kuraku/app/data/database/_init_db.dart';
import 'package:kuraku/app/data/database/_update_db.dart';
import 'package:kuraku/app/data/database/db_library.dart';
import 'package:kuraku/app/data/database/db_playlist.dart';
import 'package:kuraku/app/data/database/db_videos.dart';
import 'package:kuraku/app/data/database/library_availability.dart';
import 'package:kuraku/app/data/database/library_health_check.dart';
import 'package:kuraku/app/data/database/library_reconciler.dart';
import 'package:kuraku/app/data/database/library_recovery.dart';
import 'package:kuraku/app/data/database/library_relocation.dart';
import 'package:kuraku/app/data/models/library_entity.dart';
import 'package:kuraku/app/data/models/videos_entity.dart';
import 'package:kuraku/app/modules/home/home_controller.dart';
import 'package:kuraku/app/modules/home/home_panel/home_panel_library.dart';
import 'package:kuraku/app/modules/home/page_search/page_search_tab.dart';
import 'package:kuraku/app/utils/helper_file_picker.dart';
import 'package:kuraku/app/utils/helper_opener.dart';
import 'package:kuraku/app/utils/video_file_identity.dart';

import 'sqlite_test_database.dart';

class _Service extends DBService {
  @override
  Future<void> onReady() async {}
}

class _Home extends HomeController {
  int refreshes = 0;
  @override
  // ignore: must_call_super
  Future<void> onInit() async {}
  @override
  void onReady() {}
  @override
  Future<void> updateFooterSummary() async {}
  @override
  Future<void> refreshVideoContent() async { refreshes++; }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SqliteTestDatabase db;
  late Directory folder;
  late Directory internal;
  late Directory external;

  setUp(() async {
    db = await SqliteTestDatabase.open();
    await DBService.onCreate(db, DBUpdate.version);
    Get.put<DBService>(_Service()..dbMain = db);
    folder = await Directory.systemTemp.createTemp('kuraku-relocate-');
    internal = Directory('${folder.path}/internal')..createSync();
    external = Directory('${folder.path}/external')..createSync();
  });
  tearDown(() async {
    await HomePanelLibrary.stopAutoRescanWatcher();
    Get.reset();
    await db.close();
    folder.deleteSync(recursive: true);
  });

  File video(Directory root, String name, {int marker = 1, int size = 12 * 1024 * 1024}) {
    final file = File('${root.path}/$name');
    final handle = file.openSync(mode: FileMode.write);
    handle.truncateSync(size);
    handle.writeByteSync(marker);
    handle.closeSync();
    return file;
  }

  Future<List<Videos>> prepare(Library library) async => [
    for (final path in library.videos ?? <String>[])
      Videos(rootPath: library.rootFolder, videoPath: path, title: 'Imported'),
  ];

  Future<LibraryScanResult> scan({List<Directory>? roots, Future<List<Videos>> Function(Library)? prepareVideos, DateTime? now}) async {
    final snapshots = <Library>[];
    for (final root in roots ?? [internal, external]) {
      final current = await DBLibrary.getByRootFolder(root.path);
      final scanned = (await HelperFilePicker.scanFolderAndSubFolder(root.path))!;
      if (current.isNotEmpty) {
        scanned.id = current.single.id;
        scanned.createdAt = current.single.createdAt;
      }
      snapshots.add(scanned);
    }
    return LibraryReconciler.reconcile(snapshots, prepareVideos: prepareVideos ?? prepare, now: now);
  }

  Future<void> seed(File file, {String id = 'original', bool fingerprint = true}) async {
    await db.execute('INSERT INTO videos(id,root_path,video_path,title,view_count,is_favorite,filesize) VALUES (?,?,?,?,9,1,?)',
      [id, file.parent.path, file.path, 'Keep title', file.lengthSync()]);
    await db.execute("INSERT OR IGNORE INTO playlist(id,name) VALUES ('p1','Keep')");
    await db.execute("INSERT INTO playlist_item VALUES ('p1',?,'created')", [id]);
    await db.execute("INSERT INTO watch_session VALUES (?,?,'TEST-001',600,'2026-10-08')", ['watch-$id', id]);
    await db.execute("INSERT INTO video_embeddings(video_id,source_text,embedding,model) VALUES (?,'Keep embedding',?,'test')",
      [id, Uint8List.fromList([0, 0, 0, 0])]);
    if (fingerprint) await scan();
  }

  Future<Library> relocationSource() async {
    for (final library in await DBLibrary.getByRootFolder(external.path)) { await DBLibrary.delete(library); }
    return (await DBLibrary.getByRootFolder(internal.path)).single;
  }


  test('targeted image rescans leave unrelated roots untouched and unchanged scans do not write', () async {
    await scan();
    final libraries = await DBLibrary.getAll();
    final home = Get.put<HomeController>(_Home()) as _Home;
    await db.update('library', {'updated_at': 'unchanged'});
    File('${external.path}/unobserved.png').writeAsStringSync('image');
    await HomePanelLibrary.doRescanAllVideoFromLibrary(libraries, roots: {internal.path}, showSummaryToast: false);
    expect((await DBLibrary.getByRootFolder(external.path)).single.images, isEmpty);
    expect((await DBLibrary.getAll()).every((library) => library.updatedAt == 'unchanged'), isTrue);
    expect(home.refreshes, 0);
    File('${internal.path}/cover.jpg').writeAsStringSync('image');
    await HomePanelLibrary.doRescanAllVideoFromLibrary(libraries, roots: {internal.path}, showSummaryToast: false);
    expect((await DBLibrary.getByRootFolder(internal.path)).single.images, ['${internal.path}/cover.jpg']);
    expect((await DBLibrary.getByRootFolder(external.path)).single.images, isEmpty);
    expect(home.refreshes, 1);
  });

  test('targeted parent scans retain ownership of registered nested roots', () async {
    final nested = Directory('${internal.path}/nested')..createSync();
    final source = video(nested, 'nested.mp4');
    await seed(source);
    await scan(roots: [internal, nested, external]);
    expect((await DBVideos.getAll()).single.rootPath, nested.path);
    Get.put<HomeController>(_Home());
    File('${internal.path}/cover.jpg').writeAsStringSync('image');
    await HomePanelLibrary.doRescanAllVideoFromLibrary(await DBLibrary.getAll(),
      roots: {internal.path}, showSummaryToast: false);
    expect((await DBVideos.getAll()).single.rootPath, nested.path);
    expect((await DBVideos.getAll()).single.id, 'original');
  });

  test('targeted destination scans expand for cross-root moves and preserve user records', () async {
    final source = video(internal, 'move.mp4');
    await seed(source);
    Get.put<HomeController>(_Home());
    final destination = source.renameSync('${external.path}/move.mp4');
    await HomePanelLibrary.doRescanAllVideoFromLibrary(await DBLibrary.getAll(),
      roots: {external.path}, showSummaryToast: false);
    final saved = (await DBVideos.getAll()).single;
    expect(saved.id, 'original');
    expect(saved.videoPath, destination.path);
    expect(saved.isFavorite, 1);
    expect(saved.viewCount, 9);
    expect(await db.query('watch_session'), hasLength(1));
    expect(await db.query('playlist_item'), hasLength(1));
    expect((await DBLibrary.getByRootFolder(internal.path)).single.videos, isEmpty);
  });

  test('image albums persist, rescan changes and preserve lists for offline folders', () async {
    final first = File('${internal.path}/first.jpg')..writeAsStringSync('image');
    await scan();
    final library = (await DBLibrary.getByRootFolder(internal.path)).single;
    expect(library.images, [first.path]);
    expect(await DBVideos.getCount(), 0);
    final home = _Home();
    Get.put<HomeController>(home);
    first.deleteSync();
    final second = File('${internal.path}/second.png')..writeAsStringSync('image');
    await HomePanelLibrary.doRescanAllVideoFromLibrary([library], showSummaryToast: false);
    expect((await DBLibrary.getByID(library.id!)).single.images, [second.path]);
    expect(home.refreshes, 1);
    internal.renameSync('${internal.path}-offline');
    await HomePanelLibrary.doRescanAllVideoFromLibrary([library], showSummaryToast: false);
    expect((await DBLibrary.getByID(library.id!)).single.images, [second.path]);
    expect(home.refreshes, 1);
  });

  test('image-only relocation replaces album paths with the destination scan', () async {
    File('${internal.path}/cover.jpg').writeAsStringSync('image');
    await scan(roots: [internal]);
    File('${external.path}/cover.jpg').writeAsStringSync('image');
    final library = (await DBLibrary.getByRootFolder(internal.path)).single;
    final preview = await LibraryRelocation.preview(library, external.path);
    expect(preview.canApply, isTrue);
    await preview.apply();
    final relocated = (await DBLibrary.getByID(library.id!)).single;
    expect(relocated.rootFolder, external.path);
    expect(relocated.images, ['${external.path}/cover.jpg']);
  });

  test('relocation preview is read-only and preserves nested, missing and soft-deleted records from an offline root', () async {
    final nested = Directory('${internal.path}/日本語 folder')..createSync();
    final source = video(nested, 'a .mp4');
    await seed(source);
    final missing = video(internal, 'missing.mp4', marker: 2);
    await seed(missing, id: 'missing');
    final deleted = video(internal, 'deleted.mp4', marker: 3);
    await seed(deleted, id: 'deleted');
    await DBVideos.delete((await DBVideos.getByVideoPath(deleted.path))!);
    final library = await relocationSource();
    final targetFolder = Directory('${external.path}/日本語 folder')..createSync();
    source.copySync('${targetFolder.path}/a .mp4');
    deleted.copySync('${external.path}/deleted.mp4');
    internal.deleteSync(recursive: true);
    final before = await db.query('videos', orderBy: 'id');
    final preview = await LibraryRelocation.preview(library, external.path);
    expect([preview.count(RelocationStatus.matched), preview.count(RelocationStatus.missing)], [2, 1]);
    expect(preview.canApply, isTrue);
    expect(await db.query('videos', orderBy: 'id'), before);
    expect((await DBLibrary.getAll()).single.rootFolder, internal.path);
    await preview.apply();
    final saved = await db.query('videos', orderBy: 'id');
    for (var i = 0; i < before.length; i++) {
      expect(saved[i], {...before[i], 'root_path': external.path,
        'video_path': (before[i]['video_path'] as String).replaceFirst(internal.path, external.path),
        'updated_at': saved[i]['updated_at']});
    }
    final relocated = (await DBLibrary.getAll()).single;
    expect([relocated.id, relocated.alias, relocated.createdAt], [library.id, library.alias, library.createdAt]);
    expect(relocated.rootFolder, external.path);
    expect(relocated.totalVideo, 2);
    expect(await db.query('playlist_item'), hasLength(3));
    expect(await db.query('watch_session'), hasLength(3));
    expect(await db.query('video_embeddings'), hasLength(3));
    expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
    expect(File('${external.path}/missing.mp4').existsSync(), isFalse);
    expect(File('${targetFolder.path}/a .mp4').existsSync(), isTrue);
  });

  test('legacy offline relocation labels path-only matches and retains all metadata', () async {
    final source = video(internal, 'a.mp4');
    await seed(source, fingerprint: false);
    final library = Library(rootFolder: internal.path, alias: 'Keep alias');
    await DBLibrary.add(library);
    source.renameSync('${external.path}/a.mp4');
    final preview = await LibraryRelocation.preview(library, external.path);
    expect(preview.entries.single.status, RelocationStatus.unverified);
    await db.execute("UPDATE videos SET view_count=15 WHERE id='original'");
    await preview.apply();
    final saved = (await DBVideos.getAll()).single;
    expect([saved.id, saved.viewCount, saved.isFavorite, saved.title], ['original', 15, 1, 'Keep title']);
    expect((await db.query('video_file_identity')).single['video_id'], 'original');
  });

  test('partial relocation preserves conflicts at their original paths', () async {
    final first = video(internal, 'first.mp4');
    final second = video(internal, 'second.mp4', marker: 2);
    await seed(first);
    final library = await relocationSource();
    first.renameSync('${external.path}/first.mp4');
    video(external, 'second.mp4', marker: 3);
    final preview = await LibraryRelocation.preview(library, external.path);
    expect(preview.partial, isTrue);
    expect(preview.canApply, isTrue);
    await preview.apply();
    expect((await DBVideos.getByID('original')).rootPath, external.path);
    expect(await DBVideos.getByVideoPath(second.path), isNotNull);
    expect(await DBLibrary.getAll(), hasLength(2));
  });

  test('batch recovery validates the whole selection and retains original IDs', () async {
    final first = video(internal, 'first.mp4');
    await seed(first);
    final second = video(internal, 'second.mp4', marker: 2);
    await seed(second, id: 'second');
    first.renameSync('${external.path}/one.mp4');
    second.renameSync('${external.path}/two.mp4');
    final result = await LibraryRecovery.search(folder: external.path);
    expect(result.matches, hasLength(2));
    video(external, 'two.mp4', marker: 3);
    await expectLater(LibraryRecovery.reconnect(result.matches), throwsStateError);
    expect((await DBVideos.getByID('original')).videoPath, first.path);
    video(external, 'two.mp4', marker: 2);
    await LibraryRecovery.reconnect((await LibraryRecovery.search(folder: external.path)).matches);
    expect((await DBVideos.getByID('original')).videoPath, '${external.path}/one.mp4');
    expect((await DBVideos.getByID('second')).viewCount, 9);
    expect(await db.query('playlist_item'), hasLength(2));
  });

  test('replacing a file at the same path keeps the original fingerprint for recovery', () async {
    final original = video(internal, 'original.mp4');
    await seed(original);
    final backup = original.renameSync('${folder.path}/backup.mp4');
    video(internal, 'original.mp4', marker: 5);
    await scan();
    expect(await LibraryRecovery.replaced(original.path), isTrue);
    final result = await LibraryRecovery.search(file: backup.path, video: await DBVideos.getByID('original'));
    await LibraryRecovery.reconnect(result.matches);
    expect((await DBVideos.getByID('original')).videoPath, backup.path);
    expect(await LibraryRecovery.replaced(backup.path), isFalse);
  });

  test('identical destinations require review and manual mismatches are rejected', () async {
    final first = video(internal, 'first.mp4');
    await seed(first);
    first.copySync('${external.path}/a.mp4');
    first.renameSync('${external.path}/b.mp4');
    final result = await LibraryRecovery.search(folder: external.path);
    expect(result.matches, isEmpty);
    expect(result.candidates[first.path], hasLength(2));
    final wrong = video(external, 'other.mp4', marker: 4);
    final manual = await LibraryRecovery.search(video: await DBVideos.getByID('original'), file: wrong.path);
    expect(manual.matches, isEmpty);
    expect(manual.candidates, isEmpty);
  });

  test('relocation blocks changed content, tracked destinations and previews without matches', () async {
    final source = video(internal, 'a.mp4');
    await seed(source);
    final library = await relocationSource();
    final empty = await LibraryRelocation.preview(library, external.path);
    expect(empty.entries.single.status, RelocationStatus.missing);
    expect(empty.canApply, isFalse);
    await expectLater(empty.apply(), throwsStateError);
    final target = video(external, 'a.mp4', marker: 2);
    final mismatch = await LibraryRelocation.preview(library, external.path);
    expect(mismatch.entries.single.reason, 'The destination content differs from the original.');
    expect(mismatch.canApply, isFalse);
    source.copySync(target.path);
    await DBVideos.addBulk([Videos(rootPath: '/other', videoPath: target.path)]);
    final collision = await LibraryRelocation.preview(library, external.path);
    expect(collision.entries.single.reason, 'The destination path is already tracked.');
    expect(collision.canApply, isFalse);
    expect((await DBLibrary.getAll()).single.rootFolder, internal.path);
    expect(await DBVideos.getAll(), hasLength(2));
  });

  test('relocation validates roots, including registered descendants and symlink aliases', () async {
    final source = video(internal, 'a.mp4');
    await seed(source);
    final library = await relocationSource();
    await expectLater(LibraryRelocation.preview(library, internal.path), throwsStateError);
    await expectLater(LibraryRelocation.preview(library, ''), throwsStateError);
    await expectLater(LibraryRelocation.preview(library, '${folder.path}/offline'), throwsA(isA<FileSystemException>()));
    final link = Link('${folder.path}/alias')..createSync(internal.path);
    await expectLater(LibraryRelocation.preview(library, link.path), throwsStateError);
    final nested = Directory('${external.path}/registered')..createSync();
    await DBLibrary.add(Library(rootFolder: nested.path));
    await expectLater(LibraryRelocation.preview(library, external.path), throwsStateError);
    await expectLater(LibraryRelocation.preview(library, '${nested.path}/child'), throwsStateError);
  });

  test('relocation rejects stale filesystem and database previews without changing the root', () async {
    final source = video(internal, 'a.mp4');
    await seed(source);
    final library = await relocationSource();
    final target = source.copySync('${external.path}/a.mp4');
    final preview = await LibraryRelocation.preview(library, external.path);
    target.setLastModifiedSync(DateTime(2030));
    await expectLater(preview.apply(), throwsStateError);
    final fresh = await LibraryRelocation.preview(library, external.path);
    await DBVideos.addBulk([Videos(rootPath: internal.path, videoPath: '${internal.path}/new.mp4')]);
    await expectLater(fresh.apply(), throwsStateError);
    expect((await DBLibrary.getAll()).single.rootFolder, internal.path);
    expect((await DBVideos.getByVideoPath(source.path))!.id, 'original');
  });

  test('a failed relocation rolls back the root, paths and identity cache together', () async {
    final source = video(internal, 'a.mp4');
    await seed(source);
    final second = video(internal, 'b.mp4', marker: 2);
    await seed(second, id: 'second');
    final library = await relocationSource();
    source.copySync('${external.path}/a.mp4');
    second.copySync('${external.path}/b.mp4');
    final preview = await LibraryRelocation.preview(library, external.path);
    final before = <String, List<Map<String, Object?>>>{};
    for (final table in ['library', 'videos', 'video_file_identity', 'playlist_item', 'watch_session', 'video_embeddings']) {
      before[table] = await db.query(table, orderBy: '1');
    }
    await db.execute("CREATE TRIGGER fail_relocation BEFORE UPDATE OF video_path ON videos WHEN OLD.id='second' BEGIN SELECT RAISE(ABORT, 'test failure'); END");
    await expectLater(preview.apply(), throwsA(isA<SqliteTestException>()));
    for (final entry in before.entries) { expect(await db.query(entry.key, orderBy: '1'), entry.value, reason: entry.key); }
    await db.execute('DROP TRIGGER fail_relocation');
    await preview.apply();
    expect((await DBLibrary.getAll()).single.rootFolder, external.path);
  });

  test('queued rescans reload relocated roots and do not undo a successful relocation', () async {
    final source = video(internal, 'a.mp4');
    await seed(source);
    final library = await relocationSource();
    source.copySync('${external.path}/a.mp4');
    final home = Get.put<HomeController>(_Home()) as _Home;
    await HomePanelLibrary.startAutoRescanWatcher();
    final preview = await LibraryRelocation.preview(library, external.path);
    final relocation = HomePanelLibrary.relocateLibrary(preview);
    final rescan = HomePanelLibrary.doRescanAllVideoFromLibrary([library], showSummaryToast: false);
    await relocation;
    await rescan;
    expect((await DBLibrary.getAll()).single.rootFolder, external.path);
    expect((await DBVideos.getAll()).single.id, 'original');
    expect((await DBVideos.getAll()).single.videoPath, '${external.path}/a.mp4');
    expect(home.refreshes, greaterThan(0));
    expect(HomePanelLibrary.canStartFileDrag, isTrue);
  });

  test('source-first move survives repeated empty scans and a renamed destination', () async {
    final source = video(internal, 'a.mp4');
    await seed(source);
    final before = (await db.query('videos')).single;
    final contents = source.readAsBytesSync();
    source.deleteSync();
    final start = DateTime.utc(2026);
    for (final seconds in [0, 2, 4]) {
      expect((await scan(now: start.add(Duration(seconds: seconds)))).missing, 1);
      expect((await db.query('videos')).single, before);
      expect(await db.query('playlist_item'), hasLength(1));
    }
    expect((await scan(now: start.add(const Duration(seconds: 5)))).changed, isTrue);
    expect(await DBVideos.getCount(), 0);
    final hidden = (await db.query('videos')).single;
    expect([hidden['is_deleted'], hidden['auto_hidden']], [1, 1]);
    expect(await DBVideos.deleteAllDeleted(), 0);
    final destination = File('${external.path}/日本語 renamed .mp4')..writeAsBytesSync(contents);
    final result = await scan();
    expect([result.added, result.moved, result.missing], [0, 1, 0]);
    final saved = (await db.query('videos')).single;
    expect([saved['is_deleted'], saved['auto_hidden']], [0, 0]);
    expect([saved['id'], saved['title'], saved['view_count'], saved['is_favorite']], ['original', 'Keep title', 9, 1]);
    expect([saved['video_path'], saved['root_path']], [destination.path, external.path]);
    expect(saved['created_at'], before['created_at']);
    expect((await db.query('watch_session')).single['video_id'], 'original');
    expect((await db.query('video_embeddings')).single['source_text'], 'Keep embedding');
    expect((await DBLibrary.getByRootFolder(internal.path)).single.videos, isEmpty);
    expect((await DBLibrary.getByRootFolder(external.path)).single.videos, [destination.path]);
    expect((await scan()).changed, isFalse);
    expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
  });

  test('returning to the same path resets the missing grace period and restores only automatic removals', () async {
    final source = video(internal, 'a.mp4');
    await seed(source);
    final start = DateTime.utc(2026);
    final away = source.renameSync('${folder.path}/away.mp4');
    await scan(now: start);
    away.renameSync(source.path);
    await scan(now: start.add(const Duration(seconds: 2)));
    source.renameSync(away.path);
    await scan(now: start.add(const Duration(seconds: 6)));
    expect(await DBVideos.getCount(), 1);
    await scan(now: start.add(const Duration(seconds: 12)));
    expect(await DBVideos.getCount(), 0);
    away.renameSync(source.path);
    expect((await scan()).changed, isTrue);
    final restored = (await DBVideos.getAll()).single;
    expect([restored.id, restored.isFavorite, restored.viewCount], ['original', 1, 9]);
    expect((await db.query('playlist_item')).single['video_id'], 'original');
    expect((await db.query('watch_session')).single['video_id'], 'original');
    await DBVideos.delete(restored);
    source.renameSync(away.path);
    await scan(now: start.add(const Duration(seconds: 15)));
    await scan(now: start.add(const Duration(seconds: 21)));
    away.renameSync(source.path);
    await scan();
    expect(await DBVideos.getCount(), 0);
    expect((await db.query('videos')).single['auto_hidden'], 0);
  });

  test('two matching copies cannot inherit the history of an automatically hidden video', () async {
    final source = video(internal, 'a.mp4');
    await seed(source);
    final away = source.renameSync('${folder.path}/away.mp4');
    final start = DateTime.utc(2026);
    await scan(now: start);
    await scan(now: start.add(const Duration(seconds: 6)));
    away.copySync('${external.path}/one.mp4');
    away.renameSync('${external.path}/two.mp4');
    expect((await scan()).moved, 0);
    final copies = await DBVideos.getAll();
    expect(copies, hasLength(2));
    expect(copies.every((copy) => copy.id != 'original' && copy.viewCount == 0 && copy.isFavorite == 0), isTrue);
    expect((await db.query('watch_session')).single['video_id'], 'original');
    final report = await LibraryHealthCheck.run();
    expect(report.where((issue) => issue.path == source.path).single.status, LibraryHealthStatus.review);
    final review = await LibraryRecovery.search();
    expect(review.matches, isEmpty);
    final choices = review.candidates[source.path]!;
    expect(choices, hasLength(2));
    await LibraryRecovery.reconnect([choices.first]);
    final restored = await DBVideos.getByVideoPath(choices.first.path);
    expect([restored?.id, restored?.viewCount, restored?.isFavorite], ['original', 9, 1]);
    expect((await DBVideos.getByVideoPath(choices.last.path))!.viewCount, 0);
    expect(await db.query('videos'), hasLength(2));
  });

  test('different bytes at a hidden path cannot inherit history or become playable as the old ID', () async {
    final source = video(internal, 'a.mp4');
    await seed(source);
    final modified = source.lastModifiedSync();
    source.deleteSync();
    final start = DateTime.utc(2026);
    await scan(now: start);
    await scan(now: start.add(const Duration(seconds: 6)));
    expect(await LibraryHealthCheck.run(), isEmpty);
    video(internal, 'a.mp4', marker: 2).setLastModifiedSync(modified);
    await scan();
    expect(await DBVideos.getCount(), 0);
    expect((await LibraryHealthCheck.run()).single.status, LibraryHealthStatus.review);
    expect(await LibraryRecovery.replaced(source.path), isTrue);
    expect((await DBVideos.getTrackedByID('original'))?.viewCount, 9);
    expect(await DBLibrary.restoreOfflineSnapshot([internal.path]), isFalse);
    expect(await DBVideos.getCount(), 0);
  });

  test('a reused hidden destination cannot merge two different watch histories', () async {
    final source = video(internal, 'source.mp4');
    await seed(source);
    final destination = video(external, 'target.mp4', marker: 2);
    await seed(destination, id: 'other');
    destination.deleteSync();
    final start = DateTime.utc(2026);
    await scan(now: start);
    await scan(now: start.add(const Duration(seconds: 6)));
    source.renameSync(destination.path);
    expect((await scan()).moved, 0);
    expect(await db.query('videos'), hasLength(2));
    expect((await db.query('watch_session')).map((row) => row['video_id']), unorderedEquals(['original', 'other']));
  });

  test('an offline drive remains searchable and in playlists without reviving deleted or missing videos', () async {
    final root = Platform.isWindows ? r'Z:\KurakuOffline' : Platform.isMacOS ? '/Volumes/KurakuOffline/Movies' : '/mnt/KurakuOffline/Movies';
    final library = Library(rootFolder: root, videos: ['$root/keep.mp4', '$root/deleted.mp4'], totalVideo: 2);
    await DBLibrary.add(library);
    for (final id in ['keep', 'deleted', 'missing']) {
      await db.insert('videos', {'id': id, 'root_path': root, 'video_path': '$root/$id.mp4',
        'video_code': 'TEST-001', 'is_favorite': 1, 'is_deleted': 1, 'auto_hidden': id == 'deleted' ? 0 : 1});
    }
    await db.execute("INSERT INTO playlist(id,name) VALUES ('p1','Keep')");
    await db.execute("INSERT INTO playlist_item VALUES ('p1','keep','created')");
    Get.put<HomeController>(_Home());
    await HomePanelLibrary.runStartupReconcile();
    expect(LibraryAvailability.offline('$root/keep.mp4'), isTrue);
    expect(await DBVideos.getCount(), 1);
    expect((await DBVideos.getByCode('TEST-001')).id, 'keep');
    expect((await DBVideos.getAll(where: 'is_favorite = 1')).single.id, 'keep');
    expect((await DBPlaylist.getPlaylist('p1')).single.id, 'keep');
    expect((await DBVideos.getDeleted()).single.id, 'deleted');
    await HomePanelLibrary.runStartupReconcile();
    expect((await DBVideos.getAll()).single.id, 'keep');
  });

  test('disconnect and reconnect leave catalog records and history untouched', () async {
    final source = video(internal, 'a.mp4');
    await seed(source);
    final library = await relocationSource();
    Get.put<HomeController>(_Home());
    final before = await db.query('videos');
    final away = internal.renameSync('${internal.path}-offline');
    await HomePanelLibrary.doRescanAllVideoFromLibrary([library], showSummaryToast: false);
    expect(await DBVideos.getCount(), 1);
    expect(await db.query('videos'), before);
    expect((await DBLibrary.getByID(library.id!)).single.videos, [source.path]);
    away.renameSync(internal.path);
    await HomePanelLibrary.doRescanAllVideoFromLibrary([library], showSummaryToast: false);
    expect(await db.query('videos'), before);
    expect((await db.query('watch_session')).single['video_id'], 'original');
    expect((await DBPlaylist.getPlaylist('p1')).single.id, 'original');
  });

  test('destination-first partial copy merges its usage after Finder removes the source', () async {
    final source = video(internal, 'a.mp4');
    await seed(source);
    final destination = video(external, 'a.mp4', size: 11 * 1024 * 1024);
    expect((await scan()).added, 1);
    final target = (await DBVideos.getByVideoPath(destination.path))!;
    await db.execute('UPDATE videos SET view_count=3 WHERE id=?', [target.id]);
    await db.execute("INSERT INTO playlist(id,name) VALUES ('p2','New playlist')");
    await db.execute("INSERT INTO playlist_item VALUES ('p1',?,'target'),('p2',?,'target')", [target.id, target.id]);
    await db.execute("INSERT INTO watch_session VALUES ('target-watch',?,'TEST-001',120,'2026-10-08')", [target.id]);
    await db.execute("UPDATE profile SET total_watch_duration=720 WHERE id='1'");
    source.copySync(destination.path);
    expect((await scan()).moved, 0);
    expect(await DBVideos.getAll(), hasLength(2));
    source.deleteSync();
    expect((await scan()).moved, 1);
    final saved = (await db.query('videos')).single;
    expect([saved['id'], saved['view_count'], saved['is_favorite'], saved['filesize']], ['original', 12, 1, 12 * 1024 * 1024]);
    expect(await db.query('playlist_item', orderBy: 'playlist_id'), [
      {'playlist_id': 'p1', 'video_id': 'original', 'created_at': 'created'},
      {'playlist_id': 'p2', 'video_id': 'original', 'created_at': 'target'},
    ]);
    expect((await db.query('watch_session')).map((row) => row['video_id']), ['original', 'original']);
    expect((await db.query('profile')).single['total_watch_duration'], 720);
    expect((await db.query('video_file_identity')).single['video_id'], 'original');
    expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
  });

  test('duplicate content is ambiguous and same-name different content never inherits usage', () async {
    final first = video(internal, 'a.mp4');
    await seed(first);
    final second = video(internal, 'b.mp4');
    await seed(second, id: 'second');
    first.copySync('${external.path}/copy.mp4');
    first.deleteSync();
    second.deleteSync();
    expect((await scan()).moved, 0);
    expect(await db.query('videos'), hasLength(3));
    final fresh = video(external, 'a.mp4', marker: 2);
    expect((await scan()).moved, 0);
    final saved = (await DBVideos.getByVideoPath(fresh.path))!;
    expect([saved.viewCount, saved.isFavorite], [0, 0]);
  });

  test('offline source does not match until its root can be successfully scanned', () async {
    final source = video(internal, 'a.mp4');
    await seed(source);
    source.copySync('${external.path}/a.mp4');
    internal.deleteSync(recursive: true);
    expect((await scan(roots: [external])).moved, 0);
    expect(await db.query('videos'), hasLength(2));
    internal.createSync();
    expect((await scan()).moved, 1);
    expect((await db.query('videos')).single['id'], 'original');
  });

  test('playback reloads the tracked path when the old name has been reused', () async {
    final original = video(internal, 'movie.mp4');
    await seed(original);
    final stale = await DBVideos.getByID('original');
    final moved = original.renameSync('${external.path}/moved.mp4');
    await scan();
    video(internal, 'movie.mp4', marker: 2);
    expect(await HelperOpener.ensureVideoAvailable(stale), isTrue);
    expect(stale.videoPath, moved.path);
    expect(stale.rootPath, external.path);
  });

  test('a deleted duplicate cannot absorb an active video during a rescan', () async {
    final original = video(internal, 'old.mp4');
    await seed(original);
    await DBVideos.delete(await DBVideos.getByID('original'));
    final copy = video(external, 'active.mp4');
    await scan();
    final active = await DBVideos.getByVideoPath(copy.path);
    original.deleteSync();
    final result = await scan();
    expect(result.moved, 0);
    expect(result.missing, 0);
    expect((await DBVideos.getAll()).single.id, active!.id);
    expect(await DBVideos.getAll(includeDeleted: true), hasLength(2));
  });

  test('a replacement at the old path cannot redefine the original during relocation', () async {
    final original = video(internal, 'movie.mp4');
    await seed(original);
    final library = await relocationSource();
    original.renameSync('${external.path}/movie.mp4');
    video(internal, 'movie.mp4', marker: 7);
    final preview = await LibraryRelocation.preview(library, external.path);
    expect(preview.entries.single.status, RelocationStatus.matched);
    video(external, 'movie.mp4', marker: 7);
    expect((await LibraryRelocation.preview(library, external.path)).canApply, isFalse);
  });

  test('manual recovery refuses a stale batch with two destinations for one source', () async {
    final original = video(internal, 'movie.mp4');
    await seed(original);
    original.copySync('${external.path}/first.mp4');
    original.renameSync('${external.path}/second.mp4');
    final choices = (await LibraryRecovery.search(folder: external.path)).candidates[original.path]!;
    await expectLater(LibraryRecovery.reconnect(choices), throwsStateError);
    expect((await DBVideos.getByID('original')).videoPath, original.path);
  });

  test('moving a soft-deleted video never restores it', () async {
    final source = video(internal, 'a.mp4');
    await seed(source);
    await DBVideos.delete((await DBVideos.getAll()).single);
    source.renameSync('${external.path}/a.mp4');
    expect((await scan()).moved, 1);
    expect(await DBVideos.getAll(), isEmpty);
    expect((await db.query('videos')).single['is_deleted'], 1);
    expect(await db.query('playlist_item'), hasLength(1));
  });

  test('legacy missing records without a fingerprint are retained rather than guessed', () async {
    final source = video(internal, 'a.mp4');
    await seed(source, fingerprint: false);
    source.renameSync('${external.path}/a.mp4');
    expect((await scan()).moved, 0);
    expect(await db.query('videos'), hasLength(2));
    expect((await db.query('videos', where: 'id = ?', whereArgs: ['original'])).single['is_favorite'], 1);
  });

  test('a changed file during metadata preparation retries without committing a stale plan', () async {
    final file = video(internal, 'a.mp4');
    final result = await scan(prepareVideos: (library) async {
      file.setLastModifiedSync(DateTime(2030));
      return prepare(library);
    });
    expect(result.retry, isTrue);
    expect(await db.query('videos'), isEmpty);
    expect(await db.query('library'), isEmpty);
    expect((await scan()).added, 1);
  });

  test('failed additions roll back a destination merge including playlists and history', () async {
    final source = video(internal, 'a.mp4');
    await seed(source);
    source.copySync('${external.path}/a.mp4');
    await scan();
    source.deleteSync();
    video(external, 'invalid.mp4', marker: 3);
    final before = await db.query('videos', orderBy: 'id');
    final playlists = await db.query('playlist_item');
    final history = await db.query('watch_session');
    final libraries = await db.query('library', orderBy: 'id');
    await expectLater(scan(prepareVideos: (library) async => [
      for (final path in library.videos!) Videos(rootPath: library.rootFolder, videoPath: path, duration: -1),
    ]), throwsA(isA<SqliteTestException>()));
    expect(await db.query('videos', orderBy: 'id'), before);
    expect(await db.query('playlist_item'), playlists);
    expect(await db.query('watch_session'), history);
    expect(await db.query('library', orderBy: 'id'), libraries);
    expect((await scan()).moved, 1);
  });

  test('cached fingerprints invalidate when a file changes and missing files return null', () async {
    final file = video(internal, 'a.mp4');
    final first = (await VideoFileIdentity.read(file.path))!;
    expect(await VideoFileIdentity.read(file.path, cached: first), first);
    video(internal, 'a.mp4', marker: 2).setLastModifiedSync(DateTime(2030));
    final changed = (await VideoFileIdentity.read(file.path, cached: first))!;
    expect(changed.fingerprint, isNot(first.fingerprint));
    file.deleteSync();
    expect(await VideoFileIdentity.read(file.path, cached: changed), isNull);
  });

  test('an unresolved drag keeps the original record until a later destination scan', () async {
    final source = video(internal, 'a.mp4');
    await seed(source);
    final original = (await DBVideos.getAll()).single;
    source.renameSync('${external.path}/a.mp4');
    final tab = PageSearchTab(1)..close();
    addTearDown(tab.dispose);
    await tab.applyFileMoves({source.path: original}, {}, [source.path]);
    expect((await db.query('videos')).single['id'], 'original');
    expect(await db.query('playlist_item'), hasLength(1));
    expect((await scan()).moved, 1);
    expect((await db.query('videos')).single['id'], 'original');
  });

  test('registered parent roots adopt already-tracked paths without recreating the video', () async {
    final nested = Directory('${internal.path}/nested')..createSync();
    final source = video(nested, 'a.mp4');
    await seed(source, fingerprint: false);
    expect((await scan()).added, 0);
    expect((await db.query('videos')).single['root_path'], internal.path);
    expect((await db.query('videos')).single['id'], 'original');
  });

  test('watcher confirms a deletion without a second event and restores on return', () async {
    final source = video(internal, 'a.mp4');
    await seed(source);
    Get.put<HomeController>(_Home());
    await HomePanelLibrary.startAutoRescanWatcher();
    final away = source.renameSync('${folder.path}/away.mp4');
    Future<void> waitForCount(int count) async {
      final deadline = DateTime.now().add(const Duration(seconds: 16));
      while (DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
        if (await DBVideos.getCount() == count && HomePanelLibrary.canStartFileDrag) return;
      }
      fail('Watcher did not reach $count active videos');
    }
    await waitForCount(0);
    expect(await DBVideos.getDeleted(), isEmpty);
    away.renameSync(source.path);
    await waitForCount(1);
    expect((await DBVideos.getAll()).single.id, 'original');
  });

  test('real filesystem watcher handles a Finder-style move without a manual rescan', () async {
    final source = video(internal, 'a.mp4');
    await seed(source);
    final home = Get.put<HomeController>(_Home()) as _Home;
    await HomePanelLibrary.startAutoRescanWatcher();
    final destination = source.renameSync('${external.path}/a.mp4');
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    Videos? saved;
    while (DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      saved = await DBVideos.getByVideoPath(destination.path);
      if (saved != null && home.refreshes > 0 && HomePanelLibrary.canStartFileDrag) break;
    }
    expect(saved?.id, 'original');
    expect(saved?.isFavorite, 1);
    expect(saved?.viewCount, 9);
    expect(home.refreshes, greaterThan(0));
    expect(HomePanelLibrary.canStartFileDrag, isTrue);
  });
}
