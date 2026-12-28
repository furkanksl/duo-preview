import AppKit
import SceneKit

/// The 3D view. Touches on the glass go to the phone; anywhere else, dragging turns the phone around.
@MainActor
final class StageView: SCNView {
    var hitGlass: (CGPoint) -> CGPoint? = { _ in nil }
    var phone: PhoneScreen?
    var onOrbit: (CGFloat, CGFloat) -> Void = { _, _ in }
    var onReset: () -> Void = {}
    var onPinch: (CGFloat) -> Void = { _ in }
    var onResize: () -> Void = {}
    private var touching = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    /// Touching or turning the phone must not take keyboard focus from the page.
    override var acceptsFirstResponder: Bool { false }
    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        onResize()
    }

    override func mouseDown(with event: NSEvent) {
        if let point = hitGlass(convert(event.locationInWindow, from: nil)) {
            touching = true
            phone?.touchDown(point)
        } else if event.clickCount == 2 {
            onReset()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        if touching {
            if let point = hitGlass(convert(event.locationInWindow, from: nil)) { phone?.touchMoved(point) }
        } else {
            onOrbit(event.deltaX, event.deltaY)
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard touching else { return }
        touching = false
        phone?.touchUp(hitGlass(convert(event.locationInWindow, from: nil)) ?? CGPoint(x: -100, y: -100), clicks: event.clickCount)
    }

    override func scrollWheel(with event: NSEvent) {
        if let point = hitGlass(convert(event.locationInWindow, from: nil)) { phone?.scroll(with: event, at: point) }
    }

    override func magnify(with event: NSEvent) { onPinch(event.magnification) }
}

/// A critically damped spring: quick to respond, never overshoots.
struct Spring {
    var value: CGFloat
    var target: CGFloat
    var velocity: CGFloat = 0
    var response: CGFloat = 0.5

    init(_ value: CGFloat) { (self.value, target) = (value, value) }
    var settled: Bool { value == target && velocity == 0 }

    mutating func step(_ dt: CGFloat, snap: CGFloat) {
        let omega = 2 * .pi / response
        let offset = value - target
        let drive = (velocity + omega * offset) * dt
        let decay = exp(-omega * dt)
        value = target + (offset + drive) * decay
        velocity = (velocity - omega * drive) * decay
        if abs(value - target) < snap, abs(velocity) < snap * 12 { (value, velocity) = (target, 0) }
    }

    mutating func jump(to next: CGFloat) { (value, target, velocity) = (next, next, 0) }
}
