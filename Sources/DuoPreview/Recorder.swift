import AVFoundation
import AppKit
import Metal
import SceneKit
import os

/// Films the phone through a camera of its own, so the Mac's controls and pointer are never in the picture
/// and it doesn't matter what covers the window.
///
/// Frames are asked for on the main thread, then drawn and encoded on a private queue.
final class Recorder: @unchecked Sendable {
    static let size = CGSize(width: 1920, height: 1440)

    let started = CACurrentMediaTime()
    private let queue = DispatchQueue(label: "duo.recorder", qos: .userInitiated)
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let renderer: SCNRenderer
    private let commands: MTLCommandQueue
    private let pass = MTLRenderPassDescriptor()
    private var cache: CVMetalTextureCache?
    private var last = CMTime.invalid
    private var written = 0
    private var asked: CFTimeInterval = 0
    private let waiting = OSAllocatedUnfairLock(initialState: 0)
    /// Written here first, so an unfinished recording never replaces a finished one.
    private let draft: URL
    private let file: URL

    @MainActor
    init(scene: SCNScene, camera: SCNNode, device: MTLDevice, file: URL) throws {
        let (width, height) = (Int(Self.size.width), Int(Self.size.height))
        self.file = file
        draft = FileManager.default.temporaryDirectory.appending(path: "duo-\(UUID().uuidString).mp4")
        writer = try AVAssetWriter(outputURL: draft, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 18_000_000, AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoExpectedSourceFrameRateKey: 60, AVVideoMaxKeyFrameIntervalDurationKey: 2,
            ] as [String: Any],
            // The picture is sRGB; saying so keeps the colours the same as in screenshots.
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_IEC_sRGB,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ])
        input.expectsMediaDataInRealTime = true
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ])
        writer.add(input)

        guard let commands = device.makeCommandQueue() else { throw PreviewError("Could not start recording.") }
        self.commands = commands
        CVMetalTextureCacheCreate(nil, nil, device, nil, &cache)
        renderer = SCNRenderer(device: device, options: nil)
        renderer.scene = scene
        renderer.pointOfView = camera

        func layer(_ format: MTLPixelFormat) -> MTLTexture? {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
            descriptor.textureType = .type2DMultisample
            descriptor.sampleCount = 4
            descriptor.storageMode = .memoryless
            descriptor.usage = .renderTarget
            return device.makeTexture(descriptor: descriptor)
        }
        pass.colorAttachments[0].texture = layer(.bgra8Unorm_srgb)
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        pass.colorAttachments[0].storeAction = .multisampleResolve
        pass.depthAttachment.texture = layer(.depth32Float)
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .dontCare
        guard writer.startWriting() else { throw writer.error ?? PreviewError("Could not start recording.") }
    }

    /// Carries on with another phone, in the same film.
    @MainActor
    func follow(_ scene: SCNScene, _ camera: SCNNode) {
        nonisolated(unsafe) let (scene, camera) = (scene, camera)
        queue.async { [self] in (renderer.scene, renderer.pointOfView) = (scene, camera) }
    }

    /// Films the scene as it is now. Falls behind gracefully: a frame is skipped if two are still being drawn.
    @MainActor
    func film(at time: CFTimeInterval, always: Bool = false) {
        guard always || time - asked > 0.011 else { return }
        guard waiting.withLock({ count in
            guard always || count < 2 else { return false }
            count += 1
            return true
        }) else { return }
        asked = max(asked, time)
        queue.async { [self] in
            autoreleasepool { draw(CMTime(seconds: time, preferredTimescale: 60_000)) }
            waiting.withLock { $0 -= 1 }
        }
    }

    private func draw(_ time: CMTime) {
        guard writer.status == .writing, !last.isValid || time > last, input.isReadyForMoreMediaData,
              let pool = adaptor.pixelBufferPool, let cache else { return }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        guard let buffer else { return }
        var wrapped: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(nil, cache, buffer, nil, .bgra8Unorm_srgb, Int(Self.size.width), Int(Self.size.height), 0, &wrapped)
        guard let wrapped, let target = CVMetalTextureGetTexture(wrapped), let work = commands.makeCommandBuffer() else { return }
        pass.colorAttachments[0].resolveTexture = target
        renderer.render(atTime: 0, viewport: CGRect(origin: .zero, size: Self.size), commandBuffer: work, passDescriptor: pass)
        work.commit()
        work.waitUntilCompleted()
        if !last.isValid { writer.startSession(atSourceTime: time) }
        if adaptor.append(buffer, withPresentationTime: time) { last = time; written += 1 }
    }

    /// Ends the film and moves it into place.
    @MainActor
    func finish() async throws -> URL {
        let end = CACurrentMediaTime()
        film(at: end, always: true)
        await withCheckedContinuation { done in queue.async { done.resume() } }
        guard written > 0 else {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: draft)
            throw writer.error ?? PreviewError("Nothing was recorded.")
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? PreviewError("Could not finish the recording.") }
        if FileManager.default.fileExists(atPath: file.path) {
            _ = try FileManager.default.replaceItemAt(file, withItemAt: draft)
        } else {
            try FileManager.default.moveItem(at: draft, to: file)
        }
        return file
    }
}

// MARK: - Recording the phone

extension Simulator {
    /// Records to a new file on the Desktop unless told otherwise.
    func startRecording(to file: URL? = nil) throws {
        guard recorder == nil else { throw PreviewError("Already recording.") }
        guard let metal = stage.device else { throw PreviewError("This Mac has no Metal device to record with.") }
        let file = file ?? desktopFile("mp4")
        var folder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: file.deletingLastPathComponent().path, isDirectory: &folder), folder.boolValue else {
            throw PreviewError("The folder for the recording doesn't exist.")
        }
        device.filmCamera(filmBackdrop)
        let recorder = try Recorder(scene: device.scene, camera: device.film, device: metal, file: file)
        self.recorder = recorder
        recording = .now
        phone.showsFinger = true
        aimCamera()
        watchOcclusion()
        // Face-on, the glass is normally left blank behind the web view, and the film needs it painted.
        stir()
        pulse = Task { [weak self] in
            _ = await self?.repaint()
            while !Task.isCancelled {
                self?.film()
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    var filmBackdrop: CGImage {
        StageBackdrop.picture(dark: window.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
    }

    /// Films what is on the glass now. While the phone moves, its own steps do this.
    func film() {
        guard let recorder, !moving else { return }
        SCNTransaction.flush()
        recorder.film(at: CACurrentMediaTime())
    }

    @discardableResult
    func stopRecording() async throws -> URL {
        guard let recorder else { throw PreviewError("Nothing is being recorded.") }
        pulse?.cancel()
        self.recorder = nil
        recording = nil
        defer {
            phone.showsFinger = false
            device.filmCamera(nil)
            watchOcclusion()
            restGlass()
        }
        return try await recorder.finish()
    }

    /// For the button and menu.
    func toggleRecording() {
        Task {
            do {
                if recorder == nil { try startRecording() } else {
                    try await stopRecording()
                    show("Recording saved to Desktop")
                }
            } catch { show(error.localizedDescription) }
        }
    }

    func desktopFile(_ type: String) -> URL {
        let stamp = Date.now.formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) at \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits)",
                                                 timeZone: .current, calendar: .current))
        return URL.desktopDirectory.appending(path: "\(model.title) \(stamp).\(type)")
    }
}
