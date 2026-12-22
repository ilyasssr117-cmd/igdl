/// HTTP layer: browser-shaped page requests, web-app-shaped API
/// requests, anonymous cookie jar, per-route cooldowns.
///
/// Ported from igdl.py's Router. The header split matters: sending
/// X-IG-App-ID on a page URL makes Instagram answer with an empty
/// JS shell; page requests must look like a browser navigation.
library;

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'models.dart';

const userAgent =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

const _clientHints = {
  'sec-ch-ua':
      '"Google Chrome";v="131", "Chromium";v="131", "Not_A Brand";v="24"',
  'sec-ch-ua-mobile': '?0',
  'sec-ch-ua-platform': '"Windows"',
};

const igAppId = '936619743392459';
const maxPageBytes = 8 * 1024 * 1024;

bool hostIs(String host, String domain) =>
    host == domain || host.endsWith('.$domain');

bool isCdnUrl(String url) {
  final host = Uri.tryParse(url)?.host ?? '';
  return hostIs(host, 'fbcdn.net') || hostIs(host, 'cdninstagram.com');
}

class Router {
  Router({this.timeout = const Duration(seconds: 15)});

  final Duration timeout;
  final http.Client _client = http.Client();

  /// Anonymous cookies (csrftoken, mid, ig_did, ...) by name.
  final Map<String, String> cookies = {};
  final Map<String, DateTime> _cooldownUntil = {};
  final Map<String, ({int ok, int fail})> _stats = {};
  String lastUrl = '';

  String? get csrf => cookies['csrftoken'];

  bool cooling(String route) {
    final until = _cooldownUntil[route];
    return until != null && until.isAfter(DateTime.now());
  }

  void mark(String route, bool success) {
    final s = _stats[route] ?? (ok: 0, fail: 0);
    _stats[route] = success
        ? (ok: s.ok + 1, fail: s.fail)
        : (ok: s.ok, fail: s.fail + 1);
  }

  int score(String route) {
    final s = _stats[route] ?? (ok: 0, fail: 0);
    return s.ok * 2 - s.fail;
  }

  List<String> order(List<String> routes) {
    final ready = routes.where((r) => !cooling(r)).toList()
      ..sort((a, b) => score(b).compareTo(score(a)));
    return ready;
  }

  Map<String, String> _headers(String kind, String referer) {
    if (kind == 'page') {
      return {
        'User-Agent': userAgent,
        'Accept':
            'text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8',
        'Accept-Language': 'en-US,en;q=0.9',
        'Upgrade-Insecure-Requests': '1',
        'Sec-Fetch-Dest': 'document',
        'Sec-Fetch-Mode': 'navigate',
        'Sec-Fetch-Site': 'none',
        'Sec-Fetch-User': '?1',
        ..._clientHints,
      };
    }
    return {
      'User-Agent': userAgent,
      'Accept': '*/*',
      'Accept-Language': 'en-US,en;q=0.9',
      'Referer': referer,
      'X-IG-App-ID': igAppId,
      'X-ASBD-ID': '359341',
      'X-Requested-With': 'XMLHttpRequest',
      'Sec-Fetch-Dest': 'empty',
      'Sec-Fetch-Mode': 'cors',
      'Sec-Fetch-Site': 'same-origin',
      ..._clientHints,
    };
  }

  void _absorbCookies(http.Response res, Uri uri) {
    if (!hostIs(uri.host, 'instagram.com')) return;
    final raw = res.headers['set-cookie'];
    if (raw == null) return;
    // Multiple cookies are comma-joined; split on ", " before a name=.
    for (final part in raw.split(RegExp(r',\s*(?=[A-Za-z0-9_]+=)'))) {
      final first = part.split(';').first.trim();
      final eq = first.indexOf('=');
      if (eq > 0) {
        cookies[first.substring(0, eq)] = first.substring(eq + 1);
      }
    }
  }

  /// Fetch [url]. [kind] is 'page' (navigation-shaped) or 'api'.
  /// Throws [RouteClosed] on 401/403/429 and login-wall redirects.
  Future<String> fetch(
    String route,
    String url, {
    String kind = 'api',
    String referer = 'https://www.instagram.com/',
    Map<String, String>? form,
    Map<String, String> extraHeaders = const {},
  }) async {
    if (cooling(route)) throw RouteClosed(route, 429);
    final uri = Uri.parse(url);
    final headers = _headers(kind, referer)..addAll(extraHeaders);
    if (hostIs(uri.host, 'instagram.com') && cookies.isNotEmpty) {
      headers['Cookie'] = cookies.entries
          .map((e) => '${e.key}=${e.value}')
          .join('; ');
    }

    http.Response res;
    try {
      res = form == null
          ? await _client.get(uri, headers: headers).timeout(timeout)
          : await _client
                .post(uri, headers: headers, body: form)
                .timeout(timeout);
    } on TimeoutException {
      mark(route, false);
      throw IgdlException('$route: timed out');
    } catch (e) {
      mark(route, false);
      throw IgdlException('$route: network error');
    }

    _absorbCookies(res, uri);
    lastUrl = res.request?.url.toString() ?? url;

    if (res.statusCode == 401 ||
        res.statusCode == 403 ||
        res.statusCode == 429) {
      final wait = res.statusCode == 429
          ? const Duration(minutes: 10)
          : const Duration(minutes: 30);
      _cooldownUntil[route] = DateTime.now().add(wait);
      throw RouteClosed(route, res.statusCode);
    }
    if (res.statusCode >= 400) {
      mark(route, false);
      throw IgdlException('$route: HTTP ${res.statusCode}');
    }
    if (lastUrl.contains('/accounts/login') && route != 'handshake') {
      _cooldownUntil[route] = DateTime.now().add(const Duration(minutes: 10));
      throw RouteClosed(route, 401);
    }
    final body = utf8.decode(res.bodyBytes, allowMalformed: true);
    if (body.length > maxPageBytes) {
      mark(route, false);
      throw IgdlException('$route: response too large');
    }
    return body;
  }

  void close() => _client.close();
}
