/// Core data types shared by the engine, download manager and UI.
library;

enum MediaKind { picture, video }

class MediaItem {
  MediaItem({
    required this.kind,
    required this.url,
    this.shortcode = '',
    this.mediaId = '',
    this.username = '',
    this.thumbUrl = '',
    this.width = 0,
    this.height = 0,
    this.route = '',
    this.takenAt = 0,
  });

  final MediaKind kind;
  final String url;
  final String shortcode;
  final String mediaId;
  final String username;
  final String thumbUrl;
  final int width;
  final int height;

  /// Which surface produced this item (polaris_page, indown, ...).
  final String route;
  final int takenAt;

  bool get isVideo => kind == MediaKind.video;

  String get ext {
    final path = Uri.tryParse(url)?.path.toLowerCase() ?? '';
    if (path.endsWith('.png')) return 'png';
    if (path.endsWith('.webp')) return 'webp';
    if (path.endsWith('.mov')) return 'mov';
    return isVideo ? 'mp4' : 'jpg';
  }

  /// Dedupe key: same CDN path = same file, whatever the signature.
  String get key => '${kind.name}:${Uri.tryParse(url)?.path ?? url}';

  MediaItem copyWith({String? route, String? username, String? shortcode}) {
    return MediaItem(
      kind: kind,
      url: url,
      shortcode: shortcode ?? this.shortcode,
      mediaId: mediaId,
      username: username ?? this.username,
      thumbUrl: thumbUrl,
      width: width,
      height: height,
      route: route ?? this.route,
      takenAt: takenAt,
    );
  }
}

class ProfileInfo {
  ProfileInfo({
    required this.username,
    this.fullName = '',
    this.picUrl = '',
    this.picUrlHd = '',
    this.posts = 0,
    this.followers = 0,
    this.following = 0,
    this.isPrivate = false,
    this.isVerified = false,
    this.userId = '',
    this.pageId = '',
    this.bio = '',
  });

  final String username;
  final String fullName;
  final String picUrl;
  final String picUrlHd;
  final int posts;
  final int followers;
  final int following;
  final bool isPrivate;
  final bool isVerified;

  /// Numeric pk (reels / feed queries).
  final String userId;

  /// Relay page id (posts-tab connection). Not the same as [userId].
  final String pageId;
  final String bio;

  String get bestPic => picUrlHd.isNotEmpty ? picUrlHd : picUrl;
}

/// One post in a profile grid, before its media is resolved.
class GridPost {
  GridPost({
    required this.shortcode,
    this.isVideo = false,
    this.isCarousel = false,
    this.thumbUrl = '',
    this.takenAt = 0,
    this.directItems = const [],
  });

  final String shortcode;
  final bool isVideo;
  final bool isCarousel;
  final String thumbUrl;
  final int takenAt;

  /// Media already present in the grid node (no resolve needed).
  final List<MediaItem> directItems;

  String get kindLabel =>
      isCarousel ? 'Carousel' : (isVideo ? 'Video' : 'Picture');
}

enum BulkMode { all, pictures, videos }

extension BulkModeX on BulkMode {
  String get label => switch (this) {
    BulkMode.all => 'All',
    BulkMode.pictures => 'Pictures',
    BulkMode.videos => 'Videos',
  };

  bool accepts(MediaKind kind) => switch (this) {
    BulkMode.all => true,
    BulkMode.pictures => kind == MediaKind.picture,
    BulkMode.videos => kind == MediaKind.video,
  };

  bool acceptsPost(GridPost post) {
    if (this == BulkMode.all || post.isCarousel) return true;
    return this == BulkMode.videos ? post.isVideo : !post.isVideo;
  }
}

class IgdlException implements Exception {
  IgdlException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// A surface is rate-limited / login-walled. Carries the HTTP status.
class RouteClosed extends IgdlException {
  RouteClosed(this.route, this.status) : super('$route: HTTP $status');
  final String route;
  final int status;
}

class SurfaceReport {
  SurfaceReport(this.route, this.status, this.count, [this.detail = '']);
  final String route;
  final String status;
  final int count;
  final String detail;
}

class ResolveResult {
  ResolveResult(
    this.items,
    this.report, {
    this.expected = 0,
    this.gated = false,
  });
  final List<MediaItem> items;
  final List<SurfaceReport> report;
  final int expected;
  final bool gated;

  String get winningRoute => items.isEmpty ? '' : items.first.route;
}
