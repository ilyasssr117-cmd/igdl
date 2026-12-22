/// Full-screen preview: zoomable image, video with glass controls.
library;

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';
import 'package:video_player/video_player.dart';

import 'download_manager.dart';
import 'store.dart';
import 'theme.dart';
import 'widgets.dart';

class PreviewPage extends StatefulWidget {
  const PreviewPage({super.key, required this.item});
  final LibraryFile item;

  @override
  State<PreviewPage> createState() => _PreviewPageState();
}

class _PreviewPageState extends State<PreviewPage> {
  VideoPlayerController? _video;
  bool _showControls = true;

  @override
  void initState() {
    super.initState();
    if (widget.item.isVideo) {
      _video = VideoPlayerController.file(widget.item.file)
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

  String _fmt(Duration d) {
    final m = d.inMinutes;
    final s = (d.inSeconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  Future<void> _share() async {
    final box = context.findRenderObject() as RenderBox?;
    await Share.shareXFiles(
      [XFile(widget.item.file.path)],
      subject: widget.item.name,
      sharePositionOrigin: box == null
          ? null
          : box.localToGlobal(Offset.zero) & box.size,
    );
  }

  Future<void> _savePhotos() async {
    final ok = await DownloadManager.instance.saveToPhotos(
      widget.item.file,
      widget.item.isVideo,
    );
    if (mounted) {
      toast(
        context,
        ok ? 'Saved to Photos' : 'Could not save to Photos',
        aboveDock: true,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              onTap: () => setState(() => _showControls = !_showControls),
              child: item.isVideo ? _videoBody() : _imageBody(),
            ),
          ),
          if (_showControls) ...[
            Positioned(
              top: context.safe.top + 10,
              left: 16,
              right: 16,
              child: Row(
                children: [
                  _glassIcon(
                    CupertinoIcons.chevron_left,
                    () => Navigator.of(context).pop(),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          item.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: Colors.white,
                          ),
                        ),
                        Text(
                          '${item.folder} · ${fmtBytes(item.size)}',
                          style: TextStyle(
                            fontSize: 12,
                            color: Colors.white.withValues(alpha: 0.65),
                          ),
                        ),
                      ],
                    ),
                  ),
                  _glassIcon(CupertinoIcons.square_arrow_up, _share),
                  const SizedBox(width: 10),
                  _glassIcon(CupertinoIcons.photo_on_rectangle, _savePhotos),
                ],
              ),
            ),
            if (item.isVideo && _video != null && _video!.value.isInitialized)
              Positioned(
                left: 16,
                right: 16,
                bottom: context.safe.bottom + 18,
                child: GlassSurface(
                  borderRadius: 24,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  child: Row(
                    children: [
                      Pressable(
                        onTap: () {
                          final v = _video!;
                          v.value.isPlaying ? v.pause() : v.play();
                          Haptics.light();
                        },
                        child: Icon(
                          _video!.value.isPlaying
                              ? CupertinoIcons.pause_fill
                              : CupertinoIcons.play_fill,
                          size: 24,
                          color: Colors.white,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Text(
                        _fmt(_video!.value.position),
                        style: const TextStyle(
                          fontSize: 12,
                          color: Colors.white,
                        ),
                      ),
                      Expanded(
                        child: SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            activeTrackColor: N.red,
                            inactiveTrackColor: Colors.white.withValues(
                              alpha: 0.25,
                            ),
                            thumbColor: Colors.white,
                            trackHeight: 3,
                            thumbShape: const RoundSliderThumbShape(
                              enabledThumbRadius: 6,
                            ),
                          ),
                          child: Slider(
                            value: _video!.value.duration.inMilliseconds == 0
                                ? 0
                                : _video!.value.position.inMilliseconds /
                                      _video!.value.duration.inMilliseconds,
                            onChanged: (v) {
                              final target = _video!.value.duration * v;
                              _video!.seekTo(target);
                            },
                          ),
                        ),
                      ),
                      Text(
                        _fmt(_video!.value.duration),
                        style: const TextStyle(
                          fontSize: 12,
                          color: Colors.white,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }

  Widget _glassIcon(IconData icon, VoidCallback onTap) {
    return Pressable(
      onTap: onTap,
      child: GlassSurface(
        borderRadius: 20,
        padding: const EdgeInsets.all(9),
        child: Icon(icon, size: 19, color: Colors.white),
      ),
    );
  }

  Widget _imageBody() {
    return InteractiveViewer(
      minScale: 1,
      maxScale: 5,
      child: Center(child: Image.file(widget.item.file, fit: BoxFit.contain)),
    );
  }

  Widget _videoBody() {
    final v = _video;
    if (v == null || !v.value.isInitialized) {
      return const Center(child: CircularProgressIndicator(color: N.red));
    }
    return Center(
      child: AspectRatio(
        aspectRatio: v.value.aspectRatio == 0 ? 9 / 16 : v.value.aspectRatio,
        child: VideoPlayer(v),
      ),
    );
  }
}

/// Remote media preview before download (image or poster + play badge).
class RemoteThumb extends StatelessWidget {
  const RemoteThumb({
    super.key,
    required this.url,
    this.isVideo = false,
    this.selected,
  });
  final String url;
  final bool isVideo;
  final bool? selected;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        if (url.isNotEmpty && !isVideo)
          Image.network(
            url,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => _placeholder(),
            loadingBuilder: (_, child, progress) =>
                progress == null ? child : _placeholder(),
          )
        else if (url.isNotEmpty)
          Image.network(
            url,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => _placeholder(),
            loadingBuilder: (_, child, progress) =>
                progress == null ? child : _placeholder(),
          )
        else
          _placeholder(),
        if (isVideo)
          Center(
            child: GlassSurface(
              borderRadius: 22,
              padding: const EdgeInsets.all(10),
              shadow: false,
              child: const Icon(
                CupertinoIcons.play_fill,
                size: 18,
                color: Colors.white,
              ),
            ),
          ),
        if (selected != null)
          Positioned(
            top: 8,
            right: 8,
            child: Container(
              width: 24,
              height: 24,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: selected!
                    ? N.redDark
                    : Colors.black.withValues(alpha: 0.45),
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.8),
                  width: 1.2,
                ),
              ),
              child: selected!
                  ? const Icon(
                      CupertinoIcons.checkmark,
                      size: 13,
                      color: Colors.white,
                    )
                  : null,
            ),
          ),
      ],
    );
  }

  Widget _placeholder() {
    return Container(
      color: N.surface2,
      child: Icon(
        isVideo ? CupertinoIcons.play_rectangle_fill : CupertinoIcons.photo,
        size: 30,
        color: N.sub,
      ),
    );
  }
}
