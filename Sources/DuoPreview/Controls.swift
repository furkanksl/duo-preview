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

    /// The same sweep as an image, for recordings.
    static func picture(dark: Bool) -> CGImage {
        let size = CGSize(width: 960, height: 720), space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let shades = (dark ? [0.23, 0.10] : [1.0, 0.885]).map { CGColor(srgbRed: $0, green: $0, blue: $0, alpha: 1) }
        let gradient = CGGradient(colorsSpace: space, colors: shades as CFArray, locations: nil)!
        context.translateBy(x: size.width * 0.5, y: size.height * 0.56)
        context.scaleBy(x: size.width * 0.75, y: size.height * 0.84)
        context.drawRadialGradient(gradient, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 1, options: .drawsAfterEndLocation)
        return context.makeImage()!
    }
}

struct ControlBar: View {
    let simulator: Simulator

    var body: some View {
        HStack(spacing: 14) {
            Menu {
                ForEach(Model.allCases, id: \.self) { model in
                    Toggle(model.title, isOn: Binding(get: { simulator.model == model }, set: { _ in simulator.pick(model) }))
                }
            } label: {
                Text(simulator.model.title).fontWeight(.medium)
            }
            .menuStyle(.button)
            .fixedSize()
            .help("Change phone")
            .accessibilityLabel("Phone")
            Divider().frame(height: 22)
            Button { simulator.turn() } label: { PhoneIcon(kind: .rotate).frame(width: 40, height: 36).contentShape(.rect) }
                .buttonStyle(.plain)
                .help("Rotate (⌥⌘R)")
                .accessibilityLabel("Rotate")
            if simulator.model.folds { folding }
            Divider().frame(height: 20)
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
        .padding(.leading, 12)
        .padding(.trailing, 16)
        .frame(height: 48)
        .glassEffect(.regular, in: .capsule)
        .fixedSize()
    }

    @ViewBuilder private var folding: some View {
            Divider().frame(height: 22)
            HStack(spacing: 4) {
                pose(.closed, "Closed", 1)
                pose(.book, "Book", 2)
                pose(.open, "Open", 3)
                pose(.split, "Split", 4)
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
    }

    private func pose(_ preset: Simulator.Preset, _ label: String, _ key: Int) -> some View {
        let selected = simulator.preset == preset
        return Button { simulator.choose(preset) } label: {
            PhoneIcon(kind: .pose(preset))
                .foregroundStyle(selected ? Color.blue : Color.primary)
                .frame(width: 44, height: 36)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("\(label) (⌘\(key))")
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Outlines of the phone in each pose, drawn in the current foreground style.
struct PhoneIcon: View {
    enum Kind { case rotate, pose(Simulator.Preset) }
    let kind: Kind

    var body: some View {
        Canvas { context, size in
            context.translateBy(x: size.width / 2, y: size.height / 2)
            let line = StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
            func outline(_ path: Path) {
                context.fill(path, with: .style(.foreground.opacity(0.2)))
                context.stroke(path, with: .style(.foreground), style: line)
            }
            func bar(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat) {
                context.stroke(Path { $0.move(to: CGPoint(x: x - width / 2, y: y)); $0.addLine(to: CGPoint(x: x + width / 2, y: y)) },
                               with: .style(.foreground), style: line)
            }
            switch kind {
            case .pose(.closed):
                // Square at the hinge, round at the free edge, like the real cover.
                outline(Path(roundedRect: CGRect(x: -7, y: -9.5, width: 14, height: 19),
                             cornerRadii: .init(topLeading: 1.5, bottomLeading: 1.5, bottomTrailing: 4.5, topTrailing: 4.5)))
                context.fill(Path(ellipseIn: CGRect(x: 2.4, y: -6.9, width: 2, height: 2)), with: .style(.foreground))
                bar(0, 6.2, 4)
            case .pose(.book):
                // Both halves lean in towards the hinge.
                outline(Path { path in
                    path.move(to: CGPoint(x: -9.6, y: -9))
                    path.addLine(to: CGPoint(x: 0, y: -6.6))
                    path.addLine(to: CGPoint(x: 9.6, y: -9))
                    path.addQuadCurve(to: CGPoint(x: 12, y: -7), control: CGPoint(x: 12, y: -9.6))
                    path.addLine(to: CGPoint(x: 12, y: 7))
                    path.addQuadCurve(to: CGPoint(x: 9.6, y: 9), control: CGPoint(x: 12, y: 9.6))
                    path.addLine(to: CGPoint(x: 0, y: 6.6))
                    path.addLine(to: CGPoint(x: -9.6, y: 9))
                    path.addQuadCurve(to: CGPoint(x: -12, y: 7), control: CGPoint(x: -12, y: 9.6))
                    path.addLine(to: CGPoint(x: -12, y: -7))
                    path.addQuadCurve(to: CGPoint(x: -9.6, y: -9), control: CGPoint(x: -12, y: -9.6))
                    path.closeSubpath()
                })
            case .pose(.open):
                outline(Path(roundedRect: CGRect(x: -12.5, y: -9, width: 25, height: 18), cornerRadius: 4.5))
                bar(0, 5.6, 6)
            case .pose(.split):
                outline(Path(roundedRect: CGRect(x: -12.5, y: -9, width: 25, height: 18), cornerRadius: 4.5))
                context.stroke(Path { $0.move(to: CGPoint(x: 0, y: -9)); $0.addLine(to: CGPoint(x: 0, y: 9)) }, with: .style(.foreground), style: line)
                bar(-6.2, 5.6, 3)
                bar(6.2, 5.6, 3)
            case .rotate:
                context.stroke(Path(roundedRect: CGRect(x: -7, y: -7, width: 14, height: 14), cornerRadius: 2.5), with: .style(.foreground), style: line)
                for turn in [0.0, 180] {
                    var arrow = context
                    arrow.rotate(by: .degrees(turn))
                    // From beside the top left corner, curling over it to the right.
                    arrow.stroke(Path { path in
                        path.move(to: CGPoint(x: -12, y: -5.5))
                        path.addQuadCurve(to: CGPoint(x: -4.5, y: -12), control: CGPoint(x: -12, y: -12))
                        path.move(to: CGPoint(x: -6.8, y: -14.6))
                        path.addLine(to: CGPoint(x: -4, y: -12))
                        path.addLine(to: CGPoint(x: -6.8, y: -9.4))
                    }, with: .style(.foreground), style: line)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

struct Notice: View {
    let simulator: Simulator
    var body: some View {
        ZStack {
            if let start = simulator.recording, simulator.notice == nil {
                HStack(spacing: 7) {
                    Circle().fill(.red).frame(width: 8, height: 8)
                    Text(start, style: .timer).monospacedDigit()
                }
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .glassEffect(.regular, in: .capsule)
                .accessibilityLabel("Recording")
                .transition(.opacity)
            }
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
        .animation(.easeOut(duration: 0.18), value: simulator.recording)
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
    private let record = NSToolbarItem(itemIdentifier: .init("record"))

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
            let recording = simulator.recording != nil
            record.image = NSImage(systemSymbolName: recording ? "stop.circle.fill" : "record.circle", accessibilityDescription: record.label)?
                .withSymbolConfiguration(recording ? .init(paletteColors: [.white, .systemRed]) : .init(scale: .medium))
            record.label = recording ? "Stop recording" : "Record"
            record.toolTip = recording ? "Stop and save to the Desktop (⇧⌘S)" : "Record the phone (⇧⌘S)"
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
        case "record": simulator.toggleRecording()
        default: simulator.captureToDesktop()
        }
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.init("back"), .init("forward"), .flexibleSpace, .init("address"), .init("reload"), .flexibleSpace, .init("record"), .init("screenshot")]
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
        case "record": return button(record, "record.circle", "Record")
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
