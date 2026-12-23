import SwiftUI

/// Settings, Dart settings_page.dart: largeTitle, spacing 22,
/// GroupCards spacing 14, GroupRows, switch track redDark,
/// Downloads detail as caption under the label.
struct SettingsView: View {
    @ObservedObject private var store = Store.shared
    @State private var files: [LibraryFile] = []
    @State private var confirmDelete = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Settings").largeTitleStyle()
                Spacer().frame(height: 22)

                GroupCard {
                    toggleRow(icon: "photo.on.rectangle",
                              label: "Also save to Photos",
                              value: $store.saveToPhotos, divider: false)
                }
                Spacer().frame(height: 14)
                GroupCard {
                    toggleRow(icon: "moon.fill", label: "Dark",
                              value: $store.dark)
                    toggleRow(icon: "sparkles", label: "Glass",
                              value: $store.glass, divider: false)
                }
                Spacer().frame(height: 14)
                GroupCard {
                    GroupRow(
                        icon: "folder.fill", label: "Downloads",
                        detail: "\(files.count) · \(fmtBytes(files.reduce(0) { $0 + $1.size }))")
                    GroupRow(icon: "trash.fill", label: "Delete all",
                             danger: true, divider: false,
                             action: files.isEmpty ? nil
                                 : { confirmDelete = true })
                }
            }
            .padding(.horizontal, Theme.margin)
            .padding(.top, 18)
            .padding(.bottom, Theme.pageBottom)
        }
        .background(Theme.bg)
        .task { files = await scanLibraryAsync() }
        .onChange(of: store.downloadsVersion) { _ in
            Task { files = await scanLibraryAsync() }
        }
        .alert("Delete all downloads?", isPresented: $confirmDelete) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { deleteAll() }
        }
    }

    private func toggleRow(icon: String, label: String,
                           value: Binding<Bool>,
                           divider: Bool = true) -> some View {
        GroupRow(icon: icon, label: label, divider: divider) {
            Toggle("", isOn: value)
                .labelsHidden()
                .tint(Theme.redDark)
        }
    }

    private func deleteAll() {
        Store.shared.clearDone()
        Task.detached(priority: .userInitiated) {
            let root = libraryRoot()
            if let entries = try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: nil) {
                for entry in entries {
                    try? FileManager.default.removeItem(at: entry)
                }
            }
            Store.shared.downloadsChanged()
        }
        ToastCenter.shared.show("Deleted")
    }
}
