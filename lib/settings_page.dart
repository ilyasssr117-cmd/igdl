/// Settings tab: saving, downloads, appearance, storage, about.
library;

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:material_ui/material_ui.dart';

import 'app_state.dart';
import 'store.dart';
import 'theme.dart';
import 'widgets.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  Settings get _s => Store.instance.settings;
  int _libraryBytes = 0;
  int _libraryCount = 0;

  @override
  void initState() {
    super.initState();
    _measure();
  }

  Future<void> _measure() async {
    final files = await scanLibrary();
    if (mounted) {
      setState(() {
        _libraryCount = files.length;
        _libraryBytes = files.fold(0, (a, f) => a + f.size);
      });
    }
  }

  Future<void> _save() async {
    await Store.instance.saveSettings();
    AppState.settingsChanged();
    if (mounted) setState(() {});
  }

  Future<void> _editAlbum() async {
    final controller = TextEditingController(text: _s.album);
    final value = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: N.surface,
        title: Text('Photos album', style: TextStyle(color: N.text)),
        content: TextField(
          controller: controller,
          autocorrect: false,
          style: TextStyle(color: N.text),
          decoration: InputDecoration(
            hintText: 'Album name (empty = none)',
            hintStyle: TextStyle(color: N.sub),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text('Cancel', style: TextStyle(color: N.sub)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: const Text('Save', style: TextStyle(color: N.red)),
          ),
        ],
      ),
    );
    if (value != null) {
      _s.album = value;
      await _save();
    }
  }

  Future<void> _pickNumber({
    required String title,
    required List<int> values,
    required int current,
    required String Function(int) labelOf,
    required ValueChanged<int> onPick,
  }) async {
    await showModalBottomSheet<void>(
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
              Text(title, style: N.head),
              const SizedBox(height: 12),
              for (final value in values)
                Pressable(
                  onTap: () {
                    onPick(value);
                    Navigator.pop(context);
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 11),
                    child: Row(
                      children: [
                        Expanded(child: Text(labelOf(value), style: N.label)),
                        if (value == current)
                          const Icon(
                            CupertinoIcons.checkmark,
                            size: 17,
                            color: N.red,
                          ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    await _save();
  }

  Future<void> _clearLibrary() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: N.surface,
        title: Text('Delete all downloads?', style: TextStyle(color: N.text)),
        content: Text(
          '$_libraryCount files (${fmtBytes(_libraryBytes)}) will be '
          'removed from the app. Copies in Photos stay.',
          style: N.body,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text('Cancel', style: TextStyle(color: N.sub)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete all', style: TextStyle(color: N.red)),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    final root = await libraryRoot();
    await for (final entity in root.list()) {
      try {
        await entity.delete(recursive: true);
      } catch (_) {}
    }
    AppState.libraryChanged();
    await _measure();
    if (mounted) toast(context, 'Library cleared', aboveDock: true);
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
        const SectionHead('Settings', 'IGDL'),
        const SizedBox(height: 20),
        Text('SAVING', style: N.overline),
        const SizedBox(height: 8),
        GroupCard(
          children: [
            GroupRow(
              icon: CupertinoIcons.photo_on_rectangle,
              label: 'Save to Photos',
              detail: 'Every download also goes to your gallery',
              trailing: Switch(
                value: _s.saveToPhotos,
                onChanged: (v) {
                  _s.saveToPhotos = v;
                  _save();
                },
              ),
            ),
            GroupRow(
              icon: CupertinoIcons.collections,
              label: 'Photos album',
              detail: _s.album.isEmpty ? 'No album' : _s.album,
              onTap: _editAlbum,
            ),
            GroupRow(
              icon: CupertinoIcons.checkmark_shield,
              label: 'Skip existing files',
              detail: 'Do not re-download what is already saved',
              divider: false,
              trailing: Switch(
                value: _s.skipExisting,
                onChanged: (v) {
                  _s.skipExisting = v;
                  _save();
                },
              ),
            ),
          ],
        ),
        const SizedBox(height: 22),
        Text('DOWNLOADS', style: N.overline),
        const SizedBox(height: 8),
        GroupCard(
          children: [
            GroupRow(
              icon: CupertinoIcons.arrow_down_circle,
              label: 'Parallel downloads',
              detail: '${_s.parallel} at a time',
              onTap: () => _pickNumber(
                title: 'Parallel downloads',
                values: [1, 2, 3, 4, 6],
                current: _s.parallel,
                labelOf: (v) => '$v at a time',
                onPick: (v) => _s.parallel = v,
              ),
            ),
            GroupRow(
              icon: CupertinoIcons.square_stack_3d_down_right,
              label: 'Bulk limit',
              detail: _s.bulkLimit == 0
                  ? 'All posts'
                  : 'First ${_s.bulkLimit} posts',
              divider: false,
              onTap: () => _pickNumber(
                title: 'Bulk limit',
                values: [0, 12, 24, 50, 100, 200],
                current: _s.bulkLimit,
                labelOf: (v) => v == 0 ? 'All posts' : 'First $v posts',
                onPick: (v) => _s.bulkLimit = v,
              ),
            ),
          ],
        ),
        const SizedBox(height: 22),
        Text('APPEARANCE', style: N.overline),
        const SizedBox(height: 8),
        GroupCard(
          children: [
            GroupRow(
              icon: CupertinoIcons.moon_fill,
              label: 'Dark theme',
              detail: 'Matte black, like NOIR/VXTUBE',
              trailing: Switch(
                value: _s.dark,
                onChanged: (v) {
                  _s.dark = v;
                  _save();
                },
              ),
            ),
            GroupRow(
              icon: CupertinoIcons.sparkles,
              label: 'Liquid Glass',
              detail: 'Blurred dock, bars and toasts',
              divider: false,
              trailing: Switch(
                value: _s.glass,
                onChanged: (v) {
                  _s.glass = v;
                  _save();
                },
              ),
            ),
          ],
        ),
        const SizedBox(height: 22),
        Text('STORAGE', style: N.overline),
        const SizedBox(height: 8),
        GroupCard(
          children: [
            GroupRow(
              icon: CupertinoIcons.folder,
              label: 'Library',
              detail: '$_libraryCount files · ${fmtBytes(_libraryBytes)}',
            ),
            GroupRow(
              icon: CupertinoIcons.trash,
              label: 'Delete all downloads',
              danger: true,
              divider: false,
              onTap: _libraryCount == 0 ? null : _clearLibrary,
            ),
          ],
        ),
        const SizedBox(height: 22),
        Text('ABOUT', style: N.overline),
        const SizedBox(height: 8),
        GroupCard(
          children: [
            GroupRow(
              icon: CupertinoIcons.info_circle,
              label: 'IGDL 1.0.0',
              detail: 'Anonymous public Instagram downloader',
            ),
            GroupRow(
              icon: CupertinoIcons.lock_shield,
              label: 'Public only',
              detail:
                  'Private, gated and login-walled content is never bypassed',
              divider: false,
            ),
          ],
        ),
        const SizedBox(height: 18),
        Text(
          'Surfaces race in parallel — Polaris page, GraphQL, embed, '
          'media API and resolver fallbacks. og:image is a last resort '
          'only, never proof a carousel is complete.',
          style: N.caption,
        ),
      ],
    );
  }
}
