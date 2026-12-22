/// Library tab: everything downloaded, grouped filter, multi-select
/// share / save to Photos / delete.
library;

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import 'app_state.dart';
import 'download_manager.dart';
import 'preview_page.dart';
import 'store.dart';
import 'theme.dart';
import 'widgets.dart';

enum _Filter { all, pictures, videos }

class LibraryPage extends StatefulWidget {
  const LibraryPage({super.key});

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> {
  List<LibraryFile> _files = [];
  bool _loading = true;
  _Filter _filter = _Filter.all;
  String _folder = 'All';
  final Set<String> _selected = {};
  bool _selecting = false;

  @override
  void initState() {
    super.initState();
    AppState.libraryVersion.addListener(_reload);
    _reload();
  }

  @override
  void dispose() {
    AppState.libraryVersion.removeListener(_reload);
    super.dispose();
  }

  Future<void> _reload() async {
    final files = await scanLibrary();
    if (mounted) {
      setState(() {
        _files = files;
        _loading = false;
      });
    }
  }

  List<String> get _folders {
    final set = <String>{'All'};
    for (final f in _files) {
      if (f.folder.isNotEmpty) set.add(f.folder);
    }
    return set.toList()..sort();
  }

  List<LibraryFile> get _visible => _files.where((f) {
    if (_folder != 'All' && f.folder != _folder) return false;
    return switch (_filter) {
      _Filter.all => true,
      _Filter.pictures => !f.isVideo,
      _Filter.videos => f.isVideo,
    };
  }).toList();

  int get _totalBytes => _files.fold(0, (a, f) => a + f.size);

  Future<void> _shareSelected() async {
    final chosen = _visible
        .where((f) => _selected.contains(f.file.path))
        .toList();
    if (chosen.isEmpty) return;
    final box = context.findRenderObject() as RenderBox?;
    await Share.shareXFiles(
      chosen.map((f) => XFile(f.file.path)).toList(),
      sharePositionOrigin: box == null
          ? null
          : box.localToGlobal(Offset.zero) & box.size,
    );
  }

  Future<void> _saveSelected() async {
    final chosen = _visible
        .where((f) => _selected.contains(f.file.path))
        .toList();
    var ok = 0;
    for (final f in chosen) {
      if (await DownloadManager.instance.saveToPhotos(f.file, f.isVideo)) {
        ok++;
      }
    }
    if (mounted) {
      toast(context, 'Saved $ok/${chosen.length} to Photos', aboveDock: true);
      setState(() {
        _selecting = false;
        _selected.clear();
      });
    }
  }

  Future<void> _deleteSelected() async {
    final chosen = _visible
        .where((f) => _selected.contains(f.file.path))
        .toList();
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: N.surface,
        title: Text(
          'Delete ${chosen.length}?',
          style: TextStyle(color: N.text),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text('Cancel', style: TextStyle(color: N.sub)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete', style: TextStyle(color: N.red)),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    for (final f in chosen) {
      try {
        await f.file.delete();
      } catch (_) {}
    }
    if (mounted) {
      setState(() {
        _selecting = false;
        _selected.clear();
      });
      await _reload();
      if (mounted) {
        toast(context, 'Deleted', aboveDock: true);
      }
    }
  }

  /// Account picker as a sheet: stays usable with many accounts,
  /// unlike a long horizontal row of chips.
  Future<void> _pickFolder() async {
    final counts = <String, int>{};
    for (final f in _files) {
      if (f.folder.isNotEmpty) {
        counts[f.folder] = (counts[f.folder] ?? 0) + 1;
      }
    }
    final folders = _folders;
    final picked = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: N.surface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) {
        var query = '';
        return StatefulBuilder(
          builder: (context, setSheetState) {
            final shown = folders
                .where(
                  (f) =>
                      query.isEmpty ||
                      f.toLowerCase().contains(query.toLowerCase()),
                )
                .toList();
            return SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text('Account', style: N.head),
                    if (folders.length > 8) ...[
                      const SizedBox(height: 12),
                      Container(
                        decoration: BoxDecoration(
                          color: N.fill,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        child: TextField(
                          style: TextStyle(color: N.text),
                          decoration: InputDecoration(
                            border: InputBorder.none,
                            hintText: 'Search',
                            hintStyle: TextStyle(color: N.sub),
                          ),
                          autocorrect: false,
                          onChanged: (v) =>
                              setSheetState(() => query = v.trim()),
                        ),
                      ),
                    ],
                    const SizedBox(height: 8),
                    Flexible(
                      child: ListView.builder(
                        shrinkWrap: true,
                        itemCount: shown.length,
                        itemBuilder: (_, i) {
                          final folder = shown[i];
                          final active = folder == _folder;
                          return Pressable(
                            onTap: () => Navigator.of(sheetContext).pop(folder),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      folder == 'All'
                                          ? 'All accounts'
                                          : '@$folder',
                                      style: N.label,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  Text(
                                    folder == 'All'
                                        ? '${_files.length}'
                                        : '${counts[folder] ?? 0}',
                                    style: N.caption,
                                  ),
                                  const SizedBox(width: 10),
                                  Icon(
                                    CupertinoIcons.checkmark,
                                    size: 17,
                                    color: active ? N.red : Colors.transparent,
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
    if (picked != null && mounted) setState(() => _folder = picked);
  }

  @override
  Widget build(BuildContext context) {
    final margin = context.margin;
    final visible = _visible;
    return RefreshIndicator(
      color: N.red,
      backgroundColor: N.surface,
      onRefresh: _reload,
      child: ListView(
        physics: scrollPhysics,
        padding: EdgeInsets.fromLTRB(
          margin,
          context.safe.top + 18,
          margin,
          context.dockInset,
        ),
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(child: SectionHead('Library', 'Downloads')),
              if (_files.isNotEmpty)
                Pressable(
                  onTap: () => setState(() {
                    _selecting = !_selecting;
                    _selected.clear();
                  }),
                  child: Text(
                    _selecting ? 'Done' : 'Select',
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: N.red,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Text('${_files.length} · ${fmtBytes(_totalBytes)}', style: N.body),
          const SizedBox(height: 16),
          Segments<_Filter>(
            values: _Filter.values,
            selected: _filter,
            labelOf: (f) => switch (f) {
              _Filter.all => 'All',
              _Filter.pictures => 'Pictures',
              _Filter.videos => 'Videos',
            },
            onSelect: (f) => setState(() => _filter = f),
          ),
          if (_folders.length > 2) ...[
            const SizedBox(height: 12),
            Pressable(
              onTap: _pickFolder,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 13,
                ),
                decoration: BoxDecoration(
                  color: N.fill,
                  borderRadius: BorderRadius.circular(Radii.card),
                ),
                child: Row(
                  children: [
                    Icon(CupertinoIcons.person_fill, size: 17, color: N.sub),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        _folder == 'All' ? 'All accounts' : '@$_folder',
                        style: N.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    Icon(
                      CupertinoIcons.chevron_up_chevron_down,
                      size: 15,
                      color: N.sub,
                    ),
                  ],
                ),
              ),
            ),
          ],
          if (_selecting && _selected.isNotEmpty) ...[
            const SizedBox(height: 14),
            GlassSurface(
              borderRadius: 18,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  Text('${_selected.length} selected', style: N.label),
                  const Spacer(),
                  _action(CupertinoIcons.square_arrow_up, _shareSelected),
                  _action(CupertinoIcons.photo_on_rectangle, _saveSelected),
                  _action(CupertinoIcons.trash, _deleteSelected, danger: true),
                ],
              ),
            ),
          ],
          const SizedBox(height: 16),
          if (_loading)
            const Padding(
              padding: EdgeInsets.only(top: 60),
              child: Center(child: CircularProgressIndicator(color: N.red)),
            )
          else if (visible.isEmpty)
            const EmptyState(
              icon: CupertinoIcons.collections,
              title: 'Nothing here yet',
              body: 'Your downloads will show here.',
            )
          else
            GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3,
                mainAxisSpacing: 8,
                crossAxisSpacing: 8,
                childAspectRatio: 0.8,
              ),
              itemCount: visible.length,
              itemBuilder: (context, i) => _cell(visible[i]),
            ),
        ],
      ),
    );
  }

  Widget _action(IconData icon, VoidCallback onTap, {bool danger = false}) {
    return Pressable(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(9),
        child: Icon(icon, size: 20, color: danger ? N.red : N.text),
      ),
    );
  }

  Widget _cell(LibraryFile item) {
    final selected = _selected.contains(item.file.path);
    return Pressable(
      onTap: () {
        if (_selecting) {
          setState(() {
            selected
                ? _selected.remove(item.file.path)
                : _selected.add(item.file.path);
          });
          Haptics.selection();
        } else {
          Navigator.of(context).push(pageRoute((_) => PreviewPage(item: item)));
        }
      },
      onLongPress: () {
        setState(() {
          _selecting = true;
          _selected.add(item.file.path);
        });
        Haptics.light();
      },
      child: ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (item.isVideo)
              Container(
                color: N.surface2,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    GlassSurface(
                      borderRadius: 22,
                      padding: const EdgeInsets.all(10),
                      shadow: false,
                      child: const Icon(
                        CupertinoIcons.play_fill,
                        size: 18,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Text(
                        item.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: N.caption,
                      ),
                    ),
                  ],
                ),
              )
            else
              Image.file(
                item.file,
                fit: BoxFit.cover,
                cacheWidth: 360,
                errorBuilder: (_, _, _) => Container(
                  color: N.surface2,
                  child: Icon(CupertinoIcons.photo, size: 28, color: N.sub),
                ),
              ),
            Positioned(left: 7, bottom: 7, child: Tag(fmtBytes(item.size))),
            if (_selecting)
              Positioned(
                top: 8,
                right: 8,
                child: Container(
                  width: 24,
                  height: 24,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: selected
                        ? N.redDark
                        : Colors.black.withValues(alpha: 0.45),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.8),
                      width: 1.2,
                    ),
                  ),
                  child: selected
                      ? const Icon(
                          CupertinoIcons.checkmark,
                          size: 13,
                          color: Colors.white,
                        )
                      : null,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
