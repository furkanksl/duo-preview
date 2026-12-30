import AppKit

/// The phones on offer.
enum Model: String, CaseIterable {
    case duo, iPhone13 = "iphone-13"
    var title: String { self == .duo ? "iPhone Duo" : "iPhone 13" }
    var folds: Bool { self == .duo }
    /// The display that faces you when the phone is first picked up.
    var front: Display { self == .duo ? .cover : .main }
}

/// Which piece of glass Safari is running on. `main` belongs to a phone that doesn't fold.
enum Display: String, CaseIterable { case cover, inner, main }

/// Where Safari puts the page on each display, in CSS pixels.
///
/// The display sizes come from Apple's model (cover glass 7.739 x 11.251 cm, inner 15.799 x 11.104 cm)
/// and agree with the viewport table Apple published for Safari 27.1:
/// every viewport below is display size minus Safari's own controls, to the pixel.
/// The iPhone 13's were measured in Safari 27.0 on Apple's simulator of it.
struct ScreenLayout: Equatable {
    let name: String
    let size: CGSize
    /// The web view, which may run underneath the controls.
    let page: CGRect
    /// How much of the web view's bottom edge is behind controls right now, at least, and at most.
    let obscured: CGFloat
    let leastObscured: CGFloat
    let mostObscured: CGFloat
    /// Status and buttons beside the page. The cover display and split windows have one.
    let strip: CGRect?
    /// Tab bar above the page. Only a full-width inner window has one.
    let topBar: CGRect?
    /// The second window when two are side by side.
    let neighbour: CGRect?
    let minimised: Bool
    let display: Display
    /// Clock and battery either side of a notch.
    var status: CGRect?
    /// What `env(safe-area-inset-*)` reports.
    var safeArea = NSEdgeInsets()

    static func == (a: ScreenLayout, b: ScreenLayout) -> Bool {
        a.name == b.name && a.page == b.page && a.minimised == b.minimised && a.mostObscured == b.mostObscured && NSEdgeInsetsEqual(a.safeArea, b.safeArea)
    }

    /// What the page sees as innerWidth x innerHeight.
    var viewport: CGSize { CGSize(width: page.width, height: page.height - obscured) }

    static let stripWidth: CGFloat = 84

    /// The open iPhone Duo's bar while it is tall, and with the row of tabs that two or more add to it.
    /// Apple's table is for one tab. The row was measured in Safari on Apple's simulator, held sideways.
    static let tallBar: CGFloat = 84, tallBarWithTabs: CGFloat = 126

    /// `edgeToEdge` is for pages that ask to run under the notch with `viewport-fit=cover`.
    init(display: Display, landscape: Bool, split: Bool = false, minimised: Bool, edgeToEdge: Bool = false, manyTabs: Bool = false) {
        self.minimised = minimised
        self.display = display
        switch display {
        case .main where landscape:
            size = CGSize(width: 844, height: 390)
            name = "Landscape"
            // Scrolling hides the controls altogether.
            let bar: CGFloat = minimised ? 0 : 110, side: CGFloat = edgeToEdge ? 0 : 47
            page = CGRect(x: side, y: bar, width: size.width - side * 2, height: size.height)
            topBar = minimised ? nil : CGRect(x: 0, y: 0, width: size.width, height: bar)
            (strip, neighbour) = (nil, nil)
            (leastObscured, mostObscured) = (0, 110)
            safeArea = NSEdgeInsets(top: 0, left: 47 - side, bottom: 20, right: 47 - side)
        case .main:
            size = CGSize(width: 390, height: 844)
            name = "Portrait"
            status = CGRect(x: 0, y: 0, width: size.width, height: 47)
            page = CGRect(x: 0, y: 47, width: size.width, height: size.height - 47)
            (topBar, strip, neighbour) = (nil, nil, nil)
            (leastObscured, mostObscured) = (58, 98)
        case .cover:
            size = landscape ? CGSize(width: 678, height: 466) : CGSize(width: 466, height: 678)
            name = landscape ? "Cover landscape" : "Cover portrait"
            page = CGRect(x: 0, y: 0, width: size.width - Self.stripWidth, height: size.height)
            strip = CGRect(x: page.maxX, y: 0, width: Self.stripWidth, height: size.height)
            (topBar, neighbour) = (nil, nil)
            (leastObscured, mostObscured) = (60, 98)
        case .inner where split && landscape:
            size = CGSize(width: 951, height: 669)
            name = "Inner split"
            page = CGRect(x: 0, y: 0, width: 385, height: size.height)
            strip = CGRect(x: 385, y: 0, width: Self.stripWidth, height: size.height)
            topBar = nil
            neighbour = CGRect(x: 482, y: 0, width: 469, height: size.height)
            (leastObscured, mostObscured) = (60, 98)
        case .inner:
            size = landscape ? CGSize(width: 951, height: 669) : CGSize(width: 669, height: 951)
            name = landscape ? "Inner landscape" : "Inner portrait"
            // The web view keeps its large-viewport height and slides down when the bar is tall, so
            // the part hanging below the glass is what separates svh from lvh.
            let tall = manyTabs ? Self.tallBarWithTabs : Self.tallBar, bar = minimised ? 49 : tall
            page = CGRect(x: 0, y: bar, width: size.width, height: size.height - 49)
            topBar = CGRect(x: 0, y: 0, width: size.width, height: bar)
            (strip, neighbour) = (nil, nil)
            (leastObscured, mostObscured) = (0, tall - 49)
        }
        obscured = minimised ? leastObscured : mostObscured
    }
}
