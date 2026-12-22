/// Download queue: parallel streamed downloads with progress,
/// skip-existing, save-to-Photos (Gal), Live Activity updates.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:gal/gal.dart';
import 'package:http/http.dart' as http;

import 'models.dart';
import 'net.dart';
import 'store.dart';

enum JobState { queued, downloading, saving, done, skipped, failed }

class DownloadJob {
  DownloadJob(this.item, this.folder, this.stem);
  final MediaItem item;

  /// Library subfolder, e.g. a username or 'posts'.
  final String folder;
  final String stem;
  JobState state = JobState.queued;
  double progress = -1;
  int received = 0;
  int total = 0;
  File? file;
  String error = '';

  String get title => item.shortcode.isNotEmpty
      ? item.shortcode
      : (item.username.isNotEmpty ? '@${item.username}' : stem);
}

class DownloadManager {
  DownloadManager._();
  static final DownloadManager instance = DownloadManager._();

  static const _live = MethodChannel('igdl/live_activity');

  final List<DownloadJob> jobs = [];
  final _changes = StreamController<void>.broadcast();
  Stream<void> get changes => _changes.stream;
  bool _running = false;

  int get activeCount => jobs
      .where(
        (j) => j.state == JobState.downloading || j.state == JobState.saving,
      )
      .length;
  int get doneCount => jobs.where((j) => j.state == JobState.done).length;
  int get failedCount => jobs.where((j) => j.state == JobState.failed).length;
  bool get busy => jobs.any(
    (j) =>
        j.state == JobState.queued ||
        j.state == JobState.downloading ||
        j.state == JobState.saving,
  );

  void _notify() {
    if (!_changes.isClosed) _changes.add(null);
  }

  void clearFinished() {
    jobs.removeWhere(
      (j) =>
          j.state == JobState.done ||
          j.state == JobState.skipped ||
          j.state == JobState.failed,
    );
    _notify();
  }

  /// Enqueue items and start the queue. Returns when every job in
  /// this batch has finished (done/skipped/failed).
  Future<List<DownloadJob>> downloadAll(
    List<MediaItem> items, {
    required String folder,
    required String Function(MediaItem item, int index) stemFor,
  }) async {
    final batch = <DownloadJob>[];
    for (var i = 0; i < items.length; i++) {
      final job = DownloadJob(items[i], folder, stemFor(items[i], i));
      jobs.add(job);
      batch.add(job);
    }
    _notify();
    unawaited(_pump());
    while (batch.any(
      (j) =>
          j.state == JobState.queued ||
          j.state == JobState.downloading ||
          j.state == JobState.saving,
    )) {
      await changes.first;
    }
    return batch;
  }

  Future<void> _pump() async {
    if (_running) return;
    _running = true;
    try {
      while (true) {
        final parallel = Store.instance.settings.parallel.clamp(1, 6);
        final running = jobs
            .where((j) => j.state == JobState.downloading)
            .length;
        final next = jobs.where((j) => j.state == JobState.queued).toList();
        if (next.isEmpty && running == 0) break;
        if (next.isNotEmpty && running < parallel) {
          final job = next.first;
          job.state = JobState.downloading;
          _notify();
          unawaited(
            _run(job).whenComplete(() {
              _notify();
              unawaited(_pump());
            }),
          );
        } else {
          await Future<void>.delayed(const Duration(milliseconds: 120));
        }
      }
    } finally {
      _running = false;
      _notify();
      await _liveEnd();
    }
  }

  Future<void> _run(DownloadJob job) async {
    try {
      final root = await libraryRoot();
      final safeFolder = job.folder.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
      final dir = Directory('${root.path}/$safeFolder');
      await dir.create(recursive: true);
      final safeStem = job.stem.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
      final file = File('${dir.path}/$safeStem.${job.item.ext}');
      job.file = file;

      if (Store.instance.settings.skipExisting &&
          await file.exists() &&
          await file.length() > 0) {
        job.state = JobState.skipped;
        job.progress = 1;
        return;
      }

      await _liveUpdate(job);
      final part = File('${file.path}.part');
      final request = http.Request('GET', Uri.parse(job.item.url))
        ..headers['User-Agent'] = userAgent
        ..headers['Referer'] = 'https://www.instagram.com/';
      final response = await request.send().timeout(
        const Duration(seconds: 30),
      );
      if (response.statusCode >= 400) {
        throw IgdlException('CDN HTTP ${response.statusCode}');
      }
      job.total = response.contentLength ?? 0;
      final sink = part.openWrite();
      var lastNotify = DateTime.now();
      try {
        await for (final chunk in response.stream.timeout(
          const Duration(seconds: 60),
        )) {
          sink.add(chunk);
          job.received += chunk.length;
          if (job.total > 0) job.progress = job.received / job.total;
          final now = DateTime.now();
          if (now.difference(lastNotify).inMilliseconds > 150) {
            lastNotify = now;
            _notify();
            unawaited(_liveUpdate(job));
          }
        }
      } finally {
        await sink.close();
      }
      if (job.received == 0) {
        await part.delete().catchError((_) => part);
        throw IgdlException('Empty file from CDN');
      }
      if (await file.exists()) await file.delete();
      await part.rename(file.path);

      if (Store.instance.settings.saveToPhotos) {
        job.state = JobState.saving;
        _notify();
        await saveToPhotos(file, job.item.isVideo);
      }
      job.state = JobState.done;
      job.progress = 1;
    } catch (e) {
      job.state = JobState.failed;
      job.error = e is IgdlException ? e.message : '$e';
    }
    _notify();
  }

  Future<bool> saveToPhotos(File file, bool isVideo) async {
    try {
      var access = await Gal.hasAccess(toAlbum: true);
      if (!access) access = await Gal.requestAccess(toAlbum: true);
      if (!access) {
        access = await Gal.hasAccess(toAlbum: false);
        if (!access) access = await Gal.requestAccess(toAlbum: false);
        if (!access) return false;
        if (isVideo) {
          await Gal.putVideo(file.path);
        } else {
          await Gal.putImage(file.path);
        }
        return true;
      }
      final album = Store.instance.settings.album.trim();
      if (isVideo) {
        await Gal.putVideo(file.path, album: album.isEmpty ? null : album);
      } else {
        await Gal.putImage(file.path, album: album.isEmpty ? null : album);
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  double get _overallProgress {
    final relevant = jobs.where((j) => j.state != JobState.failed).toList();
    if (relevant.isEmpty) return -1;
    var sum = 0.0;
    for (final j in relevant) {
      sum += j.state == JobState.done || j.state == JobState.skipped
          ? 1
          : (j.progress < 0 ? 0 : j.progress);
    }
    return sum / relevant.length;
  }

  Future<void> _liveUpdate(DownloadJob job) async {
    try {
      await _live.invokeMethod('update', {
        'title': job.title,
        'progress': _overallProgress,
        'activeCount': activeCount,
        'finished': false,
      });
    } catch (_) {}
  }

  Future<void> _liveEnd() async {
    try {
      await _live.invokeMethod('end', {
        'title': 'IGDL',
        'progress': 1.0,
        'activeCount': 0,
        'finished': true,
      });
    } catch (_) {}
  }
}
