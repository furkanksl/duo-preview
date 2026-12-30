import WebKit

/// One Safari tab: a page and everything that belongs to it rather than to the phone.
@MainActor
final class Tab {
    let id: Int
    /// Nil while asleep. Older tabs give their memory back and reload when you return to them, as on iOS.
    private(set) var view: WKWebView?
    /// The tab whose link opened this one, which is where closing it leads back to.
    var opener: Int?
    /// Showing Safari's start page: nothing has been loaded yet.
    var blank: Bool
    var used = ContinuousClock.now
    var picture: CGImage?
    var icon: NSImage?
    var iconURL: URL?

    var requested: URL?
    var navigation: WKNavigation?
    var navigationError: String?
    var focusFrame: WKFrameInfo?
    var focus: [String: Any] = [:]
    var viewportMeta: String?? = nil
    var logs: [[String: String]] = []
    var collapsed = false
    /// A name given on its own, a form just sent, the password made up for this tab, and whether its person prefers their own.
    var name: (site: String, name: String)?
    var signIn: SignIn?
    var strong: String?
    var choosesOwn = false

    private var saved: (state: Any?, title: String, url: URL?) = (nil, "", nil)
    private var observations: [NSKeyValueObservation] = []

    init(id: Int, view: WKWebView, blank: Bool) {
        (self.id, self.view, self.blank) = (id, view, blank)
    }

    var url: URL? { view == nil ? saved.url : view?.url }
    var title: String {
        if blank { return "Start Page" }
        let title = view == nil ? saved.title : view?.title ?? ""
        return title.isEmpty ? ScreenChrome.shortAddress(address) : title
    }
    var address: String {
        let shown = navigation != nil || navigationError != nil ? requested ?? url : url
        return shown.map { Assets.isDemo($0) ? Assets.demoAddress : $0.absoluteString } ?? ""
    }

    /// Calls back when anything Safari displays about the page changes.
    func observe(_ change: @escaping @MainActor () -> Void) {
        guard let view else { return }
        func watch<Value>(_ key: KeyPath<WKWebView, Value>) {
            observations.append(view.observe(key) { _, _ in Task { @MainActor in change() } })
        }
        watch(\.url)
        watch(\.title)
        watch(\.canGoBack)
        watch(\.canGoForward)
        watch(\.estimatedProgress)
        watch(\.underPageBackgroundColor)
    }

    func sleep() {
        guard let view else { return }
        saved = (view.interactionState, view.title ?? "", view.url)
        release()
    }

    func wake(in view: WKWebView) {
        self.view = view
        if let state = saved.state { view.interactionState = state }
        saved.state = nil
    }

    func release() {
        observations = []
        view?.stopLoading()
        view?.navigationDelegate = nil
        view?.uiDelegate = nil
        view?.removeFromSuperview()
        view = nil
        (focusFrame, focus, navigation) = (nil, [:], nil)
    }
}
