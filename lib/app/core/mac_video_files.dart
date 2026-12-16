import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../utils/helper_file_picker.dart';

class MacVideoFiles extends ChangeNotifier {
  static const channel = MethodChannel('kuraku/video_files');
  final _pending = <String>[];

  bool get hasPending => _pending.isNotEmpty;

  Future<void> connect() async {
    channel.setMethodCallHandler((call) async {
      if (call.method != 'open') throw MissingPluginException(call.method);
      _enqueue(List<String>.from(call.arguments as List));
    });
    _enqueue(await channel.invokeListMethod<String>('listen') ?? []);
  }

  void _enqueue(List<String> paths) {
    final supported = paths.where(HelperFilePicker.isSupportedVideoPath).toList();
    if (supported.isEmpty) return;
    _pending.addAll(supported);
    notifyListeners();
  }

  List<String> takePending() {
    final paths = _pending.toSet().toList();
    _pending.clear();
    return paths;
  }
}
