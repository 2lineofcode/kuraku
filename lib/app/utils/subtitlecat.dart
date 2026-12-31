import 'dart:io';

import 'package:dio/dio.dart';
import 'package:html/parser.dart' as html;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'helper_misc.dart';

class SubtitleCatResult {
  const SubtitleCatResult({required this.title, required this.url, required this.details});

  final String title;
  final Uri url;
  /// Source language, size and download count as shown by the site.
  final String details;
}

/// SubtitleCat has no public API, so this reads its HTML pages.
class SubtitleCat {
  SubtitleCat({Dio? dio}) : _dio = dio ?? Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 15), receiveTimeout: const Duration(seconds: 30),
  ));

  static final _site = Uri.parse('https://www.subtitlecat.com/');

  static final _cue = RegExp(r'\d{1,2}:\d{2}:\d{2}[,.]\d{1,3}\s*-->');

  final Dio _dio;

  Future<List<SubtitleCatResult>> search(String query) async =>
      parseResults(await _page(_site.resolve('index.php').replace(queryParameters: {'search': query.trim()})));

  /// Download link for [language] (`id`, `en`), or null when the site has no file for it yet.
  Future<Uri?> downloadUrl(SubtitleCatResult result, String language) async =>
      parseDownloadUrl(await _page(result.url), language);

  /// Saves next to the video without replacing existing files, falling back to a temporary folder.
  Future<String> download(Uri url, {required String language, String? videoPath}) async {
    final response = await _dio.getUri<List<int>>(url, options: Options(responseType: ResponseType.bytes));
    final bytes = response.data ?? const <int>[];
    // Some files on the site are error pages that were machine translated, served with status 200.
    // Null bytes are dropped so UTF-16 files still match.
    if (!_cue.hasMatch(String.fromCharCodes(bytes.where((byte) => byte != 0)))) {
      throw const FormatException('Not a subtitle file');
    }

    final local = videoPath != null && p.isAbsolute(videoPath) && await File(videoPath).exists();
    if (local) {
      try {
        return await _save(p.dirname(videoPath), p.basenameWithoutExtension(videoPath), language, bytes);
      } on FileSystemException {
        // read-only drive
      }
    }
    final name = local ? p.basenameWithoutExtension(videoPath) : p.basenameWithoutExtension(url.pathSegments.last);
    return _save((await getTemporaryDirectory()).path, name, language, bytes);
  }

  Future<String> _save(String folder, String name, String language, List<int> bytes) async {
    var file = File(p.join(folder, '$name.$language.srt'));
    for (var copy = 2; await file.exists(); copy++) {
      file = File(p.join(folder, '$name.$language-$copy.srt'));
    }
    await file.writeAsBytes(bytes, flush: true);
    HelperMisc.clearSubtitleFileCache();
    return file.path;
  }

  Future<String> _page(Uri url) async =>
      (await _dio.getUri<String>(url, options: Options(responseType: ResponseType.plain))).data ?? '';

  static List<SubtitleCatResult> parseResults(String page) => [
    for (final row in html.parse(page).querySelectorAll('tr'))
      if (row.querySelector('td a[href^="subs/"]') case final link?)
        SubtitleCatResult(
          title: link.text.trim(),
          url: _site.resolve(link.attributes['href']!),
          details: [
            link.parent!.text.replaceFirst(link.text, '').replaceAll(RegExp(r'[()]'), '').trim(),
            ...row.querySelectorAll('.sub-table__metric-value').map((value) => value.text.trim()).take(2),
          ].where((text) => text.isNotEmpty).join(' · '),
        ),
  ];

  static Uri? parseDownloadUrl(String page, String language) {
    final href = html.parse(page).querySelector('a#download_$language')?.attributes['href'];
    return href == null ? null : _site.resolve(href);
  }
}
