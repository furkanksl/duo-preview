import WebKit

/// Keeps you signed in after quitting. WebKit saves everything else by itself, but drops cookies that have no
/// expiry date, which is what many sites sign you in with.
@MainActor
final class SessionCookies: NSObject, WKHTTPCookieStoreObserver {
    static var standardFile: URL { .applicationSupportDirectory.appending(path: "Duo Preview/session-cookies.plist") }

    private let store: WKHTTPCookieStore
    private let file: URL
    private var saving: Task<Void, Never>?

    init(store: WKWebsiteDataStore, file: URL) {
        (self.store, self.file) = (store.httpCookieStore, file)
    }

    /// Puts back last time's cookies, then keeps the file in step with every change.
    func restore() async {
        if let data = try? Data(contentsOf: file),
           let saved = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [[String: Any]] {
            for entry in saved {
                let properties = Dictionary(uniqueKeysWithValues: entry.map { (HTTPCookiePropertyKey($0.key), $0.value) })
                if let cookie = HTTPCookie(properties: properties) { await store.setCookie(cookie) }
            }
        }
        store.add(self)
    }

    func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
        saving?.cancel()
        saving = Task {
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { await save() }
        }
    }

    func save() async {
        let entries = await store.allCookies().filter(\.isSessionOnly).compactMap { cookie in
            cookie.properties.map { Dictionary(uniqueKeysWithValues: $0.map { ($0.key.rawValue, $0.value) }) }
        }.filter { PropertyListSerialization.propertyList($0, isValidFor: .binary) }
        guard let data = try? PropertyListSerialization.data(fromPropertyList: entries, format: .binary, options: 0) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}
