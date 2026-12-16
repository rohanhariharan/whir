import AppKit

extension TerminalView: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)): return ghostty?.hasSelection == true
        case #selector(paste(_:)): return Self.text(on: .general) != nil
        default: return true
        }
    }

    @objc func copy(_ sender: Any?) {
        guard let text = ghostty?.selectedText, !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @objc func paste(_ sender: Any?) {
        if let text = Self.text(on: .general) { paste(text, fromClipboard: true) }
    }

    override func selectAll(_ sender: Any?) {
        ghostty?.selectAll()
        requestRender()
    }

    private func paste(_ text: String, fromClipboard: Bool) {
        switch ghostty?.paste(text, fromClipboard: fromClipboard, confirmed: false) {
        case .done: landed()
        case .needsConfirmation: confirm(text, fromClipboard: fromClipboard)
        case .failed, nil: break
        }
    }

    private func landed() {
        ghostty?.clearSelection()
        ghostty?.scrollToBottom()
        requestRender()
    }

    /// Without bracketed paste the program can't tell pasted text from typing, so
    /// a line break is a press of Return. With it, the code that ends a paste is
    /// the danger instead.
    private func confirm(_ text: String, fromClipboard: Bool) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "Paste text that could run commands?"
        alert.informativeText = text.contains(where: \.isNewline)
            ? "Each line break acts like pressing Return."
            : "It contains a hidden code that makes the program treat what follows as typing."
        alert.accessoryView = Self.preview(of: text)
        alert.addButton(withTitle: "Paste")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] answer in
            guard answer == .alertFirstButtonReturn, let self else { return }
            if self.ghostty?.paste(text, fromClipboard: fromClipboard, confirmed: true) == .done { self.landed() }
        }
    }

    private static func preview(of text: String) -> NSView {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 340, height: 110))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let view = NSTextView(frame: scroll.bounds)
        view.isEditable = false
        view.font = Fonts.mono(size: 11)
        view.string = String(text.prefix(4000))
        view.textContainerInset = NSSize(width: 4, height: 6)
        view.autoresizingMask = .width
        scroll.documentView = view
        return scroll
    }

    /// Files become their paths, quoted for the shell, so one can be dropped
    /// straight into a command or handed to an agent.
    private static func text(on pasteboard: NSPasteboard) -> String? {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        if let files = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL], !files.isEmpty {
            return files.map { quoted($0.path) }.joined(separator: " ")
        }
        let text = pasteboard.string(forType: .string)
        return text?.isEmpty == false ? text : nil
    }

    static func quoted(_ path: String) -> String {
        let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "/._-+,:@%"))
        if path.unicodeScalars.allSatisfy(safe.contains) { return path }
        return "'" + path.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    // MARK: - Dropping

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        Self.text(on: sender.draggingPasteboard) == nil ? [] : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let text = Self.text(on: sender.draggingPasteboard) else { return false }
        window?.makeFirstResponder(self)
        paste(text, fromClipboard: false)
        return true
    }
}
