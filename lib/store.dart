/// Persistent state: settings, recent links, bulk done-state,
/// library scanning.
library;

import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class Settings {
  Settings({
    this.saveToPhotos = false,
    this.album = 'IGDL',
    this.parallel = 3,
    this.bulkLimit = 0,
    this.glass = true,
    this.dark = true,
    this.skipExisting = true,
  });

  bool saveToPhotos;
  String album;
  int parallel;

  /// Max posts scanned per bulk run. 0 = all.
  int bulkLimit;
  bool glass;
  bool dark;
  bool skipExisting;
}

class Store {
  Store._();
  static final Store instance = Store._();

  SharedPreferences? _prefs;
  final Settings settings = Settings();
  List<String> recent = [];

  /// Bulk resume: username -> set of finished shortcodes.
  final Map<String, Set<String>> _done = {};

  Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
    final p = _prefs!;
    settings.saveToPhotos = p.getBool('saveToPhotos') ?? false;
    // Simple-UI update: downloads stay in the app unless the user
    // turns Photos saving on again themselves.
    if (p.getBool('simpleUiV2') != true) {
      settings.saveToPhotos = false;
      await p.setBool('saveToPhotos', false);
      await p.setBool('simpleUiV2', true);
    }
    settings.album = p.getString('album') ?? 'IGDL';
    settings.parallel = p.getInt('parallel') ?? 3;
    settings.bulkLimit = p.getInt('bulkLimit') ?? 0;
    settings.glass = p.getBool('glass') ?? true;
    settings.dark = p.getBool('dark') ?? true;
    settings.skipExisting = p.getBool('skipExisting') ?? true;
    recent = p.getStringList('recent') ?? [];
    final doneRaw = p.getString('bulkDone');
    if (doneRaw != null) {
      try {
        final decoded = jsonDecode(doneRaw) as Map<String, dynamic>;
        decoded.forEach((user, codes) {
          if (codes is List) {
            _done[user] = codes.map((e) => '$e').toSet();
          }
        });
      } catch (_) {}
    }
  }

  Future<void> saveSettings() async {
    final p = _prefs;
    if (p == null) return;
    await p.setBool('saveToPhotos', settings.saveToPhotos);
    await p.setString('album', settings.album);
    await p.setInt('parallel', settings.parallel);
    await p.setInt('bulkLimit', settings.bulkLimit);
    await p.setBool('glass', settings.glass);
    await p.setBool('dark', settings.dark);
    await p.setBool('skipExisting', settings.skipExisting);
  }

  Future<void> pushRecent(String link) async {
    recent.remove(link);
    recent.insert(0, link);
    if (recent.length > 20) recent = recent.sublist(0, 20);
    await _prefs?.setStringList('recent', recent);
  }

  Future<void> clearRecent() async {
    recent = [];
    await _prefs?.remove('recent');
  }

  bool isDone(String username, String shortcode) =>
      _done[username.toLowerCase()]?.contains(shortcode) ?? false;

  Future<void> markDone(String username, String shortcode) async {
    _done.putIfAbsent(username.toLowerCase(), () => {}).add(shortcode);
    await _prefs?.setString(
      'bulkDone',
      jsonEncode(_done.map((k, v) => MapEntry(k, v.toList()))),
    );
  }

  int doneCount(String username) => _done[username.toLowerCase()]?.length ?? 0;

  Future<void> clearDone(String username) async {
    _done.remove(username.toLowerCase());
    await _prefs?.setString(
      'bulkDone',
      jsonEncode(_done.map((k, v) => MapEntry(k, v.toList()))),
    );
  }
}

/// Root of the in-app library: Documents/IGDL/username/...
Future<Directory> libraryRoot() async {
  final docs = await getApplicationDocumentsDirectory();
  final dir = Directory('${docs.path}/IGDL');
  await dir.create(recursive: true);
  return dir;
}

class LibraryFile {
  LibraryFile(this.file, this.modified, this.size);
  final File file;
  final DateTime modified;
  final int size;

  String get name => file.uri.pathSegments.last;
  String get folder {
    final parts = file.path.split('/');
    return parts.length >= 2 ? parts[parts.length - 2] : '';
  }

  bool get isVideo {
    final lower = name.toLowerCase();
    return lower.endsWith('.mp4') || lower.endsWith('.mov');
  }
}

Future<List<LibraryFile>> scanLibrary() async {
  final root = await libraryRoot();
  final files = <LibraryFile>[];
  await for (final entity in root.list(recursive: true)) {
    if (entity is! File) continue;
    final lower = entity.path.toLowerCase();
    if (lower.endsWith('.part')) continue;
    if (!lower.endsWith('.jpg') &&
        !lower.endsWith('.jpeg') &&
        !lower.endsWith('.png') &&
        !lower.endsWith('.webp') &&
        !lower.endsWith('.mp4') &&
        !lower.endsWith('.mov')) {
      continue;
    }
    final stat = await entity.stat();
    if (stat.size == 0) continue;
    files.add(LibraryFile(entity, stat.modified, stat.size));
  }
  files.sort((a, b) => b.modified.compareTo(a.modified));
  return files;
}

String fmtBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

String fmtCount(int n) {
  if (n < 1000) return '$n';
  if (n < 1000000) return '${(n / 1000).toStringAsFixed(n < 10000 ? 1 : 0)}K';
  return '${(n / 1000000).toStringAsFixed(1)}M';
}
