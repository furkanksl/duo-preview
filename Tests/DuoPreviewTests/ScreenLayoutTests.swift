import CoreGraphics
import Testing
@testable import DuoPreview

/// https://webkit.org/blog/18486/webkit-features-for-safari-27-1/ "Viewport sizes"
@Test(arguments: [
    (Display.cover, false, false, 382.0, 580.0, 618.0),
    (.cover, true, false, 594, 368, 406),
    (.inner, false, false, 669, 867, 902),
    (.inner, true, false, 951, 585, 620),
    (.inner, true, true, 385, 571, 609),
])
func matchesApplesPublishedViewports(_ row: (Display, Bool, Bool, Double, Double, Double)) {
    let (display, landscape, split, width, small, large) = row
    let expanded = ScreenLayout(display: display, landscape: landscape, split: split, minimised: false)
    let minimised = ScreenLayout(display: display, landscape: landscape, split: split, minimised: true)
    #expect(expanded.viewport == CGSize(width: width, height: small))
    #expect(minimised.viewport == CGSize(width: width, height: large))
    #expect(Double(expanded.page.height - expanded.leastObscured) == large)
}

/// Measured in Safari on Apple's iPhone Duo simulator with seven tabs: the row takes 42 points, and Apple's table has none.
@Test(arguments: [true, false])
func severalTabsAddARowToTheOpenDuo(_ landscape: Bool) {
    let one = ScreenLayout(display: .inner, landscape: landscape, minimised: false)
    let many = ScreenLayout(display: .inner, landscape: landscape, minimised: false, manyTabs: true)
    #expect(many.page.minY == 126 && many.viewport.height == one.viewport.height - 42)
    let small = ScreenLayout(display: .inner, landscape: landscape, minimised: true, manyTabs: true)
    #expect(small.viewport.height == many.page.height, "scrolling down hides the row too")
    #expect(ScreenLayout(display: .cover, landscape: landscape, minimised: false, manyTabs: true)
        == ScreenLayout(display: .cover, landscape: landscape, minimised: false))
}

@MainActor
@Test(arguments: [
    ("localhost:3000", "http://localhost:3000"), (":5173/a", "http://localhost:5173/a"), ("127.0.0.1:8080", "http://127.0.0.1:8080"),
    ("192.168.1.20", "http://192.168.1.20"), ("mac.local", "http://mac.local"), ("example.com/x", "https://example.com/x"),
    ("http://example.com", "http://example.com"), ("duo://demo", "duo://demo"),
])
func resolvesAddresses(_ typed: String, _ expected: String) throws {
    #expect(try Simulator.resolve(typed).absoluteString == expected)
}

@MainActor
@Test(arguments: ["", "not a url", "word", "file:///etc/passwd", "javascript:alert(1)", "duo://other"])
func rejectsWhatIsNotAWebsite(_ typed: String) {
    #expect(throws: PreviewError.self) { try Simulator.resolve(typed) }
}

@Test func springsArriveWithoutOvershooting() {
    var spring = Spring(0)
    spring.target = 180
    var highest: CGFloat = 0, steps = 0
    while !spring.settled, steps < 1000 { spring.step(1 / 120, snap: 0.05); highest = max(highest, spring.value); steps += 1 }
    #expect(spring.value == 180)
    #expect(highest <= 180)
    #expect(steps < 240)
}

@MainActor
@Test func controlsAnswerWhereTheyAreDrawn() {
    let layout = ScreenLayout(display: .cover, landscape: false, split: false, minimised: false)
    var state = ScreenChrome.State()
    #expect(ScreenChrome(layout: layout, state: state).action(at: CGPoint(x: 190, y: 622)) == .address)
    #expect(ScreenChrome(layout: layout, state: state).action(at: CGPoint(x: 340, y: 622)) == .address, "an empty tab has nothing to reload")
    state.url = "https://example.com"
    #expect(ScreenChrome(layout: layout, state: state).action(at: CGPoint(x: 340, y: 622)) == .reload)
    #expect(!ScreenChrome(layout: layout, state: state).covers(CGPoint(x: 190, y: 300)))
    state.keyboard = .init()
    let keys = ScreenChrome(layout: layout, state: state)
    #expect(keys.covers(CGPoint(x: 190, y: 500)))
    let letters = keys.items.compactMap { item in if case .key(let key)? = item.action { key } else { nil } }
    #expect(Set(letters).isSuperset(of: "abcdefghijklmnopqrstuvwxyz".map(String.init)))
}
