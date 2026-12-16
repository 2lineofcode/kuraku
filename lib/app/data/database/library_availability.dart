import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:path/path.dart' as p;

import '../../core/app_setting.dart';
import '../models/library_entity.dart';
import 'library_health_check.dart';

class LibraryAvailability {
  static final roots = <String, LibraryHealthStatus>{}.obs;
  static final suggestions = <String, String>{}.obs;
  static final _volumes = <String, String>{};
  static int _revision = 0;

  static bool offline(String path) => roots.entries.any((entry) =>
    entry.value == LibraryHealthStatus.offlineDrive && (entry.key == path || p.isWithin(entry.key, path)));

  static Future<String?> _volumeId(String mount) async {
    try {
      if (Platform.isMacOS) {
        final info = await Process.run('/usr/sbin/diskutil', ['info', mount], environment: {'LC_ALL': 'C'});
        return RegExp(r'Volume UUID:\s*([\da-fA-F-]+)').firstMatch('${info.stdout}')?.group(1);
      }
      if (Platform.isLinux) {
        final info = await Process.run('findmnt', ['-n', '-o', 'UUID', '--mountpoint', mount]);
        if (info.exitCode == 0) return '${info.stdout}'.trim();
      }
    } on ProcessException {
      return null;
    }
    return null;
  }

  static Future<Set<String>> update(List<Library> libraries) async {
    final revision = ++_revision;
    final external = libraries.any((library) => LibraryHealthCheck.driveRoot(library.rootFolder ?? '') != null);
    final mounts = external ? await LibraryHealthCheck.mountedRootsNow() : <String>{};
    final issues = await LibraryHealthCheck.inspect(libraries, [], mountedRoots: mounts);
    final next = <String, LibraryHealthStatus>{};
    final locations = <String, String>{};
    final checked = <String>{};
    if (revision != _revision) return {};
    _volumes.removeWhere((mount, _) => !mounts.contains(mount));
    for (final library in libraries) {
      final root = library.rootFolder ?? '';
      final drive = LibraryHealthCheck.driveRoot(root);
      for (final issue in issues) {
        if (issue.path == root || issue.path == drive) next[root] = issue.status;
      }
      if (drive == null || library.id == null || !Get.isRegistered<AppSettingService>()) continue;
      final pref = Get.find<AppSettingService>().pref;
      final key = 'libraryVolume.${library.id}';
      final saved = pref.read(key);
      final expected = saved is Map && saved['root'] == root ? saved['uuid'] : null;
      for (final mount in mounts.where((path) => LibraryHealthCheck.driveRoot(path) == path)) {
        if (mount != drive && (expected == null || _volumes[drive] == expected)) continue;
        if (_volumes.containsKey(mount) || !checked.add(mount)) continue;
        final uuid = await _volumeId(mount);
        if (revision != _revision) return {};
        if (uuid != null && uuid.isNotEmpty) _volumes[mount] = uuid;
      }
      final actual = _volumes[drive];
      if (expected == null && actual != null && actual.isNotEmpty && !next.containsKey(root)) {
        await pref.write(key, {'root': root, 'uuid': actual});
      } else if (expected != null && expected != actual) {
        if (actual != null && actual.isNotEmpty) next[root] = LibraryHealthStatus.offlineDrive;
        final alternatives = _volumes.keys.where((mount) => _volumes[mount] == expected).toList();
        if (alternatives.length == 1) {
          final path = p.join(alternatives.single, p.relative(root, from: drive));
          if (await Directory(path).exists()) locations[root] = path;
        }
      }
    }
    if (revision != _revision) return {};
    final changed = {...next.keys, ...roots.keys}..removeWhere((root) => next[root] == roots[root]);
    if (changed.isNotEmpty) roots.assignAll(next);
    if (!mapEquals(locations, suggestions)) suggestions.assignAll(locations);
    return changed;
  }

  static void reset() {
    _revision++;
    roots.clear();
    suggestions.clear();
    _volumes.clear();
  }
}
