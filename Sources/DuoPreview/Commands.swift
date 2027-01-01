import AppKit
import DuoIPC
import WebKit

extension Simulator {
    func handle(_ request: Request) async -> Reply {
        if !NSApplication.shared.isActive { drive(true) }
        let command = request.command
        let harmless = ["state", "tabs", "dialog", "record", "quit"].contains(command)
        if !harmless, let dialog = dialogs.first { return Reply(ok: false, message: describe(dialog)) }
        var reply: Reply?
        Task {
            do {
                var arguments = request.arguments, tab = current
                if arguments.first == "--tab" {
                    guard arguments.count > 1 else { throw PreviewError("Give a tab number after --tab.") }
                    tab = try numbered(arguments[1])
                    arguments.removeFirst(2)
                    guard tab === current || ["eval", "console", "text", "inspect"].contains(command) else {
                        throw PreviewError("Only the tab on screen can do that. Run duo tab \(request.arguments[1]) first.")
                    }
                }
                reply = Reply(message: try await run(command, arguments, in: tab))
            } catch {
                let detail = (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String
                reply = Reply(ok: false, message: detail ?? error.localizedDescription)
            }
        }
        // A page that opens a dialog stops, and whatever is waiting on it would wait for ever.
        let start = ContinuousClock.now
        while reply == nil {
            if !harmless, let dialog = dialogs.first { return Reply(message: describe(dialog)) }
            if command == "eval", ContinuousClock.now - start > .seconds(30) { return Reply(ok: false, message: "The script did not finish within 30 seconds.") }
            try? await Task.sleep(for: .milliseconds(8))
        }
        if reply!.ok, !harmless, let dialog = dialogs.first { return Reply(message: describe(dialog)) }
        return reply!
    }

    private func describe(_ dialog: Dialog) -> String {
        let answers = switch dialog.kind {
        case "alert": "duo dialog accept"
        case "confirm": "duo dialog accept or duo dialog dismiss"
        default: "duo dialog accept <text> or duo dialog dismiss"
        }
        return "The page is waiting on \(dialog.kind == "alert" ? "an alert" : "a \(dialog.kind)"): “\(dialog.message)”. Run \(answers)."
    }

    /// The page in a tab, which may be behind the one on screen.
    private func page(_ tab: Tab) throws -> WKWebView {
        guard let view = tab.view else { throw PreviewError("That tab is asleep. Switch to it first.") }
        return view
    }

    private func run(_ command: String, _ arguments: [String], in tab: Tab) async throws -> String {
        func number(_ index: Int, _ range: ClosedRange<Double> = -100_000...100_000) throws -> Double {
            guard let value = Double(arguments[index]), range.contains(value) else {
                throw PreviewError("“\(arguments[index])” should be a number from \(Int(range.lowerBound)) to \(Int(range.upperBound)).")
            }
            return value
        }
        switch (command, arguments.count) {
        case ("state", 0): return try json(state())
        case ("open", 1):
            try load(arguments[0])
            try await waitForPage()
            return try json(state())
        case ("back", 0), ("forward", 0):
            guard command == "back" ? site.canGoBack : site.canGoForward else { throw PreviewError("There is no page to go \(command) to.") }
            _ = command == "back" ? site.goBack() : site.goForward()
            try await Task.sleep(for: .milliseconds(80))
            try await waitForPage()
            return try json(state())
        case ("tabs", 0): return try json(tabs.enumerated().map { index, tab in
            ["tab": index + 1, "title": tab.title, "url": tab.address, "current": tab === current, "asleep": tab.view == nil] as [String: Any]
        })
        case ("tabs", 1):
            guard ["show", "hide"].contains(arguments[0]) else { throw PreviewError("Choose show or hide.") }
            arguments[0] == "show" ? openOverview() : closeOverview()
            try await Task.sleep(for: .milliseconds(120))
        case ("tab", 1), ("tab", 2):
            switch (arguments[0], arguments.count) {
            case ("new", 1): newTab()
            case ("new", _):
                _ = try Self.resolve(arguments[1])
                newTab()
                try load(arguments[1])
            case ("close", let count): close(count == 1 ? current : try numbered(arguments[1]))
            case (let number, 1): activate(try numbered(number))
            default: throw PreviewError("Use tab <number>, tab new [url] or tab close [number].")
            }
            try await Task.sleep(for: .milliseconds(80))
            try await waitForPage()
            return try json(state())
        case ("reload", 0):
            reload()
            try await waitForPage()
            return try json(state())
        case ("wait", 0): try await waitForPage()
        case ("wait", 1): try await wait(for: arguments[0])

        case ("device", 0): return model.rawValue
        case ("device", 1):
            let names = ["iphone-duo": Model.duo, "iphone13": .iPhone13, "13": .iPhone13]
            guard let next = Model(rawValue: arguments[0].lowercased()) ?? names[arguments[0].lowercased()] else {
                throw PreviewError("Choose \(Model.allCases.map(\.rawValue).joined(separator: " or ")).")
            }
            try use(next)
            try await waitForPose()
            return try json(state())
        case ("pose", 1), ("fold", 1):
            guard model.folds else { throw PreviewError("The \(model.title) doesn't fold. Run duo device duo first.") }
            if command == "fold" {
                setAngle(try number(0, 0...180), live: false)
                try await waitForPose()
                return try json(state())
            }
            let names = ["partial": Preset.book]
            guard let preset = Preset(rawValue: arguments[0]) ?? names[arguments[0]] else {
                throw PreviewError("Choose closed, book, open or split.")
            }
            choose(preset)
            try await waitForPose()
            return try json(state())
        case ("rotate", 1):
            guard ["portrait", "landscape"].contains(arguments[0]) else { throw PreviewError("Choose portrait or landscape.") }
            orient(landscape: arguments[0] == "landscape")
            try await waitForPose()
            return try json(state())
        case ("look", 2):
            look(yaw: try number(0, -180...180), pitch: try number(1, -80...80))
            try await waitForPose()
        case ("toolbar", 1):
            guard ["expanded", "minimised", "minimized"].contains(arguments[0]) else { throw PreviewError("Choose expanded or minimised.") }
            setToolbar(minimised: arguments[0] != "expanded")

        case ("inspect", 0): 
            let found = try await page(tab).callAsyncJavaScript("return duoSite.inspect()", contentWorld: SiteBridge.world)
            return try json(found ?? [:])
        case ("text", 0): return try await page(tab).evaluateJavaScript("document.body.innerText") as? String ?? ""
        case ("eval", 1):
            // An expression first, which may await. Failing that, statements, printing the last one's value as a console does.
            let value: Any?
            do { value = try await page(tab).callAsyncJavaScript("return (\(arguments[0])\n)", contentWorld: .page) }
            catch let error as NSError where (error.userInfo["WKJavaScriptExceptionMessage"] as? String)?.hasPrefix("SyntaxError") == true {
                if arguments[0].range(of: #"\b(await|return)\b"#, options: .regularExpression) != nil {
                    value = try await page(tab).callAsyncJavaScript(arguments[0], contentWorld: .page)
                } else {
                    // In a block, so running the same thing twice doesn't declare its variables twice.
                    do { value = try await page(tab).evaluateJavaScript("{\(arguments[0])\n}", in: nil, contentWorld: .page) }
                    catch let error as WKError where error.code == .javaScriptResultTypeIsUnsupported { value = nil }
                }
            }
            guard let value, !(value is NSNull) else { return "null" }
            return try value as? String ?? json(value)
        case ("console", 1) where arguments[0] == "clear": tab.logs = []
        case ("console", 0): return tab.logs.map { "[\($0["level"]!)] \($0["message"]!)" }.joined(separator: "\n")

        case ("tap", 1):
            allowFocus()
            var spot = try await locate(arguments[0])
            if let better = spot.opens { throw PreviewError("\(arguments[0]) opens a Mac \(better == "select" ? "menu" : "file panel"). Use duo \(better) instead.") }
            if phone.chromeState.keyboard != nil, spot.covered != nil || spot.y >= visibleHeight {
                // At the foot of a page there is nothing left to scroll, so put the keyboard away first.
                dismissKeyboard()
                try await Task.sleep(for: .milliseconds(80))
                spot = try await locate(arguments[0])
            }
            if let cover = spot.covered { throw PreviewError("\(arguments[0]) is covered by \(cover).") }
            try await tap(spot.x, spot.y)
        case ("tap", 2):
            allowFocus()
            let (x, y) = (try number(0), try number(1))
            if let better = try await site.callAsyncJavaScript("return duoSite.opens(x, y)", arguments: ["x": x, "y": y], contentWorld: SiteBridge.world) as? String {
                throw PreviewError("That opens a Mac \(better == "select" ? "menu" : "file panel"). Use duo \(better) instead.")
            }
            try await tap(x, y)
        case ("hold", 1), ("hold", 2):
            allowFocus()
            let spot = try await locate(arguments[0])
            try await tap(spot.x, spot.y, for: arguments.count == 2 ? try number(1, 0...10_000) : 700)
        case ("select", 2...):
            return try await site.callAsyncJavaScript("return duoSite.choose(selector, wanted)", arguments: ["selector": arguments[0], "wanted": Array(arguments.dropFirst())],
                                                      contentWorld: SiteBridge.world) as? String ?? ""
        case ("fill", 2):
            allowFocus()
            window.makeFirstResponder(site)
            _ = try await site.callAsyncJavaScript("duoSite.fill(selector, text)", arguments: ["selector": arguments[0], "text": arguments[1]], contentWorld: SiteBridge.world)
            stir()
        case ("upload", 2...):
            let files = arguments.dropFirst().map { URL(fileURLWithPath: $0) }
            if let missing = files.first(where: { !FileManager.default.isReadableFile(atPath: $0.path) }) { throw PreviewError("There is no file at \(missing.path).") }
            upload = files
            defer { upload = nil }
            _ = try await site.callAsyncJavaScript("duoSite.pickFiles(selector)", arguments: ["selector": arguments[0]], contentWorld: SiteBridge.world)
            for _ in 0..<100 where upload != nil { try await Task.sleep(for: .milliseconds(20)) }
            guard upload == nil else { throw PreviewError("The page did not ask for a file.") }
            try await Task.sleep(for: .milliseconds(80))
        case ("dialog", 0): return dialogs.first.map(describe) ?? "No dialog is open."
        case ("dialog", 1), ("dialog", 2):
            guard let dialog = dialogs.first else { throw PreviewError("No dialog is open.") }
            guard arguments[0] == "accept" || arguments == ["dismiss"] else { throw PreviewError("Choose accept or dismiss.") }
            guard arguments.count == 1 || dialog.field != nil else { throw PreviewError("Only a prompt takes text.") }
            answer(dialog, accept: arguments[0] == "accept", text: arguments.count == 2 ? arguments[1] : nil)
            try await Task.sleep(for: .milliseconds(120))
            // Pages often ask one thing after another.
            if let next = dialogs.first, next !== dialog { return describe(next) }
        case ("focus", 1):
            allowFocus()
            window.makeFirstResponder(site)
            _ = try await site.callAsyncJavaScript("duoSite.focus(selector)", arguments: ["selector": arguments[0]], contentWorld: SiteBridge.world)
            try await Task.sleep(for: .milliseconds(120))
        case ("type", 1):
            allowFocus()
            try await type(arguments[0], isText: true)
        case ("key", 1):
            allowFocus()
            if ["Backspace", "Enter"].contains(arguments[0]) || arguments[0].count == 1 { try await type(arguments[0], isText: false) } else { try press(arguments[0]) }
            try await Task.sleep(for: .milliseconds(60))
        case ("scroll", 1): _ = try await locate(arguments[0])
        case ("scroll", 2):
            _ = try await site.callAsyncJavaScript("scrollBy({left: x, top: y, behavior: 'instant'})",
                                                   arguments: ["x": try number(0), "y": try number(1)], contentWorld: SiteBridge.world)
            try await Task.sleep(for: .milliseconds(80))
        case ("swipe", 2), ("swipe", 3):
            let ways = ["up": (0.0, -1.0), "down": (0, 1), "left": (-1, 0), "right": (1, 0)]
            guard let way = ways[arguments[1]] else { throw PreviewError("Choose up, down, left or right.") }
            allowFocus()
            let spot = try await locate(arguments[0]), far = arguments.count == 3 ? try number(2, 1...2000) : 200
            try await swipe(from: CGPoint(x: spot.x, y: spot.y), to: CGPoint(x: spot.x + way.0 * far, y: spot.y + way.1 * far))
        case ("swipe", 4):
            allowFocus()
            try await swipe(from: CGPoint(x: try number(0), y: try number(1)), to: CGPoint(x: try number(2), y: try number(3)))
        case ("passwords", _):
            let result = try await passwordsCommand(arguments)
            return try result.map { try $0 as? String ?? json($0) } ?? ""
        case ("dismiss-keyboard", 0): dismissKeyboard()
        case ("screenshot", 2):
            guard let shot = Shot(rawValue: arguments[0]), arguments[1].hasPrefix("/") else { throw PreviewError("Give a file path for the screenshot.") }
            try await capture(shot).write(to: URL(fileURLWithPath: arguments[1]), options: .atomic)
            return arguments[1]
        case ("record", 1) where arguments[0] == "start":
            try startRecording()
            await repaint()
            film()
        case ("record", 2) where arguments[0] == "start":
            guard arguments[1].hasPrefix("/"), arguments[1].lowercased().hasSuffix(".mp4") else { throw PreviewError("Give a file name ending in .mp4.") }
            try startRecording(to: URL(fileURLWithPath: arguments[1]))
            await repaint()
            film()
        case ("record", 1) where arguments[0] == "stop":
            return try await stopRecording().path
        case ("stats", 0): return try json(["frames": frames, "paints": paints])
        case ("quit", 0):
            if recorder != nil { _ = try? await stopRecording() }
            while let dialog = dialogs.first {
                answer(dialog, accept: false)
                try? await Task.sleep(for: .milliseconds(60))
            }
            // From the run loop, not a task: quitting waits, and would hold up everything else on this thread.
            Timer.scheduledTimer(withTimeInterval: 0.15, repeats: false) { _ in MainActor.assumeIsolated { NSApplication.shared.terminate(nil) } }
        default:
            throw PreviewError("Unknown command or wrong number of arguments. Run duo help.")
        }
        return ""
    }

    private func numbered(_ text: String) throws -> Tab {
        guard let number = Int(text), tabs.indices.contains(number - 1) else {
            throw PreviewError("There is no tab \(text). There \(tabs.count == 1 ? "is 1 tab" : "are \(tabs.count) tabs").")
        }
        return tabs[number - 1]
    }

    /// Finds an element once it holds still. Scrolling to it can shrink Safari's bar, which moves the page.
    private func locate(_ selector: String) async throws -> Spot {
        _ = try await site.callAsyncJavaScript("await duoSite.still(selector)", arguments: ["selector": selector], contentWorld: SiteBridge.world)
        var spot = try await look(for: selector)
        for _ in 0..<12 {
            try await Task.sleep(for: .milliseconds(50))
            let next = try await look(for: selector)
            if abs(next.x - spot.x) < 1, abs(next.y - spot.y) < 1 { return next }
            spot = next
        }
        return spot
    }

    private typealias Spot = (x: Double, y: Double, covered: String?, opens: String?)

    private func look(for selector: String) async throws -> Spot {
        let found = try await site.callAsyncJavaScript("return duoSite.locate(selector, visible)",
                                                       arguments: ["selector": selector, "visible": visibleHeight], contentWorld: SiteBridge.world)
        guard let spot = found as? [String: Any], let x = spot["x"] as? Double, let y = spot["y"] as? Double else {
            throw PreviewError("Could not find \(selector).")
        }
        return (x, y, spot["covered"] as? String, spot["opens"] as? String)
    }

    /// CSS pixels of the page above the keyboard, in the page's own scale.
    private var visibleHeight: Double {
        let page = phone.layout.page
        let bottom = phone.chrome.visibleBottom.map { $0 - page.minY + phone.pan } ?? phone.layout.viewport.height
        return min(bottom, phone.layout.viewport.height) / site.pageZoom
    }

    /// Goes through the same path as a finger, controls and keyboard included.
    private func tap(_ x: Double, _ y: Double, for milliseconds: Double = 30) async throws {
        let zoom = site.pageZoom
        let point = CGPoint(x: phone.layout.page.minX + x * zoom, y: phone.layout.page.minY + y * zoom - phone.pan)
        guard phone.layout.page.contains(point) else { throw PreviewError("That point is outside the page.") }
        if phone.chrome.keyboardTop.map({ point.y >= $0 }) ?? false { throw PreviewError("That point is behind the keyboard. Run duo dismiss-keyboard first.") }
        phone.touchDown(point)
        try await Task.sleep(for: .milliseconds(milliseconds))
        phone.touchUp(point)
        try await Task.sleep(for: .milliseconds(140))
        if loading { try await waitForPage() }
    }

    /// Keys that do something rather than write something, sent as the Mac would for a keyboard paired with the phone.
    private func press(_ name: String) throws {
        let keys: [String: (UInt16, String)] = [
            "Tab": (48, "\t"), "Escape": (53, "\u{1B}"), "Space": (49, " "), "Delete": (117, "\u{F728}"), "Home": (115, "\u{F729}"), "End": (119, "\u{F72B}"),
            "PageUp": (116, "\u{F72C}"), "PageDown": (121, "\u{F72D}"),
            "ArrowUp": (126, "\u{F700}"), "ArrowDown": (125, "\u{F701}"), "ArrowLeft": (123, "\u{F702}"), "ArrowRight": (124, "\u{F703}"),
        ]
        let shift = name.hasPrefix("shift+")
        guard let (code, text) = keys[shift ? String(name.dropFirst(6)) : name] else {
            throw PreviewError("Choose one character, Backspace, Enter, \(keys.keys.sorted().joined(separator: ", ")), or shift+ any of those.")
        }
        if window.firstResponder !== site { window.makeFirstResponder(site) }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: shift ? .shift : [], timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil, characters: shift && name.hasSuffix("Tab") ? "\u{19}" : text,
                                               charactersIgnoringModifiers: text, isARepeat: false, keyCode: code) else { continue }
            type == .keyDown ? site.keyDown(with: event) : site.keyUp(with: event)
        }
        stir()
    }

    private func swipe(from start: CGPoint, to end: CGPoint) async throws {
        let origin = phone.layout.page.origin, zoom = site.pageZoom
        func point(_ t: CGFloat) -> CGPoint {
            CGPoint(x: origin.x + (start.x + (end.x - start.x) * t) * zoom, y: origin.y + (start.y + (end.y - start.y) * t) * zoom - phone.pan)
        }
        phone.touchDown(point(0))
        try await Task.sleep(for: .milliseconds(40))
        for step in 1...14 {
            phone.touchMoved(point(CGFloat(step) / 14))
            try await Task.sleep(for: .milliseconds(12))
        }
        phone.touchUp(point(1))
        try await Task.sleep(for: .milliseconds(900))
    }

    private func wait(for selector: String) async throws {
        try await waitForPage()
        let deadline = ContinuousClock.now + .seconds(20)
        while try await site.callAsyncJavaScript("return !!document.querySelector(selector)?.getClientRects().length",
                                                 arguments: ["selector": selector], contentWorld: SiteBridge.world) as? Bool != true {
            guard ContinuousClock.now < deadline else { throw PreviewError("\(selector) did not appear within 20 seconds.") }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    private func json(_ value: Any) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes, .fragmentsAllowed])
        return String(decoding: data, as: UTF8.self)
    }
}
