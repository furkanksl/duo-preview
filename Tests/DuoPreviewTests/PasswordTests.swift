import AppKit
import DuoIPC
import Testing
@testable import DuoPreview

@MainActor
@Suite(.serialized)
struct PasswordTests {
    @Test func theFileKeepsEverything() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "duo-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "passwords.json"), passwords = Passwords(file: file)
        #expect(!FileManager.default.fileExists(atPath: file.path), "nothing is written until there is something to keep")
        try passwords.save(Login(site: "http://LocalHost:3000/login?x=1", username: " ada ", password: "one"))
        try passwords.save(Login(site: "localhost:3000", username: "ada", password: "two"))
        try passwords.setAutofill(false)
        #expect(Passwords(file: file).logins == [Login(site: "localhost:3000", username: "ada", password: "two")])
        #expect(!Passwords(file: file).autofill)
        #expect(throws: PreviewError.self) { try passwords.save(Login(site: "", username: "a", password: "b")) }
        // A slip while editing by hand is reported, not overwritten.
        try "{ oops".write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(5)], ofItemAtPath: file.path)
        #expect(throws: PreviewError.self) { try passwords.save(Login(site: "a.com", username: "a", password: "b")) }
        #expect(try String(contentsOf: file, encoding: .utf8) == "{ oops")
        try #"{"logins": [{"site": "a.com", "username": "b", "password": "c"}]}"#.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(9)], ofItemAtPath: file.path)
        #expect(passwords.logins(for: "https://www.a.com/x").count == 1 && passwords.autofill)
    }

    @Test func sitesMatchAsOnIOS() {
        #expect(Passwords.matches("example.com", "login.example.com") && Passwords.matches("login.example.com", "example.com"))
        #expect(!Passwords.matches("example.com", "badexample.com") && !Passwords.matches("com", "example.com"))
        #expect(!Passwords.matches("localhost:3000", "localhost:5173") && Passwords.matches("localhost", "localhost:5173"))
        #expect(Passwords.site("https://www.example.com:443/a") == "example.com" && Passwords.site(":3000") == "" && Passwords.site("duo://demo") == "demo")
    }

    @Test func strongPasswordsLookLikeApples() {
        for _ in 0..<200 {
            let made = Passwords.strong()
            #expect(made.range(of: "^[A-Za-z0-9]{6}-[A-Za-z0-9]{6}-[A-Za-z0-9]{6}$", options: .regularExpression) != nil)
            for one in [made, Passwords.strong(longest: 8)] {
                #expect(one.contains(where: \.isUppercase) && one.contains(where: \.isLowercase) && one.contains(where: \.isNumber), "\(one)")
            }
        }
        #expect(Passwords.strong(longest: 8).count == 8)
    }

    /// Every card on every screen: its buttons are on the glass, apart, and nothing behind them answers.
    @Test func cardsFitEveryScreen() throws {
        let logins = (1...12).map { Login(site: "example.com", username: "person\($0)@example.com", password: "x") }
        let cards: [PasswordSheet] = [.all([], site: "a.com"), .all(logins, site: "example.com"), .strong("hupvEw-fodne1-qabjyg", site: "a.com"), .save(logins[0], updates: false), .save(logins[0], updates: true)]
        for layout in KeyboardTests.layouts {
            for card in cards {
                var state = ScreenChrome.State()
                (state.url, state.sheet, state.under) = ("http://localhost:3000", card, Keyboard(strip: .passwords))
                let chrome = ScreenChrome(layout: layout, state: state), glass = CGRect(origin: .zero, size: layout.size)
                let buttons = chrome.items[chrome.front...].filter { $0.action != nil && $0.action != .card && $0.action != .closeSheet || $0.action == .closeSheet && $0.rides }
                #expect(!buttons.isEmpty)
                for button in buttons {
                    #expect(glass.contains(button.rect), "\(layout.name) \(card)")
                    #expect(chrome.action(at: CGPoint(x: button.rect.midX, y: button.rect.midY)) == button.action)
                }
                #expect(chrome.covers(CGPoint(x: 100, y: 60)) && chrome.action(at: CGPoint(x: 100, y: 10)) == .closeSheet)
            }
        }
    }

    private func start(_ html: String) async throws -> (Simulator, Passwords) {
        _ = NSApplication.shared
        let passwords = Passwords(), simulator = try Simulator(assets: Assets.locate(), passwords: passwords)
        simulator.drive(true)
        simulator.window.orderBack(nil)
        try await simulator.waitForPage()
        _ = try await simulator.site.evaluateJavaScript("document.body.innerHTML = `\(html)`; 1")
        return (simulator, passwords)
    }
    private func duo(_ simulator: Simulator, _ words: String...) async throws {
        let reply = await simulator.handle(Request(command: words[0], arguments: Array(words.dropFirst())))
        try #require(reply.ok, "\(words): \(reply.message)")
        try await Task.sleep(for: .milliseconds(120))
    }
    private func tap(_ simulator: Simulator, _ action: ScreenChrome.Action) async throws {
        let phone = simulator.phone, item = try #require(phone.chrome.items.last { $0.action == action }, "no \(action)")
        phone.touchDown(CGPoint(x: item.rect.midX, y: item.rect.midY))
        phone.touchUp(CGPoint(x: item.rect.midX, y: item.rect.midY))
        try await Task.sleep(for: .milliseconds(250))
    }
    private func until(_ what: Comment, _ done: () async throws -> Bool) async throws {
        for _ in 0..<150 { if try await done() { return }; try await Task.sleep(for: .milliseconds(20)) }
        Issue.record(what)
    }

    @Test func signingInFromTheBar() async throws {
        let (simulator, passwords) = try await start("<form id=f><input id=u type=email autocomplete=username><input id=p type=password><button id=go>Go</button></form>")
        defer { simulator.window.close() }
        let phone = simulator.phone, ada = Login(site: "demo", username: "ada@example.com", password: "secret")
        _ = try await simulator.site.evaluateJavaScript("window.heard = []; for (const x of [u, p]) x.addEventListener('input', () => heard.push(x.id)); f.onsubmit = e => { e.preventDefault(); setTimeout(() => f.remove(), 200) }; 1")
        try await duo(simulator, "tap", "#u")
        #expect(phone.chromeState.keyboard?.strip == .passwords, "nothing saved yet")
        try passwords.save(ada)
        #expect(phone.chromeState.keyboard?.strip == .logins([ada]), "the bar keeps up")
        try passwords.save(Login(site: "other.com", username: "bob", password: "b"))

        // The list holds every one, and the keyboard returns after it.
        try await tap(simulator, .passwords)
        guard case .all(let logins, "demo")? = phone.chromeState.sheet else { Issue.record("no list"); return }
        #expect(logins.count == 2 && logins[0] == ada && phone.chromeState.keyboard == nil)
        try await until("the list settles") { phone.chromeState.rise == 1 }
        try await tap(simulator, .closeSheet)
        try await until("the keyboard comes back") { phone.chromeState.keyboard != nil && phone.chromeState.leavingSheet == nil }

        try await tap(simulator, .login(ada))
        #expect(try await simulator.site.evaluateJavaScript("[u.value, p.value, heard.join()].join(' ')") as? String == "ada@example.com secret u,p")

        // Known already, so there is nothing to save.
        try await duo(simulator, "tap", "#go")
        try await Task.sleep(for: .milliseconds(700))
        #expect(phone.chromeState.sheet == nil)
    }

    @Test func savingWhatWasTyped() async throws {
        let form = "<form id=f><input id=u name=u><input id=p type=password><button id=go>Go</button></form>"
        let (simulator, passwords) = try await start(form)
        defer { simulator.window.close() }
        let phone = simulator.phone
        func sign(_ password: String, works: Bool = true) async throws {
            _ = try await simulator.site.evaluateJavaScript("document.body.innerHTML = `\(form)`; f.onsubmit = e => { e.preventDefault(); if (\(works)) setTimeout(() => f.remove(), 100) }; 1")
            try await duo(simulator, "fill", "#u", "ada")
            try await duo(simulator, "tap", "#p")
            try await duo(simulator, "type", password)
            try await duo(simulator, "tap", "#go")
        }
        try await sign("wrong", works: false)
        try await Task.sleep(for: .milliseconds(600))
        #expect(phone.chromeState.sheet == nil, "the form is still there, so it didn't work")

        try await sign("first")
        try await until("asks to save") { phone.chromeState.sheet == .save(Login(site: "demo", username: "ada", password: "first"), updates: false) }
        try await duo(simulator, "passwords", "save")
        #expect(passwords.logins == [Login(site: "demo", username: "ada", password: "first")])

        try await sign("second")
        try await until("asks to update") { phone.chromeState.sheet == .save(Login(site: "demo", username: "ada", password: "second"), updates: true) }
        try await duo(simulator, "passwords", "dismiss")
        #expect(passwords.logins[0].password == "first")

        try passwords.remove(passwords.logins)
        try await sign("third")
        try await until("asks again") { phone.chromeState.sheet != nil }
        phone.onAction(.neverSave)
        try await sign("fourth")
        try await Task.sleep(for: .milliseconds(600))
        #expect(phone.chromeState.sheet == nil && passwords.logins.isEmpty)
    }

    @Test func strongPasswordsForNewAccounts() async throws {
        let (simulator, passwords) = try await start("<form id=f><input id=u type=email><input id=p type=password><input id=q type=password><button id=go>Go</button></form>")
        defer { simulator.window.close() }
        let phone = simulator.phone
        _ = try await simulator.site.evaluateJavaScript("f.onsubmit = e => { e.preventDefault(); f.remove() }; 1")
        try await duo(simulator, "fill", "#u", "new@example.com")
        try await duo(simulator, "tap", "#p")
        guard case .strong(let made, "demo")? = phone.chromeState.sheet else { Issue.record("not offered"); return }
        #expect(phone.chromeState.keyboard == nil)
        try await until("the card settles") { phone.chromeState.rise == 1 }

        // Preferring your own brings the keyboard, and it doesn't ask again on this page.
        try await tap(simulator, .closeSheet)
        try await until("the keyboard follows") { phone.chromeState.keyboard?.kind == .password && phone.chromeState.rise == 1 }
        try await duo(simulator, "dismiss-keyboard")
        try await duo(simulator, "tap", "#q")
        #expect(phone.chromeState.sheet == nil)

        simulator.current.choosesOwn = false
        try await duo(simulator, "dismiss-keyboard")
        try await duo(simulator, "tap", "#p")
        guard case .strong(let next, _)? = phone.chromeState.sheet else { Issue.record("not offered again"); return }
        #expect(next != made)
        try await duo(simulator, "passwords", "use")
        #expect(try await simulator.site.evaluateJavaScript("p.value + ' ' + q.value") as? String == "\(next) \(next)")
        try await until("the card goes") { phone.chromeState.leavingSheet == nil && phone.chromeState.keyboard == nil }
        try await duo(simulator, "tap", "#go")
        try await until("kept without asking") { passwords.logins == [Login(site: "demo", username: "new@example.com", password: next)] }
        #expect(phone.chromeState.sheet == nil)
    }

    @Test func agentsManagePasswords() async throws {
        let (simulator, passwords) = try await start("<input id=note>")
        defer { simulator.window.close() }
        try await duo(simulator, "passwords", "add", "localhost:3000", "ada", "secret")
        try await duo(simulator, "passwords", "add", "localhost:3000", "bob")
        #expect(passwords.logins.count == 2 && passwords.logins[1].password.count == 20)
        let listed = await simulator.handle(Request(command: "passwords", arguments: ["localhost:3000"]))
        #expect(listed.message.contains("secret"))
        try await duo(simulator, "passwords", "remove", "localhost:3000", "bob")
        #expect(passwords.logins.count == 1)
        try await duo(simulator, "tap", "#note")
        #expect(await !simulator.handle(Request(command: "passwords", arguments: ["use"])).ok, "not a sign-in form")
    }
}
