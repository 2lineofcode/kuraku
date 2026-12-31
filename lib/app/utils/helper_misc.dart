import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:math' as m;

import 'package:audioplayers/audioplayers.dart';
import 'package:ex_kit/ex.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;

import '../../env.g.dart';
import '../core/app_translations.dart';
import '../core/const.dart';
import 'helper_toast.dart';

mixin HelperMisc {

  static String resolveVideoCode({String? videoCode, String? videoPath, String? title}) {
    for (final source in [videoCode ?? '', (videoPath ?? '').getFileName(), title ?? '']) {
      final code = source.getVideoCode();
      if (code.isValidVideoCode()) return code;
    }
    return '';
  }

  static String durationFormatDB(num durationInMinutes) {
    if (durationInMinutes < 0) {
      return 'Invalid duration'.tr;
    }

    final hours = durationInMinutes ~/ 60;
    final minutes = durationInMinutes % 60;

    if (hours > 0 && minutes > 0) {
      return '@{hours} hours, @{minutes} minutes'.trNamed({'hours': '$hours', 'minutes': '$minutes'});
    } else if (hours > 0) {
      return '@{hours} hours'.trNamed({'hours': '$hours'});
    } else if (minutes > 0) {
      return '@{minutes} minutes'.trNamed({'minutes': '$minutes'});
    } else {
      return '0 minutes'.tr;
    }
  }

  static String durationFormatFFmpeg(num totalSeconds) {
    if (totalSeconds.isNaN || totalSeconds.isInfinite) {
      return 'Invalid Duration'.tr;
    }
    if (totalSeconds < 0) return 'Invalid Duration (Negative)'.tr;

    int milliseconds = (totalSeconds * 1000).round();
    int hours = (milliseconds ~/ 3600000);
    milliseconds %= 3600000;
    int minutes = (milliseconds ~/ 60000);
    milliseconds %= 60000;
    int seconds = (milliseconds ~/ 1000);
    int remainingMilliseconds = milliseconds % 1000;
    List<String> parts = [];
    if (hours > 0) parts.add('@{hours} hour'.trNamed({'hours': '$hours'}));
    if (minutes > 0) parts.add('@{minutes} minutes'.trNamed({'minutes': '$minutes'}));

    if (remainingMilliseconds > 0 || (hours == 0 && minutes == 0 && seconds == 0 && totalSeconds > 0)) {
      if (remainingMilliseconds > 0) {
        //
      } else if (totalSeconds == 0) {
        return '0 second'.tr;
      }
    }

    if (parts.isEmpty) return '0 second'.tr;

    return parts.join(', ');
  }

  static void copyToClipboard(
    String? text, {
    bool? showToast = false,
    String? toastMessage,
    Duration? toastDuration,
    Alignment? alignment,
  }) {
    if (text == null || text.isEmpty) return;

    final data = ClipboardData(text: text);
    Clipboard.setData(data);

    if (showToast == true) {
      toastMessage ??= '[@{text}] Copied to clipboard'.trNamed({'text': '$text'});
      HelperToast.info(toastMessage, duration: toastDuration ?? 2.seconds, alignment: alignment, addToAppLog: false);
    }
  }

  static String formatActressName(String name) {
    String cleanAndFormatPart(String part) {
      String cleanedPart = part.replaceAll(RegExp(r'\d+'), '');
      if (cleanedPart.isEmpty) return '';
      return cleanedPart[0].toUpperCase() + cleanedPart.substring(1).toLowerCase();
    }

    if (name.contains('_') || name.contains('.')) {
      String namePart = name.split('.')[0];
      List<String> parts = namePart.split('_');

      List<String> formattedParts = parts.map((part) {
        return cleanAndFormatPart(part);
      }).toList();

      return formattedParts.reversed.join(' ');
    } else {
      List<String> parts = name.split(' ');

      List<String> formattedParts = parts.map((part) {
        return cleanAndFormatPart(part);
      }).toList();

      return formattedParts.join(' ');
    }
  }

  // Cards rebuild often, so each folder is listed at most once per 15 seconds.
  static final _subtitleFolders = <String, ({DateTime at, List<String> names})>{};

  static void clearSubtitleFileCache() => _subtitleFolders.clear();

  /// Whether `video.<language>.srt` (or a numbered copy) sits next to the video.
  static bool hasSubtitleFile(String videoPath, List<String> languages) {
    if (!p.isAbsolute(videoPath)) return false;
    final folder = p.dirname(videoPath);
    var cached = _subtitleFolders[folder];
    if (cached == null || DateTime.now().difference(cached.at) > const Duration(seconds: 15)) {
      var names = const <String>[];
      try {
        names = [
          for (final file in Directory(folder).listSync())
            if (_subtitleFile.hasMatch(file.path.toLowerCase())) p.basename(file.path).toLowerCase(),
        ];
      } on FileSystemException {
        // missing folder or unplugged drive
      }
      cached = _subtitleFolders[folder] = (at: DateTime.now(), names: names);
    }
    final stem = '${p.basenameWithoutExtension(videoPath).toLowerCase()}.';
    return cached.names.any((name) {
      if (!name.startsWith(stem)) return false;
      final suffix = _subtitleFile.matchAsPrefix(name, stem.length - 1);
      return languages.contains(suffix?.group(1));
    });
  }

  static final _subtitleFile = RegExp(r'(?:\.([a-z]{2,3})(?:-\d+)?)?\.(?:srt|vtt|ass|ssa)$');

  static String formatWatchTime(int seconds) {
    final duration = Duration(seconds: seconds);
    final minutes = duration.inMinutes % 60;
    return duration.inHours > 0 ? '${duration.inHours}h ${minutes}m' : '${minutes}m';
  }

  static String formatVideoQuality(String quality, {bool localized = true}) {
    final label = _formatVideoQuality(quality);
    return localized ? label.tr : label;
  }

  static String _formatVideoQuality(String quality) {
    if (quality.isEmptyOrNull) return '';
    quality = quality.trim().toLowerCase().replaceAll('×', 'x').replaceAll(RegExp(r'\s+'), '');
    if (['fhd', 'hd', 'sd', '2k', '4k', '8k'].contains(quality)) return quality.toUpperCase();

    const Map<String, String> videoQualities = {
      '3840x2160': '4K',
      '2560x1440': '2K (QHD)',
      '2048x1080': '2K (DCI)',
      '2224x1080': 'FHD+ (20:9)',
      '1920x1080': 'FHD (1080p)',
      '1920x816': 'FHD (Cinematic)', // Cinema standard 2.35:1
      '1920x800': 'FHD (Ultrawide)', // Cinema standard 21:9
      '1918x1036': 'FHD (Custom)',
      '1912x1088': 'FHD (Custom)',
      '1080x1920': 'FHD (Portrait)',
      '1280x720': 'HD (720p)',
      '720x1600': 'HD+ (20:9)',
      '720x1480': 'HD+ (18.5:9)',
      '720x1280': 'HD (Portrait)',
      '720x1278': 'HD (Custom)',
      '628x1080': 'FHD (Portrait)',
      '608x1080': 'FHD (Portrait)',
      '606x1080': 'FHD (Portrait)',
      '544x960': 'qHD (960p)',
      '540x960': 'qHD (960p)',
      '488x1080': 'FHD (Portrait)',
      '486x1080': 'FHD (Portrait)',
      '405x720': 'HD (Portrait)',
      '404x720': 'HD (Portrait)',
      '360x640': 'nHD (360p)',
      '854x480': 'SD (480p)',
    };

    final knownQuality = videoQualities[quality];
    if (knownQuality != null) {
      return knownQuality;
    }

    final parts = quality.split('x');
    if (parts.length != 2) return 'Unknown';
    final width = int.tryParse(parts[0]);
    final height = int.tryParse(parts[1]);
    if (width == null || height == null || width <= 0 || height <= 0) return 'Unknown';
    final longestSide = width > height ? width : height;
    if (longestSide >= 7680) return '8K';
    if (longestSide >= 3840) return '4K';
    if (longestSide >= 2560) return '2K (QHD)';
    if (height >= 1080)  return 'FHD (Potrait)';
    else if (height >= 720) return 'HD (Potrait)';
    else if (height >= 480) return 'SD (Potrait)';
    else if (height >= 360) return '360p (Potrait)';
    else if (height >= 240) return '240p (Potrait)';
    else if (height >= 144) return '144p (Potrait)';
    return 'Unknown';
  }

  static String timeAgo(String format, String datetime) {
    try {
      final date = datetime.toDateEx(format: format);
      final now = DateTime.now();
      final diff = now.difference(date);

      if (diff.inDays == 0) {
        return 'Today'.tr;
      } else if (diff.inDays == 1) {
        return 'Yesterday'.tr;
      } else if (diff.inDays > 1 && diff.inDays <= 7) {
        return '@{inDays} days ago'.trNamed({'inDays': '${diff.inDays}'});
      } else {
        return date.toStringEx(format: kMdY);
      }
    } catch (e) {
      return 'Invalid Date'.tr;
    }
  }

  static Map<String, int>? windowsStorageUsage(String path) {
    final read = ffi.DynamicLibrary.open('kernel32.dll').lookupFunction<
      ffi.Int32 Function(ffi.Pointer<Utf16>, ffi.Pointer<ffi.Uint64>, ffi.Pointer<ffi.Uint64>, ffi.Pointer<ffi.Uint64>),
      int Function(ffi.Pointer<Utf16>, ffi.Pointer<ffi.Uint64>, ffi.Pointer<ffi.Uint64>, ffi.Pointer<ffi.Uint64>)
    >('GetDiskFreeSpaceExW');
    final directory = path.toNativeUtf16();
    final free = calloc<ffi.Uint64>(), total = calloc<ffi.Uint64>(), available = calloc<ffi.Uint64>();
    try {
      if (read(directory, available, total, free) == 0) return null;
      return {'total': total.value, 'free': available.value};
    } finally {
      calloc.free(directory);
      calloc.free(free);
      calloc.free(total);
      calloc.free(available);
    }
  }

  static bool isExternalDrive(String? filePath) {
    if (filePath == null) return false;
    final path = Platform.isWindows ? filePath.toUpperCase() : filePath;

    if (Platform.isWindows) {
      if (path.length > 2 && path[1] == ':') {
        final driveLetter = path[0];
        return driveLetter.compareTo('E') > 0;
      }
      return path.startsWith(r'\\');
    } else if (Platform.isMacOS) {
      return path.startsWith('/Volumes/');
    } else if (Platform.isLinux) {
      return path.startsWith('/media/') || path.startsWith('/mnt/') || path.startsWith('/run/media/');
    }
    return false;
  }

  static List<String> linuxExternalMounts(String mountInfo) {
    final mounts = <String>{};
    for (final line in mountInfo.split('\n')) {
      final fields = line.split(' ');
      if (fields.length < 6) continue;
      final path = fields[4].replaceAllMapped(RegExp(r'\\([0-7]{3})'),
          (match) => String.fromCharCode(int.parse(match[1]!, radix: 8)));
      if (path.startsWith('/media/') || path.startsWith('/mnt/') || path.startsWith('/run/media/')) mounts.add(path);
    }
    return mounts.toList();
  }

  static Future<void> playSoundDownloadComplate() async {
    final player = AudioPlayer();
    await player.play(AssetSource('audio/download_complete.mp3'));
  }

}

// ────────────────────────────────────────────────────────────────
// ⵌ private class
// ────────────────────────────────────────────────────────────────
mixin _KurakuExtension {
  static const _videoCodePattern = r'([A-Za-z]{2,})-([A-Za-z]*[0-9]{2,5})(?![0-9])';
  static final _videoCodeExpression = RegExp(_videoCodePattern);
  static final _uuidExpression = RegExp(r'[0-9a-fA-F]{8}-(?:[0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}');
  static final _validVideoCodeExpression = RegExp('^$_videoCodePattern' r'(?:-[A-Za-z0-9]+)?$');

  static String __getVideoCode(String fileName) {
    final match = _videoCodeExpression.firstMatch(fileName.replaceAll(_uuidExpression, ' '));
    return match?.group(0)?.toUpperCase() ?? '';
  }

  static bool __isValidVideoCode(String code) => _validVideoCodeExpression.hasMatch(code);

  static String __getLastSegments(String path, {int n = 4}) {
    if (path.isEmpty) return '';
    List<String> segments = path.split('/').where((s) => s.isNotEmpty).toList();
    if (segments.length <= n) return path;
    segments = segments.sublist(segments.length - n);
    return '.../${segments.join('/')}';
  }

  // Markers must be whole words, so "-uniform" is not "-un" and "-enak" is not "-en".
  static final _enMarker = RegExp(r'-(en|eng|engsub)(?![a-z])');
  static final _genericSubMarker = RegExp(r'-subs?(?![a-z])');
  static final _idMarker = RegExp(r'-id(?![a-z])|(?<![a-z])(sub)?indo(nesian?)?(?![a-z])');
  static final _uncensoredMarker = RegExp(r'-(un|rm|uncen|uncensored)(?![a-z])|reduc(e|ing)[ ._-]?mosaic');

  /// File name in lower case, or empty when it has no video code.
  static String __markedName(String filepath) {
    final filename = filepath.getFileName().toLowerCase();
    return filename.getVideoCode() == '' ? '' : filename;
  }

  static bool __isHasEnSub(String filepath) {
    final filename = __markedName(filepath);
    // A bare "-sub" counts as English unless the name says Indonesian.
    return _enMarker.hasMatch(filename) || (_genericSubMarker.hasMatch(filename) && !_idMarker.hasMatch(filename))
        || HelperMisc.hasSubtitleFile(filepath, const ['en', 'eng']);
  }

  static bool __isHasIdSub(String filepath) =>
      _idMarker.hasMatch(__markedName(filepath)) || HelperMisc.hasSubtitleFile(filepath, const ['id', 'ind']);

  static bool __isHasUncensored(String filepath) => _uncensoredMarker.hasMatch(__markedName(filepath));

  static bool __isLtx(String filepath) => filepath.getFileName().toLowerCase().contains('ltx');
}


extension KurakuExtString on String {
  String getVideoCode() => _KurakuExtension.__getVideoCode(this);
  bool isValidVideoCode() => _KurakuExtension.__isValidVideoCode(this);
  String noExt() => replaceAll('.mp4', '').replaceAll('mp4', '');
  String getFileName() => split('/').last.split('\\').last;
  String getLastPath() => split('/').last.split('\\').last;
  String getLastSegments({int segment = 4}) => _KurakuExtension.__getLastSegments(this, n: segment);

  // ---
  String genImageUrl() {
    var output = trim();
    if (output.isEmpty) return '';
    final uri = Uri.tryParse(output);
    if (uri?.scheme == 'http' || uri?.scheme == 'https') return output;

    if (output.endsWith('.jpg')) output = output.substring(0, output.length - 4);
    if (output.endsWith('ps')) output = '${output.substring(0, output.length - 2)}pl';
    return '${Env.imgUrl}https://pics.dmm.co.jp/$output.jpg';
  }

  String genAvatarUrl() {
    if (startsWith('http')) return this;
    return '${Env.imgUrl}https://pics.dmm.co.jp/mono/actjpgs/$this';
  }

  String genTrailerUrl() => '${Env.vidUrl}${Uri.encodeComponent(this)}';

  // ---
  bool isHasEnSub() => _KurakuExtension.__isHasEnSub(this);
  bool isHasIdSub() => _KurakuExtension.__isHasIdSub(this);
  bool isHasUncensored() => _KurakuExtension.__isHasUncensored(this);
  bool isLtx() => _KurakuExtension.__isLtx(this);
}

extension KurakuExtDateTime on DateTime {
  bool isSameDay(DateTime other) {
    return year == other.year && month == other.month && day == other.day;
  }
}

extension KurakuExtNumber on num {
  String numberFormat() => NumberFormat.currency(locale: 'id', symbol: '', decimalDigits: 0).format(this);

  String toFileSizeFormat({int decimals = 2}) {
    if (this <= 0) return '0 B';
    
    const suffixes = ['B', 'KB', 'MB', 'GB', 'TB', 'PB'];
    
    // Using 1000 for decimal standard (common for storage)
    int i = (m.log(this) / m.log(1000)).floor();
    
    double value = this / m.pow(1000, i);
    
    return '${value.toStringAsFixed(decimals)} ${suffixes[i]}';
  }
}
