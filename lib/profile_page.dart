/// Profile tab: profile card, picture, stories, highlights,
/// bulk download (all / pictures / videos) with resume state.
library;

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:material_ui/material_ui.dart';

import 'app_state.dart';
import 'download_manager.dart';
import 'extract.dart';
import 'models.dart';
import 'preview_page.dart';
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
  final _controller = TextEditingController();
  bool _loading = false;
  bool _working = false;
  String _status = '';
  ProfileInfo? _info;
  List<GridPost> _posts = [];
  String _cursor = '';
  bool _hasNext = false;
  BulkMode _mode = BulkMode.all;
  bool _includeReels = true;
  String _progress = '';

  @override
  void initState() {
    super.initState();
    AppState.pendingProfile.addListener(_onPending);
    _onPending();
  }

  @override
  void dispose() {
    AppState.pendingProfile.removeListener(_onPending);
    _controller.dispose();
    super.dispose();
  }

  void _onPending() {
    final user = AppState.pendingProfile.value;
    if (user == null || user.isEmpty) return;
    AppState.pendingProfile.value = null;
    _controller.text = user;
    _load();
  }

  Future<void> _load() async {
    final username = parseUsername(_controller.text);
    if (username == null) {
      toast(context, 'Enter a username or profile link', aboveDock: true);
      return;
    }
    setState(() {
      _loading = true;
      _status = '';
      _info = null;
      _posts = [];
    });
    try {
      final loaded = await AppState.engine.loadProfile(username);
      await Store.instance.pushRecent('https://www.instagram.com/$username/');
      if (!mounted) return;
      setState(() {
        _info = loaded.info;
        _posts = loaded.posts;
        _cursor = loaded.cursor;
        _hasNext = loaded.hasNext;
        _status = loaded.info.isPrivate
            ? 'Private account — only the profile picture is public.'
            : '';
      });
      Haptics.success();
    } catch (e) {
      if (mounted) {
        setState(() => _status = e is IgdlException ? e.message : '$e');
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
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _downloadItems(
    List<MediaItem> items,
    String folder,
    String stemBase,
  ) async {
    if (items.isEmpty) return;
    final jobs = await DownloadManager.instance.downloadAll(
      items,
      folder: folder,
      stemFor: (item, index) => items.length == 1
          ? stemBase
          : '${stemBase}_${(index + 1).toString().padLeft(2, '0')}',
    );
    AppState.libraryChanged();
    final done = jobs.where((j) => j.state == JobState.done).length;
    final skipped = jobs.where((j) => j.state == JobState.skipped).length;
    if (mounted) {
      toast(
        context,
        'Saved $done${skipped > 0 ? ' · already had $skipped' : ''}',
        aboveDock: true,
      );
    }
  }

  Future<void> _profilePic() async {
    final info = _info;
    if (info == null || _working) return;
    setState(() => _working = true);
    try {
      final item = await AppState.engine.profilePic(info.username);
      if (item == null) {
        if (mounted) {
          toast(context, 'No profile picture returned', aboveDock: true);
        }
        return;
      }
      await _downloadItems([item], info.username, '${info.username}_profile');
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _stories({required bool bulk}) async {
    final info = _info;
    if (info == null || _working) return;
    setState(() {
      _working = true;
      _progress = 'Stories…';
    });
    try {
      final items = await AppState.engine.stories(info.username);
      if (items.isNotEmpty) {
        await _downloadItems(items, info.username, 'story');
      } else if (mounted) {
        toast(
          context,
          'No current stories returned anonymously',
          aboveDock: true,
        );
      }
      if (bulk) {
        setState(() => _progress = 'Highlights…');
        await _highlights();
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

  Future<void> _highlights() async {
    final info = _info;
    if (info == null) return;
    final ids = await AppState.engine.highlightIds(info.username);
    if (ids.isEmpty) {
      if (mounted) {
        toast(context, 'No public highlights found', aboveDock: true);
      }
      return;
    }
    var total = 0;
    for (var i = 0; i < ids.length; i++) {
      if (mounted) {
        setState(() => _progress = 'Highlight ${i + 1}/${ids.length}…');
      }
      final items = await AppState.engine.highlight(
        ids[i],
        username: info.username,
      );
      total += items.length;
      await _downloadItems(
        items,
        '${info.username}/highlights',
        'highlight_${ids[i]}',
      );
    }
    if (mounted && total == 0) {
      toast(context, 'Highlights returned no media', aboveDock: true);
    }
  }

  Future<void> _bulk() async {
    final info = _info;
    if (info == null || _working) return;
    setState(() {
      _working = true;
      _progress = 'Collecting posts…';
    });
    try {
      // Gather the full grid (posts + reels), paging as needed.
      var posts = List<GridPost>.of(_posts);
      var cursor = _cursor;
      var hasNext = _hasNext;
      final limit = Store.instance.settings.bulkLimit;
      while (hasNext && (limit == 0 || posts.length < limit)) {
        final next = await AppState.engine.nextPage(info, cursor);
        if (next.posts.isEmpty) break;
        final known = posts.map((p) => p.shortcode).toSet();
        posts.addAll(next.posts.where((p) => !known.contains(p.shortcode)));
        cursor = next.cursor;
        hasNext = next.hasNext;
        if (mounted) {
          setState(() => _progress = 'Collecting posts… ${posts.length}');
        }
      }
      if (_includeReels && _mode != BulkMode.pictures) {
        if (mounted) setState(() => _progress = 'Collecting reels…');
        final reels = await AppState.engine.loadReels(info);
        final known = posts.map((p) => p.shortcode).toSet();
        posts.addAll(reels.where((p) => !known.contains(p.shortcode)));
      }
      if (limit > 0 && posts.length > limit) {
        posts = posts.sublist(0, limit);
      }

      final targets = posts.where(_mode.acceptsPost).toList();
      var saved = 0, skippedDone = 0, failed = 0;
      for (var i = 0; i < targets.length; i++) {
        final post = targets[i];
        if (Store.instance.isDone(info.username, post.shortcode)) {
          skippedDone++;
          continue;
        }
        if (mounted) {
          setState(
            () => _progress =
                '${i + 1}/${targets.length} · ${post.shortcode} (${post.kindLabel})',
          );
        }
        try {
          List<MediaItem> items;
          if (post.directItems.isNotEmpty &&
              post.directItems.any((it) => _mode.accepts(it.kind))) {
            items = post.directItems;
          } else {
            final result = await AppState.engine.resolvePost(
              post.shortcode,
              expectVideo: post.isVideo && !post.isCarousel,
            );
            items = result.items;
          }
          items = items.where((it) => _mode.accepts(it.kind)).toList();
          if (items.isEmpty) {
            failed++;
            continue;
          }
          final jobs = await DownloadManager.instance.downloadAll(
            items,
            folder: info.username,
            stemFor: (item, index) => items.length == 1
                ? post.shortcode
                : '${post.shortcode}_${(index + 1).toString().padLeft(2, '0')}',
          );
          final ok = jobs.every(
            (j) => j.state == JobState.done || j.state == JobState.skipped,
          );
          saved += jobs.where((j) => j.state == JobState.done).length;
          if (ok) {
            await Store.instance.markDone(info.username, post.shortcode);
          } else {
            failed++;
          }
        } catch (_) {
          failed++;
        }
      }
      AppState.libraryChanged();
      if (mounted) {
        Haptics.success();
        toast(
          context,
          'Bulk done · saved $saved files'
          '${skippedDone > 0 ? ' · skipped $skippedDone done' : ''}'
          '${failed > 0 ? ' · failed $failed' : ''}',
          aboveDock: true,
        );
      }
    } catch (e) {
      if (mounted) {
        toast(context, e is IgdlException ? e.message : '$e', aboveDock: true);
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
    return ListView(
      physics: scrollPhysics,
      padding: EdgeInsets.fromLTRB(
        margin,
        context.safe.top + 18,
        margin,
        context.dockInset,
      ),
      children: [
        const SectionHead('Profile', 'Bulk & more'),
        const SizedBox(height: 18),
        Container(
          decoration: BoxDecoration(
            color: N.fill,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Row(
            children: [
              Padding(
                padding: const EdgeInsets.only(left: 14),
                child: Text(
                  '@',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: N.sub,
                  ),
                ),
              ),
              Expanded(
                child: TextField(
                  controller: _controller,
                  autocorrect: false,
                  enableSuggestions: false,
                  textInputAction: TextInputAction.go,
                  onSubmitted: (_) => _load(),
                  style: TextStyle(fontSize: 15, color: N.text),
                  decoration: InputDecoration(
                    hintText: 'username',
                    hintStyle: TextStyle(fontSize: 15, color: N.sub),
                    border: InputBorder.none,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 16,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        RedButton(
          label: 'Load profile',
          icon: CupertinoIcons.person_crop_circle,
          busy: _loading,
          onTap: _load,
        ),
        if (_status.isNotEmpty) ...[
          const SizedBox(height: 14),
          Text(_status, style: N.body),
        ],
        if (info != null) ...[
          const SizedBox(height: 20),
          _profileCard(info),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: SoftButton(
                  label: 'Profile pic',
                  icon: CupertinoIcons.person_crop_square,
                  onTap: _working ? null : _profilePic,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: SoftButton(
                  label: 'Stories',
                  icon: CupertinoIcons.circle,
                  onTap: _working ? null : () => _stories(bulk: false),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: SoftButton(
                  label: 'Highlights',
                  icon: CupertinoIcons.star_circle,
                  onTap: _working
                      ? null
                      : () async {
                          setState(() => _working = true);
                          try {
                            await _highlights();
                          } finally {
                            if (mounted) {
                              setState(() {
                                _working = false;
                                _progress = '';
                              });
                            }
                          }
                        },
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: SoftButton(
                  label: 'Bulk stories',
                  icon: CupertinoIcons.square_stack_3d_down_right,
                  onTap: _working ? null : () => _stories(bulk: true),
                ),
              ),
            ],
          ),
          const SizedBox(height: 22),
          Text('Bulk download', style: N.head),
          const SizedBox(height: 6),
          Text(
            'Downloads every post${_includeReels ? ' and reel' : ''} '
            'Instagram returns anonymously. Finished posts are skipped '
            'next time (${Store.instance.doneCount(info.username)} done).',
            style: N.body,
          ),
          const SizedBox(height: 12),
          Segments<BulkMode>(
            values: BulkMode.values,
            selected: _mode,
            labelOf: (m) => m.label,
            onSelect: (m) => setState(() => _mode = m),
          ),
          const SizedBox(height: 10),
          GroupCard(
            children: [
              GroupRow(
                icon: CupertinoIcons.play_rectangle,
                label: 'Include reels tab',
                detail: 'Reels not in the posts grid',
                divider: false,
                trailing: Switch(
                  value: _includeReels,
                  onChanged: (v) => setState(() => _includeReels = v),
                ),
              ),
            ],
          ),
          if (_progress.isNotEmpty) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: 10),
                Expanded(child: Text(_progress, style: N.label)),
              ],
            ),
          ],
          const SizedBox(height: 12),
          RedButton(
            label: 'Download ${_mode.label.toLowerCase()}',
            icon: CupertinoIcons.arrow_down_circle_fill,
            busy: _working,
            onTap: info.isPrivate ? null : _bulk,
          ),
          if (_posts.isNotEmpty) ...[
            const SizedBox(height: 24),
            Row(
              children: [
                Expanded(child: Text('Posts', style: N.head)),
                Tag('${_posts.length} loaded'),
              ],
            ),
            const SizedBox(height: 12),
            GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3,
                mainAxisSpacing: 8,
                crossAxisSpacing: 8,
                childAspectRatio: 0.8,
              ),
              itemCount: _posts.length,
              itemBuilder: (context, i) {
                final post = _posts[i];
                final done = Store.instance.isDone(
                  info.username,
                  post.shortcode,
                );
                return Pressable(
                  onTap: () => AppState.openLink(
                    'https://www.instagram.com/${post.isVideo ? 'reel' : 'p'}/${post.shortcode}/',
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(14),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        RemoteThumb(url: post.thumbUrl, isVideo: post.isVideo),
                        if (post.isCarousel)
                          const Positioned(
                            top: 7,
                            right: 7,
                            child: Icon(
                              CupertinoIcons.square_stack_fill,
                              size: 15,
                              color: Colors.white,
                            ),
                          ),
                        if (done)
                          const Positioned(
                            bottom: 7,
                            right: 7,
                            child: Icon(
                              CupertinoIcons.checkmark_circle_fill,
                              size: 16,
                              color: N.red,
                            ),
                          ),
                      ],
                    ),
                  ),
                );
              },
            ),
            if (_hasNext) ...[
              const SizedBox(height: 12),
              SoftButton(
                label: 'Load more posts',
                icon: CupertinoIcons.chevron_down,
                onTap: _loading ? null : _loadMore,
              ),
            ],
          ],
        ],
      ],
    );
  }

  Widget _profileCard(ProfileInfo info) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: N.surface,
        borderRadius: BorderRadius.circular(Radii.card),
      ),
      child: Column(
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(2.5),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: const LinearGradient(
                    colors: [N.red, Color(0xFFFF7A18)],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                ),
                child: CircleAvatar(
                  radius: 34,
                  backgroundColor: N.surface2,
                  backgroundImage: info.bestPic.isNotEmpty
                      ? NetworkImage(info.bestPic)
                      : null,
                  child: info.bestPic.isEmpty
                      ? Icon(CupertinoIcons.person_fill, size: 30, color: N.sub)
                      : null,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            '@${info.username}',
                            style: N.head,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (info.isVerified) ...[
                          const SizedBox(width: 5),
                          const Icon(
                            CupertinoIcons.checkmark_seal_fill,
                            size: 16,
                            color: N.red,
                          ),
                        ],
                        if (info.isPrivate) ...[
                          const SizedBox(width: 5),
                          Icon(
                            CupertinoIcons.lock_fill,
                            size: 14,
                            color: N.sub,
                          ),
                        ],
                      ],
                    ),
                    if (info.fullName.isNotEmpty)
                      Text(info.fullName, style: N.body),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              _stat(fmtCount(info.posts), 'Posts'),
              _stat(fmtCount(info.followers), 'Followers'),
              _stat(fmtCount(info.following), 'Following'),
            ],
          ),
          if (info.bio.isNotEmpty) ...[
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerLeft,
              child: Text(info.bio, style: N.body),
            ),
          ],
        ],
      ),
    );
  }

  Widget _stat(String value, String label) {
    return Expanded(
      child: Column(
        children: [
          Text(
            value,
            style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w700,
              color: N.text,
            ),
          ),
          Text(label, style: N.caption),
        ],
      ),
    );
  }
}
