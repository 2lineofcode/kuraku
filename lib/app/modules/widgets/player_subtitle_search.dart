import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../utils/subtitlecat.dart';
import 'widget_controls.dart';
import 'widget_surfaces.dart';

/// Returns the path of the downloaded subtitle, or null when cancelled.
Future<String?> showSubtitleSearch(BuildContext context, {required String query, String? videoPath, SubtitleCat? source}) =>
    showDialog<String>(
      context: context,
      builder: (_) => _SubtitleSearchDialog(query: query, videoPath: videoPath, source: source ?? SubtitleCat()),
    );

class _SubtitleSearchDialog extends StatefulWidget {
  const _SubtitleSearchDialog({required this.query, required this.videoPath, required this.source});

  final String query;
  final String? videoPath;
  final SubtitleCat source;

  @override
  State<_SubtitleSearchDialog> createState() => _SubtitleSearchDialogState();
}

class _SubtitleSearchDialogState extends State<_SubtitleSearchDialog> {
  static const _languages = {'id': 'ID', 'en': 'EN'};

  late final _query = TextEditingController(text: widget.query);
  List<SubtitleCatResult>? _results;
  bool _busy = false;
  String? _message;

  @override
  void initState() {
    super.initState();
    if (widget.query.trim().isNotEmpty) _search();
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() { _busy = true; _message = null; });
    try {
      await action();
    } catch (e) {
      debugPrint('Subtitle search failed: $e');
      if (mounted) _message = 'Could not reach SubtitleCat. Please try again.'.tr;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _search() => _run(() async {
    if (_query.text.trim().isEmpty) return;
    _results = null;
    final results = await widget.source.search(_query.text);
    if (!mounted) return;
    _results = results;
    if (results.isEmpty) _message = 'No subtitles found'.tr;
  });

  Future<void> _download(SubtitleCatResult result, String language) => _run(() async {
    final url = await widget.source.downloadUrl(result, language);
    if (!mounted) return;
    if (url == null) {
      _message = 'Not available in this language'.tr;
      return;
    }
    try {
      final path = await widget.source.download(url, language: language, videoPath: widget.videoPath);
      if (mounted) Navigator.of(context).pop(path);
    } on FormatException {
      if (mounted) _message = 'This subtitle file is broken. Try another result.'.tr;
    }
  });

  @override
  Widget build(BuildContext context) => AppDialog(
    maxWidth: AppDialog.compactWidth,
    icon: Icons.subtitles_outlined,
    title: 'Search subtitles'.tr,
    subtitle: 'From subtitlecat.com. Your search text is sent to that site.'.tr,
    content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      AppTextField(
        controller: _query,
        autofocus: true,
        placeholder: 'Video code or title'.tr,
        textInputAction: TextInputAction.search,
        onSubmitted: (_) => _search(),
      ),
      SizedBox(height: 4, child: _busy ? const LinearProgressIndicator() : null),
      if (_message != null) Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text(_message!, textAlign: TextAlign.center),
      ),
      if (_results?.isNotEmpty == true) ConstrainedBox(
        // Shrinks on short windows so only the list scrolls, not the whole dialog.
        constraints: BoxConstraints(maxHeight: (MediaQuery.sizeOf(context).height * .85 - 240).clamp(96, 260)),
        child: Material(type: MaterialType.transparency, child: ListView(shrinkWrap: true, children: [
          for (final result in _results!) ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(result.title, maxLines: 2, overflow: TextOverflow.ellipsis),
            subtitle: Text(result.details, maxLines: 1, overflow: TextOverflow.ellipsis),
            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
              for (final language in _languages.entries) TextButton(
                onPressed: _busy ? null : () => _download(result, language.key),
                child: Text(language.value),
              ),
            ]),
          ),
        ])),
      ),
    ]),
    actions: [
      AppDialogAction(onPressed: () => Navigator.of(context).pop(), child: Text('Close'.tr)),
      AppDialogAction(isDefaultAction: true, onPressed: _busy ? null : _search, child: Text('Search'.tr)),
    ],
  );
}
