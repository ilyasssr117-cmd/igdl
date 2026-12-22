/// Shared app state: one engine, cross-tab requests.
library;

import 'package:flutter/foundation.dart';

import 'dock.dart';
import 'surfaces.dart';

abstract final class AppState {
  static final Engine engine = Engine();

  /// Current tab (dock + pages listen).
  static final ValueNotifier<IgdlTab> tab = ValueNotifier(IgdlTab.download);

  /// Link handed to the Download tab (deep link / clipboard / recent).
  static final ValueNotifier<String?> pendingLink = ValueNotifier(null);

  /// Username handed to the Profile tab.
  static final ValueNotifier<String?> pendingProfile = ValueNotifier(null);

  /// Bumped when library contents change.
  static final ValueNotifier<int> libraryVersion = ValueNotifier(0);

  /// Bumped when settings change (theme/glass rebuild).
  static final ValueNotifier<int> settingsVersion = ValueNotifier(0);

  static void openLink(String link) {
    pendingLink.value = link;
    tab.value = IgdlTab.download;
  }

  static void openProfile(String username) {
    pendingProfile.value = username;
    tab.value = IgdlTab.profile;
  }

  static void libraryChanged() => libraryVersion.value++;
  static void settingsChanged() => settingsVersion.value++;
}
