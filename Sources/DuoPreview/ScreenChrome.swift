import AppKit

/// Everything on the glass that isn't the page: Safari's controls, the status strip and the keyboard.
///
/// It is plain drawing plus hit rectangles, so the same code paints the flat view, the texture on
/// the bent glass and every screenshot, and a tap works the same way on all of them.
@MainActor
struct ScreenChrome {
    enum Action: Hashable {
        case back, forward, reload, stop, address, newTab, restore
        case tabs, done, select(Int), close(Int)
        case key(String), shift, plane(Keyboard.Plane), delete, enter, dismiss, previousField, nextField
        case suggestion(String), emoji(Int)
        /// The key beside the saved sign-ins, one of them, and the buttons on a card.
        case passwords, login(Login), useStrong, savePassword, neverSave, closeSheet, card
    }

    /// A tab in the overview.
    struct Card: Equatable {
        let id: Int
        let title: String
        let picture: CGImage?
        let current: Bool
        static func == (a: Card, b: Card) -> Bool {
            a.id == b.id && a.title == b.title && a.picture === b.picture && a.current == b.current
        }
    }

    struct Label: Equatable { let id: Int; let title: String; var icon: NSImage?; let current: Bool }

    struct State: Equatable {
        /// The current tab has nothing loaded, so Safari shows its start page.
        var blank = false
        /// The tabs on either side, and how far a swipe has pulled the address bar towards one of them.
        var before: String?
        var after: String?
        var slide: CGFloat = 0
        /// How far a swipe has come in from the left of the page, or from the right if negative.
        var edge: CGFloat = 0
        /// Every tab's title, for the row Safari shows above a wide page.
        var row: [Label] = []
        /// The tab overview, or nil when it is closed.
        var tabs: [Card]?
        var tabScroll: CGFloat = 0
        var url = ""
        var loading = false
        var progress = 0.0
        var canGoBack = false
        var canGoForward = false
        var background = NSColor.white
        /// Text being typed into the address pill, or nil when it isn't being edited.
        var draft: String?
        /// What is selected in it, in UTF-16 units; empty where the caret is. And how far a long one has been moved along.
        var draftSelection = NSRange(location: 0, length: 0)
        var draftScroll: CGFloat = 0
        var keyboard: Keyboard?
        /// The keyboard that is sliding away, and how far up it or the current one is, from 0 to 1.
        var leaving: Keyboard?
        var rise: CGFloat = 1
        /// A card about passwords, the one sliding away, and the keyboard waiting behind either.
        var sheet: PasswordSheet?
        var leavingSheet: PasswordSheet?
        var under: Keyboard?
        var sheetScroll: CGFloat = 0
        var pressed: Action?
        var time = "9:41"
    }

    struct Item {
        let rect: CGRect
        let action: Action?
        /// How far outside its rectangle a control still accepts a touch.
        var slop: CGFloat = 4
        /// Moves with the keyboard as it slides.
        var rides = false
        let draw: (Bool) -> Void
    }

    let layout: ScreenLayout
    let state: State
    var items: [Item] = []
    /// Where the items of a card begin. While it is open, nothing before them can be touched.
    var front = 0
    /// How far the tab overview can scroll, and how far it has.
    private(set) var overflow: CGFloat = 0
    private(set) var scrolled: CGFloat = 0

    /// Where an address being typed is drawn, for finding the letter under a finger.
    private(set) var draftBox: CGRect?

    let ink: NSColor
    let dark: Bool

    init(layout: ScreenLayout, state: State) {
        self.layout = layout
        self.state = state
        let rgb = state.background.usingColorSpace(.sRGB) ?? .white
        dark = 0.299 * rgb.redComponent + 0.587 * rgb.greenComponent + 0.114 * rgb.blueComponent < 0.5
        ink = dark ? .white : NSColor(white: 0.05, alpha: 1)
        if state.tabs != nil { overview() } else if state.blank { blankPage() }
        if let neighbour = layout.neighbour { startPage(neighbour) }
        if let strip = layout.strip { side(strip, camera: layout.neighbour == nil) }
        if let status = layout.status { statusBar(status) }
        if layout.display == .main {
            if let bar = layout.topBar { wideBar(bar) } else if layout.status != nil { bottomBar() }
        } else if let bar = layout.topBar { tabBar(bar) } else if state.tabs == nil { bottomPill() }
        keyboard()
        sheet()
        if state.edge != 0 { edgeArrow() }
    }

    func action(at point: CGPoint) -> Action? {
        var best: (CGFloat, Action)?
        for item in items[front...] {
            guard let action = item.action, item.rect.insetBy(dx: -item.slop, dy: -item.slop).contains(point) else { continue }
            let distance = hypot(max(item.rect.minX - point.x, 0, point.x - item.rect.maxX),
                                 max(item.rect.minY - point.y, 0, point.y - item.rect.maxY))
            if distance <= best?.0 ?? .infinity { best = (distance, action) }
        }
        return best?.1
    }

    /// True where a touch belongs to the controls even if it misses a button.
    func covers(_ point: CGPoint) -> Bool {
        if state.blank || state.tabs != nil || state.sheet != nil { return true }
        if let top = keyboardTop, point.y >= top { return true }
        return !layout.page.contains(point) || action(at: point) != nil
    }

    // MARK: Drawing

    /// Paints into the current graphics context, which must be flipped and in CSS pixels.
    /// The keyboard and its toolbar, or everything they slide over.
    enum Part { case still, riding }

    func draw(_ part: Part? = nil) {
        if part == .riding {
            for item in items where item.rides { item.draw(item.action != nil && item.action == state.pressed) }
            return
        }
        // Overlap the page by a hair, so no seam shows when the screen is scaled to a fraction of a pixel.
        state.background.setFill()
        if let strip = layout.strip { CGRect(x: strip.minX - 0.8, y: strip.minY, width: strip.width + 0.8, height: strip.height).fill() }
        for bar in [layout.topBar, layout.status].compactMap(\.self) { CGRect(x: bar.minX, y: bar.minY, width: bar.width, height: bar.height + 0.8).fill() }
        let sunk = sunk
        for item in items {
            if part == .still, item.rides { continue }
            let pressed = item.action != nil && item.action == state.pressed
            guard item.rides, sunk > 0 else { item.draw(pressed); continue }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current?.cgContext.translateBy(x: 0, y: sunk)
            item.draw(pressed)
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    mutating func add(_ rect: CGRect, _ action: Action? = nil, slop: CGFloat = 4, _ draw: @escaping (Bool) -> Void) {
        items.append(Item(rect: rect, action: action, slop: slop, draw: draw))
    }

    func glass(_ rect: CGRect, radius: CGFloat, pressed: Bool = false, solid: Bool = false) {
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

    func symbol(_ name: String, in rect: CGRect, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor? = nil) {
        let configuration = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
            .applying(.init(paletteColors: [color ?? ink]))
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration) else { return }
        let box = CGRect(x: rect.midX - image.size.width / 2, y: rect.midY - image.size.height / 2,
                         width: image.size.width, height: image.size.height)
        image.draw(in: box, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    func text(_ string: String, in rect: CGRect, size: CGFloat, weight: NSFont.Weight = .regular,
                      color: NSColor? = nil) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color ?? ink, .paragraphStyle: style,
        ]
        let line = NSAttributedString(string: string, attributes: attributes)
        let natural = line.size()
        let width = min(rect.width, ceil(natural.width))
        let box = CGRect(x: rect.midX - width / 2, y: rect.midY - natural.height / 2, width: width, height: natural.height)
        line.draw(with: box, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    // MARK: An address being typed

    private static func draftLine(_ text: String, _ color: NSColor = .black) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 17), .foregroundColor: color])
    }

    /// How far along the text a letter begins.
    static func draftOffset(_ text: String, _ index: Int) -> CGFloat {
        CTLineGetOffsetForStringIndex(CTLineCreateWithAttributedString(draftLine(text)), index, nil)
    }

    /// The gap between letters nearest to a point on the screen.
    func draftIndex(at x: CGFloat) -> Int {
        guard let draftBox, let draft = state.draft, !draft.isEmpty else { return 0 }
        let along = max(0, x - draftBox.minX + state.draftScroll)
        let index = CTLineGetStringIndexForPosition(CTLineCreateWithAttributedString(Self.draftLine(draft)), CGPoint(x: along, y: 0))
        return index == kCFNotFound ? 0 : index
    }

    /// How far a draft can be moved along, leaving room for the caret.
    var draftOverflow: CGFloat {
        guard let draftBox, let draft = state.draft else { return 0 }
        return max(0, Self.draftOffset(draft, (draft as NSString).length) + 3 - draftBox.width)
    }

    private func drawDraft(_ draft: String, in box: CGRect) {
        let line = Self.draftLine(draft.isEmpty ? "Search or enter website name" : draft, draft.isEmpty ? ink.withAlphaComponent(0.4) : ink)
        let height = line.size().height, x = box.minX - state.draftScroll, y = box.midY - height / 2
        let selection = state.draftSelection
        let start = Self.draftOffset(draft, selection.location), end = Self.draftOffset(draft, NSMaxRange(selection))
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: box.insetBy(dx: -2, dy: 0)).addClip()
        if selection.length > 0 {
            NSColor.systemBlue.withAlphaComponent(0.25).setFill()
            CGRect(x: x + start, y: y, width: end - start, height: height).fill()
        }
        line.draw(at: CGPoint(x: x, y: y))
        if selection.length == 0 {
            NSColor.systemBlue.setFill()
            CGRect(x: x + start, y: y, width: 2, height: height).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    // MARK: Safari

    /// Safari shows just the site, without even the port.
    static func shortAddress(_ url: String) -> String {
        guard url != Assets.demoAddress, let parts = URLComponents(string: url), let host = parts.host else { return url }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    private func status(centre x: CGFloat, y: CGFloat) {
        text(state.time, in: CGRect(x: x - 40, y: y - 12, width: 80, height: 24), size: 17, weight: .semibold)
        ring(CGPoint(x: x, y: y + 37.5), radius: 19)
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

    /// The keyboard hides Safari's controls once it is up. Until then they show behind it.
    private var covered: Bool { state.keyboard != nil && state.rise == 1 || state.under != nil }

    private mutating func round(_ centre: CGPoint, _ name: String, _ action: Action?, enabled: Bool = true, size: CGFloat = 49) {
        let rect = CGRect(x: centre.x - size / 2, y: centre.y - size / 2, width: size, height: size)
        let me = self
        add(rect, enabled ? action : nil) { pressed in
            me.glass(rect, radius: size / 2, pressed: pressed)
            me.symbol(name, in: rect, size: 19, color: enabled ? nil : me.ink.withAlphaComponent(0.28))
        }
    }

    private mutating func side(_ strip: CGRect, camera: Bool) {
        let me = self
        let x = strip.minX + 36
        let short = strip.height < 500
        let top: CGFloat = short ? 34 : (camera ? 92.5 : 40)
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
        guard !covered || strip.height > 500 else { return }
        let first: CGFloat = top + (short ? 98 : camera ? 105 : 115), step: CGFloat = short ? 56 : 60
        if state.tabs == nil {
            round(CGPoint(x: x, y: first), "chevron.left", .back, enabled: state.canGoBack)
            if state.canGoForward {
                round(CGPoint(x: x, y: first + step), "chevron.right", .forward)
            }
            // Only for show: there are no bookmarks here.
            if !short { round(CGPoint(x: x, y: first + step * (state.canGoForward ? 2 : 1)), "book", nil) }
        }
        guard !covered else { return }
        // New tab and tabs share one capsule at the foot of the strip.
        let foot = short ? CGRect(x: x - 24.5, y: 252, width: 49, height: 100)
            : CGRect(x: x - 24.5, y: strip.height - 136.5, width: 49, height: 103)
        let plus = CGRect(x: foot.minX, y: foot.minY, width: 49, height: 50)
        add(foot) { _ in me.glass(foot, radius: 24.5) }
        tabsButton(CGRect(x: foot.minX, y: foot.maxY - 50, width: 49, height: 50))
        add(plus, .newTab, slop: 0) { pressed in me.symbol("plus", in: plus, size: 20, color: pressed ? me.ink.withAlphaComponent(0.4) : nil) }
    }

    /// The clock left of the notch; signal, Wi-Fi and battery right of it.
    private mutating func statusBar(_ bar: CGRect) {
        let me = self
        add(bar) { _ in
            me.text(me.state.time, in: CGRect(x: 24, y: 14, width: 80, height: 24), size: 17, weight: .semibold)
            me.ink.setFill()
            for (index, height) in [4.0, 6.5, 9, 11.5].enumerated() {
                NSBezierPath(roundedRect: CGRect(x: 290 + CGFloat(index) * 4.9, y: 32 - height, width: 3.2, height: height), xRadius: 1, yRadius: 1).fill()
            }
            me.symbol("wifi", in: CGRect(x: 322, y: 26, width: 0, height: 0), size: 13.5, weight: .semibold)
            NSBezierPath(roundedRect: CGRect(x: 336, y: 19.5, width: 25, height: 13), xRadius: 4, yRadius: 4).fill()
            NSBezierPath(roundedRect: CGRect(x: 362, y: 24, width: 1.6, height: 4.2), xRadius: 0.8, yRadius: 0.8).fill()
        }
    }

    /// Safari's controls at the foot of an iPhone held upright.
    private mutating func bottomBar() {
        if state.tabs != nil {
            round(CGPoint(x: 58, y: 786), "plus", .newTab)
            round(CGPoint(x: 332, y: 786), "checkmark", .done)
            return
        }
        guard state.draft == nil, !layout.minimised else { return bottomPill() }
        guard !covered else { return }
        round(CGPoint(x: 58, y: 786), "chevron.left", .back, enabled: state.canGoBack)
        if state.canGoForward { round(CGPoint(x: 113, y: 786), "chevron.right", .forward) }
        let left: CGFloat = state.canGoForward ? 145 : 89.7
        addressField(CGRect(x: left, y: 761.7, width: 300.3 - left, height: 48.5), inset: 38)
        round(CGPoint(x: 332, y: 786), "square.on.square", .tabs)
    }

    /// Safari's controls above the page when an iPhone is on its side, with the tabs in a row.
    private mutating func wideBar(_ bar: CGRect) {
        let me = self
        let tools = CGRect(x: 695, y: 10, width: 92, height: 44), plus = CGRect(x: tools.minX, y: 10, width: 46, height: 44)
        add(tools) { _ in me.glass(tools, radius: 22) }
        tabsButton(CGRect(x: tools.midX, y: 10, width: 46, height: 44))
        add(plus, .newTab, slop: 0) { pressed in me.symbol("plus", in: plus, size: 19, color: pressed ? me.ink.withAlphaComponent(0.4) : nil) }
        guard state.tabs == nil else { return }
        round(CGPoint(x: 81, y: 32), "chevron.left", .back, enabled: state.canGoBack)
        if state.canGoForward { round(CGPoint(x: 137, y: 32), "chevron.right", .forward) }
        addressField(CGRect(x: 262.5, y: 10, width: 318.5, height: 44))

        let track = CGRect(x: 57, y: 64.5, width: 730, height: 35)
        tabRow(track)
    }

    /// Every tab side by side, with the site's icon, or the cross on the current one.
    private mutating func tabRow(_ track: CGRect) {
        let me = self
        add(track) { _ in
            me.ink.withAlphaComponent(0.09).setFill()
            NSBezierPath(roundedRect: track, xRadius: track.height / 2, yRadius: track.height / 2).fill()
        }
        // With more than fit, keep the current one in sight.
        let count = min(Int(track.width / 120), state.row.count), current = state.row.firstIndex(where: \.current) ?? 0
        guard count > 0 else { return }
        let first = max(0, min(current - count / 2, state.row.count - count)), width = track.width / CGFloat(count)
        for (place, tab) in state.row[first..<first + count].enumerated() {
            let cell = CGRect(x: track.minX + CGFloat(place) * width, y: track.minY, width: width, height: track.height)
            let rect = cell.insetBy(dx: 1.5, dy: 1.5), mark = CGRect(x: cell.minX + 10, y: cell.midY - 8, width: 16, height: 16)
            add(rect, tab.current ? nil : .select(tab.id), slop: 0) { pressed in
                if tab.current { me.glass(rect, radius: rect.height / 2) }
                let faint = pressed ? me.ink.withAlphaComponent(0.4) : nil
                me.text(tab.title, in: CGRect(x: cell.minX + 33.5, y: cell.minY, width: width - 43, height: cell.height), size: 13, weight: .medium, color: faint)
                if tab.current, me.state.row.count > 1 { return }
                guard let icon = tab.icon else { return me.symbol("globe", in: mark, size: 13, color: me.ink.withAlphaComponent(0.5)) }
                NSGraphicsContext.saveGraphicsState()
                NSBezierPath(roundedRect: mark, xRadius: 3, yRadius: 3).addClip()
                icon.draw(in: mark, from: .zero, operation: .sourceOver, fraction: pressed ? 0.4 : 1, respectFlipped: true, hints: nil)
                NSGraphicsContext.restoreGraphicsState()
            }
            if place > 0, first + place != current, first + place != current + 1 {
                add(CGRect(x: cell.minX - 0.5, y: cell.minY + 3, width: 1, height: cell.height - 6)) { _ in
                    me.ink.withAlphaComponent(0.2).setFill()
                    CGRect(x: cell.minX - 0.5, y: cell.minY + 3, width: 1, height: cell.height - 6).fill()
                }
            }
            guard tab.current, state.row.count > 1 else { continue }
            add(mark, .close(tab.id), slop: 6) { _ in
                me.ink.setFill()
                NSBezierPath(ovalIn: mark.insetBy(dx: 1.2, dy: 1.2)).fill()
                me.symbol("xmark", in: mark, size: 7, weight: .heavy, color: me.dark ? .black : .white)
            }
        }
    }

    private mutating func bottomPill() {
        let page = layout.page
        let me = self
        if covered, state.draft == nil { return }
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
        // While an address is typed the field rides on the keyboard.
        let rest = page.maxY - 82.5
        let y = board?.address == true ? rest + (grid.bar(board!).minY - rest) * state.rise : rest
        addressField(CGRect(x: page.minX + 23.5, y: y, width: page.width - 47, height: 49))
    }

    private mutating func addressField(_ rect: CGRect, inset: CGFloat = 52) {
        let me = self
        let editing = state.draft != nil
        let reload = CGRect(x: rect.maxX - 46, y: rect.minY, width: 46, height: rect.height)
        let box = rect.insetBy(dx: 20, dy: 0)
        if editing { draftBox = box }
        add(rect, .address) { pressed in
            me.glass(rect, radius: rect.height / 2, pressed: pressed && !editing, solid: true)
            if me.state.loading {
                NSGraphicsContext.saveGraphicsState()
                NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).addClip()
                NSColor.systemBlue.setFill()
                CGRect(x: rect.minX, y: rect.maxY - 2.5, width: rect.width * max(0.06, me.state.progress), height: 2.5).fill()
                NSGraphicsContext.restoreGraphicsState()
            }
            if let draft = me.state.draft {
                me.drawDraft(draft, in: box)
            } else {
                // Three lines, the last one shorter.
                me.ink.setFill()
                for (offset, width) in [(-5.0, 16.5), (0, 16.5), (5, 11.5)] {
                    NSBezierPath(roundedRect: CGRect(x: rect.minX + 16, y: rect.midY + offset - 0.9, width: width, height: 1.8), xRadius: 0.9, yRadius: 0.9).fill()
                }
                let empty = me.state.url.isEmpty
                let label = rect.insetBy(dx: inset, dy: 0).offsetBy(dx: me.state.slide, dy: 0)
                NSGraphicsContext.saveGraphicsState()
                if me.state.slide != 0 { NSBezierPath(rect: rect.insetBy(dx: min(inset, 46), dy: 0)).addClip() }
                me.text(empty ? "Search or enter website name" : Self.shortAddress(me.state.url), in: label,
                        size: 17, color: empty ? me.ink.withAlphaComponent(0.4) : nil)
                if me.state.slide > 0, let before = me.state.before { me.text(before, in: label.offsetBy(dx: -rect.width, dy: 0), size: 17) }
                if me.state.slide < 0, let after = me.state.after { me.text(after, in: label.offsetBy(dx: rect.width, dy: 0), size: 17) }
                NSGraphicsContext.restoreGraphicsState()
            }
        }
        guard !editing, !state.url.isEmpty else { return }
        add(reload, state.loading ? .stop : .reload, slop: 0) { pressed in
            me.symbol(me.state.loading ? "xmark" : "arrow.clockwise", in: reload.offsetBy(dx: -3, dy: 0), size: 16,
                      color: pressed ? me.ink.withAlphaComponent(0.4) : nil)
        }
    }

    private mutating func tabBar(_ bar: CGRect) {
        let me = self
        if layout.minimised, state.draft == nil, state.tabs == nil {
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
        // Everything is centred on the camera, which the ring goes round.
        let y: CGFloat = 26, height: CGFloat = 44, middle: CGFloat = 48
        let tools = CGRect(x: bar.maxX - 232.5, y: y, width: 89, height: height)
        let plus = CGRect(x: tools.minX, y: y, width: 44.5, height: height)
        add(tools) { _ in me.glass(tools, radius: height / 2) }
        tabsButton(CGRect(x: tools.midX, y: y, width: 44.5, height: height))
        add(plus, .newTab, slop: 0) { pressed in me.symbol("plus", in: plus, size: 19, color: pressed ? me.ink.withAlphaComponent(0.4) : nil) }
        add(CGRect(x: bar.maxX - 125, y: y, width: 100, height: height)) { _ in
            me.text(me.state.time, in: CGRect(x: bar.maxX - 124, y: y, width: 50, height: height), size: 16, weight: .semibold)
            me.ring(CGPoint(x: bar.maxX - 47.5, y: middle), radius: 19)
        }
        guard state.tabs == nil else { return }
        if state.canGoForward {
            let pair = CGRect(x: 15.5, y: y, width: 89, height: height)
            add(pair) { _ in me.glass(pair, radius: height / 2) }
            for (x, name, action, enabled) in [(pair.minX, "chevron.left", Action.back, state.canGoBack), (pair.midX, "chevron.right", .forward, true)] {
                let rect = CGRect(x: x, y: y, width: pair.width / 2, height: height)
                add(rect, enabled ? action : nil, slop: 0) { pressed in
                    me.symbol(name, in: rect, size: 19, color: enabled && !pressed ? nil : me.ink.withAlphaComponent(enabled ? 0.4 : 0.28))
                }
            }
        } else {
            round(CGPoint(x: 38, y: middle), "chevron.left", .back, enabled: state.canGoBack, size: height)
        }
        // Only for show: there are no bookmarks here.
        let book = CGPoint(x: state.canGoForward ? 138 : 94, y: middle)
        round(book, "book", nil, size: height)

        let left = book.x + 36, right = tools.minX - 14, width = min(360, right - left)
        let centre = min(max(bar.midX, left + width / 2), right - width / 2)
        addressField(CGRect(x: centre - width / 2, y: y, width: width, height: height))
        if bar.height > ScreenLayout.tallBar { tabRow(CGRect(x: 16, y: 80, width: bar.width - 32, height: 36)) }
    }

    /// Slides in with the finger and fills in once letting go will navigate.
    private mutating func edgeArrow() {
        let me = self, back = state.edge > 0
        let reach = min(1, abs(state.edge) / PhoneScreen.edgeCommit)
        let x = back ? layout.page.minX - 24 + reach * 56 : layout.page.maxX + 24 - reach * 56
        let rect = CGRect(x: x - 22, y: seen.midY - 22, width: 44, height: 44)
        add(rect) { _ in
            me.glass(rect, radius: 22)
            if reach == 1 { NSColor.systemBlue.setFill(); NSBezierPath(ovalIn: rect).fill() }
            me.symbol(back ? "chevron.left" : "chevron.right", in: rect, size: 19, weight: .semibold,
                      color: reach == 1 ? .white : me.ink.withAlphaComponent(0.35 + reach * 0.4))
        }
    }

    /// How wide the address bar is, which is how far a swipe travels to the next tab.
    var addressWidth: CGFloat { items.first { $0.action == .address }?.rect.width ?? 300 }

    private mutating func tabsButton(_ rect: CGRect) {
        let me = self, open = state.tabs != nil
        add(rect, open ? .done : .tabs, slop: 0) { pressed in
            me.symbol(open ? "checkmark" : "square.on.square", in: rect, size: 18, weight: open ? .medium : .regular,
                      color: pressed ? me.ink.withAlphaComponent(0.4) : nil)
        }
    }

    private var backdrop: NSColor { dark ? NSColor(white: 0.11, alpha: 1) : NSColor(white: 0.95, alpha: 1) }

    /// The part of the page that is on the glass.
    private var seen: CGRect { layout.page.intersection(CGRect(origin: .zero, size: layout.size)) }

    private mutating func blankPage() {
        let me = self, area = seen
        let middle = (area.minY + (keyboardTop ?? area.maxY)) / 2
        // Touching the page puts the keyboard away, as it does on a website.
        add(area, state.draft == nil ? nil : .dismiss, slop: 0) { _ in
            me.backdrop.setFill()
            area.fill()
            me.symbol("safari", in: CGRect(x: area.midX, y: middle - 22, width: 0, height: 0), size: 46, weight: .light, color: .gray)
            me.text("Start Page", in: CGRect(x: area.minX, y: middle + 18, width: area.width, height: 24), size: 15, weight: .medium, color: .gray)
        }
    }

    /// Every open tab as a card, scrolling under Safari's controls.
    private mutating func overview() {
        guard let cards = state.tabs else { return }
        let me = self, all = CGRect(origin: .zero, size: layout.size)
        // The row of tabs gives way to their cards.
        let area = layout.display == .inner && layout.topBar != nil
            ? all.divided(atDistance: min(seen.minY, ScreenLayout.tallBar), from: .minYEdge).remainder : seen
        add(all, slop: 0) { _ in me.backdrop.setFill(); all.fill() }

        let margin: CGFloat = area.width > 600 ? 40 : 18, gap: CGFloat = area.width > 600 ? 20 : 14
        let columns = max(2, Int((area.width - margin * 2 + gap) / (area.width > 600 ? 215 : 190)))
        let width = (area.width - margin * 2 - gap * CGFloat(columns - 1)) / CGFloat(columns)
        let height = width * (layout.size.width > layout.size.height ? 0.8 : 1.25), caption: CGFloat = 30
        let header: CGFloat = area.minY > 0 ? 44 : 64
        let rows = (cards.count + columns - 1) / columns
        overflow = max(0, header + CGFloat(rows) * (height + caption + gap) + 16 - area.height)
        scrolled = min(overflow, max(0, state.tabScroll))
        let top = area.minY + header - scrolled

        let clipped: (@escaping () -> Void) -> Void = { draw in
            NSGraphicsContext.saveGraphicsState()
            area.clip()
            draw()
            NSGraphicsContext.restoreGraphicsState()
        }
        add(CGRect(x: area.minX, y: top - header, width: area.width, height: header)) { _ in
            clipped {
                me.text(cards.count == 1 ? "1 Tab" : "\(cards.count) Tabs",
                        in: CGRect(x: area.minX, y: top - 40, width: area.width, height: 28), size: 20, weight: .bold)
            }
        }
        for (index, card) in cards.enumerated() {
            let rect = CGRect(x: area.minX + margin + CGFloat(index % columns) * (width + gap),
                              y: top + CGFloat(index / columns) * (height + caption + gap), width: width, height: height)
            let whole = CGRect(x: rect.minX, y: rect.minY, width: width, height: height + caption).intersection(area)
            guard !whole.isEmpty else { continue }
            add(whole, .select(card.id), slop: 0) { pressed in clipped { me.draw(card, in: rect, pressed: pressed) } }
            let cross = CGRect(x: rect.maxX - 34, y: rect.minY + 6, width: 28, height: 28)
            guard area.contains(CGPoint(x: cross.midX, y: cross.midY)) else { continue }
            add(cross, .close(card.id), slop: 5) { pressed in
                clipped {
                    NSColor(white: pressed ? 0.45 : 0.2, alpha: 0.72).setFill()
                    NSBezierPath(ovalIn: cross).fill()
                    me.symbol("xmark", in: cross, size: 12, weight: .bold, color: .white)
                }
            }
        }
    }

    private func draw(_ card: Card, in rect: CGRect, pressed: Bool) {
        let path = NSBezierPath(roundedRect: rect, xRadius: 16, yRadius: 16)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = .black.withAlphaComponent(dark ? 0.5 : 0.16)
        shadow.shadowBlurRadius = 14
        shadow.shadowOffset = CGSize(width: 0, height: -3)
        shadow.set()
        (dark && card.picture == nil ? NSColor(white: 0.2, alpha: 1) : .white).setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        if let picture = card.picture {
            // Fill the card from the top of the page.
            let scale = max(rect.width / CGFloat(picture.width), rect.height / CGFloat(picture.height))
            let size = CGSize(width: CGFloat(picture.width) * scale, height: CGFloat(picture.height) * scale)
            NSImage(cgImage: picture, size: size).draw(in: CGRect(x: rect.midX - size.width / 2, y: rect.minY, width: size.width, height: size.height),
                                                      from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        } else {
            symbol("safari", in: rect, size: 34, weight: .light, color: .gray)
        }
        if pressed {
            NSColor.black.withAlphaComponent(0.18).setFill()
            rect.fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        let ring = NSBezierPath(roundedRect: rect.insetBy(dx: card.current ? -2 : 0.25, dy: card.current ? -2 : 0.25), xRadius: 17, yRadius: 17)
        ring.lineWidth = card.current ? 3 : 0.5
        (card.current ? NSColor.systemBlue : ink.withAlphaComponent(0.15)).setStroke()
        ring.stroke()
        text(card.title, in: CGRect(x: rect.minX + 4, y: rect.maxY + 5, width: rect.width - 8, height: 22), size: 13, weight: .medium)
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
}
