import 'dart:math' as math;
import 'dart:ui' show FontFeature;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:hugeicons/hugeicons.dart';
import 'package:path/path.dart' as p;

import '../../../core/app_color.dart';
import '../../../core/app_translations.dart';
import '../../../data/database/db_library.dart';
import '../../../data/database/db_videos.dart';
import '../../../data/database/library_health_check.dart';
import '../../../data/database/library_recovery.dart';
import '../../../data/models/videos_entity.dart';
import '../../../utils/helper_opener.dart';
import '../../widgets/widget_controls.dart';
import '../../widgets/widget_style.dart';
import '../../widgets/widget_surfaces.dart';
import '../../widgets/widget_thumbnail.dart';
import 'home_panel_library.dart';
import 'home_panel_library_recovery.dart';

typedef MetadataRepairProgress = ({int processed, int total, int updated});

class LibraryHealthDialog extends StatefulWidget {
  const LibraryHealthDialog({super.key, required this.check, this.root, this.openVideoInfo = HelperOpener.openVideoInfo, this.repairMetadata});

  final String? root;
  final Future<List<LibraryHealthIssue>> check;
  final Future<void> Function(dynamic) openVideoInfo;
  final Future<List<LibraryHealthIssue>> Function(Set<String>, ValueChanged<MetadataRepairProgress>)? repairMetadata;

  @override
  State<LibraryHealthDialog> createState() => _LibraryHealthDialogState();
}

class _LibraryHealthDialogState extends State<LibraryHealthDialog> {
  final _scroll = ScrollController();
  final _videos = <String, Future<Videos?>>{};
  LibraryHealthStatus? _selected;
  String _query = '', _copiedPath = '';
  String? _openError;
  bool _opening = false;
  bool _deleting = false;
  MetadataRepairProgress? _repairProgress;
  final _removedPaths = <String>{};
  final _selectedPaths = <String>{};
  Future<List<LibraryHealthIssue>>? _updated;
  bool get _repairing => _repairProgress != null;
  bool get _busy => _opening || _deleting || _repairing;

  Future<void> _resolve({LibraryHealthIssue? issue, bool search = false}) async {
    if (_busy) return;
    setState(() { _opening = true; _openError = null; });
    try {
      if (issue?.status == LibraryHealthStatus.missingFolder) {
        await HomePanelLibrary.locateFolder((await DBLibrary.getByRootFolder(issue!.path)).single);
      } else if (issue?.details.contains('File changed') == true) {
        final video = await DBVideos.getByVideoPath(issue!.path, includeHidden: true);
        if (video != null) await VideoRecoveryDialog.recover(video: video, pickFile: true);
      } else if (issue?.status == LibraryHealthStatus.review) {
        final video = await DBVideos.getByVideoPath(issue!.path, includeHidden: true);
        if (video == null) throw StateError('Video is no longer in the library.');
        final result = await LibraryRecovery.search(video: video);
        final choices = [...result.matches, ...?result.candidates[issue.path]];
        if (choices.isNotEmpty) {
          final selected = await VideoRecoveryDialog.review(choices, result.matches);
          if (selected != null) await HomePanelLibrary.reconnect(selected);
        }
      } else if (search || issue?.status == LibraryHealthStatus.missingFile) {
        final video = issue == null ? null : await DBVideos.getByVideoPath(issue.path, includeHidden: true);
        if (issue != null && video == null) throw StateError('Video is no longer in the library.');
        await VideoRecoveryDialog.recover(video: video, pickFile: video != null, sourceRoot: widget.root);
      } else {
        await HomePanelLibrary.doRescanAllVideoFromLibrary(await DBLibrary.getAll(),
          roots: widget.root == null ? null : {widget.root!});
      }
      if (mounted) {
        _videos.clear();
        _selectedPaths.clear();
        _updated = LibraryHealthCheck.run();
      }
    } catch (e) {
      if (mounted) _openError = e is StateError ? '${e.message}'.tr : 'Could not reconnect video. Try again.'.tr;
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  String _label(LibraryHealthStatus status) => switch (status) {
    LibraryHealthStatus.missingFolder => 'Missing folders',
    LibraryHealthStatus.review => 'Needs review',
    LibraryHealthStatus.offlineDrive => 'Offline drives',
    LibraryHealthStatus.missingFile => 'Missing files',
    LibraryHealthStatus.incompleteMetadata => 'Incomplete metadata',
    LibraryHealthStatus.unreadableFile => 'Unreadable files',
  };

  String _field(String field) => switch (field) {
    'video_code' => 'Video Code',
    'title' => 'Title',
    'poster' => 'Poster',
    'release_date' => 'Release Date',
    'duration' => 'Duration',
    'actress' => 'Actress',
    'category' => 'Category',
    _ => field,
  };

  Color _color(LibraryHealthStatus status) => switch (status) {
    LibraryHealthStatus.missingFile || LibraryHealthStatus.unreadableFile => Theme.of(context).colorScheme.error,
    _ => AppColor.accentForeground,
  };

  Future<void> _openVideoInfo(String path) async {
    if (_busy) return;
    setState(() { _opening = true; _openError = null; });
    Videos? video;
    try {
      video = await DBVideos.getByVideoPath(path, includeHidden: true);
      if (!mounted) return;
      if (video == null) {
        setState(() => _openError = 'Video is no longer in the library.'.tr);
        return;
      }
    } catch (_) {
      if (mounted) setState(() => _openError = 'Could not open video info.'.tr);
      return;
    } finally {
      if (mounted) setState(() => _opening = false);
    }
    if (!mounted) return;
    await widget.openVideoInfo(video);
  }

  Future<void> _deleteMissingFiles(List<LibraryHealthIssue> issues) async {
    if (_busy) return;
    final paths = issues.where((issue) => _selectedPaths.contains(issue.path) && issue.status == LibraryHealthStatus.missingFile
      && issue.path.isNotEmpty && !issue.details.contains('Library folder')).map((issue) => issue.path).toSet().toList();
    if (paths.isEmpty) return;
    setState(() { _deleting = true; _openError = null; });
    try {
      final confirmed = await showDialog<bool>(context: context, builder: (context) => AppConfirmDialog(
        icon: Icons.delete_outline,
        subtitle: 'Review what will be moved.'.tr,
        title: 'Move to Deleted Items?'.tr,
        content: Text('Move @count selected records to Deleted Items? Files on disk are kept.'.trParams({'count': '${paths.length}'})),
        actions: [
          AppDialogAction(onPressed: () => Navigator.pop(context, false), child: Text('Cancel'.tr)),
          AppDialogAction(isDestructiveAction: true, onPressed: () => Navigator.pop(context, true), child: Text('Move to Deleted Items'.tr)),
        ],
      ));
      if (confirmed != true || !mounted) return;
      final removed = await LibraryHealthCheck.deleteMissingFiles(paths);
      if (mounted) setState(() { _removedPaths.addAll(removed); _selectedPaths.clear(); });
    } catch (_) {
      if (mounted) setState(() => _openError = 'Could not delete missing file records. Try again.'.tr);
    } finally {
      if (mounted) setState(() => _deleting = false);
    }
  }

  Future<void> _repair(List<LibraryHealthIssue> visible) async {
    final repair = widget.repairMetadata;
    if (_busy || repair == null) return;
    final paths = visible.where((issue) => issue.status == LibraryHealthStatus.incompleteMetadata && issue.path.isNotEmpty)
      .map((issue) => issue.path).toSet();
    if (paths.isEmpty) return;
    setState(() {
      _repairProgress = (processed: 0, total: paths.length, updated: 0);
      _openError = null;
    });
    try {
      final report = await repair(paths, (progress) {
        if (mounted) setState(() => _repairProgress = progress);
      });
      if (mounted) {
        _videos.clear();
        _updated = Future.value(report);
      }
    } catch (e) {
      if (mounted) _openError = 'Metadata repair failed: @{e}'.trNamed({'e': '$e'});
    } finally {
      if (mounted) setState(() => _repairProgress = null);
    }
  }

  Widget _categoryFilter(LibraryHealthStatus? status, int count) {
    final selected = _selected == status;
    final label = (status == null ? 'All issues' : _label(status)).tr;
    final color = count == 0 ? AppColor.muted : status == null ? AppColor.text : _color(status);
    return Semantics(selected: selected, child: AppButton(
      variant: selected ? AppButtonVariant.tonal : AppButtonVariant.text,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      onPressed: _repairing ? null : () {
        setState(() => _selected = selected ? null : status);
        if (_scroll.hasClients) _scroll.jumpTo(0);
      },
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Flexible(child: Text(label, maxLines: 2, overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 11, fontWeight: selected || status == null ? FontWeight.w600 : FontWeight.w500,
            color: selected || count > 0 ? AppColor.text : AppColor.muted))),
        const SizedBox(width: 6),
        Container(
          constraints: const BoxConstraints(minWidth: 19),
          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
          decoration: BoxDecoration(
            color: count == 0 ? Colors.transparent : color.withValues(alpha: .10),
            borderRadius: BorderRadius.circular(AppStyle.radius),
          ),
          child: Text('$count', textAlign: TextAlign.center, style: TextStyle(fontSize: 11,
            fontFeatures: const [FontFeature.tabularFigures()], fontWeight: FontWeight.w600, color: color)),
        ),
      ]),
    ));
  }

  Widget _results(List<LibraryHealthIssue> report) {
    final root = widget.root;
    final issues = report.where((issue) => !_removedPaths.contains(issue.path) &&
      (root == null || issue.path == root || p.isWithin(root, issue.path)
        || issue.status == LibraryHealthStatus.offlineDrive && p.isWithin(issue.path, root))).toList();
    final visible = issues.where((issue) => (_selected == null || issue.status == _selected)
      && '${issue.path} ${issue.details.map((field) => _field(field).tr).join(' ')}'.toLowerCase().contains(_query)).toList();
    final counts = <LibraryHealthStatus, int>{};
    for (final issue in issues) {
      counts.update(issue.status, (count) => count + 1, ifAbsent: () => 1);
    }
    final showOfflineNote = counts.containsKey(LibraryHealthStatus.offlineDrive)
      && (_selected == null || _selected == LibraryHealthStatus.offlineDrive);
    final canDelete = _selectedPaths.isNotEmpty && _selected == LibraryHealthStatus.missingFile;
    final canRepair = widget.repairMetadata != null && _selected == LibraryHealthStatus.incompleteMetadata
      && visible.any((issue) => issue.path.isNotEmpty);
    final progress = _repairProgress;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        AppPanel(bordered: true, padding: const EdgeInsets.all(4), child: LayoutBuilder(builder: (_, constraints) {
          final width = constraints.maxWidth < 400 ? (constraints.maxWidth - 4) / 2 : null;
          return Wrap(spacing: 4, runSpacing: 2, children: [
            for (final status in [null, ...LibraryHealthStatus.values])
              SizedBox(width: width, child: _categoryFilter(status, status == null ? issues.length : counts[status] ?? 0)),
          ]);
        })),
        const SizedBox(height: 10),
        LayoutBuilder(builder: (_, constraints) => Row(children: [
          Expanded(child: AppTextField(
            placeholder: 'Search file, path or missing metadata'.tr,
            clearButtonMode: OverlayVisibilityMode.editing,
            enabled: !_repairing,
            prefix: Padding(padding: const EdgeInsets.only(left: 8),
              child: HugeIcon(icon: HugeIcons.strokeRoundedSearch01, size: AppStyle.iconSize, color: AppColor.muted)),
            onChanged: (value) {
              setState(() { _query = value.trim().toLowerCase(); _selectedPaths.clear(); });
              if (_scroll.hasClients) _scroll.jumpTo(0);
            },
          )),
          if (canRepair) ...[
            const SizedBox(width: 8),
            ConstrainedBox(constraints: BoxConstraints(maxWidth: constraints.maxWidth / 2), child: Tooltip(
              message: 'Repair Metadata from R18'.tr,
              child: AppButton(
                variant: AppButtonVariant.outlined,
                onPressed: _busy ? null : () => _repair(visible),
                child: Text('Repair Metadata from R18'.tr, maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
            )),
          ],
        ])),
        if (progress != null) ...[
          const SizedBox(height: 8),
          Text('@{processed} of @{total} processed · @{updated} updated'.trNamed({
            'processed': '${progress.processed}', 'total': '${progress.total}', 'updated': '${progress.updated}',
          }), style: TextStyle(fontSize: 11, color: AppColor.muted)),
          const SizedBox(height: 5),
          LinearProgressIndicator(value: progress.total == 0 ? 1 : progress.processed / progress.total),
        ],
      ])),
      if (showOfflineNote || _query.isNotEmpty || canDelete)
        Padding(padding: const EdgeInsets.fromLTRB(16, 6, 16, 0), child: Row(children: [
          Expanded(child: showOfflineNote
            ? Tooltip(message: 'Reconnect offline drives before checking again. Their files are not marked missing.'.tr,
                child: Text('Offline drives are not counted as missing files.'.tr, maxLines: 2, overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: AppColor.muted)))
            : const SizedBox.shrink()),
          if (_query.isNotEmpty)
            Padding(padding: const EdgeInsets.only(left: 8), child: Text('${'Results'.tr} · ${visible.length}',
              style: TextStyle(fontSize: 11, color: AppColor.muted))),
          if (canDelete)
            AppIconButton(tooltip: 'Move to Deleted Items'.tr, icon: const Icon(Icons.delete_outline, size: 16),
              onPressed: _busy ? null : () => _deleteMissingFiles(visible)),
        ])),
      Divider(height: 16, thickness: .5, color: AppColor.border),
      Expanded(child: visible.isEmpty
        ? Center(child: Padding(padding: const EdgeInsets.all(16), child: Column(mainAxisSize: MainAxisSize.min, children: [
            HugeIcon(icon: issues.isEmpty ? HugeIcons.strokeRoundedCheckmarkCircle02 : HugeIcons.strokeRoundedSearch01,
              size: 28, color: issues.isEmpty ? AppColor.success : AppColor.muted),
            const SizedBox(height: 10),
            Text((issues.isEmpty ? 'No library issues found.' : 'No matching issues.').tr,
              textAlign: TextAlign.center),
          ])))
        : Scrollbar(controller: _scroll, thumbVisibility: true, child: ListView.separated(
            controller: _scroll, padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            itemCount: visible.length,
            separatorBuilder: (_, _) => Divider(height: 16, thickness: .5, color: AppColor.border),
            itemBuilder: (_, index) {
              final issue = visible[index];
              final isVideo = issue.status != LibraryHealthStatus.offlineDrive && issue.path.isNotEmpty
                && !issue.details.contains('Library folder');
              final row = Material(color: Colors.transparent, child: InkWell(
                borderRadius: BorderRadius.circular(AppStyle.radius),
                onTap: isVideo && !_busy
                  ? () => _openVideoInfo(issue.path) : null,
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                if (isVideo && _selected == LibraryHealthStatus.missingFile)
                  Checkbox(value: _selectedPaths.contains(issue.path), onChanged: _busy ? null : (checked) {
                    setState(() {
                      if (checked == true) { _selectedPaths.add(issue.path); } else { _selectedPaths.remove(issue.path); }
                    });
                  }),
                if (isVideo)
                  Padding(padding: const EdgeInsets.only(right: 10), child: IgnorePointer(child: ClipRRect(
                    borderRadius: BorderRadius.circular(AppStyle.radius),
                    child: FutureBuilder<Videos?>(
                      key: ValueKey(issue.path),
                      future: _videos.putIfAbsent(issue.path, () => DBVideos.getByVideoPath(issue.path, includeHidden: true)),
                      builder: (_, snapshot) {
                        if (snapshot.connectionState != ConnectionState.done) {
                          return const SizedBox(width: 64, height: 80, child: Center(child: CupertinoActivityIndicator()));
                        }
                        final video = snapshot.data;
                        final poster = (video?.poster ?? '').trim();
                        return ExThumbnail(imageUrl: poster.isNotEmpty ? poster : video?.fanArt ?? '',
                          videoPath: issue.path, videoCode: video?.videoCode, width: 64, height: 80, prefix: 1.9);
                      },
                    ),
                  )))
                else
                Padding(padding: const EdgeInsets.only(top: 2, right: 10),
                  child: HugeIcon(icon: issue.status == LibraryHealthStatus.offlineDrive
                    ? HugeIcons.strokeRoundedFolder01 : HugeIcons.strokeRoundedFile01,
                    size: AppStyle.iconSize, color: _color(issue.status))),
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(issue.path.isEmpty ? 'Missing path'.tr : p.basename(issue.path),
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 4),
                  Tooltip(message: issue.path, child: Text(issue.path.isEmpty ? 'Missing path'.tr : p.dirname(issue.path),
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: AppColor.muted))),
                  const SizedBox(height: 6),
                  if (_selected == null || issue.details.isEmpty)
                    Text(_label(issue.status).tr, style: TextStyle(fontSize: 11, color: _color(issue.status))),
                  if (issue.status != LibraryHealthStatus.incompleteMetadata && issue.path.isNotEmpty)
                    AppButton(label: switch (issue.status) {
                      LibraryHealthStatus.missingFile => 'Locate file'.tr,
                      LibraryHealthStatus.missingFolder => 'Locate folder'.tr,
                      LibraryHealthStatus.review => (issue.details.isEmpty ? 'Review matches' : 'Locate file').tr,
                      _ => 'Retry'.tr,
                    }, height: 26, labelSize: 11, padding: EdgeInsets.zero,
                      onPressed: _busy ? null : () => _resolve(issue: issue)),
                  if (issue.details.isNotEmpty)
                    Text(issue.status == LibraryHealthStatus.incompleteMetadata
                      ? 'Missing: @{fields}'.trNamed({'fields': issue.details.map((field) => _field(field).tr).join(', ')})
                      : issue.details.map((field) => _field(field).tr).join(', '),
                      style: TextStyle(fontSize: 11, color: AppColor.muted)),
                ])),
                const SizedBox(width: 8),
                AppIconButton(
                  tooltip: (_copiedPath == issue.path ? 'Copied' : 'Copy path').tr,
                  icon: HugeIcon(icon: _copiedPath == issue.path ? HugeIcons.strokeRoundedCheckmarkCircle02 : HugeIcons.strokeRoundedCopy01,
                    size: AppStyle.iconSize, color: AppColor.muted),
                  onPressed: issue.path.isEmpty ? null : () async {
                    await Clipboard.setData(ClipboardData(text: issue.path));
                    if (mounted) setState(() => _copiedPath = issue.path);
                  },
                ),
              ])));
              return isVideo ? ExVideoContextMenu(videoPath: issue.path, child: row) : row;
            },
          ))),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    AppColor.dependOn(context);
    return PopScope(canPop: !_busy, child: AppDialog(child: SizedBox(
      width: math.min(640, MediaQuery.sizeOf(context).width - 32),
      height: math.min(560, MediaQuery.sizeOf(context).height * .85),
      child: DefaultTextStyle.merge(style: TextStyle(fontSize: AppStyle.fontSize, color: AppColor.text),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(padding: const EdgeInsets.all(16), child: AppDialogHeader(
            icon: Icons.folder_outlined,
            title: 'Library Issues'.tr,
            subtitle: widget.root ?? 'Review unavailable files and reconnect moved videos.'.tr,
            subtitleMaxLines: 2,
          )),
          if (_openError != null) Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Text(_openError!, style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.error))),
          Expanded(child: FutureBuilder<List<LibraryHealthIssue>>(
            future: _updated ?? widget.check,
            builder: (context, snapshot) {
              if (snapshot.hasError) return Center(child: Padding(padding: const EdgeInsets.all(24),
                child: Text('Health check failed. Check folder permissions and try again.'.tr, textAlign: TextAlign.center)));
              if (!snapshot.hasData) return Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
                const CupertinoActivityIndicator(), const SizedBox(height: 12), Text('Checking library…'.tr),
              ]));
              return _results(snapshot.data!);
            },
          )),
          Divider(height: 1, thickness: .5, color: AppColor.border),
          Padding(padding: const EdgeInsets.all(12), child: Row(children: [
            if (_opening) const CupertinoActivityIndicator(),
            if (_deleting) Text('Deleting…'.tr),
            Expanded(child: Wrap(spacing: 6, runSpacing: 6, children: [
              AppButton(label: 'Search folder'.tr, variant: AppButtonVariant.outlined, onPressed: _busy ? null : () => _resolve(search: true)),
              AppButton(label: 'Find missing'.tr, variant: AppButtonVariant.outlined, onPressed: _busy ? null : () => _resolve()),
            ])),
            const SizedBox(width: 8),
            AppButton(label: 'Close'.tr, variant: AppButtonVariant.outlined,
              onPressed: _busy ? null : () => Navigator.of(context).pop()),
          ])),
        ])),
    )));
  }
}
