import Darwin
import Foundation

public final class Listener {
    private let source: DispatchSourceFileSystemObject

    public init(directory: URL = IPC.directory, handler: @escaping (Request, @escaping (Reply) -> Void) -> Void) throws {
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: directory, withIntermediateDirectories: false,
                                        attributes: [.posixPermissions: 0o700])
        } catch {
            guard (error as NSError).code == NSFileWriteFileExistsError else { throw error }
        }
        try IPC.checkedDirectory(directory)

        let lock = open(directory.appendingPathComponent("session.lock").path, O_CREAT | O_NOFOLLOW | O_RDWR, 0o600)
        guard lock >= 0 else { throw IPC.failure() }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            let error = IPC.failure(errno == EWOULDBLOCK ? EADDRINUSE : errno)
            close(lock)
            throw error
        }

        let id = UUID().uuidString
        let session = directory.appendingPathComponent(id, isDirectory: true)
        let active = directory.appendingPathComponent("active-session")
        let descriptor: Int32
        do {
            let previous = try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            for old in previous ?? [] where UUID(uuidString: old.lastPathComponent) != nil {
                try? manager.removeItem(at: old)
            }
            try manager.createDirectory(at: session, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            descriptor = open(session.path, O_EVTONLY)
            guard descriptor >= 0 else { throw IPC.failure() }
        } catch {
            try? manager.removeItem(at: session)
            close(lock)
            throw error
        }

        let queue = DispatchQueue(label: "duo.session")
        let registered = DispatchSemaphore(value: 0)
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write, queue: queue)
        source.setRegistrationHandler { registered.signal() }
        source.setEventHandler {
            guard let mailboxes = try? manager.contentsOfDirectory(at: session, includingPropertiesForKeys: nil) else { return }
            for mailbox in mailboxes where mailbox.pathExtension == "request" {
                guard UUID(uuidString: mailbox.deletingPathExtension().lastPathComponent) != nil,
                      (try? IPC.checkedDirectory(mailbox)) != nil else { continue }
                let json = mailbox.appendingPathComponent("request.json")
                guard let data = try? Data(contentsOf: json, options: .mappedIfSafe) else { continue }
                try? manager.removeItem(at: json)
                let completion: (Reply) -> Void = { reply in
                    queue.async {
                        if let data = try? JSONEncoder().encode(reply) {
                            try? data.write(to: mailbox.appendingPathComponent("reply.json"), options: .atomic)
                        }
                    }
                }
                if data.count <= 1_048_576, let request = try? JSONDecoder().decode(Request.self, from: data) {
                    handler(request, completion)
                } else {
                    completion(Reply(ok: false, message: "Invalid command request."))
                }
            }
        }
        source.setCancelHandler {
            try? manager.removeItem(at: active)
            try? manager.removeItem(at: session)
            close(descriptor)
            close(lock)
        }
        source.resume()
        registered.wait()
        do {
            try Data(id.utf8).write(to: active, options: .atomic)
        } catch {
            source.cancel()
            throw error
        }
        self.source = source
    }

    deinit {
        source.cancel()
    }
}
