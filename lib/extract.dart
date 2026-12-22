/// Media extraction from Instagram's JSON payloads and page HTML.
/// Ported from igdl.py: collect_media, extract_json_blobs,
/// _items_from_html, _raw_video_url, carousel expected-count.
library;

import 'dart:convert';

import 'models.dart';
import 'net.dart';

const shortcodeAlphabet =
    'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_';

bool validShortcode(String value) =>
    value.length >= 5 &&
    value.length <= 20 &&
    RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(value);

BigInt shortcodeToMediaId(String shortcode) {
  var id = BigInt.zero;
  for (final ch in shortcode.split('')) {
    id = id * BigInt.from(64) + BigInt.from(shortcodeAlphabet.indexOf(ch));
  }
  return id;
}

int safeInt(Object? value) {
  if (value is int) return value;
  if (value is double) return value.toInt();
  return int.tryParse('${value ?? ''}') ?? 0;
}

String unescapeHtml(String s) => s
    .replaceAll('&amp;', '&')
    .replaceAll('&quot;', '"')
    .replaceAll('&#39;', "'")
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>');

String cleanEscaped(String s) => s
    .replaceAll(r'\/', '/')
    .replaceAll(r'\u0026', '&')
    .replaceAll(r'\u003D', '=');

String _bestUrl(
  List<dynamic>? candidates, [
  List<String> keys = const ['url', 'src'],
]) {
  var best = '';
  var bestScore = -1;
  for (final c in candidates ?? const []) {
    if (c is! Map) continue;
    String url = '';
    for (final k in keys) {
      if (c[k] is String && (c[k] as String).isNotEmpty) {
        url = c[k] as String;
        break;
      }
    }
    if (url.isEmpty) continue;
    final w = safeInt(c['config_width'] ?? c['width']);
    final h = safeInt(c['config_height'] ?? c['height']);
    final score = w * (h == 0 ? 1 : h);
    if (score > bestScore) {
      bestScore = score;
      best = url;
    }
  }
  return best;
}

/// Recursive media collector over any decoded JSON tree.
void collectMedia(
  Object? node,
  List<MediaItem> out,
  Set<String> seen, {
  String route = '',
}) {
  if (node is List) {
    for (final child in node) {
      collectMedia(child, out, seen, route: route);
    }
    return;
  }
  if (node is! Map) return;

  final typename = '${node['__typename'] ?? ''}';
  final mediaType = safeInt(node['media_type']);
  final shortcode = '${node['shortcode'] ?? node['code'] ?? ''}';
  final takenAt = safeInt(node['taken_at_timestamp'] ?? node['taken_at']);
  final mediaId = '${node['id'] ?? node['pk'] ?? shortcode}';

  void add(MediaKind kind, String url, {int width = 0, int height = 0}) {
    if (url.isEmpty) return;
    final item = MediaItem(
      kind: kind,
      url: url,
      shortcode: shortcode,
      mediaId: mediaId,
      takenAt: takenAt,
      width: width,
      height: height,
      route: route,
    );
    if (seen.add(item.key)) out.add(item);
  }

  if (typename == 'GraphSidecar' || mediaType == 8) {
    final children =
        (node['edge_sidecar_to_children'] is Map
            ? (node['edge_sidecar_to_children'] as Map)['edges']
            : null) ??
        node['carousel_media'] ??
        const [];
    if (children is List) {
      for (final child in children) {
        final inner = child is Map && child['node'] != null
            ? child['node']
            : child;
        collectMedia(inner, out, seen, route: route);
      }
    }
    return;
  }

  final isVideo =
      typename == 'GraphVideo' ||
      mediaType == 2 ||
      node['is_video'] == true ||
      node['_reel'] == true ||
      node['product_type'] == 'clips' ||
      node['product_type'] == 'igtv';
  if (isVideo) {
    final versions = node['video_versions'];
    var bestUrl = '';
    var bestW = 0, bestH = 0, bestScore = -1;
    if (versions is List) {
      for (final v in versions) {
        if (v is! Map) continue;
        final w = safeInt(v['width']);
        final h = safeInt(v['height']);
        if (w * h > bestScore && v['url'] is String) {
          bestScore = w * h;
          bestUrl = v['url'] as String;
          bestW = w;
          bestH = h;
        }
      }
    }
    final videoUrl =
        (node['video_url'] is String ? node['video_url'] as String : '') != ''
        ? node['video_url'] as String
        : bestUrl;
    if (videoUrl.isNotEmpty) {
      add(MediaKind.video, videoUrl, width: bestW, height: bestH);
    }
    return;
  }

  final isPicture =
      typename == 'GraphImage' ||
      mediaType == 1 ||
      node['display_url'] != null ||
      node['image_versions2'] != null ||
      node['display_uri'] != null;
  if (isPicture) {
    final versions = node['image_versions2'];
    final url = _bestUrl(node['display_resources'] as List?) != ''
        ? _bestUrl(node['display_resources'] as List?)
        : _bestUrl(versions is Map ? versions['candidates'] as List? : null) !=
              ''
        ? _bestUrl(versions is Map ? versions['candidates'] as List? : null)
        : '${node['display_url'] ?? node['display_uri'] ?? ''}';
    if (url.isNotEmpty && url != 'null') {
      add(MediaKind.picture, url);
      return;
    }
  }

  for (final value in node.values) {
    if (value is Map || value is List) {
      collectMedia(value, out, seen, route: route);
    }
  }
}

/// JSON blobs embedded in a page: application/json + data-sjs scripts,
/// __additionalDataLoaded, raw video_url/display_url mining fallback.
List<Object?> extractJsonBlobs(String page) {
  final blobs = <Object?>[];
  final scriptRe = RegExp(
    r'''<script\b[^>]*(?:type=["']application/json["']|data-sjs)[^>]*>(.*?)</script>''',
    caseSensitive: false,
    dotAll: true,
  );
  for (final m in scriptRe.allMatches(page)) {
    try {
      blobs.add(jsonDecode(m.group(1)!.trim()));
    } catch (_) {}
  }
  final additionalRe = RegExp(
    r'__additionalDataLoaded\([^,]+,\s*(\{.*?\})\);',
    dotAll: true,
  );
  for (final m in additionalRe.allMatches(page)) {
    try {
      blobs.add(jsonDecode(m.group(1)!));
    } catch (_) {}
  }
  if (blobs.isNotEmpty) return blobs;

  final cleaned = cleanEscaped(page);
  if (cleaned.contains('video_url')) {
    for (final m in RegExp(
      r'''https://[^"' ]+?\.mp4[^"' ]*''',
    ).allMatches(cleaned)) {
      blobs.add({
        '__typename': 'GraphVideo',
        'video_url': unescapeHtml(m.group(0)!),
      });
    }
  }
  if (cleaned.contains('display_url')) {
    for (final m in RegExp(
      r'"display_url"\s*:\s*"(https://[^"]+)"',
    ).allMatches(cleaned)) {
      blobs.add({
        '__typename': 'GraphImage',
        'display_url': unescapeHtml(m.group(1)!),
      });
    }
  }
  return blobs;
}

/// Relay data embedded in __bbox.result.data blocks.
Iterable<Object?> embeddedQueryData(Object? obj) sync* {
  if (obj is Map) {
    final bbox = obj['__bbox'];
    final result = bbox is Map ? bbox['result'] : null;
    if (result is Map && result['data'] is Map) yield result['data'];
    for (final v in obj.values) {
      yield* embeddedQueryData(v);
    }
  } else if (obj is List) {
    for (final v in obj) {
      yield* embeddedQueryData(v);
    }
  }
}

int expectedCarouselCount(String text) {
  var expected = 0;
  for (final pattern in [
    RegExp(r'"carousel_media_count"\s*:\s*(\d+)'),
    RegExp(r'"edge_sidecar_to_children"\s*:\s*\{"count"\s*:\s*(\d+)'),
  ]) {
    final m = pattern.firstMatch(text);
    if (m != null) {
      final n = int.tryParse(m.group(1)!) ?? 0;
      if (n > expected) expected = n;
    }
  }
  return expected;
}

String rawVideoUrl(String page) {
  final cleaned = cleanEscaped(page);
  final direct = RegExp(
    r'"video_url"\s*:\s*"(https://[^"]+?\.mp4[^"]*)"',
  ).firstMatch(cleaned);
  if (direct != null) return unescapeHtml(direct.group(1)!);
  final candidates = <String>{};
  for (final m in RegExp(
    r'''https://[^\s"'<>]+?\.mp4[^\s"'<>]*''',
  ).allMatches(cleaned)) {
    final url = unescapeHtml(m.group(0)!);
    if (isCdnUrl(url)) candidates.add(url);
  }
  if (candidates.isEmpty) return '';
  int score(String url) {
    final m = RegExp(r'[?&]stp=[^&]*?(\d{3,4})x(\d{3,4})').firstMatch(url);
    return m != null
        ? int.parse(m.group(1)!) * int.parse(m.group(2)!)
        : url.length;
  }

  return candidates.reduce((a, b) => score(a) >= score(b) ? a : b);
}

/// All media in a post/profile/story page, with the raw-CDN mining
/// fallback for carousel slides (feed-photo paths t51.*-15 only).
List<MediaItem> itemsFromHtml(
  String page, {
  String route = '',
  String targetCode = '',
}) {
  var items = <MediaItem>[];
  final seen = <String>{};
  for (final blob in extractJsonBlobs(page)) {
    collectMedia(blob, items, seen, route: route);
  }
  if (targetCode.isNotEmpty && items.any((i) => i.shortcode.isNotEmpty)) {
    items = items
        .where((i) => i.shortcode.isEmpty || i.shortcode == targetCode)
        .toList();
  }

  if (!items.any((i) => i.isVideo)) {
    final video = rawVideoUrl(page);
    if (video.isNotEmpty) {
      if (items.length == 1 && !items.first.isVideo) items = [];
      items.add(
        MediaItem(
          kind: MediaKind.video,
          url: video,
          shortcode: targetCode,
          route: route,
        ),
      );
    }
  }

  if (items.isEmpty) {
    final cleaned = cleanEscaped(page);
    final best = <String, (int, String)>{};
    for (final m in RegExp(
      r'''https://[^\s"<>]+?\.jpg(?:\?[^\s"<>]*)?''',
    ).allMatches(cleaned)) {
      final url = unescapeHtml(m.group(0)!);
      if (!isCdnUrl(url)) continue;
      final path = Uri.tryParse(url)?.path ?? '';
      if (!path.contains('-15/')) continue;
      final sizeMatch = RegExp(
        r'stp=[^&]*?(\d{3,4})x(\d{3,4})',
      ).firstMatch(url);
      final size = sizeMatch != null
          ? int.parse(sizeMatch.group(1)!) * int.parse(sizeMatch.group(2)!)
          : 0;
      if (best[path] == null || size > best[path]!.$1) {
        best[path] = (size, url);
      }
    }
    if (best.length >= 2 && best.length <= 20) {
      for (final entry in best.values) {
        items.add(
          MediaItem(
            kind: MediaKind.picture,
            url: entry.$2,
            shortcode: targetCode,
            route: route,
          ),
        );
      }
    }
  }

  if (items.isEmpty) {
    final cleaned = cleanEscaped(page);
    final m = RegExp(
      r'"display_url"\s*:\s*"(https://[^"]+)"',
    ).firstMatch(cleaned);
    if (m != null) {
      items.add(
        MediaItem(
          kind: MediaKind.picture,
          url: unescapeHtml(m.group(1)!),
          shortcode: targetCode,
          route: route,
        ),
      );
    }
  }
  return items;
}

String? parseUsername(String text) {
  var t = text.trim();
  final urlMatch = RegExp(r'instagram\.com/([A-Za-z0-9._]+)').firstMatch(t);
  if (urlMatch != null) {
    t = urlMatch.group(1)!;
  } else {
    t = t.replaceFirst(RegExp(r'^@'), '');
  }
  const reserved = {
    'p',
    'reel',
    'reels',
    'tv',
    'stories',
    'explore',
    'accounts',
    'share',
    'direct',
    'about',
    'developer',
  };
  if (reserved.contains(t.toLowerCase())) return null;
  return RegExp(r'^[A-Za-z0-9._]{1,30}$').hasMatch(t) ? t : null;
}

String? parseShortcode(String text) {
  final m = RegExp(
    r'instagram\.com/(?:p|reel|reels|tv)/([A-Za-z0-9_-]+)',
  ).firstMatch(text.trim());
  final code = m?.group(1);
  return code != null && validShortcode(code) ? code : null;
}

bool isReelUrl(String text) =>
    RegExp(r'instagram\.com/(?:reel|reels|tv)/').hasMatch(text);

enum LinkKind { post, profile, story, highlight, unknown }

({LinkKind kind, String value}) classifyLink(String text) {
  final t = text.trim();
  final highlight = RegExp(
    r'instagram\.com/stories/highlights/(\d+)',
  ).firstMatch(t);
  if (highlight != null) {
    return (kind: LinkKind.highlight, value: highlight.group(1)!);
  }
  final story = RegExp(
    r'instagram\.com/stories/([A-Za-z0-9._]+)',
  ).firstMatch(t);
  if (story != null) return (kind: LinkKind.story, value: story.group(1)!);
  final code = parseShortcode(t);
  if (code != null) return (kind: LinkKind.post, value: code);
  final user = parseUsername(t);
  if (user != null) return (kind: LinkKind.profile, value: user);
  return (kind: LinkKind.unknown, value: '');
}
