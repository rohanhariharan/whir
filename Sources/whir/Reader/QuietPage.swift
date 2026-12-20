import AppKit
import UniformTypeIdentifiers
import WebKit

/// A page for words that came from somebody else. It runs none of their scripts
/// and loads nothing but pictures on this Mac. Whir's own scripts put things on
/// it from a world they can't reach, and every link comes back to Whir.
final class QuietPage: NSObject, WKNavigationDelegate {
    static let scheme = "whir-doc"
    private static let home = "\(scheme)://page/"
    private static let world = WKContentWorld.world(name: "whir-page")

    let web: PageView
    private let styles: [String]
    private(set) var isReady = false
    /// The page is empty and can be filled: at first, and again if WebKit has to
    /// start over.
    var onReady: (() -> Void)?
    var onLink: ((URL) -> Void)?
    /// Whir's own scripts have something to say. A page's can't reach this.
    var onMessage: (([String: Any]) -> Void)?

    init(scripts: [String], styles: [String]) {
        self.styles = styles
        let configuration = WKWebViewConfiguration()
        // This is about a document's own scripts, not ours.
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.inactiveSchedulingPolicy = .none
        configuration.setURLSchemeHandler(PictureFiles(), forURLScheme: Self.scheme)
        for name in scripts {
            configuration.userContentController.addUserScript(WKUserScript(
                source: Self.resource(name, "js"), injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: Self.world
            ))
        }
        let messages = Messages()
        configuration.userContentController.add(messages, contentWorld: Self.world, name: "whir")
        web = PageView(frame: .zero, configuration: configuration)
        super.init()
        messages.page = self
        web.navigationDelegate = self
        web.allowsMagnification = true
    }

    private static func resource(_ name: String, _ type: String) -> String {
        Bundle.module.url(forResource: name, withExtension: type).flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
    }

    func load() {
        isReady = false
        web.loadHTMLString("""
            <!doctype html><meta charset="utf-8">
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src \(Self.scheme): data:; style-src 'nonce-whir'; base-uri 'none'; form-action 'none'">
            <style nonce="whir">:root { color-scheme: light dark; \(Self.colors(Theme(isDark: false))) }
            @media (prefers-color-scheme: dark) { :root { \(Self.colors(Theme(isDark: true))) } }
            \(styles.map { Self.resource($0, "css") }.joined(separator: "\n"))</style><article></article>
            """, baseURL: URL(string: Self.home))
    }

    private static func colors(_ theme: Theme) -> String {
        let named = Palette.ansi(dark: theme.isDark)
        let values: [(String, String)] = [
            ("ink", theme.ink.css), ("pane", theme.pane.css), ("secondary", theme.secondary.css), ("tertiary", theme.tertiary.css),
            ("raised", (theme.isDark ? theme.selected : theme.chrome).css), ("line", theme.selected.css), ("hover", theme.hover.css),
            ("accent", theme.cursor.css), ("selection", theme.selection.css), ("match", theme.match.css),
        ] + zip(["red", "green", "yellow", "blue", "magenta", "cyan"], 1...).map { ($0, Palette.hex(named[$1]).css) }
        return values.map { "--\($0): \($1);" }.joined(separator: " ")
    }

    /// The address a file has here, for a document's own links to start from.
    static func address(of path: String) -> String {
        var parts = URLComponents()
        parts.scheme = scheme
        parts.host = "doc"
        parts.path = path
        return parts.string ?? "\(scheme)://doc/"
    }

    func run(_ body: String, _ arguments: [String: Any] = [:], _ done: ((Any?) -> Void)? = nil) {
        web.callAsyncJavaScript(body, arguments: arguments, in: nil, in: Self.world) { done?(try? $0.get()) }
    }

    /// For tests: look at the page from where our scripts are.
    @MainActor
    func inspect(_ code: String) async throws -> String {
        let value = try await web.callAsyncJavaScript("return String(\(code))", arguments: [:], in: nil, contentWorld: Self.world)
        return value as? String ?? ""
    }

    @MainActor
    func picture() async throws -> NSImage {
        let configuration = WKSnapshotConfiguration()
        configuration.afterScreenUpdates = !web.isHiddenOrHasHiddenAncestor
        return try await web.takeSnapshot(configuration: configuration)
    }

    func clearSelection() { run("getSelection().removeAllRanges()") }

    // MARK: - WKNavigationDelegate

    func webView(
        _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        if action.navigationType == .linkActivated {
            decisionHandler(.cancel)
            if let url = action.request.url { onLink?(url) }
            return
        }
        // Only ever the empty page.
        decisionHandler(action.request.url?.absoluteString == Self.home ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isReady = true
        onReady?()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { load() }
}

/// WebKit holds on to whoever listens, so it isn't the page itself.
private final class Messages: NSObject, WKScriptMessageHandler {
    weak var page: QuietPage?
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        if let body = message.body as? [String: Any] { page?.onMessage?(body) }
    }
}

/// Gives a document the pictures it names, and no other kind of file.
private final class PictureFiles: NSObject, WKURLSchemeHandler {
    private var active = Set<ObjectIdentifier>()

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        let id = ObjectIdentifier(task)
        active.insert(id)
        let url = task.request.url!
        DispatchQueue.global(qos: .userInitiated).async {
            let found = Self.picture(at: url)
            DispatchQueue.main.async {
                guard self.active.remove(id) != nil else { return }
                guard let found else { return task.didFailWithError(URLError(.resourceUnavailable)) }
                task.didReceive(URLResponse(url: url, mimeType: found.type, expectedContentLength: found.data.count, textEncodingName: nil))
                task.didReceive(found.data)
                task.didFinish()
            }
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) { active.remove(ObjectIdentifier(task)) }

    private static func picture(at url: URL) -> (data: Data, type: String)? {
        let file = URL(fileURLWithPath: url.path(percentEncoded: false))
        guard url.host == "doc", let type = UTType(filenameExtension: file.pathExtension), type.conforms(to: .image),
              let mime = type.preferredMIMEType,
              let values = try? file.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, values.fileSize ?? 0 < 64 * 1024 * 1024,
              let data = try? Data(contentsOf: file) else { return nil }
        return (data, mime)
    }
}

private extension NSColor {
    var css: String {
        let color = usingColorSpace(.sRGB) ?? self
        let parts = [color.redComponent, color.greenComponent, color.blueComponent].map { String(Int(($0 * 255).rounded())) }
        return "rgb(\(parts.joined(separator: " ")))"
    }
}
