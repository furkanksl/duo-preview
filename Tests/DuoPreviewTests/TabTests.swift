import AppKit
import DuoIPC
import Testing
@testable import DuoPreview

@MainActor
@Suite(.serialized)
struct TabTests {
    private func ready() async throws -> Simulator {
        _ = NSApplication.shared
        let simulator = try Simulator(assets: Assets.locate())
        simulator.drive(true)
        simulator.window.orderBack(nil)
        try await simulator.waitForPage()
        return simulator
    }

    private func press(_ simulator: Simulator, _ action: ScreenChrome.Action) async throws {
        let item = try #require(simulator.phone.chrome.items.first { $0.action == action }, "no \(action) on screen")
        let point = CGPoint(x: item.rect.midX, y: item.rect.midY)
        #expect(simulator.phone.chrome.action(at: point) == action)
        simulator.phone.touchDown(point)
        simulator.phone.touchUp(point)
        try await Task.sleep(for: .milliseconds(120))
    }

    private func drag(_ simulator: Simulator, from start: CGPoint, by dx: CGFloat) async throws {
        simulator.phone.touchDown(start)
        for step in 1...8 {
            simulator.phone.touchMoved(CGPoint(x: start.x + dx * CGFloat(step) / 8, y: start.y))
            try await Task.sleep(for: .milliseconds(10))
        }
        simulator.phone.touchUp(CGPoint(x: start.x + dx, y: start.y))
        try await Task.sleep(for: .milliseconds(450))
    }

    @Test(arguments: [0.0, 180])
    func tabsOpenSwitchAndCloseFromThePhone(_ angle: Double) async throws {
        let simulator = try await ready(), phone = simulator.phone
        defer { simulator.window.close() }
        simulator.setAngle(angle, live: false)
        try await simulator.waitForPose()
        _ = try await simulator.site.evaluateJavaScript("window.marker = 'first'; 1")

        try await press(simulator, .newTab)
        #expect(simulator.tabs.count == 2 && simulator.url == "" && phone.chromeState.blank)
        #expect(phone.chromeState.draft == "" && phone.chromeState.keyboard != nil)
        phone.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        try simulator.load("duo://demo")
        try await simulator.waitForPage()
        #expect(!phone.chromeState.blank)
        #expect(try await simulator.site.evaluateJavaScript("typeof window.marker") as? String == "undefined")

        try await press(simulator, .tabs)
        #expect(phone.chromeState.tabs?.count == 2)
        for _ in 0..<20 where phone.chromeState.tabs?.contains(where: { $0.picture == nil }) == true { try await Task.sleep(for: .milliseconds(50)) }
        #expect(phone.chromeState.tabs?.filter { $0.picture == nil }.map(\.id) == [])
        try await press(simulator, .select(1))
        #expect(phone.chromeState.tabs == nil && simulator.current.id == 1)
        // Still the same running page, not a fresh load.
        #expect(try await simulator.site.evaluateJavaScript("window.marker") as? String == "first")

        try await press(simulator, .tabs)
        try await press(simulator, .close(2))
        #expect(simulator.tabs.map(\.id) == [1] && phone.chromeState.tabs?.count == 1)
        try await press(simulator, .close(1))
        #expect(simulator.tabs.count == 1 && simulator.current.blank && phone.chromeState.tabs == nil)
    }

    @Test func theOpenDuoShowsItsTabsInARow() async throws {
        let simulator = try await ready(), phone = simulator.phone
        defer { simulator.window.close() }
        simulator.setAngle(180, live: false)
        try await simulator.waitForPose()
        let alone = phone.layout.viewport.height
        #expect(!phone.chrome.items.contains { $0.action == .close(1) })

        try await press(simulator, .newTab)
        phone.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        #expect(phone.layout.viewport.height == alone - 42)
        try await press(simulator, .select(1))
        #expect(simulator.current.id == 1)
        // The page has to hear about it, not just the drawing.
        var inner = 0.0
        for _ in 0..<30 where inner != alone - 42 {
            inner = try await simulator.site.evaluateJavaScript("innerHeight") as? Double ?? 0
            try await Task.sleep(for: .milliseconds(50))
        }
        let wanted = Double(alone) - 42
        #expect(inner == wanted)
        try await press(simulator, .close(1))
        #expect(simulator.tabs.map(\.id) == [2] && phone.layout.viewport.height == alone)
    }

    @Test func swipingTheAddressBarChangesTabs() async throws {
        let simulator = try await ready()
        defer { simulator.window.close() }
        let bar = CGPoint(x: 190, y: 622)
        try await drag(simulator, from: bar, by: 150)
        #expect(simulator.current.id == 1, "there is nothing before the first tab")
        try await drag(simulator, from: bar, by: -150)
        #expect(simulator.tabs.count == 2 && simulator.current.blank)
        try await drag(simulator, from: bar, by: 150)
        #expect(simulator.current.id == 1)
        try await drag(simulator, from: bar, by: -30)
        #expect(simulator.current.id == 1 && simulator.phone.chromeState.slide == 0, "too short to count")
        #expect(simulator.phone.chromeState.draft == nil, "a swipe is not a tap")
    }

    @Test func swipingInFromTheEdgeGoesBackAndForward() async throws {
        let simulator = try await ready()
        defer { simulator.window.close() }
        _ = try await simulator.site.evaluateJavaScript("history.pushState({}, '', '#two'); 1")
        try await Task.sleep(for: .milliseconds(200))
        #expect(simulator.canGoBack)
        try await drag(simulator, from: CGPoint(x: 6, y: 300), by: 140)
        #expect(simulator.canGoForward && !simulator.canGoBack)
        try await drag(simulator, from: CGPoint(x: 376, y: 300), by: -140)
        #expect(simulator.canGoBack && !simulator.canGoForward)
    }

    @Test func linksOpenTabsThatLeadBack() async throws {
        let simulator = try await ready()
        defer { simulator.window.close() }
        _ = try await simulator.site.evaluateJavaScript("""
            document.body.innerHTML = '<a id=l href="duo://demo" target=_blank style="display:block;height:200px">open</a>'; setTimeout(() => window.open('duo://demo'), 1500); 1
            """)
        // Code run by a test counts as a touch for the first second.
        try await Task.sleep(for: .milliseconds(1800))
        #expect(simulator.tabs.count == 1, "a page cannot open tabs by itself")
        _ = await simulator.handle(Request(command: "tap", arguments: ["#l"]))
        // On a busy Mac the link can take a moment to answer.
        for _ in 0..<60 where simulator.tabs.count == 1 || simulator.url != "duo://demo" { try await Task.sleep(for: .milliseconds(50)) }
        try await simulator.waitForPage()
        #expect(simulator.tabs.count == 2)
        #expect(simulator.current.id == 2)
        #expect(simulator.url == "duo://demo")
        simulator.close(simulator.current)
        #expect(simulator.current.id == 1)
    }

    @Test func aDemoPostcardOpensInItsOwnTab() async throws {
        let simulator = try await ready()
        defer { simulator.window.close() }
        func run(_ command: String, _ arguments: String...) async {
            let reply = await simulator.handle(Request(command: command, arguments: arguments))
            #expect(reply.ok, "\(command) \(arguments): \(reply.message)")
        }
        await run("fill", "#message", "Hello from the hinge")
        await run("fill", "#name", "Ada <b>")
        await run("tap", "text=Send postcard")
        await run("tap", "text=Open it in a new tab")
        for _ in 0..<60 where simulator.tabs.count == 1 { try await Task.sleep(for: .milliseconds(50)) }
        try await simulator.waitForPage()
        #expect(simulator.tabs.count == 2 && simulator.current.title == "A card from İstanbul")
        #expect(try await simulator.site.evaluateJavaScript("written.textContent + '/' + to.textContent") as? String == "Hello from the hinge/Ada <b>\nTürkiye")
    }

    @Test func tabsComeBackAfterQuitting() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "tabs-\(UUID().uuidString)/tabs.plist")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        do {
            let simulator = try await ready()
            defer { simulator.window.close() }
            simulator.keepTabs(in: file)
            #expect(simulator.tabs.count == 1, "there is nothing to bring back yet")
            _ = try await simulator.site.evaluateJavaScript("history.pushState({}, '', '#two'); 1")
            simulator.newTab()
            try simulator.load("http://localhost:1/not-running")
            for _ in 0..<60 where simulator.current.navigationError == nil { try await Task.sleep(for: .milliseconds(50)) }
            simulator.newTab()
            simulator.activate(simulator.tabs[0])
            // Saved without being asked, in case the app is killed.
            try await Task.sleep(for: .milliseconds(900))
        }
        let again = try await ready()
        defer { again.window.close() }
        again.keepTabs(in: file)
        #expect(again.tabs.count == 3 && again.current === again.tabs[0])
        #expect(again.tabs.map(\.blank) == [false, false, true])
        #expect(again.tabs[1].address == "http://localhost:1/not-running" && again.tabs[1].view == nil)
        for _ in 0..<60 where !again.canGoBack || again.loading { try await Task.sleep(for: .milliseconds(50)) }
        #expect(again.canGoBack, "back still works")
        var page: String?
        for _ in 0..<60 where page != "#twotrue" {
            page = try? await again.site.evaluateJavaScript("location.hash + !!document.querySelector('#message')") as? String
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(page == "#twotrue")
        again.activate(again.tabs[2])
        #expect(again.phone.chromeState.blank)
        again.activate(again.tabs[1])
        #expect(again.url == "http://localhost:1/not-running")
    }

    @Test func oldTabsSleepAndComeBack() async throws {
        let simulator = try await ready()
        defer { simulator.window.close() }
        for _ in 0..<5 {
            simulator.newTab()
            try simulator.load("duo://demo")
            try await simulator.waitForPage()
        }
        #expect(simulator.tabs.filter { $0.view != nil }.count == Simulator.liveTabs)
        #expect(simulator.tabs[0].view == nil && simulator.tabs[0].address == "duo://demo")
        simulator.activate(simulator.tabs[0])
        try await Task.sleep(for: .milliseconds(500))
        try await simulator.waitForPage()
        #expect(simulator.url == "duo://demo")
        #expect(try await simulator.site.evaluateJavaScript("!!document.querySelector('#message')") as? Bool == true)
        #expect(simulator.tabs.filter { $0.view != nil }.count <= Simulator.liveTabs)
    }
}
