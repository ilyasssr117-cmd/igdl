/// Download tab: paste a link, resolve, preview, select, save.
library;

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:flutter/services.dart';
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

class DownloadPage extends StatefulWidget {
  const DownloadPage({super.key});

  @override
  State<DownloadPage> createState() => _DownloadPageState();
}

class _DownloadPageState extends State<DownloadPage>
    with WidgetsBindingObserver {
  final _controller = TextEditingController();
  bool _resolving = false;
  bool _downloading = false;
  String _status = '';
  List<MediaItem> _items = [];
  final Set<int> _selected = {};
  String _folder = 'posts';
  String _stemBase = 'media';
  List<SurfaceReport> _report = [];
  String? _clipboardLink;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    AppState.pendingLink.addListener(_onPending);
    _checkClipboard();
    _onPending();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    AppState.pendingLink.removeListener(_onPending);
    _controller.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _checkClipboard();
  }

  void _onPending() {
    final link = AppState.pendingLink.value;
    if (link == null || link.isEmpty) return;
    AppState.pendingLink.value = null;
    _controller.text = link;
    _resolve();
  }

  Future<void> _checkClipboard() async {
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final text = data?.text?.trim() ?? '';
      if (text.contains('instagram.com') && text != _controller.text) {
        if (mounted) setState(() => _clipboardLink = text);
      }
    } catch (_) {}
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim() ?? '';
    if (text.isEmpty) {
      if (mounted) toast(context, 'Clipboard is empty', aboveDock: true);
      return;
    }
    _controller.text = text;
    setState(() => _clipboardLink = null);
    await _resolve();
  }

  Future<void> _resolve() async {
    final link = _controller.text.trim();
    if (link.isEmpty || _resolving) return;
    final classified = classifyLink(link);
    if (classified.kind == LinkKind.unknown) {
      toast(context, 'Not an Instagram link or username', aboveDock: true);
      return;
    }
    if (classified.kind == LinkKind.profile) {
      AppState.openProfile(classified.value);
      return;
    }
    setState(() {
      _resolving = true;
      _items = [];
      _selected.clear();
      _report = [];
      _status = 'Resolving…';
    });
    Haptics.light();
    try {
      final engine = AppState.engine;
      List<MediaItem> items;
      switch (classified.kind) {
        case LinkKind.post:
          final result = await engine.resolvePost(
            classified.value,
            expectVideo: isReelUrl(link),
          );
          items = result.items;
          _report = result.report;
          _folder = 'posts';
          _stemBase = classified.value;
          if (items.isEmpty && result.gated) {
            _status =
                'This post is gated (age/region/sensitive) for logged-out visitors.';
          }
        case LinkKind.story:
          items = await engine.stories(classified.value);
          _folder = classified.value;
          _stemBase = 'story';
          if (items.isEmpty) {
            _status =
                'No current stories returned anonymously for @${classified.value}.';
          }
        case LinkKind.highlight:
          items = await engine.highlight(classified.value);
          _folder = 'highlights';
          _stemBase = 'highlight_${classified.value}';
        default:
          items = [];
      }
      await Store.instance.pushRecent(link);
      if (!mounted) return;
      setState(() {
        _items = items;
        _selected.addAll(List.generate(items.length, (i) => i));
        _status = items.isEmpty
            ? (_status.isNotEmpty
                  ? _status
                  : 'Nothing returned. The post may be private, gated, or Instagram is rate-limiting this connection.')
            : '${items.length} item${items.length == 1 ? '' : 's'} via ${items.first.route}';
      });
      if (items.isNotEmpty) Haptics.success();
    } catch (e) {
      if (mounted) {
        setState(() => _status = e is IgdlException ? e.message : '$e');
      }
    } finally {
      if (mounted) setState(() => _resolving = false);
    }
  }

  Future<void> _downloadSelected() async {
    final chosen = [for (final i in _selected.toList()..sort()) _items[i]];
    if (chosen.isEmpty || _downloading) return;
    setState(() => _downloading = true);
    final jobs = await DownloadManager.instance.downloadAll(
      chosen,
      folder: _folder,
      stemFor: (item, index) => chosen.length == 1
          ? _stemBase
          : '${_stemBase}_${(index + 1).toString().padLeft(2, '0')}',
    );
    AppState.libraryChanged();
    if (!mounted) return;
    setState(() => _downloading = false);
    final done = jobs.where((j) => j.state == JobState.done).length;
    final skipped = jobs.where((j) => j.state == JobState.skipped).length;
    final failed = jobs.where((j) => j.state == JobState.failed).length;
    Haptics.success();
    toast(
      context,
      'Saved $done${skipped > 0 ? ' · already had $skipped' : ''}${failed > 0 ? ' · failed $failed' : ''}',
      aboveDock: true,
    );
  }

  Future<void> _probe() async {
    final code = parseShortcode(_controller.text.trim());
    if (code == null) {
      toast(context, 'Paste a post/reel link to probe', aboveDock: true);
      return;
    }
    setState(() => _resolving = true);
    final report = await AppState.engine.probePost(code);
    if (!mounted) return;
    setState(() {
      _resolving = false;
      _report = report;
    });
    _showReport();
  }

  void _showReport() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: N.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 38,
                  height: 5,
                  decoration: BoxDecoration(
                    color: N.surface2,
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Text('Surfaces', style: N.head),
              const SizedBox(height: 4),
              Text('What each route answered for this post.', style: N.body),
              const SizedBox(height: 14),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final r in _report)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 7),
                        child: Row(
                          children: [
                            Icon(
                              r.status == 'ok'
                                  ? CupertinoIcons.checkmark_circle_fill
                                  : CupertinoIcons.xmark_circle,
                              size: 17,
                              color: r.status == 'ok' ? N.red : N.sub,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '${r.route} · ${r.status} · ${r.count}',
                                    style: N.label,
                                  ),
                                  if (r.detail.isNotEmpty)
                                    Text(
                                      r.detail,
                                      style: N.caption,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final margin = context.margin;
    return ListView(
      physics: scrollPhysics,
      padding: EdgeInsets.fromLTRB(
        margin,
        context.safe.top + 18,
        margin,
        context.dockInset,
      ),
      children: [
        Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: Image.asset(
                'assets/icon/igdl_icon.png',
                width: 44,
                height: 44,
              ),
            ),
            const SizedBox(width: 12),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('IGDL', style: N.largeTitle),
                Text('Public Instagram downloader', style: N.caption),
              ],
            ),
          ],
        ),
        const SizedBox(height: 22),
        _linkField(),
        if (_clipboardLink != null) ...[
          const SizedBox(height: 10),
          Pressable(
            onTap: _paste,
            child: GlassSurface(
              borderRadius: 16,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
              shadow: false,
              child: Row(
                children: [
                  const Icon(
                    CupertinoIcons.doc_on_clipboard_fill,
                    size: 17,
                    color: N.red,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Link in clipboard — tap to download',
                      style: N.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Icon(CupertinoIcons.chevron_right, size: 14, color: N.sub),
                ],
              ),
            ),
          ),
        ],
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: RedButton(
                label: 'Resolve',
                icon: CupertinoIcons.search,
                busy: _resolving,
                onTap: _resolve,
              ),
            ),
            const SizedBox(width: 10),
            SoftButton(
              label: 'Paste',
              icon: CupertinoIcons.doc_on_clipboard,
              onTap: _paste,
            ),
            const SizedBox(width: 10),
            SoftButton(
              label: 'Probe',
              icon: CupertinoIcons.antenna_radiowaves_left_right,
              onTap: _resolving ? null : _probe,
            ),
          ],
        ),
        if (_status.isNotEmpty) ...[
          const SizedBox(height: 14),
          Text(_status, style: N.body),
        ],
        if (_items.isNotEmpty) ...[
          const SizedBox(height: 18),
          Row(
            children: [
              Expanded(child: Text('Preview', style: N.head)),
              Tag('${_selected.length}/${_items.length} selected', red: true),
              const SizedBox(width: 8),
              Pressable(
                onTap: () => setState(() {
                  if (_selected.length == _items.length) {
                    _selected.clear();
                  } else {
                    _selected.addAll(List.generate(_items.length, (i) => i));
                  }
                }),
                child: Text(
                  _selected.length == _items.length ? 'None' : 'All',
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: N.red,
                  ),
                ),
              ),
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
            itemCount: _items.length,
            itemBuilder: (context, i) {
              final item = _items[i];
              final selected = _selected.contains(i);
              return Pressable(
                onTap: () => setState(() {
                  selected ? _selected.remove(i) : _selected.add(i);
                  Haptics.selection();
                }),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: RemoteThumb(
                    url: item.isVideo ? item.thumbUrl : item.url,
                    isVideo: item.isVideo,
                    selected: selected,
                  ),
                ),
              );
            },
          ),
          const SizedBox(height: 14),
          RedButton(
            label:
                'Download ${_selected.length} item${_selected.length == 1 ? '' : 's'}',
            icon: CupertinoIcons.arrow_down_circle_fill,
            busy: _downloading,
            onTap: _selected.isEmpty ? null : _downloadSelected,
          ),
          if (_report.isNotEmpty) ...[
            const SizedBox(height: 10),
            SoftButton(
              label: 'Surface report',
              icon: CupertinoIcons.list_bullet,
              onTap: _showReport,
            ),
          ],
        ],
        _jobsSection(),
        _recentSection(),
        const SizedBox(height: 22),
        Text(
          'Only media Instagram returns to logged-out visitors. Private, '
          'age/region-gated and login-walled content is not bypassed. '
          'Rate limits are Instagram\'s, per connection.',
          style: N.caption,
        ),
      ],
    );
  }

  Widget _linkField() {
    return Container(
      decoration: BoxDecoration(
        color: N.fill,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 14),
            child: Icon(CupertinoIcons.link, size: 18, color: N.sub),
          ),
          Expanded(
            child: TextField(
              controller: _controller,
              autocorrect: false,
              enableSuggestions: false,
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.go,
              onSubmitted: (_) => _resolve(),
              style: TextStyle(fontSize: 15, color: N.text),
              decoration: InputDecoration(
                hintText: 'Post, reel, story or @username',
                hintStyle: TextStyle(fontSize: 15, color: N.sub),
                border: InputBorder.none,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 16,
                ),
              ),
            ),
          ),
          if (_controller.text.isNotEmpty)
            Pressable(
              onTap: () => setState(() {
                _controller.clear();
                _items = [];
                _status = '';
              }),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Icon(
                  CupertinoIcons.clear_circled_solid,
                  size: 18,
                  color: N.sub,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _jobsSection() {
    return StreamBuilder<void>(
      stream: DownloadManager.instance.changes,
      builder: (context, _) {
        final jobs = DownloadManager.instance.jobs;
        if (jobs.isEmpty) return const SizedBox.shrink();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 24),
            Row(
              children: [
                Expanded(child: Text('Downloads', style: N.head)),
                if (!DownloadManager.instance.busy)
                  Pressable(
                    onTap: DownloadManager.instance.clearFinished,
                    child: const Text(
                      'Clear',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: N.red,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            GroupCard(
              children: [
                for (var i = 0; i < jobs.length; i++)
                  _jobRow(jobs[i], divider: i != jobs.length - 1),
              ],
            ),
          ],
        );
      },
    );
  }

  Widget _jobRow(DownloadJob job, {bool divider = true}) {
    final (icon, color) = switch (job.state) {
      JobState.done => (CupertinoIcons.checkmark_circle_fill, N.red),
      JobState.skipped => (CupertinoIcons.checkmark_circle, N.sub),
      JobState.failed => (CupertinoIcons.exclamationmark_circle_fill, N.red),
      JobState.saving => (CupertinoIcons.photo_on_rectangle, N.text),
      JobState.downloading => (CupertinoIcons.arrow_down_circle, N.text),
      JobState.queued => (CupertinoIcons.clock, N.sub),
    };
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 11, 14, 11),
          child: Row(
            children: [
              Icon(icon, size: 20, color: color),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${job.title} · ${job.item.isVideo ? 'Video' : 'Picture'}',
                      style: N.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 3),
                    if (job.state == JobState.downloading ||
                        job.state == JobState.saving)
                      ThinProgress(job.progress)
                    else
                      Text(
                        switch (job.state) {
                          JobState.done =>
                            'Saved${Store.instance.settings.saveToPhotos ? ' to Photos + Library' : ' to Library'}',
                          JobState.skipped => 'Already in Library',
                          JobState.failed => job.error,
                          JobState.queued => 'Queued',
                          _ => '',
                        },
                        style: N.caption,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                  ],
                ),
              ),
              if (job.state == JobState.downloading && job.total > 0)
                Text(
                  '${fmtBytes(job.received)} / ${fmtBytes(job.total)}',
                  style: N.caption,
                ),
            ],
          ),
        ),
        if (divider)
          Padding(
            padding: const EdgeInsets.only(left: 45),
            child: Divider(height: 0.5, thickness: 0.5, color: N.line),
          ),
      ],
    );
  }

  Widget _recentSection() {
    final recent = Store.instance.recent;
    if (recent.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 24),
        Row(
          children: [
            Expanded(child: Text('Recent', style: N.head)),
            Pressable(
              onTap: () async {
                await Store.instance.clearRecent();
                if (mounted) setState(() {});
              },
              child: const Text(
                'Clear',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: N.red,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        GroupCard(
          children: [
            for (var i = 0; i < recent.length; i++)
              GroupRow(
                icon: CupertinoIcons.clock,
                label: recent[i],
                divider: i != recent.length - 1,
                onTap: () {
                  _controller.text = recent[i];
                  _resolve();
                },
              ),
          ],
        ),
      ],
    );
  }
}
