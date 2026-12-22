/// Settings, kept short: Photos saving (off by default), look,
/// storage. Nothing else.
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
  int _files = 0;
  int _bytes = 0;

  Settings get _s => Store.instance.settings;

  @override
  void initState() {
    super.initState();
    _refresh();
    AppState.libraryVersion.addListener(_refresh);
  }

  @override
  void dispose() {
    AppState.libraryVersion.removeListener(_refresh);
    super.dispose();
  }

  Future<void> _refresh() async {
    final files = await scanLibrary();
    if (!mounted) return;
    setState(() {
      _files = files.length;
      _bytes = files.fold(0, (sum, f) => sum + f.size);
    });
  }

  Future<void> _save() async {
    await Store.instance.saveSettings();
    AppState.settingsChanged();
    if (mounted) setState(() {});
  }

  Future<void> _deleteAll() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: N.surface,
        title: Text('Delete all downloads?', style: N.head),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text('Cancel', style: TextStyle(color: N.sub)),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Delete', style: TextStyle(color: N.red)),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final root = await libraryRoot();
    if (await root.exists()) {
      await for (final entry in root.list()) {
        await entry.delete(recursive: true);
      }
    }
    AppState.libraryChanged();
    await _refresh();
    if (mounted) toast(context, 'Deleted', aboveDock: true);
  }

  Widget _toggle(
    IconData icon,
    String label,
    bool value,
    ValueChanged<bool> onChanged, {
    bool divider = true,
  }) {
    return GroupRow(
      icon: icon,
      label: label,
      divider: divider,
      trailing: Switch(
        value: value,
        activeTrackColor: N.redDark,
        onChanged: onChanged,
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
        N.dockBar + 40,
      ),
      children: [
        Text('Settings', style: N.largeTitle),
        const SizedBox(height: 22),
        GroupCard(
          children: [
            _toggle(
              CupertinoIcons.photo_on_rectangle,
              'Also save to Photos',
              _s.saveToPhotos,
              (v) {
                _s.saveToPhotos = v;
                _save();
              },
              divider: false,
            ),
          ],
        ),
        const SizedBox(height: 14),
        GroupCard(
          children: [
            _toggle(CupertinoIcons.moon_fill, 'Dark', _s.dark, (v) {
              _s.dark = v;
              N.dark = v;
              _save();
            }),
            _toggle(CupertinoIcons.sparkles, 'Glass', _s.glass, (v) {
              _s.glass = v;
              N.glassEnabled = v;
              _save();
            }, divider: false),
          ],
        ),
        const SizedBox(height: 14),
        GroupCard(
          children: [
            GroupRow(
              icon: CupertinoIcons.folder_fill,
              label: 'Downloads',
              detail: '$_files · ${fmtBytes(_bytes)}',
            ),
            GroupRow(
              icon: CupertinoIcons.trash_fill,
              label: 'Delete all',
              danger: true,
              divider: false,
              onTap: _files == 0 ? null : _deleteAll,
            ),
          ],
        ),
      ],
    );
  }
}
