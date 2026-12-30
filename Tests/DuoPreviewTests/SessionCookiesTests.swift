import Foundation
import Testing
import WebKit
@testable import DuoPreview

@MainActor
@Test func sessionCookiesOutliveTheApp() async throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "cookies-\(UUID().uuidString)/session.plist")
    defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    func cookie(_ header: String) throws -> HTTPCookie {
        try #require(HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": header], for: URL(string: "http://localhost:3000/")!).first)
    }
    let first = WKWebsiteDataStore.nonPersistent(), before = SessionCookies(store: first, file: file)
    await before.restore()
    await first.httpCookieStore.setCookie(try cookie("login=abc; Path=/; HttpOnly; SameSite=Lax"))
    await first.httpCookieStore.setCookie(try cookie("kept=1; Path=/; Max-Age=3600"))
    await before.save()

    let second = WKWebsiteDataStore.nonPersistent(), after = SessionCookies(store: second, file: file)
    await after.restore()
    let found = await second.httpCookieStore.allCookies()
    #expect(found.map(\.name) == ["login"], "WebKit saves the others itself")
    let login = try #require(found.first)
    #expect(login.value == "abc" && login.isHTTPOnly && login.isSessionOnly && login.domain == "localhost" && login.sameSitePolicy == .sameSiteLax)

    // Signing out has to last too.
    await second.httpCookieStore.deleteCookie(login)
    await after.save()
    let third = WKWebsiteDataStore.nonPersistent()
    await SessionCookies(store: third, file: file).restore()
    #expect(await third.httpCookieStore.allCookies().isEmpty)
}
