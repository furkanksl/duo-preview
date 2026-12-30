import AppKit

/// The iOS keyboard, as Safari shows it on each display.
///
/// Every position was read from Safari on Apple's own iPhone Duo (iOS 27.1) and iPhone 13 (iOS 27.0) simulators.
struct Keyboard: Equatable {
    /// What the field asks for with its `type` and `inputmode`.
    enum Kind { case text, email, url, webSearch, password, number, phone, numeric, decimal }
    enum Plane: Hashable { case letters, numbers, symbols, pad, padSymbols, emoji }
    enum Shift { case off, on, locked }
    /// The key at the lower right, chosen by `enterkeyhint` or the form around the field.
    enum Return { case plain, go, search, send, done, next }
    /// The strip above the keys.
    enum Strip: Equatable { case none, passwords, logins([Login]), words([String]) }

    var kind = Kind.text
    var plane = Plane.letters
    var shift = Shift.off
    var returnKey = Return.plain
    var strip = Strip.none
    var emoji = 0
    /// It is typing Safari's address, which sits on it in place of the arrows and tick.
    var address = false
    var hasPrevious = false
    var hasNext = false

    /// What the pad's lower left key does is up to the field too.
    static func firstPlane(_ kind: Kind) -> Plane {
        switch kind {
        case .phone, .numeric, .decimal: .pad
        case .number: .numbers
        default: .letters
        }
    }

    /// How iOS moves the keyboard: a spring of mass 1, stiffness 555.0265 and damping 47.118, both ways.
    static let rate = 23.559, duration = 0.3833
    static func travel(after time: TimeInterval) -> CGFloat {
        time >= duration ? 1 : 1 - (1 + rate * max(0, time)) * exp(-rate * max(0, time))
    }

    static let emojis: [(symbol: String, all: [String])] = [
        ("clock", "😂❤️😍😒👌☺️😊😘😭😩💕😔😏😁😳👍✌️😉😌💁🙈😎🎶👀😑😴🙌🔥✨🎉".map(String.init)),
        ("face.smiling", "😀😃😄😁😆😅🤣😂🙂🙃😉😊😇🥰😍🤩😘😗😚😋😛😜🤪😝🤑🤗🤭🤫🤔🤐🤨😐😑😶😏😒🙄😬😌😔".map(String.init)),
        ("pawprint", "🐶🐱🐭🐹🐰🦊🐻🐼🐨🐯🦁🐮🐷🐸🐵🐔🐧🐦🐤🦆🦅🦉🦇🐺🐗🐴🦄🐝🐛🦋🐌🐞🌵🌲🌳🌴🌱🌿🍀🌸".map(String.init)),
        ("fork.knife", "🍏🍎🍐🍊🍋🍌🍉🍇🍓🫐🍒🍑🥭🍍🥥🥝🍅🥑🥦🥬🌶🌽🥕🥐🍞🧀🥚🍳🥞🥓🍔🍟🍕🌮🌯🥗🍝🍣🍦🍰".map(String.init)),
        ("soccerball", "⚽️🏀🏈⚾️🎾🏐🏉🎱🏓🏸🏒🏑🥍🏏⛳️🏹🎣🥊🥋🛹⛸🎿🏂🏋️🤸🏄🏊🚴🏆🥇🥈🥉🎯🎮🎲🧩🎨🎤🎧🎸".map(String.init)),
        ("car", "🚗🚕🚙🚌🏎🚓🚑🚒🚐🚚🚜🛴🚲🛵🏍✈️🚀🚁⛵️🚤🚢🚂🚆🚇🗺🗽🗼🏰🏯🎡🎢🏖🏝🌋⛰🏕🏠🏢🏥🌉".map(String.init)),
        ("lightbulb", "⌚️📱💻⌨️🖥🖨🖱📷📹🎥📞☎️📺📻⏰⏳🔋🔌💡🔦🕯💸💵💳💎🔧🔨🔩🧲🔑🚪🛏🛋🚽🚿🧸🎁🎈📦✏️".map(String.init)),
        ("number", "❤️🧡💛💚💙💜🖤🤍💔❣️💕💞💓💗💖💘💝💯💢💥💫💦💤✅❌❓❗️⚠️♻️🔴🟠🟡🟢🔵🟣⚫️⚪️➕➖➗".map(String.init)),
        ("flag", "🏁🚩🏴🏳️🏳️‍🌈🇹🇷🇺🇸🇬🇧🇩🇪🇫🇷🇪🇸🇮🇹🇵🇹🇳🇱🇧🇪🇨🇭🇦🇹🇸🇪🇳🇴🇩🇰🇫🇮🇵🇱🇬🇷🇺🇦🇯🇵🇰🇷🇨🇳🇮🇳🇦🇺🇳🇿🇨🇦🇧🇷🇦🇷🇲🇽🇿🇦🇪🇬🇲🇦🇸🇦🇦🇪🇪🇺".map(String.init)),
    ]
}

/// Where the keys go on one display. Keys touch one another; the caps drawn in them leave the gaps.
struct KeyGrid {
    let size: CGSize
    /// The widest row is ten keys of this width.
    let pitch: CGFloat
    let row: CGFloat
    /// Above the first row, of letters and of the number pad.
    let top: CGFloat
    let padTop: CGFloat
    let padCell: CGFloat
    /// Between caps.
    let gap: CGSize
    /// Safari's bar with the arrows and tick, when nothing is suggested below it.
    let bar: CGRect
    let padBar: CGFloat
    /// How much a strip of suggestions adds, and how far the panel starts below the bar.
    let strip: CGFloat
    let under: CGFloat
    /// The bottom row, in key widths. Phones with a home indicator's worth of room put emoji and dictation below it.
    let end: CGFloat
    let small: CGFloat
    let below: Bool

    var left: CGFloat { (size.width - pitch * 10) / 2 }
    var padLeft: CGFloat { (size.width - padCell * 3) / 2 }

    init(_ size: CGSize) {
        self.size = size
        switch size.width {
        case ..<400: // iPhone 13, upright
            (pitch, row, top, padTop, padCell) = (38.33, 54, 567, 566, 128.4)
            (gap, bar, padBar, strip, under) = (CGSize(width: 6.2, height: 11), CGRect(x: 16, y: 485, width: 358, height: 48), 484, 27, 58)
            (end, small, below) = (2.5, 1.25, true)
        case ..<500: // Duo's cover, upright
            (pitch, row, top, padTop, padCell) = (45.93, 56, 425, 421, 153.3)
            (gap, bar, padBar, strip, under) = (CGSize(width: 6.3, height: 11), CGRect(x: 20, y: 355, width: 343, height: 48), 351, 39, 58)
            (end, small, below) = (1.5, 1, false)
        case ..<672: // Duo open, upright
            (pitch, row, top, padTop, padCell) = (64.2, 59.8, 652, 645, 213.3)
            (gap, bar, padBar, strip, under) = (CGSize(width: 9.6, height: 12), CGRect(x: 20, y: 582, width: 629, height: 48), 575, 39, 58)
            (end, small, below) = (1.4, 0.93, false)
        case ..<700: // Duo's cover, sideways
            (pitch, row, top, padTop, padCell) = (52.5, 42.2, 285, 296, 77)
            (gap, bar, padBar, strip, under) = (CGSize(width: 6.8, height: 8.8), CGRect(x: 20, y: 215, width: 555, height: 48), 226, 37, 58)
            (end, small, below) = (1.5, 1, false)
        case ..<900: // iPhone 13, sideways
            (pitch, row, top, padTop, padCell) = (69.2, 40, 215, 227, 133.3)
            (gap, bar, padBar, strip, under) = (CGSize(width: 5.6, height: 8), CGRect(x: 62, y: 156, width: 720, height: 44), 165, 44, 54)
            (end, small, below) = (2, 1, true)
        default: // Duo open, sideways
            (pitch, row, top, padTop, padCell) = (79.1, 51.8, 454, 461, 168)
            (gap, bar, padBar, strip, under) = (CGSize(width: 10, height: 12), CGRect(x: 20, y: 384, width: 828, height: 48), 391, 37, 58)
            (end, small, below) = (1.4, 0.93, false)
        }
    }

    /// Emoji need room for a search field, except where there is none.
    var tall: Bool { size.height > 500 }

    func bar(_ board: Keyboard) -> CGRect {
        var rect = bar
        switch board.plane {
        case .pad, .padSymbols: rect.origin.y = padBar
        case .emoji where tall: rect.origin.y -= 88
        default: if board.strip != .none { rect.origin.y -= strip }
        }
        return rect
    }
}

// MARK: - Drawing

extension ScreenChrome {
    /// The keyboard on screen, which outlives its field while it slides away.
    var board: Keyboard? { state.keyboard ?? state.leaving ?? state.under }
    var grid: KeyGrid { KeyGrid(layout.size) }

    private var barTop: CGFloat? {
        guard let board else { return nil }
        return !board.address ? grid.bar(board).minY : layout.topBar == nil ? grid.bar(board).minY - 8 : grid.bar(board).minY + grid.under
    }

    /// The site's name, floating above the bar where Safari's own controls are out of sight.
    private var pill: CGRect? {
        guard let board, !board.address, layout.topBar == nil, layout.display != .main || layout.status != nil else { return nil }
        let bar = grid.bar(board), height: CGFloat = layout.display == .main ? 33 : 35
        let width = min(bar.width, max(80, CGFloat(Self.shortAddress(state.url).count) * 6.4 + 34))
        return CGRect(x: layout.page.midX - width / 2, y: bar.minY - 9.5 - height, width: width, height: height)
    }

    /// Where Safari tells the page it stops being visible, which is a little above everything that floats over it.
    var visibleBottom: CGFloat? {
        guard let top = keyboardTop, let board, !board.address else { return keyboardTop }
        return min(top, pill.map { $0.minY - 1 } ?? grid.bar(board).minY - 10)
    }

    /// Where the keyboard starts, with the bar on top of it.
    var keyboardTop: CGFloat? {
        // A strong password is offered in place of the keyboard, so the field has to clear the card.
        if case .strong? = state.sheet { return min(cardTop!, barTop ?? .infinity) }
        return state.keyboard == nil && state.under == nil ? nil : barTop
    }

    /// How far below its resting place the keyboard is.
    var sunk: CGFloat { (cardTop ?? barTop).map { (1 - state.rise) * (layout.size.height - $0 + 20) } ?? 0 }

    var keyInk: NSColor { dark ? .white : .black }
    private var panelColor: NSColor { dark ? NSColor(white: 0.13, alpha: 1) : NSColor(srgbRed: 226 / 255, green: 227 / 255, blue: 232 / 255, alpha: 1) }

    mutating func keyboard() {
        guard let board else { return }
        let me = self, grid = grid, bar = grid.bar(board), first = items.count
        let panel = CGRect(x: 0, y: bar.minY + grid.under, width: layout.size.width, height: layout.size.height - bar.minY)
        let color = panelColor
        let backdrop = Item(rect: panel, action: nil, rides: true) { _ in
            let path = NSBezierPath(roundedRect: panel, xRadius: 30, yRadius: 30)
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = .black.withAlphaComponent(0.1)
            shadow.shadowBlurRadius = 14
            shadow.set()
            color.setFill()
            path.fill()
            NSGraphicsContext.restoreGraphicsState()
            path.lineWidth = 0.5
            NSColor.black.withAlphaComponent(0.12).setStroke()
            path.stroke()
        }
        // The field an address is typed in goes over the panel.
        items.insert(backdrop, at: board.address && layout.topBar == nil ? items.firstIndex { $0.action == .address } ?? items.count : items.count)
        if !board.address { fieldBar(bar, board) }

        switch board.plane {
        case .pad, .padSymbols: pad(board, grid)
        case .emoji: emoji(board, grid, top: panel.minY)
        default:
            strip(board, grid, top: panel.minY)
            letters(board, grid)
        }
        if grid.below { belowKeys(board, grid) }
        if grid.size.width > 900, board.plane != .emoji {
            let y = panel.minY + 28
            ride(CGRect(x: 19.5, y: y - 12, width: 46, height: 24)) { _ in
                me.symbol("ellipsis", in: CGRect(x: 42.5, y: y, width: 0, height: 0), size: 19, color: me.keyInk.withAlphaComponent(0.35))
            }
        }
        bubble(board, grid)
        // Behind a card it stays put and only waits.
        if card != nil { for index in first..<items.count { items[index] = Item(rect: items[index].rect, action: nil, draw: items[index].draw) } }
    }

    private mutating func ride(_ rect: CGRect, _ action: Action? = nil, slop: CGFloat = 0, _ draw: @escaping (Bool) -> Void) {
        // A keyboard on its way out no longer answers.
        items.append(Item(rect: rect, action: state.keyboard == nil ? nil : action, slop: slop, rides: true, draw: draw))
    }

    /// Safari's bar above the keys, with its address floating over it on a phone that keeps it at the bottom.
    private mutating func fieldBar(_ bar: CGRect, _ board: Keyboard) {
        let me = self
        ride(bar) { _ in me.glass(bar, radius: bar.height / 2) }
        for (x, name, action, enabled) in [(bar.minX + 25, "chevron.up", Action.previousField, board.hasPrevious),
                                           (bar.minX + 79, "chevron.down", .nextField, board.hasNext)] {
            let rect = CGRect(x: x - 24, y: bar.minY, width: 48, height: bar.height)
            ride(rect, enabled ? action : nil) { pressed in
                me.symbol(name, in: rect, size: 21, color: !enabled ? NSColor(white: me.dark ? 0.45 : 0.69, alpha: 1) : me.ink.withAlphaComponent(pressed ? 0.4 : 1))
            }
        }
        let done = CGRect(x: bar.maxX - 52, y: bar.minY, width: 52, height: bar.height)
        ride(done, .dismiss) { pressed in me.symbol("checkmark", in: done, size: 23, color: me.ink.withAlphaComponent(pressed ? 0.4 : 1)) }

        guard let pill, state.keyboard != nil, state.rise > 0.97 else { return }
        let label = Self.shortAddress(state.url), alpha = (state.rise - 0.97) / 0.03
        add(pill) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return }
            context.saveGState()
            context.setAlpha(alpha)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            me.glass(pill, radius: pill.height / 2)
            me.text(label, in: pill.insetBy(dx: 12, dy: 0), size: 12, weight: .medium)
            context.endTransparencyLayer()
            context.restoreGState()
        }
    }

    // MARK: Suggestions

    private mutating func strip(_ board: Keyboard, _ grid: KeyGrid, top: CGFloat) {
        let me = self
        let across = grid.size.height < 500 || grid.size.width > 900
            ? CGRect(x: 75, y: top, width: grid.size.width - 150, height: 44) : CGRect(x: 0, y: top, width: grid.size.width, height: 44)
        let grey = keyInk.withAlphaComponent(0.7)
        func divider(_ x: CGFloat) {
            ride(CGRect(x: x, y: top + 13, width: 1, height: 24)) { _ in
                me.keyInk.withAlphaComponent(0.08).setFill()
                CGRect(x: x - 0.5, y: top + 13, width: 1, height: 24).fill()
            }
        }
        switch board.strip {
        case .none: break
        case .passwords:
            divider(across.minX + 30)
            divider(across.maxX - 30)
            ride(across, .passwords) { pressed in
                let grey = grey.withAlphaComponent(pressed ? 0.35 : 0.7)
                me.symbol("key.fill", in: CGRect(x: across.midX - 44, y: top + 25, width: 0, height: 0), size: 17, color: grey)
                me.text("Passwords", in: CGRect(x: across.midX - 32, y: top + 13, width: 88, height: 24), size: 17, color: grey)
            }
        case .logins(let logins):
            let more = CGRect(x: across.maxX - 56, y: top, width: 56, height: 44)
            let width = (across.width - more.width) / CGFloat(logins.count)
            for (index, login) in logins.enumerated() {
                let rect = CGRect(x: across.minX + CGFloat(index) * width, y: top, width: width, height: 44)
                if index > 0 { divider(rect.minX) }
                ride(rect, .login(login)) { pressed in
                    if pressed {
                        me.keyInk.withAlphaComponent(0.07).setFill()
                        NSBezierPath(roundedRect: rect.insetBy(dx: 4, dy: 4), xRadius: 16, yRadius: 16).fill()
                    }
                    me.text(login.username.isEmpty ? "Password" : login.username, in: CGRect(x: rect.minX + 10, y: top + 8, width: width - 20, height: 20), size: 15, color: me.keyInk)
                    me.text("for \(login.site)", in: CGRect(x: rect.minX + 10, y: top + 25, width: width - 20, height: 16), size: 11.5, color: grey)
                }
            }
            divider(more.minX)
            ride(more, .passwords) { pressed in
                me.symbol("key.fill", in: CGRect(x: more.midX, y: top + 25, width: 0, height: 0), size: 17, color: me.keyInk.withAlphaComponent(pressed ? 0.35 : 0.7))
            }
        case .words(let words):
            let width = across.width / 3
            for (index, word) in words.prefix(3).enumerated() {
                let rect = CGRect(x: across.minX + CGFloat(index) * width, y: top, width: width, height: 44)
                if index > 0 { divider(rect.minX) }
                // The first is what you typed, in quotes: choosing it keeps it.
                ride(rect, .suggestion(word.trimmingCharacters(in: ["“", "”"]))) { pressed in
                    if pressed {
                        me.keyInk.withAlphaComponent(0.07).setFill()
                        NSBezierPath(roundedRect: rect.insetBy(dx: 4, dy: 6), xRadius: 16, yRadius: 16).fill()
                    }
                    me.text(word, in: CGRect(x: rect.minX + 6, y: top + 13, width: width - 12, height: 24), size: 17, color: grey)
                }
            }
        }
    }

    // MARK: Keys

    private enum Face { case label(String, CGFloat), symbol(String, CGFloat), smile(CGFloat), digit(String, String), none }

    private func cap(_ cell: CGRect, _ grid: KeyGrid) -> CGRect {
        // The number pad's rows sit a little closer.
        let pad = board?.plane == .pad || board?.plane == .padSymbols
        return CGRect(x: cell.minX + grid.gap.width / 2, y: cell.minY + 1, width: cell.width - grid.gap.width, height: cell.height - (pad ? 7 : grid.gap.height))
    }

    private func fill(_ rect: CGRect, _ color: NSColor) {
        color.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 9, yRadius: 9).fill()
    }

    private func draw(_ face: Face, in rect: CGRect, _ color: NSColor) {
        switch face {
        case .none: break
        case .label(let string, let size):
            // Small letters sit a little higher than capitals.
            let small = string.count == 1 && string != string.uppercased()
            text(string, in: small ? rect.offsetBy(dx: 0, dy: -1.7) : rect, size: size, color: color)
        case .smile(let size): smile(in: rect, size: size, color: color)
        case .symbol(let name, let size): symbol(name, in: rect, size: size, color: color)
        case .digit(let digit, let letters):
            let short = rect.height < 36
            text(digit, in: CGRect(x: rect.minX, y: rect.minY + (letters.isEmpty ? 0 : short ? -4 : -6), width: rect.width, height: rect.height),
                 size: short ? 20 : 23, color: color)
            let style: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: short ? 8 : 9.5, weight: .medium), .kern: 2, .foregroundColor: color]
            let line = NSAttributedString(string: letters, attributes: style), size = line.size()
            line.draw(at: CGPoint(x: rect.midX - (size.width - 2) / 2, y: rect.maxY - size.height - (short ? 1 : 4)))
        }
    }

    /// The emoji key's grin.
    private func smile(in rect: CGRect, size: CGFloat, color: NSColor) {
        let r = size / 2 - 1, c = CGPoint(x: rect.midX, y: rect.midY)
        color.set()
        let face = NSBezierPath(ovalIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
        face.lineWidth = size * 0.075
        face.stroke()
        for side in [-1.0, 1] {
            NSBezierPath(ovalIn: CGRect(x: c.x + side * r * 0.36 - r * 0.12, y: c.y - r * 0.46, width: r * 0.24, height: r * 0.36)).fill()
        }
        let mouth = NSBezierPath()
        mouth.move(to: CGPoint(x: c.x - r * 0.6, y: c.y + r * 0.12))
        mouth.line(to: CGPoint(x: c.x + r * 0.6, y: c.y + r * 0.12))
        mouth.curve(to: CGPoint(x: c.x - r * 0.6, y: c.y + r * 0.12), controlPoint1: CGPoint(x: c.x + r * 0.5, y: c.y + r * 0.9), controlPoint2: CGPoint(x: c.x - r * 0.5, y: c.y + r * 0.9))
        mouth.lineWidth = size * 0.065
        mouth.lineJoinStyle = .round
        mouth.stroke()
    }

    /// One key. `bare` ones have no cap, like those around the zero.
    private mutating func key(_ cell: CGRect, _ action: Action?, _ face: Face, bare: Bool = false, blue: Bool = false, enabled: Bool = true) {
        let me = self, rect = cap(cell, grid), bubbles = bubbleText != nil
        ride(cell, enabled ? action : nil) { pressed in
            let rest: NSColor = blue ? NSColor(srgbRed: 0, green: 122 / 255, blue: 1, alpha: 1) : me.dark ? NSColor(white: 0.32, alpha: 1) : .white
            if pressed, bubbles {
                me.fill(rect, me.keyInk.withAlphaComponent(0.05))
            } else if !bare {
                me.fill(rect, pressed ? rest.blended(withFraction: 0.22, of: me.dark ? .white : NSColor(white: 0.45, alpha: 1)) ?? rest : rest)
            }
            me.draw(face, in: rect, (blue ? .white : me.keyInk).withAlphaComponent(!enabled ? 0.35 : bare && pressed ? 0.4 : 1))
        }
    }

    private mutating func letters(_ board: Keyboard, _ grid: KeyGrid) {
        let p = grid.pitch, left = grid.left
        func cell(_ row: Int, _ from: CGFloat, _ width: CGFloat) -> CGRect {
            CGRect(x: left + from * p, y: grid.top + CGFloat(row) * grid.row, width: width * p, height: grid.row)
        }
        let rows: [String] = switch board.plane {
        case .numbers: ["1234567890", "-/:;()$&@\"", ".,?!'"]
        case .symbols: ["[]{}#%^*+=", "_\\|~<>€£¥•", ".,?!'"]
        default: ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
        }
        let short = grid.row < 50
        for (r, line) in rows.enumerated() {
            let width: CGFloat = r == 2 && line.count == 5 ? 1.4 : 1
            let start = (10 - CGFloat(line.count) * width) / 2
            for (c, character) in line.enumerated() {
                let shown = board.shift == .off ? String(character) : character.uppercased()
                let lower = shown != shown.uppercased()
                key(cell(r, start + CGFloat(c) * width, width), .key(shown), .label(shown, (short ? 21 : 24) + (lower ? 1.5 : 0)))
            }
        }
        switch board.plane {
        case .numbers: key(cell(2, 0, 1.3), .plane(.symbols), .label("#+=", 13))
        case .symbols: key(cell(2, 0, 1.3), .plane(.numbers), .label("123", 15))
        default:
            key(cell(2, 0, 1.3), .shift, .symbol(board.shift == .locked ? "capslock.fill" : board.shift == .on ? "shift.fill" : "shift", 20))
        }
        key(cell(2, 8.7, 1.3), .delete, .symbol("delete.left", 20))

        // The bottom row: fixed keys at both ends, and whatever is between them shares the rest.
        let kind = board.kind, abc = board.plane != .letters
        var ends = (left: grid.end, right: grid.end)
        var before: [(Action?, Face)] = [], after: [(Action?, Face)] = [], middle: [String] = [" "]
        if !grid.below {
            if kind == .password { ends = (2, 2) }
            if kind == .number { ends.left = 2 }
            if kind == .url, abc { ends.right = 2 }
            if kind != .password, kind != .number { before = [(.plane(.emoji), .smile(21))] }
        }
        if !abc {
            switch kind {
            case .email: after = [(.key("@"), .label("@", 21)), (.key("."), .label(".", 24))]
            case .url: middle = [".", "/", ".com"]
            case .webSearch: after = [(.key("."), .label(".", 24))]
            default: break
            }
        }
        let speaks = kind != .password && !(kind == .url) && !(kind == .email && !abc)
        if !grid.below, speaks { after.append((nil, .symbol("mic", 21))) }

        key(cell(3, 0, ends.left), .plane(abc ? .letters : .numbers), .label(abc ? "ABC" : "123", 15.5))
        var x = ends.left
        for (action, face) in before { key(cell(3, x, grid.small), action, face); x += grid.small }
        let room = 10 - ends.right - CGFloat(after.count) * grid.small - x
        for text in middle {
            let width = room / CGFloat(middle.count)
            key(cell(3, x, width), .key(text), text == " " ? .none : .label(text, text.count > 1 ? 18 : 28))
            x += width
        }
        for (action, face) in after { key(cell(3, x, grid.small), action, face); x += grid.small }
        returnKey(cell(3, x, ends.right), board.returnKey)
    }

    private mutating func returnKey(_ cell: CGRect, _ kind: Keyboard.Return) {
        let face: String = switch kind {
        case .plain: "return.left"
        case .go: "arrow.right"
        case .search: "magnifyingglass"
        case .send: "arrow.up"
        case .done: "checkmark"
        case .next: "chevron.right"
        }
        key(cell, .enter, .symbol(face, 20), blue: kind != .plain && kind != .next)
    }

    private mutating func pad(_ board: Keyboard, _ grid: KeyGrid) {
        func cell(_ index: Int) -> CGRect {
            CGRect(x: grid.padLeft + CGFloat(index % 3) * grid.padCell, y: grid.padTop + CGFloat(index / 3) * grid.row, width: grid.padCell, height: grid.row)
        }
        let names = ["", "ABC", "DEF", "GHI", "JKL", "MNO", "PQRS", "TUV", "WXYZ"], short = grid.row < 50
        let symbols = board.plane == .padSymbols
        for index in 0..<9 {
            let digit = String(index + 1)
            if symbols, let (name, sent) = [3: ("pause", ","), 5: ("wait", ";"), 6: ("*", "*"), 8: ("#", "#")][index] {
                key(cell(index), .key(sent), .label(name, name.count > 1 ? 16 : 25))
            } else {
                key(cell(index), .key(digit), .digit(digit, names[index]), enabled: !symbols)
            }
        }
        if board.kind == .phone {
            key(cell(9), .plane(symbols ? .pad : .padSymbols), .label(symbols ? "123" : "+ * #", short ? 17 : 20), bare: true)
        } else if board.kind == .decimal {
            key(cell(9), .key("."), .label(".", 28), bare: true)
        }
        key(cell(10), .key(symbols ? "+" : "0"), symbols ? .label("+", 25) : .digit("0", ""))
        key(cell(11), .delete, .symbol("delete.left", 21), bare: true)
    }

    /// The row under the keys of a phone with room for it.
    private mutating func belowKeys(_ board: Keyboard, _ grid: KeyGrid) {
        let me = self, upright = grid.size.height > 500
        let y = upright ? grid.size.height - 42 : grid.size.height - 31, inset: CGFloat = 42.5
        func item(_ x: CGFloat, _ action: Action?, _ draw: @escaping (CGRect, NSColor) -> Void) {
            let rect = CGRect(x: x - 26, y: y - 18, width: 52, height: 36)
            ride(rect, action) { pressed in draw(rect, me.keyInk.withAlphaComponent(pressed ? 0.4 : 0.9)) }
        }
        let pad = board.plane == .pad || board.plane == .padSymbols
        if board.plane == .emoji {
            item(inset, .plane(.letters)) { rect, color in me.text("ABC", in: rect, size: 16, color: color) }
        } else if !pad, board.kind != .password {
            item(inset, .plane(.emoji)) { rect, color in me.smile(in: rect, size: 26, color: color) }
        }
        if !pad, board.kind != .password, board.kind != .url {
            item(grid.size.width - inset, nil) { rect, color in me.symbol("mic", in: rect, size: 26, color: color) }
        }
    }

    // MARK: Emoji

    private mutating func emoji(_ board: Keyboard, _ grid: KeyGrid, top: CGFloat) {
        let me = self
        let sides = grid.tall ? CGFloat(9) : 75
        let area = CGRect(x: sides, y: top, width: grid.size.width - sides * 2, height: grid.top + grid.row * 4 - top)
        var y = top + 8
        if grid.tall {
            let field = CGRect(x: area.minX, y: top + 9, width: area.width, height: 40)
            ride(field) { _ in
                NSColor.white.withAlphaComponent(me.dark ? 0.08 : 0.4).setFill()
                NSBezierPath(roundedRect: field, xRadius: 14, yRadius: 14).fill()
                me.symbol("magnifyingglass", in: CGRect(x: field.minX + 28, y: field.midY, width: 0, height: 0), size: 16, color: me.keyInk.withAlphaComponent(0.5))
                me.text("Search Emoji", in: CGRect(x: field.minX + 42, y: field.minY, width: 104, height: 40), size: 17, color: me.keyInk.withAlphaComponent(0.5))
            }
            y = field.maxY + 14
        }
        let foot = area.maxY - 32
        let line: CGFloat = grid.tall ? 38.6 : 36, step: CGFloat = 45.9
        let rows = max(2, Int((foot - y) / line)), columns = Int(area.width / step)
        let page = Keyboard.emojis[min(board.emoji, Keyboard.emojis.count - 1)].all
        let start = area.minX + (area.width - CGFloat(columns) * step) / 2
        // Filled a column at a time, as iOS does.
        for (index, face) in page.prefix(rows * columns).enumerated() {
            let cell = CGRect(x: start + CGFloat(index / rows) * step, y: y + CGFloat(index % rows) * line, width: step, height: line)
            ride(cell, .key(face)) { pressed in
                if pressed { me.fill(cell.insetBy(dx: 3, dy: 1), me.keyInk.withAlphaComponent(0.08)) }
                me.text(face, in: cell, size: 28)
            }
        }
        var tools: [(Action, String)] = Keyboard.emojis.enumerated().map { (.emoji($0.offset), $0.element.symbol) }
        tools.append((.delete, "delete.left"))
        let first = grid.below ? 0 : 1, width = area.width / CGFloat(tools.count + first)
        if first == 1 {
            let abc = CGRect(x: area.minX, y: foot, width: width, height: 32)
            ride(abc, .plane(.letters)) { pressed in me.text("ABC", in: abc, size: 14, color: me.keyInk.withAlphaComponent(pressed ? 0.4 : 0.9)) }
        }
        for (index, tool) in tools.enumerated() {
            let cell = CGRect(x: area.minX + CGFloat(index + first) * width, y: foot, width: width, height: 32)
            let chosen = tool.0 == .emoji(board.emoji), last = tool.0 == .delete
            ride(cell, tool.0) { pressed in
                if chosen {
                    me.keyInk.withAlphaComponent(0.13).setFill()
                    NSBezierPath(ovalIn: CGRect(x: cell.midX - 14, y: cell.midY - 14, width: 28, height: 28)).fill()
                }
                let color = me.keyInk.withAlphaComponent(pressed ? 0.3 : last || chosen ? 0.9 : 0.5)
                if tool.1 == "face.smiling" { me.smile(in: cell, size: 17, color: color) } else { me.symbol(tool.1, in: cell, size: last ? 19 : 14, color: color) }
            }
        }
    }

    // MARK: The bubble over a pressed key

    /// Phones show the letter above your finger. The open Duo is large enough to see the key itself.
    private var bubbleText: String? {
        guard grid.size.width < 600, case .key(let text)? = state.pressed, text.count == 1, text != " ",
              let plane = board?.plane, [.letters, .numbers, .symbols].contains(plane) else { return nil }
        return text
    }

    private mutating func bubble(_ board: Keyboard, _ grid: KeyGrid) {
        guard let text = bubbleText, let item = items.last(where: { $0.action == state.pressed }) else { return }
        let me = self, key = cap(item.rect, grid)
        let width: CGFloat = 56, height: CGFloat = 65
        let rect = CGRect(x: min(max(key.midX - width / 2, 0), grid.size.width - width), y: key.minY - 7 - height, width: width, height: height)
        ride(rect) { _ in
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = .black.withAlphaComponent(0.16)
            shadow.shadowBlurRadius = 14
            shadow.shadowOffset = CGSize(width: 0, height: -3)
            shadow.set()
            (me.dark ? NSColor(white: 0.36, alpha: 1) : .white).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 14, yRadius: 14).fill()
            NSGraphicsContext.restoreGraphicsState()
            me.text(text, in: rect, size: 34, color: me.keyInk)
        }
    }
}

// MARK: - What a field asks for

extension Keyboard {
    /// Follows the same rules as Safari, from what the page reported about the field.
    init(field: [String: Any]) {
        func text(_ key: String) -> String { field[key] as? String ?? "" }
        func flag(_ key: String) -> Bool { field[key] as? Bool ?? false }
        let type = text("inputType")
        kind = switch text("inputMode") {
        case "text": .text
        case "decimal": .decimal
        case "numeric": .numeric
        case "tel": .phone
        case "search": .webSearch
        case "email": .email
        case "url": .url
        default:
            switch type {
            case _ where flag("digits"): .numeric
            case "email": .email
            case "url": .url
            case "tel": .phone
            case "number": .number
            case "password": .password
            default: .text
            }
        }
        plane = Self.firstPlane(kind)
        returnKey = switch text("returnKey") {
        case "go": .go
        case "search": .search
        case "send": .send
        case "done": .done
        case "next": .next
        case "previous", "enter": .plain
        default: flag("action") ? (type == "search" ? .search : .go) : kind == .webSearch ? .go : .plain
        }
        (hasPrevious, hasNext) = (flag("previous"), flag("next"))
        if plane == .letters, flag("login") {
            strip = .passwords
        } else if Self.suggests(kind, field) {
            strip = .words([])
        }
        follow(text("before"), field: field)
    }

    private static func suggests(_ kind: Kind, _ field: [String: Any]) -> Bool {
        (kind == .text || kind == .webSearch) && field["corrects"] as? Bool ?? false && field["inputType"] as? String != "password"
    }

    /// Keeps capitals and suggestions in step with what is written before the caret.
    mutating func follow(_ before: String, field: [String: Any]) {
        if kind == .text || kind == .webSearch, field["inputType"] as? String != "password", shift != .locked, plane == .letters || plane == .emoji {
            shift = Self.wantsCapital(after: before, field["capitals"] as? String ?? "") ? .on : .off
        }
        if case .words = strip { strip = .words(Self.suggestions(after: before)) }
    }

    static func wantsCapital(after text: String, _ rule: String) -> Bool {
        switch rule {
        case "none", "off": return false
        case "characters": return true
        case "words": return text.last?.isWhitespace ?? true
        default:
            let words = text.trimmingCharacters(in: .whitespaces)
            guard let end = words.last else { return true }
            return end.isNewline || (text.last!.isWhitespace && ".!?".contains(end))
        }
    }

    /// Three choices from the Mac's own dictionary, the first being what was typed.
    static func suggestions(after text: String) -> [String] {
        let word = String(text.reversed().prefix { $0.isLetter || $0 == "'" || $0 == "’" }.reversed())
        guard !word.isEmpty else { return text.isEmpty ? ["I", "The", "I’m"] : ["the", "and", "to"] }
        let checker = NSSpellChecker.shared, whole = NSRange(location: 0, length: (word as NSString).length)
        let guesses = (checker.completions(forPartialWordRange: whole, in: word, language: "en", inSpellDocumentWithTag: 0) ?? [])
            + (checker.guesses(forWordRange: whole, in: word, language: "en", inSpellDocumentWithTag: 0) ?? [])
        var seen: Set = [word.lowercased()]
        return ["“\(word)”"] + guesses.filter { !$0.contains(" ") && seen.insert($0.lowercased()).inserted }.prefix(2)
    }
}
