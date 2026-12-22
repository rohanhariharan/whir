import AppKit

extension CommandRunner {
    func browser(_ arguments: inout Arguments, _ call: Call) async throws -> Reply {
        let name = try arguments.next("browser command; see `jet help browser`")
        if name == "open" { return try await open(&arguments, call) }

        let (id, browser) = try target(&arguments, call)
        do {
            return try await command(name, &arguments, call, id, browser)
        } catch var error as CommandError where error.status != .usage && error.found == nil {
            let page = [browser.title, browser.address].filter { !$0.isEmpty }.joined(separator: " — ")
            error.found = page.isEmpty ? "page: nothing is open in \(id)" : "page: \(page)"
            error.hint = Self.hint(for: error, in: id)
            throw error
        }
    }

    private static func hint(for error: CommandError, in pane: String) -> String? {
        let message = error.message
        func says(_ words: String...) -> Bool { words.contains { message.contains($0) } }
        if says("not on this page any more", "nothing matches", "elements; use a ref", "but hidden", "covered by", "not a ref or") {
            return "`jet browser snapshot \(pane)` for what is there now, with fresh refs"
        }
        if says("is disabled") { return "fill in what the page asks for first, or `jet browser snapshot \(pane)`" }
        if says("nothing after") { return "`jet browser text \(pane)` for what it says now, or a longer --timeout" }
        if says("didn't answer", "still loading") { return "a longer --timeout, or `jet browser reload \(pane)`" }
        if says("nothing is open") { return "`jet browser goto \(pane) <address>`" }
        if says("has the cursor") { return "`jet browser click \(pane) <field>`, then type" }
        return nil
    }

    private func command(
        _ name: String, _ arguments: inout Arguments, _ call: Call, _ id: String, _ browser: BrowserView
    ) async throws -> Reply {
        let wantsSnapshot = arguments.flag("--snapshot")
        let accept = arguments.flag("--accept")

        /// Do it, let it settle, then say where that left the page.
        func act(_ action: () async throws -> Void) async throws -> Reply {
            let asked = try await browser.drive(accepting: accept, action)
            return try await report(id, browser, asked: asked, accepted: accept, snapshot: wantsSnapshot)
        }

        switch name {
        case "goto":
            let address = try arguments.next("address")
            try arguments.finish()
            let url = try url(address, call)
            return try await act { browser.load(url) }
        case "back":
            try arguments.finish()
            guard browser.web.canGoBack else { throw CommandError("there is no page to go back to") }
            return try await act { browser.goBack(nil) }
        case "forward":
            try arguments.finish()
            guard browser.web.canGoForward else { throw CommandError("there is no page to go forward to") }
            return try await act { browser.goForward(nil) }
        case "reload":
            try arguments.finish()
            return try await act { browser.reload(nil) }

        case "do":
            let steps = arguments.steps()
            guard !steps.isEmpty else { throw CommandError("say what to do: click e4 , press enter , wait --text Saved", status: .usage) }
            // All of them are read before the first is done, so a slip in the
            // third doesn't leave the page halfway.
            for (number, step) in steps.enumerated() where !Self.steps.contains(step.first ?? "") {
                throw CommandError("step \(number + 1): '\(step.joined(separator: " "))' can't be a step; see `jet help browser`", status: .usage)
            }
            var asked: [String] = []
            defer { browser.before = nil }
            for (number, step) in steps.enumerated() {
                // A wait for a change counts from before the step ahead of it,
                // which may well have changed the page by the time it returns.
                if number + 1 < steps.count, let watched = Self.watched(by: steps[number + 1]) {
                    browser.before = try? await reading(browser, watched)
                }
                var words = Arguments([step[0], id] + step.dropFirst() + (accept && step[0] != "wait" ? ["--accept"] : []))
                do {
                    let reply = try await self.browser(&words, call)
                    asked += (reply.json as? [String: Any])?["dialogs"] as? [String] ?? []
                } catch let error as CommandError {
                    // As it would be typed, so it is clear where the words end.
                    let typed = step.map { $0.contains(" ") ? "\"\($0)\"" : $0 }.joined(separator: " ")
                    var failed = error
                    failed.message = "step \(number + 1) (\(typed)): \(error.message)"
                    failed.step = number + 1
                    throw failed
                }
            }
            return try await report(id, browser, asked: asked, accepted: accept, snapshot: wantsSnapshot)

        case "ads":
            let way = arguments.next()
            try arguments.finish()
            if let way {
                guard ["on", "off"].contains(way) else { throw CommandError("say on or off", status: .usage) }
                guard way == "off" || Preferences.blocksAds else {
                    throw CommandError("ad blocking is off in Jet's settings, under Behavior")
                }
                _ = try await browser.drive(accepting: false) { browser.block(ads: way == "on") }
            }
            let state = browser.blocksAds ? "blocked" : "allowed"
            return Reply(text: "ads are \(state) in \(id)", json: ["pane": id, "blocked": browser.blocksAds])
        case "snapshot":
            let interactive = arguments.flag("--interactive")
            try arguments.finish()
            return try await outline(id, browser, interactive: interactive)
        case "text":
            let selector = try arguments.text() ?? ""
            let text = try await browser.call("text", selector) as? String ?? ""
            return Reply(text: text, json: ["pane": id, "url": browser.address, "text": text])
        case "console":
            let clear = arguments.flag("--clear")
            try arguments.finish()
            let lines = browser.console
            if clear { browser.console = [] }
            return Reply(
                text: lines.map { "\($0.level): \($0.text)" }.joined(separator: "\n"),
                json: lines.map { ["level": $0.level, "text": $0.text] }
            )

        case "click", "hover":
            let element = try arguments.text() ?? ""
            guard !element.isEmpty else { throw CommandError("say what to \(name): a ref like e4, or a CSS selector", status: .usage) }
            return try await act { try await browser.call(name, element) }
        case "fill", "select":
            let element = try arguments.next("field: a ref like e4, or a CSS selector")
            // An empty string is how a field is cleared, so it has to be said.
            guard let value = try arguments.text().map(call.resolve) else {
                throw CommandError("say what to \(name == "fill" ? "put in it" : "choose")", status: .usage)
            }
            return try await act { try await browser.call(name, element, value) }
        case "type":
            guard let text = try arguments.text().map(call.resolve), !text.isEmpty else { throw CommandError("say what to type", status: .usage) }
            return try await act { try await browser.call("type", text) }
        case "press":
            let key = try arguments.next("key, such as enter or tab")
            try arguments.finish()
            return try await act { try browser.press(key) }
        case "scroll":
            let place = try arguments.next("way: up, down, top, bottom, or an element")
            try arguments.finish()
            let where_ = try await browser.call("scroll", place) as? String ?? ""
            return Reply(text: where_, json: ["pane": id, "position": where_])

        case "eval":
            let timeout = try arguments.number("--timeout") ?? 15
            guard let code = try arguments.text().map(call.resolve), !code.isEmpty else { throw CommandError("say what to run", status: .usage) }
            var result: Any = NSNull()
            let asked = try await browser.drive(accepting: accept) { result = try await browser.evaluate(code, timeout: timeout) }
            var text = result as? String ?? ""
            if !(result is String), !(result is NSNull),
               let data = try? JSONSerialization.data(withJSONObject: result, options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes]) {
                text = String(decoding: data, as: UTF8.self)
            }
            var reply = Reply(text: ([text] + asked.map(Self.describe(accept))).filter { !$0.isEmpty }.joined(separator: "\n"), json: result)
            if result is NSNull, !code.contains("return"), code.contains(";") || code.contains("\n") {
                reply.note = "nothing came back: several statements need a `return`"
            }
            return reply

        case "wait":
            let timeout = try arguments.number("--timeout") ?? 30
            let text = try arguments.option("--text")
            let element = try arguments.option("--element")
            let gone = try arguments.option("--gone")
            let address = try arguments.option("--url")
            let change = arguments.flag("--change")
            // What to watch: one element, or everything readable.
            let watched = change ? arguments.next() ?? "" : ""
            try arguments.finish()
            var before = change ? browser.before : nil
            browser.before = nil
            if change, before == nil { before = try await reading(browser, watched) }
            var latest: (text: String, since: Date)?
            var changedAt: Date?
            if text == nil, element == nil, gone == nil, address == nil, !change {
                try await browser.waitForLoad(timeout: timeout)
            } else {
                // Which of the things asked for is still not so.
                var missing = "the page never settled"
                do { let _: Bool = try await poll(every: 0.15, timeout: timeout, call) {
                    if let failure = browser.failure { throw CommandError(failure) }
                    guard !browser.web.isLoading || browser.web.url != nil else { return nil }
                    if let address, !browser.address.contains(address) {
                        missing = "the address never had \"\(address)\" in it"
                        return nil
                    }
                    do {
                        if let text, (try await browser.call("text", "") as? String)?.contains(text) != true {
                            missing = "\"\(text)\" never appeared"
                            return nil
                        }
                        if let element, try await browser.call("has", element) as? Bool != true {
                            missing = "nothing visible matched \(element)"
                            return nil
                        }
                        if let gone, try await browser.call("has", gone) as? Bool != false {
                            missing = "\(gone) never went away"
                            return nil
                        }
                        if change {
                            let now = try await reading(browser, watched)
                            missing = watched.isEmpty ? "nothing but numbers changed" : "\(watched) didn't change"
                            if now == before { return nil }
                            // Then give the rest of it a moment to arrive, but not
                            // for ever on a page that never stops.
                            if changedAt == nil { changedAt = Date() }
                            if latest?.text != now { latest = (now, Date()) }
                            if Date().timeIntervalSince(latest!.since) < 0.3, Date().timeIntervalSince(changedAt!) < 2 { return nil }
                        }
                    } catch let error as CommandError where error.status == .interrupted { return nil }
                    return true
                }
                } catch var error as CommandError where error.status == .timeout {
                    error.message += ": " + missing
                    throw error
                }
            }
            return try await report(id, browser, asked: [], accepted: false, snapshot: wantsSnapshot)

        default:
            throw CommandError("no browser command called '\(name)'; see `jet help browser`", status: .usage)
        }
    }

    /// What `do` can string together: the commands that act or wait, and have
    /// nothing of their own to print.
    private static let steps: Set = ["goto", "back", "forward", "reload", "click", "hover", "fill", "select", "type", "press", "wait"]

    /// What a step watches for a change in, if it waits for one.
    private static func watched(by step: [String]) -> String? {
        guard step.first == "wait", let at = step.firstIndex(of: "--change") else { return nil }
        let next = step.indices.contains(at + 1) ? step[at + 1] : ""
        return next.hasPrefix("--") ? "" : next
    }

    /// An element's text as it is. The whole page's with its numbers left out,
    /// or a clock or a counter would be a change every second.
    private func reading(_ browser: BrowserView, _ element: String) async throws -> String {
        let text = try await browser.call("text", element) as? String ?? ""
        return element.isEmpty ? text.filter { !$0.isNumber } : text
    }

    // MARK: - Which browser

    /// The one named, or the only one beside the caller.
    private func target(_ arguments: inout Arguments, _ call: Call) throws -> (id: String, browser: BrowserView) {
        if let id = arguments.nextPane() {
            guard let browser = try place(id).panel.browser else { throw CommandError("\(id) is a \(try place(id).panel.kind), not a browser") }
            return (id, browser)
        }
        let nearby = try stage(here(call)).session.allPanels().filter { $0.browser != nil }
        guard let only = nearby.first, let browser = only.browser else {
            throw CommandError("no browser is open here; start one with `jet browser open`")
        }
        guard nearby.count == 1 else {
            throw CommandError("say which browser: \(nearby.map(\.id).joined(separator: ", "))", status: .usage)
        }
        return (only.id, browser)
    }

    private func url(_ text: String, _ call: Call) throws -> URL {
        // A file in the caller's folder needs no `./`, as with any other command.
        let file = call.url(forPath: text)
        if !text.contains(":"), FileManager.default.fileExists(atPath: file.path) { return file }
        guard let url = BrowserView.url(from: text, directory: call.request.directory, searching: false) else {
            throw CommandError("'\(text)' is not an address or a file", status: .usage)
        }
        return url
    }

    private func open(_ arguments: inout Arguments, _ call: Call) async throws -> Reply {
        var target = try stage(arguments.option("--pane").map(place) ?? here(call))
        let focus = arguments.flag("--focus")
        let wantsSnapshot = arguments.flag("--snapshot")
        let side: SplitNodeView.Axis? = arguments.flag("--down") ? .vertical : arguments.flag("--right") ? .horizontal : nil
        let address = try arguments.next().map { try url($0, call) }
        try arguments.finish()
        // Beside a pane on another computer, a local address means that computer.
        let host = target.panel.terminal?.host

        let browser = BrowserView(url: nil, directory: target.panel.content.workingDirectory)
        let axis = side ?? findRoom(&target)
        guard let fresh = target.session.split(target.panel, axis: axis, content: browser, focus: false) else {
            throw CommandError("could not open a browser beside \(target.panel.id)")
        }
        if focus { tabs.reveal(fresh, in: target.session) }
        guard let address else { return Reply(text: fresh.id, json: ["pane": fresh.id]) }

        do {
            let reached = host != nil && PortTunnels.isLocal(address) ? try await PortTunnels.url(address, on: host!) : address
            let asked = try await browser.drive(accepting: false) { browser.load(reached) }
            var reply = try await report(fresh.id, browser, asked: asked, accepted: false, snapshot: wantsSnapshot)
            reply.text = fresh.id + "\n" + reply.text
            return reply
        } catch let error as CommandError {
            // The pane is there either way, and the caller has to know its name.
            throw CommandError("\(fresh.id): \(error.message)", status: error.status)
        }
    }

    // MARK: - Saying what happened

    private static func describe(_ accepted: Bool) -> (String) -> String {
        { "the page asked: \($0) (answered \(accepted ? "yes" : "no"))" }
    }

    private func report(
        _ id: String, _ browser: BrowserView, asked: [String], accepted: Bool, snapshot: Bool
    ) async throws -> Reply {
        if let failure = browser.failure { throw CommandError(failure.replacingOccurrences(of: "\n", with: " ")) }
        var lines = [browser.title, browser.address] + asked.map(Self.describe(accepted))
        var json: [String: Any] = ["pane": id, "title": browser.title, "url": browser.address]
        if !asked.isEmpty { json["dialogs"] = asked }
        if browser.web.isLoading { lines.append("(still loading)") }
        if snapshot {
            let outline = try await outline(id, browser, interactive: false)
            lines += ["", outline.text]
            json["snapshot"] = outline.text
        }
        return Reply(text: lines.joined(separator: "\n"), json: json)
    }

    private func outline(_ id: String, _ browser: BrowserView, interactive: Bool) async throws -> Reply {
        let result = try await browser.call("snapshot", browser.lastRef, interactive) as? [String: Any]
        browser.lastRef = result?["lastRef"] as? Int ?? browser.lastRef
        let text = result?["text"] as? String ?? ""
        return Reply(text: text, json: ["pane": id, "title": browser.title, "url": browser.address, "snapshot": text])
    }
}
