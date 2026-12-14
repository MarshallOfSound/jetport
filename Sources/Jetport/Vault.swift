import Foundation
import Security

/// Where Jetport keeps the things that prove who you are: the session token a JetKVM hands back after
/// its password is accepted, and the JetKVM Cloud session. They live in memory while the app runs and
/// in the login Keychain between runs — never in a cookie file on disk. Passwords are not stored at all.
enum Vault {
    private static let service = "app.jetport.mac"
    private static let account = "sessions"
    /// Cookies worth keeping. Anything else (bot-protection cookies and the like) dies with the process.
    private static let kept: Set<String> = ["authToken", "session", "session.sig"]
    private static let lock = NSLock()
    /// `-previewEmpty YES` shows the first-run screen; in that mode the Keychain is neither read nor written.
    private static let preview = UserDefaults.standard.bool(forKey: "previewEmpty")
    nonisolated(unsafe) private static var lastSaved: Data?

    /// The cookie jar every request in the app uses. In-memory only.
    static let cookies: HTTPCookieStorage = {
        let jar = URLSessionConfiguration.ephemeral.httpCookieStorage ?? HTTPCookieStorage.shared
        jar.cookieAcceptPolicy = .always
        var migrated = false
        if jar !== HTTPCookieStorage.shared, !preview {
            // Earlier builds used the on-disk cookie file. Move what matters across, then empty it.
            let old = HTTPCookieStorage.shared
            for cookie in old.cookies ?? [] {
                if kept.contains(cookie.name) { jar.setCookie(cookie); migrated = true }
                old.deleteCookie(cookie)
            }
        }
        if !migrated, let data = read(), let list = try? JSONDecoder().decode([Stored].self, from: data) {
            lastSaved = data
            for item in list { if let cookie = item.cookie { jar.setCookie(cookie) } }
        }
        return jar
    }()

    /// Writes the current sessions to the Keychain. Call after signing in, signing out or forgetting a login.
    static func save() {
        if preview { return }
        let now = Date()
        let list = (cookies.cookies ?? [])
            .filter { kept.contains($0.name) && ($0.expiresDate ?? .distantFuture) > now }
            .map(Stored.init)
            .sorted { ($0.domain, $0.name) < ($1.domain, $1.name) }
        guard let data = try? JSONEncoder().encode(list) else { return }
        lock.lock(); defer { lock.unlock() }
        if data == lastSaved { return }
        lastSaved = data

        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
        if list.isEmpty {
            SecItemDelete(query as CFDictionary)
            return
        }
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData] = data
            item[kSecAttrLabel] = "Jetport sessions"
            item[kSecAttrDescription] = "JetKVM device and cloud sign-ins"
            SecItemAdd(item as CFDictionary, nil)
        }
    }

    private static func read() -> Data? {
        if preview { return nil }
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account,
                                      kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]
        var out: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess ? out as? Data : nil
    }

    private struct Stored: Codable {
        var name, value, domain, path: String
        var expires: Date?
        var secure, httpOnly: Bool

        init(_ c: HTTPCookie) {
            name = c.name; value = c.value; domain = c.domain; path = c.path
            expires = c.expiresDate; secure = c.isSecure; httpOnly = c.isHTTPOnly
        }

        var cookie: HTTPCookie? {
            if let expires, expires < Date() { return nil }
            var p: [HTTPCookiePropertyKey: Any] = [.name: name, .value: value, .domain: domain, .path: path]
            if let expires { p[.expires] = expires }
            if secure { p[.secure] = "TRUE" }
            if httpOnly { p[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
            return HTTPCookie(properties: p)
        }
    }
}
