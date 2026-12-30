import AppKit
import WebKit

/// The phone's screen as a flat view: the live page with Safari's controls over it, laid out in CSS pixels
/// and scaled to whatever size the glass is on the Mac.
///
/// It stays in the window at all times. Face-on it is what you see; while the phone is bent it sits behind
/// the 3D view, still running, and touches found on the glass are handed to it by position.
@MainActor
final class PhoneScreen: NSView, @preconcurrency NSTextInputClient, NSMenuItemValidation {
    /// The current tab's page.
    var site: WKWebView {
        didSet {
            guard site !== oldValue else { return }
            glide?.cancel()
            gliding = nil
            oldValue.removeFromSuperview()
            pageClip.addSubview(site)
            arrange()
        }
    }
    var layout: ScreenLayout { didSet { if layout != oldValue { arrange() } } }
    var chromeState = ScreenChrome.State() { didSet { if chromeState != oldValue { refreshChrome() } } }
    private(set) var chrome: ScreenChrome
    /// How far the page has been pushed up to keep a field clear of the keyboard.
    var pan: CGFloat = 0 { didSet { shownPan = pan } }
    /// Where the page is on its way there.
    var shownPan: CGFloat = 0 { didSet { if shownPan != oldValue { arrange() } } }
    var onAction: (ScreenChrome.Action) -> Void = { _ in }
    var onTouch: () -> Void = {}
    /// The address bar was swiped this far from where it rests, and whether the finger has left it.
    var onSlide: (CGFloat, Bool) -> Void = { _, _ in }
    /// A finger or trackpad moved the tab overview or the list of passwords.
    var onGrid: (CGFloat) -> Void = { _ in }
    /// Called whenever something drawn on the screen may have changed.
    var onChange: () -> Void = {}

    /// The 3D glass is showing the page instead. Only transparent, never hidden, or WebKit would stop drawing it.
    var lowered = false { didSet { alphaValue = lowered ? 0 : 1 } }

    private let content = FlippedView()
    private let pageClip = FlippedView()
    private let controls = ChromeView()
    private let outline = CAShapeLayer()

    init(site: WKWebView, layout: ScreenLayout) {
        self.site = site
        self.layout = layout
        chrome = ScreenChrome(layout: layout, state: .init())
        super.init(frame: CGRect(origin: .zero, size: layout.size))
        wantsLayer = true
        layer?.mask = outline
        pageClip.wantsLayer = true
        pageClip.layer?.masksToBounds = true
        content.wantsLayer = true
        addSubview(content)
        content.addSubview(pageClip)
        pageClip.addSubview(site)
        content.addSubview(controls)
        controls.screen = self
        arrange()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    /// Only while an address is being typed. Otherwise pressing an on-screen key would take the Mac's keyboard
    /// focus from the page, which would then see its field blur.
    override var acceptsFirstResponder: Bool { chromeState.draft != nil }
    override func hitTest(_ point: NSPoint) -> NSView? { lowered || super.hitTest(point) == nil ? nil : self }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Places the screen on the glass. `edge` is the glass's outline in 0...1 of the screen.
    func place(in rect: CGRect, edge: [CGPoint]) {
        if frame != rect { frame = rect }
        content.frame = bounds
        content.setBoundsSize(layout.size)
        let path = CGMutablePath()
        path.addLines(between: edge.map { CGPoint(x: $0.x * bounds.width, y: $0.y * bounds.height) })
        path.closeSubpath()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        outline.frame = bounds
        outline.path = path
        CATransaction.commit()
    }

    private func arrange() {
        content.setBoundsSize(layout.size)
        pageClip.frame = CGRect(x: layout.page.minX, y: layout.page.minY, width: layout.page.width,
                                height: min(layout.page.height, layout.size.height - layout.page.minY))
        site.frame = CGRect(x: 0, y: -shownPan, width: layout.page.width, height: layout.page.height)
        // Order matters: WebKit rejects a minimum larger than the current maximum.
        site.obscuredContentInsets = NSEdgeInsets(top: 0, left: 0, bottom: layout.obscured, right: 0)
        site.setMinimumViewportInset(NSEdgeInsets(top: 0, left: 0, bottom: layout.leastObscured, right: 0),
                                     maximumViewportInset: NSEdgeInsets(top: 0, left: 0, bottom: layout.mostObscured, right: 0))
        controls.frame = CGRect(origin: .zero, size: layout.size)
        refreshChrome()
    }

    private func refreshChrome() {
        chrome = ScreenChrome(layout: layout, state: chromeState)
        // Behind everything, so scaled edges blend with the page colour and not the 3D view.
        content.layer?.backgroundColor = chromeState.background.cgColor
        controls.needsDisplay = true
        onChange()
    }

    // MARK: Touch

    private enum Touch {
        case control(ScreenChrome.Action?)
        case page(start: CGPoint, decision: Task<Bool, Never>)
        case scroll(last: CGPoint, time: TimeInterval, velocity: CGVector)
        case drag
        case grid(last: CGPoint)
        case slide(start: CGFloat)
        /// Moving a long address along while it is being typed.
        case draft(last: CGFloat)
        /// Swiping in from the side of the page: back, or forward from the far side.
        case edge(start: CGFloat, forward: Bool)
    }
    private var trackpadSlide: CGFloat?
    static let edgeReach: CGFloat = 22, edgeCommit: CGFloat = 70
    private var touch: Touch?
    private var origin: CGPoint?
    /// Where the finger is, drawn as a dot in recordings so viewers can follow along.
    private(set) var finger: CGPoint?
    var showsFinger = false
    private var fingerTask: Task<Void, Never>?
    private var wantsDrag = false
    private var glide: Task<Void, Never>?
    /// Where the glide under way began.
    private var gliding: CGPoint?

    /// Points are in CSS pixels of the whole screen.
    func touchDown(_ point: CGPoint) {
        stopGliding()
        wantsDrag = false
        origin = point
        fingerTask?.cancel()
        finger = point
        onTouch()
        if chrome.covers(point) {
            let action = chrome.action(at: point)
            chromeState.pressed = action
            touch = .control(action)
            return
        }
        if chromeState.draft != nil { onAction(.dismiss) }
        let decision = Task { await self.sendTouch("start", point) == "drag" }
        touch = .page(start: point, decision: decision)
        Task { if await decision.value { wantsDrag = true } }
    }

    func touchMoved(_ point: CGPoint) {
        finger = point
        switch touch {
        case .control(let action):
            chromeState.pressed = chrome.action(at: point) == action ? action : nil
            if chromeState.tabs != nil || chrome.cardOverflow > 0, let origin, hypot(point.x - origin.x, point.y - origin.y) > 7 {
                chromeState.pressed = nil
                touch = .grid(last: point)
            }
            if action == .address, chromeState.draft != nil, let origin, abs(point.x - origin.x) > 7 {
                scrollDraft(by: point.x - origin.x)
                touch = .draft(last: point.x)
            } else if action == .address, chromeState.draft == nil, let origin, abs(point.x - origin.x) > 7 {
                chromeState.pressed = nil
                touch = .slide(start: origin.x)
                onSlide(point.x - origin.x, false)
            }
        case .draft(let last):
            scrollDraft(by: point.x - last)
            touch = .draft(last: point.x)
        case .slide(let start): onSlide(point.x - start, false)
        case .edge(let start, let forward):
            chromeState.edge = forward ? min(0, point.x - start) : max(0, point.x - start)
        case .grid(let last):
            onGrid(point.y - last.y)
            touch = .grid(last: point)
        case .page(let start, _):
            let dx = point.x - start.x
            guard hypot(dx, point.y - start.y) > 7 else { return }
            let sideways = abs(dx) > abs(point.y - start.y)
            if sideways, dx > 0, start.x < layout.page.minX + Self.edgeReach, chromeState.canGoBack {
                touch = .edge(start: start.x, forward: false)
            } else if sideways, dx < 0, start.x > layout.page.maxX - Self.edgeReach, chromeState.canGoForward {
                touch = .edge(start: start.x, forward: true)
            } else if wantsDrag {
                mouse(.leftMouseDown, start)
                mouse(.leftMouseDragged, point)
                touch = .drag
            } else {
                scroll(by: CGVector(dx: point.x - start.x, dy: point.y - start.y), at: point, phase: .began)
                touch = .scroll(last: point, time: ProcessInfo.processInfo.systemUptime, velocity: .zero)
            }
            Task { _ = await sendTouch("move", point) }
        case .scroll(let last, let time, let velocity):
            let now = ProcessInfo.processInfo.systemUptime, dt = max(0.001, now - time)
            let delta = CGVector(dx: point.x - last.x, dy: point.y - last.y)
            scroll(by: delta, at: point, phase: .changed)
            let blend = min(1, dt * 30)
            touch = .scroll(last: point, time: now, velocity: CGVector(
                dx: velocity.dx + (delta.dx / dt - velocity.dx) * blend, dy: velocity.dy + (delta.dy / dt - velocity.dy) * blend))
            Task { _ = await sendTouch("move", point) }
        case .drag:
            mouse(.leftMouseDragged, point)
            Task { _ = await sendTouch("move", point) }
        case nil: break
        }
        onChange()
    }

    func touchUp(_ point: CGPoint, clicks: Int = 1) {
        defer { touch = nil }
        // Long enough for a quick tap to be seen.
        fingerTask = Task {
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled else { return }
            finger = nil
            if showsFinger { onChange() }
        }
        switch touch {
        case .control(let action):
            chromeState.pressed = nil
            if let action, chrome.action(at: point) == action {
                if action == .address, chromeState.draft != nil { address.click(at: chrome.draftIndex(at: point.x), count: clicks) } else { onAction(action) }
            }
        case .page(let start, let decision):
            Task {
                _ = await decision.value
                if await sendTouch("end", start) != "drag" { click(at: start, clicks: clicks) }
            }
        case .scroll(let last, let time, let velocity):
            scroll(by: .zero, at: last, phase: .ended)
            Task { _ = await sendTouch("end", point) }
            if ProcessInfo.processInfo.systemUptime - time < 0.08 { coast(from: last, velocity) }
        case .drag:
            mouse(.leftMouseUp, point)
            Task { _ = await sendTouch("end", point) }
        case .slide(let start): onSlide(point.x - start, true)
        case .edge(_, let forward):
            let far = abs(chromeState.edge) >= Self.edgeCommit
            chromeState.edge = 0
            Task { _ = await sendTouch("cancel", point) }
            if far { onAction(forward ? .forward : .back) }
        case .draft, .grid, nil: break
        }
        onChange()
    }

    /// A tap on the page, delivered as real mouse events so the page sees a trusted click.
    func click(at point: CGPoint, clicks: Int = 1) {
        window?.makeFirstResponder(site)
        mouse(.leftMouseDown, point, clicks: clicks)
        mouse(.leftMouseUp, point, clicks: clicks)
        Task {
            // Focus events don't fire while the Mac is in another app, so ask as well.
            try? await Task.sleep(for: .milliseconds(40))
            _ = try? await site.callAsyncJavaScript("duoSite.report()", contentWorld: SiteBridge.world)
            onChange()
        }
    }

    private func sendTouch(_ phase: String, _ point: CGPoint) async -> String {
        let page = CGPoint(x: point.x - layout.page.minX, y: point.y - layout.page.minY + pan)
        let result = try? await site.callAsyncJavaScript("return window.__duo?.touch(phase, x, y) ?? ''",
                                                         arguments: ["phase": phase, "x": page.x, "y": page.y], contentWorld: .page)
        return result as? String ?? ""
    }

    private func windowPoint(_ point: CGPoint) -> CGPoint { content.convert(point, to: nil) }

    private func mouse(_ type: NSEvent.EventType, _ point: CGPoint, clicks: Int = 1) {
        guard let window, let event = NSEvent.mouseEvent(
            with: type, location: windowPoint(point), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: type == .leftMouseUp ? 0 : 1
        ) else { return }
        switch type {
        case .leftMouseDown: site.mouseDown(with: event)
        case .leftMouseDragged: site.mouseDragged(with: event)
        default: site.mouseUp(with: event)
        }
    }

    private func scroll(by delta: CGVector, at point: CGPoint, phase: NSEvent.Phase, momentum: Bool = false) {
        guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                  wheel1: Int32(delta.dy.rounded()), wheel2: Int32(delta.dx.rounded()), wheel3: 0) else { return }
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setIntegerValueField(momentum ? .scrollWheelEventMomentumPhase : .scrollWheelEventScrollPhase,
                                   value: phase == .began ? 1 : phase == .ended ? (momentum ? 3 : 4) : 2)
        forward(event, at: point)
    }

    /// A trackpad or wheel scroll over the glass.
    func scroll(with event: NSEvent, at point: CGPoint) {
        stopGliding()
        if chromeState.tabs != nil || chromeState.sheet != nil { return onGrid(event.scrollingDeltaY) }
        if chromeState.draft != nil, chrome.action(at: point) == .address {
            // A plain mouse wheel only goes up and down.
            let (dx, dy) = (event.scrollingDeltaX, event.scrollingDeltaY)
            return scrollDraft(by: abs(dx) >= abs(dy) ? dx : dy)
        }
        // Two fingers sideways on the address bar do what a swipe does.
        if event.phase == .began { trackpadSlide = chrome.action(at: point) == .address && chromeState.draft == nil ? 0 : nil }
        if let moved = trackpadSlide {
            let next = moved + event.scrollingDeltaX
            if event.phase == .ended || event.phase == .cancelled {
                trackpadSlide = nil
                onSlide(next, true)
            } else if event.phase == .changed || event.phase == .began {
                trackpadSlide = next
                onSlide(next, false)
            }
            return
        }
        guard !chromeState.blank, layout.page.contains(point), chrome.keyboardTop.map({ point.y < $0 }) ?? true, let copy = event.cgEvent?.copy() else { return }
        forward(copy, at: point)
        onChange()
    }

    private func forward(_ event: CGEvent, at point: CGPoint) {
        // A trackpad's event names its window, but a copy forgets where in it. Without a window it reports
        // screen coordinates, which WebKit reads as window coordinates, so give it the position it will assume.
        for field in [51, 91, 92] { event.setIntegerValueField(CGEventField(rawValue: UInt32(field))!, value: 0) }
        let target = windowPoint(point)
        event.location = CGPoint(x: target.x, y: (NSScreen.screens.first?.frame.height ?? 0) - target.y)
        if let scroll = NSEvent(cgEvent: event) { site.scrollWheel(with: scroll) }
    }

    /// WebKit has to hear that a glide is over before the next touch, or it keeps sending that one to the same area.
    private func stopGliding() {
        glide?.cancel()
        glide = nil
        if let gliding { scroll(by: .zero, at: gliding, phase: .ended, momentum: true) }
        gliding = nil
    }

    /// Keeps moving after a flick, slowing the way iOS does.
    private func coast(from point: CGPoint, _ initial: CGVector) {
        guard hypot(initial.dx, initial.dy) > 120 else { return }
        gliding = point
        glide = Task {
            var velocity = initial, phase = NSEvent.Phase.began
            var last = ProcessInfo.processInfo.systemUptime
            while hypot(velocity.dx, velocity.dy) > 16 {
                try? await Task.sleep(for: .milliseconds(8))
                if Task.isCancelled { return }
                let now = ProcessInfo.processInfo.systemUptime, dt = now - last
                last = now
                scroll(by: CGVector(dx: velocity.dx * dt, dy: velocity.dy * dt), at: point, phase: phase, momentum: true)
                phase = .changed
                let decay = pow(0.998, dt * 1000)
                velocity = CGVector(dx: velocity.dx * decay, dy: velocity.dy * decay)
                onChange()
            }
            stopGliding()
        }
    }

    // MARK: Mac events when the screen is face-on

    private func screenPoint(_ event: NSEvent) -> CGPoint { content.convert(event.locationInWindow, from: nil) }
    override func mouseDown(with event: NSEvent) { touchDown(screenPoint(event)) }
    override func mouseDragged(with event: NSEvent) { touchMoved(screenPoint(event)) }
    override func mouseUp(with event: NSEvent) { touchUp(screenPoint(event), clicks: event.clickCount) }
    override func scrollWheel(with event: NSEvent) { scroll(with: event, at: screenPoint(event)) }
    override func rightMouseDown(with event: NSEvent) {
        if !chrome.covers(screenPoint(event)) { site.rightMouseDown(with: event) }
    }

    // MARK: Typing an address on the phone. Page fields get the Mac keyboard directly from WebKit.

    let address = AddressEditor()

    func beginDraft(_ text: String) {
        address.begin(text)
        chromeState.draft = text
        chromeState.draftSelection = address.selection
        chromeState.draftScroll = 0
        address.onChange = { [weak self] in self?.showDraft() }
    }

    /// Draws what the editor now holds, moving along to keep the end that changed in view.
    private func showDraft() {
        guard chromeState.draft != nil else { return }
        let before = chromeState.draftSelection, after = address.selection, text = address.text
        guard text != chromeState.draft || after != before else { return }
        var next = chromeState
        (next.draft, next.draftSelection) = (text, after)
        chromeState = next
        let everything = after.length > 0 && after.length == (text as NSString).length
        guard let box = chrome.draftBox, !everything else { return scrollDraft(by: 0) }
        let edge = after.location != before.location && NSMaxRange(after) == NSMaxRange(before) ? after.location : NSMaxRange(after)
        let x = ScreenChrome.draftOffset(text, edge), scroll = chromeState.draftScroll
        scrollDraft(by: x < scroll ? scroll - x : x + 3 > scroll + box.width ? scroll + box.width - x - 3 : 0)
    }

    private func scrollDraft(by dx: CGFloat) {
        let next = min(chrome.draftOverflow, max(0, chromeState.draftScroll - dx))
        if next != chromeState.draftScroll { chromeState.draftScroll = next }
    }

    @objc func undo(_ sender: Any?) { address.undo.undo() }
    @objc func redo(_ sender: Any?) { address.undo.redo() }
    /// The page is inside this view, so its own undo would stop here if this always answered.
    override func responds(to selector: Selector!) -> Bool {
        if selector == #selector(undo(_:)) || selector == #selector(redo(_:)) { return chromeState.draft != nil }
        return super.responds(to: selector)
    }
    @objc func cut(_ sender: Any?) { if chromeState.draft != nil { address.cutSelection() } }
    @objc func copy(_ sender: Any?) { if chromeState.draft != nil { address.copySelection() } }
    @objc func paste(_ sender: Any?) { if chromeState.draft != nil { address.pasteText() } }
    override func selectAll(_ sender: Any?) { if chromeState.draft != nil { address.perform(#selector(NSResponder.selectAll(_:))) } }
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard chromeState.draft != nil else { return false }
        switch item.action {
        case #selector(cut(_:)), #selector(copy(_:)): return address.selection.length > 0
        case #selector(undo(_:)): return address.undo.canUndo
        case #selector(redo(_:)): return address.undo.canRedo
        default: return true
        }
    }

    var onText: (String) -> Void = { _ in }
    var onCommand: (Selector) -> Void = { _ in }
    override func keyDown(with event: NSEvent) { interpretKeyEvents([event]) }
    override func doCommand(by selector: Selector) { onCommand(selector) }
    func insertText(_ string: Any, replacementRange: NSRange) {
        onText((string as? NSAttributedString)?.string ?? string as? String ?? "")
    }
    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {}
    func unmarkText() {}
    func selectedRange() -> NSRange { chromeState.draft != nil ? address.selection : NSRange(location: 0, length: 0) }
    func markedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }
    func hasMarkedText() -> Bool { false }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect { .zero }
    func characterIndex(for point: NSPoint) -> Int { 0 }
}

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

private final class ChromeView: NSView {
    weak var screen: PhoneScreen?
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func draw(_ dirtyRect: NSRect) { screen?.chrome.draw() }
}
