import Darwin
import Foundation

public struct Request: Codable {
    public let command: String
    public let arguments: [String]

    public init(command: String, arguments: [String] = []) {
        self.command = command
        self.arguments = arguments
    }
}

public struct Reply: Codable {
    public let ok: Bool
    public let message: String

    public init(ok: Bool = true, message: String = "") {
        self.ok = ok
        self.message = message
    }
}

public enum IPC {
    public static var directory: URL {
        URL(fileURLWithPath: "/private/tmp/local.duo-preview-\(getuid())", isDirectory: true)
    }

    static func checkedDirectory(_ url: URL) throws {
        var attributes = stat()
        guard lstat(url.path, &attributes) == 0 else { throw failure() }
        guard attributes.st_mode & S_IFMT == S_IFDIR, attributes.st_uid == getuid(),
              attributes.st_mode & 0o077 == 0 else { throw failure(EACCES) }
    }

    static func failure(_ code: Int32 = errno) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(code))
    }

    public static func exchange(_ request: Request, in directory: URL = directory) throws -> Reply {
        try checkedDirectory(directory)
        let lock = open(directory.appendingPathComponent("session.lock").path, O_NOFOLLOW | O_RDONLY)
        guard lock >= 0 else { throw failure() }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) != 0 else { throw failure(ENOENT) }
        guard errno == EWOULDBLOCK else { throw failure() }

        let active = directory.appendingPathComponent("active-session")
        let name = try String(contentsOf: active, encoding: .utf8)
        guard UUID(uuidString: name) != nil else { throw failure(ENOENT) }
        let session = directory.appendingPathComponent(name, isDirectory: true)
        try checkedDirectory(session)

        let id = UUID().uuidString
        let staged = session.appendingPathComponent("staged-" + id, isDirectory: true)
        let mailbox = session.appendingPathComponent(id + ".request", isDirectory: true)
        let reply = mailbox.appendingPathComponent("reply.json")
        let manager = FileManager.default
        try manager.createDirectory(at: staged, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer {
            try? manager.removeItem(at: staged)
            try? manager.removeItem(at: mailbox)
        }
        try JSONEncoder().encode(request).write(to: staged.appendingPathComponent("request.json"))
        try manager.moveItem(at: staged, to: mailbox)

        let deadline = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < deadline {
            if let data = try? Data(contentsOf: reply) {
                return try JSONDecoder().decode(Reply.self, from: data)
            }
            guard manager.fileExists(atPath: session.path) else { throw failure(ENOENT) }
            Thread.sleep(forTimeInterval: 0.025)
        }
        throw failure(ETIMEDOUT)
    }
}
