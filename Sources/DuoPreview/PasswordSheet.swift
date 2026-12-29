import AppKit
import WebKit

/// A card iOS slides up over Safari to do with passwords.
enum PasswordSheet: Equatable {
    /// Every sign-in, those for this site first.
    case all([Login], site: String)
    /// One made up for a new account.
    case strong(String, site: String)
    case save(Login, updates: Bool)
}

// MARK: - Drawing

extension ScreenChrome {
    /// The card on screen, or the one sliding away.
    var card: PasswordSheet? { state.sheet ?? state.leavingSheet }

    private var cardHeight: CGFloat {
        switch card {
        case .all(let logins, _): min(layout.size.height * 0.8, 92 + max(1.6, CGFloat(logins.count)) * Self.loginRow)
        case .strong: 266
        case .save(_, let updates): updates ? 266 : 320
        case nil: 0
        }
    }
    private static let loginRow: CGFloat = 54

    var cardTop: CGFloat? { card == nil ? nil : layout.size.height - cardHeight - 8 }

    /// How far the list of sign-ins can scroll.
    var cardOverflow: CGFloat {
        guard case .all(let logins, _)? = card else { return 0 }
        return max(0, 92 + CGFloat(logins.count) * Self.loginRow - cardHeight)
    }

    mutating func sheet() {
        guard let card, let top = cardTop else { return }
        let me = self, all = CGRect(origin: .zero, size: layout.size), live = state.sheet != nil
        front = items.count
        add(all, live ? .closeSheet : nil, slop: 0) { _ in
            NSColor.black.withAlphaComponent(0.28 * me.state.rise).setFill()
            all.fill()
        }
        let width = min(layout.size.width - 16, 420)
        let middle = layout.size.width < 500 ? layout.size.width / 2 : min(max(layout.page.midX, width / 2 + 8), layout.size.width - width / 2 - 8)
        let box = CGRect(x: middle - width / 2, y: top, width: width, height: cardHeight)
        let inner = box.insetBy(dx: 20, dy: 0)
        let ink: NSColor = dark ? .white : .black, grey = ink.withAlphaComponent(0.55)
        func put(_ rect: CGRect, _ action: Action? = nil, _ draw: @escaping (Bool) -> Void) {
            items.append(Item(rect: rect, action: live ? action : nil, slop: 0, rides: true, draw: draw))
        }
        func fill(_ rect: CGRect, _ radius: CGFloat, _ color: NSColor) {
            color.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        }
        // Touching the card itself does nothing, rather than closing it.
        put(box, .card) { _ in
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = .black.withAlphaComponent(0.25)
            shadow.shadowBlurRadius = 24
            shadow.set()
            fill(box, 34, me.dark ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.97, alpha: 1))
            NSGraphicsContext.restoreGraphicsState()
        }
        func heading(_ title: String, _ detail: String) {
            put(CGRect(x: inner.minX, y: top + 18, width: inner.width - 40, height: 50)) { _ in
                me.line(title, at: CGPoint(x: inner.minX, y: top + 18), width: inner.width - 40, size: 20, weight: .bold, color: ink)
                me.line(detail, at: CGPoint(x: inner.minX, y: top + 45), width: inner.width - 40, size: 14, color: grey)
            }
            let cross = CGRect(x: box.maxX - 48, y: top + 16, width: 32, height: 32)
            put(cross, .closeSheet) { pressed in
                fill(cross, 16, ink.withAlphaComponent(pressed ? 0.16 : 0.08))
                me.symbol("xmark", in: cross, size: 13, weight: .semibold, color: grey)
            }
        }
        func buttons(_ choices: [(String, Action)]) {
            for (index, (title, action)) in choices.enumerated() {
                let rect = CGRect(x: inner.minX, y: top + 150 + CGFloat(index) * 54, width: inner.width, height: 46)
                put(rect, action) { pressed in
                    let blue = NSColor(srgbRed: 0, green: 122 / 255, blue: 1, alpha: 1)
                    fill(rect, 23, index == 0 ? blue.withAlphaComponent(pressed ? 0.7 : 1) : ink.withAlphaComponent(pressed ? 0.14 : 0.07))
                    me.text(title, in: rect.insetBy(dx: 12, dy: 0), size: 17, weight: .medium, color: index == 0 ? .white : ink)
                }
            }
        }
        let field = CGRect(x: inner.minX, y: top + 78, width: inner.width, height: 58)
        switch card {
        case .strong(let password, let site):
            heading("Strong Password", "Created for \(site)")
            put(field) { _ in
                fill(field, 14, ink.withAlphaComponent(0.06))
                me.text(password, in: field.insetBy(dx: 12, dy: 0), size: 19, weight: .medium, color: ink)
            }
            buttons([("Use Strong Password", .useStrong), ("Choose My Own Password", .closeSheet)])
        case .save(let login, let updates):
            heading(updates ? "Update Password?" : "Save Password?", login.site)
            put(field) { _ in
                fill(field, 14, ink.withAlphaComponent(0.06))
                me.symbol("key.fill", in: CGRect(x: field.minX + 26, y: field.midY, width: 0, height: 0), size: 18, color: grey)
                me.line(login.username.isEmpty ? "No user name" : login.username, at: CGPoint(x: field.minX + 50, y: field.minY + 9), width: field.width - 62, size: 16, color: ink)
                me.line("••••••••", at: CGPoint(x: field.minX + 50, y: field.minY + 32), width: field.width - 62, size: 13, color: grey)
            }
            buttons([(updates ? "Update Password" : "Save Password", .savePassword), ("Not Now", .closeSheet)]
                + (updates ? [] : [("Never for This Website", .neverSave)]))
        case .all(let logins, let site):
            heading("Passwords", site)
            let window = CGRect(x: box.minX, y: top + 76, width: box.width, height: box.height - 76 - 16)
            if logins.isEmpty {
                put(window) { _ in
                    me.text("No saved passwords", in: CGRect(x: window.minX, y: window.minY + 10, width: window.width, height: 24), size: 16, color: ink)
                    me.text("Add them in Duo Preview’s Settings", in: CGRect(x: window.minX, y: window.minY + 34, width: window.width, height: 22), size: 13, color: grey)
                }
            }
            for (index, login) in logins.enumerated() {
                let row = CGRect(x: inner.minX, y: window.minY + CGFloat(index) * Self.loginRow - min(state.sheetScroll, cardOverflow), width: inner.width, height: Self.loginRow)
                let shown = row.intersection(window)
                guard !shown.isNull, shown.height > 1 else { continue }
                put(shown, .login(login)) { pressed in
                    NSGraphicsContext.saveGraphicsState()
                    window.clip()
                    if pressed { fill(row.insetBy(dx: -8, dy: 2), 14, ink.withAlphaComponent(0.08)) }
                    let badge = CGRect(x: row.minX, y: row.midY - 18, width: 36, height: 36)
                    fill(badge, 9, ink.withAlphaComponent(0.1))
                    me.text(login.site.prefix(1).uppercased(), in: badge, size: 18, weight: .semibold, color: grey)
                    me.line(login.site, at: CGPoint(x: row.minX + 48, y: row.minY + 7), width: row.width - 48, size: 16, color: ink)
                    me.line(login.username.isEmpty ? "No user name" : login.username, at: CGPoint(x: row.minX + 48, y: row.minY + 29), width: row.width - 48, size: 13, color: grey)
                    NSGraphicsContext.restoreGraphicsState()
                }
            }
        }
    }

    /// Text from a left edge, cut short with dots where it doesn't fit.
    private func line(_ string: String, at point: CGPoint, width: CGFloat, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        NSAttributedString(string: string, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color, .paragraphStyle: style])
            .draw(with: CGRect(x: point.x, y: point.y, width: width, height: size * 1.4), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}

// MARK: - Behaviour

/// What someone signed in with, until it is known whether it worked.
struct SignIn {
    let login: Login
    /// The form was for a new account or password.
    let fresh: Bool
    let time = ContinuousClock.now
}

extension Simulator {
    /// The site a form belongs to, which inside a frame isn't the page's.
    func site(_ tab: Tab, _ frame: WKFrameInfo?) -> String {
        if let origin = frame?.securityOrigin, !origin.host.isEmpty {
            return Passwords.site("\(origin.protocol)://\(origin.host)" + (origin.port == 0 ? "" : ":\(origin.port)"))
        }
        return Passwords.site(tab.address)
    }

    /// The keyboard for the focused field, with what can be filled in above it.
    func board() -> Keyboard {
        var board = Keyboard(field: current.focus)
        guard board.strip == .passwords else { return board }
        passwords.refresh()
        if !passwords.autofill {
            board.strip = .none
        } else if current.focus["fresh"] as? Bool != true {
            let logins = passwords.logins(for: site(current, current.focusFrame))
            if !logins.isEmpty { board.strip = .logins(Array(logins.prefix(2))) }
        }
        return board
    }

    /// Whether the focused field is an empty one for a new password, and the person hasn't said they'd rather choose.
    var wantsStrong: Bool {
        let focus = current.focus
        return focus["fresh"] as? Bool == true && focus["empty"] as? Bool == true && !current.choosesOwn && passwords.autofill
    }

    func offerStrong() {
        let longest = current.focus["longest"] as? Int ?? -1
        present(.strong(Passwords.strong(longest: longest > 0 ? longest : .max), site: site(current, current.focusFrame)))
    }

    func openPasswords() {
        passwords.refresh()
        let site = site(current, current.focusFrame), here = passwords.logins(for: site)
        present(.all(here + passwords.logins.filter { !here.contains($0) }, site: site))
    }

    func fill(_ login: Login) {
        closeSheet()
        let frame = current.focusFrame
        Task { _ = try? await site.callAsyncJavaScript("duoSite.signIn(name, password)", arguments: ["name": login.username, "password": login.password],
                                                       in: frame, contentWorld: SiteBridge.world) }
    }

    func useStrong() {
        guard case .strong(let password, _)? = phone.chromeState.sheet else { return }
        let frame = current.focusFrame
        current.strong = password
        Task { _ = try? await site.callAsyncJavaScript("duoSite.useStrong(password)", arguments: ["password": password], in: frame, contentWorld: SiteBridge.world) }
        // Nothing is left to type.
        closeSheet { [weak self] in self?.leaveField() }
    }

    func savePassword() {
        guard case .save(let login, _)? = phone.chromeState.sheet else { return }
        do { try passwords.save(login) } catch { show(error.localizedDescription) }
        closeSheet()
    }

    func neverSave() {
        guard case .save(let login, _)? = phone.chromeState.sheet else { return }
        do { try passwords.stopOffering(login.site) } catch { show(error.localizedDescription) }
        closeSheet()
    }

    /// Someone pressed a form's button.
    func signingIn(_ body: [String: Any], in tab: Tab, _ frame: WKFrameInfo) {
        let name = body["name"] as? String ?? "", password = body["password"] as? String ?? "", site = site(tab, frame)
        // Some sites ask for the name on one page and the password on the next.
        guard !password.isEmpty else { tab.name = (site, name); return }
        let known = passwords.logins(for: site)
        let user = !name.isEmpty ? name : tab.name?.site == site ? tab.name!.name : known.count == 1 ? known[0].username : ""
        tab.signIn = SignIn(login: Login(site: site, username: user, password: password), fresh: body["fresh"] as? Bool ?? false)
    }

    /// A page has loaded after a form was sent. If it asks for a password again, the first was probably wrong.
    func arrived(_ tab: Tab) {
        guard let signIn = tab.signIn else { return }
        if signIn.fresh { return offerToSave(tab) }
        Task {
            let asks = try? await tab.view?.callAsyncJavaScript("return duoSite.asksPassword()", contentWorld: SiteBridge.world) as? Bool
            guard tab.signIn?.time == signIn.time else { return }
            if asks == true { tab.signIn = nil } else { offerToSave(tab) }
        }
    }

    func offerToSave(_ tab: Tab) {
        guard let signIn = tab.signIn else { return }
        tab.signIn = nil
        guard tab === current, ContinuousClock.now - signIn.time < .seconds(30), !signIn.login.site.isEmpty else { return }
        var login = signIn.login
        let known = passwords.logins(for: login.site).first { $0.username == login.username }
        guard passwords.offers(login.site), known?.password != login.password else { return }
        if let known { login.site = known.site }
        // iOS keeps a password it made up without asking.
        if login.password == tab.strong {
            do { try passwords.save(login); show("Saved the password for \(login.site)") } catch { show(error.localizedDescription) }
        } else if phone.chromeState.tabs == nil, phone.chromeState.draft == nil {
            present(.save(login, updates: known != nil))
        }
    }

    /// `duo passwords`.
    func passwordsCommand(_ arguments: [String]) async throws -> Any? {
        passwords.refresh()
        if let problem = passwords.problem { throw PreviewError(problem) }
        func shown(_ login: Login) -> [String: Any] { ["site": login.site, "username": login.username, "password": login.password] }
        func found(_ site: String, _ name: String?) throws -> [Login] {
            let logins = passwords.logins.filter { $0.site == Passwords.site(site) && (name == nil || $0.username == name) }
            guard !logins.isEmpty else { throw PreviewError("There is no saved password for \(name.map { "\($0) on " } ?? "")\(site).") }
            return logins
        }
        switch (arguments.first, arguments.count) {
        case (nil, _): return passwords.logins.map(shown)
        case ("add", 3), ("add", 4):
            return shown(try passwords.save(Login(site: arguments[1], username: arguments[2], password: arguments.count == 4 ? arguments[3] : Passwords.strong())))
        case ("remove", 2), ("remove", 3): try passwords.remove(found(arguments[1], arguments.count == 3 ? arguments[2] : nil))
        case ("generate", 1): return Passwords.strong()
        case ("use", 1), ("use", 2):
            if case .strong? = phone.chromeState.sheet {
                guard arguments.count == 1 else { throw PreviewError("The phone is offering a strong password. Run duo passwords use without a name, or duo passwords dismiss.") }
                touched()
                phone.onAction(.useStrong)
            } else {
                guard current.focus["focused"] as? Bool == true, current.focus["login"] as? Bool == true else {
                    throw PreviewError("Tap a user name or password field first. This one isn't recognised as part of a sign-in form.")
                }
                let site = site(current, current.focusFrame), logins = passwords.logins(for: site)
                guard let login = arguments.count == 1 ? logins.first : logins.first(where: { $0.username == arguments[1] }) else {
                    throw PreviewError("There is no saved password for \(arguments.count == 2 ? "\(arguments[1]) on " : "")\(site). Add one with duo passwords add \(site) <name> [password].")
                }
                touched()
                phone.onAction(.login(login))
            }
            try await Task.sleep(for: .milliseconds(150))
        case ("save", 1):
            guard case .save? = phone.chromeState.sheet else { throw PreviewError("The phone isn't offering to save a password.") }
            phone.onAction(.savePassword)
            if let problem = passwords.problem { throw PreviewError(problem) }
        case ("dismiss", 1):
            guard phone.chromeState.sheet != nil else { throw PreviewError("No password card is open.") }
            phone.onAction(.closeSheet)
            try await Task.sleep(for: .milliseconds(450))
        case (let site?, 1) where !["add", "remove", "use"].contains(site):
            return passwords.logins(for: site).map(shown)
        default: throw PreviewError("Use passwords [site], add <site> <name> [password], remove <site> [name], use [name], save, dismiss or generate.")
        }
        return nil
    }

    /// For `duo state`.
    func passwordState() -> [String: Any] {
        var result: [String: Any] = [:]
        switch phone.chromeState.sheet {
        case .all: result["passwordCard"] = "list"
        case .strong(let password, _): (result["passwordCard"], result["strongPassword"]) = ("strong", password)
        case .save(let login, let updates): (result["passwordCard"], result["passwordFor"]) = (updates ? "update" : "save", login.username)
        case nil: break
        }
        if case .logins(let logins)? = phone.chromeState.keyboard?.strip { result["offeredLogins"] = logins.map(\.username) }
        return result
    }
}
