import AVFoundation
import AppKit
import DuoIPC
import Testing
@testable import DuoPreview

@MainActor
@Test func recordingsShowThePhoneMoving() async throws {
    _ = NSApplication.shared
    let simulator = try Simulator(assets: Assets.locate())
    simulator.drive(true)
    simulator.window.orderBack(nil)
    defer { simulator.window.close() }
    try await simulator.waitForPage()
    // A plain cream page, so a pixel says whether it is in the film.
    _ = try await simulator.site.evaluateJavaScript("document.body.innerHTML = ''; document.documentElement.style.background = document.body.style.background = '#faf4e7'; 1")
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "film.mp4")

    #expect(await !simulator.handle(Request(command: "record", arguments: ["stop"])).ok)
    #expect(await !simulator.handle(Request(command: "record", arguments: ["start", "/nowhere/at/all.mp4"])).ok)
    #expect(simulator.recorder == nil)

    #expect(await simulator.handle(Request(command: "record", arguments: ["start", file.path])).ok)
    #expect(await !simulator.handle(Request(command: "record", arguments: ["start", file.path])).ok, "one at a time")
    let began = ContinuousClock.now
    // Face-on, the page is only in the film if the glass behind the web view is painted.
    try await Task.sleep(for: .milliseconds(700))
    simulator.choose(.open)
    try await simulator.waitForPose()
    try await Task.sleep(for: .milliseconds(500))
    let length = Double((ContinuousClock.now - began).components.seconds) + Double((ContinuousClock.now - began).components.attoseconds) / 1e18
    #expect(await simulator.handle(Request(command: "record", arguments: ["stop"])).message == file.path)
    #expect(simulator.recorder == nil && simulator.recording == nil)

    let asset = AVURLAsset(url: file)
    let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
    #expect(try await track.load(.naturalSize) == Recorder.size)
    // The film starts with its first frame, which can come a little late on a busy Mac.
    let duration = try await asset.load(.duration).seconds
    #expect(duration <= length + 0.3 && duration > length - 1, "\(duration) of \(length) seconds")

    let images = AVAssetImageGenerator(asset: asset)
    (images.requestedTimeToleranceBefore, images.requestedTimeToleranceAfter) = (.zero, .zero)
    func colour(_ time: Double, _ x: Double, _ y: Double) async throws -> [Double] {
        let bitmap = NSBitmapImageRep(cgImage: try await images.image(at: CMTime(seconds: time, preferredTimescale: 600)).image)
        let c = try #require(bitmap.colorAt(x: Int(x * Recorder.size.width), y: Int(y * Recorder.size.height))?.usingColorSpace(.sRGB))
        return [c.redComponent, c.greenComponent, c.blueComponent]
    }
    // Closed, the far left is backdrop; open, the phone reaches it.
    let closed = try await colour(0.5, 0.5, 0.75), side = try await colour(0.5, 0.12, 0.8), opened = try await colour(duration - 0.2, 0.12, 0.8)
    #expect(closed[0] > 0.93 && closed[2] < closed[0] - 0.02, "page missing while closed: \(closed)")
    #expect(abs(side[0] - side[2]) < 0.02, "expected backdrop: \(side)")
    #expect(opened[0] > 0.9 && opened[2] < opened[0] - 0.02, "page missing once open: \(opened)")
}
