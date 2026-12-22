/// Profile tab, kept simple: search, three buttons, grid.
/// Tapping a post opens a preview — nothing downloads by itself.
library;

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:material_ui/material_ui.dart';

import 'app_state.dart';
import 'download_manager.dart';
import 'extract.dart';
import 'media_preview.dart';
import 'models.dart';
import 'profile.dart';
import 'store.dart';
import 'theme.dart';
import 'widgets.dart';

class ProfilePage extends StatefulWidget {
  const ProfilePage({super.key});

  @override
  State<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends State<ProfilePage> {
  final _field = TextEditingController();
  bool _loading = false;
  bool _working = false;
  String _progress = '';
  ProfileInfo? _info;
  List<GridPost> _posts = [];
  String _cursor = '';
  bool _hasNext = false;
  bool _reelsOnly = false;
  List<GridPost>? _reels;

  @override
  void initState() {
    super.initState();
    AppState.pendingProfile.addListener(_onPending);
    _onPending();
  }

  @override
  void dispose() {
    AppState.pendingProfile.removeListener(_onPending);
    _field.dispose();
    super.dispose();
  }

  void _onPending() {
    final user = AppState.pendingProfile.value;
    if (user == null || user.isEmpty) return;
    AppState.pendingProfile.value = null;
    _field.text = user;
    _load();
  }

  Future<void> _load() async {
    final username = parseUsername(_field.text);
    if (username == null) {
      toast(context, 'Enter a username', aboveDock: true);
      return;
    }
    setState(() {
      _loading = true;
      _info = null;
      _posts = [];
      _reels = null;
      _reelsOnly = false;
    });
    try {
      final loaded = await AppState.engine.loadProfile(username);
      if (!mounted) return;
      setState(() {
        _info = loaded.info;
        _posts = loaded.posts;
        _cursor = loaded.cursor;
        _hasNext = loaded.hasNext;
      });
    } catch (_) {
      if (mounted) {
        toast(context, 'Could not open @$username', aboveDock: true);
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _loadMore() async {
    final info = _info;
    if (info == null || !_hasNext || _loading) return;
    setState(() => _loading = true);
    try {
      final next = await AppState.engine.nextPage(info, _cursor);
      if (!mounted) return;
      final known = _posts.map((p) => p.shortcode).toSet();
      setState(() {
        _posts.addAll(next.posts.where((p) => !known.contains(p.shortcode)));
        _cursor = next.cursor;
        _hasNext = next.hasNext;
      });
    } catch (_) {
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _showReels(bool reels) async {
    setState(() => _reelsOnly = reels);
    final info = _info;
    if (!reels || info == null || _reels != null || _loading) return;
    setState(() => _loading = true);
    try {
      final loaded = await AppState.engine.loadReels(info);
      if (mounted) setState(() => _reels = loaded);
    } catch (_) {
      if (mounted) setState(() => _reels = const []);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// Tap = preview only.
  Future<void> _openPost(GridPost post) async {
    final info = _info;
    if (info == null || _working) return;
    var items = post.directItems;
    final complete =
        items.isNotEmpty &&
        !post.isCarousel &&
        items.any((i) => i.isVideo == post.isVideo);
    if (!complete) {
      setState(() => _working = true);
      try {
        final result = await AppState.engine.resolvePost(
          post.shortcode,
          expectVideo: post.isVideo,
        );
        items = result.items;
      } catch (_) {
        items = const [];
      } finally {
        if (mounted) setState(() => _working = false);
      }
    }
    if (!mounted) return;
    if (items.isEmpty) {
      toast(context, 'Could not open this post', aboveDock: true);
      return;
    }
    await Navigator.of(context).push(
      pageRoute(
        (_) => MediaPreviewPage(
          items: items
              .map(
                (i) => i.copyWith(
                  username: info.username,
                  shortcode: post.shortcode,
                ),
              )
              .toList(),
          title: '@${info.username}',
          folder: info.username,
        ),
      ),
    );
  }

  Future<void> _photo() async {
    final info = _info;
    if (info == null || _working) return;
    setState(() => _working = true);
    try {
      final item = await AppState.engine.profilePic(info.username);
      if (!mounted) return;
      if (item == null) {
        toast(context, 'No profile photo found', aboveDock: true);
        return;
      }
      await Navigator.of(context).push(
        pageRoute(
          (_) => MediaPreviewPage(
            items: [item],
            title: '@${info.username}',
            folder: info.username,
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _stories() async {
    final info = _info;
    if (info == null || _working) return;
    setState(() => _working = true);
    try {
      final items = await AppState.engine.stories(info.username);
      if (!mounted) return;
      if (items.isEmpty) {
        toast(context, 'No stories now', aboveDock: true);
        return;
      }
      await Navigator.of(context).push(
        pageRoute(
          (_) => MediaPreviewPage(
            items: items,
            title: '@${info.username}',
            folder: info.username,
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _downloadAllSheet() async {
    final mode = await showModalBottomSheet<BulkMode>(
      context: context,
      backgroundColor: N.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Download', style: N.head),
              const SizedBox(height: 12),
              for (final m in BulkMode.values) ...[
                SoftButton(
                  label: switch (m) {
                    BulkMode.all => 'Everything',
                    BulkMode.pictures => 'Pictures only',
                    BulkMode.videos => 'Videos only',
                  },
                  onTap: () => Navigator.of(sheetContext).pop(m),
                ),
                const SizedBox(height: 8),
              ],
            ],
          ),
        ),
      ),
    );
    if (mode != null) await _bulk(mode);
  }

  Future<void> _bulk(BulkMode mode) async {
    final info = _info;
    if (info == null || _working || info.isPrivate) return;
    setState(() {
      _working = true;
      _progress = 'Collecting…';
    });
    try {
      var posts = List<GridPost>.of(_posts);
      var cursor = _cursor;
      var hasNext = _hasNext;
      while (hasNext) {
        final next = await AppState.engine.nextPage(info, cursor);
        if (next.posts.isEmpty) break;
        final known = posts.map((p) => p.shortcode).toSet();
        posts.addAll(next.posts.where((p) => !known.contains(p.shortcode)));
        cursor = next.cursor;
        hasNext = next.hasNext;
        if (mounted) {
          setState(() => _progress = 'Collecting… ${posts.length}');
        }
      }
      if (mode != BulkMode.pictures) {
        final reels = _reels ?? await AppState.engine.loadReels(info);
        final known = posts.map((p) => p.shortcode).toSet();
        posts.addAll(reels.where((p) => !known.contains(p.shortcode)));
      }

      final targets = posts.where(mode.acceptsPost).toList();
      var saved = 0;
      for (var i = 0; i < targets.length; i++) {
        final post = targets[i];
        if (Store.instance.isDone(info.username, post.shortcode)) continue;
        if (mounted) {
          setState(() => _progress = '${i + 1} / ${targets.length}');
        }
        var items = post.directItems.where((it) => mode.accepts(it.kind));
        if (items.isEmpty || post.isCarousel) {
          try {
            final result = await AppState.engine.resolvePost(
              post.shortcode,
              expectVideo: post.isVideo && mode == BulkMode.videos,
            );
            items = result.items.where((it) => mode.accepts(it.kind));
          } catch (_) {
            items = const [];
          }
        }
        final list = items.toList();
        if (list.isEmpty) continue;
        final jobs = await DownloadManager.instance.downloadAll(
          list,
          folder: info.username,
          stemFor: (item, index) => list.length == 1
              ? post.shortcode
              : '${post.shortcode}_${index + 1}',
        );
        if (jobs.any((j) => j.state == JobState.done)) {
          saved += jobs.where((j) => j.state == JobState.done).length;
          await Store.instance.markDone(info.username, post.shortcode);
        }
      }
      AppState.libraryChanged();
      if (mounted) toast(context, 'Saved $saved', aboveDock: true);
    } catch (_) {
      if (mounted) {
        toast(context, 'Something went wrong. Try again.', aboveDock: true);
      }
    } finally {
      if (mounted) {
        setState(() {
          _working = false;
          _progress = '';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final margin = context.margin;
    final info = _info;
    final grid = _reelsOnly ? (_reels ?? const <GridPost>[]) : _posts;
    return ListView(
      physics: scrollPhysics,
      padding: EdgeInsets.fromLTRB(
        margin,
        context.safe.top + 18,
        margin,
        N.dockBar + 40,
      ),
      children: [
        Text('Profile', style: N.largeTitle),
        const SizedBox(height: 20),
        Container(
          decoration: BoxDecoration(
            color: N.fill,
            borderRadius: BorderRadius.circular(Radii.card),
          ),
          padding: const EdgeInsets.fromLTRB(16, 6, 6, 6),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _field,
                  style: TextStyle(color: N.text, fontSize: 16),
                  decoration: InputDecoration(
                    border: InputBorder.none,
                    hintText: '@username',
                    hintStyle: TextStyle(color: N.sub),
                  ),
                  autocorrect: false,
                  enableSuggestions: false,
                  textInputAction: TextInputAction.search,
                  onSubmitted: (_) => _load(),
                ),
              ),
              SoftButton(
                label: _loading ? '…' : 'Open',
                onTap: _loading ? null : _load,
              ),
            ],
          ),
        ),
        if (_loading && info == null) ...[
          const SizedBox(height: 40),
          const Center(child: CircularProgressIndicator(color: N.red)),
        ],
        if (info != null) ...[
          const SizedBox(height: 22),
          Row(
            children: [
              Pressable(
                onTap: _photo,
                child: ClipOval(
                  child: Image.network(
                    info.bestPic,
                    width: 64,
                    height: 64,
                    fit: BoxFit.cover,
                    headers: const {'Referer': 'https://www.instagram.com/'},
                    errorBuilder: (_, _, _) => Container(
                      width: 64,
                      height: 64,
                      color: N.fill,
                      child: Icon(CupertinoIcons.person_fill, color: N.sub),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '@${info.username}',
                      style: N.head,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${fmtCount(info.posts)} posts · '
                      '${fmtCount(info.followers)} followers',
                      style: N.caption,
                    ),
                    if (info.isPrivate)
                      Text('Private account', style: N.caption),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: SoftButton(
                  label: 'Photo',
                  icon: CupertinoIcons.person_crop_circle,
                  onTap: _working ? null : _photo,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: SoftButton(
                  label: 'Stories',
                  icon: CupertinoIcons.circle,
                  onTap: _working || info.isPrivate ? null : _stories,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: SoftButton(
                  label: 'Download',
                  icon: CupertinoIcons.arrow_down_circle,
                  onTap: _working || info.isPrivate ? null : _downloadAllSheet,
                ),
              ),
            ],
          ),
          if (_progress.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(_progress, style: N.caption),
          ],
          if (!info.isPrivate) ...[
            const SizedBox(height: 18),
            Segments<bool>(
              values: const [false, true],
              selected: _reelsOnly,
              labelOf: (v) => v ? 'Reels' : 'Posts',
              onSelect: _showReels,
            ),
            const SizedBox(height: 12),
            if (grid.isEmpty && !_loading)
              Padding(
                padding: const EdgeInsets.only(top: 30),
                child: Center(child: Text('Nothing here', style: N.body)),
              )
            else
              GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 3,
                  mainAxisSpacing: 3,
                  crossAxisSpacing: 3,
                ),
                itemCount: grid.length,
                itemBuilder: (_, i) {
                  final post = grid[i];
                  return Pressable(
                    onTap: () => _openPost(post),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        Image.network(
                          post.thumbUrl,
                          fit: BoxFit.cover,
                          headers: const {
                            'Referer': 'https://www.instagram.com/',
                          },
                          errorBuilder: (_, _, _) => Container(color: N.fill),
                        ),
                        if (post.isVideo || post.isCarousel)
                          Positioned(
                            top: 6,
                            right: 6,
                            child: Icon(
                              post.isCarousel
                                  ? CupertinoIcons.square_stack_3d_up_fill
                                  : CupertinoIcons.play_fill,
                              size: 16,
                              color: Colors.white,
                              shadows: const [
                                Shadow(color: Colors.black54, blurRadius: 4),
                              ],
                            ),
                          ),
                      ],
                    ),
                  );
                },
              ),
            if (!_reelsOnly && _hasNext) ...[
              const SizedBox(height: 14),
              SoftButton(
                label: _loading ? 'Loading…' : 'More',
                onTap: _loading ? null : _loadMore,
              ),
            ],
          ],
        ],
      ],
    );
  }
}
