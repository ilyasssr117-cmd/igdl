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
/// has no right to, and rate limits are respected: on 401/429
/// the app may switch to the other saved account (or back to
/// anonymous) instead of hammering the limited one.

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
        didSet { UserDefaults.standard.set(autoSwitch, forKey: "igdl.autoSwitch") }
    }

    private let lock = NSLock()
    private var failureStreak = 0

    private init() {
        autoSwitch = UserDefaults.standard.bool(forKey: "igdl.autoSwitch")
        accounts = Self.keychainLoad() ?? []
        if let saved = UserDefaults.standard.string(forKey: "igdl.activeAccount"),
           accounts.contains(where: { $0.id == saved }) {
            activeId = saved
        }
    }

    var active: IgAccount? {
        accounts.first { $0.id == activeId }
    }

    /// Thread-safe snapshot for the Router.
    func activeCookies() -> [String: String] {
        lock.lock(); defer { lock.unlock() }
        return accounts.first { $0.id == activeId }?.cookies ?? [:]
    }

    func select(_ id: String?) {
        DispatchQueue.main.async {
            self.activeId = id
            self.failureStreak = 0
            UserDefaults.standard.set(id, forKey: "igdl.activeAccount")
            NotificationCenter.default.post(name: .igdlAccountChanged, object: nil)
        }
    }

    func add(_ account: IgAccount) {
        DispatchQueue.main.async {
            if let i = self.accounts.firstIndex(where: { $0.id == account.id }) {
                self.accounts[i] = account
            } else if self.accounts.count < Self.maxAccounts {
                self.accounts.append(account)
            } else {
                return
            }
            Self.keychainSave(self.accounts)
            self.select(account.id)
        }
    }

    func remove(_ id: String) {
        DispatchQueue.main.async {
            self.accounts.removeAll { $0.id == id }
            Self.keychainSave(self.accounts)
            if self.activeId == id { self.select(nil) }
        }
    }

    /// Called by Router on 401/429. With autoSwitch on and a
    /// second account saved, rotate to it (or to anonymous when
    /// the failing identity is the last account). Returns true
    /// when the identity changed, so cooldowns can be cleared.
    @discardableResult
    func noteFailure(status: Int) -> Bool {
        guard autoSwitch, status == 401 || status == 429 else { return false }
        lock.lock()
        failureStreak += 1
        let streak = failureStreak
        lock.unlock()
        guard streak >= 2 else { return false }
        let others = accounts.filter { $0.id != activeId }
        select(others.first?.id)
        return true
    }

    func noteSuccess() {
        lock.lock(); failureStreak = 0; lock.unlock()
    }

    // MARK: - Keychain

    private static let service = "com.igdl.app.accounts"

    private static func keychainSave(_ accounts: [IgAccount]) {
        guard let data = try? JSONEncoder().encode(accounts) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "accounts",
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] =
            kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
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
