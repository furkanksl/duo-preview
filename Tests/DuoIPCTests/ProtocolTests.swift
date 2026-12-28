import Darwin
import DuoIPC
import XCTest

final class ProtocolTests: XCTestCase {
    func testRequestPreservesMultilineAndUnicodeText() throws {
        let original = Request(command: "type", arguments: ["a first line\nİkinci satır 👋"])
        let request = try JSONDecoder().decode(Request.self, from: JSONEncoder().encode(original))
        XCTAssertEqual(request.command, original.command)
        XCTAssertEqual(request.arguments, original.arguments)
    }

    func testOnePrivateSessionWithStructuredRoundTrip() throws {
        let id = UUID().uuidString.prefix(8)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("duot-\(id)")
        defer { try? FileManager.default.removeItem(at: folder) }

        let listener = try Listener(directory: folder) { request, completion in
            completion(Reply(message: request.arguments.first ?? request.command))
        }
        try withExtendedLifetime(listener) {
            let reply = try IPC.exchange(Request(command: "type", arguments: ["Hi 👋\n"]), in: folder)
            XCTAssertTrue(reply.ok)
            XCTAssertEqual(reply.message, "Hi 👋\n")
            XCTAssertThrowsError(try Listener(directory: folder) { _, _ in }) {
                XCTAssertEqual(($0 as NSError).code, Int(EADDRINUSE))
            }
            let permissions = try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int
            XCTAssertEqual(permissions, 0o700)
        }
    }
}
