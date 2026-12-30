import WebKit

/// The open tabs as they are kept between launches.
struct SavedTabs: Codable {
    struct Page: Codable {
        var url: URL?
        var title: String
        var icon: URL?
        /// WebKit's own record of the tab: where back and forward lead, and how far down the page was.
        var history: Data?
        var blank: Bool
    }
    var pages: [Page]
    var current: Int

    static var standardFile: URL { .applicationSupportDirectory.appending(path: "Duo Preview/tabs.plist") }
}

extension Simulator {
    /// Opens last time's tabs again, then keeps the file in step with them. All but the one on screen stay asleep until visited.
    func keepTabs(in file: URL) {
        tabsFile = file
        guard let data = try? Data(contentsOf: file), let saved = try? PropertyListDecoder().decode(SavedTabs.self, from: data),
              !saved.pages.isEmpty else { return }
        let first = current
        let restored = saved.pages.map { page in
            lastTab += 1
            return Tab(id: lastTab, saved: page)
        }
        tabs = restored + [first]
        activate(restored[min(max(0, saved.current), restored.count - 1)])
        close(first)
        for tab in restored { if let icon = tab.iconURL { fetchIcon(icon, for: tab) } }
    }

    /// Titles, addresses and progress change in bursts, so wait for them to settle.
    func tabsChanged() {
        guard tabsFile != nil else { return }
        savingTabs?.cancel()
        savingTabs = Task {
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { saveTabs() }
        }
    }

    func saveTabs() {
        guard let tabsFile else { return }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let data = try? encoder.encode(SavedTabs(pages: tabs.map(\.page), current: tabs.firstIndex { $0 === current } ?? 0)) else { return }
        try? FileManager.default.createDirectory(at: tabsFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: tabsFile, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tabsFile.path)
    }
}
