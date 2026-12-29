import AppKit
import DuoIPC
import SwiftUI

@main
@MainActor
struct Application {
    static func main() {
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { application.run() }
    }
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    private var simulator: Simulator?
    private var toolbar: BrowserToolbar?
    private var listener: Listener?
    private var settings: NSWindow?
    private let passwords = Passwords(file: Passwords.standardFile)

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            let simulator = try Simulator(assets: Assets.locate(),
                                          model: UserDefaults.standard.string(forKey: "device").flatMap(Model.init) ?? .duo, passwords: passwords)
            self.simulator = simulator
            toolbar = BrowserToolbar(simulator)
            overlay(OverlayView(rootView: ControlBar(simulator: simulator)), bottom: 24)
            let notice = OverlayView(rootView: Notice(simulator: simulator))
            notice.interactive = false
            overlay(notice, bottom: 80)
            addMenu()
            simulator.window.delegate = self
            if !simulator.window.setFrameUsingName("Simulator") { simulator.window.center() }
            simulator.window.setFrameAutosaveName("Simulator")
            // Opened by a terminal, the app stays out of the way of whatever you are doing.
            if ProcessInfo.processInfo.arguments.contains("--background") {
                simulator.window.orderBack(nil)
            } else {
                simulator.window.makeKeyAndOrderFront(nil)
                NSApplication.shared.activate()
            }
            listener = try Listener { [weak simulator] request, complete in
                Task { @MainActor in
                    guard let simulator else { return complete(Reply(ok: false, message: "The app is closing.")) }
                    complete(await simulator.handle(request))
                }
            }
        } catch {
            let alert = NSAlert(error: (error as NSError).code == Int(EADDRINUSE) ? PreviewError("Duo Preview is already running.") : error)
            alert.runModal()
            NSApplication.shared.terminate(nil)
        }
    }

    private func overlay(_ view: NSView, bottom: CGFloat) {
        guard let content = simulator?.window.contentView else { return }
        view.translatesAutoresizingMaskIntoConstraints = false
        view.wantsLayer = true
        view.layer?.zPosition = 5
        content.addSubview(view)
        NSLayoutConstraint.activate([
            view.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            view.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -bottom),
        ])
    }

    /// Quitting mid-recording saves it first.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let simulator, simulator.recorder != nil else { return .terminateNow }
        Task {
            _ = try? await simulator.stopRecording()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func windowDidBecomeKey(_ notification: Notification) { if NSApplication.shared.isActive { simulator?.drive(false) } }

    @objc private func showSettings() {
        if settings == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(settings: AgentSettings(), passwords: PasswordEditor(passwords))))
            window.title = "Settings"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            settings = window
        }
        settings?.makeKeyAndOrderFront(nil)
    }
    @objc private func focusAddress() { toolbar?.focus() }
    @objc private func newTab() { simulator?.newTab(); toolbar?.focus() }
    @objc private func closeTab() { if let simulator { simulator.close(simulator.current) } }
    @objc private func showTabs() { if let simulator { simulator.phone.chromeState.tabs == nil ? simulator.openOverview() : simulator.closeOverview() } }
    @objc private func nextTab() { simulator?.step(1) }
    @objc private func previousTab() { simulator?.step(-1) }
    @objc private func reload() { simulator?.reload() }
    @objc private func goBack() { simulator?.site.goBack() }
    @objc private func goForward() { simulator?.site.goForward() }
    @objc private func demo() { simulator?.open(Assets.demoAddress) }
    @objc private func screenshot() { simulator?.captureToDesktop() }
    @objc private func record() { simulator?.toggleRecording() }
    @objc private func rotate() { simulator?.turn() }
    @objc private func faceFront() { simulator?.look(yaw: 0, pitch: 0) }
    @objc private func pose(_ item: NSMenuItem) { simulator?.choose(Simulator.Preset.allCases[item.tag]) }

    @objc private func device(_ item: NSMenuItem) { simulator?.pick(Model.allCases[item.tag]) }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let simulator else { return true }
        if item.action == #selector(device) { item.state = simulator.model == Model.allCases[item.tag] ? .on : .off }
        return item.action != #selector(pose) || simulator.model.folds
    }

    private func addMenu() {
        let bar = NSMenu()
        func menu(_ title: String, _ items: [NSMenuItem]) {
            let holder = NSMenuItem(), menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            holder.submenu = menu
            bar.addItem(holder)
        }
        func item(_ title: String, _ action: Selector, _ key: String, mine: Bool = true, tag: Int = 0, option: Bool = false, shift: Bool = false) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            if mine { item.target = self }
            if option { item.keyEquivalentModifierMask = [.command, .option] }
            if shift { item.keyEquivalentModifierMask = [.command, .shift] }
            item.tag = tag
            return item
        }
        menu("Duo Preview", [
            item("Settings…", #selector(showSettings), ","),
            .separator(),
            item("Hide Duo Preview", #selector(NSApplication.hide(_:)), "h", mine: false),
            .separator(),
            item("Quit Duo Preview", #selector(NSApplication.terminate(_:)), "q", mine: false),
        ])
        menu("File", [
            item("New Tab", #selector(newTab), "t"),
            item("Open Location…", #selector(focusAddress), "l"),
            item("Open Demo Page", #selector(demo), "d"),
            item("Save Screenshot", #selector(screenshot), "s"),
            item("Start or Stop Recording", #selector(record), "s", shift: true),
            .separator(),
            item("Close Tab", #selector(closeTab), "w"),
            item("Close Window", #selector(NSWindow.performClose(_:)), "W", mine: false),
        ])
        menu("Edit", [
            item("Undo", Selector(("undo:")), "z", mine: false),
            item("Redo", Selector(("redo:")), "Z", mine: false),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x", mine: false),
            item("Copy", #selector(NSText.copy(_:)), "c", mine: false),
            item("Paste", #selector(NSText.paste(_:)), "v", mine: false),
            item("Select All", #selector(NSText.selectAll(_:)), "a", mine: false),
        ])
        menu("Page", [
            item("Reload", #selector(reload), "r"),
            item("Back", #selector(goBack), "["),
            item("Forward", #selector(goForward), "]"),
            .separator(),
            item("Show All Tabs", #selector(showTabs), "\\", shift: true),
            item("Next Tab", #selector(nextTab), "]", shift: true),
            item("Previous Tab", #selector(previousTab), "[", shift: true),
        ])
        menu("Phone", [
            item("iPhone Duo", #selector(device), "1", tag: 0, option: true),
            item("iPhone 13", #selector(device), "2", tag: 1, option: true),
            .separator(),
            item("Closed", #selector(pose), "1", tag: 0),
            item("Book", #selector(pose), "2", tag: 1),
            item("Open", #selector(pose), "3", tag: 2),
            item("Split", #selector(pose), "4", tag: 3),
            .separator(),
            item("Rotate", #selector(rotate), "r", option: true),
            item("Face Front", #selector(faceFront), "0"),
        ])
        NSApplication.shared.mainMenu = bar
    }
}
