import Foundation
import Security
import SwiftUI
import WebKit

/// Optional Instagram accounts (max 2). The app stays anonymous
/// by default; adding an account is opt-in from Settings.
///
/// Login happens only on Instagram's official page inside a
/// WKWebView with a non-persistent data store (so a second
/// account can sign in cleanly). The app never sees or stores
/// the password — only the session cookies Instagram sets,
/// kept in the Keychain.
///
/// Cookies only ever grant what that account itself can access;
/// nothing here bypasses private/restricted content the account
/// has no right to. Expired authentication may switch to another
/// saved identity, while 403 and 429 are never treated as a cue
/// to rotate accounts or evade an access/rate restriction.

struct IgAccount: Codable, Identifiable, Equatable {
    var id: String          // ds_user_id
    var username: String
    var cookies: [String: String]
}

final class AccountStore: ObservableObject {
    static let shared = AccountStore()
    static let maxAccounts = 2

    @Published private(set) var accounts: [IgAccount] = []
    /// nil = anonymous (default).
    @Published private(set) var activeId: String?
    @Published var autoSwitch: Bool {
        didSet {
            UserDefaults.standard.set(autoSwitch, forKey: "igdl.autoSwitch")
            lock.lock(); sessionAutoSwitch = autoSwitch; lock.unlock()
        }
    }

    private let lock = NSLock()
    // Router-only snapshots live separately from @Published UI state so
    // network threads never race SwiftUI mutations or block publishers.
    private var sessionAccounts: [IgAccount] = []
    private var sessionActiveId: String?
    private var sessionAutoSwitch = false
    private var failureStreak = 0

    private init() {
        autoSwitch = UserDefaults.standard.bool(forKey: "igdl.autoSwitch")
        accounts = Self.keychainLoad() ?? []
        if let saved = UserDefaults.standard.string(forKey: "igdl.activeAccount"),
           accounts.contains(where: { $0.id == saved }) {
            activeId = saved
        }
        sessionAccounts = accounts
        sessionActiveId = activeId
        sessionAutoSwitch = autoSwitch
    }

    var active: IgAccount? {
        accounts.first { $0.id == activeId }
    }

    /// Atomically snapshots the identity and cookies for one HTTP request.
    /// This prevents a request from combining cookies from one account with
    /// the identity / anonymous jar state of another.
    func sessionSnapshot() -> (id: String?, cookies: [String: String]) {
        lock.lock(); defer { lock.unlock() }
        return (sessionActiveId,
                sessionAccounts.first { $0.id == sessionActiveId }?.cookies ?? [:])
    }

    private func onMain(_ work: @escaping () -> Void) {
        // Async, never sync: main.sync from a network thread waits
        // for the runloop and can deadlock against a main-thread
        // caller waiting on that thread. UI state applies next tick.
        if Thread.isMainThread { work() }
        else { DispatchQueue.main.async(execute: work) }
    }

    func select(_ id: String?) {
        onMain {
            self.lock.lock()
            let changed = self.sessionActiveId != id
            self.sessionActiveId = id
            self.failureStreak = 0
            self.lock.unlock()
            guard changed || self.activeId != id else { return }
            self.activeId = id
            UserDefaults.standard.set(id, forKey: "igdl.activeAccount")
            NotificationCenter.default.post(name: .igdlAccountChanged, object: nil)
        }
    }

    func add(_ account: IgAccount) {
        onMain {
            var updated = self.accounts
            if let i = updated.firstIndex(where: { $0.id == account.id }) {
                updated[i] = account
            } else if updated.count < Self.maxAccounts {
                updated.append(account)
            } else {
                return
            }
            guard Self.keychainSave(updated) else {
                Task { @MainActor in ToastCenter.shared.show("Could not save the account securely") }
                return
            }
            self.lock.lock()
            self.sessionAccounts = updated
            self.lock.unlock()
            self.accounts = updated
            self.select(account.id)
        }
    }

    func remove(_ id: String) {
        onMain {
            let updated = self.accounts.filter { $0.id != id }
            guard updated.count != self.accounts.count else { return }
            guard Self.keychainSave(updated) else {
                Task { @MainActor in ToastCenter.shared.show("Could not update secure account storage") }
                return
            }
            self.lock.lock()
            self.sessionAccounts = updated
            let wasActive = self.sessionActiveId == id
            self.lock.unlock()
            self.accounts = updated
            if wasActive { self.select(nil) }
        }
    }

    /// Only repeated authentication failures (401) can rotate identity.
    /// 403 may represent restricted content and 429 is a rate limit; neither
    /// should trigger account rotation or cooldown clearing.
    @discardableResult
    func noteFailure(status: Int) -> Bool {
        lock.lock(); let enabled = sessionAutoSwitch; lock.unlock()
        guard enabled, status == 401 else { return false }
        lock.lock()
        failureStreak += 1
        let streak = failureStreak
        let current = sessionActiveId
        let next = sessionAccounts.first(where: { $0.id != current })?.id
        lock.unlock()
        guard streak >= 2, current != next else { return false }
        select(next)
        return true
    }

    func noteSuccess() {
        lock.lock(); failureStreak = 0; lock.unlock()
    }

    // MARK: - Keychain

    private static let service = "com.igdl.app.accounts"

    @discardableResult
    private static func keychainSave(_ accounts: [IgAccount]) -> Bool {
        guard let data = try? JSONEncoder().encode(accounts) else { return false }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "accounts",
        ]
        let update = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }

        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] =
            kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let addStatus = SecItemAdd(add as CFDictionary, nil)
        return addStatus == errSecSuccess
    }

    private static func keychainLoad() -> [IgAccount]? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "accounts",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else { return nil }
        return try? JSONDecoder().decode([IgAccount].self, from: data)
    }
}

extension Notification.Name {
    static let igdlAccountChanged = Notification.Name("igdl.accountChanged")
}

/// Resolve the username for a fresh session via Instagram's own
/// current_user endpoint; falls back to a generic label.
func fetchUsername(cookies: [String: String]) async -> String {
    guard let url = URL(string:
        "https://www.instagram.com/api/v1/accounts/current_user/?edit=true")
    else { return "Instagram account" }
    var req = URLRequest(url: url)
    req.setValue(igUserAgent, forHTTPHeaderField: "User-Agent")
    req.setValue(igAppId, forHTTPHeaderField: "X-IG-App-ID")
    req.setValue(cookies.map { "\($0.key)=\($0.value)" }
        .joined(separator: "; "), forHTTPHeaderField: "Cookie")
    guard let (data, _) = try? await URLSession.shared.data(for: req),
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let user = json["user"] as? [String: Any],
          let name = user["username"] as? String, !name.isEmpty
    else { return "Instagram account" }
    return name
}

/// Official Instagram login in a WKWebView. Non-persistent store
/// per attempt: the second account never collides with the
/// first, and nothing lingers after the sheet closes.
struct InstagramLoginView: UIViewRepresentable {
    var onDone: (IgAccount?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onDone: onDone) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.customUserAgent = igUserAgent
        web.load(URLRequest(url: URL(string:
            "https://www.instagram.com/accounts/login/")!))
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        private let onDone: (IgAccount?) -> Void
        private var finished = false
        init(onDone: @escaping (IgAccount?) -> Void) { self.onDone = onDone }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard !finished else { return }
            webView.configuration.websiteDataStore.httpCookieStore
                .getAllCookies { [weak self] cookies in
                    guard let self, !self.finished else { return }
                    var jar: [String: String] = [:]
                    for c in cookies where hostIs(c.domain, "instagram.com") {
                        jar[c.name] = c.value
                    }
                    guard jar["sessionid"] != nil,
                          let uid = jar["ds_user_id"], !uid.isEmpty
                    else { return }  // still on login / 2FA / checkpoint
                    self.finished = true
                    Task {
                        let name = await fetchUsername(cookies: jar)
                        await MainActor.run {
                            self.onDone(IgAccount(id: uid, username: name,
                                                  cookies: jar))
                        }
                    }
                }
        }
    }
}
