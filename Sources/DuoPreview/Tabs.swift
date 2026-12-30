import AppKit
import WebKit

/// Opening, closing and switching Safari's tabs.
extension Simulator {
    func tab(_ view: WKWebView?) -> Tab? { view.flatMap { view in tabs.first { $0.view === view } } }

    /// Opens an empty tab at the end, as Safari's + does.
    func newTab() {
        activate(insert(Self.makeSite(configuration), blank: true, after: nil))
    }

    func insert(_ site: WKWebView, blank: Bool, after opener: Tab?) -> Tab {
        lastTab += 1
        let tab = Tab(id: lastTab, view: site, blank: blank)
        tab.opener = opener?.id
        adopt(tab)
        tabs.insert(tab, at: opener.flatMap { opener in tabs.firstIndex { $0 === opener } }.map { $0 + 1 } ?? tabs.count)
        return tab
    }

    func adopt(_ tab: Tab) {
        tab.view?.navigationDelegate = self
        tab.view?.uiDelegate = self
        tab.observe { [weak self] in self?.publish() }
    }

    func activate(_ tab: Tab) {
        guard tab !== current else { return closeOverview() }
        if phone.chromeState.tabs == nil { photograph() }
        dismissKeyboard()
        if tab.view == nil {
            tab.wake(in: Self.makeSite(configuration))
            adopt(tab)
        }
        current.used = .now
        current = tab
        tab.used = .now
        phone.chromeState.tabs = nil
        phone.site = site
        showCurrent()
        window.makeFirstResponder(site)
        rest()
    }

    func close(_ tab: Tab) {
        guard let index = tabs.firstIndex(where: { $0 === tab }) else { return }
        let overview = phone.chromeState.tabs != nil
        if tabs.count == 1 {
            // Safari always has a tab, so closing the last one leaves a fresh one.
            newTab()
        } else if tab === current {
            activate(tabs.first { $0.id == tab.opener } ?? tabs[index == 0 ? 1 : index - 1])
            if overview { openOverview() }
        }
        tabs.removeAll { $0 === tab }
        tab.release()
        applyLayout()
        publish()
    }

    /// Moves to the tab beside this one, going round at the ends.
    func step(_ by: Int) {
        guard let index = tabs.firstIndex(where: { $0 === current }) else { return }
        activate(tabs[(index + by + tabs.count) % tabs.count])
    }

    /// Follows a swipe along the address bar, and moves to the next tab over if it went far enough.
    func slide(_ distance: CGFloat, ended: Bool) {
        let state = phone.chromeState, width = phone.chrome.addressWidth
        let open = distance > 0 ? state.before != nil : state.after != nil
        let shown = open ? min(width, max(-width, distance)) : distance * 0.2
        guard ended else { phone.chromeState.slide = shown; return }
        let commit = open && abs(shown) > min(90, width * 0.25)
        let end = commit ? (shown > 0 ? width : -width) : 0, tab = current
        Task {
            let start = CACurrentMediaTime(), length = 0.18
            while case let t = (CACurrentMediaTime() - start) / length, t < 1 {
                phone.chromeState.slide = shown + (end - shown) * (1 - pow(1 - t, 3))
                try? await Task.sleep(for: .milliseconds(8))
                guard tab === current else { return }
            }
            phone.chromeState.slide = 0
            guard commit else { return }
            let next = (tabs.firstIndex { $0 === tab } ?? 0) + (shown > 0 ? -1 : 1)
            tabs.indices.contains(next) ? activate(tabs[next]) : newTab()
        }
    }

    /// Lets the longest unused tabs give back their memory, keeping any that are busy.
    private func rest() {
        let awake = tabs.filter { $0.view != nil }.count
        let idle = tabs.filter { $0 !== current && $0.view != nil && $0.navigation == nil && $0.navigationError == nil && !$0.blank }
        for tab in idle.sorted(by: { $0.used < $1.used }).prefix(max(0, awake - Self.liveTabs)) { tab.sleep() }
    }

    // MARK: Icons

    /// Fetches the site's icon for the row of tabs.
    func loadIcon(_ tab: Tab) {
        guard let view = tab.view else { return }
        Task {
            let find = """
            const links = [...document.querySelectorAll('link[rel~=icon]')].filter(link => !link.media || matchMedia(link.media).matches);
            return links.pop()?.href || (location.protocol.startsWith('http') ? new URL('/favicon.ico', location).href : null);
            """
            let found = try? await view.callAsyncJavaScript(find, contentWorld: SiteBridge.world) as? String
            let url = found.flatMap { URL(string: $0) }
            guard tab.view === view, url == nil || url != tab.iconURL || tab.icon == nil else { return }
            tab.iconURL = url
            tab.icon = nil
            if let url { fetchIcon(url, for: tab) } else { publish() }
        }
    }

    func fetchIcon(_ url: URL, for tab: Tab) {
        Task {
            let icon = (try? await URLSession.shared.data(from: url)).flatMap { NSImage(data: $0.0) }
            guard tab.iconURL == url else { return }
            tab.icon = icon
            publish()
        }
    }

    // MARK: Overview

    func openOverview() {
        guard phone.chromeState.tabs == nil else { return }
        dismissKeyboard()
        window.makeFirstResponder(nil)
        photograph()
        // An iPhone's controls hide while you read, and the overview needs them.
        if model == .iPhone13 { setToolbar(minimised: false) }
        phone.chromeState.tabScroll = .greatestFiniteMagnitude
        phone.chromeState.tabs = cards()
    }

    func closeOverview() {
        guard phone.chromeState.tabs != nil else { return }
        phone.chromeState.tabs = nil
        window.makeFirstResponder(site)
        showCurrent()
    }

    func cards() -> [ScreenChrome.Card] {
        tabs.map { .init(id: $0.id, title: $0.title, picture: $0.blank ? nil : $0.picture, current: $0 === current) }
    }

    /// Keeps a small picture of the current page for its card. The request goes out before the page leaves the window.
    private func photograph() {
        let tab = current
        guard !tab.blank, let view = tab.view, view.bounds.width > 0 else { return }
        let configuration = WKSnapshotConfiguration()
        configuration.afterScreenUpdates = false
        configuration.snapshotWidth = 260
        view.takeSnapshot(with: configuration) { [weak self] image, _ in
            guard let picture = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
            tab.picture = picture
            if self?.phone.chromeState.tabs != nil { self?.publish() }
        }
    }
}
