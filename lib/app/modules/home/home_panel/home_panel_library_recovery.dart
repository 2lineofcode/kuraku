import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:path/path.dart' as p;

import '../../../core/app_color.dart';
import '../../../data/database/_init_db.dart';
import '../../../data/database/db_videos.dart';
import '../../../data/database/library_availability.dart';
import '../../../data/database/library_health_check.dart';
import '../../../data/database/library_recovery.dart';
import '../../../data/models/videos_entity.dart';
import '../../../utils/helper_file_picker.dart';
import '../../../utils/helper_toast.dart';
import '../../widgets/widget_controls.dart';
import '../../widgets/widget_surfaces.dart';
import 'home_panel_library.dart';

class VideoRecoveryDialog extends StatefulWidget {
  const VideoRecoveryDialog({super.key, required this.video, this.replaced = false});

  final bool replaced;

  final Videos video;

  static Future<bool> readable(String path) async {
    if (LibraryAvailability.offline(path)) return false;
    try {
      final file = await File(path).open();
      try {
        return (await file.read(1)).isNotEmpty;
      } finally {
        await file.close();
      }
    } on FileSystemException {
      return false;
    }
  }

  static Future<bool> recover({Videos? video, bool pickFile = false, String? sourceRoot}) async {
    final originalRoot = video?.rootPath;
    String? file, folder;
    if (pickFile) {
      final picked = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: HelperFilePicker.videoExtensions);
      if (picked.isEmpty) return false;
      file = picked.single.path;
      if (file == null) return false;
    } else {
      folder = await FilePicker.getDirectoryPath();
      if (folder == null) return false;
    }
    final result = await LibraryRecovery.search(video: video, file: file, folder: folder, sourceRoot: sourceRoot);
    final choices = [...result.matches, ...result.candidates.values.expand((items) => items)];
    if (choices.isEmpty) {
      await HelperToast.warn('No matching video found'.tr);
      return false;
    }
    List<RecoveryMatch>? selected;
    if (file != null && result.matches.length == 1 && result.matches.single.destinationId == null) {
      selected = result.matches;
    } else {
      selected = await review(choices, result.matches);
    }
    if (selected == null || selected.isEmpty) return false;
    await HomePanelLibrary.reconnect(selected);
    if (video != null) {
      final updated = await DBVideos.getByID(video.id!);
      video.videoPath = updated.videoPath;
      video.rootPath = updated.rootPath;
      if (file != null) {
        try {
          final others = await LibraryRecovery.search(folder: p.dirname(file), sourceRoot: originalRoot);
          if (others.matches.isNotEmpty) {
            final extra = await review(others.matches, others.matches);
            if (extra != null) await HomePanelLibrary.reconnect(extra);
          }
        } catch (_) {
          await HelperToast.warn('Could not reconnect other videos. Try again.'.tr);
        }
      }
    }
    return true;
  }

  static Future<List<RecoveryMatch>?> review(List<RecoveryMatch> choices, List<RecoveryMatch> verified) {
    return showDialog<List<RecoveryMatch>>(context: Get.context!, builder: (context) => AppDialog(
      icon: Icons.fact_check_outlined,
      subtitle: 'Check the matches before reconnecting files.'.tr,
      title: 'Review matches'.tr,
      content: SizedBox(height: 280, child: ListView.separated(
        itemCount: choices.length, separatorBuilder: (_, _) => const Divider(),
        itemBuilder: (_, index) {
          final match = choices[index];
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(match.source.videoPath!, style: TextStyle(fontSize: 12, color: AppColor.muted)),
            Text('→ ${match.path}', style: const TextStyle(fontWeight: FontWeight.w600)),
            if (match.destinationId != null) Text('This will merge the existing entry and its history.'.tr),
            if (!match.verified) Text('No original fingerprint. Confirm this file manually.'.tr),
            AppButton(label: 'Reconnect'.tr, onPressed: () => Navigator.pop(context, [match])),
          ]);
        })),
      actions: [
        AppButton(label: 'Cancel'.tr, variant: AppButtonVariant.outlined, onPressed: () => Navigator.pop(context)),
        if (verified.length > 1) AppButton(label: 'Reconnect @count'.trParams({'count': '${verified.length}'}),
          variant: AppButtonVariant.outlined, onPressed: () => Navigator.pop(context, verified)),
      ],
    ));
  }

  @override
  State<VideoRecoveryDialog> createState() => _VideoRecoveryDialogState();
}

class _VideoRecoveryDialogState extends State<VideoRecoveryDialog> {
  Timer? _timer;
  bool _busy = false, _checking = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 2), (_) => _retry());
    WidgetsBinding.instance.addPostFrameCallback((_) => _retry());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _retry() async {
    if (_checking || _busy || !mounted || ModalRoute.of(context)?.isCurrent != true) return;
    if (!Get.isRegistered<DBService>()) return;
    _checking = true;
    try {
      final current = await DBVideos.getTrackedByID(widget.video.id!);
      if (current == null) {
        _timer?.cancel();
        if (mounted) setState(() => _error = 'Video is no longer in the library.'.tr);
        return;
      }
      final ready = await VideoRecoveryDialog.readable(current.videoPath!) &&
        !await LibraryRecovery.replaced(current.videoPath!);
      if (ready && mounted && !_busy && ModalRoute.of(context)?.isCurrent == true) {
        widget.video.videoPath = current.videoPath;
        widget.video.rootPath = current.rootPath;
        _timer?.cancel();
        Navigator.pop(context, true);
      }
    } catch (_) {
      if (mounted && !_busy) setState(() => _error = 'Could not reconnect video. Try again.'.tr);
    } finally {
      _checking = false;
    }
  }

  Future<void> _locate(bool file) async {
    setState(() { _busy = true; _error = null; });
    try {
      final done = await VideoRecoveryDialog.recover(video: widget.video, pickFile: file);
      if (done && mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) setState(() => _error = e is StateError ? '${e.message}'.tr : 'Could not reconnect video. Try again.'.tr);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final path = widget.video.videoPath!;
    final drive = LibraryHealthCheck.driveRoot(path);
    return Obx(() {
      final offline = LibraryAvailability.offline(path);
      final unreadable = !offline && !widget.replaced && File(path).existsSync();
      return PopScope(canPop: !_busy, child: AppDialog(
        icon: Icons.link_off,
        subtitle: 'Reconnect the file to resume playback.'.tr,
        title: (offline ? 'Drive offline' : unreadable ? 'Unreadable file' : 'Video unavailable').tr,
        content: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(p.basename(path), style: const TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          Text(offline ? 'Connect @drive to resume playback automatically.'.trParams({'drive': p.basename(drive ?? path)})
            : widget.replaced ? 'The file at this location has changed. Locate the original video.'.tr
            : unreadable ? 'Check file permissions and try again.'.tr : 'This video may have moved or been renamed.'.tr),
          const SizedBox(height: 8),
          SelectableText(path, style: TextStyle(fontSize: 12, color: AppColor.muted)),
          if (_busy) const LinearProgressIndicator(),
          if (_error != null) Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        ]),
        actions: [
          AppButton(label: 'Cancel'.tr, variant: AppButtonVariant.outlined, onPressed: _busy ? null : () => Navigator.pop(context)),
          if (!unreadable) AppButton(label: 'Search folder'.tr, variant: AppButtonVariant.outlined, onPressed: _busy ? null : () => _locate(false)),
          AppButton(label: (unreadable ? 'Retry' : 'Locate file').tr, variant: AppButtonVariant.outlined,
            onPressed: _busy ? null : unreadable ? _retry : () => _locate(true)),
        ],
      ));
    });
  }
}
