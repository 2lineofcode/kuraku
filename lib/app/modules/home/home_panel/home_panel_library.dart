import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:ex_kit/ex.dart';
import 'package:ffmpeg_kit_flutter_new/ffprobe_kit.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:hugeicons/hugeicons.dart';
import 'package:overlayment/overlayment.dart';
import 'package:path/path.dart' as p;
import 'package:video_compress/video_compress.dart';

import '../../../core/app_color.dart';
import '../../../core/app_logging.dart';
import '../../../core/app_translations.dart';
import '../../../core/const.dart';
import '../../../data/database/_init_db.dart';
import '../../../data/database/db_library.dart';
import '../../../data/database/db_r18.dart';
import '../../../data/database/db_videos.dart';
import '../../../data/database/library_availability.dart';
import '../../../data/database/library_health_check.dart';
import '../../../data/database/library_reconciler.dart';
import '../../../data/database/library_recovery.dart';
import '../../../data/database/library_relocation.dart';
import '../../../utils/video_file_mover.dart';
import '../../../data/models/library_entity.dart';
import '../../../data/models/videos_entity.dart';
import '../../../routes/app_pages.dart';
import '../../../utils/helper_file_picker.dart';
import '../../../utils/helper_media.dart';
import '../../../utils/helper_misc.dart';
import '../../../utils/helper_opener.dart';
import '../../../utils/helper_toast.dart';
import '../../widgets/widget_controls.dart';
import '../../widgets/widget_style.dart';
import '../../widgets/widget_surfaces.dart';
import '../home_controller.dart';
import 'home_panel_library_health.dart';
import 'home_panel_library_relocation.dart';

/// A mixin for managing library-related functionalities in the home screen.
mixin HomePanelLibrary {
  static HomeController get _controller => Get.find<HomeController>();
  static final Map<String, StreamSubscription<FileSystemEvent>> _libraryWatchSubs = {};
  static Timer? _libraryWatchDebounce;
  static Timer? _driveTimer;
  static final libraryRevision = 0.obs;
  static final _metadataChecked = <String>{};
  static bool _checkingDrives = false;
  static List<Library> _watched = [];
  static Future<void> _libraryScanQueue = Future.value();
  static int _libraryScansPending = 0;
  static int _watchRetries = 0;
  static DateTime _lastScan = DateTime.now();
  static final _pendingWatchRoots = <String>{};
  static bool _watchScanAll = false;
  static bool _watchersEnabled = false;
  static const Duration _watchDebounce = Duration(seconds: 3);
  static bool _repairInProgress = false;
  static bool _enriching = false;
  static int _imageAlbumOpen = 0;
  static bool fileDragInProgress = false;
  static bool get canStartFileDrag => !fileDragInProgress && _libraryScansPending == 0;

  @visibleForTesting
  static bool shouldIgnoreWatchEvent(FileSystemEvent event) {
    final path = event is FileSystemMoveEvent && HelperFilePicker.isTemporaryDownloadPath(event.path)
        ? event.destination ?? event.path : event.path;
    if (path.isEmpty || HelperFilePicker.isTemporaryDownloadPath(path)) return true;

    final lower = path.toLowerCase();
    if (lower.contains('/.ds_store') || lower.contains('/.tras') || lower.contains('/@eaDir'.toLowerCase())) {
      return true;
    }

    // Folder move/rename events may not carry video extension.
    // Keep watcher responsive by allowing directory events to trigger rescan.
    final isDirectoryEvent = event.isDirectory || Directory(path).existsSync();
    if (isDirectoryEvent) return false;

    return !HelperFilePicker.isSupportedVideoPath(path) && !HelperFilePicker.isSupportedImagePath(path);
  }

  static Future<void> startAutoRescanWatcher() async {
    _watchersEnabled = true;
    final libraries = await DBLibrary.getAll();
    await _syncLibraryWatchers(libraries);
    if (!_watchersEnabled) return;
    _driveTimer ??= Timer.periodic(const Duration(seconds: 5), (_) => _checkConnections());
  }

  static Future<void> _checkConnections() async {
    if (!_watchersEnabled || _checkingDrives || _libraryScansPending > 0 || _watched.isEmpty) return;
    _checkingDrives = true;
    try {
      final suggestions = Map.of(LibraryAvailability.suggestions);
      final changed = await LibraryAvailability.update(_watched);
      if (!_watchersEnabled) return;
      // Linux does not support recursive directory watches. Also recover from dropped events.
      final interval = Platform.isLinux || _libraryWatchSubs.length < _watched.length - LibraryAvailability.roots.length
        ? const Duration(minutes: 1) : const Duration(minutes: 10);
      if (changed.isEmpty && !LibraryAvailability.suggestions.entries.any((e) => suggestions[e.key] != e.value)
          && DateTime.now().difference(_lastScan) < interval) return;
      await doRescanAllVideoFromLibrary(_watched, showSummaryToast: false);
    } catch (e) {
      AppLog.logW('[LibraryWatcher] Connection check failed: $e');
    } finally {
      _checkingDrives = false;
    }
  }

  static Future<void> runStartupReconcile() async {
    final libraries = await DBLibrary.getAll();
    if (libraries.isEmpty) return;

    await doRescanAllVideoFromLibrary(
      libraries,
      showSummaryToast: false,
      preserveInputState: true,
    );
  }

  static Future<void> stopAutoRescanWatcher() async {
    _watchersEnabled = false;
    _driveTimer?.cancel();
    _driveTimer = null;
    _watched = [];
    LibraryAvailability.reset();
    _metadataChecked.clear();
    _watchRetries = 0;
    for (final sub in _libraryWatchSubs.values) {
      await sub.cancel();
    }
    _libraryWatchSubs.clear();
    _pendingWatchRoots.clear();
    _watchScanAll = false;
    _libraryWatchDebounce?.cancel();
    _libraryWatchDebounce = null;
  }

  static Future<void> _syncLibraryWatchers(List<Library> libraries, {bool check = true}) async {
    if (!_watchersEnabled) return;
    _watched = libraries;
    if (check) {
      final changed = await LibraryAvailability.update(libraries);
      if (changed.isNotEmpty) _scheduleAutoRescan();
    }
    if (!_watchersEnabled) return;
    final roots = libraries.map((e) => (e.rootFolder ?? '').trim()).where((e) => e.isNotEmpty).toSet();

    final toRemove = _libraryWatchSubs.keys.where((root) => !roots.contains(root) || LibraryAvailability.roots.containsKey(root)).toList();
    for (final root in toRemove) {
      await _libraryWatchSubs[root]?.cancel();
      _libraryWatchSubs.remove(root);
    }

    for (final root in roots) {
      if (!_watchersEnabled) return;
      if (_libraryWatchSubs.containsKey(root) || LibraryAvailability.roots.containsKey(root)) continue;
      final dir = Directory(root);
      if (!dir.existsSync()) continue;

      try {
        late final StreamSubscription<FileSystemEvent> sub;
        sub = dir.watch(recursive: !Platform.isLinux).listen((event) {
          if (shouldIgnoreWatchEvent(event)) return;
          _scheduleAutoRescan(root: root);
        }, onError: (e) {
          _scheduleAutoRescan(retry: true);
          AppLog.logW('[LibraryWatcher] Watch error for $root: $e');
        }, onDone: () {
          if (_libraryWatchSubs[root] != sub) return;
          _libraryWatchSubs.remove(root);
          _scheduleAutoRescan(root: root);
        });

        _libraryWatchSubs[root] = sub;
      } catch (e) {
        AppLog.logW('[LibraryWatcher] Failed to watch $root: $e');
      }
    }
  }

  static void _scheduleAutoRescan({bool retry = false, String? root}) {
    if (!_watchersEnabled) return;
    if (!retry) _watchRetries = 0;
    if (retry && ++_watchRetries > 3) return;
    if (root == null) { _watchScanAll = true; } else { _pendingWatchRoots.add(root); }
    _libraryWatchDebounce?.cancel();
    _libraryWatchDebounce = Timer(_watchDebounce, _runAutoRescan);
  }

  static Future<void> _runAutoRescan() async {
    if (!_watchersEnabled) return;
    if (fileDragInProgress || _libraryScansPending > 0) {
      _libraryWatchDebounce = Timer(_watchDebounce, _runAutoRescan);
      return;
    }
    try {
      final roots = _watchScanAll ? null : Set<String>.of(_pendingWatchRoots);
      _pendingWatchRoots.clear();
      _watchScanAll = false;
      await doRescanAllVideoFromLibrary(await DBLibrary.getAll(), showSummaryToast: false, roots: roots);
    } catch (e) {
      AppLog.logW('[LibraryWatcher] Auto rescan failed: $e');
    }
  }

  /// Displays the library menu as an overlay panel.
  /// This menu shows a list of libraries, allows adding new ones,
  /// and rescanning existing ones.
  static Future<void> open() async {
    if (Overlayment.count > 0) { await Overlayment.dismissLast(); return; }

    Future<(List<Library>, Map<String, int>)> load() async {
      final libraries = await DBLibrary.getAll();
      final counts = await Get.find<DBService>().dbMain.rawQuery(
        'SELECT root_path, COUNT(*) AS total FROM videos WHERE is_deleted = 0 GROUP BY root_path');
      return (libraries, {for (final row in counts) row['root_path'] as String? ?? '': row['total'] as int});
    }

    Future<void> dismissAndRun(Future<void> Function() action) async {
      await Overlayment.dismissLast();
      await action();
    }

    Widget menu(String tooltip, List<Widget> items) => MenuAnchor(
      builder: (_, controller, _) => AppIconButton(
        tooltip: tooltip,
        icon: const HugeIcon(icon: HugeIcons.strokeRoundedMoreHorizontal, size: AppStyle.iconSize),
        onPressed: () => controller.isOpen ? controller.close() : controller.open(),
      ),
      menuChildren: items,
    );

    Widget advanced(List<Library> libraries) => menu('Advanced'.tr, [
      MenuItemButton(
        leadingIcon: const Icon(Icons.manage_search_outlined, size: AppStyle.iconSize),
        onPressed: () => dismissAndRun(showIssues),
        child: Text('Library Issues'.tr),
      ),
      MenuItemButton(
        leadingIcon: const Icon(Icons.build_outlined, size: AppStyle.iconSize),
        onPressed: () async {
          await Overlayment.dismissLast();
          AppConfirmDialog.show(
            icon: Icons.build_outlined,
            title: 'Repair Metadata from R18'.tr,
            subtitle: 'Use the R18 catalog to repair metadata for videos in your library.'.tr,
            actions: [
              AppDialogAction(child: Text('Cancel'.tr), onPressed: () => Get.back()),
              AppDialogAction(isDefaultAction: true, child: Text('Repair'.tr), onPressed: () async {
                Get.back();
                await _repairAllMetadata(libraries);
              }),
            ],
          );
        },
        child: Text('Repair Metadata from R18'.tr),
      ),
    ]);

    Widget folder(Library item, int count, bool imageOnly) {
      final path = item.rootFolder ?? '';
      final alias = item.alias?.trim().isNotEmpty == true ? item.alias! : p.basename(path);
      final imageCount = item.images?.length ?? 0;
      final unavailable = LibraryAvailability.roots.containsKey(path);
      void edit() => dismissAndRun(() => showDialogAddorEditLibrary(library: item));
      void album() => dismissAndRun(() => openImageAlbum(item));
      return AppPanel(
        bordered: true,
        padding: const EdgeInsets.all(4),
        child: Row(children: [
          AppIconButton(
            onPressed: path.isEmpty || unavailable ? null : () => HelperOpener.openFolder(path),
            icon: HugeIcon(icon: imageOnly ? HugeIcons.strokeRoundedImage01 : HugeIcons.strokeRoundedFolder01, size: AppStyle.iconSize),
            tooltip: 'Open Folder `@{alias}`'.trNamed({'alias': alias}),
          ),
          const SizedBox(width: 4),
          Expanded(child: Material(
            color: Colors.transparent,
            child: InkWell(
              borderRadius: BorderRadius.circular(AppStyle.radius),
              onTap: imageOnly && !unavailable ? album : edit,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(alias, maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w600)),
                  if (!imageOnly) ...[
                    const SizedBox(height: 3),
                    Tooltip(message: path, child: Text(path.isEmpty ? '<Select Path>'.tr : path.getLastSegments(),
                      maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11, color: AppColor.muted))),
                  ],
                ]),
              ),
            ),
          )),
          if (unavailable)
            Tooltip(
              message: (LibraryAvailability.suggestions.containsKey(path) ? 'Drive renamed' : switch (LibraryAvailability.roots[path]) {
                LibraryHealthStatus.offlineDrive => 'Drive offline',
                LibraryHealthStatus.missingFolder => 'Folder not found',
                _ => 'Folder inaccessible',
              }).tr,
              child: Text('Offline'.tr, style: TextStyle(fontSize: 11, color: AppColor.muted)),
            ),
          if (unavailable && !imageOnly) const SizedBox(width: 6),
          if (!imageOnly)
            Tooltip(
              message: 'Total Video: @{value}'.trNamed({'value': '$count'}),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                decoration: BoxDecoration(color: AppColor.selected, borderRadius: BorderRadius.circular(AppStyle.radius)),
                child: Text('$count', style: const TextStyle(fontSize: 11)),
              ),
            ),
          if (imageCount > 0 && !imageOnly && !unavailable) AppIconButton(
            icon: const HugeIcon(icon: HugeIcons.strokeRoundedImage01, size: AppStyle.iconSize),
            tooltip: 'Open image album'.tr,
            onPressed: album,
          ),
          menu('Folder actions'.tr, [
            MenuItemButton(onPressed: edit, child: Text((imageOnly ? 'Edit album' : 'Edit').tr)),
            MenuItemButton(
              onPressed: () => dismissAndRun(() => locateFolder(item)),
              child: Text('Locate folder'.tr),
            ),
            MenuItemButton(
              onPressed: path.isEmpty ? null : () => dismissAndRun(() => _doRescanVideoFromLibrary(item, fromAutoWatcher: false)),
              child: Text('Rescan'.tr),
            ),
          ]),
        ]),
      );
    }

    Widget content(List<Library> items, Map<String, int> counts) {
      bool isImageAlbum(Library item) => (item.images?.isNotEmpty ?? false) && (item.totalVideo ?? 0) == 0
        && (counts[item.rootFolder] ?? 0) == 0;
      final videoLibraries = items.where((item) => !isImageAlbum(item)).toList();
      final libraries = [...videoLibraries, ...items.where(isImageAlbum)];
      return Obx(() {
        final unavailable = LibraryAvailability.roots.keys.toSet();
        final totalVideos = counts.values.fold<int>(0, (total, count) => total + count);
        final images = items.where((item) => !unavailable.contains(item.rootFolder))
          .fold<int>(0, (total, item) => total + (item.images?.length ?? 0));
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(child: AppButton(
              label: 'Add folder'.tr,
              variant: AppButtonVariant.filled,
              icon: const HugeIcon(icon: HugeIcons.strokeRoundedAdd01, size: AppStyle.iconSize),
              onPressed: () => dismissAndRun(showDialogAddorEditLibrary),
            )),
            if (libraries.isNotEmpty) ...[
              const SizedBox(width: 8),
              AppIconButton(
                icon: const HugeIcon(icon: HugeIcons.strokeRoundedRefresh01, size: AppStyle.iconSize),
                tooltip: 'Rescan All Folders'.tr,
                onPressed: () => dismissAndRun(() => doRescanAllVideoFromLibrary(libraries, recoverVideoCodes: true)),
              ),
              advanced(libraries),
            ],
          ]),
          Divider(height: 24, color: AppColor.border),
          Expanded(child: libraries.isEmpty
              ? Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
                  HugeIcon(icon: HugeIcons.strokeRoundedInbox, size: AppStyle.emptyIconSize, color: AppColor.muted),
                  const SizedBox(height: 12),
                  Text('Add a folder to keep your library in sync automatically.'.tr,
                    textAlign: TextAlign.center, style: TextStyle(fontSize: AppStyle.fontSize, color: AppColor.muted)),
                ]))
              : ListView.separated(
                  itemCount: libraries.length,
                  separatorBuilder: (context, index) => const SizedBox(height: 8),
                  itemBuilder: (context, index) {
                    final item = libraries[index];
                    final imageOnly = isImageAlbum(item);
                    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      if (index == 0 || index == videoLibraries.length) ...[
                        if (index > 0) Divider(height: 16, color: AppColor.border),
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Text((imageOnly ? 'Images' : 'Videos').tr,
                            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppColor.muted)),
                        ),
                      ],
                      folder(item, counts[item.rootFolder] ?? 0, imageOnly),
                    ]);
                  },
                )),
          if (libraries.isNotEmpty) ...[
            Divider(height: 24, color: AppColor.border),
            Wrap(alignment: WrapAlignment.spaceBetween, spacing: 12, runSpacing: 4, children: [
              Text('Total Folder: @{getCount}'.trNamed({'getCount': '${libraries.length}'}), style: TextStyle(fontSize: 11, color: AppColor.muted)),
              Text('Total Video: @{getCount}'.trNamed({'getCount': '$totalVideos'}), style: TextStyle(fontSize: 11, color: AppColor.muted)),
              if (images > 0) Text('Images: @{count}'.trNamed({'count': '$images'}), style: TextStyle(fontSize: 11, color: AppColor.muted)),
            ]),
          ],
        ]);
      });
    }

    WidgetsBinding.instance.scheduleFrame();
    await Overlayment.show(
      context: Get.context,
      OverPanel(
        alignment: Alignment.centerRight,
        width: math.min(340, MediaQuery.sizeOf(Get.context!).width),
        backgroundSettings: BackgroundSettings(blur: 5, color: AppColor.appBar.withAlpha(10)),
        animation: OverSlideAnimation(beginAlignment: Alignment.centerRight, reverseDurationMilliseconds: 100, durationMilliseconds: 100),
        color: AppColor.panel,
        child: Builder(builder: (context) {
          AppColor.dependOn(context);
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              const HugeIcon(icon: HugeIcons.strokeRoundedLayers01, size: AppStyle.iconSize),
              const SizedBox(width: 8),
              Expanded(child: Text('Library'.tr, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600))),
              AppIconButton(
                icon: const HugeIcon(icon: HugeIcons.strokeRoundedCancel01, size: AppStyle.iconSize),
                tooltip: 'Close'.tr,
                onPressed: () => Overlayment.dismissLast(),
              ),
            ]),
            const SizedBox(height: 8),
            Expanded(child: Obx(() {
              libraryRevision.value;
              DBVideos.revision.value;
              return FutureBuilder(
                future: load(),
                builder: (context, snapshot) {
                  if (snapshot.hasError) return Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Text('Could not refresh the library.'.tr),
                    AppButton(label: 'Retry'.tr, onPressed: () => libraryRevision.value++),
                  ]));
                  if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());
                  return content(snapshot.data!.$1, snapshot.data!.$2);
                },
              );
            })),
          ]).p(AppStyle.panelPadding);
        }),
      ),
    );
  }

  static Future<void> showIssues({String? root}) async {
    if (Get.context == null) return;
    final check = LibraryHealthCheck.run();
    await showDialog<void>(context: Get.context!, builder: (_) => LibraryHealthDialog(
      check: check,
      root: root,
      repairMetadata: (paths, onProgress) async {
        await _repairMetadata(() async {
          final targets = paths.toList();
          final videos = <Videos>[];
          for (var start = 0; start < targets.length; start += 500) {
            final batch = targets.sublist(start, math.min(start + 500, targets.length));
            final placeholders = List.filled(batch.length, '?').join(', ');
            videos.addAll(await DBVideos.getAll(where: 'video_path IN ($placeholders)', whereArgs: batch));
          }
          return videos;
        }, fillOnly: true, onProgress: onProgress);
        return LibraryHealthCheck.run();
      },
    ));
  }

  static Future<void> locateFolder(Library library) async {
    await showDialog<void>(context: Get.context!,
      builder: (_) => LibraryRelocationDialog(library: library, onApply: relocateLibrary,
        suggestedPath: LibraryAvailability.suggestions[library.rootFolder]));
  }

  static Future<void> reconnect(List<RecoveryMatch> matches) => _queueLibraryChange(() async {
    await LibraryRecovery.reconnect(matches);
    libraryRevision.value++;
    _scheduleAutoRescan();
  });

  static Future<void> openImageAlbum(Library library) async {
    final request = ++_imageAlbumOpen;
    final route = Get.currentRoute;
    bool cancelled() => request != _imageAlbumOpen || Get.currentRoute != route;
    try {
      final available = await Directory(library.rootFolder ?? '').exists();
      if (cancelled()) return;
      if (!available) {
        await HelperToast.warn('Album folder is unavailable. Reconnect the drive and try again.'.tr);
        return;
      }
      final images = await HelperFilePicker.existingImages(library.images ?? <String>[], cancelled: cancelled);
      if (cancelled()) return;
      if (images.isEmpty) {
        await HelperToast.warn('No image found'.tr);
        return;
      }
      await Get.toNamed(Routes.IMG_VIEWER, arguments: {
        'images': images,
        'title': library.alias ?? p.basename(library.rootFolder ?? ''),
        'albumRoot': library.rootFolder,
      });
    } catch (e) {
      AppLog.logW('Could not open image album: $e');
      if (cancelled()) return;
      await HelperToast.warn('Could not open image album. Check folder permissions and try again.'.tr);
    }
  }

  /// Opens a dialog to add or edit a library.
  /// This dialog handles input for the library's alias and root path.
  static Future<void> showDialogAddorEditLibrary({Library? library, bool isFromDrop = false}) async {
    final tfAlias = TextEditingController(text: library?.alias);
    final tfRootPath = TextEditingController(text: library?.rootFolder);
    final fnRootPath = FocusNode();
    final fnAlias = FocusNode();
    final librarySelected = Library().obs;
    final isClicked = false.obs;
    final totalVideo = 0.obs;
    final totalImages = (isFromDrop ? library?.images?.length ?? 0 : 0).obs;

    if (isFromDrop) fnAlias.requestFocus();

    unawaited(showDialog<void>(context: Get.context!, builder: (context) => Obx(() => PopScope(canPop: !isClicked.value, child: AppConfirmDialog(
      icon: Icons.folder_outlined,
      subtitle: 'Set the library name and folder.'.tr,
      title: library != null ? 'ⵌ Edit `@{alias}`'.trNamed({'alias': '${library.alias}'}) : 'ⵌ New'.tr,
      trailing: AppIconButton(tooltip: 'Close'.tr, icon: const HugeIcon(icon: HugeIcons.strokeRoundedCancel01, size: AppStyle.iconSize),
        onPressed: isClicked.value ? null : () => Navigator.pop(context)),
      content: ConstrainedBox(
        constraints: BoxConstraints(minHeight: 90),
        child: VStack(
          [
            AppTextField(
              readOnly: true,
              controller: tfRootPath,
              focusNode: fnRootPath,
              placeholder: '<Select Path>'.tr,
              placeholderStyle: TextStyle(fontSize: 13, color: Vx.neutral500),
              prefix: HugeIcon(icon: HugeIcons.strokeRoundedFolder01, size: AppStyle.iconSize).pOnly(left: 8),
              style: TextStyle(color: Vx.neutral500),
              onTap: () async {
                if (isClicked.value) return;
                if (library == null) {
                  isClicked.value = true;
                  try {
                    final path = await HelperFilePicker.pickFolderSubFolder();
                    if (path != null && context.mounted) {
                      librarySelected.value = path;
                      tfAlias.text = path.alias?.toTitleCase ?? '';
                      tfRootPath.text = path.rootFolder ?? '';
                      totalVideo.value = path.videos?.length ?? 0;
                      totalImages.value = path.images?.length ?? 0;
                    }
                  } on FileSystemException {
                    if (context.mounted) await HelperToast.error('Folder inaccessible'.tr);
                  } finally {
                    if (context.mounted) isClicked.value = false;
                  }

                  if (context.mounted) fnAlias.requestFocus();
                }
              },
            ).pOnly(bottom: 16),
            AppTextField(
              controller: tfAlias,
              focusNode: fnAlias,
              placeholder: 'Alias'.tr,
              placeholderStyle: TextStyle(fontSize: 13, color: Vx.neutral500),
              prefix: HugeIcon(icon: HugeIcons.strokeRoundedTag01, size: AppStyle.iconSize).pOnly(left: 8),
              style: TextStyle(color: AppColor.text),
              enabled: !isClicked.value,
              onSubmitted: (value) async {
                if (isClicked.value) return;
                await _onSubmit(
                  alias: tfAlias.text,
                  rootPath: tfRootPath.text,
                  library: library,
                  isFromDrop: isFromDrop,
                  librarySelected: librarySelected.value,
                );
              },
            ).pOnly(bottom: 16),
            Obx(() => totalImages.value != 0 ? Text('Images: @{count}'.trNamed({'count': '${totalImages.value}'})) : 0.heightBox),
            Obx(() => totalVideo.value != 0 ? Text('Total Video: @{value}'.trNamed({'value': '${totalVideo.value}'})) : 0.heightBox),
          ],
        ),
      ),
      actions: [
        if (library != null && !isFromDrop) ...[
          AppDialogAction(
            child: Text('Relocate Library'.tr),
            onPressed: isClicked.value ? null : () {
              Get.back();
              showDialog<void>(context: Get.context!,
                builder: (_) => LibraryRelocationDialog(library: library, onApply: relocateLibrary));
            },
          ),
          AppDialogAction(
            child: Text('Delete'.tr, style: TextStyle(color: Vx.red500, fontSize: 13)),
            onPressed: isClicked.value ? null : () async {
              if (isClicked.value) return;
              isClicked.value = true;
              try {
                await _doDeleteVideoFromLibrary(library);
                if (context.mounted) Navigator.pop(context);
              } catch (e) {
                await HelperToast.error(e.toString());
              } finally {
                if (context.mounted) isClicked.value = false;
              }
            },
          ),
        ],

        AppDialogAction(
          child: Text('Submit'.tr, style: TextStyle(fontSize: 13)),
          onPressed: isClicked.value ? null : () async {
            if (isClicked.value) return;
            await _onSubmit(
              alias: tfAlias.text,
              rootPath: tfRootPath.text,
              library: library,
              isFromDrop: isFromDrop,
              librarySelected: librarySelected.value,
            );
          },
        ),
      ],
    )))));
  }

  /// Handles the submission logic for adding or editing a library.
  /// Validates input and performs the appropriate database operations.
  static Future<void> _onSubmit({
    required String alias,
    required String rootPath,
    required Library? library,
    required bool isFromDrop,
    required Library librarySelected,
  }) async {
    // Validate fields
    if (alias.isEmpty || rootPath.isEmpty) {
      await HelperToast.error('Please fill all field'.tr);
      return;
    }

    if (library != null) {
      Get.back();
      if (isFromDrop) {
        library.alias = alias;
        library.rootFolder = rootPath;
        await _addLibrary(library);
      } else {
        await _queueLibraryChange(() async {
          final saved = await DBLibrary.getByID(library.id!);
          if (saved.isNotEmpty) await DBLibrary.update(saved.single..alias = alias);
        });
        await _controller.refreshVideoContent();
      }
      return;
    }

    // Add mode
    librarySelected.alias = alias;
    Get.back();
    await _addLibrary(librarySelected);
  }

  static Future<void> _addLibrary(Library library) async {
    try {
      final folder = Library(rootFolder: library.rootFolder, alias: library.alias);
      var added = false;
      await _queueLibraryChange(() async {
        added = await DBLibrary.add(folder);
      });
      if (!added) {
        await HelperToast.warn('This folder is already in your library.'.tr);
        return;
      }
      libraryRevision.value++;
      await startAutoRescanWatcher();
      await doRescanAllVideoFromLibrary(await DBLibrary.getAll(), showSummaryToast: false);
    } catch (e) {
      AppLog.logE('[Library] Add folder failed: $e');
      await HelperToast.error('Could not refresh the library.'.tr);
    }
  }

  static Future<List<Videos>> _prepareVideos(Library library) async {
    final videos = library.videos ?? const <String>[];
    final totalVideos = videos.length;
    final videosToAdd = <Videos>[];
    var cursor = 0;
    final workerCount = math.min(6, totalVideos);

    final workers = List.generate(workerCount, (_) async {
      while (true) {
        if (cursor >= totalVideos) break;
        final currentIndex = cursor;
        cursor++;

        final videoPath = videos[currentIndex];
        final processedVideo = await processVideo(videoPath, library.rootFolder);
        if (processedVideo != null) {
          videosToAdd.add(processedVideo);
        }
      }
    });
    await Future.wait(workers);

    return videosToAdd;
  }

  static Future<void> _repairAllMetadata(List<Library> libraries) => _repairMetadata(() async {
    final roots = libraries.map((library) => library.rootFolder).toSet();
    return (await DBVideos.getAll()).where((video) => roots.contains(video.rootPath)).toList();
  });

  static Future<void> _repairMetadata(Future<List<Videos>> Function() loadVideos, {
    bool fillOnly = false, ValueChanged<MetadataRepairProgress>? onProgress,
  }) async {
    if (_repairInProgress) return;
    if (Get.find<DBService>().dbR18 == null) {
      await HelperToast.warn('R18 database is unavailable. Download it from Settings first.'.tr);
      return;
    }
    _repairInProgress = true;
    var updated = 0;
    var skipped = 0;
    var failed = 0;
    try {
      final videos = await loadVideos();
      onProgress?.call((processed: 0, total: videos.length, updated: 0));
      if (!fillOnly) _controller.change(200, status: RxStatus.loading());
      for (var i = 0; i < videos.length; i++) {
        if (!fillOnly) {
          _controller.footerText.value = 'Repairing metadata from R18...'.tr;
          _controller.loadingText.value = 'Progress: @{i} of @{length}'.trNamed({'i': '${i + 1}', 'length': '${videos.length}'});
        }
        try {
          if (await repairVideoMetadata(videos[i], fillOnly: fillOnly)) {
            updated++;
          } else {
            skipped++;
          }
        } catch (e) {
          failed++;
          AppLog.logE('[RepairMetadata] ${videos[i].videoPath}: $e');
        }
        onProgress?.call((processed: i + 1, total: videos.length, updated: updated));
      }
      if (fillOnly) {
        if (updated > 0) await _controller.refreshVideoContent();
      } else {
        await _controller.onRefreshAllContent();
        await Get.forceAppUpdate();
      }
      await HelperToast.info('Metadata • @{updated} updated • @{skipped} skipped • @{failed} failed'.trNamed({'updated': '$updated', 'skipped': '$skipped', 'failed': '$failed'}));
    } catch (e) {
      await HelperToast.error('Metadata repair failed: @{e}'.trNamed({'e': '$e'}));
    } finally {
      _repairInProgress = false;
      if (!fillOnly) {
        _controller.change(200, status: RxStatus.success());
        await _controller.updateFooterSummary();
      }
    }
  }

  static Future<void> _fillMissingMetadata() async {
    if (_repairInProgress || _enriching || Get.find<DBService>().dbR18 == null) return;
    _enriching = true;
    var updated = false;
    try {
      final videos = await DBVideos.getAll(where: '''
        TRIM(COALESCE(video_code, '')) != '' AND (
          TRIM(COALESCE(title, '')) = '' OR TRIM(COALESCE(poster, '')) = ''
          OR TRIM(COALESCE(release_date, '')) = '' OR COALESCE(duration, 0) <= 0
          OR COALESCE(actress, '') IN ('', '[]') OR COALESCE(category, '') IN ('', '[]'))
      ''');
      for (final video in videos) {
        if (!_watchersEnabled || _repairInProgress || _controller.isClosed) return;
        if (!_metadataChecked.add('${video.id}:${video.videoCode}')) continue;
        try {
          if (await repairVideoMetadata(video, fillOnly: true)) updated = true;
        } catch (e) {
          AppLog.logW('[Library] Metadata unavailable for ${video.id}: $e');
        }
      }
    } catch (e) {
      AppLog.logW('[Library] Background metadata lookup failed: $e');
    } finally {
      _enriching = false;
      if (updated && _watchersEnabled) await _controller.refreshVideoContent();
    }
  }

  @visibleForTesting
  static Future<bool> repairVideoMetadata(Videos video, {bool fillOnly = false}) async {
    final code = HelperMisc.resolveVideoCode(videoCode: video.videoCode, videoPath: video.videoPath, title: video.title);
    if (code.isEmpty) return false;
    final metadata = await processVideo(video.videoPath ?? '', video.rootPath, code: code, metadataOnly: true);
    if (metadata == null) return false;
    return await DBVideos.updateMetadata(video, metadata, notify: false, fillOnly: fillOnly) > 0;
  }

  // ** PROCESS VIDEO
  @visibleForTesting
  static Future<Videos?> processVideo(String videoPath, String? rootFolder, {String? code, bool metadataOnly = false}) async {
    if (HelperFilePicker.isTemporaryDownloadPath(videoPath)) return null;
    final videoCode = code ?? videoPath.getFileName().getVideoCode();
    if (metadataOnly && videoCode.isEmpty) return null;

    // case: detect as JAV
    if (videoCode.isNotEmpty) {
      final results = await Future.wait([
        DBR18.getVideo(videoCode),
        DBR18.getCategory(videoCode),
        DBR18.getActress(videoCode),
        DBR18.getDirector(videoCode),
      ]);

      final dataVideo = results[0] as Map<String, dynamic>?;
      final dataCategory = results[1] as List<dynamic>;
      final dataActress = results[2] as List<dynamic>;
      final dataDirector = results[3] as Map<String, dynamic>?;

      // case: detect as JAV but no data in R18
      if (dataVideo == null) {
        if (metadataOnly) return null;
        final newVideo = Videos();
        newVideo.videoCode = videoCode;
        newVideo.rootPath = rootFolder ?? '';
        newVideo.videoPath = videoPath;
        newVideo.title = videoPath.getFileName().noExt();

        final file = File(videoPath);
        if (file.existsSync()) newVideo.filesize = file.lengthSync();
        if (!HelperMisc.isExternalDrive(newVideo.videoPath)) await _getVideoResolution(newVideo);

        return newVideo;
      }

      final newVideo = Videos.fromJson(dataVideo);
      newVideo.rootPath = rootFolder ?? '';
      newVideo.videoPath = videoPath;
      newVideo.category = dataCategory.map((e) => VideoCategory.fromJson(e)).toList();
      newVideo.actress = dataActress.map((e) => VideoActress.fromJson(e)).toList();
      newVideo.durationFormated = HelperMisc.durationFormatDB(newVideo.duration ?? 0);
      newVideo.releaseDateFormated = newVideo.releaseDate.isNotEmptyAndNotNull
          ? newVideo.releaseDate!.reformatDate(from: kYMd, to: kMdY) : '';
      newVideo.director = dataDirector?['director'] ?? '';
      newVideo.fanArt = dataVideo['fan_art'] ?? '';
      newVideo.poster = dataVideo['poster'] ?? '';

      // logic for screenshot
      if (dataVideo['sslast'] != null && dataVideo['ssfirst'] != null) {
        final screenshots = <String>[];
        final total = int.tryParse(dataVideo['sslast'].toString().split('-').last) ?? 0;
        final filename = dataVideo['ssfirst'].toString();
        final base = filename.contains('jp-') ? filename.removeLast(1) : '${filename.allBefore('-')}jp-';

        if (total > 0) {
          for (var i = 1; i <= total; i++) {
            screenshots.add('$base$i');
          }
          newVideo.screenshot = screenshots;
        }
      }

      if (!metadataOnly) {
        final file = File(videoPath);
        if (file.existsSync()) newVideo.filesize = file.lengthSync();
        if (!HelperMisc.isExternalDrive(newVideo.videoPath)) await _getVideoResolution(newVideo);
      }

      return newVideo;
    }

    // case: not detect as JAV
    else {
      final newVideo = Videos();
      newVideo.rootPath = rootFolder ?? '';
      newVideo.videoPath = videoPath;
      newVideo.title = videoPath.getFileName().noExt();

      final file = File(videoPath);
      if (file.existsSync()) newVideo.filesize = file.lengthSync();
      if (!HelperMisc.isExternalDrive(newVideo.videoPath)) await _getVideoResolution(newVideo);

      return newVideo;
    }
  }

  // ────────────────────────────────────────────────────────────────
  /// Deletes all videos associated with a specific library.
  // ────────────────────────────────────────────────────────────────
  static Future<void> _doDeleteVideoFromLibrary(Library library) async {
    await _queueLibraryChange(() => DBLibrary.deleteWithVideos(library));
    await startAutoRescanWatcher();
    await _controller.onRefreshAllContent();
  }

  static Future<void> _doRescanVideoFromLibrary(Library library, {bool fromAutoWatcher = true}) async {
    await doRescanAllVideoFromLibrary(await DBLibrary.getAll(),
      roots: {library.rootFolder!}, showSummaryToast: !fromAutoWatcher, preserveInputState: fromAutoWatcher, recoverVideoCodes: !fromAutoWatcher);
  }

  static Future<void> _queueLibraryChange(Future<void> Function() action) {
    _libraryScansPending++;
    final change = _libraryScanQueue.then((_) async {
      try {
        while (fileDragInProgress) { await Future<void>.delayed(const Duration(milliseconds: 250)); }
        await action();
      } finally {
        _libraryScansPending--;
      }
    });
    _libraryScanQueue = change.then<void>((_) {}, onError: (Object e) {
      AppLog.logE('[Library]: $e');
      _scheduleAutoRescan(retry: true);
    });
    return change;
  }

  /// Moves the video and its subtitles into [folder]. Queued so scans never see a half-done move.
  static Future<void> moveVideo(Videos video, String folder,
      {void Function(int bytes)? onProgress, bool Function()? cancelled}) => _queueLibraryChange(() async {
    if (cancelled?.call() ?? false) throw MoveCancelled();
    final from = video.videoPath!;
    final to = p.join(folder, p.basename(from));
    final existing = await DBVideos.getByVideoPath(to, includeHidden: true);
    if (existing != null && existing.id != video.id) {
      throw StateError('The destination is already in the library: @{value}'.trNamed({'value': to}));
    }
    final subtitles = await VideoFileMover.sidecarSubtitles(from);
    await VideoFileMover.move(from, to, onProgress: onProgress, cancelled: cancelled);
    try {
      final moves = await DBLibrary.applyFileMoves({from: video.id}, {from: to});
      video.videoPath = to;
      video.rootPath = moves.single['newRoot'];
    } catch (_) {
      await VideoFileMover.move(to, from);
      rethrow;
    }
    for (final subtitle in subtitles) {
      try {
        await VideoFileMover.move(subtitle, p.join(folder, p.basename(subtitle)));
      } catch (e) {
        AppLog.logW('Could not move subtitle $subtitle: $e');
      }
    }
    libraryRevision.value++;
  });

  static Future<void> relocateLibrary(LibraryRelocation preview) => _queueLibraryChange(() async {
    await preview.apply();
    libraryRevision.value++;
    _scheduleAutoRescan();
    // The relocation is already committed; a UI refresh failure must not report a rollback.
    try {
      final libraries = await DBLibrary.getAll();
      await _syncLibraryWatchers(libraries);
      if (!Get.isRegistered<HomeController>() || _controller.isClosed) return;
      await _controller.updateFooterSummary();
      await _controller.refreshVideoContent();
    } catch (e) {
      AppLog.logE('[Library] Relocation refresh failed: $e');
    }
  });

  static Future<void> doRescanAllVideoFromLibrary(
    List<Library> libraries, {
    bool showSummaryToast = true,
    bool preserveInputState = true,
    bool recoverVideoCodes = false,
    Set<String>? roots,
  }) {
    return _queueLibraryChange(() async {
        if (!Get.isRegistered<HomeController>() || _controller.isClosed) return;
        if (libraries.isEmpty) return;
        if (roots == null) _lastScan = DateTime.now();
        if (showSummaryToast) _controller.footerText.value = '◎ Rescanning...'.tr;
        final registered = await DBLibrary.getAll();
        final changedRoots = await LibraryAvailability.update(registered);
        await _syncLibraryWatchers(registered, check: false);
        if (await DBLibrary.restoreOfflineSnapshot(LibraryAvailability.roots.keys.toList())) {
          libraryRevision.value++;
          await _controller.refreshVideoContent();
        }
        for (final library in registered) {
          final suggested = LibraryAvailability.suggestions[library.rootFolder];
          if (suggested == null) continue;
          try {
            final preview = await LibraryRelocation.preview(library, suggested);
            if (preview.entries.isEmpty || preview.count(RelocationStatus.matched) != preview.entries.length) continue;
            await preview.apply();
            libraryRevision.value++;
            await _controller.refreshVideoContent();
            _scheduleAutoRescan();
          } catch (e) {
            AppLog.logW('[Library] Could not verify new mount: $e');
          }
        }
        final scanRoots = roots == null || changedRoots.isNotEmpty || LibraryAvailability.suggestions.isNotEmpty ? null : {
          for (final library in libraries)
            if (library.rootFolder != null && roots.any((root) => root == library.rootFolder
                || p.isWithin(root, library.rootFolder!) || p.isWithin(library.rootFolder!, root))) library.rootFolder!,
        };
        final snapshots = <Library>[];
        final previous = <String, Library>{};
        var incomplete = false;
        Future<void> scan(Library library) async {
          final saved = (library.id ?? '').isEmpty ? null : await DBLibrary.getByID(library.id!);
          if (saved != null && saved.isEmpty) return;
          final current = saved?.single ?? library;
          if (LibraryAvailability.roots.containsKey(current.rootFolder)) return;
          previous[current.rootFolder ?? ''] = current;
          try {
            final scanned = await HelperFilePicker.scanFolderAndSubFolder(current.rootFolder ?? '');
            if (scanned == null) return;
            snapshots.add(Library.fromJson(current.toJson())
              ..images = scanned.images..videos = scanned.videos..subFolder = scanned.subFolder..totalVideo = scanned.totalVideo);
          } catch (e) {
            incomplete = true;
            AppLog.logW('[RescanAll] Could not access folder: ${library.rootFolder}. Skipping this library.');
          }
        }
        for (final library in libraries) {
          if (scanRoots == null || scanRoots.contains(library.rootFolder)) await scan(library);
        }
        // Cross-root video moves need complete snapshots to retain identity and history.
        if (scanRoots != null && snapshots.any((library) {
          final before = (previous[library.rootFolder]?.videos ?? <String>[]).toSet();
          final after = (library.videos ?? <String>[]).toSet();
          return before.length != after.length || !before.containsAll(after);
        })) {
          for (final library in libraries) {
            if (!scanRoots.contains(library.rootFolder)) await scan(library);
          }
        }
        if (snapshots.isEmpty) {
          if (incomplete) _scheduleAutoRescan(retry: true);
          await _controller.updateFooterSummary();
          if (showSummaryToast) await HelperToast.warn('No accessible folders'.tr);
          return;
        }
        final result = await LibraryReconciler.reconcile(snapshots, prepareVideos: _prepareVideos);
        if (!Get.isRegistered<HomeController>() || _controller.isClosed) return;
        var recovered = 0;
        if (recoverVideoCodes || result.changed || roots == null) {
          for (final library in snapshots) { recovered += await DBVideos.recoverMissingVideoCodes(library.rootFolder!); }
        }
        if (result.retry || incomplete) {
          _scheduleAutoRescan(retry: true);
        } else {
          _watchRetries = 0;
        }
        final saved = await DBLibrary.getAll();
        await _syncLibraryWatchers(saved);
        await _controller.updateFooterSummary();
        if (showSummaryToast) {
          await HelperToast.info('Finish • @{added} added • @{missing} missing • @{moved} moved'.trNamed({
            'added': '${result.added}', 'missing': '${result.missing}', 'moved': '${result.moved}',
          }));
        }
        if (result.changed || recovered > 0) {
          libraryRevision.value++;
          await _controller.refreshVideoContent();
          if (!preserveInputState) await _controller.onRefreshAllContent();
        }
        if (_watchersEnabled && (roots == null || result.changed || recovered > 0)) {
          unawaited(_fillMissingMetadata());
        }
    });
  }

  static Future<void> _getVideoResolution(Videos video) async {
    if (!Platform.isLinux && !Platform.isWindows) {
      try {
        final medInfo = await VideoCompress.getMediaInfo(video.videoPath!);
        if ((medInfo.width ?? 0) > 0 && (medInfo.height ?? 0) > 0) {
          video.quality = '${medInfo.width}x${medInfo.height}';
          return;
        }
      } catch (e) {
        AppLog.logD('error, try (ffmpeg) way -> ${video.videoPath}');
      }
    }
    try {
      final session = await FFprobeKit.getMediaInformation(video.videoPath!);
      final stream = HelperMedia.videoStream(await HelperMedia.readInformation(session));
      if (stream != null) video.quality = '${stream.getWidth()}x${stream.getHeight()}';
    } catch (e) {
      AppLog.logW('Could not read video resolution [${video.videoPath}]: $e');
    }
  }

}
