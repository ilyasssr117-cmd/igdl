/// Profile surfaces: SSR user + ordered timeline, web_profile_info,
/// posts-tab pagination, reels tab, profile picture, stories,
/// highlights. Ported from igdl.py's profile section.
library;

import 'dart:convert';

import 'extract.dart';
import 'models.dart';
import 'surfaces.dart';

extension ProfileEngine on Engine {
  // ------------------------------------------------------------ parsing

  Map<String, dynamic>? _userFromBlobs(List<Object?> blobs, String username) {
    Map<String, dynamic>? merged;
    for (final blob in blobs) {
      for (final data in [...embeddedQueryData(blob), blob]) {
        if (data is! Map) continue;
        final candidate = data['xig_user_by_username'];
        if (candidate is! Map) continue;
        final name = '${candidate['username'] ?? ''}'.toLowerCase();
        if (name.isNotEmpty && name != username.toLowerCase()) continue;
        if (candidate['pk'] != null || candidate['id'] != null) {
          merged = {...?merged, ...candidate.cast<String, dynamic>()};
        }
      }
    }
    return merged;
  }

  Map? _findUser(Object? node, String username) {
    if (node is Map) {
      if (node['username'] == username &&
          (node['id'] != null || node['pk'] != null)) {
        return node;
      }
      for (final v in node.values) {
        final found = _findUser(v, username);
        if (found != null) return found;
      }
    } else if (node is List) {
      for (final v in node) {
        final found = _findUser(v, username);
        if (found != null) return found;
      }
    }
    return null;
  }

  Map? _namedConnection(Object? tree, String key) {
    if (tree is Map) {
      final value = tree[key];
      if (value is Map && value['edges'] is List) return value;
      for (final child in tree.values) {
        final found = _namedConnection(child, key);
        if (found != null) return found;
      }
    } else if (tree is List) {
      for (final child in tree) {
        final found = _namedConnection(child, key);
        if (found != null) return found;
      }
    }
    return null;
  }

  Map? _findConnection(Object? node) {
    final candidates = <(int, int, Map)>[];
    void walk(Object? current) {
      if (current is Map) {
        final edges = current['edges'];
        if (edges is List && edges.isNotEmpty) {
          final first = edges.first is Map ? edges.first as Map : const {};
          var child = first['node'] is Map ? first['node'] as Map : const {};
          if (child['media'] is Map) child = child['media'] as Map;
          if (child['code'] != null || child['shortcode'] != null) {
            final pageInfo = current['page_info'];
            final hasCursor = pageInfo is Map && pageInfo['end_cursor'] != null;
            candidates.add((hasCursor ? 1 : 0, edges.length, current));
          }
        }
        for (final v in current.values) {
          walk(v);
        }
      } else if (current is List) {
        for (final v in current) {
          walk(v);
        }
      }
    }

    walk(node);
    if (candidates.isEmpty) return null;
    candidates.sort((a, b) {
      final byCursor = b.$1.compareTo(a.$1);
      return byCursor != 0 ? byCursor : b.$2.compareTo(a.$2);
    });
    return candidates.first.$3;
  }

  /// Instagram CDN profile URLs carry a size crop (s320x320,
  /// stp=dst-jpg_s320x320). Removing it returns the full-size
  /// original instead of the small thumbnail.
  String fullSizePic(String url) {
    if (url.isEmpty) return url;
    var out = url.replaceAll(RegExp(r'/s\d+x\d+/'), '/');
    out = out.replaceAll(RegExp(r'_s\d+x\d+'), '');
    out = out.replaceAll(RegExp(r'/c[\d.]+/'), '/');
    return out;
  }

  ProfileInfo _toProfile(Map user, String username) {
    final hd = user['hd_profile_pic_url_info'];
    int countOf(String edgeKey, String flatKey) {
      final edge = user[edgeKey];
      if (edge is Map && edge['count'] != null) return safeInt(edge['count']);
      return safeInt(user[flatKey]);
    }

    return ProfileInfo(
      username: username,
      fullName: '${user['full_name'] ?? ''}',
      picUrl: fullSizePic('${user['profile_pic_url'] ?? ''}'),
      picUrlHd: fullSizePic(
        '${(hd is Map ? hd['url'] : null) ?? user['profile_pic_url_hd'] ?? ''}',
      ),
      posts: countOf('edge_owner_to_timeline_media', 'media_count'),
      followers: countOf('edge_followed_by', 'follower_count'),
      following: countOf('edge_follow', 'following_count'),
      isPrivate: user['is_private'] == true,
      isVerified: user['is_verified'] == true,
      userId: '${user['pk'] ?? user['id'] ?? ''}',
      pageId: '${user['id'] ?? ''}',
      bio: '${user['biography'] ?? ''}',
    );
  }

  List<GridPost> _edgesToPosts(Map? connection, {bool reels = false}) {
    final edges = connection?['edges'];
    if (edges is! List) return [];
    final posts = <GridPost>[];
    for (final edge in edges) {
      if (edge is! Map) continue;
      var node = edge['node'] is Map ? edge['node'] as Map : const {};
      if (node['media'] is Map) node = node['media'] as Map;
      final code = '${node['code'] ?? node['shortcode'] ?? ''}';
      if (!validShortcode(code)) continue;
      final mediaType = safeInt(node['media_type']);
      final isCarousel = mediaType == 8 || node['carousel_media'] is List;
      final isVideo =
          reels ||
          mediaType == 2 ||
          node['is_video'] == true ||
          node['product_type'] == 'clips' ||
          node['product_type'] == 'igtv';
      final direct = <MediaItem>[];
      collectMedia(node, direct, <String>{}, route: 'profile_grid');
      // A poster-only node must not count as resolved media.
      final usableDirect = direct
          .where((i) => isCarousel || i.isVideo == isVideo)
          .toList();
      posts.add(
        GridPost(
          shortcode: code,
          isVideo: isVideo,
          isCarousel: isCarousel,
          thumbUrl: '${node['display_uri'] ?? node['display_url'] ?? ''}',
          takenAt: safeInt(node['taken_at_timestamp'] ?? node['taken_at']),
          directItems: usableDirect,
        ),
      );
    }
    return posts;
  }

  // ------------------------------------------------------------ profile

  /// Load profile info + first grid page. Throws when Instagram
  /// returns nothing anonymous for this username.
  Future<
    ({ProfileInfo info, List<GridPost> posts, String cursor, bool hasNext})
  >
  loadProfile(String username) async {
    ProfileInfo? info;
    Map? timeline;
    final errors = <String>[];

    // Profile page (SSR): user + ordered timeline connection.
    try {
      final page = await router.fetch(
        'profile_page',
        'https://www.instagram.com/$username/',
        kind: 'page',
      );
      harvestPreloaders(page);
      final blobs = extractJsonBlobs(page);
      final ssr = _userFromBlobs(blobs, username);
      if (ssr != null) {
        info = _toProfile(ssr, username);
        final ordered = ssr['polaris_ordered_timeline_connection'];
        if (ordered is Map && ordered['edges'] is List) {
          timeline = ordered;
        }
      }
      for (final blob in blobs) {
        info ??= () {
          final user = _findUser(blob, username);
          return user == null ? null : _toProfile(user, username);
        }();
        final connection =
            _namedConnection(blob, 'polaris_ordered_timeline_connection') ??
            _findConnection(blob);
        if (connection != null &&
            (connection['edges'] as List? ?? []).length >
                ((timeline?['edges'] as List?)?.length ?? 0)) {
          timeline = connection;
        }
      }
      debug['profile_page'] =
          'page=${page.length}B user=${info != null} edges=${(timeline?['edges'] as List?)?.length ?? 0}';
      router.mark('profile_page', info != null);
    } catch (e) {
      errors.add('profile_page: $e');
    }

    // web_profile_info (dying, but cheap when it answers).
    if (info == null || timeline == null) {
      try {
        final raw = await router.fetch(
          'web_profile_info',
          'https://www.instagram.com/api/v1/users/web_profile_info/?username=${Uri.encodeComponent(username)}',
        );
        final data = jsonDecode(raw);
        final user = data is Map && data['data'] is Map
            ? data['data']['user']
            : null;
        if (user is Map) {
          info ??= _toProfile(user.cast<String, dynamic>(), username);
          final tl = user['edge_owner_to_timeline_media'];
          if (tl is Map && tl['edges'] is List && timeline == null) {
            timeline = tl;
          }
        }
        router.mark('web_profile_info', user != null);
      } catch (e) {
        errors.add('web_profile_info: $e');
      }
    }

    if (info == null) {
      throw IgdlException('Could not open @$username.');
    }

    var posts = _edgesToPosts(timeline);
    final pageInfo = timeline?['page_info'];
    var cursor = pageInfo is Map ? '${pageInfo['end_cursor'] ?? ''}' : '';
    var hasNext = pageInfo is Map && pageInfo['has_next_page'] == true;

    // Weak/absent grid: replay the posts-tab connection directly.
    if (posts.length < 12 && info.pageId.isNotEmpty) {
      try {
        final replay = await _postsTabPage(info, null);
        final replayPosts = _edgesToPosts(replay);
        if (replayPosts.length > posts.length) {
          posts = replayPosts;
          final pi = replay?['page_info'];
          cursor = pi is Map ? '${pi['end_cursor'] ?? ''}' : cursor;
          hasNext = pi is Map && pi['has_next_page'] == true;
        }
      } catch (e) {
        errors.add('posts_tab: $e');
      }
    }

    return (info: info, posts: posts, cursor: cursor, hasNext: hasNext);
  }

  Future<Map?> _postsTabPage(ProfileInfo info, String? cursor) async {
    final attempts = <(String, String, Map<String, dynamic>)>[];
    if (info.pageId.isNotEmpty) {
      attempts.add((
        'PolarisLoggedOutDesktopWWWProfilePostsTabContentQuery_connection',
        '28904005159232689',
        {
          'id': info.pageId,
          'first': 12,
          'after': cursor,
          '__relay_internal__pv__PolarisSEOIsCrawlerrelayprovider': false,
        },
      ));
    }
    for (final entry in harvested.entries) {
      if (!entry.key.contains('ProfilePostsTab')) continue;
      final variables =
          jsonDecode(jsonEncode(entry.value.$2)) as Map<String, dynamic>;
      if (cursor != null) {
        variables['after'] = cursor;
        variables['first'] = 12;
      }
      attempts.add((entry.key, entry.value.$1, variables));
    }
    for (final (name, docId, variables) in attempts) {
      try {
        final data = await graphqlPost(
          'posts_tab',
          '/api/graphql',
          docId,
          name,
          variables,
          referer: 'https://www.instagram.com/${info.username}/',
        );
        final payload = data['data'] ?? data;
        final found =
            _namedConnection(payload, 'polaris_ordered_timeline_connection') ??
            _findConnection(payload);
        if (found != null && (found['edges'] as List? ?? []).isNotEmpty) {
          final pi = found['page_info'];
          final next = pi is Map ? '${pi['end_cursor'] ?? ''}' : '';
          if (cursor == null || next != cursor) return found;
        }
      } catch (_) {}
    }
    return null;
  }

  /// Next grid page. Returns empty posts when pagination stalls.
  Future<({List<GridPost> posts, String cursor, bool hasNext})> nextPage(
    ProfileInfo info,
    String cursor,
  ) async {
    final connection = await _postsTabPage(info, cursor);
    final posts = _edgesToPosts(connection);
    final pi = connection?['page_info'];
    return (
      posts: posts,
      cursor: pi is Map ? '${pi['end_cursor'] ?? ''}' : '',
      hasNext: pi is Map && pi['has_next_page'] == true && posts.isNotEmpty,
    );
  }

  /// Reels tab: page connection + clips connection pagination.
  Future<List<GridPost>> loadReels(
    ProfileInfo info, {
    int maxPages = 40,
  }) async {
    final posts = <GridPost>[];
    final seen = <String>{};
    void absorb(List<GridPost> batch) {
      for (final p in batch) {
        if (seen.add(p.shortcode)) posts.add(p);
      }
    }

    Map? connection;
    try {
      final page = await router.fetch(
        'reels_tab',
        'https://www.instagram.com/${info.username}/reels/',
        kind: 'page',
      );
      harvestPreloaders(page);
      for (final blob in extractJsonBlobs(page)) {
        connection =
            _namedConnection(blob, 'xdt_api__v1__clips__user__connection_v2') ??
            _findConnection(blob);
        if (connection != null) break;
      }
    } catch (_) {}

    absorb(_edgesToPosts(connection, reels: true));

    var cursor = '';
    final pi0 = connection?['page_info'];
    if (pi0 is Map) cursor = '${pi0['end_cursor'] ?? ''}';
    var hasNext = pi0 is Map && pi0['has_next_page'] == true;

    // Page through the clips connection (also the first page when
    // the reels page itself returned nothing).
    for (
      var page = 0;
      page < maxPages && info.userId.isNotEmpty && (posts.isEmpty || hasNext);
      page++
    ) {
      Map? found;
      for (final (name, docId, variables) in [
        (
          'PolarisProfileReelsTabContentQuery_connection',
          '7845543455542541',
          {
            'after': cursor.isEmpty ? null : cursor,
            'data': {
              'page_size': 12,
              'include_feed_video': true,
              'target_user_id': info.userId,
            },
            'first': 12,
          },
        ),
        (
          'PolarisProfileReelsTabContentQuery_connection',
          '29285972954340351',
          {
            'after': cursor.isEmpty ? null : cursor,
            'data': {
              'include_feed_video': true,
              'page_size': 12,
              'target_user_id': info.userId,
            },
            'first': 12,
            'id': info.userId,
          },
        ),
      ]) {
        try {
          final data = await graphqlPost(
            'reels_tab',
            '/graphql/query',
            docId,
            name,
            variables,
            referer: 'https://www.instagram.com/${info.username}/reels/',
          );
          final payload = data['data'] ?? data;
          found =
              _namedConnection(
                payload,
                'xdt_api__v1__clips__user__connection_v2',
              ) ??
              _findConnection(payload);
          if (found != null && (found['edges'] as List? ?? []).isNotEmpty) {
            break;
          }
        } catch (_) {}
      }
      if (found == null) break;
      final before = posts.length;
      absorb(_edgesToPosts(found, reels: true));
      final pi = found['page_info'];
      final next = pi is Map ? '${pi['end_cursor'] ?? ''}' : '';
      hasNext = pi is Map && pi['has_next_page'] == true;
      if (posts.length == before || next.isEmpty || next == cursor) break;
      cursor = next;
    }
    debug['reels_tab'] = 'reels=${posts.length}';
    return posts;
  }

  // ------------------------------------------------- pic / stories / highlights

  Future<MediaItem?> profilePic(String username) async {
    try {
      final loaded = await loadProfile(username);
      final url = loaded.info.bestPic;
      if (url.isNotEmpty) {
        return MediaItem(
          kind: MediaKind.picture,
          url: url,
          username: username,
          route: 'profile_page',
        );
      }
    } catch (_) {}
    final page = await router.fetch(
      'profile_page',
      'https://www.instagram.com/$username/',
      kind: 'page',
    );
    final cleaned = cleanEscaped(page);
    for (final pattern in [
      RegExp(r'"profile_pic_url_hd"\s*:\s*"(https://[^"]+)"'),
      RegExp(r'"profile_pic_url"\s*:\s*"(https://[^"]+)"'),
      RegExp(r'''property=["']og:image["'][^>]+content=["']([^"']+)'''),
    ]) {
      final m = pattern.firstMatch(cleaned);
      if (m != null) {
        return MediaItem(
          kind: MediaKind.picture,
          url: fullSizePic(unescapeHtml(m.group(1)!)),
          username: username,
          route: 'profile_page',
        );
      }
    }
    return null;
  }

  /// Current public stories. Instagram rarely returns live stories
  /// to logged-out visitors; empty means none/expired/login-walled.
  Future<List<MediaItem>> stories(String username) async {
    try {
      final page = await router.fetch(
        'stories',
        'https://www.instagram.com/stories/$username/',
        kind: 'page',
      );
      harvestPreloaders(page);
      final items = itemsFromHtml(page, route: 'stories');
      if (items.isNotEmpty) {
        return items.map((i) => i.copyWith(username: username)).toList();
      }
    } catch (_) {}
    try {
      final items = await indown(
        'https://www.instagram.com/stories/$username/',
        vt: 'story',
      );
      return items.map((i) => i.copyWith(username: username)).toList();
    } catch (_) {
      return [];
    }
  }

  Future<List<String>> highlightIds(String username) async {
    final page = await router.fetch(
      'profile_page',
      'https://www.instagram.com/$username/',
      kind: 'page',
    );
    harvestPreloaders(page);
    final ids = <String>[];
    for (final pattern in [
      RegExp(r'"highlight_reel_id"\s*:\s*"(\d+)"'),
      RegExp(r'highlight:(\d+)'),
      RegExp(r'/stories/highlights/(\d+)/'),
    ]) {
      for (final m in pattern.allMatches(page)) {
        final id = m.group(1)!;
        if (id.length >= 10 && !ids.contains(id)) ids.add(id);
      }
    }
    return ids;
  }

  Future<List<MediaItem>> highlight(
    String highlightId, {
    String username = '',
  }) async {
    final items = <MediaItem>[];
    final seen = <String>{};
    try {
      final page = await router.fetch(
        'highlights',
        'https://www.instagram.com/stories/highlights/$highlightId/',
        kind: 'page',
      );
      harvestPreloaders(page);
      for (final blob in extractJsonBlobs(page)) {
        collectMedia(blob, items, seen, route: 'highlights');
      }
      if (items.isEmpty) {
        for (final entry in harvested.entries) {
          if (!entry.key.contains('HighlightsLoggedOut')) continue;
          final data = await graphqlPost(
            'highlights',
            '/api/graphql',
            entry.value.$1,
            entry.key,
            entry.value.$2,
          );
          collectMedia(data['data'] ?? data, items, seen, route: 'highlights');
          break;
        }
      }
    } catch (_) {}
    return items.map((i) => i.copyWith(username: username)).toList();
  }
}
