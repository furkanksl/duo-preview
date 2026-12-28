import AppKit
import SwiftUI

/// The backdrop behind the phone: a quiet studio sweep that follows the Mac's appearance.
final class StageBackdrop: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        paint()
    }
    required init?(coder: NSCoder) { fatalError() }
    override func makeBackingLayer() -> CALayer {
        let layer = CAGradientLayer()
        layer.type = .radial
        layer.startPoint = CGPoint(x: 0.5, y: 0.56)
        layer.endPoint = CGPoint(x: 1.25, y: 1.4)
        return layer
    }
    private func paint() {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        (layer as? CAGradientLayer)?.colors = (dark ? [0.23, 0.10] : [1.0, 0.885]).map { CGColor(gray: $0, alpha: 1) }
    }
    override func viewDidChangeEffectiveAppearance() { paint() }
}

struct ControlBar: View {
    let simulator: Simulator

    var body: some View {
        HStack(spacing: 14) {
            HStack(spacing: 2) {
                pose(.closed, "Closed", "iphone")
                pose(.book, "Book", "book")
                pose(.open, "Open", "rectangle.split.2x1")
                pose(.split, "Split", "rectangle.righthalf.inset.filled")
            }
            Divider().frame(height: 20)
            HStack(spacing: 10) {
                Slider(value: Binding(get: { simulator.angle }, set: { simulator.setAngle($0 < 3 ? 0 : $0 > 177 ? 180 : $0, live: true) }), in: 0...180)
                    .controlSize(.small)
                    .frame(width: 150)
                    .accessibilityLabel("Hinge angle")
                Text("\(Int(simulator.angle.rounded()))°")
                    .monospacedDigit()
                    .frame(width: 34, alignment: .trailing)
            }
            .help("Hinge angle. You can also pinch on the phone.")
            Divider().frame(height: 20)
            Button("Rotate", systemImage: "rotate.right") { simulator.turn() }
                .help("Rotate (⌥⌘R)")
            if simulator.orbited {
                Button("Face front", systemImage: "scope") { simulator.look(yaw: 0, pitch: 0) }
                    .help("Turn the phone to face you")
            }
            VStack(alignment: .leading, spacing: 0) {
                Text("\(Int(simulator.layout.viewport.width)) × \(Int(simulator.layout.viewport.height))")
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                Text(simulator.layout.name).font(.system(size: 10)).foregroundStyle(.secondary)
            }
            .frame(width: 92, alignment: .leading)
            .help("The page's viewport in CSS pixels")
        }
        .font(.system(size: 12))
        .buttonStyle(.borderless)
        .labelStyle(.iconOnly)
        .padding(.leading, 8)
        .padding(.trailing, 16)
        .frame(height: 48)
        .glassEffect(.regular, in: .capsule)
        .fixedSize()
    }

    private func pose(_ preset: Simulator.Preset, _ label: String, _ icon: String) -> some View {
        let selected = simulator.preset == preset
        return Button { simulator.choose(preset) } label: {
            Label(label, systemImage: icon)
                .labelStyle(.titleAndIcon)
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(selected ? AnyShapeStyle(.primary.opacity(0.1)) : AnyShapeStyle(.clear), in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct Notice: View {
    let simulator: Simulator
    var body: some View {
        ZStack {
            if let text = simulator.notice {
                Text(text)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(2)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .glassEffect(.regular, in: .capsule)
                    .transition(.opacity)
            }
        }
        .frame(width: 460, height: 48)
        .animation(.easeOut(duration: 0.18), value: simulator.notice)
        .allowsHitTesting(false)
    }
}

/// Lets clicks through wherever SwiftUI has drawn nothing.
final class OverlayView<Content: View>: NSHostingView<Content> {
    var interactive = true
    override func hitTest(_ point: NSPoint) -> NSView? { interactive ? super.hitTest(point) : nil }
}

/// The window's toolbar: back, forward, address, reload, screenshot.
@MainActor
final class BrowserToolbar: NSObject, NSToolbarDelegate, NSTextFieldDelegate {
    private let simulator: Simulator
    let address = NSTextField()
    private let back = NSToolbarItem(itemIdentifier: .init("back"))
    private let forward = NSToolbarItem(itemIdentifier: .init("forward"))
    private let reload = NSToolbarItem(itemIdentifier: .init("reload"))

    init(_ simulator: Simulator) {
        self.simulator = simulator
        super.init()
        address.placeholderString = "Enter a website address"
        address.font = .systemFont(ofSize: 13)
        address.isBordered = false
        address.drawsBackground = false
        address.focusRingType = .none
        address.alignment = .center
        address.lineBreakMode = .byTruncatingTail
        address.cell?.isScrollable = true
        address.delegate = self
        address.target = self
        address.action = #selector(go)
        address.cell?.sendsActionOnEndEditing = false
        address.setAccessibilityLabel("Website address")
        let toolbar = NSToolbar(identifier: "browser")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.centeredItemIdentifiers = [.init("address")]
        simulator.window.toolbar = toolbar
        simulator.window.toolbarStyle = .unified
        simulator.window.titleVisibility = .hidden
        simulator.window.titlebarAppearsTransparent = true
        follow()
    }

    private func follow() {
        withObservationTracking {
            if address.currentEditor() == nil { address.stringValue = simulator.url }
            back.isEnabled = simulator.canGoBack
            forward.isEnabled = simulator.canGoForward
            reload.image = NSImage(systemSymbolName: simulator.loading ? "xmark" : "arrow.clockwise", accessibilityDescription: nil)
            reload.toolTip = simulator.loading ? "Stop" : "Reload"
        } onChange: { [weak self] in Task { @MainActor in self?.follow() } }
    }

    func focus() {
        simulator.window.makeFirstResponder(address)
        address.selectText(nil)
    }

    @objc private func go() {
        let text = address.stringValue
        simulator.window.makeFirstResponder(simulator.site)
        simulator.open(text)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        address.abortEditing()
        address.stringValue = simulator.url
        simulator.window.makeFirstResponder(simulator.site)
        return true
    }

    @objc private func press(_ item: NSToolbarItem) {
        switch item.itemIdentifier.rawValue {
        case "back": simulator.site.goBack()
        case "forward": simulator.site.goForward()
        case "reload": simulator.loading ? simulator.site.stopLoading() : simulator.reload()
        default: simulator.captureToDesktop()
        }
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.init("back"), .init("forward"), .flexibleSpace, .init("address"), .init("reload"), .flexibleSpace, .init("screenshot")]
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(toolbar) }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        func button(_ item: NSToolbarItem, _ symbol: String, _ label: String) -> NSToolbarItem {
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            item.label = label
            item.toolTip = label
            item.target = self
            item.action = #selector(press)
            item.isBordered = true
            item.autovalidates = false
            return item
        }
        switch id.rawValue {
        case "back": return button(back, "chevron.left", "Back")
        case "forward": return button(forward, "chevron.right", "Forward")
        case "reload": return button(reload, "arrow.clockwise", "Reload")
        case "screenshot": return button(NSToolbarItem(itemIdentifier: id), "camera", "Save a screenshot to the Desktop")
        case "address":
            let item = NSToolbarItem(itemIdentifier: id)
            let holder = NSView()
            holder.addSubview(address)
            address.translatesAutoresizingMaskIntoConstraints = false
            holder.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                address.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: 14),
                address.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -14),
                address.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
                holder.heightAnchor.constraint(equalToConstant: 34),
                holder.widthAnchor.constraint(greaterThanOrEqualToConstant: 220),
                holder.widthAnchor.constraint(lessThanOrEqualToConstant: 460),
            ])
            let wide = holder.widthAnchor.constraint(equalToConstant: 460)
            wide.priority = .defaultLow
            wide.isActive = true
            item.view = holder
            item.label = "Address"
            return item
        default: return nil
        }
    }
}
