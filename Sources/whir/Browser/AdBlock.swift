import AppKit
import WebKit

/// Keeps ads and trackers out of browser panes. The list is our own and short:
/// the big networks, and only when a page fetches them from somewhere else, so
/// visiting one of them by name still works.
@MainActor
enum AdBlock {
    private static let domains = [
        "doubleclick.net", "googlesyndication.com", "googleadservices.com", "adservice.google.com",
        "google-analytics.com", "googletagservices.com", "amazon-adsystem.com", "adnxs.com", "adsrvr.org",
        "criteo.com", "criteo.net", "taboola.com", "outbrain.com", "rubiconproject.com", "pubmatic.com",
        "openx.net", "casalemedia.com", "indexww.com", "scorecardresearch.com", "quantserve.com",
        "moatads.com", "adsafeprotected.com", "doubleverify.com", "smartadserver.com", "3lift.com",
        "sharethrough.com", "media.net", "adform.net", "yieldmo.com", "liadm.com", "uidapi.com",
    ]
    /// Where the ads would have been.
    private static let holes = "ins.adsbygoogle, [id^=\"div-gpt-ad\"], [id^=\"google_ads_iframe\"]"

    private static var rules: String {
        let blocked: [[String: Any]] = domains.map {
            [
                "trigger": ["url-filter": "^https?://([^/]+\\.)?\($0.replacingOccurrences(of: ".", with: "\\."))[/:]", "load-type": ["third-party"]],
                "action": ["type": "block"],
            ]
        }
        let hidden: [String: Any] = ["trigger": ["url-filter": ".*"], "action": ["type": "css-display-none", "selector": holes]]
        let data = try? JSONSerialization.data(withJSONObject: blocked + [hidden])
        return data.map { String(decoding: $0, as: UTF8.self) } ?? "[]"
    }

    /// WebKit compiles a list once and it takes a moment; a page asked for
    /// before then would load with its ads.
    private static let compiled = Task { @MainActor () -> WKContentRuleList? in
        try? await WKContentRuleListStore.default()?.compileContentRuleList(forIdentifier: "jet-ads", encodedContentRuleList: rules)
    }

    /// Put the list on a page, or take it off.
    static func apply(_ blocking: Bool, to content: WKUserContentController) async {
        guard let list = await compiled.value else { return }
        content.remove(list)
        if blocking { content.add(list) }
    }
}
