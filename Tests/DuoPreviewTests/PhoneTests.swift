import AppKit
import DuoIPC
import SceneKit
import Testing
@testable import DuoPreview

/// Drives the whole app with Mac mouse events, the way a person does.
@MainActor
@Suite(.serialized)
struct PhoneTests {
    private func ready() async throws -> Simulator {
        _ = NSApplication.shared
        let simulator = try Simulator(assets: Assets.locate())
        simulator.drive(true)
        simulator.window.setFrameOrigin(CGPoint(x: 40, y: 40))
        simulator.window.orderBack(nil)
        try await simulator.waitForPage()
        return simulator
    }

    private func press(_ simulator: Simulator, _ view: NSView, _ point: CGPoint) async throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                                                        windowNumber: simulator.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            type == .leftMouseDown ? view.mouseDown(with: event) : view.mouseUp(with: event)
            try await Task.sleep(for: .milliseconds(60))
        }
        try await Task.sleep(for: .milliseconds(200))
    }

    @Test func clicksReachThePageOnBentGlass() async throws {
        let simulator = try await ready()
        defer { simulator.window.close() }
        simulator.setAngle(120, live: false)
        try await simulator.waitForPose()
        _ = try await simulator.site.evaluateJavaScript("addEventListener('click', e => window.hit = [e.clientX, e.clientY, e.isTrusted]); 1")
        // A point on the half that stays still, so its place on screen is simple to work out.
        let layout = simulator.phone.layout, target = CGPoint(x: 700, y: 300)
        let onStage = simulator.stage.projectPoint(simulator.device.corner(.inner, u: target.x / layout.size.width,
                                                                           v: (target.y + layout.page.minY) / layout.size.height))
        try await press(simulator, simulator.stage, CGPoint(x: onStage.x, y: onStage.y))
        for _ in 0..<60 {
            if try await simulator.site.evaluateJavaScript("!!window.hit") as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let hit = try #require(try await simulator.site.evaluateJavaScript("window.hit") as? [Any])
        #expect(abs((hit[0] as! Double) - target.x) <= 2 && abs((hit[1] as! Double) - target.y) <= 2, "landed at \(hit)")
        #expect(hit[2] as? Bool == true)
    }

    @Test func onlyTheBackdropTurnsThePhone() async throws {
        let simulator = try await ready()
        defer { simulator.window.close() }
        let window = simulator.window, stage = simulator.stage
        func drag(from start: CGPoint) throws {
            for (type, dx) in [(NSEvent.EventType.leftMouseDown, 0.0), (.leftMouseDragged, 40), (.leftMouseUp, 40)] {
                let cg = try #require(CGEvent(mouseEventSource: nil, mouseType: type == .leftMouseDown ? .leftMouseDown : type == .leftMouseUp ? .leftMouseUp : .leftMouseDragged,
                                              mouseCursorPosition: .zero, mouseButton: .left))
                cg.setIntegerValueField(.mouseEventDeltaX, value: Int64(dx))
                // Events made this way have no window, so their location is read as a window position.
                cg.location = CGPoint(x: start.x + dx, y: (NSScreen.screens.first?.frame.height ?? 0) - start.y)
                let event = try #require(NSEvent(cgEvent: cg))
                switch type {
                case .leftMouseDown: stage.mouseDown(with: event)
                case .leftMouseDragged: stage.mouseDragged(with: event)
                default: stage.mouseUp(with: event)
                }
            }
        }
        #expect(window.contentLayoutRect.maxY < window.frame.height, "there is a title bar over the stage")
        try drag(from: CGPoint(x: 300, y: window.contentLayoutRect.maxY + 8))
        #expect(!simulator.orbited)
        try drag(from: CGPoint(x: 20, y: 300))
        #expect(simulator.orbited)
    }

    @Test func addressIsTypedOnThePhone() async throws {
        let simulator = try await ready()
        defer { simulator.window.close() }
        let phone = simulator.phone
        func tap(_ x: CGFloat, _ y: CGFloat) { phone.touchDown(CGPoint(x: x, y: y)); phone.touchUp(CGPoint(x: x, y: y)) }
        tap(190, 622)
        #expect(phone.chromeState.draft == "duo://demo")
        #expect(phone.chromeState.keyboard != nil)
        let key = try #require(phone.chrome.items.first { $0.action == .key("q") })
        tap(key.rect.midX, key.rect.midY)
        #expect(phone.chromeState.draft == "q")
        phone.insertText("w", replacementRange: NSRange())
        #expect(phone.chromeState.draft == "qw")
        phone.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        #expect(phone.chromeState.draft == nil && phone.chromeState.keyboard == nil)
        #expect(simulator.url == "duo://demo")
    }

    @Test(arguments: [0.0, 180])
    func pagesStopAtTheirEnds(_ angle: Double) async throws {
        let simulator = try await ready()
        defer { simulator.window.close() }
        simulator.setAngle(angle, live: false)
        try await simulator.waitForPose()
        _ = try await simulator.site.evaluateJavaScript("document.body.innerHTML = '<div style=\"height:2000px\"></div>'; 1")
        let phone = simulator.phone, middle = CGPoint(x: phone.layout.page.midX, y: 300)
        func drag(_ dy: CGFloat) async throws -> Double {
            phone.touchDown(middle)
            for step in 1...12 {
                phone.touchMoved(CGPoint(x: middle.x, y: middle.y + dy * CGFloat(step) / 12))
                try await Task.sleep(for: .milliseconds(12))
            }
            phone.touchUp(CGPoint(x: middle.x, y: middle.y + dy))
            try await Task.sleep(for: .seconds(1))
            return try await simulator.site.evaluateJavaScript("scrollY") as? Double ?? .nan
        }
        #expect(try await drag(180) == 0)
        #expect(try await drag(-180) > 100)
        _ = try await drag(220)
        #expect(try await drag(220) == 0)
    }

    /// Areas that scroll inside a page used to stay pulled down after a flick back to the top.
    @Test func innerAreasStopAtTheirEnds() async throws {
        let simulator = try await ready()
        defer { simulator.window.close() }
        let phone = simulator.phone, site = simulator.site
        _ = try await site.evaluateJavaScript("""
            document.body.innerHTML = '<div id=area style="height:300px;overflow-y:auto"><div style="height:2000px"></div></div><div style="height:3000px"></div>';
            window.lowest = 0; const area = document.getElementById('area');
            area.addEventListener('scroll', () => lowest = Math.min(lowest, area.scrollTop)); 1
            """)
        func number(_ script: String) async throws -> Double { try await site.evaluateJavaScript(script) as? Double ?? .nan }
        func flick(_ dy: CGFloat) async throws {
            let start = CGPoint(x: 150, y: dy > 0 ? 60 : 280)
            phone.touchDown(start)
            for step in 1...10 {
                phone.touchMoved(CGPoint(x: start.x, y: start.y + dy * CGFloat(step) / 10))
                try await Task.sleep(for: .milliseconds(10))
            }
            phone.touchUp(CGPoint(x: start.x, y: start.y + dy))
            try await Task.sleep(for: .milliseconds(150))
        }
        try await flick(-200)
        try await Task.sleep(for: .milliseconds(800))
        #expect(try await number("area.scrollTop") > 100)
        for _ in 0..<5 { try await flick(220) }
        try await Task.sleep(for: .seconds(1))
        #expect(try await number("area.scrollTop") == 0)
        #expect(try await number("lowest") == 0, "it went past the top")
        // At its end, the page around it scrolls instead.
        _ = try await site.evaluateJavaScript("area.scrollTop = 5000; 1")
        try await Task.sleep(for: .milliseconds(500))
        var moved: [Double] = []
        for _ in 0..<2 {
            try await flick(-200)
            try await Task.sleep(for: .seconds(1))
            moved.append(try await number("scrollY"))
        }
        #expect(moved[1] > 50, "\(moved)")
    }

    /// Two fingers on the trackpad, sent through the window as macOS does, so an area inside the page has to be found by position.
    @Test(arguments: [0.0, 180, 110])
    func trackpadScrollsWhatIsUnderIt(_ angle: Double) async throws {
        let simulator = try await ready()
        defer { simulator.window.close() }
        simulator.setAngle(angle, live: false)
        try await simulator.waitForPose()
        let phone = simulator.phone, site = simulator.site, window = simulator.window, stage = simulator.stage
        _ = try await site.evaluateJavaScript("""
            document.body.innerHTML = '<div id=area style="position:fixed;inset:0;overflow-y:auto"><div style="height:4000px"></div></div>';
            window.at = null; addEventListener('wheel', event => at = [event.clientX, event.clientY], {passive: true}); 1
            """)
        try await Task.sleep(for: .milliseconds(400))
        // Somewhere on the page, in the window and on the phone.
        let bounds = stage.bounds, page = phone.layout.page.insetBy(dx: 60, dy: 60)
        var found: (window: CGPoint, phone: CGPoint)?
        for y in stride(from: bounds.midY + 100, to: bounds.midY - 200, by: -10) where found == nil {
            let point = CGPoint(x: bounds.midX - 60, y: y)
            if let glass = simulator.glassPoint(point), page.contains(glass) { found = (stage.convert(point, to: nil), glass) }
        }
        let target = try #require(found)
        typealias Place = @convention(c) (CGEvent, CGPoint) -> Void
        let place = unsafeBitCast(try #require(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGEventSetWindowLocation")), to: Place.self)
        func send(_ dy: Int32, phase: Int64) throws {
            let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: 0, wheel3: 0))
            event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            for field in [51, 91, 92] { event.setIntegerValueField(CGEventField(rawValue: UInt32(field))!, value: Int64(window.windowNumber)) }
            place(event, CGPoint(x: target.window.x, y: window.frame.height - target.window.y))
            let sent = try #require(NSEvent(cgEvent: event))
            #expect(sent.window === window && abs(sent.locationInWindow.y - target.window.y) < 1)
            window.sendEvent(sent)
        }
        try send(-2, phase: 1)
        for _ in 0..<12 {
            try await Task.sleep(for: .milliseconds(8))
            try send(-20, phase: 2)
        }
        try send(0, phase: 4)
        try await Task.sleep(for: .milliseconds(400))
        #expect(try await site.evaluateJavaScript("document.getElementById('area').scrollTop") as? Double ?? 0 > 150)
        let at = try #require(try await site.evaluateJavaScript("at") as? [Double], "the page heard no wheel")
        #expect(abs(at[0] - (target.phone.x - phone.layout.page.minX)) < 3 && abs(at[1] - (target.phone.y - phone.layout.page.minY)) < 3, "\(at) for \(target.phone)")
    }

    /// SceneKit measures in a stale buffer while a window edge is dragged, which once left the page beside the phone.
    @Test(arguments: [false, true])
    func pageStaysOnTheGlassWhileResizing(_ turned: Bool) async throws {
        let simulator = try await ready()
        let window = simulator.window, stage = simulator.stage, phone = simulator.phone
        defer { window.close() }
        window.setFrame(CGRect(x: 60, y: 60, width: 1000, height: 860), display: true)
        simulator.setAngle(180, live: false)
        simulator.turn(turned)
        try await simulator.waitForPose()
        try await Task.sleep(for: .milliseconds(300))
        let start = NSSelectorFromString("_startLiveResize"), end = NSSelectorFromString("_endLiveResize")
        try #require(window.responds(to: start) && window.responds(to: end))
        window.perform(start)
        for step in 1...20 {
            window.setFrame(CGRect(x: 60, y: 60, width: 1000 - 12 * Double(step), height: 860 - 13 * Double(step)), display: true)
            try await Task.sleep(for: .milliseconds(12))
            #expect(stage.inLiveResize && stage.bounds.contains(phone.frame), "\(phone.frame) in \(stage.bounds)")
            // A touch in the middle of the page still lands in the middle of the screen.
            let middle = try #require(simulator.glassPoint(CGPoint(x: phone.frame.midX, y: phone.frame.midY)))
            #expect(abs(middle.x - phone.layout.size.width / 2) < 2 && abs(middle.y - phone.layout.size.height / 2) < 2, "\(middle)")
        }
        window.perform(end)
        try await Task.sleep(for: .milliseconds(400))
        // At rest, SceneKit can be trusted to say where the glass is.
        let ends = [(0.0, 0.0), (1.0, 1.0)].map { stage.projectPoint(simulator.device.corner(.inner, u: $0.0, v: $0.1)) }
        let glass = CGRect(x: min(ends[0].x, ends[1].x), y: min(ends[0].y, ends[1].y), width: abs(ends[0].x - ends[1].x), height: abs(ends[0].y - ends[1].y))
        #expect(abs(phone.frame.minX - glass.minX) < 1 && abs(phone.frame.minY - glass.minY) < 1
            && abs(phone.frame.width - glass.width) < 1 && abs(phone.frame.height - glass.height) < 1, "\(phone.frame), glass \(glass)")
    }

    /// Every key here goes through the phone's own key handling, as from a real keyboard.
    @Test(arguments: [0.0, 180, 110])
    func addressIsEditedLikeAnyTextField(_ angle: Double) async throws {
        let simulator = try await ready(), phone = simulator.phone, window = simulator.window
        let board = NSPasteboard.general
        let kept = (board.pasteboardItems ?? []).map { item in item.types.compactMap { type in item.data(forType: type).map { (type, $0) } } }
        defer {
            window.close()
            board.clearContents()
            board.writeObjects(kept.map { saved in
                let item = NSPasteboardItem()
                for (type, data) in saved { item.setData(data, forType: type) }
                return item
            })
        }
        simulator.setAngle(angle, live: false)
        try await simulator.waitForPose()
        let field = try #require(phone.chrome.items.first { $0.action == .address }).rect
        phone.touchDown(CGPoint(x: field.midX, y: field.midY))
        phone.touchUp(CGPoint(x: field.midX, y: field.midY))
        #expect(window.firstResponder === phone)
        try await Task.sleep(for: .milliseconds(700)) // The field rides up with the keyboard.
        func key(_ code: UInt16, _ text: String, _ flags: NSEvent.ModifierFlags = []) throws {
            phone.keyDown(with: try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                                                              context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)))
        }
        func left(_ flags: NSEvent.ModifierFlags) throws { try key(123, "\u{F702}", flags.union([.function, .numericPad])) }
        func right(_ flags: NSEvent.ModifierFlags) throws { try key(124, "\u{F703}", flags.union([.function, .numericPad])) }
        var state: ScreenChrome.State { phone.chromeState }
        func menu(_ name: String) { #expect(window.firstResponder?.tryToPerform(Selector((name)), with: nil) == true, "\(name)") }

        let long = "localhost:3000/dashboard/usage?planRange=last24Hours&section=snapshots&filter=everything&page=twelve&sort=newest&direction=descending"
        let count = (long as NSString).length
        board.clearContents()
        board.setString(long + "\n", forType: .string)
        menu("paste:")
        #expect(state.draft == long && state.draftSelection == NSRange(location: count, length: 0))
        #expect(state.draftScroll > 0, "the end is in view")

        try left(.command)
        #expect(state.draftSelection.location == 0 && state.draftScroll == 0)
        try right(.option)
        #expect((1..<count).contains(state.draftSelection.location))
        try right([.option, .shift])
        #expect(state.draftSelection.length > 0)
        try right(.command)
        #expect(state.draftSelection == NSRange(location: count, length: 0) && state.draftScroll > 0)
        try left([])
        try await Task.sleep(for: .milliseconds(50)) // Undo goes back one event at a time.
        phone.insertText("X", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(state.draft == String(long.dropLast()) + "X" + "g")
        try await Task.sleep(for: .milliseconds(50))
        menu("undo:")
        #expect(state.draft == long)
        menu("redo:")
        #expect(state.draft != long)

        menu("selectAll:")
        #expect(state.draftSelection.length == count + 1)
        menu("copy:")
        #expect(board.string(forType: .string) == state.draft)
        menu("cut:")
        #expect(state.draft == "")
        menu("paste:")
        #expect(state.draft?.count == count + 1)
        try key(51, "\u{7F}", .option)
        #expect(state.draft?.hasSuffix("direction=") == true, "\(state.draft ?? "")")
        #expect(state.draftScroll <= phone.chrome.draftOverflow)

        // A finger moves the text along, and so do two on the trackpad.
        let box = try #require(phone.chrome.draftBox), before = state.draftScroll, caret = state.draftSelection
        phone.touchDown(CGPoint(x: box.minX + 40, y: box.midY))
        for x in stride(from: 50.0, through: 140, by: 10) { phone.touchMoved(CGPoint(x: box.minX + x, y: box.midY)) }
        phone.touchUp(CGPoint(x: box.minX + 140, y: box.midY))
        #expect(abs(before - state.draftScroll - 100) < 1 && state.draftSelection == caret)
        let wheel = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: 5000, wheel3: 0).flatMap { NSEvent(cgEvent: $0) })
        phone.scroll(with: wheel, at: CGPoint(x: box.midX, y: box.midY))
        #expect(state.draftScroll == 0)

        // Tapping puts the caret under the finger, and twice picks the word.
        let spot = CGPoint(x: box.minX + ScreenChrome.draftOffset(long, 4) + 0.5, y: box.midY)
        phone.touchDown(spot)
        phone.touchUp(spot)
        #expect(state.draftSelection == NSRange(location: 4, length: 0))
        phone.touchDown(spot)
        phone.touchUp(spot, clicks: 2)
        #expect(state.draftSelection == NSRange(location: 0, length: 9), "\(state.draftSelection)")
    }

    /// Sites enlarge fields and drop hover effects for fingers, and the Mac's engine only knows about mice.
    @Test func mediaQueriesAnswerForAFinger() async throws {
        let simulator = try await ready()
        defer { simulator.window.close() }
        let found = try await simulator.site.callAsyncJavaScript("""
            const css = name => `@layer x { @media (width > 1px) { @media (pointer: coarse) { ${name} { color: rgb(1, 1, 1) } } } }
                @media (hover: hover), (any-pointer: fine) { ${name} { color: rgb(2, 2, 2) } }
                @media not all and (hover) { ${name} { outline-style: dashed } }`;
            const add = (root, name) => { const item = document.createElement(name); root.append(item); return item; };
            const items = ['x-style', 'x-link', 'x-rule', 'x-adopted', 'x-text'].map(name => add(document.body, name));
            const style = document.createElement('style'); style.textContent = css('x-style'); document.head.append(style);
            const link = document.createElement('link'); link.rel = 'stylesheet'; link.href = URL.createObjectURL(new Blob([css('x-link')], {type: 'text/css'}));
            const loaded = new Promise(done => link.onload = done); document.head.append(link);
            const empty = document.createElement('style'); document.head.append(empty);
            for (const rule of css('x-rule').split(/\\n\\s*/)) empty.sheet.insertRule(rule, empty.sheet.cssRules.length);
            const sheet = new CSSStyleSheet(); sheet.replaceSync(css('x-adopted')); document.adoptedStyleSheets = [sheet];
            const late = document.createElement('style'); late.append(''); document.head.append(late);
            const host = add(document.body, 'div'), root = host.attachShadow({mode: 'closed'});
            const inner = add(root, 'x-shadow'), hidden = document.createElement('style'); hidden.textContent = css('x-shadow'); root.append(hidden);
            await loaded;
            late.firstChild.data = css('x-text');
            await new Promise(done => setTimeout(done, 50));
            const wrong = [...items, inner].filter(item => getComputedStyle(item).color !== 'rgb(1, 1, 1)' || getComputedStyle(item).outlineStyle !== 'dashed')
                .map(item => item.localName + ' ' + getComputedStyle(item).color + ' ' + getComputedStyle(item).outlineStyle);
            const is = query => matchMedia(query).matches;
            if (!is('(pointer: coarse)') || !is('(any-pointer:coarse) and (hover: none)') || !is('(pointer)')) wrong.push('coarse');
            if (is('(pointer: fine)') || is('(hover: hover)') || is('(any-hover)') || is('(max-width: 1px)')) wrong.push('fine');
            if (matchMedia('(pointer: coarse)').media !== '(pointer: coarse)') wrong.push('media');
            return wrong.join(', ');
            """, contentWorld: .page) as? String
        #expect(found == "")
    }

    @Test func pageStateSurvivesFolding() async throws {
        let simulator = try await ready()
        defer { simulator.window.close() }
        _ = try await simulator.site.evaluateJavaScript("window.marker = 'same page'; document.querySelector('#message').value = 'kept'; 1")
        for angle in [180.0, 90, 0] {
            simulator.setAngle(angle, live: false)
            try await simulator.waitForPose()
            let inner = try await simulator.site.evaluateJavaScript("[innerWidth, innerHeight]") as? [Double]
            let viewport = simulator.phone.layout.viewport
            let wanted: [Double] = [Double(viewport.width), Double(viewport.height)]
            #expect(inner == wanted, "page says \(inner ?? []), layout says \(wanted)")
        }
        #expect(try await simulator.site.evaluateJavaScript("window.marker + document.querySelector('#message').value") as? String == "same pagekept")
    }

    /// Clicks go through the window, because that is where macOS decides which view gets the keyboard.
    @Test(arguments: [180.0, 120])
    func onScreenKeysKeepTheFieldFocused(_ angle: Double) async throws {
        let simulator = try await ready()
        defer { simulator.window.close() }
        simulator.setAngle(angle, live: false)
        try await simulator.waitForPose()
        let phone = simulator.phone, stage = simulator.stage
        _ = await simulator.handle(Request(command: "tap", arguments: ["#message"]))
        try await Task.sleep(for: .milliseconds(300))
        #expect(simulator.window.firstResponder === simulator.site)
        _ = try await simulator.site.evaluateJavaScript("""
            window.lost = []; addEventListener('blur', () => lost.push('window'));
            document.querySelector('#message').addEventListener('blur', () => lost.push('field')); 1
            """)
        for letter in ["s", "e", "l", "a", "m"] {
            let key = try #require(phone.chrome.items.first { if case .key(let k)? = $0.action { k.lowercased() == letter } else { false } })
            let size = phone.layout.size, center = CGPoint(x: key.rect.midX, y: key.rect.midY)
            let place: CGPoint
            if angle == 180 {
                place = phone.convert(CGPoint(x: center.x / size.width * phone.bounds.width, y: center.y / size.height * phone.bounds.height), to: nil)
            } else {
                // Search the stage for the spot that shows this key, which holds on either half of the bent glass.
                var best = (CGFloat.infinity, CGPoint.zero)
                for x in stride(from: 0, to: stage.bounds.width, by: 6) {
                    for y in stride(from: 0, to: stage.bounds.height, by: 6) {
                        guard let glass = simulator.glassPoint(CGPoint(x: x, y: y)) else { continue }
                        let distance = hypot(glass.x - center.x, glass.y - center.y)
                        if distance < best.0 { best = (distance, CGPoint(x: x, y: y)) }
                    }
                }
                place = stage.convert(best.1, to: nil)
            }
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                simulator.window.sendEvent(try #require(NSEvent.mouseEvent(
                    with: type, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: simulator.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
                try await Task.sleep(for: .milliseconds(30))
            }
            #expect(simulator.window.firstResponder === simulator.site, "lost to \(String(describing: simulator.window.firstResponder))")
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(try await simulator.site.evaluateJavaScript("lost.join()") as? String == "")
        let typed = try await simulator.site.evaluateJavaScript("document.querySelector('#message').value") as? String
        #expect(typed?.lowercased() == "selam", "typed \(typed ?? "nothing")")
        #expect(phone.chromeState.keyboard != nil)
    }
}
