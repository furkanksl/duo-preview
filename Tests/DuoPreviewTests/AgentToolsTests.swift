import Foundation
import Testing
@testable import DuoPreview

@MainActor
@Test func agentToolsInstallAndLeaveOtherThingsAlone() throws {
    let files = FileManager.default, root = files.temporaryDirectory.appending(path: "duo-tools-\(UUID().uuidString)")
    defer { try? files.removeItem(at: root) }
    let home = root.appending(path: "home")
    func app(_ place: String) throws -> URL {
        let app = root.appending(path: "\(place)/Duo Preview.app")
        try files.createDirectory(at: app.appending(path: "Contents/Resources/skills/duo-preview"), withIntermediateDirectories: true)
        try files.createDirectory(at: app.appending(path: "Contents/Helpers"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: app.appending(path: "Contents/Helpers/duo"))
        return app
    }
    try files.createDirectory(at: home.appending(path: ".claude"), withIntermediateDirectories: true)
    let settings = AgentSettings(app: try app("one"), home: home)
    func status(_ settings: AgentSettings) -> [AgentTool.Status?] { settings.tools.map { settings.status[$0.id] } }
    #expect(status(settings) == [.absent, .absent, .unavailable])

    settings.install(settings.missing)
    #expect(settings.problem == nil)
    #expect(status(settings) == [.installed, .installed, .unavailable])
    #expect(files.contents(atPath: home.appending(path: ".local/bin/duo").path) == Data("x".utf8))
    #expect(!files.fileExists(atPath: home.appending(path: ".codex").path))

    // The app was moved.
    let moved = AgentSettings(app: try app("two"), home: home)
    #expect(status(moved) == [.outdated, .outdated, .unavailable])
    moved.install(moved.missing)
    #expect(status(moved) == [.installed, .installed, .unavailable])

    for tool in moved.tools { moved.remove(tool) }
    #expect(status(moved) == [.absent, .absent, .unavailable])
    #expect(files.fileExists(atPath: moved.tools[1].source.path), "removing the link must not remove the skill")

    try Data("mine".utf8).write(to: moved.tools[0].link)
    moved.install([moved.tools[0]])
    moved.remove(moved.tools[0])
    #expect(moved.problem == nil && status(moved)[0] == .taken)
    #expect(files.contents(atPath: moved.tools[0].link.path) == Data("mine".utf8))
}
