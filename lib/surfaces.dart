/// Post/reel surfaces and the parallel race between them.
/// Ported from igdl.py: polaris_page, graphql (harvested + known
/// doc_ids), embed, media_api, savefrom, interapi, indown,
/// snapsave, og_meta (last resort only).
library;

import 'dart:async';
import 'dart:convert';

import 'extract.dart';
import 'models.dart';
import 'net.dart';

class Engine {
  Engine() : router = Router();

  final Router router;
  final Map<String, String> debug = {};

  /// Harvested Relay queries: name -> (docId, variables).
  final Map<String, (String, Map<String, dynamic>)> harvested = {};
  String lsd = '';
  bool handshakeDone = false;
  bool gated = false;
  int expectedItems = 0;

  // ---------------------------------------------------------- session

  String _parseLsd(String page) {
    for (final pattern in [
      RegExp(r'"LSD"\s*,\s*\[\]\s*,\s*\{"token"\s*:\s*"([^"]+)"'),
      RegExp(r'name="lsd"\s+value="([^"]+)"'),
      RegExp(r'"lsd"\s*:\s*"([A-Za-z0-9_-]{8,})"'),
    ]) {
      final m = pattern.firstMatch(page);
      if (m != null) return m.group(1)!;
    }
    return '';
  }

  void harvestPreloaders(String page) {
    final re = RegExp(r'"queryID"\s*:\s*"(\d+)"\s*,\s*"variables"\s*:\s*');
    for (final m in re.allMatches(page)) {
      // Balance braces to read the variables object.
      var i = m.end;
      if (i >= page.length || page[i] != '{') continue;
      var depth = 0;
      var inString = false;
      var escaped = false;
      final start = i;
      for (; i < page.length; i++) {
        final ch = page[i];
        if (escaped) {
          escaped = false;
        } else if (ch == r'\') {
          escaped = true;
        } else if (ch == '"') {
          inString = !inString;
        } else if (!inString && ch == '{') {
          depth++;
        } else if (!inString && ch == '}') {
          depth--;
          if (depth == 0) {
            i++;
            break;
          }
        }
      }
      try {
        final variables =
            jsonDecode(page.substring(start, i)) as Map<String, dynamic>;
        final tail = page.substring(i, (i + 2000).clamp(0, page.length));
        final name = RegExp(
          r'"queryName"\s*:\s*"([^"]+)"',
        ).firstMatch(tail)?.group(1);
        if (name != null) harvested[name] = (m.group(1)!, variables);
      } catch (_) {}
    }
    if (lsd.isEmpty) lsd = _parseLsd(page);
  }

  Future<void> ensureSession() async {
    if (handshakeDone || (lsd.isNotEmpty && router.csrf != null)) return;
    handshakeDone = true;
    try {
      final page = await router.fetch(
        'handshake',
        'https://www.instagram.com/',
        kind: 'page',
      );
      harvestPreloaders(page);
    } catch (_) {}
    debug['handshake'] =
        'lsd=${lsd.isNotEmpty ? 'yes' : 'no'} csrftoken=${router.csrf != null ? 'yes' : 'no'}';
  }

  Future<Map<String, dynamic>> graphqlPost(
    String route,
    String endpoint,
    String docId,
    String friendlyName,
    Map<String, dynamic> variables, {
    String referer = 'https://www.instagram.com/',
  }) async {
    await ensureSession();
    final token = lsd.isEmpty ? 'a' : lsd;
    final form = {
      'av': '0',
      '__user': '0',
      '__a': '1',
      '__req': '1',
      'dpr': '1',
      'lsd': token,
      'jazoest': '2${token.codeUnits.fold<int>(0, (a, b) => a + b)}',
      'fb_api_caller_class': 'RelayModern',
      'fb_api_req_friendly_name': friendlyName,
      'variables': jsonEncode(variables),
      'server_timestamps': 'true',
      'doc_id': docId,
    };
    final headers = {
      'Content-Type': 'application/x-www-form-urlencoded',
      'X-FB-LSD': token,
      if (router.csrf != null) 'X-CSRFToken': router.csrf!,
    };
    var raw = await router.fetch(
      route,
      'https://www.instagram.com$endpoint',
      referer: referer,
      form: form,
      extraHeaders: headers,
    );
    if (raw.trimLeft().startsWith('<')) {
      debug[route] = 'HTML response (${raw.length}B), not GraphQL JSON';
      return {};
    }
    if (raw.startsWith('for (;;);')) raw = raw.substring(9);
    Object? data;
    try {
      data = jsonDecode(raw);
    } catch (_) {
      debug[route] = 'non-JSON response (${raw.length}B)';
      return {};
    }
    if (data is! Map<String, dynamic>) return {};
    final errors = data['errors'];
    if (errors is List && errors.isNotEmpty && data['data'] == null) {
      final messages = errors
          .whereType<Map>()
          .map((e) => '${e['message'] ?? ''}')
          .take(3)
          .join('; ');
      throw IgdlException('$route: GraphQL errors: $messages');
    }
    return data;
  }

  // ---------------------------------------------------------- surfaces

  Future<List<MediaItem>> _polarisPage(String shortcode) async {
    for (final path in ['/p/$shortcode/', '/reel/$shortcode/']) {
      final page = await router.fetch(
        'polaris_page',
        'https://www.instagram.com$path',
        kind: 'page',
      );
      harvestPreloaders(page);
      expectedItems = _max(expectedItems, expectedCarouselCount(page));
      final items = itemsFromHtml(
        page,
        route: 'polaris_page',
        targetCode: shortcode,
      );
      if (items.isEmpty &&
          !page.contains('if_not_gated_logged_out') &&
          (page.contains('ruling') || page.contains('gated'))) {
        gated = true;
      }
      debug['polaris_page'] =
          'page=${page.length}B imgver=${'image_versions2'.allMatches(page).length} '
          'carousel=${'carousel_media'.allMatches(page).length} items=${items.length} gated=$gated';
      if (items.isNotEmpty) return items;
    }
    return [];
  }

  Future<List<MediaItem>> _graphql(String shortcode) async {
    final attempts = <(String, String, String, Map<String, dynamic>)>[];
    for (final entry in harvested.entries) {
      if (!entry.key.contains('PostRoot')) continue;
      final endpoint = entry.key.contains('LoggedOut')
          ? '/api/graphql'
          : '/graphql/query';
      attempts.add((endpoint, entry.value.$1, entry.key, entry.value.$2));
    }
    final mediaId = shortcodeToMediaId(shortcode).toString();
    attempts.addAll([
      (
        '/api/graphql',
        '28309390568695038',
        'PolarisLoggedOutDesktopWWWPostRootContentQuery',
        {'media_id': mediaId},
      ),
      (
        '/api/graphql',
        '27130156389949648',
        'PolarisLoggedOutDesktopWWWPostRootContentQuery',
        {'media_id': mediaId},
      ),
      (
        '/graphql/query',
        '28210188581965596',
        'PolarisPostRootQuery',
        {
          'shortcode': shortcode,
          '__relay_internal__pv__PolarisMultiCaptionCarouselEnabledrelayprovider':
              false,
          '__relay_internal__pv__PolarisShortDramaEnabledrelayprovider': false,
          '__relay_internal__pv__PolarisAIGMMediaWebLabelEnabledrelayprovider':
              false,
        },
      ),
    ]);
    final notes = <String>[];
    final seenAttempts = <String>{};
    for (final (endpoint, docId, name, variables) in attempts) {
      final signature = '$endpoint|$docId|$name|${jsonEncode(variables)}';
      if (!seenAttempts.add(signature)) continue;
      try {
        final data = await graphqlPost(
          'graphql',
          endpoint,
          docId,
          name,
          variables,
          referer: 'https://www.instagram.com/p/$shortcode/',
        );
        final items = <MediaItem>[];
        collectMedia(data['data'] ?? data, items, <String>{}, route: 'graphql');
        notes.add('$name: ${items.length}');
        if (items.isNotEmpty) {
          debug['graphql'] = notes.join('; ');
          return items;
        }
      } on RouteClosed catch (e) {
        notes.add('$name: HTTP ${e.status}');
        if (e.status == 429) break;
      } catch (e) {
        notes.add('$name: $e');
      }
    }
    debug['graphql'] = notes.join('; ');
    return [];
  }

  Future<List<MediaItem>> _embed(
    String shortcode, {
    bool captioned = false,
  }) async {
    final route = captioned ? 'embed_captioned' : 'embed';
    final page = await router.fetch(
      route,
      'https://www.instagram.com/p/$shortcode/embed/${captioned ? 'captioned/' : ''}',
      kind: 'page',
    );
    expectedItems = _max(expectedItems, expectedCarouselCount(page));
    final items = itemsFromHtml(page, route: route, targetCode: shortcode);
    debug[route] = 'page=${page.length}B items=${items.length}';
    return items;
  }

  Future<List<MediaItem>> _mediaApi(String shortcode) async {
    final mediaId = shortcodeToMediaId(shortcode);
    final raw = await router.fetch(
      'media_api',
      'https://i.instagram.com/api/v1/media/$mediaId/info/',
    );
    final data = jsonDecode(raw);
    final items = <MediaItem>[];
    collectMedia(
      data is Map ? (data['items'] ?? data) : data,
      items,
      <String>{},
      route: 'media_api',
    );
    debug['media_api'] = 'items=${items.length}';
    return items;
  }

  Future<List<MediaItem>> _savefrom(String shortcode) async {
    final postUrl = 'https://www.instagram.com/p/$shortcode/';
    try {
      await router.fetch(
        'savefrom',
        'https://en1.savefrom.net/15xA/download-from-instagram',
        kind: 'page',
      );
    } catch (_) {}
    final page = await router.fetch(
      'savefrom',
      'https://en1.savefrom.net/savefrom.php',
      kind: 'page',
      referer: 'https://en1.savefrom.net/15xA/download-from-instagram',
      form: {
        'sf_url': postUrl,
        'sf_submit': '',
        'new': '2',
        'lang': 'en',
        'app': '',
        'country': 'ma',
        'os': 'Windows',
        'browser': 'Edge',
        'channel': 'downloader',
      },
      extraHeaders: {
        'Content-Type': 'application/x-www-form-urlencoded',
        'Origin': 'https://en1.savefrom.net',
      },
    );
    final items = <MediaItem>[];
    final seen = <String>{};
    void add(String url) {
      url = unescapeHtml(url);
      if (!isCdnUrl(url)) return;
      final path = Uri.tryParse(url)?.path ?? '';
      if (!seen.add(path)) return;
      final isVideo =
          path.toLowerCase().endsWith('.mp4') ||
          path.toLowerCase().endsWith('.mov');
      items.add(
        MediaItem(
          kind: isVideo ? MediaKind.video : MediaKind.picture,
          url: url,
          shortcode: shortcode,
          route: 'savefrom',
        ),
      );
    }

    for (final m in RegExp(
      r'''media\.sf-converter\.com/get\?([^"'<> ]+)''',
    ).allMatches(page)) {
      final query = Uri.splitQueryString(unescapeHtml(m.group(1)!));
      final uri = query['uri'];
      if (uri != null) add(uri);
    }
    if (items.isEmpty) {
      for (final m in RegExp(
        r'''https://[^"'<> ]+\.(?:jpg|jpeg|png|webp|mp4)(?:\?[^"'<> ]*)?''',
      ).allMatches(page)) {
        add(m.group(0)!);
      }
    }
    debug['savefrom'] = 'page=${page.length}B media=${items.length}';
    return items;
  }

  Future<List<MediaItem>> _interapi(String shortcode) async {
    final postUrl = 'https://www.instagram.com/p/$shortcode/';
    final raw = await router.fetch(
      'interapi',
      'https://api.interapi.dev/api/v1/instagram?url=${Uri.encodeComponent(postUrl)}',
    );
    final data = jsonDecode(raw);
    final media = data is Map
        ? (data['media'] ??
              (data['data'] is Map ? data['data']['media'] : null))
        : null;
    final best = <String, (int, MediaItem)>{};
    if (media is List) {
      for (final entry in media) {
        if (entry is! Map) continue;
        final url = '${entry['url'] ?? ''}';
        if (!isCdnUrl(url)) continue;
        final path = Uri.parse(url).path;
        final q = RegExp(
          r'^(\d+)x(\d+)',
        ).firstMatch('${entry['quality'] ?? ''}');
        final size = q != null
            ? int.parse(q.group(1)!) * int.parse(q.group(2)!)
            : 0;
        final isVideo =
            entry['type'] == 'video' ||
            path.toLowerCase().endsWith('.mp4') ||
            path.toLowerCase().endsWith('.mov');
        if (best[path] == null || size > best[path]!.$1) {
          best[path] = (
            size,
            MediaItem(
              kind: isVideo ? MediaKind.video : MediaKind.picture,
              url: url,
              shortcode: shortcode,
              route: 'interapi',
            ),
          );
        }
      }
    }
    debug['interapi'] = 'unique=${best.length}';
    return best.values.map((e) => e.$2).toList();
  }

  String? jwtMediaUrl(String token) {
    try {
      var payload = token.split('.')[1];
      payload += '=' * ((4 - payload.length % 4) % 4);
      final decoded = utf8.decode(base64Url.decode(payload));
      final m = RegExp(
        r'''https://[^\s"'<>]+?\.(?:jpg|jpeg|png|webp|mp4|mov)(?:\?[^\s"'<>]*)?''',
      ).firstMatch(decoded);
      return m?.group(0);
    } catch (_) {
      return null;
    }
  }

  /// indown.net ajaxSearch — resolves carousels/stories Instagram
  /// withholds from logged-out visitors.
  Future<List<MediaItem>> indown(
    String targetUrl, {
    String vt = 'reel',
    String shortcode = '',
  }) async {
    final raw = await router.fetch(
      'indown',
      'https://indown.net/api/ajaxSearch',
      referer: 'https://indown.net/',
      form: {'q': targetUrl, 'vt': vt, 't': 'media', 'lang': 'en', 'v': 'v2'},
      extraHeaders: {
        'Content-Type': 'application/x-www-form-urlencoded; charset=UTF-8',
        'X-Requested-With': 'XMLHttpRequest',
        'Origin': 'https://indown.net',
      },
    );
    final data = jsonDecode(raw);
    final page = data is Map ? '${data['data'] ?? ''}' : '';
    final items = <MediaItem>[];
    final seen = <String>{};
    for (final m in RegExp(
      r'''href=["'](https://[^"']+)["']''',
    ).allMatches(page)) {
      var url = unescapeHtml(m.group(1)!);
      final token = RegExp(
        r'token=([A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+)',
      ).firstMatch(url);
      if (token != null) url = jwtMediaUrl(token.group(1)!) ?? url;
      if (!isCdnUrl(url)) continue;
      final path = Uri.parse(url).path;
      if (!seen.add(path)) continue;
      final isVideo =
          path.toLowerCase().endsWith('.mp4') ||
          path.toLowerCase().endsWith('.mov');
      items.add(
        MediaItem(
          kind: isVideo ? MediaKind.video : MediaKind.picture,
          url: url,
          shortcode: shortcode,
          route: 'indown',
        ),
      );
    }
    debug['indown'] =
        'status=${data is Map ? data['status'] : '?'} media=${items.length}';
    return items;
  }

  String _snapsaveDecode(String data) {
    final parts = data.split('decodeURIComponent(escape(r))}(');
    if (parts.length < 2) throw IgdlException('snapsave: unknown response');
    final args = parts[1]
        .split('))')[0]
        .split(',')
        .map((v) => v.replaceAll('"', '').trim())
        .toList();
    if (args.length < 6) throw IgdlException('snapsave: unknown response');
    final h = args[0], n = args[2];
    final t = int.parse(args[3]), e = int.parse(args[4]);
    const digits =
        '0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ+/';
    int convert(String text, int srcBase) {
      final src = digits.substring(0, srcBase);
      var value = 0;
      final chars = text.split('').reversed.toList();
      for (var power = 0; power < chars.length; power++) {
        final index = src.indexOf(chars[power]);
        if (index != -1) {
          var mul = 1;
          for (var i = 0; i < power; i++) {
            mul *= srcBase;
          }
          value += index * mul;
        }
      }
      return value;
    }

    final delimiter = n[e];
    final codes = <int>[];
    for (var chunk in h.split(delimiter)) {
      if (chunk.isEmpty) continue;
      for (var i = 0; i < n.length; i++) {
        chunk = chunk.replaceAll(n[i], '$i');
      }
      codes.add(convert(chunk, e) - t);
    }
    var decoded = String.fromCharCodes(codes.map((c) => c & 0xFF));
    try {
      decoded = utf8.decode(decoded.codeUnits);
    } catch (_) {}
    final alert = decoded.split(
      'document.querySelector("#alert").innerHTML = "',
    );
    if (alert.length > 1 && alert[1].split('";')[0].trim().isNotEmpty) {
      throw IgdlException('snapsave: ${alert[1].split('";')[0].trim()}');
    }
    final section = decoded.split(
      'getElementById("download-section").innerHTML = "',
    );
    if (section.length < 2) {
      throw IgdlException('snapsave: no download section');
    }
    return section[1]
        .split('"; document.getElementById("inputData").remove(); ')[0]
        .replaceAll(r'\', '');
  }

  Future<List<MediaItem>> _snapsave(String shortcode) async {
    final raw = await router.fetch(
      'snapsave',
      'https://snapsave.app/action.php?lang=en',
      referer: 'https://snapsave.app/',
      form: {'url': 'https://www.instagram.com/p/$shortcode/'},
      extraHeaders: {
        'Content-Type': 'application/x-www-form-urlencoded',
        'Origin': 'https://snapsave.app',
      },
    );
    final page = _snapsaveDecode(raw);
    final items = <MediaItem>[];
    final seen = <String>{};
    void add(String url, MediaKind? kind) {
      const prefix = 'https://snapinsta.app/photo.php?photo=';
      if (url.startsWith(prefix)) {
        url = Uri.decodeComponent(url.substring(prefix.length));
      }
      url = unescapeHtml(url);
      if (!isCdnUrl(url)) return;
      final path = Uri.tryParse(url)?.path ?? '';
      if (!seen.add(path)) return;
      final isVideo =
          kind == MediaKind.video ||
          (kind == null &&
              (path.toLowerCase().endsWith('.mp4') ||
                  path.toLowerCase().endsWith('.mov')));
      items.add(
        MediaItem(
          kind: isVideo ? MediaKind.video : MediaKind.picture,
          url: url,
          shortcode: shortcode,
          route: 'snapsave',
        ),
      );
    }

    final starts = RegExp(
      r'download-items(?![\w-])',
    ).allMatches(page).map((m) => m.start).toList();
    for (var i = 0; i < starts.length; i++) {
      final end = i + 1 < starts.length ? starts[i + 1] : page.length;
      final block = page.substring(starts[i], end);
      final thumb = RegExp(
        r'''<img[^>]+src=["']([^"']+)["']''',
      ).firstMatch(block);
      final link = RegExp(
        r'''<a[^>]+href=["']([^"']+)["']''',
      ).firstMatch(block);
      if (block.contains('Download Photo') ||
          block.contains('Download photo')) {
        add(thumb?.group(1) ?? link?.group(1) ?? '', MediaKind.picture);
      } else if (link != null) {
        add(link.group(1)!, MediaKind.video);
      } else if (thumb != null) {
        add(thumb.group(1)!, MediaKind.picture);
      }
    }
    if (items.isEmpty) {
      for (final m in RegExp(
        r'''https://[^"'<> ]+\.(?:jpg|jpeg|png|webp|mp4|mov)(?:\?[^"'<> ]*)?''',
      ).allMatches(page)) {
        add(m.group(0)!, null);
      }
    }
    debug['snapsave'] = 'media=${items.length}';
    return items;
  }

  Future<List<MediaItem>> _ogMeta(String shortcode) async {
    final page = await router.fetch(
      'og_meta',
      'https://www.instagram.com/reel/$shortcode/',
      kind: 'page',
    );
    final video = RegExp(
      r'property="og:video(?::secure_url)?"\s+content="([^"]+)"',
    ).firstMatch(page);
    debug['og_meta'] =
        'page=${page.length}B og_video=${video != null} og_image=${page.contains('og:image')}';
    if (video != null) {
      return [
        MediaItem(
          kind: MediaKind.video,
          url: unescapeHtml(video.group(1)!),
          shortcode: shortcode,
          route: 'og_meta',
        ),
      ];
    }
    final image = RegExp(
      r'property="og:image"\s+content="([^"]+)"',
    ).firstMatch(page);
    if (image != null) {
      return [
        MediaItem(
          kind: MediaKind.picture,
          url: unescapeHtml(image.group(1)!),
          shortcode: shortcode,
          route: 'og_meta',
        ),
      ];
    }
    return [];
  }

  Map<String, Future<List<MediaItem>> Function(String)> get _surfaces => {
    'polaris_page': _polarisPage,
    'graphql': _graphql,
    'embed_captioned': (sc) => _embed(sc, captioned: true),
    'media_api': _mediaApi,
    'embed': (sc) => _embed(sc),
    'savefrom': _savefrom,
    'interapi': _interapi,
    'indown': (sc) => indown('https://www.instagram.com/p/$sc/', shortcode: sc),
    'snapsave': _snapsave,
    'og_meta': _ogMeta,
  };

  static const _authoritative = {
    'polaris_page',
    'graphql',
    'media_api',
    'savefrom',
    'interapi',
    'indown',
    'snapsave',
  };

  /// Race the surfaces in parallel. An authoritative surface with a
  /// complete answer ends the race; embed-style answers get a short
  /// grace period so a 1-picture embed cannot mask a carousel.
  /// og:image (cropped slide 1) is only fetched when nothing else
  /// produced media.
  Future<ResolveResult> resolvePost(
    String shortcode, {
    bool expectVideo = false,
    int minItems = 1,
  }) async {
    if (!validShortcode(shortcode)) {
      throw IgdlException('Invalid Instagram shortcode.');
    }
    gated = false;
    expectedItems = 0;
    var expected = minItems < 1 ? 1 : minItems;
    final surfaces = _surfaces;
    final routes = router.order(
      surfaces.keys.where((r) => r != 'og_meta').toList(),
    );
    final merged = <MediaItem>[];
    final seenKeys = <String>{};
    final report = <SurfaceReport>[];

    List<MediaItem> usable() =>
        expectVideo ? merged.where((i) => i.isVideo).toList() : merged;

    final done = Completer<void>();
    var pending = routes.length;
    Timer? grace;
    Timer? overall;

    void finish() {
      grace?.cancel();
      overall?.cancel();
      if (!done.isCompleted) done.complete();
    }

    overall = Timer(const Duration(seconds: 28), finish);

    for (final route in routes) {
      () async {
        try {
          final items = await surfaces[route]!(shortcode);
          if (done.isCompleted) return;
          expected = _max(expected, expectedItems);
          final useful = expectVideo
              ? items.any((i) => i.isVideo)
              : items.isNotEmpty;
          router.mark(route, useful);
          report.add(
            SurfaceReport(
              route,
              useful ? 'ok' : 'empty',
              items.length,
              debug[route] ?? '',
            ),
          );
          for (final item in items) {
            if (seenKeys.add(item.key)) merged.add(item);
          }
          if (usable().length >= expected && usable().isNotEmpty) {
            if (_authoritative.contains(route)) {
              finish();
              return;
            }
            grace ??= Timer(const Duration(seconds: 3), () {
              if (usable().length >= expected) finish();
            });
          }
        } on RouteClosed catch (e) {
          report.add(SurfaceReport(route, 'closed HTTP ${e.status}', 0));
        } catch (e) {
          router.mark(route, false);
          report.add(SurfaceReport(route, 'error', 0, '$e'));
        } finally {
          pending--;
          if (pending <= 0) finish();
        }
      }();
    }
    await done.future;

    var auth = usable().where((i) => _authoritative.contains(i.route)).toList();
    if (auth.length >= expected && auth.isNotEmpty) {
      return ResolveResult(auth, report, expected: expected, gated: gated);
    }
    if (usable().isEmpty && !expectVideo) {
      try {
        final items = await _ogMeta(shortcode);
        report.add(
          SurfaceReport(
            'og_meta',
            items.isEmpty ? 'empty' : 'ok',
            items.length,
            debug['og_meta'] ?? '',
          ),
        );
        for (final item in items) {
          if (seenKeys.add(item.key)) merged.add(item);
        }
      } catch (e) {
        report.add(SurfaceReport('og_meta', 'error', 0, '$e'));
      }
    }
    auth = usable().where((i) => _authoritative.contains(i.route)).toList();
    final result = auth.isNotEmpty && usable().length <= auth.length
        ? auth
        : usable();
    return ResolveResult(result, report, expected: expected, gated: gated);
  }

  /// Probe: run every surface, report each one (no download).
  Future<List<SurfaceReport>> probePost(String shortcode) async {
    final report = <SurfaceReport>[];
    for (final entry in _surfaces.entries) {
      try {
        final items = await entry.value(shortcode);
        report.add(
          SurfaceReport(
            entry.key,
            items.isEmpty ? 'empty' : 'ok',
            items.length,
            debug[entry.key] ?? '',
          ),
        );
      } on RouteClosed catch (e) {
        report.add(SurfaceReport(entry.key, 'closed HTTP ${e.status}', 0));
      } catch (e) {
        report.add(SurfaceReport(entry.key, 'error', 0, '$e'));
      }
    }
    return report;
  }
}

int _max(int a, int b) => a > b ? a : b;
