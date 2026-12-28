import CoreGraphics

/// Which piece of glass Safari is running on.
enum Display: String { case cover, inner }

/// Where Safari puts the page on each display, in CSS pixels.
///
/// The display sizes come from Apple's model (cover glass 7.739 x 11.251 cm, inner 15.799 x 11.104 cm)
/// and agree with the viewport table Apple published for Safari 27.1:
/// every viewport below is display size minus Safari's own controls, to the pixel.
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

    /// What the page sees as innerWidth x innerHeight.
    var viewport: CGSize { CGSize(width: page.width, height: page.height - obscured) }

    static let stripWidth: CGFloat = 84

    init(display: Display, landscape: Bool, split: Bool, minimised: Bool) {
        self.minimised = minimised
        switch display {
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
            let bar: CGFloat = minimised ? 49 : 84
            page = CGRect(x: 0, y: bar, width: size.width, height: size.height - 49)
            topBar = CGRect(x: 0, y: 0, width: size.width, height: bar)
            (strip, neighbour) = (nil, nil)
            (leastObscured, mostObscured) = (0, 35)
        }
        obscured = minimised ? leastObscured : mostObscured
    }
}
