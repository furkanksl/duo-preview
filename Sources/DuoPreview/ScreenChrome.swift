import AppKit

/// Everything on the glass that isn't the page: Safari's controls, the status strip and the keyboard.
///
/// It is plain drawing plus hit rectangles, so the same code paints the flat view, the texture on
/// the bent glass and every screenshot, and a tap works the same way on all of them.
@MainActor
struct ScreenChrome {
    enum Action: Hashable {
        case back, forward, reload, stop, address, newTab, restore
        case key(String), shift, plane(Plane), delete, enter, dismiss, previousField, nextField
    }

    enum Plane: Hashable { case letters, numbers, symbols, pad, phone }

    struct Keyboard: Equatable {
        var plane = Plane.letters
        var shift = false
        var returnLabel = "return"
        /// Extra keys beside the space bar for addresses.
        var extras: [String] = []
    }

    struct State: Equatable {
        var url = ""
        var loading = false
        var progress = 0.0
        var canGoBack = false
        var canGoForward = false
        var background = NSColor.white
        /// Text being typed into the address pill, or nil when it isn't being edited.
        var draft: String?
        var draftSelected = false
        var keyboard: Keyboard?
        var pressed: Action?
        var time = "9:41"
    }

    struct Item {
        let rect: CGRect
        let action: Action?
        /// How far outside its rectangle a control still accepts a touch.
        var slop: CGFloat = 4
        let draw: (Bool) -> Void
    }

    let layout: ScreenLayout
    let state: State
    private(set) var items: [Item] = []

    private let ink: NSColor
    private let dark: Bool

    init(layout: ScreenLayout, state: State) {
        self.layout = layout
        self.state = state
        let rgb = state.background.usingColorSpace(.sRGB) ?? .white
        dark = 0.299 * rgb.redComponent + 0.587 * rgb.greenComponent + 0.114 * rgb.blueComponent < 0.5
        ink = dark ? .white : NSColor(white: 0.05, alpha: 1)
        if let neighbour = layout.neighbour { startPage(neighbour) }
        if let strip = layout.strip { side(strip, camera: layout.neighbour == nil) }
        if let bar = layout.topBar { tabBar(bar) } else { bottomPill() }
        if state.keyboard != nil { keyboard() }
    }

    func action(at point: CGPoint) -> Action? {
        var best: (CGFloat, Action)?
        for item in items {
            guard let action = item.action, item.rect.insetBy(dx: -item.slop, dy: -item.slop).contains(point) else { continue }
            let distance = hypot(max(item.rect.minX - point.x, 0, point.x - item.rect.maxX),
                                 max(item.rect.minY - point.y, 0, point.y - item.rect.maxY))
            if distance <= best?.0 ?? .infinity { best = (distance, action) }
        }
        return best?.1
    }

    /// True where a touch belongs to the controls even if it misses a button.
    func covers(_ point: CGPoint) -> Bool {
        if let top = keyboardTop, point.y >= top { return true }
        return !layout.page.contains(point) || action(at: point) != nil
    }

    // MARK: Keyboard metrics

    private var keysHeight: CGFloat {
        switch (layout.size.width, layout.size.height) {
        case (_, ..<500): return 214
        case (900..., _): return 318
        case (600..., _): return 330
        default: return 284
        }
    }

    private var accessoryHeight: CGFloat { state.draft == nil ? 52 : (layout.topBar == nil ? 62 : 0) }

    /// Where the page stops being visible while the keyboard is up.
    var keyboardTop: CGFloat? { state.keyboard == nil ? nil : layout.size.height - keysHeight - accessoryHeight }

    // MARK: Drawing

    /// Paints into the current graphics context, which must be flipped and in CSS pixels.
    func draw() {
        // Overlap the page by a hair, so no seam shows when the screen is scaled to a fraction of a pixel.
        state.background.setFill()
        if let strip = layout.strip { CGRect(x: strip.minX - 0.8, y: strip.minY, width: strip.width + 0.8, height: strip.height).fill() }
        if let bar = layout.topBar { CGRect(x: bar.minX, y: bar.minY, width: bar.width, height: bar.height + 0.8).fill() }
        for item in items { item.draw(item.action != nil && item.action == state.pressed) }
    }

    private mutating func add(_ rect: CGRect, _ action: Action? = nil, slop: CGFloat = 4, _ draw: @escaping (Bool) -> Void) {
        items.append(Item(rect: rect, action: action, slop: slop, draw: draw))
    }

    private func glass(_ rect: CGRect, radius: CGFloat, pressed: Bool = false, solid: Bool = false) {
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(dark ? 0.35 : 0.13)
        shadow.shadowBlurRadius = 12
        shadow.shadowOffset = CGSize(width: 0, height: -2)
        shadow.set()
        let tint = dark ? NSColor(white: 0.2, alpha: 1) : .white
        let mixed = state.background.usingColorSpace(.sRGB)?.blended(withFraction: dark ? 0.55 : 0.62, of: tint) ?? tint
        mixed.withAlphaComponent(solid ? 0.93 : 1).setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()
        if pressed {
            ink.withAlphaComponent(0.1).setFill()
            path.fill()
        }
        let rim = NSBezierPath(roundedRect: rect.insetBy(dx: 0.25, dy: 0.25), xRadius: radius, yRadius: radius)
        rim.lineWidth = 0.5
        (dark ? NSColor.white.withAlphaComponent(0.22) : NSColor.black.withAlphaComponent(0.1)).setStroke()
        rim.stroke()
    }

    private func symbol(_ name: String, in rect: CGRect, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor? = nil) {
        let configuration = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
            .applying(.init(paletteColors: [color ?? ink]))
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration) else { return }
        let box = CGRect(x: rect.midX - image.size.width / 2, y: rect.midY - image.size.height / 2,
                         width: image.size.width, height: image.size.height)
        image.draw(in: box, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    private func text(_ string: String, in rect: CGRect, size: CGFloat, weight: NSFont.Weight = .regular,
                      color: NSColor? = nil, highlight: Bool = false, caret: Bool = false, tail: Bool = false) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = tail ? .byTruncatingHead : .byTruncatingTail
        var attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color ?? ink, .paragraphStyle: style,
        ]
        if highlight { attributes[.backgroundColor] = NSColor.systemBlue.withAlphaComponent(0.25) }
        let line = NSAttributedString(string: string, attributes: attributes)
        let natural = line.size()
        let width = min(rect.width, ceil(natural.width))
        let box = CGRect(x: rect.midX - width / 2, y: rect.midY - natural.height / 2, width: width, height: natural.height)
        line.draw(with: box, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        if caret {
            NSColor.systemBlue.setFill()
            CGRect(x: box.maxX + 1, y: box.minY, width: 2, height: box.height).fill()
        }
    }

    // MARK: Safari

    /// Safari shows just the site, not the full address.
    static func shortAddress(_ url: String) -> String {
        guard url != Assets.demoAddress, let parts = URLComponents(string: url), let host = parts.host else { return url }
        let name = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        return parts.port.map { "\(name):\($0)" } ?? name
    }

    private func status(centre x: CGFloat, y: CGFloat) {
        text(state.time, in: CGRect(x: x - 40, y: y - 12, width: 80, height: 24), size: 17, weight: .semibold)
        ring(CGPoint(x: x, y: y + 36), radius: 19.5)
    }

    /// Battery arc, signal dots and Wi-Fi in one glyph, as iPhone Duo draws them.
    private func ring(_ centre: CGPoint, radius: CGFloat) {
        let arc = NSBezierPath()
        arc.appendArc(withCenter: centre, radius: radius, startAngle: 140, endAngle: 40)
        arc.lineWidth = radius * 0.16
        arc.lineCapStyle = .round
        ink.setStroke()
        arc.stroke()
        ink.setFill()
        for angle in [58.0, 79.0, 101.0, 122.0] {
            let a = angle * .pi / 180, r = radius * 0.105
            NSBezierPath(ovalIn: CGRect(x: centre.x + cos(a) * radius - r, y: centre.y + sin(a) * radius - r,
                                        width: r * 2, height: r * 2)).fill()
        }
        symbol("wifi", in: CGRect(x: centre.x, y: centre.y, width: 0, height: 0), size: radius * 0.72, weight: .semibold)
    }

    private mutating func round(_ centre: CGPoint, _ name: String, _ action: Action?, enabled: Bool = true) {
        let rect = CGRect(x: centre.x - 24.5, y: centre.y - 24.5, width: 49, height: 49)
        let me = self
        add(rect, enabled ? action : nil) { pressed in
            me.glass(rect, radius: 24.5, pressed: pressed)
            me.symbol(name, in: rect, size: 19, color: enabled ? nil : me.ink.withAlphaComponent(0.28))
        }
    }

    private mutating func side(_ strip: CGRect, camera: Bool) {
        let me = self
        let x = strip.minX + 37
        let short = strip.height < 500
        let top: CGFloat = short ? 34 : (camera ? 103 : 40)
        add(CGRect(x: strip.minX, y: top - 12, width: 84, height: 70)) { _ in me.status(centre: x, y: top) }
        if camera {
            let lens = short ? CGPoint(x: strip.maxX - 48, y: 418) : CGPoint(x: strip.minX + 36, y: 48)
            add(CGRect(x: lens.x - 18, y: lens.y - 18, width: 36, height: 36)) { _ in
                NSColor.black.setFill()
                NSBezierPath(ovalIn: CGRect(x: lens.x - 18, y: lens.y - 18, width: 36, height: 36)).fill()
                NSColor(red: 0.07, green: 0.08, blue: 0.13, alpha: 1).setFill()
                NSBezierPath(ovalIn: CGRect(x: lens.x - 8, y: lens.y - 8, width: 16, height: 16)).fill()
                NSColor(red: 0.16, green: 0.2, blue: 0.34, alpha: 1).setFill()
                NSBezierPath(ovalIn: CGRect(x: lens.x - 4, y: lens.y - 5, width: 6, height: 6)).fill()
            }
        }
        guard state.keyboard == nil || strip.height > 500 else { return }
        let first: CGFloat = top + (short ? 98 : 115)
        round(CGPoint(x: x, y: first), "chevron.left", .back, enabled: state.canGoBack)
        if state.canGoForward {
            round(CGPoint(x: x, y: first + (short ? 56 : 60)), "chevron.right", .forward)
        }
        guard state.keyboard == nil else { return }
        // New tab and tabs share one capsule at the foot of the strip.
        let foot = short ? CGRect(x: x - 24.5, y: 252, width: 49, height: 100)
            : CGRect(x: x - 24.5, y: strip.height - 134, width: 49, height: 101)
        let plus = CGRect(x: foot.minX, y: foot.minY, width: 49, height: 50)
        add(foot) { _ in
            me.glass(foot, radius: 24.5)
            me.symbol("square.on.square", in: CGRect(x: foot.minX, y: foot.maxY - 50, width: 49, height: 50), size: 18)
        }
        add(plus, .newTab, slop: 0) { pressed in me.symbol("plus", in: plus, size: 20, color: pressed ? me.ink.withAlphaComponent(0.4) : nil) }
    }

    private mutating func bottomPill() {
        let page = layout.page
        let me = self
        if state.keyboard != nil, state.draft == nil { return }
        if layout.minimised, state.draft == nil {
            let label = Self.shortAddress(state.url)
            let width = min(page.width - 60, max(120, CGFloat(label.count) * 8 + 40))
            let rect = CGRect(x: page.midX - width / 2, y: page.maxY - 48, width: width, height: 30)
            add(rect, .restore, slop: 8) { pressed in
                me.glass(rect, radius: 15, pressed: pressed, solid: true)
                me.text(label, in: rect.insetBy(dx: 12, dy: 0), size: 13, weight: .medium)
            }
            return
        }
        let y = keyboardTop.map { $0 + 8 } ?? page.maxY - 79.5
        addressField(CGRect(x: page.minX + 22, y: y, width: page.width - 45, height: 47.5), icon: "list.bullet")
    }

    private mutating func addressField(_ rect: CGRect, icon: String) {
        let me = self
        let editing = state.draft != nil
        let reload = CGRect(x: rect.maxX - 46, y: rect.minY, width: 46, height: rect.height)
        add(rect, .address) { pressed in
            me.glass(rect, radius: rect.height / 2, pressed: pressed, solid: true)
            if me.state.loading {
                NSGraphicsContext.saveGraphicsState()
                NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).addClip()
                NSColor.systemBlue.setFill()
                CGRect(x: rect.minX, y: rect.maxY - 2.5, width: rect.width * max(0.06, me.state.progress), height: 2.5).fill()
                NSGraphicsContext.restoreGraphicsState()
            }
            if let draft = me.state.draft {
                let empty = draft.isEmpty
                me.text(empty ? "Search or enter website name" : draft, in: rect.insetBy(dx: 24, dy: 0), size: 17,
                        color: empty ? me.ink.withAlphaComponent(0.4) : nil,
                        highlight: me.state.draftSelected && !empty, caret: !me.state.draftSelected && !empty, tail: true)
            } else {
                me.symbol(icon, in: CGRect(x: rect.minX + 4, y: rect.minY, width: 44, height: rect.height), size: 16)
                me.text(Self.shortAddress(me.state.url), in: rect.insetBy(dx: 52, dy: 0), size: 17)
            }
        }
        guard !editing else { return }
        add(reload, state.loading ? .stop : .reload, slop: 0) { pressed in
            me.symbol(me.state.loading ? "xmark" : "arrow.clockwise", in: reload.offsetBy(dx: -3, dy: 0), size: 16,
                      color: pressed ? me.ink.withAlphaComponent(0.4) : nil)
        }
    }

    private mutating func tabBar(_ bar: CGRect) {
        let me = self
        if layout.minimised, state.draft == nil {
            let rect = CGRect(x: bar.midX - 130, y: 9, width: 260, height: 32)
            add(rect, .restore, slop: 10) { pressed in
                me.text(Self.shortAddress(me.state.url), in: rect, size: 14, weight: .medium,
                        color: pressed ? me.ink.withAlphaComponent(0.4) : nil)
            }
            let right = bar.maxX - 74
            add(CGRect(x: right - 60, y: 8, width: 100, height: 34)) { _ in
                me.text(me.state.time, in: CGRect(x: right - 56, y: 13, width: 50, height: 24), size: 15, weight: .semibold)
                me.ring(CGPoint(x: right + 14, y: 25), radius: 13)
            }
            return
        }
        // The corners are deep, so the row starts and ends well inside them.
        let y: CGFloat = 20, height: CGFloat = 46
        let arrows = CGRect(x: 36, y: y, width: 92, height: height)
        add(arrows) { _ in me.glass(arrows, radius: height / 2) }
        for (offset, name, action, enabled) in [(0.0, "chevron.left", Action.back, state.canGoBack),
                                                 (46.0, "chevron.right", .forward, state.canGoForward)] {
            let rect = CGRect(x: arrows.minX + offset, y: y, width: 46, height: height)
            add(rect, enabled ? action : nil, slop: 0) { pressed in
                me.symbol(name, in: rect, size: 18, color: me.ink.withAlphaComponent(!enabled ? 0.28 : pressed ? 0.4 : 1))
            }
        }
        let tools = CGRect(x: bar.maxX - 36 - 92 - 92, y: y, width: 92, height: height)
        let plus = CGRect(x: tools.minX, y: y, width: 46, height: height)
        add(tools) { _ in
            me.glass(tools, radius: height / 2)
            me.symbol("square.on.square", in: CGRect(x: tools.midX, y: y, width: 46, height: height), size: 17)
        }
        add(plus, .newTab, slop: 0) { pressed in me.symbol("plus", in: plus, size: 19, color: pressed ? me.ink.withAlphaComponent(0.4) : nil) }
        let clock = bar.maxX - 78
        add(CGRect(x: clock - 42, y: y, width: 92, height: height)) { _ in
            me.text(me.state.time, in: CGRect(x: clock - 40, y: y, width: 44, height: height), size: 16, weight: .semibold)
            me.ring(CGPoint(x: clock + 26, y: y + 23), radius: 15)
        }
        let left = arrows.maxX + 14, right = tools.minX - 14
        let width = min(520, right - left)
        let centre = min(max(bar.midX, left + width / 2), right - width / 2)
        addressField(CGRect(x: centre - width / 2, y: y, width: width, height: height), icon: "list.bullet")
    }

    private mutating func startPage(_ rect: CGRect) {
        let me = self
        add(rect) { _ in
            NSColor.black.setFill()
            CGRect(x: rect.minX - 13, y: 0, width: 13, height: rect.height).fill()
            (me.dark ? NSColor(white: 0.11, alpha: 1) : NSColor(white: 0.95, alpha: 1)).setFill()
            rect.fill()
            let grip = CGRect(x: rect.minX - 9, y: rect.midY - 22, width: 5, height: 44)
            NSColor(white: 0.45, alpha: 1).setFill()
            NSBezierPath(roundedRect: grip, xRadius: 2.5, yRadius: 2.5).fill()
            let grey = NSColor.gray
            me.symbol("safari", in: CGRect(x: rect.midX, y: rect.midY - 22, width: 0, height: 0), size: 46, weight: .light, color: grey)
            me.text("Start Page", in: CGRect(x: rect.minX, y: rect.midY + 18, width: rect.width, height: 24), size: 15, weight: .medium, color: grey)
        }
    }

    // MARK: Keyboard

    private mutating func keyboard() {
        guard let board = state.keyboard, let top = keyboardTop else { return }
        let me = self
        let size = layout.size
        let panel = CGRect(x: 0, y: size.height - keysHeight, width: size.width, height: keysHeight + 30)
        let base = dark ? NSColor(white: 0.13, alpha: 0.98) : NSColor(red: 0.89, green: 0.9, blue: 0.92, alpha: 0.98)
        items.insert(Item(rect: panel, action: nil) { _ in
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = .black.withAlphaComponent(0.12)
            shadow.shadowBlurRadius = 18
            shadow.set()
            base.setFill()
            NSBezierPath(roundedRect: panel, xRadius: 28, yRadius: 28).fill()
            NSGraphicsContext.restoreGraphicsState()
        }, at: max(0, items.count - (state.draft == nil ? 0 : 1)))

        if state.draft == nil {
            let arrows = CGRect(x: 12, y: top + 2, width: 88, height: 42)
            let done = CGRect(x: size.width - 54, y: top + 2, width: 42, height: 42)
            add(arrows) { _ in me.glass(arrows, radius: 21) }
            for (offset, name, action) in [(0.0, "chevron.up", Action.previousField), (44.0, "chevron.down", .nextField)] {
                let rect = CGRect(x: arrows.minX + offset, y: arrows.minY, width: 44, height: 42)
                add(rect, action, slop: 0) { pressed in me.symbol(name, in: rect, size: 16, color: pressed ? me.ink.withAlphaComponent(0.4) : nil) }
            }
            add(done, .dismiss) { pressed in
                me.glass(done, radius: 21, pressed: pressed)
                me.symbol("checkmark", in: done, size: 17, weight: .medium)
            }
        }

        let wide = size.width > 600
        let margin: CGFloat = wide ? 22 : 9
        let gap: CGFloat = wide ? 10 : 7
        let foot: CGFloat = size.height < 500 ? 16 : 30
        let rowGap: CGFloat = size.height < 500 ? 7 : 11
        let height = (keysHeight - 14 - foot - rowGap * 3) / 4
        func row(_ index: Int) -> CGFloat { panel.minY + 14 + CGFloat(index) * (height + rowGap) }

        if board.plane == .pad || board.plane == .phone {
            let width = min(size.width - margin * 2, 420)
            let start = (size.width - width) / 2, cell = (width - gap * 2) / 3
            let keys = [["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"], [board.plane == .phone ? "+" : ".", "0", "\u{8}"]]
            for (r, line) in keys.enumerated() {
                for (c, key) in line.enumerated() {
                    let rect = CGRect(x: start + CGFloat(c) * (cell + gap), y: row(r), width: cell, height: height)
                    if key == "\u{8}" { self.key(rect, .delete, symbol: "delete.left") } else { self.key(rect, .key(key), label: key, size: 25) }
                }
            }
            return
        }

        let unit = (size.width - margin * 2 - gap * 9) / 10
        let rows: [String]
        switch board.plane {
        case .numbers: rows = ["1234567890", "-/:;()$&@\"", ".,?!'"]
        case .symbols: rows = ["[]{}#%^*+=", "_\\|~<>€£¥•", ".,?!'"]
        default: rows = ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
        }
        let fontSize: CGFloat = height > 44 ? 25 : 22
        for (r, line) in rows.enumerated() {
            let wideKeys = r == 2 && line.count == 5
            let width = wideKeys ? (unit * 7 + gap * 6 - gap * 4) / 5 : unit
            let total = CGFloat(line.count) * width + CGFloat(line.count - 1) * gap
            for (c, character) in line.enumerated() {
                let shown = board.shift ? character.uppercased() : String(character)
                let rect = CGRect(x: (size.width - total) / 2 + CGFloat(c) * (width + gap), y: row(r), width: width, height: height)
                key(rect, .key(shown), label: shown, size: fontSize)
            }
        }
        let side = unit * 1.5 - gap * 0.5
        let shift = CGRect(x: margin, y: row(2), width: side, height: height)
        switch board.plane {
        case .letters: key(shift, .shift, symbol: board.shift ? "shift.fill" : "shift")
        case .numbers: key(shift, .plane(.symbols), label: "#+=", size: 16)
        default: key(shift, .plane(.numbers), label: "123", size: 16)
        }
        key(CGRect(x: size.width - margin - side, y: row(2), width: side, height: height), .delete, symbol: "delete.left")

        let end = unit * 2.4
        let letters = board.plane == .letters
        key(CGRect(x: margin, y: row(3), width: end, height: height), .plane(letters ? .numbers : .letters), label: letters ? "123" : "ABC", size: 16)
        let enter = CGRect(x: size.width - margin - end, y: row(3), width: end, height: height)
        let me2 = self
        add(enter, .enter, slop: rowGap / 2) { pressed in
            let prominent = board.returnLabel != "return"
            me2.cap(enter, pressed: pressed, fill: prominent ? .systemBlue : nil)
            if prominent, board.returnLabel != "go" {
                me2.text(board.returnLabel, in: enter, size: 16, color: .white)
            } else {
                me2.symbol(prominent ? "arrow.right" : "return.left", in: enter, size: 18, color: prominent ? .white : nil)
            }
        }
        var x = margin + end + gap
        let extra = unit * 1.1
        let spaceEnd = enter.minX - gap - CGFloat(board.extras.count) * (extra + gap)
        key(CGRect(x: x, y: row(3), width: spaceEnd - x, height: height), .key(" "), label: "", size: 16)
        x = spaceEnd + gap
        for label in board.extras {
            key(CGRect(x: x, y: row(3), width: extra, height: height), .key(label), label: label, size: label.count > 1 ? 15 : 20)
            x += extra + gap
        }
    }

    private func cap(_ rect: CGRect, pressed: Bool, fill: NSColor? = nil) {
        let path = NSBezierPath(roundedRect: rect, xRadius: 9, yRadius: 9)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = .black.withAlphaComponent(dark ? 0.4 : 0.14)
        shadow.shadowBlurRadius = 1
        shadow.shadowOffset = CGSize(width: 0, height: -1)
        shadow.set()
        let rest = fill ?? (dark ? NSColor(white: 0.32, alpha: 1) : .white)
        (pressed ? rest.blended(withFraction: 0.28, of: dark ? .white : NSColor(white: 0.45, alpha: 1)) ?? rest : rest).setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()
    }

    private mutating func key(_ rect: CGRect, _ action: Action, label: String? = nil, symbol name: String? = nil, size: CGFloat = 18) {
        let me = self
        add(rect, action, slop: 6) { pressed in
            me.cap(rect, pressed: pressed)
            if let label { me.text(label, in: rect, size: size) }
            if let name { me.symbol(name, in: rect, size: size) }
        }
    }
}
