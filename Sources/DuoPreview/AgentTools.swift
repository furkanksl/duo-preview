import AppKit
import Observation
import SwiftUI

/// The pieces that let a coding agent find and drive the app. Each is a link into the app, so updating the app updates them.
struct AgentTool: Identifiable {
    enum Status { case installed, absent
        /// A link of ours that leads to another copy of the app, or to one that has gone.
        case outdated
        /// Something of the user's has the name.
        case taken
        /// The agent it is for isn't on this Mac.
        case unavailable
    }

    let title: String
    let detail: String
    let source: URL
    let link: URL
    /// The folder that shows the agent is here.
    var host: URL?
    var id: String { link.path }

    static func all(app: URL, home: URL) -> [AgentTool] {
        let skill = app.appending(path: "Contents/Resources/skills/duo-preview")
        func agent(_ title: String, _ folder: String) -> AgentTool {
            AgentTool(title: title, detail: "Skill that teaches it when and how to use duo", source: skill,
                      link: home.appending(path: "\(folder)/skills/duo-preview"), host: home.appending(path: folder))
        }
        return [
            AgentTool(title: "duo command", detail: "Controls the phone from a terminal", source: app.appending(path: "Contents/Helpers/duo"),
                      link: home.appending(path: ".local/bin/duo")),
            agent("Claude Code", ".claude"), agent("Codex", ".codex"),
        ]
    }

    var status: Status {
        let files = FileManager.default
        if let host, !files.fileExists(atPath: host.path) { return .unavailable }
        guard let target = try? files.destinationOfSymbolicLink(atPath: link.path) else {
            return files.fileExists(atPath: link.path) ? .taken : .absent
        }
        if target == source.path { return files.fileExists(atPath: target) ? .installed : .outdated }
        return target.contains("/Duo Preview.app/Contents/") ? .outdated : .taken
    }

    func install() throws {
        let files = FileManager.default
        guard files.fileExists(atPath: source.path) else { throw PreviewError("This copy of the app is incomplete. Rebuild it with scripts/build.") }
        // macOS runs a freshly downloaded app from a temporary place, where a link would soon lead nowhere.
        guard !source.path.contains("/AppTranslocation/") else { throw PreviewError("Move Duo Preview to your Applications folder, open it again, then install.") }
        switch status {
        case .installed, .unavailable: return
        case .taken: throw PreviewError("Something else is already at \(shown). Move it away first.")
        case .outdated: try files.removeItem(at: link)
        case .absent: break
        }
        try files.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.createSymbolicLink(at: link, withDestinationURL: source)
    }

    /// Only ever takes away a link of ours.
    func remove() throws {
        guard [.installed, .outdated].contains(status) else { return }
        try FileManager.default.removeItem(at: link)
    }

    var shown: String { (link.path as NSString).abbreviatingWithTildeInPath }
}

@MainActor
@Observable
final class AgentSettings {
    let tools: [AgentTool]
    private(set) var status: [String: AgentTool.Status] = [:]
    private(set) var problem: String?
    /// Whether new terminals find `duo` by name, once known.
    private(set) var onPath: Bool?

    init(app: URL = Bundle.main.bundleURL, home: URL = .homeDirectory) {
        tools = AgentTool.all(app: app, home: home)
        refresh()
    }

    var missing: [AgentTool] { tools.filter { [.absent, .outdated].contains(status[$0.id]) } }

    func refresh() { status = Dictionary(uniqueKeysWithValues: tools.map { ($0.id, $0.status) }) }
    func install(_ chosen: [AgentTool]) { change { for tool in chosen { try tool.install() } } }
    func remove(_ tool: AgentTool) { change { try tool.remove() } }

    private func change(_ work: () throws -> Void) {
        problem = nil
        do { try work() } catch { problem = error.localizedDescription }
        refresh()
    }

    /// Asks the user's own shell, since an app isn't given the PATH their terminal has.
    func checkPath() async {
        let folder = tools[0].link.deletingLastPathComponent().path
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        onPath = await Task.detached {
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: shell)
            process.arguments = ["-lic", "/usr/bin/printenv PATH"]
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return nil }
            // A profile that waits for something mustn't leave a shell behind.
            DispatchQueue.global().asyncAfter(deadline: .now() + 8) { if process.isRunning { process.terminate() } }
            let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            guard let path = text.split(separator: "\n").last(where: { $0.contains("/usr/bin") }) else { return nil }
            return path.split(separator: ":").contains { $0 == folder }
        }.value
    }
}

struct SettingsView: View {
    let settings: AgentSettings
    let passwords: PasswordEditor

    var body: some View {
        TabView {
            SwiftUI.Tab("Passwords", systemImage: "key.fill") { PasswordSettings(editor: passwords) }
            SwiftUI.Tab("Agents", systemImage: "terminal") { AgentToolsView(settings: settings) }
        }
        .padding(.top, 8)
    }
}

struct AgentToolsView: View {
    let settings: AgentSettings
    private let line = #"export PATH="$HOME/.local/bin:$PATH""#

    var body: some View {
        Form {
            Section {
                ForEach(settings.tools) { tool in row(tool) }
            } header: {
                Text("Coding agents")
                Text("Let agents open sites, tap, type, rotate, record and take screenshots on the phone.")
            } footer: {
                HStack {
                    if let problem = settings.problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
                    Spacer()
                    if settings.missing.count > 1 {
                        Button("Install All") { settings.install(settings.missing) }.buttonStyle(.borderedProminent)
                    }
                }
            }
            if settings.onPath == false, settings.status[settings.tools[0].id] == .installed {
                Section {
                    LabeledContent {
                        Button("Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(line, forType: .string)
                        }
                    } label: {
                        Text("Your terminal doesn't look in ~/.local/bin")
                        Text("Agents with the skill will still find it. To type duo yourself, add this to your shell's profile, such as ~/.zshrc:")
                        Text(line).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
        .task { await settings.checkPath() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in settings.refresh() }
    }

    private func row(_ tool: AgentTool) -> some View {
        let status = settings.status[tool.id] ?? .absent
        return LabeledContent {
            HStack(spacing: 10) {
                switch status {
                case .installed:
                    Label("Installed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    Button("Remove") { settings.remove(tool) }.accessibilityLabel("Remove \(tool.title)")
                case .absent: Button("Install") { settings.install([tool]) }.accessibilityLabel("Install \(tool.title)")
                case .outdated: Button("Update") { settings.install([tool]) }.accessibilityLabel("Update \(tool.title)")
                case .taken: Text("Name in use").foregroundStyle(.secondary)
                case .unavailable: Text("Not on this Mac").foregroundStyle(.secondary)
                }
            }
        } label: {
            Text(tool.title)
            Text(status == .taken ? "Something else is at \(tool.shown)" : status == .outdated ? "Linked to another copy of the app" : tool.detail)
        }
    }
}
