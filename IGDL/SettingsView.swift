import SwiftUI

/// Studio controls for account sessions, appearance and local
/// storage. Account persistence remains opt-in and Keychain-backed.
struct SettingsView: View {
    @ObservedObject private var store = Store.shared
    @ObservedObject private var accounts = AccountStore.shared
    @State private var showLogin = false
    @State private var files: [LibraryFile] = []
    @State private var confirmDelete = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                StudioMark(compact: true)
                Spacer().frame(height: 24)
                StudioEyebrow(text: "SYSTEM CONTROL")
                Text("Make it yours.")
                    .font(.system(size: 34, weight: .black, design: .rounded))
                    .tracking(-1.2)
                    .foregroundColor(Theme.text)
                    .padding(.top, 7)
                Text("Accounts, appearance and storage — all in one place.")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(Theme.sub)
                    .padding(.top, 5)
                    .padding(.bottom, 22)

                accountsCard
                Spacer().frame(height: 14)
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
        .background { StudioBackdrop() }
        .task { files = await scanLibraryAsync() }
        .onChange(of: store.downloadsVersion) { _ in
            Task { files = await scanLibraryAsync() }
        }
        .sheet(isPresented: $showLogin) {
            NavigationStack {
                InstagramLoginView { account in
                    showLogin = false
                    if let account {
                        accounts.add(account)
                        ToastCenter.shared.show("@\(account.username) added")
                    }
                }
                .navigationTitle("Add Instagram account")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { showLogin = false }
                    }
                }
            }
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
            Toggle(label, isOn: value)
                .labelsHidden()
                .tint(Theme.acid)
                .accessibilityLabel(label)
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


extension SettingsView {
    /// Optional accounts: anonymous by default, up to two saved.
    private var accountsCard: some View {
        GroupCard {
            GroupRow(icon: "person.crop.circle.badge.plus",
                     label: "Instagram accounts",
                     detail: accounts.active.map { "Using @\($0.username)" }
                         ?? "Anonymous (no account)",
                     divider: true)
            GroupRow(icon: "eye.slash", label: "Anonymous",
                     detail: accounts.activeId == nil ? "Active" : nil,
                     action: { accounts.select(nil) }) {
                if accounts.activeId == nil {
                    Image(systemName: "checkmark").foregroundColor(Theme.red)
                }
            }
            ForEach(accounts.accounts) { account in
                GroupRow(icon: "person.crop.circle",
                         label: "@\(account.username)",
                         detail: accounts.activeId == account.id ? "Active" : nil,
                         action: { accounts.select(account.id) }) {
                    HStack(spacing: 14) {
                        if accounts.activeId == account.id {
                            Image(systemName: "checkmark")
                                .foregroundColor(Theme.red)
                        }
                        Image(systemName: "trash")
                            .foregroundColor(Theme.red)
                            .contentShape(Rectangle())
                            .onTapGesture { accounts.remove(account.id) }
                    }
                }
            }
            if accounts.accounts.count < AccountStore.maxAccounts {
                GroupRow(icon: "plus.circle",
                         label: accounts.accounts.isEmpty
                             ? "Add Instagram account"
                             : "Add a second account",
                         detail: "Optional · official Instagram login",
                         divider: false,
                         action: { showLogin = true })
            }
            if !accounts.accounts.isEmpty {
                toggleRow(icon: "arrow.triangle.2.circlepath",
                          label: "Switch on expired session",
                          value: $accounts.autoSwitch, divider: false)
            }
        }
    }
}
