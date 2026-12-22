/// IGDL — anonymous public Instagram downloader.
/// NOIR/VXTUBE glass design: matte black, signal red, floating dock.
library;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'app_state.dart';
import 'dock.dart';
import 'download_manager.dart';
import 'download_page.dart';
import 'library_page.dart';
import 'profile_page.dart';
import 'settings_page.dart';
import 'store.dart';
import 'theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Store.instance.init();
  runApp(const IgdlApp());
}

class IgdlApp extends StatefulWidget {
  const IgdlApp({super.key});

  @override
  State<IgdlApp> createState() => _IgdlAppState();
}

class _IgdlAppState extends State<IgdlApp> {
  static const _links = MethodChannel('igdl/deeplink');

  @override
  void initState() {
    super.initState();
    _links.setMethodCallHandler((call) async {
      if (call.method == 'link' && call.arguments is String) {
        _handleLink(call.arguments as String);
      }
    });
    () async {
      try {
        final link = await _links.invokeMethod<String>('initialLink');
        if (link != null) _handleLink(link);
      } catch (_) {}
    }();
    AppState.settingsVersion.addListener(_rebuild);
  }

  @override
  void dispose() {
    AppState.settingsVersion.removeListener(_rebuild);
    super.dispose();
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }

  /// igdl://download?url=... or igdl://home
  void _handleLink(String link) {
    final uri = Uri.tryParse(link);
    final target = uri?.queryParameters['url'];
    if (target != null && target.isNotEmpty) {
      AppState.openLink(target);
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = Store.instance.settings;
    N.dark = settings.dark;
    N.glassEnabled = settings.glass;
    return MaterialApp(
      title: 'IGDL',
      debugShowCheckedModeBanner: false,
      theme: igdlTheme(Brightness.light),
      darkTheme: igdlTheme(Brightness.dark),
      themeMode: settings.dark ? ThemeMode.dark : ThemeMode.light,
      builder: (context, child) {
        final brightness = Theme.of(context).brightness;
        N.dark = brightness == Brightness.dark;
        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: N.dark
              ? SystemUiOverlayStyle.light
              : SystemUiOverlayStyle.dark,
          child: child ?? const SizedBox.shrink(),
        );
      },
      home: const _Shell(),
    );
  }
}

class _Shell extends StatelessWidget {
  const _Shell();

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<IgdlTab>(
      valueListenable: AppState.tab,
      builder: (context, tab, _) {
        return Scaffold(
          backgroundColor: N.bg,
          body: Stack(
            children: [
              IndexedStack(
                index: tab.index,
                children: const [
                  DownloadPage(),
                  ProfilePage(),
                  LibraryPage(),
                  SettingsPage(),
                ],
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: StreamBuilder<void>(
                  stream: DownloadManager.instance.changes,
                  builder: (context, _) => IgdlDock(
                    selected: tab,
                    badge: DownloadManager.instance.activeCount,
                    onSelect: (next) => AppState.tab.value = next,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
