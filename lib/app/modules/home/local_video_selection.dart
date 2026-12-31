import 'package:get/get.dart';

import '../../core/app_translations.dart';
import '../../data/database/db_library.dart';
import '../../data/database/db_videos.dart';
import '../../data/models/videos_entity.dart';
import '../../utils/helper_opener.dart';
import '../../utils/helper_toast.dart';
import '../player/player_multi_view.dart';
import 'home_controller.dart';
import 'home_panel/home_panel_playlist.dart';

mixin LocalVideoSelection {
  final selectedVideos = <Videos>{}.obs;
  bool get isClosed;
  int get selectionRevision;
  Iterable<Videos> get selectionSource;
  Future<void> refreshSelectionFiles();

  bool sameVideo(Videos a, Videos b) => a == b || a.id != null && a.id!.isNotEmpty && a.id == b.id;
  bool isSelected(Videos video) => selectedVideos.any((item) => sameVideo(item, video));
  List<Videos> get selectedInOrder {
    final result = <Videos>[];
    final seen = <Object>{};
    for (final video in selectionSource) {
      if (isSelected(video) && seen.add((video.id ?? '').isEmpty ? video : video.id!)) result.add(video);
    }
    return result;
  }

  void toggleSelection(Videos video) {
    if (isClosed || !selectionSource.any((item) => sameVideo(item, video))) return;
    if (isSelected(video)) { selectedVideos.removeWhere((item) => sameVideo(item, video)); } else { selectedVideos.add(video); }
  }

  Future<void> performSelectionAction(String action, List<Videos> selected) async {
    if (isClosed || selected.isEmpty) return;
    switch (action) {
      case 'play':
        await HelperOpener.openVideoPlaylist(selected);
        break;
      case 'playMulti':
        await Get.to(() => const PlayerMultiView(), arguments: selected);
        break;
      case 'cart':
        final home = Get.find<HomeController>();
        for (final video in selected) { home.addToCart(video); }
        await HelperToast.success('Selected videos are in cart'.tr);
        break;
      case 'playlist':
        await HomePanelPlaylist.showDialogAddToPlaylistItem(selected);
        break;
      case 'favorite':
        for (final video in selected) { await DBVideos.addToFavorite(video); }
        await HelperToast.success('Added @{length} video(s) to favorite'.trNamed({'length': '${selected.length}'}));
        break;
    }
  }

  Future<void> applyFileMoves(Map<String, Videos> files, Map<String, String> paths, List<String> missing) async {
    if (paths.isEmpty && missing.isEmpty) return;
    final moves = await DBLibrary.applyFileMoves(
      {for (final entry in files.entries) entry.key: entry.value.id}, paths, missing: missing);
    for (final move in moves) {
      final video = files[move['oldPath']]!;
      video.videoPath = move['newPath'];
      video.rootPath = move['newRoot'];
    }
    if (!isClosed) await refreshSelectionFiles();
  }

}
