import AppKit
import DuoIPC
import Testing
@testable import DuoPreview

@MainActor
@Suite(.serialized)
struct KeyboardTests {
    static let layouts = [
        ScreenLayout(display: .cover, landscape: false, split: false, minimised: false),
        ScreenLayout(display: .cover, landscape: true, split: false, minimised: false),
        ScreenLayout(display: .inner, landscape: false, split: false, minimised: false),
        ScreenLayout(display: .inner, landscape: true, split: false, minimised: false),
        ScreenLayout(display: .main, landscape: false, split: false, minimised: false),
        ScreenLayout(display: .main, landscape: true, split: false, minimised: true),
    ]

    private func chrome(_ layout: ScreenLayout, _ board: Keyboard, pressed: ScreenChrome.Action? = nil, rise: CGFloat = 1) -> ScreenChrome {
        var state = ScreenChrome.State()
        (state.url, state.keyboard, state.pressed, state.rise) = ("http://localhost:3000", board, pressed, rise)
        return ScreenChrome(layout: layout, state: state)
    }

    /// Positions read from Safari on Apple's simulators: Q, and the return key's left edge.
    @Test func keysAreWhereAppleHasThem() throws {
        let apple: [(CGPoint, CGFloat)] = [
            (CGPoint(x: 4.7, y: 425), 394.7), (CGPoint(x: 78, y: 285), 524.3), (CGPoint(x: 16, y: 652), 566),
            (CGPoint(x: 83, y: 454), 763), (CGPoint(x: 4.7, y: 567), 291.7), (CGPoint(x: 77, y: 215), 630.7),
        ]
        for (layout, (q, enter)) in zip(Self.layouts, apple) {
            let items = chrome(layout, Keyboard()).items
            let first = try #require(items.first { $0.action == .key("q") }).rect, last = try #require(items.first { $0.action == .enter }).rect
            #expect(abs(first.minX - q.x) < 3.5 && abs(first.minY - q.y) < 1, "\(layout.name): \(first)")
            #expect(abs(last.minX - enter) < 4, "\(layout.name): \(last)")
        }
    }

    @Test func keysStayApartAndOnTheGlass() {
        let kinds: [Keyboard.Kind] = [.text, .email, .url, .webSearch, .password, .number, .phone, .numeric, .decimal]
        for layout in Self.layouts {
            for kind in kinds {
                var planes: [Keyboard.Plane] = Keyboard.firstPlane(kind) == .pad ? [.pad] : [.letters, .numbers, .symbols]
                if kind == .phone { planes.append(.padSymbols) }
                if kind == .text { planes.append(.emoji) }
                for plane in planes {
                    let keys = chrome(layout, Keyboard(kind: kind, plane: plane)).items.filter { $0.rides && $0.action != nil }.map(\.rect)
                    #expect(keys.count > 7)
                    for (index, key) in keys.enumerated() {
                        #expect(CGRect(origin: .zero, size: layout.size).insetBy(dx: -0.5, dy: -0.5).contains(key), "\(layout.name) \(kind) \(plane) \(key)")
                        for other in keys[(index + 1)...] {
                            let shared = key.intersection(other)
                            #expect(shared.isNull || shared.width < 0.5 || shared.height < 0.5, "\(layout.name) \(kind) \(plane): \(key) and \(other)")
                        }
                    }
                }
            }
        }
    }

    @Test func fieldsGetTheKeyboardSafariGivesThem() {
        func board(_ field: [String: Any]) -> Keyboard { Keyboard(field: ["capitals": "sentences", "corrects": true].merging(field) { $1 }) }
        #expect(board(["inputType": "text"]) == Keyboard(shift: .on, strip: .words(["I", "The", "I’m"])))
        #expect(board(["inputType": "text", "corrects": false]).strip == .none)
        #expect(board(["inputType": "email"]) == Keyboard(kind: .email))
        #expect(board(["inputType": "email", "login": true]).strip == .passwords)
        #expect(board(["inputType": "password", "login": true]) == Keyboard(kind: .password, strip: .passwords))
        #expect(board(["inputType": "number"]).plane == .numbers)
        #expect(board(["inputType": "tel"]).kind == .phone)
        #expect(board(["inputType": "text", "digits": true]) == Keyboard(kind: .numeric, plane: .pad))
        #expect(board(["inputType": "text", "inputMode": "decimal"]).kind == .decimal)
        #expect(board(["inputType": "text", "inputMode": "search"]).returnKey == .go)
        #expect(board(["inputType": "search", "action": true]).returnKey == .search)
        #expect(board(["inputType": "text", "action": true]).returnKey == .go)
        #expect(board(["inputType": "text", "action": true, "returnKey": "previous"]).returnKey == .plain)

        #expect(Keyboard.wantsCapital(after: "Done. ", "sentences") && !Keyboard.wantsCapital(after: "Done.", "sentences"))
        #expect(Keyboard.wantsCapital(after: "new ", "words") && !Keyboard.wantsCapital(after: "", "none"))
        #expect(Keyboard.suggestions(after: "Hello wor").first == "“wor”" && Keyboard.suggestions(after: "Hello wor").count == 3)
    }

    /// How far iOS had moved the keyboard on successive frames, from the first one well under way.
    @Test func itSlidesLikeApples() {
        let frames = [(0.0, 0.146), (0.0166, 0.288), (0.0333, 0.428), (0.05, 0.552), (0.0666, 0.656), (0.0833, 0.740), (0.1, 0.805), (0.15, 0.922), (0.2, 0.970)]
        for (time, moved) in frames { #expect(abs(Keyboard.travel(after: 0.028 + time) - moved) < 0.012, "\(time)") }
        #expect(Keyboard.travel(after: 0) == 0 && Keyboard.travel(after: Keyboard.duration) == 1)
    }

    @Test func typingOnThePhone() async throws {
        _ = NSApplication.shared
        let simulator = try Simulator(assets: Assets.locate())
        defer { simulator.window.close() }
        simulator.drive(true)
        simulator.window.orderBack(nil)
        try await simulator.waitForPage()
        let phone = simulator.phone, site = simulator.site
        func duo(_ words: String...) async -> Reply { await simulator.handle(Request(command: words[0], arguments: Array(words.dropFirst()))) }
        func tap(_ action: ScreenChrome.Action) async throws {
            let item = try #require(phone.chrome.items.last { $0.action == action }, "no \(action)")
            phone.touchDown(CGPoint(x: item.rect.midX, y: item.rect.midY))
            phone.touchUp(CGPoint(x: item.rect.midX, y: item.rect.midY))
            try await Task.sleep(for: .milliseconds(180))
        }
        func value(_ name: String) async throws -> String { try await site.evaluateJavaScript("document.getElementById('\(name)').value") as? String ?? "" }
        _ = try await site.evaluateJavaScript("""
            document.body.innerHTML = `<input id=a><form><input id=user type=email><input id=pass type=password></form><div style="height:3000px"></div><input id=low><div style="height:600px"></div>`; 1
            """)

        #expect(await duo("tap", "#a").ok)
        var rose = false
        for _ in 0..<80 where phone.chromeState.keyboard == nil || phone.chromeState.rise < 1 {
            if phone.chromeState.keyboard != nil { rose = true }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(rose && phone.chromeState.rise == 1, "it slides in, then rests")
        #expect(phone.chromeState.keyboard?.shift == .on)

        try await tap(.key("W"))
        #expect(phone.chromeState.keyboard?.shift == .off, "only the first letter is a capital")
        try await tap(.key("o"))
        guard case .words(let words)? = phone.chromeState.keyboard?.strip, words.count == 3 else { Issue.record("no suggestions"); return }
        try await tap(.suggestion(words[1]))
        #expect(try await value("a") == words[1] + " ")
        try await tap(.plane(.emoji))
        try await tap(.key("😂"))
        #expect(try await value("a") == words[1] + " 😂")
        try await tap(.plane(.letters))
        phone.onAction(.shift)
        phone.onAction(.shift)
        #expect(phone.chromeState.keyboard?.shift == .locked)
        try await tap(.key("A"))
        #expect(phone.chromeState.keyboard?.shift == .locked)

        try await tap(.nextField)
        #expect(phone.chromeState.keyboard?.kind == .email && phone.chromeState.keyboard?.strip == .passwords)
        try await tap(.nextField)
        #expect(phone.chromeState.keyboard?.kind == .password && phone.chromeState.keyboard?.strip == .passwords)

        phone.onAction(.dismiss)
        #expect(phone.chromeState.keyboard == nil && phone.chromeState.leaving != nil && phone.chrome.keyboardTop == nil)
        #expect(!phone.chrome.items.contains { $0.action == .enter }, "a leaving keyboard doesn't answer")
        for _ in 0..<80 where phone.chromeState.leaving != nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(phone.chromeState.leaving == nil)

        // A field at the foot of a long page ends up above the keyboard.
        #expect(await duo("tap", "#low").ok)
        try await Task.sleep(for: .milliseconds(700))
        let bottom = try #require(try await site.evaluateJavaScript("document.getElementById('low').getBoundingClientRect().bottom") as? Double)
        let top = try #require(phone.chrome.keyboardTop)
        let middle = try #require(try await site.evaluateJavaScript("(r => (r.top + r.bottom) / 2)(document.getElementById('low').getBoundingClientRect())") as? Double)
        let visible = Double(try #require(phone.chrome.visibleBottom) - phone.layout.page.minY)
        #expect(abs(middle - Double(phone.pan) - visible / 2) < 1.5, "\(middle - Double(phone.pan)) is not the middle of \(visible)")
        #expect(try await site.evaluateJavaScript("visualViewport.height") as? Double == visible)
        #expect(phone.shownPan == phone.pan && bottom - phone.pan + phone.layout.page.minY <= top + 0.5, "\(bottom) under \(top)")

        // A dialog that shrinks to fit keeps the field in it in sight.
        phone.onAction(.dismiss)
        _ = try await site.evaluateJavaScript("""
            document.body.innerHTML = `<div id=box style="position:fixed;top:8px;left:8px;width:300px;overflow:auto"><div style="height:420px"></div><input id=inside><div style="height:60px"></div></div>`;
            const fit = () => document.getElementById('box').style.maxHeight = visualViewport.height - 16 + 'px'; visualViewport.addEventListener('resize', fit); fit(); 1
            """)
        #expect(await duo("tap", "#inside").ok)
        try await Task.sleep(for: .milliseconds(700))
        let shown = try await site.evaluateJavaScript("(() => { const a = document.getElementById('inside').getBoundingClientRect(), b = document.getElementById('box').getBoundingClientRect(); return a.top >= b.top && a.bottom <= b.bottom })()") as? Bool
        #expect(shown == true && phone.chromeState.keyboard != nil && phone.pan == 0)
    }

    /// Read off Safari on Apple's simulator, from a dialog that fills `visualViewport.height`.
    @Test func thePageHearsHowMuchTheKeyboardLeaves() {
        let words = Keyboard(strip: .words(["I", "The", "I’m"]))
        let cover = chrome(ScreenLayout(display: .cover, landscape: false, minimised: false), words)
        #expect(abs(cover.visibleBottom! - 270) <= 1)
        let open = chrome(ScreenLayout(display: .inner, landscape: true, minimised: false, manyTabs: true), words)
        #expect(abs(open.visibleBottom! - 336.7) <= 1)
        #expect(!open.covers(CGPoint(x: 400, y: open.visibleBottom! + 2)), "the gap under it still belongs to the page")
    }

    /// Writes pictures of states that are hard to reach by hand: DUO_PICTURES=<folder> swift test
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DUO_PICTURES"] != nil))
    func pictures() throws {
        let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["DUO_PICTURES"]!)
        let words = Keyboard.Strip.words(["I", "The", "I’m"])
        let shots: [(String, ScreenChrome)] = Self.layouts.enumerated().flatMap { index, layout in [
            ("\(index)-emoji", chrome(layout, Keyboard(plane: .emoji))),
            ("\(index)-bubble", chrome(layout, Keyboard(strip: words), pressed: .key("t"))),
            ("\(index)-half", chrome(layout, Keyboard(strip: words), rise: 0.5)),
            ("\(index)-symbols", chrome(layout, Keyboard(kind: .phone, plane: .padSymbols))),
        ] }
        for (name, chrome) in shots {
            let size = chrome.layout.size
            let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8,
                                                       samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap)).cgContext
            context.translateBy(x: 0, y: size.height * 2)
            context.scaleBy(x: 2, y: -2)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            NSColor.white.setFill()
            CGRect(origin: .zero, size: size).fill()
            chrome.draw()
            try bitmap.representation(using: .png, properties: [:])?.write(to: folder.appending(path: name + ".png"))
        }
    }
}
