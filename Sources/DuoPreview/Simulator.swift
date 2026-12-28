import AppKit
import Observation
import QuartzCore
import Metal
import SceneKit
import SwiftUI
import WebKit

final class SimulatorWindow: NSWindow {
    /// While a terminal is driving, pages should believe they are in front even if the Mac's focus is
    /// elsewhere. Otherwise WebKit withholds focus events and nothing that depends on them works.
    var driven = false {
        didSet {
            if driven, !oldValue, !super.isKeyWindow {
                NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: self)
            }
        }
    }
    override var isKeyWindow: Bool { super.isKeyWindow || driven }
}

@MainActor
@Observable
final class Simulator: NSObject {
    enum Preset: String, CaseIterable { case closed, book, open, split }

    // What the Mac controls show.
    private(set) var angle: CGFloat = 0
    private(set) var turned = false
    private(set) var split = false
    private(set) var layout = ScreenLayout(display: .cover, landscape: false, split: false, minimised: false)
    private(set) var orbited = false
    private(set) var url = Assets.demoAddress
    private(set) var title = ""
    private(set) var loading = false
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    private(set) var notice: String?

    @ObservationIgnored let window: SimulatorWindow
    @ObservationIgnored let site: WKWebView
    @ObservationIgnored let phone: PhoneScreen
    @ObservationIgnored let stage: StageView
    @ObservationIgnored let device: DeviceScene
    @ObservationIgnored private let painter: Painter
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var lastTick: CFTimeInterval = 0
    @ObservationIgnored private var fold = Spring(0)
    @ObservationIgnored private var roll = Spring(0)
    @ObservationIgnored private var yaw = Spring(0)
    @ObservationIgnored private var pitch = Spring(0)
    @ObservationIgnored private var glow: [Display: Spring] = [.cover: Spring(1), .inner: Spring(0)]
    @ObservationIgnored private(set) var display = Display.cover
    @ObservationIgnored private var collapsed = false {
        didSet {
            guard collapsed != oldValue else { return }
            site.callAsyncJavaScript("duoSite.setCollapsed(value)", arguments: ["value": collapsed], in: nil, in: SiteBridge.world)
        }
    }
    @ObservationIgnored private var paintTask: Task<Void, Never>?
    @ObservationIgnored private var busyUntil: CFTimeInterval = 0
    @ObservationIgnored private var unsettled = true
    @ObservationIgnored private var lifting = false
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private var keyMonitor: Any?

    @ObservationIgnored private var requested: URL?
    @ObservationIgnored private var navigation: WKNavigation?
    @ObservationIgnored private(set) var navigationError: String?
    @ObservationIgnored private var focusFrame: WKFrameInfo?
    @ObservationIgnored private var focus: [String: Any] = [:]
    @ObservationIgnored private var focusAllowed: CFTimeInterval = 0
    @ObservationIgnored private var viewportMeta: String?? = nil
    @ObservationIgnored private(set) var logs: [[String: String]] = []

    init(assets: Assets) throws {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.preferredContentMode = .mobile
        configuration.allowsAirPlayForMediaPlayback = false
        configuration.setURLSchemeHandler(assets, forURLScheme: Assets.scheme)
        let content = configuration.userContentController
        content.addUserScript(WKUserScript(source: SiteBridge.environment, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        content.addUserScript(WKUserScript(source: ConsoleBridge.source, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        content.addUserScript(WKUserScript(source: SiteBridge.source, injectionTime: .atDocumentStart, forMainFrameOnly: false,
                                           in: SiteBridge.world))
        site = WKWebView(frame: .zero, configuration: configuration)
        site.isInspectable = true
        // Safari froze the OS version it reports at 18_7; Version/ carries the real release.
        site.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_7 like Mac OS X) AppleWebKit/605.1.15 "
            + "(KHTML, like Gecko) Version/27.1 Mobile/15E148 Safari/604.1"
        // The phone's 3x screen. There is no public setting for it, so fall back to the Mac's own scale.
        let density = NSSelectorFromString("_setOverrideDeviceScaleFactor:")
        if site.responds(to: density) {
            typealias Setter = @convention(c) (AnyObject, Selector, CGFloat) -> Void
            unsafeBitCast(site.method(for: density), to: Setter.self)(site, density, 3)
        }

        device = try DeviceScene(model: assets.model)
        phone = PhoneScreen(site: site, layout: ScreenLayout(display: .cover, landscape: false, split: false, minimised: false))
        stage = StageView(frame: CGRect(x: 0, y: 0, width: 1120, height: 860), options: [
            SCNView.Option.preferredRenderingAPI.rawValue: SCNRenderingAPI.metal.rawValue,
            SCNView.Option.preferLowPowerDevice.rawValue: true,
        ])
        guard let metal = stage.device else { throw PreviewError("This Mac has no Metal device to draw the phone with.") }
        painter = Painter(device: metal)
        window = SimulatorWindow(contentRect: stage.frame,
                                 styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                 backing: .buffered, defer: false)
        super.init()

        stage.scene = device.scene
        stage.pointOfView = device.camera
        // Half the memory of 4x, and hard to tell apart at Retina density.
        stage.antialiasingMode = .multisampling2X
        stage.rendersContinuously = false
        stage.preferredFramesPerSecond = 0
        stage.phone = phone
        stage.hitGlass = { [weak self] in self?.glassPoint($0) }
        stage.onOrbit = { [weak self] in self?.orbit(by: $0, $1) }
        stage.onReset = { [weak self] in self?.look(yaw: 0, pitch: 0) }
        stage.onPinch = { [weak self] amount in
            guard let self else { return }
            setAngle(fold.target + amount * 110, live: true)
        }
        stage.onResize = { [weak self] in self?.reframe() }

        let container = StageBackdrop(frame: stage.frame)
        for view in [stage, phone] as [NSView] { container.addSubview(view) }
        stage.autoresizingMask = [.width, .height]
        stage.wantsLayer = true
        stage.backgroundColor = .clear
        window.contentView = container
        window.contentMinSize = CGSize(width: 720, height: 560)
        window.isReleasedWhenClosed = false
        window.title = "Duo Preview"
        // Otherwise a wide-gamut Mac gives every layer 16 bits a channel, which doubles their memory.
        window.depthLimit = .twentyfourBitRGB

        phone.onAction = { [weak self] in self?.perform($0) }
        phone.onTouch = { [weak self] in self?.touched() }
        phone.onChange = { [weak self] in self?.stir() }
        phone.onText = { [weak self] in self?.typeAddress($0) }
        phone.onCommand = { [weak self] in self?.addressCommand($0) }

        content.add(self, contentWorld: SiteBridge.world, name: SiteBridge.message)
        content.add(self, contentWorld: .page, name: ConsoleBridge.message)
        site.navigationDelegate = self
        site.uiDelegate = self
        observe()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            self?.echo(event)
            return event
        }
        link = stage.displayLink(target: self, selector: #selector(tick))
        link?.add(to: .main, forMode: .common)
        link?.isPaused = true

        applyLayout()
        applyPose()
        _ = try load(Assets.demoAddress)
    }

    // MARK: Pose

    var settled: Bool { fold.settled && roll.settled && yaw.settled && pitch.settled && !lifting && glow.values.allSatisfy(\.settled) }
    var preset: Preset? {
        switch angle {
        case 0: return .closed
        case 180: return split ? .split : .open
        default: return .book
        }
    }

    func choose(_ preset: Preset) {
        notice = nil
        split = preset == .split
        if split { turned = false }
        roll.target = turned ? 1 : 0
        setAngle(preset == .closed ? 0 : preset == .book ? 115 : 180, live: false, keepSplit: true)
    }

    func setAngle(_ next: CGFloat, live: Bool, keepSplit: Bool = false) {
        let next = min(180, max(0, next))
        angle = next
        fold.target = next
        fold.response = live ? 0.13 : 0.62
        if next < 40, !keepSplit { split = false }
        applyLayout()
        animate()
    }

    func turn(_ on: Bool? = nil) {
        turned = on ?? !turned
        if turned { split = false }
        roll.target = turned ? 1 : 0
        roll.response = 0.5
        animate()
    }

    /// Orientation in terms of how the active display reads, which differs between the two.
    func orient(landscape: Bool) { turn(display == .cover ? landscape : !landscape) }

    private func orbit(by dx: CGFloat, _ dy: CGFloat) {
        yaw.target += dx * 0.45
        pitch.target = min(80, max(-80, pitch.target + dy * 0.45))
        (yaw.response, pitch.response) = (0.12, 0.12)
        orbited = true
        animate()
    }

    func look(yaw next: CGFloat, pitch tilt: CGFloat) {
        // Unwind by the short way round.
        yaw.value = yaw.value.truncatingRemainder(dividingBy: 360)
        if yaw.value > 180 { yaw.value -= 360 } else if yaw.value < -180 { yaw.value += 360 }
        (yaw.target, pitch.target) = (next, min(80, max(-80, tilt)))
        (yaw.response, pitch.response) = (0.5, 0.5)
        orbited = next != 0 || tilt != 0
        animate()
    }

    private func animate() {
        guard !settled, let link, link.isPaused, !lifting else { return }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            fold.jump(to: fold.target); roll.jump(to: roll.target); yaw.jump(to: yaw.target); pitch.jump(to: pitch.target)
        }
        lifting = true
        Task {
            // Put the current screen on the 3D glass before the flat view gives way to it.
            if !phone.lowered { await repaint() }
            lifting = false
            phone.lowered = true
            lastTick = 0
            link.isPaused = false
            startPainting()
        }
    }

    @ObservationIgnored private(set) var frames = 0
    @ObservationIgnored private(set) var paints = 0
    @objc private func tick(_ link: CADisplayLink) {
        frames += 1
        let dt = lastTick == 0 ? 1 / 120 : min(1 / 20, link.targetTimestamp - lastTick)
        lastTick = link.targetTimestamp
        fold.step(dt, snap: 0.05)
        roll.step(dt, snap: 0.0005)
        yaw.step(dt, snap: 0.03)
        pitch.step(dt, snap: 0.03)
        for key in [Display.cover, .inner] { glow[key]!.step(dt, snap: 0.004) }
        applyPose()
        applyLayout()
        if settled {
            link.isPaused = true
            if device.isFlat { land() }
        }
    }

    private func applyPose() {
        // One transaction: each commit can wait for the frame being drawn, so two would halve the frame rate.
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        device.apply(.init(angle: fold.value, roll: roll.value, yaw: yaw.value, pitch: pitch.value))
        for (key, value) in glow { device.setGlow(value.value, on: key) }
        aimCamera()
        SCNTransaction.commit()
        // SceneKit redraws for the change by itself. Asking again would draw twice and wait for two refreshes.
        if device.isFlat { placeScreen() }
    }

    /// Safari moves to whichever display is in use, and re-lays out when the phone is turned.
    private func applyLayout() {
        // Different thresholds each way, so resting near the edge can't flip back and forth.
        let next: Display = fold.value > (display == .cover ? 42 : 34) ? .inner : .cover
        if next != display {
            display = next
            unsettled = true
            glow[next == .inner ? .cover : .inner]!.target = 0
            collapsed = false
            dismissKeyboard()
        }
        let upright = roll.value < 0.5
        let next2 = ScreenLayout(display: display, landscape: display == .inner ? upright : !upright, split: split, minimised: collapsed)
        guard next2 != phone.layout else { return }
        phone.layout = next2
        layout = next2
        unsettled = true
        applyZoom()
        configurePage()
        stir()
    }

    /// Face-on and still: hand over to the real web view, which then costs nothing until the page changes.
    private func land() {
        Task {
            await repaint()
            guard settled, device.isFlat else { return }
            phone.lowered = false
            // The web view covers the glass now, so nothing needs the pictures behind it.
            painter.release()
            for display in [Display.cover, .inner] { device.show(NSColor.black, on: display) }
        }
    }

    private func reframe() {
        aimCamera()
        stage.needsDisplay = true
        if device.isFlat { placeScreen() }
    }

    private func aimCamera() {
        let size = stage.bounds.size
        guard size.width > 0 else { return }
        device.frame(in: size, area: CGRect(x: 28, y: 92, width: size.width - 56, height: size.height - 92 - 70))
    }

    private func placeScreen() {
        // Read the corners in the direction the phone is being held.
        let corners: [(CGFloat, CGFloat)] = roll.value == 1 ? [(0, 1), (1, 0)] : [(0, 0), (1, 1)]
        let points = corners.map { stage.projectPoint(device.corner(display, u: $0.0, v: $0.1)) }
        let a = CGPoint(x: points[0].x, y: points[0].y), b = CGPoint(x: points[1].x, y: points[1].y)
        let rect = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        guard rect.width > 10, rect.height > 10 else { return }
        let edge = device.outlines[display] ?? []
        phone.place(in: rect, edge: roll.value == 1 ? edge.map { CGPoint(x: 1 - $0.y, y: $0.x) } : edge)
    }

    /// Where a point in the 3D view falls on the active display, in CSS pixels.
    func glassPoint(_ point: CGPoint) -> CGPoint? {
        guard let hit = device.hit(from: stage.unprojectPoint(SCNVector3(point.x, point.y, 0)),
                                   to: stage.unprojectPoint(SCNVector3(point.x, point.y, 1))), hit.display == display else { return nil }
        let size = Painter.glassSize(display)
        let glass = CGPoint(x: hit.u * size.width, y: hit.v * size.height)
        return roll.value >= 0.5 ? CGPoint(x: size.height - glass.y, y: glass.x) : glass
    }

    // MARK: Painting the bent glass

    /// Something moved: paint every frame for a moment.
    private func stir() {
        busyUntil = CACurrentMediaTime() + 0.7
        startPainting()
    }

    private func startPainting() {
        guard phone.lowered, paintTask == nil else { return }
        paintTask = Task {
            var rest = 0.016
            while phone.lowered, !Task.isCancelled {
                let visible = window.driven || window.occlusionState.contains(.visible)
                let changed = visible ? await repaint() : false
                // Follow a moving page at full rate, and look in on a still one now and then.
                let busy = changed || CACurrentMediaTime() < busyUntil
                rest = busy ? 0.012 : min(1, rest * 1.6)
                let wake = CACurrentMediaTime() + rest
                while CACurrentMediaTime() < wake {
                    if !busy, CACurrentMediaTime() < busyUntil { break }
                    try? await Task.sleep(for: .milliseconds(busy ? 8 : 40))
                }
            }
            paintTask = nil
        }
    }

    @discardableResult
    private func repaint() async -> Bool {
        let fresh = unsettled
        unsettled = false
        let target = display, plan = phone.layout
        guard let page = try? await Painter.snapshot(site, settled: fresh) else { return false }
        // The phone may have switched displays or turned while WebKit was drawing.
        guard target == display, plan == phone.layout else { unsettled = true; return true }
        let texture = painter.paint(page, phone, on: target, turned: roll.value >= 0.5)
        if let texture {
            paints += 1
            device.show(texture, on: target)
        }
        if glow[target]!.target != 1 {
            glow[target]!.target = 1
            glow[target]!.response = 0.35
            if phone.lowered { link?.isPaused = false }
        }
        return texture != nil
    }

    // MARK: Page environment

    /// Without a viewport tag, Safari lays a page out 980 pixels wide and shrinks it to fit.
    private func applyZoom() {
        var zoom: CGFloat = 1
        if case .some(.none) = viewportMeta { zoom = phone.layout.page.width / 980 }
        if abs(site.pageZoom - zoom) > 0.0001 { site.pageZoom = zoom }
    }

    private func configurePage() {
        let size = phone.layout.size
        var next: [String: Any] = ["width": size.width, "height": size.height, "pan": phone.pan, "keyboard": NSNull()]
        if let top = phone.chrome.keyboardTop, phone.chromeState.draft == nil { next["keyboard"] = top - phone.layout.page.minY }
        site.callAsyncJavaScript("window.__duo?.configure(next)", arguments: ["next": next], in: nil, in: .page)
    }

    private func touched() {
        focusAllowed = CACurrentMediaTime() + 1.5
        stir()
    }

    // MARK: Keyboard

    private func showKeyboard() {
        let mode = (focus["inputMode"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? focus["inputType"] as? String ?? "text"
        var keyboard = ScreenChrome.Keyboard()
        switch mode {
        case "tel": keyboard.plane = .phone
        case "numeric", "decimal": keyboard.plane = .pad
        case "number": keyboard.plane = .numbers
        case "email": keyboard.extras = ["@", "."]
        case "url": keyboard.extras = ["/", ".com"]
        default: break
        }
        keyboard.shift = focus["capital"] as? Bool ?? false
        let hint = focus["returnKey"] as? String ?? ""
        keyboard.returnLabel = !hint.isEmpty && hint != "enter" ? hint
            : focus["search"] as? Bool == true ? "search" : focus["form"] as? Bool == true ? "go" : "return"
        phone.chromeState.draft = nil
        phone.chromeState.keyboard = keyboard
        Task { await revealFocus() }
    }

    private func revealFocus() async {
        guard let top = phone.chrome.keyboardTop, phone.chromeState.draft == nil else { return }
        let need = try? await site.callAsyncJavaScript("return duoSite.reveal(visible)", arguments: ["visible": top - phone.layout.page.minY],
                                                       in: focusFrame, contentWorld: SiteBridge.world) as? Double
        phone.pan = min(phone.layout.size.height - top, need ?? 0)
        configurePage()
        stir()
    }

    func dismissKeyboard() {
        guard phone.chromeState.keyboard != nil || phone.chromeState.draft != nil else { return }
        phone.chromeState.keyboard = nil
        phone.chromeState.draft = nil
        phone.pan = 0
        if focus["focused"] as? Bool == true {
            site.callAsyncJavaScript("duoSite.dismiss()", in: focusFrame, in: SiteBridge.world)
        }
        focus = [:]
        configurePage()
    }

    /// Lights up the matching key when you type on the Mac keyboard.
    private func echo(_ event: NSEvent) {
        guard phone.chromeState.keyboard != nil, window.firstResponder !== window.contentView, !event.modifierFlags.contains(.command) else { return }
        stir()
        let action: ScreenChrome.Action
        switch event.keyCode {
        case 51: action = .delete
        case 36, 76: action = .enter
        case 53: dismissKeyboard(); return
        default:
            guard let text = event.characters, text.count == 1 else { return }
            action = .key(phone.chromeState.keyboard?.shift == true ? text.uppercased() : text.lowercased())
        }
        phone.chromeState.pressed = action
        Task {
            try? await Task.sleep(for: .milliseconds(90))
            if phone.chromeState.pressed == action { phone.chromeState.pressed = nil }
        }
    }

    private func perform(_ action: ScreenChrome.Action) {
        switch action {
        case .back: site.goBack()
        case .forward: site.goForward()
        case .reload: reload()
        case .stop: site.stopLoading()
        case .restore: collapsed = false; applyLayout()
        case .address: beginAddress(url)
        case .newTab: beginAddress("")
        case .shift: phone.chromeState.keyboard?.shift.toggle()
        case .plane(let plane): phone.chromeState.keyboard?.plane = plane; phone.chromeState.keyboard?.shift = false
        case .dismiss: dismissKeyboard()
        case .previousField, .nextField:
            focusAllowed = CACurrentMediaTime() + 1.5
            let step = action == .nextField ? 1 : -1
            site.callAsyncJavaScript("duoSite.step(step)", arguments: ["step": step], in: focusFrame, in: SiteBridge.world)
        case .key(let key):
            if phone.chromeState.draft != nil { typeAddress(key) } else { pageKey(key) }
            phone.chromeState.keyboard?.shift = false
        case .delete:
            if phone.chromeState.draft != nil { addressCommand(#selector(NSResponder.deleteBackward(_:))) } else { pageKey("Backspace") }
        case .enter:
            if phone.chromeState.draft != nil { addressCommand(#selector(NSResponder.insertNewline(_:))) } else { pageKey("Enter") }
        }
        stir()
    }

    private func pageKey(_ key: String) {
        // The Mac's own address field may have had the keyboard last.
        if window.firstResponder !== site { window.makeFirstResponder(site) }
        Task { try? await type(key, isText: false) }
    }

    func type(_ key: String, isText: Bool) async throws {
        _ = try await site.callAsyncJavaScript("duoSite.key(key, isText)", arguments: ["key": key, "isText": isText],
                                               in: focusFrame, contentWorld: SiteBridge.world)
        stir()
    }

    // MARK: Address on the phone

    private func beginAddress(_ text: String) {
        guard phone.chromeState.draft == nil else { return }
        collapsed = false
        applyLayout()
        dismissKeyboard()
        phone.chromeState.draft = text
        phone.chromeState.draftSelected = !text.isEmpty
        phone.chromeState.keyboard = .init(returnLabel: "go", extras: ["/", ".com"])
        window.makeFirstResponder(phone)
        stir()
    }

    private func typeAddress(_ text: String) {
        guard let draft = phone.chromeState.draft else { return }
        phone.chromeState.draft = (phone.chromeState.draftSelected ? "" : draft) + text
        phone.chromeState.draftSelected = false
    }

    private func addressCommand(_ selector: Selector) {
        guard let draft = phone.chromeState.draft else { return }
        switch selector {
        case #selector(NSResponder.deleteBackward(_:)):
            phone.chromeState.draft = phone.chromeState.draftSelected ? "" : String(draft.dropLast())
            phone.chromeState.draftSelected = false
        case #selector(NSResponder.insertNewline(_:)):
            dismissKeyboard()
            if !draft.isEmpty { open(draft) }
        case #selector(NSResponder.cancelOperation(_:)): dismissKeyboard()
        case #selector(NSResponder.selectAll(_:)): phone.chromeState.draftSelected = true
        default: phone.chromeState.draftSelected = false
        }
    }

    // MARK: Navigation

    static func resolve(_ address: String) throws -> URL {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.lowercased() == Assets.demoAddress { return Assets.demoURL }
        guard !text.isEmpty else { throw PreviewError("Enter a website address.") }
        let bare = text.lowercased().prefix { !":/".contains($0) }
        let local = bare == "localhost" || bare.hasSuffix(".localhost") || bare.hasSuffix(".local") || text.hasPrefix("[::1]")
            || (bare.split(separator: ".").count == 4 && bare.allSatisfy { $0.isNumber || $0 == "." })
        let full = text.contains("://") ? text : (text.first == ":" ? "http://localhost" : local ? "http://" : "https://") + text
        guard !text.contains(where: \.isWhitespace), let url = URL(string: full), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), let host = url.host, !host.isEmpty,
              local || text.contains("://") || text.first == ":" || host.contains(".") else {
            throw PreviewError("“\(text)” isn’t a website address.")
        }
        return url
    }

    @discardableResult
    func load(_ address: String) throws -> WKNavigation? {
        let url = try Self.resolve(address)
        requested = url
        navigationError = nil
        logs = []
        navigation = site.load(URLRequest(url: url, cachePolicy: .useProtocolCachePolicy, timeoutInterval: 25))
        publish()
        return navigation
    }

    func open(_ address: String) {
        do { try load(address) } catch { show(error.localizedDescription) }
    }

    func reload() {
        if let requested, navigationError != nil { open(requested.absoluteString) } else { navigation = site.reload(); publish() }
    }

    func waitForPage(_ limit: Duration = .seconds(25)) async throws {
        let deadline = ContinuousClock.now + limit
        while navigation != nil {
            guard ContinuousClock.now < deadline else { throw PreviewError("Timed out waiting for the page to load.") }
            try await Task.sleep(for: .milliseconds(20))
        }
        if let navigationError { throw PreviewError(navigationError) }
    }

    func waitForPose() async throws {
        let deadline = ContinuousClock.now + .seconds(6)
        while !settled || (device.isFlat && phone.lowered) {
            guard ContinuousClock.now < deadline else { throw PreviewError("The phone did not settle.") }
            try await Task.sleep(for: .milliseconds(15))
        }
    }

    func show(_ message: String) {
        notice = message
        noticeTask?.cancel()
        noticeTask = Task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { notice = nil }
        }
    }

    private func observe() {
        func watch<Value>(_ key: KeyPath<WKWebView, Value>) {
            observations.append(site.observe(key) { [weak self] _, _ in Task { @MainActor in self?.publish() } })
        }
        watch(\.url)
        watch(\.title)
        watch(\.canGoBack)
        watch(\.canGoForward)
        watch(\.estimatedProgress)
        watch(\.underPageBackgroundColor)
    }

    private func publish() {
        let current = navigation != nil || navigationError != nil ? requested ?? site.url : site.url
        url = current.map { Assets.isDemo($0) ? Assets.demoAddress : $0.absoluteString } ?? ""
        title = site.title ?? ""
        loading = navigation != nil
        (canGoBack, canGoForward) = (site.canGoBack, site.canGoForward)
        var state = phone.chromeState
        state.url = url
        state.loading = loading
        state.progress = site.estimatedProgress
        (state.canGoBack, state.canGoForward) = (canGoBack, canGoForward)
        state.background = site.underPageBackgroundColor ?? .white
        phone.chromeState = state
    }

    // MARK: Screenshots

    enum Shot: String { case device, screen, website }

    func capture(_ shot: Shot) async throws -> Data {
        try? await waitForPose()
        let page = try await Painter.snapshot(site, settled: true)
        let image: CGImage
        switch shot {
        case .website:
            let scale = CGFloat(page.width) / phone.layout.page.width
            let seen = CGRect(x: 0, y: 0, width: page.width, height: Int((phone.layout.page.height - phone.layout.obscured) * scale))
            image = page.cropping(to: seen) ?? page
        case .screen:
            image = try painter.image(page, phone, scale: 3)
        case .device:
            if let texture = painter.paint(page, phone, on: display, turned: roll.value >= 0.5) { device.show(texture, on: display) }
            image = try render()
        }
        guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw PreviewError("Could not encode the screenshot.")
        }
        return data
    }

    /// The phone alone on a transparent background, whatever size the window is.
    private func render() throws -> CGImage {
        let renderer = SCNRenderer(device: stage.device, options: nil)
        renderer.scene = device.scene
        renderer.pointOfView = device.camera
        let size = CGSize(width: 1160, height: 1160), scale: CGFloat = 2
        device.frame(in: size, area: CGRect(origin: .zero, size: size).insetBy(dx: 24, dy: 24))
        defer { reframe() }
        let photo = autoreleasepool {
            renderer.snapshot(atTime: 0, with: CGSize(width: size.width * scale, height: size.height * scale), antialiasingMode: .multisampling4X)
                .cgImage(forProposedRect: nil, context: nil, hints: nil).flatMap { Self.trim($0, margin: 48) }
        }
        guard let photo else { throw PreviewError("Could not draw the phone.") }
        return photo
    }

    static func trim(_ image: CGImage, margin: Int) -> CGImage? {
        let width = image.width, height = image.height
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let alpha = context.data!.assumingMemoryBound(to: UInt8.self)
        var (left, right, top, bottom) = (width, 0, height, 0)
        for y in 0..<height {
            for x in 0..<width where alpha[y * width + x] > 8 {
                left = min(left, x); right = max(right, x); top = min(top, y); bottom = max(bottom, y)
            }
        }
        guard left <= right else { return image }
        return image.cropping(to: CGRect(x: left - margin, y: top - margin, width: right - left + 1 + margin * 2, height: bottom - top + 1 + margin * 2)
            .intersection(CGRect(x: 0, y: 0, width: width, height: height)))
    }

    func captureToDesktop() {
        Task {
            do {
                let data = try await capture(.device)
                let stamp = Date.now.formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) at \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits)",
                                                         timeZone: .current, calendar: .current))
                let file = URL.desktopDirectory.appending(path: "iPhone Duo \(stamp).png")
                try data.write(to: file)
                show("Saved to Desktop")
            } catch { show(error.localizedDescription) }
        }
    }

    // MARK: State for the terminal

    func state() -> [String: Any] {
        var result: [String: Any] = [
            "url": url, "title": title, "loading": loading, "canGoBack": canGoBack, "canGoForward": canGoForward,
            "angle": Double(angle), "pose": preset?.rawValue ?? "", "display": display.rawValue, "layout": phone.layout.name,
            "orientation": phone.layout.size.width > phone.layout.size.height ? "landscape" : "portrait",
            "yaw": Double(yaw.target), "pitch": Double(pitch.target), "toolbar": collapsed ? "minimised" : "expanded",
            "viewport": ["width": phone.layout.viewport.width, "height": phone.layout.viewport.height],
            "keyboard": phone.chromeState.keyboard != nil, "focused": focus["focused"] as? Bool ?? false,
        ]
        if let top = phone.chrome.keyboardTop { result["visibleHeight"] = top - phone.layout.page.minY }
        if let kind = focus["inputType"] as? String, !kind.isEmpty { result["inputType"] = kind }
        if case .some(.none) = viewportMeta { result["warning"] = "No viewport meta tag: Safari lays this page out 980px wide." }
        if let navigationError { result["error"] = navigationError }
        return result
    }

    func setToolbar(minimised: Bool) { collapsed = minimised; applyLayout() }
    func allowFocus() { drive(true); touched() }

    /// A terminal has taken over: keep the page running even if the window is covered or in the background.
    func drive(_ on: Bool) {
        window.driven = on
        let detection = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
        guard site.responds(to: detection) else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(site.method(for: detection), to: Setter.self)(site, detection, !on)
    }
}

// MARK: - Page messages

extension Simulator: WKScriptMessageHandler {
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }
        if message.name == ConsoleBridge.message {
            logs.append(["level": body["level"] as? String ?? "log", "message": body["message"] as? String ?? ""])
            if logs.count > 500 { logs.removeFirst(logs.count - 500) }
            return
        }
        switch body["type"] as? String {
        case "focus":
            let focused = body["focused"] as? Bool == true
            // A frame losing focus must not close the keyboard that another one just opened.
            if !focused, body["frame"] as? String != focus["frame"] as? String { return }
            focus = body
            focusFrame = focused ? message.frameInfo : nil
            // iOS ignores focus a page takes for itself; the keyboard only answers a person.
            if focused, CACurrentMediaTime() < focusAllowed || phone.chromeState.keyboard != nil { showKeyboard() }
            else if !focused, phone.chromeState.draft == nil { dismissKeyboard() }
        case "scroll" where message.frameInfo.isMainFrame:
            guard phone.chromeState.keyboard == nil else { return }
            collapsed = body["collapsed"] as? Bool ?? false
            applyLayout()
        case "meta" where message.frameInfo.isMainFrame:
            viewportMeta = .some(body["viewport"] as? String)
            applyZoom()
        default: break
        }
    }
}

// MARK: - WebKit

extension Simulator: WKNavigationDelegate, WKUIDelegate {
    func webView(_ webView: WKWebView, didStartProvisionalNavigation current: WKNavigation!) {
        navigation = current
        navigationError = nil
        publish()
    }

    func webView(_ webView: WKWebView, didCommit current: WKNavigation!) {
        focus = [:]
        focusFrame = nil
        viewportMeta = nil
        phone.chromeState.keyboard = nil
        phone.chromeState.draft = nil
        phone.pan = 0
        collapsed = false
        applyLayout()
        configurePage()
        stir()
    }

    func webView(_ webView: WKWebView, didFinish current: WKNavigation!) {
        guard navigation === current || navigation == nil else { return }
        navigation = nil
        requested = nil
        publish()
        stir()
    }

    func webView(_ webView: WKWebView, didFail current: WKNavigation!, withError error: any Error) { fail(current, error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation current: WKNavigation!, withError error: any Error) { fail(current, error) }

    private func fail(_ current: WKNavigation?, _ error: any Error) {
        guard navigation === current else { return }
        navigation = nil
        if (error as NSError).code != NSURLErrorCancelled {
            navigationError = error.localizedDescription
            show(error.localizedDescription)
        }
        publish()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        show("The page stopped responding and was reloaded.")
        site.reload()
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if action.targetFrame == nil { webView.load(action.request) }
        return nil
    }

    private func alert(_ message: String, cancel: Bool = false) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = site.url?.host ?? "Website"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        if cancel { alert.addButton(withTitle: "Cancel") }
        return alert
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
        await alert(message).beginSheetModal(for: window)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        await alert(message, cancel: true).beginSheetModal(for: window) == .alertFirstButtonReturn
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo) async -> String? {
        let alert = alert(prompt, cancel: true)
        let field = NSTextField(frame: CGRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = defaultText ?? ""
        alert.accessoryView = field
        return await alert.beginSheetModal(for: window) == .alertFirstButtonReturn ? field.stringValue : nil
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        return await panel.beginSheetModal(for: window) == .OK ? panel.urls : nil
    }
}

/// Keeps the page's console output for `duo console`.
enum ConsoleBridge {
    static let message = "duoConsole"
    static let source = """
    (() => {
      const send = (level, message) => window.webkit?.messageHandlers?.duoConsole?.postMessage({level, message: message.slice(0, 4000)});
      const show = value => {
        if (typeof value === 'string') return value;
        if (value instanceof Error) return value.stack ? `${value}\\n${value.stack}` : String(value);
        try { return JSON.stringify(value) ?? String(value); } catch { return String(value); }
      };
      for (const level of ['debug', 'log', 'info', 'warn', 'error']) {
        const real = console[level];
        console[level] = function (...values) { try { send(level, values.map(show).join(' ')); } catch {} return real.apply(this, values); };
      }
      addEventListener('error', event => event.message && send('error', `${event.message} (${event.filename}:${event.lineno})`));
      addEventListener('unhandledrejection', event => send('error', 'Unhandled rejection: ' + show(event.reason)));
    })();
    """
}
