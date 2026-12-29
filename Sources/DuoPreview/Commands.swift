import AppKit
import DuoIPC
import WebKit

extension Simulator {
    func handle(_ request: Request) async -> Reply {
        if !NSApplication.shared.isActive { drive(true) }
        do { return Reply(message: try await run(request.command, request.arguments)) }
        catch {
            let detail = (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String
            return Reply(ok: false, message: detail ?? error.localizedDescription)
        }
    }

    private func run(_ command: String, _ arguments: [String]) async throws -> String {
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
            let found = try await site.callAsyncJavaScript("return duoSite.inspect()", contentWorld: SiteBridge.world)
            return try json(found ?? [:])
        case ("text", 0): return try await site.evaluateJavaScript("document.body.innerText") as? String ?? ""
        case ("eval", 1):
            // An expression first, so `document.title` works; otherwise run it as a function body.
            let value: Any?
            do { value = try await site.callAsyncJavaScript("return (\(arguments[0])\n)", contentWorld: .page) }
            catch let error as NSError where (error.userInfo["WKJavaScriptExceptionMessage"] as? String)?.hasPrefix("SyntaxError") == true {
                value = try await site.callAsyncJavaScript(arguments[0], contentWorld: .page)
            }
            guard let value, !(value is NSNull) else { return "null" }
            return try value as? String ?? json(value)
        case ("console", 0): return current.logs.map { "[\($0["level"]!)] \($0["message"]!)" }.joined(separator: "\n")

        case ("tap", 1):
            allowFocus()
            var spot = try await locate(arguments[0])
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
            try await tap(try number(0), try number(1))
        case ("focus", 1):
            allowFocus()
            window.makeFirstResponder(site)
            _ = try await site.callAsyncJavaScript("duoSite.focus(selector)", arguments: ["selector": arguments[0]], contentWorld: SiteBridge.world)
            try await Task.sleep(for: .milliseconds(120))
        case ("type", 1):
            allowFocus()
            try await type(arguments[0], isText: true)
        case ("key", 1):
            guard ["Backspace", "Enter"].contains(arguments[0]) else { throw PreviewError("Choose Backspace or Enter.") }
            allowFocus()
            try await type(arguments[0], isText: false)
        case ("scroll", 2):
            _ = try await site.callAsyncJavaScript("scrollBy({left: x, top: y, behavior: 'instant'})",
                                                   arguments: ["x": try number(0), "y": try number(1)], contentWorld: SiteBridge.world)
            try await Task.sleep(for: .milliseconds(80))
        case ("swipe", 4):
            allowFocus()
            try await swipe(from: CGPoint(x: try number(0), y: try number(1)), to: CGPoint(x: try number(2), y: try number(3)))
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

    private func locate(_ selector: String) async throws -> (x: Double, y: Double, covered: String?) {
        let found = try await site.callAsyncJavaScript("return duoSite.locate(selector, visible)",
                                                       arguments: ["selector": selector, "visible": visibleHeight], contentWorld: SiteBridge.world)
        guard let spot = found as? [String: Any], let x = spot["x"] as? Double, let y = spot["y"] as? Double else {
            throw PreviewError("Could not find \(selector).")
        }
        return (x, y, spot["covered"] as? String)
    }

    /// CSS pixels of the page above the keyboard, in the page's own scale.
    private var visibleHeight: Double {
        let page = phone.layout.page
        let bottom = phone.chrome.keyboardTop.map { $0 - page.minY + phone.pan } ?? phone.layout.viewport.height
        return min(bottom, phone.layout.viewport.height) / site.pageZoom
    }

    /// Goes through the same path as a finger, controls and keyboard included.
    private func tap(_ x: Double, _ y: Double) async throws {
        let zoom = site.pageZoom
        let point = CGPoint(x: phone.layout.page.minX + x * zoom, y: phone.layout.page.minY + y * zoom - phone.pan)
        guard phone.layout.page.contains(point) else { throw PreviewError("That point is outside the page.") }
        if phone.chrome.keyboardTop.map({ point.y >= $0 }) ?? false { throw PreviewError("That point is behind the keyboard. Run duo dismiss-keyboard first.") }
        phone.touchDown(point)
        try await Task.sleep(for: .milliseconds(30))
        phone.touchUp(point)
        try await Task.sleep(for: .milliseconds(140))
        if loading { try await waitForPage() }
    }

    private func swipe(from start: CGPoint, to end: CGPoint) async throws {
        let origin = phone.layout.page.origin
        func point(_ t: CGFloat) -> CGPoint {
            CGPoint(x: origin.x + start.x + (end.x - start.x) * t, y: origin.y + start.y + (end.y - start.y) * t - phone.pan)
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
