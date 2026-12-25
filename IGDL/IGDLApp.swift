import SwiftUI

/// Shared app state: one engine, cross-tab requests.
@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()
    let engine = Engine()
    @Published var tab: IgdlTab = .download
    @Published var pendingProfile: String?

    func openProfile(_ username: String) {
        pendingProfile = username
        tab = .profile
    }
}

@main
struct IGDLApp: App {
    @ObservedObject private var store = Store.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .preferredColorScheme(store.dark ? .dark : .light)
        }
    }
}

struct RootView: View {
    @ObservedObject private var state = AppState.shared
    // DownloadManager is NOT observed here: progress updates
    // would re-render every page. Only the badge view below
    // observes it, so a downloading file never delays a tap.

    var body: some View {
        ZStack(alignment: .bottom) {
            Theme.bg.ignoresSafeArea()
            // Pages stay alive so scroll/profile state survives tab
            // switches; Library still reloads on every appear via
            // onChange of tab + the downloads signal.
            ZStack {
                DownloadView()
                    .opacity(state.tab == .download ? 1 : 0)
                    .allowsHitTesting(state.tab == .download)
                    .accessibilityHidden(state.tab != .download)
                ProfileView()
                    .opacity(state.tab == .profile ? 1 : 0)
                    .allowsHitTesting(state.tab == .profile)
                    .accessibilityHidden(state.tab != .profile)
                LibraryView(isActive: state.tab == .library)
                    .opacity(state.tab == .library ? 1 : 0)
                    .allowsHitTesting(state.tab == .library)
                    .accessibilityHidden(state.tab != .library)
                SettingsView()
                    .opacity(state.tab == .settings ? 1 : 0)
                    .allowsHitTesting(state.tab == .settings)
                    .accessibilityHidden(state.tab != .settings)
            }
            DockWithBadge(tab: $state.tab)
                .frame(maxWidth: 380)
                .padding(.horizontal, 20)
                .padding(.bottom, 10)
                // Dart dockBottomGap = safeBottom - 4 from the
                // screen edge; SwiftUI lays out above the safe
                // area, so shift down to the same visual gap.
                .offset(y: 14)
            ToastView()
        }
        // The dock stays at the screen bottom; the keyboard
        // covers it instead of pushing it up over the page.
        .ignoresSafeArea(.keyboard, edges: .bottom)
    }
}

/// Dock + active-download badge. Isolated observer so progress
/// ticks re-render only the dock, never the pages behind it.
private struct DockWithBadge: View {
    @Binding var tab: IgdlTab
    @ObservedObject private var downloads = DownloadManager.shared
    var body: some View {
        Dock(tab: $tab, libraryBadge: downloads.activeCount)
    }
}
