import AppKit
import WebKit

/// A web page in a panel. You can use it by hand, and an agent can drive it:
/// see BrowserView+Agent.
final class BrowserView: NSView, PaneContent {
    static let barHeight: CGFloat = 38

    var onFocus: (() -> Void)?
    var onExit: (() -> Void)?
    var onSearch: ((_ current: Int?, _ total: Int) -> Void)?
    /// A page opened a window of its own.
    var onOpen: ((BrowserView) -> Void)?

    let web: PageView
    private let back = ChromeButton(symbol: "chevron.left", label: "Back (⌘[)")
    private let forward = ChromeButton(symbol: "chevron.right", label: "Forward (⌘])")
    private let reload = ChromeButton(symbol: "arrow.clockwise", label: "Reload (⌘R)")
    private let shield = ChromeButton(symbol: "shield.fill", label: "Ads are blocked on this page")
    private let field = AddressField()
    private let problem = NSTextField(wrappingLabelWithString: "")
    private var observers: [NSKeyValueObservation] = []
    private var needle = ""

    /// Whether this pane lets ads through, whatever the setting says.
    private var allowsAds = false
    var blocksAds: Bool { Preferences.blocksAds && !allowsAds }
    /// The list going on, which the next page must not get ahead of.
    private var listing: Task<Void, Never>?

    /// What `browser do` read ahead of a step it will wait for a change from.
    var before: String?

    /// What the page has printed, newest last. See BrowserView+Agent.
    var console: [ConsoleLine] = []
    /// Refs keep counting across pages, so one from the last page can't quietly
    /// point at something on this one.
    var lastRef = 0
    /// Why the last page didn't load.
    private(set) var failure: String?
    private var requested: URL?
    /// How to answer a page's questions while a command is driving it. Nobody is
    /// there to click the button, and an open dialog stops everything.
    var dialogAnswer: Bool?
    var dialogs: [String] = []
    var drivers = 0

    let workingDirectory: String?

    init(url: URL?, directory: String?, configuration: WKWebViewConfiguration? = nil) {
        workingDirectory = directory
        web = PageView(frame: .zero, configuration: configuration ?? Self.makeConfiguration())
        super.init(frame: .zero)
        wantsLayer = true

        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
        web.allowsMagnification = true
        web.isInspectable = true
        web.underPageBackgroundColor = Theme.current.pane
        web.onFocus = { [weak self] in self?.onFocus?() }

        back.onClick = { [weak self] in self?.goBack(nil) }
        forward.onClick = { [weak self] in self?.goForward(nil) }
        reload.onClick = { [weak self] in self?.reload(nil) }
        shield.onClick = { [weak self] in self.map { $0.block(ads: !$0.blocksAds) } }
        field.onFocus = { [weak self] in self?.onFocus?() }
        field.delegate = self
        problem.isHidden = true
        problem.alignment = .center
        for view in [back, forward, reload, field, shield, web, problem] as [NSView] { addSubview(view) }

        observers = [
            web.observe(\.url) { [weak self] _, _ in self?.refreshBar() },
            web.observe(\.canGoBack) { [weak self] _, _ in self?.refreshBar() },
            web.observe(\.canGoForward) { [weak self] _, _ in self?.refreshBar() },
        ]
        refreshBar()
        paint()
        applyAdBlocking()
        NotificationCenter.default.addObserver(self, selector: #selector(adSettingChanged), name: Preferences.adBlockingChanged, object: nil)
        // Until there is a page, its white would stand out from the panel.
        web.isHidden = true
        if let url { load(url) }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private static func makeConfiguration() -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        // A page may open a window when you click, not when it feels like it.
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        // An agent works in the background, so its pages must keep running there.
        configuration.preferences.inactiveSchedulingPolicy = .none
        configuration.preferences.isElementFullscreenEnabled = true
        installAgentScripts(in: configuration.userContentController)
        return configuration
    }

    // MARK: - Ads

    /// Turn blocking on or off for this pane, and load the page again that way.
    func block(ads: Bool) {
        // Asking for blocking by hand means little with the setting off.
        allowsAds = !ads
        applyAdBlocking(reloading: true)
    }

    @objc private func adSettingChanged() { applyAdBlocking(reloading: true) }

    private func applyAdBlocking(reloading: Bool = false) {
        let blocking = blocksAds
        shield.isHidden = !Preferences.blocksAds
        shield.symbol = blocking ? "shield.fill" : "shield.slash"
        shield.label = blocking ? "Ads are blocked on this page" : "Ads are allowed on this page"
        needsLayout = true
        let content = web.configuration.userContentController
        listing = Task { @MainActor [weak self] in
            await AdBlock.apply(blocking, to: content)
            if reloading, self?.web.url != nil { self?.web.reload() }
        }
    }

    // MARK: - Going places

    func load(_ url: URL) {
        failure = nil
        requested = url
        if url.isFileURL {
            web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else if let listing {
            // Once the list is on, or the first page would beat it.
            self.listing = nil
            Task { @MainActor [weak self] in
                await listing.value
                if self?.requested == url { self?.web.load(URLRequest(url: url)) }
            }
        } else {
            web.load(URLRequest(url: url))
        }
    }

    /// A page printed on another computer, and that computer: it is reached
    /// through a tunnel, which is made again if a reload finds it gone.
    private var far: (url: URL, host: RemoteHost)?

    /// Load an address as it was meant on `host`.
    func load(_ url: URL, on host: RemoteHost?) {
        guard let host, PortTunnels.isLocal(url) else { return load(url) }
        far = (url, host)
        requested = url
        Task { @MainActor [weak self] in
            do {
                let here = try await PortTunnels.url(url, on: host)
                self?.load(here)
            } catch {
                self?.show(failure: (error as? CommandError)?.message ?? error.localizedDescription)
            }
        }
    }

    /// Turn what someone typed into an address, the way a browser does: a full
    /// address, a path, a local server, a bare domain, or else a search.
    static func url(from text: String, directory: String?, searching: Bool) -> URL? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let scheme = text.range(of: #"^[a-zA-Z][a-zA-Z0-9+.-]*:"#, options: .regularExpression).map { text[$0].lowercased() }
        if let scheme, ["http:", "https:", "file:", "about:"].contains(scheme) { return URL(string: text) }

        if text.hasPrefix("/") || text.hasPrefix("~") || text.hasPrefix("./") || text.hasPrefix("../") {
            let path = (text as NSString).expandingTildeInPath
            return URL(fileURLWithPath: path, relativeTo: directory.map { URL(fileURLWithPath: $0, isDirectory: true) })
                .absoluteURL.standardizedFileURL
        }
        let host = text.prefix { !"/?#".contains($0) }
        let isLocal = host.range(
            of: #"^(localhost|[\w-]+\.localhost|127(\.\d+){3}|0\.0\.0\.0|\[::1\])(:\d+)?$"#, options: .regularExpression
        ) != nil
        if isLocal { return URL(string: "http://" + text) }
        let isHost = host.range(of: #"^([\w-]+\.)+[\w-]{2,}(:\d+)?$"#, options: .regularExpression) != nil
        if isHost, !text.contains(" ") { return URL(string: "https://" + text) }

        guard searching else { return nil }
        var search = URLComponents(string: "https://duckduckgo.com/")!
        search.queryItems = [URLQueryItem(name: "q", value: text)]
        return search.url
    }

    @objc func goBack(_ sender: Any?) { web.goBack() }
    @objc func goForward(_ sender: Any?) { web.goForward() }
    @objc func reload(_ sender: Any?) {
        // After a failure there is no page to reload, only an address to retry.
        if failure != nil, let far, web.url == nil || PortTunnels.isLocal(web.url!) {
            load(far.url, on: far.host)
        } else if failure != nil, let requested {
            load(requested)
        } else {
            web.reload()
        }
    }
    func editAddress() { window?.makeFirstResponder(field) }

    /// After a failure, what was asked for rather than the page before it.
    var address: String { (failure == nil ? web.url : requested)?.absoluteString ?? "" }
    private var isEmpty: Bool { web.url == nil && !web.isLoading && failure == nil }

    // MARK: - PaneContent

    var title: String {
        if failure == nil, let title = web.title, !title.isEmpty { return title }
        let url = URL(string: address)
        return url?.host() ?? url?.lastPathComponent ?? "New page"
    }

    /// With nothing loaded there is only one thing to do: say where to go.
    var keyboardTarget: NSView { isEmpty || failure != nil ? field : web }

    func shutDown() {
        web.stopLoading()
        web.pauseAllMediaPlayback()
        observers = []
    }

    func settle() {}

    func look(for text: String) {
        needle = text
        guard !text.isEmpty else { onSearch?(nil, 0); return }
        find(backwards: false)
    }

    /// Older is up the page, as it is in a terminal.
    func selectMatch(older: Bool) { find(backwards: older) }

    private func find(backwards: Bool) {
        web.find(needle, backwards: backwards) { [weak self] found in self?.onSearch?(nil, found ? -1 : 0) }
    }

    func endSearch() {
        needle = ""
        web.evaluateJavaScript("getSelection().removeAllRanges()")
    }

    // MARK: - Layout

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func layout() {
        super.layout()
        let size = ChromeButton.size
        let y = (Self.barHeight - size) / 2
        var x: CGFloat = 8
        for button in [back, forward, reload] {
            button.frame = NSRect(x: x, y: y, width: size, height: size)
            x += size + 2
        }
        let after = shield.isHidden ? 0 : size + 4
        field.frame = NSRect(x: x + 4, y: y, width: max(0, bounds.width - x - 14 - after), height: size)
        shield.frame = NSRect(x: bounds.width - size - 8, y: y, width: size, height: size)
        web.frame = NSRect(x: 0, y: Self.barHeight, width: bounds.width, height: max(0, bounds.height - Self.barHeight))
        let width = min(420, bounds.width - 48)
        let height = problem.sizeThatFits(NSSize(width: width, height: 400)).height
        problem.frame = NSRect(x: (bounds.width - width) / 2, y: bounds.height * 0.4, width: width, height: height)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    private func paint() {
        layer?.backgroundColor = Theme.current.pane.cgColor
        web.underPageBackgroundColor = Theme.current.pane
        problem.textColor = Theme.current.secondary
        field.paint()
    }

    private func refreshBar() {
        back.isEnabled = web.canGoBack
        forward.isEnabled = web.canGoForward
        // Leave it alone while someone is typing in it.
        if field.currentEditor() == nil { field.stringValue = address == "about:blank" ? "" : address }
    }

    private func show(failure text: String?) {
        failure = text
        problem.stringValue = text ?? ""
        problem.isHidden = text == nil
        web.isHidden = text != nil
        refreshBar()
        needsLayout = true
    }
}

/// The page itself, which tells its panel when it gets the keyboard.
final class PageView: WKWebView {
    var onFocus: (() -> Void)?

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocus?() }
        return accepted
    }

    override var mouseDownCanMoveWindow: Bool { false }

    /// WebKit says whether there is a match, not how many.
    func find(_ text: String, backwards: Bool, _ done: @escaping (Bool) -> Void) {
        let options = WKFindConfiguration()
        options.backwards = backwards
        options.wraps = true
        find(text, configuration: options) { done($0.matchFound) }
    }
}

extension BrowserView: NSTextFieldDelegate {
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            guard let url = Self.url(from: field.stringValue, directory: workingDirectory, searching: true) else { return true }
            window?.giveKeyboard(to: web)
            load(url)
        case #selector(NSResponder.cancelOperation(_:)):
            field.abortEditing()
            refreshBar()
            window?.giveKeyboard(to: web)
        default: return false
        }
        return true
    }
}

/// The address, on a surface of its own so it reads as something to type in.
final class AddressField: NSTextField {
    var onFocus: (() -> Void)?

    init() {
        super.init(frame: .zero)
        let cell = PaddedCell(textCell: "")
        cell.isEditable = true
        cell.isSelectable = true
        cell.usesSingleLineMode = true
        cell.isScrollable = true
        cell.lineBreakMode = .byTruncatingTail
        self.cell = cell
        isBordered = false
        drawsBackground = false
        focusRingType = .none
        font = .systemFont(ofSize: 12.5)
        placeholderString = "Search or enter an address"
        wantsLayer = true
        layer?.cornerRadius = 7
        setAccessibilityLabel("Address")
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            onFocus?()
            // The click that put the cursor here would undo the selection.
            DispatchQueue.main.async { [weak self] in self?.currentEditor()?.selectAll(nil) }
        }
        return accepted
    }

    func paint() {
        layer?.backgroundColor = Theme.current.hover.cgColor
        textColor = Theme.current.ink
    }

    /// Centres the text and keeps it off the rounded ends.
    private final class PaddedCell: NSTextFieldCell {
        private func inset(_ rect: NSRect) -> NSRect {
            let height = ceil(cellSize(forBounds: rect).height)
            return NSRect(x: rect.minX + 7, y: rect.minY + ((rect.height - height) / 2).rounded(), width: rect.width - 14, height: height)
        }
        override func drawInterior(withFrame frame: NSRect, in view: NSView) { super.drawInterior(withFrame: inset(frame), in: view) }
        override func edit(withFrame rect: NSRect, in view: NSView, editor: NSText, delegate: Any?, event: NSEvent?) {
            super.edit(withFrame: inset(rect), in: view, editor: editor, delegate: delegate, event: event)
        }
        override func select(withFrame rect: NSRect, in view: NSView, editor: NSText, delegate: Any?, start: Int, length: Int) {
            super.select(withFrame: inset(rect), in: view, editor: editor, delegate: delegate, start: start, length: length)
        }
    }
}

// MARK: - Loading

extension BrowserView: WKNavigationDelegate, WKDownloadDelegate {
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        show(failure: nil)
        // An error from the page before would look like one from this page.
        console = []
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let error = error as NSError
        // Stopped on purpose, or became a download.
        if error.code == NSURLErrorCancelled || (error.domain == "WebKitErrorDomain" && error.code == 102) { return }
        let address = (error.userInfo[NSURLErrorFailingURLStringErrorKey] as? String) ?? requested?.absoluteString ?? ""
        show(failure: "\(error.localizedDescription)\n\(address)")
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        show(failure: "The page stopped working.")
    }

    func webView(
        _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = action.request.url, let scheme = url.scheme?.lowercased() else { return decisionHandler(.cancel) }
        if action.shouldPerformDownload { return decisionHandler(.download) }
        if ["http", "https", "file", "about", "blob", "data"].contains(scheme) { return decisionHandler(.allow) }
        decisionHandler(.cancel)
        // Mail and phone links belong to other apps. Only a click you made may
        // open one: not the page's own doing, and not an agent's.
        if action.navigationType == .linkActivated, dialogAnswer == nil, ["mailto", "tel", "facetime"].contains(scheme) {
            NSWorkspace.shared.open(url)
        }
    }

    func webView(
        _ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
        decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
    ) {
        decisionHandler(response.canShowMIMEType ? .allow : .download)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { download.delegate = self }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { download.delegate = self }

    /// Nothing is saved without asking where, so a page can't drop files on you.
    func download(
        _ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
        completionHandler: @escaping (URL?) -> Void
    ) {
        if dialogAnswer != nil {
            dialogs.append("download: \(suggestedFilename) (not saved; fetch it from the shell)")
            return completionHandler(nil)
        }
        guard let window, !isHiddenOrHasHiddenAncestor else { return completionHandler(nil) }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedFilename
        panel.beginSheetModal(for: window) { answer in
            guard answer == .OK, let url = panel.url else { return completionHandler(nil) }
            // The panel has already asked about replacing a file that is there.
            try? FileManager.default.removeItem(at: url)
            completionHandler(url)
        }
    }
}

// MARK: - What a page asks for

extension BrowserView: WKUIDelegate {
    func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
        for action: WKNavigationAction, windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        // The page keeps a line to the window it opened, which sign-in windows
        // rely on, so it has to be this exact configuration.
        let fresh = BrowserView(url: nil, directory: workingDirectory, configuration: configuration)
        onOpen?(fresh)
        return fresh.web
    }

    func webViewDidClose(_ webView: WKWebView) { onExit?() }

    private func ask(_ message: String, frame: WKFrameInfo, field: NSTextField? = nil, buttons: [String], _ done: @escaping (Bool) -> Void) {
        if let dialogAnswer {
            dialogs.append(message)
            return done(dialogAnswer)
        }
        guard let window, !isHiddenOrHasHiddenAncestor, window.attachedSheet == nil else { return done(false) }
        let alert = NSAlert()
        let host = frame.securityOrigin.host
        alert.messageText = host.isEmpty ? "This page says" : "\(host) says"
        alert.informativeText = String(message.prefix(2000))
        alert.accessoryView = field
        for button in buttons { alert.addButton(withTitle: button) }
        alert.beginSheetModal(for: window) { done($0 == .alertFirstButtonReturn) }
    }

    func webView(
        _ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void
    ) {
        ask(message, frame: frame, buttons: ["OK"]) { _ in completionHandler() }
    }

    func webView(
        _ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void
    ) {
        ask(message, frame: frame, buttons: ["OK", "Cancel"], completionHandler)
    }

    func webView(
        _ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
        initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void
    ) {
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = defaultText ?? ""
        ask(prompt, frame: frame, field: field, buttons: ["OK", "Cancel"]) { completionHandler($0 ? field.stringValue : nil) }
    }

    func webView(
        _ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
        initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void
    ) {
        guard dialogAnswer == nil, let window, !isHiddenOrHasHiddenAncestor else { return completionHandler(nil) }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.beginSheetModal(for: window) { completionHandler($0 == .OK ? panel.urls : nil) }
    }

    func webView(
        _ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
        decisionHandler: @escaping (WKPermissionDecision) -> Void
    ) {
        decisionHandler(.deny)
    }
}
