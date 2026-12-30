import AppKit

/// Edits the address on the phone. The phone draws the text itself, but a Mac text view that is never shown
/// does the editing, so every shortcut, undo and the clipboard work as they do elsewhere.
@MainActor
final class AddressEditor: NSObject, NSTextViewDelegate {
    var onChange: () -> Void = {}
    let undo = UndoManager()
    private let view = NSTextView(usingTextLayoutManager: false)

    override init() {
        super.init()
        view.delegate = self
        view.isRichText = false
        view.allowsUndo = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.isAutomaticDataDetectionEnabled = false
        view.smartInsertDeleteEnabled = false
        // One line, however long.
        view.isHorizontallyResizable = true
        view.textContainer?.widthTracksTextView = false
        view.textContainer?.size = CGSize(width: 1e7, height: 1e7)
    }

    var text: String { view.string }
    /// In UTF-16 units, as AppKit counts.
    var selection: NSRange { view.selectedRange() }

    /// Starts over with this text, all of it selected.
    func begin(_ text: String) {
        view.string = text
        view.setSelectedRange(NSRange(location: 0, length: (text as NSString).length))
        undo.removeAllActions()
    }

    func insert(_ text: String) {
        let line = text.components(separatedBy: .newlines).joined()
        view.insertText(line, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    /// Moving, selecting and deleting. Anything that would add a tab or a line, or open a list of completions, has no place in an address.
    func perform(_ command: Selector) {
        let name = NSStringFromSelector(command)
        guard !name.hasPrefix("insert"), !name.hasPrefix("complete"), name != "noop:" else { return }
        view.doCommand(by: command)
    }

    /// One click puts the caret there, two select a word and three select everything.
    func click(at index: Int, count: Int) {
        let spot = NSRange(location: min(max(0, index), (text as NSString).length), length: 0)
        switch count {
        case ..<2: view.setSelectedRange(spot)
        case 2: view.setSelectedRange(view.selectionRange(forProposedRange: spot, granularity: .selectByWord))
        default: view.selectAll(nil)
        }
    }

    func copySelection() {
        guard selection.length > 0 else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString((text as NSString).substring(with: selection), forType: .string)
    }

    func cutSelection() {
        guard selection.length > 0 else { return }
        copySelection()
        insert("")
    }

    func pasteText() {
        guard let text = NSPasteboard.general.string(forType: .string) else { return }
        insert(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func undoManager(for view: NSTextView) -> UndoManager? { undo }
    func textDidChange(_ notification: Notification) { onChange() }
    func textViewDidChangeSelection(_ notification: Notification) { onChange() }
}
