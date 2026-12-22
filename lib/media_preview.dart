/// Preview before downloading: swipe through the media, watch the
/// video, then download with one button. Nothing downloads by
/// itself.
library;

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';

import 'download_manager.dart';
import 'models.dart';
import 'theme.dart';
import 'widgets.dart';

class MediaPreviewPage extends StatefulWidget {
  const MediaPreviewPage({
    super.key,
    required this.items,
    this.title = '',
    this.folder = 'posts',
  });

  final List<MediaItem> items;
  final String title;
  final String folder;

  @override
  State<MediaPreviewPage> createState() => _MediaPreviewPageState();
}

class _MediaPreviewPageState extends State<MediaPreviewPage> {
  final _page = PageController();
  int _index = 0;
  bool _busy = false;

  @override
  void dispose() {
    _page.dispose();
    super.dispose();
  }

  Future<void> _download(List<MediaItem> items) async {
    if (_busy || items.isEmpty) return;
    setState(() => _busy = true);
    final jobs = await DownloadManager.instance.downloadAll(
      items,
      folder: widget.folder,
      stemFor: (item, i) {
        final base = item.shortcode.isNotEmpty
            ? item.shortcode
            : (item.username.isNotEmpty ? item.username : 'igdl');
        return items.length > 1 ? '${base}_${i + 1}' : base;
      },
    );
    if (!mounted) return;
    setState(() => _busy = false);
    final ok = jobs
        .where((j) => j.state == JobState.done || j.state == JobState.skipped)
        .length;
    toast(
      context,
      ok == jobs.length ? 'Saved to Library' : 'Saved $ok of ${jobs.length}',
      aboveDock: true,
    );
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.items;
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          PageView.builder(
            controller: _page,
            itemCount: items.length,
            onPageChanged: (i) => setState(() => _index = i),
            itemBuilder: (_, i) => _MediaView(item: items[i]),
          ),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: [
                  _RoundButton(
                    icon: CupertinoIcons.chevron_left,
                    onTap: () => Navigator.of(context).pop(),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      widget.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (items.length > 1)
                    Text(
                      '${_index + 1}/${items.length}',
                      style: const TextStyle(color: Colors.white70),
                    ),
                ],
              ),
            ),
          ),
          Positioned(
            left: 16,
            right: 16,
            bottom: MediaQuery.viewPaddingOf(context).bottom + 16,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                RedButton(
                  label: _busy ? 'Downloading…' : 'Download',
                  icon: CupertinoIcons.arrow_down_circle_fill,
                  busy: _busy,
                  onTap: _busy ? null : () => _download([items[_index]]),
                ),
                if (items.length > 1) ...[
                  const SizedBox(height: 8),
                  SoftButton(
                    label: 'Download all (${items.length})',
                    onTap: _busy ? null : () => _download(items),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({required this.icon, required this.onTap});
  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Pressable(
      onTap: onTap,
      child: Container(
        width: 38,
        height: 38,
        decoration: const BoxDecoration(
          color: Color(0x66000000),
          shape: BoxShape.circle,
        ),
        child: Icon(icon, color: Colors.white, size: 20),
      ),
    );
  }
}

class _MediaView extends StatefulWidget {
  const _MediaView({required this.item});
  final MediaItem item;

  @override
  State<_MediaView> createState() => _MediaViewState();
}

class _MediaViewState extends State<_MediaView> {
  VideoPlayerController? _video;

  @override
  void initState() {
    super.initState();
    if (widget.item.isVideo) {
      _video =
          VideoPlayerController.networkUrl(
              Uri.parse(widget.item.url),
              httpHeaders: const {
                'User-Agent':
                    'Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) '
                    'AppleWebKit/605.1.15 (KHTML, like Gecko) '
                    'Version/17.0 Mobile/15E148 Safari/604.1',
                'Referer': 'https://www.instagram.com/',
              },
            )
            ..setLooping(true)
            ..initialize().then((_) {
              if (mounted) setState(() {});
              _video?.play();
            });
      _video?.addListener(_tick);
    }
  }

  void _tick() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _video?.removeListener(_tick);
    _video?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    if (!item.isVideo) {
      return InteractiveViewer(
        maxScale: 4,
        child: Center(
          child: Image.network(
            item.url,
            fit: BoxFit.contain,
            headers: const {'Referer': 'https://www.instagram.com/'},
            loadingBuilder: (_, child, progress) => progress == null
                ? child
                : const CircularProgressIndicator(color: Colors.white),
            errorBuilder: (_, _, _) => const Icon(
              CupertinoIcons.photo,
              color: Colors.white38,
              size: 48,
            ),
          ),
        ),
      );
    }
    final v = _video;
    if (v == null || !v.value.isInitialized) {
      return Stack(
        fit: StackFit.expand,
        children: [
          if (item.thumbUrl.isNotEmpty)
            Image.network(
              item.thumbUrl,
              fit: BoxFit.contain,
              headers: const {'Referer': 'https://www.instagram.com/'},
              errorBuilder: (_, _, _) => const SizedBox.shrink(),
            ),
          const Center(child: CircularProgressIndicator(color: Colors.white)),
        ],
      );
    }
    return GestureDetector(
      onTap: () => v.value.isPlaying ? v.pause() : v.play(),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Center(
            child: AspectRatio(
              aspectRatio: v.value.aspectRatio,
              child: VideoPlayer(v),
            ),
          ),
          if (!v.value.isPlaying)
            const Center(
              child: Icon(
                CupertinoIcons.play_circle_fill,
                color: Colors.white,
                size: 64,
              ),
            ),
        ],
      ),
    );
  }
}
