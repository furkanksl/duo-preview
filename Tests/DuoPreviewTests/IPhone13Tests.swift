import AppKit
import DuoIPC
import SceneKit
import Testing
@testable import DuoPreview

/// Measured in Safari 27.0 on Apple's iPhone 13 simulator.
@Test(arguments: [
    (false, false, 390.0, 699.0, 739.0), (false, true, 390, 699, 739),
    (true, false, 750, 280, 390), (true, true, 844, 280, 390),
])
func matchesTheMeasuredIPhone13(_ row: (Bool, Bool, Double, Double, Double)) {
    let (landscape, edgeToEdge, width, small, large) = row
    let expanded = ScreenLayout(display: .main, landscape: landscape, minimised: false, edgeToEdge: edgeToEdge)
    #expect(expanded.viewport == CGSize(width: width, height: small))
    #expect(ScreenLayout(display: .main, landscape: landscape, minimised: true, edgeToEdge: edgeToEdge).viewport == CGSize(width: width, height: large))
    #expect(expanded.safeArea.left == (landscape && edgeToEdge ? 47 : 0))
}

@MainActor
@Test(arguments: [(0.0, 0.0), (0, 30), (1, 0), (1, -25)])
func touchesLandOnTheIPhone13(_ roll: Double, _ yaw: Double) throws {
    let device = try DeviceScene(.iPhone13, file: Assets.locate().file(for: .iPhone13))
    let view = SCNView(frame: CGRect(x: 0, y: 0, width: 1100, height: 800))
    view.scene = device.scene
    view.pointOfView = device.camera
    device.apply(.init(roll: roll, yaw: yaw))
    device.frame(in: view.bounds.size, area: view.bounds.insetBy(dx: 40, dy: 40))
    for u in [0.05, 0.5, 0.95] as [CGFloat] {
        for v in [0.1, 0.5, 0.95] as [CGFloat] {
            let spot = view.projectPoint(device.corner(.main, u: u, v: v))
            #expect(view.bounds.contains(CGPoint(x: spot.x, y: spot.y)))
            let hit = try #require(device.hit(from: view.unprojectPoint(SCNVector3(spot.x, spot.y, 0)), to: view.unprojectPoint(SCNVector3(spot.x, spot.y, 1))))
            #expect(hit.display == .main && abs(hit.u - u) < 0.004 && abs(hit.v - v) < 0.004)
        }
    }
    let notch = try #require(device.outlines[.main]).filter { abs($0.x - 0.5) < 0.2 && $0.y < 0.1 }
    #expect(notch.contains { $0.y > 0.035 }, "the outline should go round the notch")
}

@MainActor
@Suite(.serialized)
struct IPhone13Tests {
    @Test func switchingPhonesKeepsThePage() async throws {
        _ = NSApplication.shared
        let simulator = try Simulator(assets: Assets.locate())
        defer { simulator.window.close() }
        simulator.drive(true)
        simulator.window.orderBack(nil)
        try await simulator.waitForPage()
        func run(_ command: String, _ arguments: String...) async -> Reply { await simulator.handle(Request(command: command, arguments: arguments)) }
        func value(_ script: String) async throws -> String { await run("eval", script).message }

        #expect(try await value("window.kept = 'yes'") == "yes")
        let changed = await run("device", "iphone-13")
        #expect(changed.ok, "\(changed.message)")
        #expect(try await value("window.kept") == "yes")
        #expect(simulator.display == .main)
        for _ in 0..<40 { if try await value("innerHeight") == "699" { break }; try await Task.sleep(for: .milliseconds(50)) }
        #expect(try await value("[innerWidth, innerHeight, screen.width, screen.height, outerWidth, outerHeight].join()") == "390,699,390,844,390,844")
        #expect(await !run("fold", "90").ok)
        #expect(await !run("pose", "open").ok)

        #expect(await run("rotate", "landscape").ok)
        for _ in 0..<40 { if try await value("innerHeight") == "280" { break }; try await Task.sleep(for: .milliseconds(50)) }
        #expect(try await value("[innerWidth, innerHeight, screen.width, outerWidth].join()") == "\(Int(simulator.phone.layout.page.width)),280,390,844")

        let inset = "(() => { const s = document.createElement('style'); s.textContent = 'body { outline-offset: env(safe-area-inset-bottom) }'; document.head.append(s) })()"
        _ = try await value(inset)
        for _ in 0..<40 { if try await value("getComputedStyle(document.body).outlineOffset") == "20px" { break }; try await Task.sleep(for: .milliseconds(50)) }
        #expect(try await value("getComputedStyle(document.body).outlineOffset") == "20px")

        try simulator.startRecording(to: FileManager.default.temporaryDirectory.appending(path: "thirteen-\(UUID().uuidString).mp4"))
        #expect(await run("device", "duo").ok)
        #expect(simulator.recorder != nil, "the film should carry on")
        #expect(await run("device", "iphone-13").ok)
        try FileManager.default.removeItem(at: try await simulator.stopRecording())

        #expect(await run("device", "duo").ok)
        #expect(simulator.phone.layout.name == "Cover landscape")
        #expect(try await value("window.kept") == "yes")
        #expect(await run("pose", "open").ok)
        #expect(simulator.display == .inner)
    }
}
