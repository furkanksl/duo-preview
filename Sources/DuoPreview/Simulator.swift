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
    private(set) var model: Model
    private(set) var layout: ScreenLayout
    private(set) var orbited = false
    private(set) var url = Assets.demoAddress
    private(set) var title = ""
    private(set) var loading = false
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    private(set) var notice: String?
    /// When the current recording began, or nil when there is none.
    var recording: Date?

    @ObservationIgnored let window: SimulatorWindow
    @ObservationIgnored var tabs: [Tab]
    @ObservationIgnored var current: Tab
    @ObservationIgnored var lastTab = 1
    /// Where the open tabs are kept between launches, if anywhere.
    @ObservationIgnored var tabsFile: URL?
    @ObservationIgnored var savingTabs: Task<Void, Never>?
    @ObservationIgnored let configuration: WKWebViewConfiguration
    /// Tabs kept running at once, the one on screen included.
    static let liveTabs = 4
    /// The page on screen. The current tab is always awake.
    var site: WKWebView { current.view! }
    @ObservationIgnored let phone: PhoneScreen
    @ObservationIgnored let stage: StageView
    @ObservationIgnored private(set) var device: DeviceScene
    @ObservationIgnored private let assets: Assets
    @ObservationIgnored private let painter: Painter
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored var recorder: Recorder?
    @ObservationIgnored var pulse: Task<Void, Never>?
    var moving: Bool { link?.isPaused == false }
    @ObservationIgnored private var lastTick: CFTimeInterval = 0
    @ObservationIgnored private var fold = Spring(0)
    @ObservationIgnored private var roll = Spring(0)
    @ObservationIgnored private var yaw = Spring(0)
    @ObservationIgnored private var pitch = Spring(0)
    @ObservationIgnored private var glow: [Display: Spring] = [:]
    @ObservationIgnored private(set) var display: Display
    private var collapsed: Bool {
        get { current.collapsed }
        set {
            guard newValue != collapsed else { return }
            current.collapsed = newValue
            site.callAsyncJavaScript("duoSite.setCollapsed(value)", arguments: ["value": collapsed], in: nil, in: SiteBridge.world)
        }
    }
    @ObservationIgnored private var paintTask: Task<Void, Never>?
    @ObservationIgnored private var busyUntil: CFTimeInterval = 0
    @ObservationIgnored private var unsettled = true
    @ObservationIgnored private var lifting = false
    /// What pages are asking, oldest first. Until the first is answered its page is stopped.
    @ObservationIgnored private(set) var dialogs: [Dialog] = []
    /// Files a terminal has picked for the next file field that asks.
    @ObservationIgnored var upload: [URL]?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private var keyMonitor: Any?

    @ObservationIgnored private var focusAllowed: CFTimeInterval = 0
    @ObservationIgnored private var rise = Move()
    @ObservationIgnored private var lift = Move()
    @ObservationIgnored private var slideLink: CADisplayLink?
    @ObservationIgnored private var slideEnd: Task<Void, Never>?
    /// The page as it last looked on the bent glass, for the keyboard to move over.
    @ObservationIgnored private var latest: (tab: Tab, layout: ScreenLayout, page: CGImage)?
    @ObservationIgnored private var lastShift: CFTimeInterval = 0
    @ObservationIgnored let passwords: Passwords
    /// What to do once a card has gone.
    @ObservationIgnored private var afterSheet: (() -> Void)?

    /// Without a `store`, everything websites save is forgotten on closing.
    init(assets: Assets, model: Model = .duo, passwords: Passwords? = nil, store: WKWebsiteDataStore? = nil) throws {
        self.passwords = passwords ?? Passwords()
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = store ?? .nonPersistent()
        configuration.defaultWebpagePreferences.preferredContentMode = .mobile
        configuration.allowsAirPlayForMediaPlayback = false
        configuration.setURLSchemeHandler(assets, forURLScheme: Assets.scheme)
        let content = configuration.userContentController
        content.addUserScript(WKUserScript(source: SiteBridge.environment, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        content.addUserScript(WKUserScript(source: ConsoleBridge.source, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        content.addUserScript(WKUserScript(source: SiteBridge.source, injectionTime: .atDocumentStart, forMainFrameOnly: false,
                                           in: SiteBridge.world))
        // As on iOS, a page may only open a tab in answer to a touch.
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        Self.stopInnerBounce(configuration.preferences)
        self.configuration = configuration
        let site = Self.makeSite(configuration)
        current = Tab(id: 1, view: site, blank: false)
        tabs = [current]

        self.assets = assets
        self.model = model
        display = model.front
        device = try DeviceScene(model, file: assets.file(for: model))
        let layout = ScreenLayout(display: model.front, landscape: false, minimised: false)
        self.layout = layout
        phone = PhoneScreen(site: site, layout: layout)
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
        glow = [display: Spring(1)]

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
            guard let self, self.model.folds else { return }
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
        phone.onSlide = { [weak self] in self?.slide($0, ended: $1) }
        phone.onGrid = { [weak self] dy in
            guard let self else { return }
            if phone.chromeState.sheet != nil {
                phone.chromeState.sheetScroll = min(phone.chrome.cardOverflow, max(0, phone.chromeState.sheetScroll - dy))
                return
            }
            phone.chromeState.tabScroll = min(phone.chrome.overflow, max(0, phone.chrome.scrolled - dy))
        }
        self.passwords.onChange = { [weak self] in
            guard let self, phone.chromeState.keyboard?.address == false, current.focus["focused"] as? Bool == true else { return }
            phone.chromeState.keyboard?.strip = board().strip
        }
        phone.onCommand = { [weak self] in self?.addressCommand($0) }

        content.add(self, contentWorld: SiteBridge.world, name: SiteBridge.message)
        content.add(self, contentWorld: .page, name: ConsoleBridge.message)
        adopt(current)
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

    /// Pulling an area that scrolls inside a page past its end could leave it stuck there, as `makeSite` prevents for the page itself.
    private static func stopInnerBounce(_ preferences: WKPreferences) {
        let list = NSSelectorFromString("_features"), set = NSSelectorFromString("_setEnabled:forFeature:"), key = NSSelectorFromString("key")
        guard WKPreferences.responds(to: list), preferences.responds(to: set),
              let features = (WKPreferences.self as AnyObject).perform(list)?.takeUnretainedValue() as? [NSObject],
              let bounce = features.first(where: { $0.responds(to: key) && $0.value(forKey: "key") as? String == "RubberBandingForSubScrollableRegionsEnabled" })
        else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, Bool, AnyObject) -> Void
        unsafeBitCast(preferences.method(for: set), to: Setter.self)(preferences, set, false, bounce)
    }

    static func makeSite(_ configuration: WKWebViewConfiguration) -> WKWebView {
        let site = WKWebView(frame: .zero, configuration: configuration)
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
        // Pulling past the end of a page could leave it stuck there, with a gap above it.
        let bounce = NSSelectorFromString("_setRubberBandingEnabled:")
        if site.responds(to: bounce) {
            typealias Setter = @convention(c) (AnyObject, Selector, UInt) -> Void
            unsafeBitCast(site.method(for: bounce), to: Setter.self)(site, bounce, 0)
        }
        return site
    }

    // MARK: Phone

    /// Puts another phone on the stage, with the same tabs and held the same way round.
    func use(_ next: Model) throws {
        guard next != model else { return }
        let device = try DeviceScene(next, file: assets.file(for: next))
        dismissKeyboard()
        turned = layout.size.width > layout.size.height
        self.device = device
        model = next
        display = next.front
        (angle, split, orbited, notice) = (0, false, false, nil)
        fold.jump(to: 0)
        roll.jump(to: turned ? 1 : 0)
        yaw.jump(to: 0)
        pitch.jump(to: 0)
        glow = [display: Spring(1)]
        painter.release()
        stage.scene = device.scene
        stage.pointOfView = device.camera
        collapsed = false
        applyLayout()
        publish()
        unsettled = true
        if let recorder {
            device.filmCamera(filmBackdrop)
            // The new glass is black until the page is on it, so stay with the old phone until then.
            Task {
                await repaint()
                if device === self.device { recorder.follow(device.scene, device.film) }
            }
        }
        applyPose()
        if phone.lowered { land() }
        stage.needsDisplay = true
        stir()
    }

    /// For the menus, which remember the choice.
    func pick(_ next: Model) {
        do {
            try use(next)
            UserDefaults.standard.set(next.rawValue, forKey: "device")
        } catch { show(error.localizedDescription) }
    }

    // MARK: Pose

    var settled: Bool { fold.settled && roll.settled && yaw.settled && pitch.settled && !lifting && glow.values.allSatisfy(\.settled) }
    var preset: Preset? {
        guard model.folds else { return nil }
        switch angle {
        case 0: return .closed
        case 180: return split ? .split : .open
        default: return .book
        }
    }

    func choose(_ preset: Preset) {
        guard model.folds else { return }
        notice = nil
        split = preset == .split
        if split { turned = false }
        roll.target = turned ? 1 : 0
        setAngle(preset == .closed ? 0 : preset == .book ? 115 : 180, live: false, keepSplit: true)
    }

    func setAngle(_ next: CGFloat, live: Bool, keepSplit: Bool = false) {
        guard model.folds else { return }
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
    func orient(landscape: Bool) { turn(display == .inner ? !landscape : landscape) }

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
        for key in glow.keys { glow[key]!.step(dt, snap: 0.004) }
        applyPose()
        applyLayout()
        recorder?.film(at: link.targetTimestamp)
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
    func applyLayout() {
        // Different thresholds each way, so resting near the edge can't flip back and forth.
        let next: Display = !model.folds ? .main : fold.value > (display == .cover ? 42 : 34) ? .inner : .cover
        if next != display {
            display = next
            unsettled = true
            glow[next == .inner ? .cover : .inner]?.target = 0
            if glow[next] == nil { glow[next] = Spring(0) }
            collapsed = false
            dismissKeyboard()
            dropSheet()
            endSlide()
        }
        let upright = roll.value < 0.5
        let landscape = display == .inner ? upright : !upright
        // An iPhone on its side has no room for both Safari's controls and the keyboard.
        let typing = display == .main && landscape && (phone.chromeState.keyboard != nil || phone.chromeState.under != nil) && phone.chromeState.draft == nil
        var edgeToEdge = false
        if case .some(.some(let viewport)) = current.viewportMeta {
            edgeToEdge = viewport.range(of: #"viewport-fit\s*=\s*cover"#, options: [.regularExpression, .caseInsensitive]) != nil
        }
        let next2 = ScreenLayout(display: display, landscape: landscape, split: split, minimised: collapsed || typing, edgeToEdge: edgeToEdge, manyTabs: tabs.count > 1)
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
            restGlass()
        }
    }

    /// Face-on, the web view covers the glass, so nothing but a recording needs the pictures behind it.
    func restGlass() {
        guard device.isFlat, settled, !phone.lowered, recorder == nil else { return }
        painter.release()
        for display in Display.allCases { device.show(NSColor.black, on: display) }
    }

    private func reframe() {
        aimCamera()
        stage.needsDisplay = true
        if device.isFlat { placeScreen() }
    }

    func aimCamera() {
        let size = stage.bounds.size
        guard size.width > 0 else { return }
        device.frame(in: size, area: CGRect(x: 28, y: 92, width: size.width - 56, height: size.height - 92 - 70))
        if recorder != nil {
            device.frame(in: Recorder.size, area: CGRect(origin: .zero, size: Recorder.size).insetBy(dx: 90, dy: 90), through: device.film)
        }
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
    func stir() {
        busyUntil = CACurrentMediaTime() + 0.7
        startPainting()
    }

    private func startPainting() {
        guard phone.lowered || recorder != nil, paintTask == nil else { return }
        paintTask = Task {
            var rest = 0.016
            while phone.lowered || recorder != nil, !Task.isCancelled {
                let visible = window.driven || recorder != nil || window.occlusionState.contains(.visible)
                let changed = visible ? await repaint() : false
                // Follow a moving page at full rate, and look in on a still one now and then.
                let busy = changed || CACurrentMediaTime() < busyUntil
                rest = busy ? 0.012 : min(recorder == nil ? 1 : 0.05, rest * 1.6)
                let wake = CACurrentMediaTime() + rest
                while CACurrentMediaTime() < wake {
                    if !busy, CACurrentMediaTime() < busyUntil { break }
                    try? await Task.sleep(for: .milliseconds(busy ? 8 : 40))
                }
            }
            paintTask = nil
            latest = nil
        }
    }

    @discardableResult
    func repaint() async -> Bool {
        let fresh = unsettled
        unsettled = false
        let target = display, plan = phone.layout, tab = current
        guard let page = try? await screenPage(settled: fresh) else { return false }
        // The phone may have switched displays, tabs or turned while WebKit was drawing.
        guard target == display, plan == phone.layout, tab === current else { unsettled = true; return true }
        latest = (tab, plan, page)
        let texture = painter.paint(page, phone, on: target, turned: roll.value >= 0.5)
        if let texture {
            paints += 1
            device.show(texture, on: target)
            film()
        }
        if glow[target]!.target != 1 {
            glow[target]!.target = 1
            glow[target]!.response = 0.35
            if phone.lowered { link?.isPaused = false }
        }
        return texture != nil
    }

    /// The page as it belongs on the glass. Safari's own screens cover it completely, so they skip the snapshot.
    private func screenPage(settled: Bool) async throws -> CGImage {
        if current.blank || phone.chromeState.tabs != nil { return Painter.empty }
        return try await Painter.snapshot(site, settled: settled)
    }

    /// Everything the phone shows about a page, after switching to another one.
    func showCurrent() {
        dropSheet()
        phone.chromeState.keyboard = nil
        phone.chromeState.draft = nil
        phone.chromeState.slide = 0
        phone.chromeState.edge = 0
        phone.pan = 0
        endSlide()
        watchOcclusion()
        applyLayout()
        applyZoom()
        configurePage()
        publish()
        unsettled = true
        stir()
    }

    // MARK: Page environment

    /// Without a viewport tag, Safari lays a page out 980 pixels wide and shrinks it to fit.
    private func applyZoom() {
        var zoom: CGFloat = 1
        if case .some(.none) = current.viewportMeta { zoom = phone.layout.page.width / 980 }
        if abs(site.pageZoom - zoom) > 0.0001 { site.pageZoom = zoom }
    }

    private func configurePage(_ tab: Tab? = nil) {
        let outer = phone.layout.size
        // Safari on a phone reports its screen upright however it is held.
        let size = display == .main && outer.width > outer.height ? CGSize(width: outer.height, height: outer.width) : outer
        var next: [String: Any] = ["width": size.width, "height": size.height, "outerWidth": outer.width, "outerHeight": outer.height, "pan": phone.pan, "keyboard": NSNull()]
        if let bottom = phone.chrome.visibleBottom, phone.chromeState.draft == nil { next["keyboard"] = bottom - phone.layout.page.minY }
        let view = (tab ?? current).view, safe = phone.layout.safeArea
        view?.callAsyncJavaScript("window.__duo?.configure(next)", arguments: ["next": next], in: nil, in: .page)
        view?.callAsyncJavaScript("duoSite.setSafeArea(insets)", arguments: ["insets": ["top": safe.top, "right": safe.right, "bottom": safe.bottom, "left": safe.left]],
                                  in: nil, in: SiteBridge.world)
    }

    func touched() {
        focusAllowed = CACurrentMediaTime() + 1.5
        stir()
    }

    // MARK: Keyboard

    private func showKeyboard() {
        guard phone.chromeState.tabs == nil else { return }
        let next = board()
        let up = phone.chromeState.keyboard != nil
        phone.chromeState.draft = nil
        if wantsStrong {
            if up { phone.chromeState.keyboard = next }
            offerStrong()
        } else if up {
            phone.chromeState.keyboard = next
        } else {
            slideKeyboard(up: true) { $0.keyboard = next }
        }
        applyLayout()
        Task { await revealFocus() }
    }

    /// One thing the keyboard moves, following Apple's spring.
    private struct Move {
        var from: CGFloat = 0, to: CGFloat = 0, start: CFTimeInterval = 0
        func value(_ now: CFTimeInterval) -> CGFloat { from + (to - from) * Keyboard.travel(after: now - start) }
        func done(_ now: CFTimeInterval) -> Bool { now - start >= Keyboard.duration }
    }

    /// Moves the keyboard or a card, once `change` has put it on the screen or marked it as leaving.
    private func slideKeyboard(up: Bool, _ change: (inout ScreenChrome.State) -> Void) {
        var state = phone.chromeState
        let from = state.leaving == nil && state.leavingSheet == nil ? (up ? 0 : 1) : state.rise
        rise = Move(from: from, to: up ? 1 : 0, start: CACurrentMediaTime())
        change(&state)
        // Together, so the keyboard never flashes in its final place.
        state.rise = from
        phone.chromeState = state
        followKeyboard()
    }

    // MARK: Password cards

    func present(_ sheet: PasswordSheet) {
        guard phone.chromeState.sheet == nil else { return }
        endSlide()
        slideKeyboard(up: true) { state in
            (state.under, state.keyboard, state.sheet, state.sheetScroll) = (state.keyboard, nil, sheet, 0)
        }
        stir()
    }

    func closeSheet(then next: (() -> Void)? = nil) {
        guard let sheet = phone.chromeState.sheet else { return }
        // Turning down a strong password brings the keyboard to type one with.
        if case .strong = sheet, next == nil { current.choosesOwn = true }
        afterSheet = next ?? { [weak self] in
            if case .strong = sheet, let self, phone.chromeState.keyboard == nil, current.focus["focused"] as? Bool == true { showKeyboard() }
        }
        slideKeyboard(up: false) { ($0.leavingSheet, $0.sheet) = (sheet, nil) }
        stir()
    }

    /// Takes a card away at once, with whatever it was about to do.
    private func dropSheet() {
        afterSheet = nil
        (phone.chromeState.sheet, phone.chromeState.leavingSheet, phone.chromeState.under) = (nil, nil, nil)
    }

    /// Lets go of a field that was just filled in.
    func leaveField() {
        if phone.chromeState.keyboard != nil { return dismissKeyboard() }
        site.callAsyncJavaScript("duoSite.dismiss()", in: current.focusFrame, in: SiteBridge.world)
        current.focus = [:]
        movePage(to: 0)
        configurePage()
    }

    private func movePage(to pan: CGFloat) {
        let from = phone.shownPan
        phone.pan = pan
        guard from != pan else { return }
        phone.shownPan = from
        lift = Move(from: from, to: pan, start: CACurrentMediaTime())
        followKeyboard()
    }

    private func followKeyboard() {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { return endSlide() }
        if slideLink == nil {
            slideLink = phone.displayLink(target: self, selector: #selector(slideTick))
            slideLink?.add(to: .main, forMode: .common)
        }
        // A hidden window gets no frames, but the keyboard still has to arrive.
        slideEnd?.cancel()
        slideEnd = Task {
            try? await Task.sleep(for: .seconds(Keyboard.duration + 0.05))
            if !Task.isCancelled { endSlide() }
        }
    }

    @objc private func slideTick(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        phone.chromeState.rise = rise.value(now)
        phone.shownPan = lift.to == phone.pan ? lift.value(now) : phone.pan
        if rise.done(now), lift.done(now) { return endSlide() }
        // On the bent glass, a new picture of the page takes longer than a frame. Move the keyboard over the last one meanwhile.
        guard phone.lowered || recorder != nil, let latest, latest.tab === current, latest.layout == phone.layout,
              let texture = painter.paint(latest.page, phone, on: display, turned: roll.value >= 0.5) else { return }
        paints += 1
        device.show(texture, on: display)
        film()
    }

    /// Puts everything where it is going at once.
    private func endSlide() {
        slideLink?.invalidate()
        slideLink = nil
        slideEnd?.cancel()
        phone.shownPan = phone.pan
        var state = phone.chromeState
        (state.leaving, state.leavingSheet, state.rise) = (nil, nil, 1)
        if state.sheet == nil, let under = state.under { (state.keyboard, state.under) = (under, nil) }
        phone.chromeState = state
        if state.sheet == nil, let next = afterSheet {
            afterSheet = nil
            next()
        }
    }

    private func revealFocus() async {
        guard let bottom = phone.chrome.visibleBottom, phone.chromeState.draft == nil else { return }
        // A page that makes room for the keyboard itself goes first.
        configurePage()
        let need = try? await site.callAsyncJavaScript("return duoSite.reveal(visible, rate, seconds)",
                                                       arguments: ["visible": bottom - phone.layout.page.minY, "rate": Keyboard.rate, "seconds": Keyboard.duration],
                                                       in: current.focusFrame, contentWorld: SiteBridge.world) as? Double
        movePage(to: min(phone.layout.size.height - bottom, need ?? 0))
        configurePage()
        stir()
    }

    func dismissKeyboard() {
        guard phone.chromeState.keyboard != nil || phone.chromeState.draft != nil else { return }
        slideKeyboard(up: false) { ($0.leaving, $0.keyboard, $0.draft) = ($0.keyboard, nil, nil) }
        movePage(to: 0)
        if current.focus["focused"] as? Bool == true {
            site.callAsyncJavaScript("duoSite.dismiss()", in: current.focusFrame, in: SiteBridge.world)
        }
        current.focus = [:]
        applyLayout()
        configurePage()
    }

    /// Lights up the matching key when you type on the Mac keyboard.
    private func echo(_ event: NSEvent) {
        if phone.chromeState.sheet != nil, NSApplication.shared.keyWindow === window, !event.modifierFlags.contains(.command) { return closeSheet() }
        guard phone.chromeState.keyboard != nil, window.firstResponder !== window.contentView, !event.modifierFlags.contains(.command) else { return }
        stir()
        let action: ScreenChrome.Action
        switch event.keyCode {
        case 51: action = .delete
        case 36, 76: action = .enter
        case 53: dismissKeyboard(); return
        default:
            guard let text = event.characters, text.count == 1 else { return }
            action = .key(phone.chromeState.keyboard?.shift == .off ? text.lowercased() : text.uppercased())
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
        case .newTab: newTab(); beginAddress("")
        case .tabs: openOverview()
        case .done: closeOverview()
        case .select(let id): if let tab = tabs.first(where: { $0.id == id }) { activate(tab) }
        case .close(let id): if let tab = tabs.first(where: { $0.id == id }) { close(tab) }
        case .shift:
            // Twice in quick succession locks capitals.
            let now = CACurrentMediaTime(), twice = now - lastShift < 0.35
            lastShift = now
            phone.chromeState.keyboard?.shift = twice ? .locked : phone.chromeState.keyboard?.shift == .off ? .on : .off
        case .plane(let plane): phone.chromeState.keyboard?.plane = plane; phone.chromeState.keyboard?.shift = .off
        case .emoji(let page): phone.chromeState.keyboard?.emoji = page
        case .suggestion(let word):
            Task { _ = try? await site.callAsyncJavaScript("duoSite.complete(word)", arguments: ["word": word], in: current.focusFrame, contentWorld: SiteBridge.world) }
        case .passwords: openPasswords()
        case .login(let login): fill(login)
        case .useStrong: useStrong()
        case .savePassword: savePassword()
        case .neverSave: neverSave()
        case .closeSheet: closeSheet()
        case .card: break
        case .dismiss: dismissKeyboard()
        case .previousField, .nextField:
            focusAllowed = CACurrentMediaTime() + 1.5
            let step = action == .nextField ? 1 : -1
            site.callAsyncJavaScript("duoSite.step(step)", arguments: ["step": step], in: current.focusFrame, in: SiteBridge.world)
        case .key(let key):
            if phone.chromeState.draft != nil { typeAddress(key) } else { pageKey(key) }
            if phone.chromeState.keyboard?.shift == .on { phone.chromeState.keyboard?.shift = .off }
            // A space or an apostrophe takes you back from the symbols to the letters.
            if [" ", "'"].contains(key), [.numbers, .symbols].contains(phone.chromeState.keyboard?.plane), phone.chromeState.keyboard?.kind != .number {
                phone.chromeState.keyboard?.plane = .letters
            }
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
                                               in: current.focusFrame, contentWorld: SiteBridge.world)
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
        endSlide()
        slideKeyboard(up: true) { $0.keyboard = Keyboard(kind: .webSearch, returnKey: .go, address: true) }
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
        closeOverview()
        current.requested = url
        current.navigationError = nil
        current.logs = []
        current.navigation = site.load(URLRequest(url: url, cachePolicy: .useProtocolCachePolicy, timeoutInterval: 25))
        publish()
        return current.navigation
    }

    func open(_ address: String) {
        do { try load(address) } catch { show(error.localizedDescription) }
    }

    func reload() {
        guard !current.blank else { return }
        if let requested = current.requested, current.navigationError != nil { open(requested.absoluteString) } else { current.navigation = site.reload(); publish() }
    }

    func waitForPage(_ limit: Duration = .seconds(25)) async throws {
        let deadline = ContinuousClock.now + limit
        while current.navigation != nil {
            guard ContinuousClock.now < deadline else { throw PreviewError("Timed out waiting for the page to load.") }
            try await Task.sleep(for: .milliseconds(20))
        }
        if let error = current.navigationError { throw PreviewError(error) }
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

    func publish() {
        url = current.address
        title = current.blank ? "" : site.title ?? ""
        loading = current.navigation != nil
        (canGoBack, canGoForward) = (site.canGoBack, site.canGoForward)
        var state = phone.chromeState
        state.url = url
        state.loading = loading
        state.progress = site.estimatedProgress
        (state.canGoBack, state.canGoForward) = (canGoBack, canGoForward)
        state.background = current.blank ? NSColor(white: 0.95, alpha: 1) : site.underPageBackgroundColor ?? .white
        state.blank = current.blank
        if state.tabs != nil { state.tabs = cards() }
        state.row = tabs.map { .init(id: $0.id, title: $0.title, icon: $0.icon, current: $0 === current) }
        let index = tabs.firstIndex { $0 === current } ?? 0
        func label(_ tab: Tab) -> String { tab.blank ? tab.title : ScreenChrome.shortAddress(tab.address) }
        state.before = index > 0 ? label(tabs[index - 1]) : nil
        // Past the last tab, Safari offers a new one.
        state.after = index + 1 < tabs.count ? label(tabs[index + 1]) : current.blank ? nil : "New Tab"
        phone.chromeState = state
        tabsChanged()
    }

    // MARK: Screenshots

    enum Shot: String { case device, screen, website }

    func capture(_ shot: Shot) async throws -> Data {
        try? await waitForPose()
        if shot == .website, current.blank { throw PreviewError("This tab is empty. Open a website first.") }
        let page = shot == .website ? try await Painter.snapshot(site, settled: true) : try await screenPage(settled: true)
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
                let file = desktopFile("png")
                try data.write(to: file)
                show("Saved to Desktop")
            } catch { show(error.localizedDescription) }
        }
    }

    // MARK: State for the terminal

    func state() -> [String: Any] {
        var result: [String: Any] = [
            "url": url, "title": title, "loading": loading, "canGoBack": canGoBack, "canGoForward": canGoForward,
            "device": model.rawValue, "display": display.rawValue, "layout": phone.layout.name,
            "orientation": phone.layout.size.width > phone.layout.size.height ? "landscape" : "portrait",
            "yaw": Double(yaw.target), "pitch": Double(pitch.target), "toolbar": collapsed ? "minimised" : "expanded",
            "viewport": ["width": phone.layout.viewport.width, "height": phone.layout.viewport.height],
            "tab": (tabs.firstIndex { $0 === current } ?? 0) + 1, "tabs": tabs.count, "recording": recorder != nil,
            "keyboard": phone.chromeState.keyboard != nil, "focused": current.focus["focused"] as? Bool ?? false,
        ]
        if let dialog = dialogs.first { result["dialog"] = ["type": dialog.kind, "message": dialog.message] }
        if let preset { (result["angle"], result["pose"]) = (Double(angle), preset.rawValue) }
        if let bottom = phone.chrome.visibleBottom { result["visibleHeight"] = bottom - phone.layout.page.minY }
        if let kind = current.focus["inputType"] as? String, !kind.isEmpty { result["inputType"] = kind }
        if let board = phone.chromeState.keyboard { (result["keyboardType"], result["returnKey"]) = ("\(board.kind)", "\(board.returnKey)") }
        if case .some(.none) = current.viewportMeta { result["warning"] = "No viewport meta tag: Safari lays this page out 980px wide." }
        result.merge(passwordState()) { $1 }
        if let navigationError = current.navigationError { result["error"] = navigationError }
        return result
    }

    func setToolbar(minimised: Bool) { collapsed = minimised; applyLayout() }
    func allowFocus() {
        // A terminal reaching for the page is done with a card that covers it.
        if phone.chromeState.sheet != nil { closeSheet(); endSlide() }
        closeOverview()
        drive(true)
        touched()
    }


    /// A terminal has taken over: keep the page running even if the window is covered or in the background.
    func drive(_ on: Bool) {
        window.driven = on
        watchOcclusion()
    }

    func watchOcclusion() {
        let on = window.driven || recorder != nil
        let detection = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
        guard site.responds(to: detection) else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(site.method(for: detection), to: Setter.self)(site, detection, !on)
    }
}

// MARK: - Page messages

extension Simulator: WKScriptMessageHandler {
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let tab = tab(message.webView) else { return }
        if message.name == ConsoleBridge.message {
            tab.logs.append(["level": body["level"] as? String ?? "log", "message": body["message"] as? String ?? ""])
            if tab.logs.count > 500 { tab.logs.removeFirst(tab.logs.count - 500) }
            return
        }
        switch body["type"] as? String {
        case "focus":
            let focused = body["focused"] as? Bool == true
            // A frame losing focus must not close the keyboard that another one just opened.
            if !focused, body["frame"] as? String != tab.focus["frame"] as? String { return }
            tab.focus = body
            tab.focusFrame = focused ? message.frameInfo : nil
            guard tab === current else { return }
            if phone.chromeState.sheet != nil {
                // The keyboard behind a card changes with the field, but doesn't come forward.
                if phone.chromeState.under != nil { phone.chromeState.under = focused ? board() : nil }
                return
            }
            // iOS ignores focus a page takes for itself; the keyboard only answers a person.
            if focused, CACurrentMediaTime() < focusAllowed || phone.chromeState.keyboard != nil { showKeyboard() }
            else if !focused, phone.chromeState.draft == nil { dismissKeyboard() }
        case "typing":
            guard tab === current, let before = body["before"] as? String, body["frame"] as? String == tab.focus["frame"] as? String else { return }
            phone.chromeState.keyboard?.follow(before, field: tab.focus)
        case "signIn": signingIn(body, in: tab, message.frameInfo)
        case "signedIn": offerToSave(tab)
        case "scroll" where message.frameInfo.isMainFrame:
            guard tab === current, phone.chromeState.keyboard == nil else { return }
            collapsed = body["collapsed"] as? Bool ?? false
            applyLayout()
        case "meta" where message.frameInfo.isMainFrame:
            tab.viewportMeta = .some(body["viewport"] as? String)
            if tab === current { applyZoom(); applyLayout() }
        default: break
        }
    }
}

// MARK: - WebKit

extension Simulator: WKNavigationDelegate, WKUIDelegate {
    func webView(_ webView: WKWebView, didStartProvisionalNavigation started: WKNavigation!) {
        guard let tab = tab(webView) else { return }
        tab.navigation = started
        tab.navigationError = nil
        publish()
    }

    func webView(_ webView: WKWebView, didCommit current: WKNavigation!) {
        guard let tab = tab(webView) else { return }
        tab.focus = [:]
        tab.focusFrame = nil
        tab.viewportMeta = nil
        tab.blank = false
        tab.choosesOwn = false
        guard tab === current else {
            tab.collapsed = false
            configurePage(tab)
            return
        }
        publish()
        dropSheet()
        phone.chromeState.keyboard = nil
        phone.chromeState.draft = nil
        phone.pan = 0
        endSlide()
        collapsed = false
        applyLayout()
        configurePage()
        stir()
    }

    func webView(_ webView: WKWebView, didFinish finished: WKNavigation!) {
        guard let tab = tab(webView), tab.navigation === finished || tab.navigation == nil else { return }
        tab.navigation = nil
        tab.requested = nil
        publish()
        stir()
        arrived(tab)
        loadIcon(tab)
    }

    func webView(_ webView: WKWebView, didFail failed: WKNavigation!, withError error: any Error) { fail(webView, failed, error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation failed: WKNavigation!, withError error: any Error) { fail(webView, failed, error) }

    private func fail(_ webView: WKWebView, _ failed: WKNavigation?, _ error: any Error) {
        guard let tab = tab(webView), tab.navigation === failed else { return }
        tab.navigation = nil
        if (error as NSError).code != NSURLErrorCancelled {
            tab.navigationError = error.localizedDescription
            if tab === current { show(error.localizedDescription) }
        }
        publish()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard let tab = tab(webView) else { return }
        guard tab === current else { return tab.sleep() }
        show("The page stopped responding and was reloaded.")
        webView.reload()
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard let opener = tab(webView) else { return nil }
        // WebKit loads the page itself, and needs this configuration to connect the tab to the one that opened it.
        let site = Self.makeSite(configuration)
        let tab = insert(site, blank: false, after: opener)
        tab.requested = action.request.url
        activate(tab)
        return site
    }

    func webViewDidClose(_ webView: WKWebView) { if let tab = tab(webView) { close(tab) } }

    final class Dialog {
        let kind: String, message: String, alert = NSAlert(), field: NSTextField?
        init(_ kind: String, _ message: String, host: String?, text: String? = nil) {
            (self.kind, self.message) = (kind, message)
            field = text.map { _ in NSTextField(frame: CGRect(x: 0, y: 0, width: 260, height: 24)) }
            field?.stringValue = text ?? ""
            alert.messageText = host ?? "Website"
            alert.informativeText = message
            alert.accessoryView = field
            alert.addButton(withTitle: "OK")
            if kind != "alert" { alert.addButton(withTitle: "Cancel") }
        }
    }

    private func ask(_ dialog: Dialog) async -> Bool {
        dialogs.append(dialog)
        defer { dialogs.removeAll { $0 === dialog } }
        return await dialog.alert.beginSheetModal(for: window) == .alertFirstButtonReturn
    }

    /// Presses a dialog's button for a terminal.
    func answer(_ dialog: Dialog, accept: Bool, text: String? = nil) {
        if let text { dialog.field?.stringValue = text }
        window.endSheet(dialog.alert.window, returnCode: accept ? .alertFirstButtonReturn : .alertSecondButtonReturn)
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
        _ = await ask(Dialog("alert", message, host: webView.url?.host))
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        await ask(Dialog("confirm", message, host: webView.url?.host))
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo) async -> String? {
        let dialog = Dialog("prompt", prompt, host: webView.url?.host, text: defaultText ?? "")
        return await ask(dialog) ? dialog.field?.stringValue : nil
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        if let files = upload {
            upload = nil
            return parameters.allowsMultipleSelection ? files : Array(files.prefix(1))
        }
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
