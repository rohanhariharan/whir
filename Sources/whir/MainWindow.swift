import AppKit

/// A page that focuses one of its own fields, by itself or because an agent
/// clicked there, makes WebKit ask for the keyboard, even while you are typing
/// somewhere else. Here it gets it only if you click in the page or Whir hands
/// it over.
final class MainWindow: NSWindow {
    fileprivate var isGivingKeyboard = false

    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        if let page = responder as? PageView, page !== firstResponder, !isGivingKeyboard, !isClick(in: page) { return false }
        return super.makeFirstResponder(responder)
    }

    private func isClick(in view: NSView) -> Bool {
        guard let event = NSApp.currentEvent, event.window === self,
              [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type) else { return false }
        return view.bounds.contains(view.convert(event.locationInWindow, from: nil))
    }
}

extension NSWindow {
    @discardableResult
    func giveKeyboard(to view: NSView) -> Bool {
        let window = self as? MainWindow
        window?.isGivingKeyboard = true
        defer { window?.isGivingKeyboard = false }
        return makeFirstResponder(view)
    }
}
