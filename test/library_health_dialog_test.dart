import 'dart:async';
import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:kuraku/app/core/app_setting.dart';
import 'package:kuraku/app/core/app_translations.dart';
import 'package:kuraku/app/data/database/_init_db.dart';
import 'package:kuraku/app/data/database/library_availability.dart';
import 'package:kuraku/app/data/database/library_health_check.dart';
import 'package:kuraku/app/data/models/videos_entity.dart';
import 'package:kuraku/app/modules/home/home_panel/home_panel_library_health.dart';
import 'package:kuraku/app/modules/home/home_panel/home_panel_library_recovery.dart';
import 'package:kuraku/app/modules/widgets/widget_controls.dart';
import 'package:kuraku/app/modules/widgets/widget_style.dart';
import 'package:kuraku/app/modules/widgets/widget_thumbnail.dart';
import 'package:sqflite/sqflite.dart';
import 'package:super_context_menu/super_context_menu.dart' as scm;

import 'sqlite_test_database.dart';

class _Service extends DBService {
  @override
  Future<void> onReady() async {}
}

class _Database implements Database {
  bool removed = false;
  String poster = '', fanArt = '';
  List<Object?>? selectedPath;

  @override
  Future<List<Map<String, Object?>>> query(String table, {bool? distinct, List<String>? columns, String? where,
      List<Object?>? whereArgs, String? groupBy, String? having, String? orderBy, int? limit, int? offset}) async {
    expect(table, 'videos');
    expect(where, anyOf('video_path = ? AND is_deleted = 0', 'video_path = ? AND (is_deleted = 0 OR auto_hidden = 1)'));
    selectedPath = whereArgs;
    return removed ? [] : [{'id': 'local-video', 'video_path': whereArgs!.single, 'video_code': 'ABC-001', 'poster': poster, 'fan_art': fanArt}];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _CleanupDatabase extends _Database {
  int attempts = 0;

  @override
  Future<List<Map<String, Object?>>> query(String table, {bool? distinct, List<String>? columns, String? where,
      List<Object?>? whereArgs, String? groupBy, String? having, String? orderBy, int? limit, int? offset}) async {
    if (columns != null) {
      attempts++;
      throw StateError('Read failed');
    }
    return super.query(table, where: where, whereArgs: whereArgs);
  }
}

void main() {
  tearDown(Get.reset);

  testWidgets('successful cleanup removes all issues for deleted paths and keeps files that returned', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    const engine = MethodChannel('dev.irondash.engine_context');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(engine, (_) => Completer<Object?>().future);
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(engine, null);
    });
    final folder = Directory.systemTemp.createTempSync('kuraku_health_dialog_');
    addTearDown(() => folder.deleteSync(recursive: true));
    final missing = '${folder.path}/missing.mp4';
    final returned = File('${folder.path}/returned.mp4')..writeAsBytesSync([1]);
    final db = (await tester.runAsync(() async {
      final db = await SqliteTestDatabase.open();
      await db.execute('CREATE TABLE videos (id TEXT PRIMARY KEY, root_path TEXT, video_path TEXT, is_deleted INTEGER, updated_at TEXT)');
      for (final path in [missing, returned.path]) {
        await db.insert('videos', {'id': path, 'root_path': folder.path, 'video_path': path, 'is_deleted': 0});
      }
      return db;
    }))!;
    addTearDown(() => tester.runAsync(db.close));
    final service = Get.put<DBService>(_Service()..dbMain = _Database());
    Widget report(List<LibraryHealthIssue> issues) => GetMaterialApp(translations: AppTranslations(), locale: const Locale('en'),
      theme: AppStyle.theme(Brightness.dark), home: Scaffold(body: LibraryHealthDialog(check: Future.value(issues))));
    await tester.pumpWidget(report([]));
    await tester.pumpAndSettle();

    await tester.pumpWidget(report([
        for (final path in [missing, returned.path])
          (status: LibraryHealthStatus.missingFile, path: path, details: <String>[]),
        (status: LibraryHealthStatus.incompleteMetadata, path: missing, details: ['title']),
      ]));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(AppButton, 'Missing files'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Checkbox).first);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Move to Deleted Items'));
    await tester.pumpAndSettle();
    service.dbMain = db;
    await tester.tap(find.widgetWithText(OutlinedButton, 'Move to Deleted Items'));
    await tester.pump();
    for (var attempt = 0; attempt < 30 && find.text('Deleting…').evaluate().isNotEmpty; attempt++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pumpAndSettle();
    expect(find.text('Deleting…'), findsNothing);
    await tester.enterText(find.byType(CupertinoTextField), 'missing.mp4');
    await tester.pumpAndSettle();
    expect(find.byTooltip(missing), findsNothing);
    expect(find.text('No matching issues.'), findsOneWidget);
    final all = find.widgetWithText(AppButton, 'All issues');
    expect(find.descendant(of: all, matching: find.text('1')), findsOneWidget);
    expect(find.text('Results · 0'), findsOneWidget);
    debugDefaultTargetPlatformOverride = null;
    await tester.tap(find.widgetWithText(AppButton, 'Incomplete metadata'));
    await tester.pumpAndSettle();
    expect(find.text('No matching issues.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('missing files cleanup confirms only selected records, allows cancel and retries failures', (tester) async {
    final db = _CleanupDatabase();
    Get.put<DBService>(_Service()..dbMain = db);
    await tester.pumpWidget(GetMaterialApp(translations: AppTranslations(), locale: const Locale('en'),
      theme: AppStyle.theme(Brightness.dark), home: Scaffold(body: LibraryHealthDialog(check: Future.value([
        for (final name in ['a', 'b'])
          (status: LibraryHealthStatus.missingFile, path: '/missing/$name.mp4', details: <String>[]),
        (status: LibraryHealthStatus.missingFolder, path: '/missing/folder', details: ['Library folder']),
        (status: LibraryHealthStatus.offlineDrive, path: '/Volumes/Offline', details: <String>[]),
      ])))));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Move to Deleted Items'), findsNothing);
    await tester.tap(find.widgetWithText(AppButton, 'Missing files'));
    await tester.enterText(find.byType(CupertinoTextField), 'a.mp4');
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Checkbox).first);
    await tester.pumpAndSettle();
    Future<void> confirm() async {
      await tester.tap(find.byTooltip('Move to Deleted Items'));
      await tester.pumpAndSettle();
      expect(find.textContaining('1 selected records'), findsOneWidget);
      expect(find.textContaining('hidden by search'), findsNothing);
    }
    await confirm();
    await tester.tap(find.widgetWithText(OutlinedButton, 'Cancel'));
    await tester.pumpAndSettle();
    expect(db.attempts, 0);
    for (var attempt = 1; attempt <= 2; attempt++) {
      await confirm();
      await tester.tap(find.widgetWithText(OutlinedButton, 'Move to Deleted Items'));
      await tester.pumpAndSettle();
      expect(find.text('Could not delete missing file records. Try again.'), findsOneWidget);
      expect(db.attempts, attempt);
      expect(find.byTooltip('/missing/a.mp4'), findsOneWidget);
    }
    await tester.tap(find.widgetWithText(AppButton, 'Offline drives'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Move to Deleted Items'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final locale in ['en', 'id']) {
    testWidgets('health report shows loading, category counts and paths in $locale', (tester) async {
      tester.view.physicalSize = const Size(340, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      Get.locale = Locale(locale);
      final check = Completer<List<LibraryHealthIssue>>();
      await tester.pumpWidget(GetMaterialApp(
        translations: AppTranslations(), locale: Locale(locale),
        theme: AppStyle.theme(locale == 'en' ? Brightness.light : Brightness.dark),
        home: Scaffold(body: LibraryHealthDialog(check: check.future)),
      ));
      expect(find.text(locale == 'en' ? 'Checking library…' : 'Memeriksa Library…'), findsOneWidget);
      check.complete([
        (status: LibraryHealthStatus.offlineDrive, path: '/Volumes/Offline', details: []),
        (status: LibraryHealthStatus.incompleteMetadata, path: '/Volumes/Offline/movie.mp4', details: ['title', 'poster']),
      ]);
      await tester.pumpAndSettle();
      final all = find.widgetWithText(AppButton, locale == 'en' ? 'All issues' : 'Semua masalah');
      expect(find.descendant(of: all, matching: find.text('2')), findsOneWidget);
      expect(tester.widget<AppButton>(all).variant, AppButtonVariant.tonal);
      expect(tester.getBottomLeft(all).dy, lessThan(tester.getTopLeft(find.byType(CupertinoTextField)).dy));
      expect(find.text(locale == 'en' ? 'Missing files' : 'File hilang'), findsOneWidget);
      final metadata = find.widgetWithText(AppButton, locale == 'en' ? 'Incomplete metadata' : 'Metadata belum lengkap');
      expect(find.descendant(of: metadata, matching: find.text('1')), findsOneWidget);
      await tester.tap(metadata);
      await tester.pumpAndSettle();
      expect(tester.widget<AppButton>(metadata).variant, AppButtonVariant.tonal);
      expect(find.text('movie.mp4'), findsOneWidget);
      expect(find.byTooltip('/Volumes/Offline/movie.mp4'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('scoped health report includes its offline drive', (tester) async {
    await tester.pumpWidget(GetMaterialApp(home: Scaffold(body: LibraryHealthDialog(
      root: '/Volumes/Offline/Library',
      check: Future.value([
        (status: LibraryHealthStatus.offlineDrive, path: '/Volumes/Offline', details: <String>[]),
        (status: LibraryHealthStatus.offlineDrive, path: '/Volumes/Other', details: <String>[]),
      ]),
    ))));
    await tester.pumpAndSettle();
    expect(find.byTooltip('/Volumes/Offline'), findsOneWidget);
    expect(find.byTooltip('/Volumes/Other'), findsNothing);
  });

  testWidgets('category filters, search and copy path work with a large report', (tester) async {
    Get.locale = const Locale('en');
    final issues = <LibraryHealthIssue>[
      (status: LibraryHealthStatus.offlineDrive, path: '/Volumes/Offline', details: []),
      for (var i = 0; i < 141; i++)
        (status: LibraryHealthStatus.incompleteMetadata, path: '/Volumes/Offline/movie-$i.mp4', details: ['actress']),
      (status: LibraryHealthStatus.missingFile, path: '/local/gone.mp4', details: []),
    ];
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = call.arguments['text'] as String;
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.pumpWidget(GetMaterialApp(translations: AppTranslations(), locale: const Locale('en'),
      theme: AppStyle.theme(Brightness.dark),
      home: Scaffold(body: LibraryHealthDialog(check: Future.value(issues)))));
    await tester.pumpAndSettle();
    final all = find.widgetWithText(AppButton, 'All issues');
    expect(find.descendant(of: all, matching: find.text('143')), findsOneWidget);
    await tester.tap(find.widgetWithText(AppButton, 'Offline drives'));
    await tester.pumpAndSettle();
    expect(find.text('Offline'), findsOneWidget);
    expect(find.text('movie-0.mp4'), findsNothing);
    await tester.tap(find.widgetWithText(AppButton, 'Incomplete metadata'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(CupertinoTextField), 'movie-140');
    await tester.pumpAndSettle();
    expect(find.text('movie-140.mp4'), findsOneWidget);
    expect(find.text('movie-0.mp4'), findsNothing);
    await tester.tap(find.byTooltip('Copy path'));
    await tester.pumpAndSettle();
    expect(copied, '/Volumes/Offline/movie-140.mp4');
    expect(find.byTooltip('Copied'), findsOneWidget);
    await tester.enterText(find.byType(CupertinoTextField), 'nothing-matches');
    await tester.pumpAndSettle();
    expect(find.text('No matching issues.'), findsOneWidget);
    await tester.tap(all);
    await tester.enterText(find.byType(CupertinoTextField), 'gone.mp4');
    await tester.pumpAndSettle();
    expect(find.byTooltip('/local/gone.mp4'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('metadata repair uses the visible paths and refreshes the issue count', (tester) async {
    tester.view.physicalSize = const Size(380, 660);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Get.put<DBService>(_Service()..dbMain = _Database());
    final report = <LibraryHealthIssue>[
      (status: LibraryHealthStatus.incompleteMetadata, path: '/library/first.mp4', details: ['actress']),
      (status: LibraryHealthStatus.incompleteMetadata, path: '/library/first-extra.mp4', details: ['poster']),
      (status: LibraryHealthStatus.incompleteMetadata, path: '/library/second.mp4', details: ['title']),
      (status: LibraryHealthStatus.incompleteMetadata, path: '/another/first.mp4', details: ['title']),
    ];
    final pending = Completer<List<LibraryHealthIssue>>();
    Set<String>? repaired;
    late ValueChanged<MetadataRepairProgress> updateProgress;
    await tester.pumpWidget(GetMaterialApp(
      home: Builder(builder: (context) => Scaffold(body: TextButton(
        onPressed: () => showDialog<void>(context: context, builder: (_) => LibraryHealthDialog(
          root: '/library',
          check: Future.value(report),
          repairMetadata: (paths, onProgress) {
            repaired = paths;
            updateProgress = onProgress;
            return pending.future;
          },
        )),
        child: const Text('Check'),
      ))),
    ));
    await tester.tap(find.text('Check'));
    await tester.pumpAndSettle();
    final repair = find.widgetWithText(AppButton, 'Repair Metadata from R18');
    expect(repair, findsNothing);
    final metadata = find.widgetWithText(AppButton, 'Incomplete metadata');
    await tester.tap(metadata);
    final search = find.byType(CupertinoTextField);
    await tester.enterText(search, 'first');
    await tester.pumpAndSettle();
    expect(tester.getCenter(repair).dy, closeTo(tester.getCenter(search).dy, 1));
    expect(tester.getTopLeft(repair).dx, greaterThan(tester.getTopRight(search).dx));
    await tester.tap(repair);
    await tester.pumpAndSettle();
    expect(repaired, {'/library/first.mp4', '/library/first-extra.mp4'});
    expect(tester.widget<AppButton>(repair).onPressed, isNull);
    expect(find.text('0 of 2 processed · 0 updated'), findsOneWidget);
    updateProgress((processed: 1, total: 2, updated: 1));
    await tester.pumpAndSettle();
    final progress = find.byType(LinearProgressIndicator);
    expect(tester.widget<LinearProgressIndicator>(progress).value, .5);
    expect(find.text('1 of 2 processed · 1 updated'), findsOneWidget);
    await tester.tapAt(const Offset(4, 4));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(progress, findsOneWidget);

    pending.complete(report.sublist(2));
    await tester.pumpAndSettle();
    expect(progress, findsNothing);
    expect(find.text('No matching issues.'), findsOneWidget);
    expect(find.descendant(of: metadata, matching: find.text('1')), findsOneWidget);
    await tester.enterText(find.byType(CupertinoTextField), '');
    await tester.pumpAndSettle();
    expect(find.text('second.mp4'), findsOneWidget);
    expect(repair, findsOneWidget);
  });

  for (final status in [LibraryHealthStatus.incompleteMetadata, LibraryHealthStatus.missingFile, LibraryHealthStatus.unreadableFile]) {
    for (final removed in [false, true]) {
      testWidgets('$status tap resolves the exact local path, removed=$removed', (tester) async {
        final database = _Database()..removed = removed;
        Get.put<DBService>(_Service()..dbMain = database);
        Videos? opened;
        await tester.pumpWidget(GetMaterialApp(
          theme: AppStyle.theme(Brightness.light), home: Builder(builder: (context) => Scaffold(
            body: TextButton(child: const Text('Check'), onPressed: () => showDialog<void>(context: context,
              builder: (_) => LibraryHealthDialog(
                check: Future.value([
                  (status: status, path: '/offline/ABC-001.mp4', details: []),
                ]),
                openVideoInfo: (video) async => opened = video as Videos,
              ))),
          )),
        ));
        await tester.tap(find.text('Check'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(AppButton, switch (status) {
          LibraryHealthStatus.incompleteMetadata => 'Incomplete metadata',
          LibraryHealthStatus.missingFile => 'Missing files',
          _ => 'Unreadable files',
        }));
        await tester.enterText(find.byType(CupertinoTextField), 'ABC-001');
        await tester.pumpAndSettle();
        final notifier = ValueNotifier<scm.MenuResult?>(null);
        final thumbnail = tester.widget<ExThumbnail>(find.byType(ExThumbnail));
        expect(thumbnail.videoPath, '/offline/ABC-001.mp4');
        expect(tester.getSize(find.byType(ExThumbnail)), const Size(64, 80));
        final menuWidget = tester.widget<scm.ContextMenuWidget>(find.byType(scm.ContextMenuWidget).first);
        final menu = await menuWidget.menuProvider(scm.MenuRequest(
          onShowMenu: notifier, onHideMenu: notifier, onPreviewAction: notifier, location: Offset.zero));
        notifier.dispose();
        expect(menu!.children.map((item) => item is scm.MenuSeparator ? '---' : item.title),
          ['Play', 'Add to Panel Cart', '---', 'Add To Favorite', 'Add to Playlist', '---', 'Edit Metadata', 'Refresh Metadata', 'Open File Path', 'Properties']);
        await tester.tapAt(tester.getCenter(find.byType(ExThumbnail)));
        await tester.pumpAndSettle();
        expect(database.selectedPath, ['/offline/ABC-001.mp4']);
        if (removed) {
          expect(opened, isNull);
          expect(find.byType(LibraryHealthDialog), findsOneWidget);
          expect(find.text('Video is no longer in the library.'), findsOneWidget);
        } else {
          expect(opened?.id, 'local-video');
          expect(opened?.videoPath, '/offline/ABC-001.mp4');
          expect(find.byType(LibraryHealthDialog), findsOneWidget);
          expect(find.widgetWithText(AppButton, 'All issues'), findsOneWidget);
          expect(find.text('ABC-001'), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('health thumbnails use the exact local record poster or fan art', (tester) async {
    final directory = Directory.systemTemp.createTempSync('kuraku-health-thumbnail-');
    final previousFactory = databaseFactoryOrNull;
    databaseFactory = databaseFactorySqflitePlugin;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('com.tekartik.sqflite'), (call) async {
      switch (call.method) {
        case 'getDatabasesPath': return directory.path;
        case 'openDatabase': return {'id': 1};
        case 'query': return (call.arguments as Map)['sql'] == 'PRAGMA user_version' ? [{'user_version': 3}] : <Map<String, Object?>>[];
        case 'batch': return [];
        default: return null;
      }
    });
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), (_) async => directory.path);
    Get.put(AppSettingService()..appPath = directory.path);
    final database = _Database()..poster = 'invalid-poster-url'..fanArt = 'invalid-fan-art-url';
    Get.put<DBService>(_Service()..dbMain = database);
    addTearDown(() async {
      databaseFactory = previousFactory;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('com.tekartik.sqflite'), null);
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), null);
      await directory.delete(recursive: true);
    });
    for (final path in ['/missing/poster.mp4', '/missing/fan-art.mp4']) {
      await tester.pumpWidget(GetMaterialApp(home: Scaffold(body: LibraryHealthDialog(key: ValueKey(path),
        check: Future.value([(status: LibraryHealthStatus.missingFile, path: path, details: [])])))));
      for (var attempt = 0; attempt < 10; attempt++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump(const Duration(milliseconds: 100));
      }
      final thumbnail = tester.widget<ExThumbnail>(find.byType(ExThumbnail));
      expect(database.selectedPath, [path]);
      expect(thumbnail.imageUrl, path.contains('poster') ? 'invalid-poster-url' : 'invalid-fan-art-url');
      expect(thumbnail.videoPath, path);
      expect(thumbnail.videoCode, 'ABC-001');
      expect(tester.takeException(), isNull);
      database.poster = '';
    }
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 11));
  });

  testWidgets('folder and empty-path rows have no video actions', (tester) async {
    await tester.pumpWidget(GetMaterialApp(home: Scaffold(body: LibraryHealthDialog(check: Future.value([
      (status: LibraryHealthStatus.offlineDrive, path: '/Volumes/Offline', details: []),
      (status: LibraryHealthStatus.missingFolder, path: '/missing/folder', details: ['Library folder']),
      (status: LibraryHealthStatus.incompleteMetadata, path: '', details: ['title']),
    ])))));
    await tester.pumpAndSettle();
    expect(find.byType(scm.ContextMenuWidget), findsNothing);
    expect(find.byType(ExThumbnail), findsNothing);
    for (final label in ['Offline', 'folder', 'Missing path']) {
      await tester.enterText(find.byType(CupertinoTextField), label == 'Missing path' ? 'title' : label);
      await tester.pumpAndSettle();
      final row = find.ancestor(of: find.descendant(of: find.byType(ListView), matching: find.text(label)).first, matching: find.byType(InkWell));
      expect(tester.widget<InkWell>(row).onTap, isNull);
    }
    await tester.tap(find.widgetWithText(AppButton, 'Missing files'.tr));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Move to Deleted Items'.tr), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('offline playback waits for the drive and cancellation stops retries', (tester) async {
    const root = '/Volumes/Offline';
    LibraryAvailability.roots[root] = LibraryHealthStatus.offlineDrive;
    addTearDown(LibraryAvailability.reset);
    await tester.pumpWidget(GetMaterialApp(home: const Scaffold()));
    final result = showDialog<bool>(context: Get.context!, builder: (_) =>
      VideoRecoveryDialog(video: Videos(id: 'v', videoPath: '$root/video.mp4')));
    await tester.pumpAndSettle();
    expect(find.text('Drive offline'), findsOneWidget);
    expect(find.text('Locate file'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(await result, isNull);
    LibraryAvailability.reset();
    await tester.pump(const Duration(seconds: 3));
    expect(tester.takeException(), isNull);
  });

  for (final moved in [false, true]) {
    testWidgets('playback resumes after reconnect or a move from an offline drive, moved=$moved', (tester) async {
      final folder = Directory.systemTemp.createTempSync('kuraku_reconnect_');
      addTearDown(() => folder.deleteSync(recursive: true));
      final path = '${folder.path}/video.mp4';
      final db = (await tester.runAsync(() async {
        final db = await SqliteTestDatabase.open();
        await db.execute('CREATE TABLE videos (id TEXT, video_path TEXT, root_path TEXT, is_deleted INTEGER, auto_hidden INTEGER DEFAULT 0)');
        await db.execute('CREATE TABLE video_file_identity (video_id TEXT, filesize INTEGER, modified_at INTEGER, fingerprint TEXT)');
        await db.insert('videos', {'id': 'v', 'video_path': path, 'root_path': folder.path, 'is_deleted': 1, 'auto_hidden': 1});
        return db;
      }))!;
      addTearDown(() => tester.runAsync(db.close));
      Get.put<DBService>(_Service()..dbMain = db);
      final oldRoot = moved ? '${folder.path}/offline' : folder.path;
      LibraryAvailability.roots[oldRoot] = LibraryHealthStatus.offlineDrive;
      addTearDown(LibraryAvailability.reset);
      await tester.pumpWidget(GetMaterialApp(home: const Scaffold()));
      final video = Videos(id: 'v', videoPath: '$oldRoot/old.mp4');
      final result = showDialog<bool>(context: Get.context!, builder: (_) => VideoRecoveryDialog(video: video));
      await tester.pumpAndSettle();
      File(path).writeAsBytesSync([1]);
      if (!moved) LibraryAvailability.reset();
      await tester.pump(const Duration(seconds: 2));
      for (var i = 0; i < 30 && video.videoPath != path; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pumpAndSettle();
      expect(video.videoPath, path);
      expect(await result, isTrue);
    });
  }

  testWidgets('failed checks show an error instead of a healthy report', (tester) async {
    final check = Completer<List<LibraryHealthIssue>>();
    await tester.pumpWidget(GetMaterialApp(home: Scaffold(body: LibraryHealthDialog(check: check.future))));
    check.completeError(StateError('Database unavailable'));
    await tester.pumpAndSettle();
    expect(find.text('Health check failed. Check folder permissions and try again.'), findsOneWidget);
    expect(find.text('No library issues found.'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
