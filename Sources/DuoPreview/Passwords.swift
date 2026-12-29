import Foundation
import Observation

/// A saved sign-in.
struct Login: Codable, Hashable, Identifiable {
    /// The site's host, with its port if it has one: `localhost:3000`.
    var site: String
    var username: String
    var password: String
    var id: String { site + "\n" + username }
}

/// Sign-ins for testing, in a plain JSON file that Settings, the phone and `duo` all share. Never for real accounts.
@MainActor
@Observable
final class Passwords {
    private struct Contents: Codable {
        var autofill = true
        var logins: [Login] = []
        /// Sites where the phone was told never to offer saving.
        var never: [String] = []

        init() {}
        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            autofill = try values.decodeIfPresent(Bool.self, forKey: .autofill) ?? true
            logins = try values.decodeIfPresent([Login].self, forKey: .logins) ?? []
            never = try values.decodeIfPresent([String].self, forKey: .never) ?? []
        }
    }

    static var standardFile: URL { .applicationSupportDirectory.appending(path: "Duo Preview/passwords.json") }

    /// Nil keeps everything in memory.
    let file: URL?
    private var contents = Contents()
    private(set) var problem: String?
    @ObservationIgnored private var read: Date?
    @ObservationIgnored var onChange: () -> Void = {}

    init(file: URL? = nil) {
        self.file = file
        refresh()
    }

    var logins: [Login] { contents.logins }
    /// Whether the phone offers to fill in, make up and save passwords.
    var autofill: Bool { contents.autofill }

    /// Picks up changes made to the file by hand.
    func refresh() {
        guard let file else { return }
        let date = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
        guard date != read else { return }
        read = date
        do {
            contents = date == nil ? Contents() : try JSONDecoder().decode(Contents.self, from: Data(contentsOf: file))
            problem = nil
        } catch { problem = "passwords.json can't be read. Fix or delete \((file.path as NSString).abbreviatingWithTildeInPath)." }
    }

    private func change(_ work: (inout Contents) -> Void) throws {
        refresh()
        // Writing now would lose what is in it.
        if let problem { throw PreviewError(problem) }
        var next = contents
        work(&next)
        next.logins.sort { ($0.site, $0.username) < ($1.site, $1.username) }
        if let file {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(next).write(to: file, options: .atomic)
            read = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
        }
        contents = next
        onChange()
    }

    func setAutofill(_ on: Bool) throws { try change { $0.autofill = on } }

    /// Adds a sign-in, or replaces the one with the same site and name.
    @discardableResult
    func save(_ login: Login, replacing old: Login? = nil) throws -> Login {
        let site = Self.site(login.site)
        guard !site.isEmpty else { throw PreviewError("“\(login.site)” isn't a website. Try localhost:3000 or example.com.") }
        guard !login.password.isEmpty else { throw PreviewError("Give a password.") }
        let saved = Login(site: site, username: login.username.trimmingCharacters(in: .whitespaces), password: login.password)
        try change { contents in
            contents.logins.removeAll { $0.id == saved.id || $0.id == old?.id }
            contents.logins.append(saved)
            contents.never.removeAll { $0 == site }
        }
        return saved
    }

    func remove(_ gone: [Login]) throws { try change { contents in contents.logins.removeAll { gone.contains($0) } } }

    func stopOffering(_ site: String) throws { try change { if !$0.never.contains(site) { $0.never.append(site) } } }
    func offers(_ site: String) -> Bool { autofill && !contents.never.contains(site) }

    /// The sign-ins a site may be offered, best match first.
    func logins(for site: String) -> [Login] {
        refresh()
        let site = Self.site(site)
        let found = contents.logins.filter { Self.matches($0.site, site) }
        return found.filter { $0.site == site } + found.filter { $0.site != site }
    }

    /// Just the host and port of an address, however it was written.
    static func site(_ text: String) -> String {
        let text = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard let parts = URLComponents(string: text.contains("://") ? text : "http://" + text) else { return "" }
        guard let host = parts.host, !host.isEmpty else { return parts.scheme == "file" ? "file" : "" }
        let name = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        guard let port = parts.port, port != 0, port != ["http": 80, "https": 443][parts.scheme ?? ""] else { return name }
        return "\(name):\(port)"
    }

    /// One saved for example.com also works on login.example.com and the other way round. A port only matters if it was saved with one.
    static func matches(_ saved: String, _ site: String) -> Bool {
        func split(_ text: String) -> (host: String, port: String?) {
            guard let colon = text.lastIndex(of: ":"), !text.hasSuffix("]") else { return (text, nil) }
            return (String(text[..<colon]), String(text[text.index(after: colon)...]))
        }
        let (a, b) = (split(saved), split(site))
        guard a.port == nil || a.port == b.port else { return false }
        func under(_ child: String, _ parent: String) -> Bool { parent.contains(".") && child.hasSuffix("." + parent) }
        return a.host == b.host || under(a.host, b.host) || under(b.host, a.host)
    }

    /// A password in the shape Apple makes them, such as hupvEw-fodne1-qabjyg, or a denser one where that is too long.
    static func strong(longest: Int = .max) -> String {
        let consonants = "bcdfghjkmnpqrstvwxz", vowels = "aeiouy"
        guard longest >= 20 else {
            let length = max(4, longest)
            var letters = (0..<length).map { _ in "abcdefghjkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789".randomElement()! }
            for (place, set) in zip((0..<length).shuffled(), ["ABCDEFGHJKLMNPQRSTUVWXYZ", "23456789", "abcdefghjkmnpqrstuvwxyz"]) { letters[place] = set.randomElement()! }
            return String(letters)
        }
        var letters = (0..<6).flatMap { _ in [consonants, vowels, consonants].map { $0.randomElement()! } }
        let digit = [5, 6, 11, 12, 17].randomElement()!
        letters[digit] = "0123456789".randomElement()!
        let capital = letters.indices.filter { $0 != digit }.randomElement()!
        letters[capital] = Character(letters[capital].uppercased())
        return [0, 6, 12].map { String(letters[$0..<$0 + 6]) }.joined(separator: "-")
    }
}
