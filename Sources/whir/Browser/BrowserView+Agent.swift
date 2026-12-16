import AppKit
import Carbon.HIToolbox
import JavaScriptCore
import WebKit

struct ConsoleLine: Codable {
    var level: String
    var text: String
}

// What commands do to a page. Everything here is for a caller that can't see
// the screen, so each step waits for its effect and says plainly what failed.
extension BrowserView {
    /// The page can neither see nor change what runs in here.
    private static let world = WKContentWorld.world(name: "whir")

    static func installAgentScripts(in content: WKUserContentController) {
        func source(_ name: String) -> String {
            Bundle.module.url(forResource: name, withExtension: "js").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        }
        content.addUserScript(WKUserScript(
            source: source("agent"), injectionTime: .atDocumentStart, forMainFrameOnly: true, in: world
        ))
        content.addUserScript(WKUserScript(
            source: source("console"), injectionTime: .atDocumentStart, forMainFrameOnly: false
        ))
        content.add(ConsoleRelay.shared, name: "whirConsole")
    }

    /// Pages that open each other share one of these, so it asks each message
    /// which page it came from.
    private final class ConsoleRelay: NSObject, WKScriptMessageHandler {
        static let shared = ConsoleRelay()
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let browser = message.webView?.superview as? BrowserView,
                  let body = message.body as? [String: Any],
                  let level = body["level"] as? String, let text = body["text"] as? String else { return }
            browser.console.append(ConsoleLine(level: level, text: text))
            if browser.console.count > 500 { browser.console.removeFirst(browser.console.count - 500) }
        }
    }

    // MARK: - Running scripts

    /// Run one of the functions in agent.js.
    @MainActor
    @discardableResult
    func call(_ function: String, _ arguments: Any...) async throws -> Any? {
        if let failure { throw CommandError(failure.replacingOccurrences(of: "\n", with: " ")) }
        guard web.url != nil else { throw CommandError("nothing is open in this browser yet; use `whir browser goto`") }
        return try await script(
            "return globalThis.whir.\(function)(...values)", ["values": arguments], in: Self.world, timeout: 15
        )
    }

    /// Run the caller's own code in the page, as an expression or as statements
    /// with a `return`. The result comes back as JSON.
    @MainActor
    func evaluate(_ code: String, timeout: TimeInterval) async throws -> Any {
        let expression = "(async () => (\(code)\n))()"
        let statements = "(async () => {\(code)\n})()"
        let body = Self.parses(expression) ? expression : statements
        let result = try await script("""
            const value = await \(body)
            return value === undefined ? "null" : JSON.stringify(value) ?? JSON.stringify(String(value))
            """, [:], in: .page, timeout: timeout)
        let json = result as? String ?? "null"
        return (try? JSONSerialization.jsonObject(with: Data(json.utf8), options: .fragmentsAllowed)) ?? NSNull()
    }

    private static func parses(_ code: String) -> Bool {
        let context = JSGlobalContextCreate(nil)
        defer { JSGlobalContextRelease(context) }
        let source = JSStringCreateWithUTF8CString(code)
        defer { JSStringRelease(source) }
        return JSCheckScriptSyntax(context, source, nil, 1, nil)
    }

    /// A page can be stuck in a loop or wait forever, so nothing is trusted to
    /// answer.
    @MainActor
    private func script(
        _ body: String, _ arguments: [String: Any], in world: WKContentWorld, timeout: TimeInterval
    ) async throws -> Any? {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Any?, Error>) in
            var answered = false
            func finish(_ result: Result<Any?, Error>) {
                guard !answered else { return }
                answered = true
                continuation.resume(with: result)
            }
            web.callAsyncJavaScript(body, arguments: arguments, in: nil, in: world) { result in
                switch result {
                case let .success(value): finish(.success(value is NSNull ? nil : value))
                case let .failure(error):
                    let message = (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String
                    // Waiting on something nothing can ever answer: WebKit
                    // notices when it tidies up, maybe before time runs out.
                    if (message ?? error.localizedDescription).contains("no longer reachable") {
                        return finish(.failure(CommandError("the code is waiting for something that will never happen", status: .timeout)))
                    }
                    // With no message from the script, it never got to finish.
                    finish(.failure(CommandError(
                        (message ?? error.localizedDescription)
                            .replacingOccurrences(of: #"^Error: "#, with: "", options: .regularExpression),
                        status: message == nil ? .interrupted : .failed
                    )))
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
                finish(.failure(CommandError("the page didn't answer within \(Int(timeout)) s", status: .timeout)))
            }
        }
    }

    // MARK: - Doing things

    /// Do something that may ask a question or lead to another page, then wait
    /// for that to finish. Returns what the page asked meanwhile.
    @MainActor
    func drive(accepting: Bool, _ action: () async throws -> Void) async throws -> [String] {
        if drivers == 0 { dialogs = [] }
        drivers += 1
        dialogAnswer = accepting
        defer {
            drivers -= 1
            if drivers == 0 { dialogAnswer = nil }
        }
        do {
            try await action()
        } catch let error as CommandError where error.status == .interrupted {
            // The page went away before its script could report back, which is
            // what clicking a link does.
        }
        try await waitForLoad(timeout: 15, quiet: true)
        return dialogs
    }

    /// Wait until the page has arrived. With `quiet`, taking longer is not an
    /// error: plenty of pages never quite finish.
    @MainActor
    func waitForLoad(timeout: TimeInterval, quiet: Bool = false) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        var calm = 0
        while calm < 4 {
            if failure != nil { return }
            try await Task.sleep(nanoseconds: 50_000_000)
            calm = web.isLoading ? 0 : calm + 1
            if Date() > deadline {
                if quiet { return }
                throw CommandError("still loading after \(Int(timeout)) s: \(address)", status: .timeout)
            }
        }
    }

    /// Press a key as a keyboard would, so the page does with it what it always
    /// does: Return submits, Tab moves on, arrows move.
    @MainActor
    func press(_ name: String) throws {
        guard let key = PageKey(name) else { throw CommandError("no key called '\(name)'", status: .usage) }
        if key.flags == .command, key.characters == "a" {
            // This one is the Edit menu's job, not the keyboard's.
            NSApp.sendAction(#selector(NSText.selectAll(_:)), to: web, from: nil)
            return
        }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: key.flags, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window?.windowNumber ?? 0, context: nil, characters: key.characters,
                charactersIgnoringModifiers: key.characters, isARepeat: false, keyCode: key.code
            ) else { continue }
            type == .keyDown ? web.keyDown(with: event) : web.keyUp(with: event)
        }
    }

    @MainActor
    func picture() async throws -> NSImage {
        guard web.url != nil, failure == nil else { throw CommandError("there is no page to take a picture of") }
        let configuration = WKSnapshotConfiguration()
        configuration.afterScreenUpdates = !isHiddenOrHasHiddenAncestor
        return try await web.takeSnapshot(configuration: configuration)
    }
}

private struct PageKey {
    var code: UInt16
    var characters: String
    var flags: NSEvent.ModifierFlags = []

    private static func function(_ value: Int) -> String { String(UnicodeScalar(UInt16(value))!) }

    private static let named: [String: (Int, String)] = [
        "enter": (kVK_Return, "\r"), "return": (kVK_Return, "\r"), "tab": (kVK_Tab, "\t"),
        "escape": (kVK_Escape, "\u{1b}"), "esc": (kVK_Escape, "\u{1b}"), "space": (kVK_Space, " "),
        "backspace": (kVK_Delete, "\u{7f}"), "delete": (kVK_ForwardDelete, function(NSDeleteFunctionKey)),
        "up": (kVK_UpArrow, function(NSUpArrowFunctionKey)), "down": (kVK_DownArrow, function(NSDownArrowFunctionKey)),
        "left": (kVK_LeftArrow, function(NSLeftArrowFunctionKey)), "right": (kVK_RightArrow, function(NSRightArrowFunctionKey)),
        "home": (kVK_Home, function(NSHomeFunctionKey)), "end": (kVK_End, function(NSEndFunctionKey)),
        "pageup": (kVK_PageUp, function(NSPageUpFunctionKey)), "pagedown": (kVK_PageDown, function(NSPageDownFunctionKey)),
    ]
    private static let letters: [Character: Int] = [
        "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E, "f": kVK_ANSI_F,
        "g": kVK_ANSI_G, "h": kVK_ANSI_H, "i": kVK_ANSI_I, "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L,
        "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O, "p": kVK_ANSI_P, "q": kVK_ANSI_Q, "r": kVK_ANSI_R,
        "s": kVK_ANSI_S, "t": kVK_ANSI_T, "u": kVK_ANSI_U, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X,
        "y": kVK_ANSI_Y, "z": kVK_ANSI_Z,
    ]

    init?(_ name: String) {
        let (parts, last) = splitKeyName(name)
        for part in parts {
            switch part.lowercased() {
            case "shift": flags.insert(.shift)
            case "ctrl", "control": flags.insert(.control)
            case "alt", "option": flags.insert(.option)
            case "cmd", "command", "meta": flags.insert(.command)
            default: return nil
            }
        }
        if let key = Self.named[last.lowercased()] {
            code = UInt16(key.0)
            characters = key.1
        } else if last.count == 1, let character = last.first {
            code = UInt16(Self.letters[Character(last.lowercased())] ?? 0)
            characters = flags.contains(.shift) ? last.uppercased() : String(character)
        } else {
            return nil
        }
    }
}
