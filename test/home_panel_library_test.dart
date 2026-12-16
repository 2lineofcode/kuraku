import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:kuraku/app/core/app_translations.dart';
import 'package:kuraku/app/data/database/_init_db.dart';
import 'package:kuraku/app/data/database/library_availability.dart';
import 'package:kuraku/app/data/database/library_health_check.dart';
import 'package:kuraku/app/modules/home/home_panel/home_panel_library.dart';
import 'package:kuraku/app/modules/home/home_panel/home_panel_library_relocation.dart';
import 'package:kuraku/app/modules/img_viewer/img_viewer_controller.dart';
import 'package:kuraku/app/modules/img_viewer/img_viewer_view.dart';
import 'package:kuraku/app/modules/widgets/widget_controls.dart';
import 'package:kuraku/app/modules/widgets/widget_style.dart';
import 'package:kuraku/app/modules/widgets/widget_surfaces.dart';
import 'package:kuraku/app/routes/app_pages.dart';
import 'package:overlayment/overlayment.dart';
import 'package:sqflite/sqflite.dart';

class _Service extends DBService {
  @override
  Future<void> onReady() async {}
}

class _Database implements Database {
  List<Map<String, Object?>> libraries = [];

  @override
  Future<List<Map<String, Object?>>> query(String table, {bool? distinct, List<String>? columns, String? where, List<Object?>? whereArgs, String? groupBy, String? having, String? orderBy, int? limit, int? offset}) async => libraries;

  @override
  Future<List<Map<String, Object?>>> rawQuery(String sql, [List<Object?>? arguments]) async {
    expect(sql, contains('WHERE is_deleted = 0 GROUP BY root_path'));
    return [for (final row in libraries) {
      'root_path': row['root_folder'], 'total': row['active'] ?? row['total_video'] ?? 0,
    }];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('watcher ignores temporary payloads but detects files and folders finalized by Downie', () {
    const pending = '/movies/JUR-767.downiepart';
    expect(HomePanelLibrary.shouldIgnoreWatchEvent(FileSystemCreateEvent(pending, true)), isTrue);
    expect(HomePanelLibrary.shouldIgnoreWatchEvent(FileSystemCreateEvent('$pending/payload.mp4', false)), isTrue);
    expect(HomePanelLibrary.shouldIgnoreWatchEvent(FileSystemMoveEvent(pending, true, '/movies/JUR-767')), isFalse);
    expect(HomePanelLibrary.shouldIgnoreWatchEvent(FileSystemMoveEvent('$pending/payload.mp4', false, '/movies/JUR-767.mp4')), isFalse);
    expect(HomePanelLibrary.shouldIgnoreWatchEvent(FileSystemMoveEvent('/movies/JUR-767.mp4', false, '$pending/payload.mp4')), isFalse);
    expect(HomePanelLibrary.shouldIgnoreWatchEvent(FileSystemMoveEvent('$pending/payload.mp4', false, '$pending/other.mp4')), isTrue);
    expect(HomePanelLibrary.shouldIgnoreWatchEvent(FileSystemMoveEvent('$pending/notes.txt', false, '/movies/notes.txt')), isTrue);
  });

  late _Database database;

  setUp(() {
    database = _Database();
    Get.put<DBService>(_Service()..dbMain = database);
  });
  tearDown(() async {
    while (Overlayment.count > 0) {
      await Overlayment.dismissLast();
    }
    Get.reset();
  });

  Future<void> pump(WidgetTester tester, {bool dark = false, bool narrow = false}) async {
    tester.view.resetPhysicalSize();
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(narrow ? 300 : 800, 600);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(GetMaterialApp(
      getPages: AppPages.routes.where((page) => page.name == Routes.IMG_VIEWER).toList(),
      theme: AppStyle.theme(dark ? Brightness.dark : Brightness.light),
      translations: AppTranslations(), locale: const Locale('en'),
      home: const Scaffold(body: Text('Home')),
    ));
    await tester.pumpAndSettle();
    unawaited(HomePanelLibrary.open());
    await tester.pumpAndSettle();
  }


  testWidgets('image album opens the viewer from its Library row and keeps editing available', (tester) async {
    final directory = Directory.systemTemp.createTempSync('library_album_ui_');
    addTearDown(() => directory.deleteSync(recursive: true));
    final image = File('${directory.path}/cover.png')..writeAsBytesSync(base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=='));
    database.libraries = [{'id': 'album', 'alias': 'My album', 'root_folder': directory.path,
      'total_video': 0, 'images': jsonEncode([image.path])}];
    await pump(tester, narrow: true);
    expect(find.byTooltip('Folder actions'), findsOneWidget);
    expect(find.text('Unavailable'), findsNothing);
    expect(find.byTooltip(directory.path), findsNothing);
    expect(find.text('1'), findsNothing);
    final albumRow = find.ancestor(of: find.text('My album'), matching: find.byType(AppPanel));
    expect(find.descendant(of: albumRow, matching: find.text('Images: 1')), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.runAsync(() async {
      await tester.tap(find.text('My album'));
      await tester.pumpAndSettle();
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpAndSettle();
    expect(find.byType(ImgViewerView), findsOneWidget);
    expect(Get.find<ImgViewerController>().images, [image.path]);
    expect(Get.find<ImgViewerController>().title.value, 'My album');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(ImgViewerView), findsNothing);
  });

  testWidgets('offline albums retain edit and locate actions', (tester) async {
    database.libraries = [{'id': 'album', 'alias': 'Offline album', 'root_folder': '/missing/album',
      'total_video': 0, 'images': jsonEncode(['/missing/album/cover.png'])}];
    LibraryAvailability.roots['/missing/album'] = LibraryHealthStatus.offlineDrive;
    addTearDown(LibraryAvailability.reset);
    await pump(tester, narrow: true);
    expect(find.text('Offline album'), findsOneWidget);
    expect(find.text('Offline'), findsOneWidget);
    expect(find.text('Unavailable'), findsNothing);
    expect(find.text('1'), findsNothing);
    expect(find.byTooltip('/missing/album'), findsNothing);
    await tester.tap(find.byTooltip('Folder actions'));
    await tester.pumpAndSettle();
    expect(find.text('Edit album'), findsOneWidget);
    expect(find.text('Locate folder'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
  });

  testWidgets('empty library has a single add action', (tester) async {
    await pump(tester);
    expect(find.text('Add a folder to keep your library in sync automatically.'), findsOneWidget);
    expect(find.byTooltip('Advanced'), findsNothing);
    expect(find.byTooltip('Rescan All Folders'), findsNothing);
    await tester.tap(find.text('Add folder'));
    await tester.pumpAndSettle();
    expect(Overlayment.count, 0);
    expect(find.byType(AppTextField), findsNWidgets(2));
    expect(tester.getSize(find.byType(AppDialogHeader)).width, lessThan(280));
    final subtitle = tester.getTopLeft(find.text('Set the library name and folder.'));
    final title = tester.getBottomLeft(find.text('ⵌ New'));
    expect(subtitle.dy - title.dy, closeTo(3, .01));
    expect(subtitle.dx, title.dx);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
  });

  testWidgets('offline collections keep their video count and reconnect updates the open panel', (tester) async {
    const root = '/Volumes/Data/data';
    database.libraries = [{'id': 'one', 'alias': 'HDD', 'root_folder': root, 'total_video': 549, 'active': 549}];
    LibraryAvailability.roots[root] = LibraryHealthStatus.offlineDrive;
    addTearDown(LibraryAvailability.reset);
    await pump(tester, narrow: true);
    expect(find.text('Offline'), findsOneWidget);
    expect(find.byTooltip('Drive offline'), findsOneWidget);
    expect(find.text('549'), findsOneWidget);
    expect(find.text('Total Video: 549'), findsOneWidget);
    LibraryAvailability.roots[root] = LibraryHealthStatus.missingFolder;
    await tester.pumpAndSettle();
    expect(find.byTooltip('Folder not found'), findsOneWidget);
    LibraryAvailability.reset();
    database.libraries.first['active'] = 548;
    HomePanelLibrary.libraryRevision.value++;
    await tester.pumpAndSettle();
    expect(find.text('Offline'), findsNothing);
    expect(find.text('548'), findsOneWidget);
    expect(find.text('Total Video: 548'), findsOneWidget);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
  });

  testWidgets('compact rows handle long names, missing paths and large counts in both themes', (tester) async {
    database.libraries = [
      {'id': 'one', 'alias': 'A very long library name that should truncate cleanly', 'root_folder': '/Volumes/Movies/a/very/long/folder/path', 'total_video': 123456789},
      {'id': 'two', 'alias': 'Missing path', 'root_folder': null, 'total_video': null},
    ];
    for (final dark in [false, true]) {
      await pump(tester, dark: dark, narrow: true);
      expect(tester.takeException(), isNull);
      expect(find.byTooltip('/Volumes/Movies/a/very/long/folder/path'), findsOneWidget);
      expect(find.text('0'), findsOneWidget);
      expect(find.text('Total Folder: 2'), findsOneWidget);
      expect(find.text('Total Video: 123456789'), findsOneWidget);
      expect(tester.widget<AppIconButton>(find.byWidgetPredicate((widget) => widget is AppIconButton && widget.tooltip == 'Open Folder `Missing path`')).onPressed, isNull);
      await tester.tap(find.text('A very long library name that should truncate cleanly'));
      await tester.pumpAndSettle();
      expect(find.byType(AppTextField), findsNWidgets(2));
      expect(find.text('Total Video: 123456789'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
    }
  });


  testWidgets('video and mixed libraries appear before the separated image albums', (tester) async {
    database.libraries = [
      {'id': 'album', 'alias': 'Album', 'root_folder': '/album', 'total_video': 0, 'images': '["/album/one.png"]'},
      {'id': 'video', 'alias': 'Video folder', 'root_folder': '/video', 'total_video': 1},
      {'id': 'mixed', 'alias': 'Mixed folder', 'root_folder': '/mixed', 'total_video': 1, 'images': '["/mixed/one.png"]'},
    ];
    await pump(tester, narrow: true);
    expect(find.text('Videos'), findsOneWidget);
    expect(find.text('Images'), findsOneWidget);
    expect(tester.getTopLeft(find.text('Video folder')).dy, lessThan(tester.getTopLeft(find.text('Mixed folder')).dy));
    expect(tester.getTopLeft(find.text('Mixed folder')).dy, lessThan(tester.getTopLeft(find.text('Images')).dy));
    expect(tester.getTopLeft(find.text('Images')).dy, lessThan(tester.getTopLeft(find.text('Album')).dy));
    expect(find.descendant(of: find.byType(ListView), matching: find.byType(Divider)), findsOneWidget);
    expect(find.byTooltip('Open image album'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
  });

  testWidgets('advanced actions stay out of the way and repair requires confirmation', (tester) async {
    database.libraries = [{'id': 'one', 'alias': 'Movies', 'root_folder': '/movies', 'total_video': 1}];
    await pump(tester);
    expect(find.byTooltip('Rescan All Folders'), findsOneWidget);
    expect(find.text('Repair Metadata from R18'), findsNothing);
    await tester.tap(find.byTooltip('Advanced'));
    await tester.pumpAndSettle();
    expect(find.text('Library Issues'), findsOneWidget);
    await tester.tap(find.text('Repair Metadata from R18'));
    await tester.pumpAndSettle();
    expect(find.byType(AppConfirmDialog), findsOneWidget);
    expect(find.text('Use the R18 catalog to repair metadata for videos in your library.'), findsOneWidget);
    expect(find.text('Repair'), findsOneWidget);
    expect(Overlayment.count, 0);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(AppConfirmDialog), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('editing a library exposes relocation with Apply disabled until a preview exists', (tester) async {
    database.libraries = [{'id': 'one', 'alias': 'Movies', 'root_folder': '/movies', 'total_video': 1}];
    await pump(tester);
    await tester.tap(find.text('Movies'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Relocate Library'));
    await tester.pumpAndSettle();
    expect(find.byType(LibraryRelocationDialog), findsOneWidget);
    expect(tester.widget<AppButton>(find.byWidgetPredicate((widget) => widget is AppButton && widget.label == 'Apply')).onPressed, isNull);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.byType(LibraryRelocationDialog), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('close action dismisses the library panel', (tester) async {
    await pump(tester);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(Overlayment.count, 0);
  });
}
