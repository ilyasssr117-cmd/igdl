/// Download tab, kept simple: paste a link, tap Get, preview,
/// download. No reports, no technical words.
library;

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'app_state.dart';
import 'download_manager.dart';
import 'extract.dart';
import 'media_preview.dart';
import 'models.dart';
import 'profile.dart';
import 'theme.dart';
import 'widgets.dart';

class DownloadPage extends StatefulWidget {
  const DownloadPage({super.key});

  @override
  State<DownloadPage> createState() => _DownloadPageState();
}

class _DownloadPageState extends State<DownloadPage>
    with WidgetsBindingObserver {
  final _field = TextEditingController();
  bool _busy = false;
  String? _clipboardLink;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    AppState.pendingLink.addListener(_onPending);
    _checkClipboard();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    AppState.pendingLink.removeListener(_onPending);
    _field.dispose();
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
    _field.text = link;
    _get();
  }

  Future<void> _checkClipboard() async {
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final text = data?.text?.trim() ?? '';
      if (!mounted) return;
      final isIg = text.contains('instagram.com') && text != _field.text.trim();
      setState(() => _clipboardLink = isIg ? text : null);
    } catch (_) {}
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim() ?? '';
    if (text.isEmpty) {
      if (mounted) toast(context, 'Clipboard is empty', aboveDock: true);
      return;
    }
    _field.text = text;
    setState(() => _clipboardLink = null);
  }

  Future<void> _get() async {
    final text = _field.text.trim();
    if (text.isEmpty || _busy) return;
    final link = classifyLink(text);
    if (link.kind == LinkKind.profile) {
      AppState.openProfile(link.value);
      return;
    }
    if (link.kind == LinkKind.unknown) {
      toast(context, 'Paste an Instagram link', aboveDock: true);
      return;
    }
    setState(() => _busy = true);
    try {
      final engine = AppState.engine;
      List<MediaItem> items;
      var title = '';
      var folder = 'posts';
      switch (link.kind) {
        case LinkKind.post:
          final result = await engine.resolvePost(link.value);
          items = result.items;
          if (items.isNotEmpty && items.first.username.isNotEmpty) {
            title = '@${items.first.username}';
            folder = items.first.username;
          }
        case LinkKind.story:
          items = await engine.stories(link.value);
          title = '@${link.value}';
          folder = link.value;
        case LinkKind.highlight:
          items = await engine.highlight(link.value);
          folder = 'highlights';
        case LinkKind.profile:
        case LinkKind.unknown:
          items = const [];
      }
      if (!mounted) return;
      if (items.isEmpty) {
        toast(
          context,
          'Could not get this. It may be private.',
          aboveDock: true,
        );
        return;
      }
      await Navigator.of(context).push(
        pageRoute(
          (_) => MediaPreviewPage(items: items, title: title, folder: folder),
        ),
      );
    } catch (_) {
      if (mounted) {
        toast(context, 'Something went wrong. Try again.', aboveDock: true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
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
        N.dockBar + 40,
      ),
      children: [
        Text('IGDL', style: N.largeTitle),
        const SizedBox(height: 24),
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
                    hintText: 'Paste a link or @username',
                    hintStyle: TextStyle(color: N.sub),
                  ),
                  autocorrect: false,
                  enableSuggestions: false,
                  textInputAction: TextInputAction.go,
                  onSubmitted: (_) => _get(),
                ),
              ),
              SoftButton(label: 'Paste', onTap: _paste),
            ],
          ),
        ),
        if (_clipboardLink != null) ...[
          const SizedBox(height: 10),
          Pressable(
            onTap: () {
              _field.text = _clipboardLink!;
              setState(() => _clipboardLink = null);
              _get();
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
              decoration: BoxDecoration(
                color: N.fill,
                borderRadius: BorderRadius.circular(Radii.card),
              ),
              child: Row(
                children: [
                  const Icon(CupertinoIcons.link, size: 18, color: N.red),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text('Open the link you copied', style: N.label),
                  ),
                  Icon(CupertinoIcons.chevron_right, size: 16, color: N.sub),
                ],
              ),
            ),
          ),
        ],
        const SizedBox(height: 14),
        RedButton(
          label: _busy ? 'Loading…' : 'Get',
          icon: CupertinoIcons.arrow_down_circle_fill,
          busy: _busy,
          onTap: _busy ? null : _get,
        ),
        const SizedBox(height: 28),
        StreamBuilder<void>(
          stream: DownloadManager.instance.changes,
          builder: (context, _) {
            final active = DownloadManager.instance.jobs
                .where(
                  (j) =>
                      j.state == JobState.downloading ||
                      j.state == JobState.queued,
                )
                .toList();
            if (active.isEmpty) return const SizedBox.shrink();
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Downloading', style: N.head),
                const SizedBox(height: 10),
                for (final job in active) ...[
                  Row(
                    children: [
                      Expanded(child: Text(job.title, style: N.label)),
                      Text(
                        job.progress >= 0
                            ? '${(job.progress * 100).round()}%'
                            : '…',
                        style: N.caption,
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  ThinProgress(job.progress),
                  const SizedBox(height: 14),
                ],
              ],
            );
          },
        ),
      ],
    );
  }
}
