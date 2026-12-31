import 'dart:async';
import 'dart:io';

import 'package:ex_kit/ex.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:hugeicons/hugeicons.dart';
import 'package:overlayment/overlayment.dart';
import 'package:path/path.dart' as p;

import '../../../core/app_color.dart';
import '../../../core/app_logging.dart';
import '../../../core/app_translations.dart';
import '../../../data/database/db_library.dart';
import '../../../data/models/videos_entity.dart';
import '../../../utils/helper.dart';
import '../../../utils/video_file_mover.dart';
import '../../player/player_multi_view.dart';
import '../../widgets/widget_controls.dart';
import '../../widgets/widget_style.dart';
import '../../widgets/widget_surfaces.dart';
import '../../widgets/widget_thumbnail.dart';
import '../home_controller.dart';
import 'home_panel_library.dart';
import 'home_panel_playlist.dart';

mixin HomePanelCart {
  static final _controller = Get.find<HomeController>();

  static Future<void> open() async {
    _controller.deduplicateCart();
    if (_controller.cart.isEmpty) return;

    if (Overlayment.count > 0) { await Overlayment.dismissLast(); return; }

    WidgetsBinding.instance.scheduleFrame();
    await Overlayment.show(
      context: Get.context,
      OverPanel(
        alignment: Alignment.centerRight,
        width: Get.width < 360 ? Get.width : 360,
        backgroundSettings: BackgroundSettings(blur: 5, color: AppColor.appBar.withAlpha(10)),
        animation: OverSlideAnimation(beginAlignment: Alignment.centerRight, reverseDurationMilliseconds: 100, durationMilliseconds: 100),
        color: AppColor.panel,
        child: Builder(builder: (context) {
          AppColor.dependOn(context);
          return Material(
            color: AppColor.panel,
            child: Padding(
              padding: const EdgeInsets.all(AppStyle.panelPadding),
              child: Obx(() {
                final items = _controller.cart.toList();
                final empty = items.isEmpty;
                final totalSize = items.fold<num>(0, (total, video) => total + (video.filesize ?? 0));
                return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Row(children: [
                    const HugeIcon(icon: HugeIcons.strokeRoundedShoppingBag01, size: AppStyle.iconSize),
                    const SizedBox(width: 8),
                    Expanded(child: Text('Video Cart (@{length})'.trNamed({'length': '${items.length}'}),
                      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600))),
                    AppIconButton(
                      tooltip: 'Empty Cart'.tr,
                      icon: const HugeIcon(icon: HugeIcons.strokeRoundedRemoveCircle, size: AppStyle.iconSize),
                      onPressed: empty ? null : () async {
                        _controller.cart.clear();
                        await Overlayment.dismissLast();
                      },
                    ),
                    AppIconButton(
                      tooltip: 'Close'.tr,
                      icon: const HugeIcon(icon: HugeIcons.strokeRoundedCancel01, size: AppStyle.iconSize),
                      onPressed: () => Overlayment.dismissLast(),
                    ),
                  ]),
                  if (!empty) Text(totalSize.toFileSizeFormat(), style: TextStyle(fontSize: 11, color: AppColor.muted)),
                  const SizedBox(height: 12),
                  Expanded(child: empty
                    ? ExUiErrorOrEmpty(
                        illustration: HugeIcon(icon: HugeIcons.strokeRoundedShoppingBag01, size: AppStyle.emptyIconSize, color: AppColor.muted).pOnly(bottom: 12),
                        message: 'Cart is empty'.tr,
                      )
                    : ListView.separated(
                        itemCount: items.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 8),
                        itemBuilder: (context, index) => _cartItem(context, items[index]),
                      )),
                  Padding(padding: const EdgeInsets.symmetric(vertical: 12), child: Divider(height: 1, color: AppColor.border)),
                  Row(children: [
                    AppIconButton(
                      tooltip: 'Play as Playlist'.tr,
                      icon: const HugeIcon(icon: HugeIcons.strokeRoundedPlay, size: AppStyle.iconSize),
                      onPressed: empty ? null : () => _playVideos(),
                    ),
                    const SizedBox(width: 8),
                    AppIconButton(
                      tooltip: 'Open in Grid Player'.tr,
                      icon: const HugeIcon(icon: HugeIcons.strokeRoundedFilm01, size: AppStyle.iconSize),
                      onPressed: empty ? null : () => _openInGridPlayer(),
                    ),
                    const SizedBox(width: 8),
                    AppIconButton(
                      tooltip: 'Add to Playlist'.tr,
                      icon: const HugeIcon(icon: HugeIcons.strokeRoundedPlaylist02, size: AppStyle.iconSize),
                      onPressed: empty ? null : () => HomePanelPlaylist.showDialogAddToPlaylistItem(items),
                    ),
                    const Spacer(),
                    AppIconButton(
                      tooltip: 'Move All this to folder'.tr,
                      icon: const HugeIcon(icon: HugeIcons.strokeRoundedFolderTransfer, size: AppStyle.iconSize),
                      onPressed: empty ? null : () => _moveVideos(items),
                    ),
                    const SizedBox(width: 8),
                    AppIconButton(
                      tooltip: 'Delete All This Files'.tr,
                      color: Theme.of(context).colorScheme.error,
                      icon: const HugeIcon(icon: HugeIcons.strokeRoundedDelete02, size: AppStyle.iconSize),
                      onPressed: empty ? null : () => _deleteVideos(items),
                    ),
                  ]),
                ]);
              }),
            ),
          );
        }),
      ),
    );
  }

  static Widget _cartItem(BuildContext context, Videos video) {
    final code = (video.videoCode ?? '').trim();
    final title = (video.title ?? '').trim();
    final path = video.videoPath ?? '';
    final quality = (video.quality ?? '').trim();
    return AppPanel(
      bordered: true,
      padding: const EdgeInsets.all(8),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        ExThumbnail(
          imageUrl: video.fanArt ?? '',
          videoPath: video.videoPath,
          width: 80,
          height: 104,
          prefix: 2.2,
          fitUrl: BoxFit.fitWidth,
        ).onDoubleTap(() {
          Overlayment.dismissLast();
          HelperOpener.openVideoFile(video);
        }).cornerRadius(AppStyle.radius).tooltip('Play'.tr),
        const SizedBox(width: 12),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(code.isEmpty ? (title.isEmpty ? 'Untitled'.tr : title) : code,
            maxLines: code.isEmpty ? 3 : 1, overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
          if (code.isNotEmpty && title.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(title, maxLines: 3, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: AppStyle.fontSize)),
          ],
          const SizedBox(height: 8),
          Wrap(spacing: 4, runSpacing: 4, children: [
            if (quality.isNotEmpty) _badge(HelperMisc.formatVideoQuality(quality), AppColor.text),
            if (path.isHasUncensored()) _badge('RM', Theme.of(context).colorScheme.error),
            if (path.isHasEnSub()) _badge('EN', AppColor.accentForeground),
            if (path.isHasIdSub()) _badge('ID', AppColor.accentForeground),
            if (path.isLtx()) _badge('LTX', AppColor.accentForeground),
          ]),
          const SizedBox(height: 6),
          Text(video.filesize == null || video.filesize! <= 0 ? 'Unknown size'.tr : video.filesize!.toFileSizeFormat(),
            style: TextStyle(fontSize: 11, color: AppColor.muted)).tooltip(path),
        ])),
        const SizedBox(width: 4),
        Column(children: [
          AppIconButton(
            tooltip: 'Remove from Cart'.tr,
            icon: const HugeIcon(icon: HugeIcons.strokeRoundedRemoveCircle, size: AppStyle.iconSize),
            onPressed: () => _controller.cart.remove(video),
          ),
          MenuAnchor(
            builder: (_, menu, _) => AppIconButton(
              tooltip: 'Video actions'.tr,
              icon: const HugeIcon(icon: HugeIcons.strokeRoundedMoreHorizontal, size: AppStyle.iconSize),
              onPressed: () => menu.isOpen ? menu.close() : menu.open(),
            ),
            menuChildren: [MenuItemButton(
              onPressed: () => _moveVideos([video]),
              leadingIcon: const HugeIcon(icon: HugeIcons.strokeRoundedFolderTransfer, size: AppStyle.iconSize),
              child: Text('Move to folder'.tr),
            ), MenuItemButton(
              onPressed: () => _deleteVideos([video]),
              leadingIcon: HugeIcon(icon: HugeIcons.strokeRoundedDelete02, size: AppStyle.iconSize, color: Theme.of(context).colorScheme.error),
              child: Text('Delete file'.tr, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            )],
          ),
        ]),
      ]),
    );
  }

  static Widget _badge(String label, Color color) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
    decoration: BoxDecoration(color: AppColor.selected, borderRadius: BorderRadius.circular(AppStyle.radius)),
    child: Text(label, style: TextStyle(fontSize: 11, color: color)),
  );

  // ────────────────────────────────────────────────────────────────
  // ! Delete Videos
  // ────────────────────────────────────────────────────────────────
  static Future<void> _deleteVideos(List<Videos> videos) async {
    await Overlayment.dismissLast();

    AppConfirmDialog.show(
      icon: Icons.delete_outline,
      subtitle: videos.length == 1
        ? 'This video file will be permanently deleted from disk.'.tr
        : '@count video files will be permanently deleted from disk.'.trParams({'count': '${videos.length}'}),
      title: (videos.length == 1 ? 'Delete file?' : 'Delete files?').tr,
      content: videos.length == 1 ? Text(p.basename(videos.single.videoPath ?? '')) : null,
      actions: [
        AppDialogAction(child: Text('Cancel'.tr), onPressed: () => Get.back()),
        AppDialogAction(
          isDestructiveAction: true,
          child: Text('Delete permanently'.tr),
          onPressed: () async {
            Get.back();
            var deleted = 0;
            for (final video in videos) {
              final file = video.videoPath ?? '';
              AppLog.logW('delete video: $file');
              try {
                if (file.trim().isEmpty) throw FileSystemException('Video path is empty');
                await File(file).delete();
                deleted++;
                _controller.cart.remove(video);
              } catch (e) {
                AppLog.logE('Failed to delete video $file: $e');
                await HelperToast.error('Failed to delete video: @{file}'.trNamed({'file': file}));
              }
            }

            if (deleted > 0) await HelperToast.warn('@{length} Video deleted'.trNamed({'length': '$deleted'}));
            await _refreshState();
          },
        ),
      ],
    );
  }

  // ────────────────────────────────────────────────────────────────
  // > Move Videos
  // ────────────────────────────────────────────────────────────────
  static Future<void> _moveVideos(List<Videos> videos) async {
    await Overlayment.dismissLast();

    final folder = await FilePicker.getDirectoryPath();
    if (folder == null) return;
    final pending = videos.where((video) => (video.videoPath ?? '').isNotEmpty && !p.equals(p.dirname(video.videoPath!), folder)).toList();
    if (pending.isEmpty) {
      await HelperToast.info('The files are already in that folder.'.tr);
      return;
    }

    final libraries = await DBLibrary.getAll();
    final inLibrary = libraries.any((library) {
      final root = library.rootFolder ?? '';
      return root.isNotEmpty && (p.equals(root, folder) || p.isWithin(root, folder));
    });
    final size = pending.fold<num>(0, (total, video) => total + (video.filesize ?? 0));

    final confirmed = await showDialog<bool>(
      context: Get.context!,
      builder: (context) => AppConfirmDialog(
        icon: Icons.drive_file_move_outlined,
        title: 'Move files?'.tr,
        subtitle: '@count video files (@size) will be moved to this folder.'.trParams({'count': '${pending.length}', 'size': size.toFileSizeFormat()}),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(folder),
          if (!inLibrary) Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text('This folder is not part of your library, so it will not be rescanned.'.tr,
              style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.error)),
          ),
        ]),
        actions: [
          AppDialogAction(onPressed: () => Navigator.of(context).pop(false), child: Text('Cancel'.tr)),
          AppDialogAction(isDefaultAction: true, onPressed: () => Navigator.of(context).pop(true), child: Text('Move'.tr)),
        ],
      ),
    );
    if (confirmed != true) return;

    final status = ValueNotifier<(int, double?)>((0, null));
    var cancelled = false;
    var done = false;
    final navigator = Navigator.of(Get.context!, rootNavigator: true);
    final progress = DialogRoute<void>(
      context: Get.context!,
      barrierDismissible: false,
      builder: (context) => PopScope(
        canPop: false,
        child: ValueListenableBuilder(
          valueListenable: status,
          builder: (context, value, _) => AppConfirmDialog(
            icon: Icons.drive_file_move_outlined,
            title: 'Moving files'.tr,
            subtitle: '${value.$1 + 1} / ${pending.length}  ·  ${p.basename(pending[value.$1].videoPath!)}',
            content: LinearProgressIndicator(value: value.$2),
            actions: [AppDialogAction(onPressed: () => navigator.pop(), child: Text('Cancel'.tr))],
          ),
        ),
      ),
    );
    // Closing the dialog, including with Esc, cancels the remaining work.
    unawaited(navigator.push(progress).then((_) { if (!done) cancelled = true; }));

    var moved = 0;
    final failures = <String>[];
    for (var index = 0; index < pending.length && !cancelled; index++) {
      final video = pending[index];
      final name = p.basename(video.videoPath!);
      status.value = (index, null);
      try {
        final total = await File(video.videoPath!).length();
        await HomePanelLibrary.moveVideo(video, folder,
          cancelled: () => cancelled,
          onProgress: (bytes) => status.value = (index, total == 0 ? null : bytes / total));
        moved++;
      } on MoveCancelled {
        break;
      } catch (e) {
        AppLog.logE('Failed to move video $name: $e');
        failures.add('$name: ${e is FileSystemException ? e.message.tr : e}');
      }
    }

    done = true;
    if (progress.isActive) navigator.removeRoute(progress);
    _controller.cart.refresh();

    if (moved > 0) await HelperToast.info('@length videos moved'.trParams({'length': '$moved'}));
    if (cancelled) await HelperToast.warn('Move cancelled'.tr);
    if (failures.isNotEmpty) await HelperToast.error('${'Failed to move:'.tr}\n${failures.join('\n')}');
    if (moved > 0) await _controller.refreshVideoContent();
  }

  // ────────────────────────────────────────────────────────────────
  // ? Play Videos
  // ────────────────────────────────────────────────────────────────
  static Future<void> _playVideos() async {
    final videos = _controller.cart.toList();
    await Overlayment.dismissLast();
    await HelperOpener.openVideoPlaylist(videos);
  }

  static Future<void> _openInGridPlayer() async {
    await Overlayment.dismissLast();
    await Get.to(() => const PlayerMultiView(), arguments: _controller.cart.toList());

  }

  // ────────────────────────────────────────────────────────────────
  // * Refresh State
  // ────────────────────────────────────────────────────────────────
  static Future<void> _refreshState() async {
    await 300.milliseconds.delay();
    await HomePanelLibrary.doRescanAllVideoFromLibrary(_controller.library);
  }

}
