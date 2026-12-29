import AppKit
import DuoIPC
import Testing
@testable import DuoPreview

/// Everything here goes through the same door as the `duo` command.
@MainActor
@Suite(.serialized)
struct AgentTests {
    @Test func agentsCanUseAPage() async throws {
        _ = NSApplication.shared
        let simulator = try Simulator(assets: Assets.locate())
        defer { simulator.window.close() }
        simulator.drive(true)
        simulator.window.orderBack(nil)
        try await simulator.waitForPage()
        func duo(_ words: String...) async -> Reply { await simulator.handle(Request(command: words[0], arguments: Array(words.dropFirst()))) }
        func value(_ script: String) async -> String { await duo("eval", script).message }

        _ = await value("""
        document.body.innerHTML = `<button id=ask>Ask me</button><select id=s><option value=a>Apple<option value=b>Banana</select><input id=t value=old>
          <input type=file id=f><iframe id=frame srcdoc="<button id=in onclick='parent.hit = 1'>Within</button>"></iframe><button id=far style="position:absolute;top:2500px">Far</button>`;
        document.body.style.height = '3000px';
        ask.onclick = () => window.answer = confirm('Sure?');
        far.onclick = e => window.far2 = e.isTrusted;
        s.onchange = () => window.picked = s.value;
        1
        """)
        #expect(await duo("tap", "#far").ok)
        #expect(await ["1", "true"].contains(value("far2")), "scrolling to it shrinks Safari's bar")

        #expect(await !duo("tap", "#s").ok, "would open a Mac menu")
        #expect(await duo("select", "#s", "banana").message == "Banana")
        #expect(await value("picked") == "b")
        #expect(await !duo("select", "#s", "Cherry").ok)
        #expect(await duo("fill", "#t", "new").ok)
        #expect(await value("t.value") == "new")
        #expect(await duo("tap", "#frame >> #in").ok)
        for _ in 0..<40 { if await value("window.hit") == "1" { break }; try await Task.sleep(for: .milliseconds(50)) }
        #expect(await value("window.hit") == "1")

        let file = FileManager.default.temporaryDirectory.appending(path: "duo-upload-\(UUID().uuidString).txt")
        try Data("x".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(await duo("upload", "#f", file.path).ok)
        #expect(await value("f.files[0].name") == file.lastPathComponent)

        let asked = await duo("tap", "text=ask me")
        #expect(asked.message.contains("Sure?"))
        #expect(await !duo("eval", "1").ok, "the page is stopped, so say so and don't hang")
        #expect(await duo("dialog", "accept").ok)
        #expect(await ["1", "true"].contains(value("window.answer")))

        #expect(await value("const a = 2; a * 3") == "6")
        #expect(await value("const a = 2; a * 4") == "8")
        #expect(await duo("tab", "new").ok)
        #expect(await duo("eval", "--tab", "1", "console.log('from behind'); t.value").message == "new")
        #expect(await duo("console", "--tab", "1").message.contains("from behind"))
        #expect(await duo("console").message.isEmpty)
        #expect(await !duo("tap", "--tab", "1", "#ask").ok)
    }
}
