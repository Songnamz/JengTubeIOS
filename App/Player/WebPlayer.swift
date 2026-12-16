import UIKit
import WebKit

/// Fallback player: the real m.youtube.com watch page in an app-owned web view, trimmed down to the
/// video by webplayer.js (the same script as the Android app). Used when no stream can be played.
@MainActor
final class WebPlayer: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    struct State {
        var paused = true
        var position = 0.0
        var duration = 0.0
        var ended = false
        var buffering = true
        var ad = false
        var videoId: String?
    }

    let view: WKWebView
    var onState: ((State) -> Void)?
    var onTitle: ((String) -> Void)?
    var onFailure: ((Error) -> Void)?
    private var rulesReady = false
    private var pending: URLRequest?

    override init() {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        // Without this, YouTube treats the app's web view as an unknown browser.
        config.applicationNameForUserAgent = "Version/18.5 Mobile/15E148 Safari/604.1"
        config.userContentController.addUserScript(
            WKUserScript(source: Self.script, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        )
        view = WKWebView(frame: .zero, configuration: config)
        super.init()
        config.userContentController.add(Relay(self), name: "jengtube")
        view.navigationDelegate = self
        view.isOpaque = false
        view.backgroundColor = .black
        view.scrollView.backgroundColor = .black
        view.scrollView.isScrollEnabled = false
        view.scrollView.contentInsetAdjustmentBehavior = .never

        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "ads", encodedContentRuleList: Self.blockRules) { [weak self] rules, error in
            Task { @MainActor in
                guard let self else { return }
                if let rules { self.view.configuration.userContentController.add(rules) }
                if let error { ErrorLog.shared.add("Ad block rules", error) }
                self.rulesReady = true
                if let request = self.pending {
                    self.pending = nil
                    self.view.load(request)
                }
            }
        }
    }

    func load(_ videoId: String, at start: Double) {
        guard let url = URL(string: "https://m.youtube.com/watch?v=\(videoId)&t=\(Int(start))s") else { return }
        let request = URLRequest(url: url)
        // Never load a page before the ad rules are in place.
        if rulesReady { view.load(request) } else { pending = request }
    }

    func stop() {
        pending = nil
        view.loadHTMLString("<body style='background:#000'></body>", baseURL: nil)
    }

    func play() { run("play()") }
    func pause() { run("pause()") }
    func seek(_ seconds: Double) { run("seek(\(seconds))") }
    func speed(_ rate: Double) { run("speed(\(rate))") }
    func loop(_ on: Bool) { run("loop(\(on))") }
    /// The app is being minimized: undo the pauses that follow for a moment.
    func hold(_ ms: Int) { run("hold(\(ms))") }

    private func run(_ call: String) { view.evaluateJavaScript("window.jt && jt.\(call)", completionHandler: nil) }

    // MARK: Page to app

    nonisolated func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        MainActor.assumeIsolated { receive(message.body) }
    }

    private func receive(_ any: Any) {
        guard let body = any as? [String: Any], let kind = body["kind"] as? String else { return }
        func number(_ key: String) -> Double { (body[key] as? NSNumber)?.doubleValue ?? 0 }
        func flag(_ key: String) -> Bool { (body[key] as? NSNumber)?.boolValue ?? false }
        switch kind {
        case "state":
            onState?(State(paused: flag("paused"), position: number("position"), duration: max(0, number("duration")), ended: flag("ended"),
                           buffering: flag("buffering"), ad: flag("ad"), videoId: (body["url"] as? String).flatMap { YouTubeLink.videoId(in: $0) }))
        case "title":
            if let title = body["title"] as? String { onTitle?(title) }
        default:
            break
        }
    }

    // MARK: Navigation

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        let url = action.request.url
        let scheme = url?.scheme ?? ""
        // "Open in the YouTube app" and other app links go nowhere.
        guard ["https", "about", "data", "blob"].contains(scheme) else { return decisionHandler(.cancel) }
        let mainFrame = action.targetFrame?.isMainFrame ?? true
        let host = url?.host ?? ""
        let allowed = host.isEmpty || host == "youtube.com" || host.hasSuffix(".youtube.com") || host.hasSuffix(".google.com")
        decisionHandler(mainFrame && !allowed ? .cancel : .allow)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { onFailure?(error) }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { webView.reload() }

    // MARK: Script

    /// WKUserContentController keeps its handler forever; this breaks the cycle.
    private final class Relay: NSObject, WKScriptMessageHandler {
        weak var target: WebPlayer?
        init(_ target: WebPlayer) { self.target = target }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            target?.userContentController(controller, didReceive: message)
        }
    }

    private static let script: String = {
        func resource(_ name: String, _ ext: String) -> String {
            guard let url = Bundle.main.url(forResource: name, withExtension: ext) else { return "" }
            return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        }
        let css = resource("webplayer", "css")
        let quoted = (try? JSONEncoder().encode(css)).flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
        // The script talks to Android's JengBridge; give it the same thing here.
        let bridge = """
        window.JengBridge = (function () {
          function send(m) { try { window.webkit.messageHandlers.jengtube.postMessage(m); } catch (e) {} }
          return {
            onState: function (paused, position, duration, ended, buffering, ad, url) {
              send({ kind: 'state', paused: paused, position: position, duration: duration, ended: ended, buffering: buffering, ad: ad, url: url });
            },
            onTitle: function (title) { send({ kind: 'title', title: title }); },
            onDebug: function () {}
          };
        })();

        """
        return bridge + resource("webplayer", "js").replacingOccurrences(of: "__CSS_JSON__", with: quoted)
    }()

    /// Same hosts and paths as the Android app.
    private static let blockRules: String = {
        let hosts = ["doubleclick.net", "googlesyndication.com", "googleadservices.com", "google-analytics.com", "googletagservices.com", "adservice.google.com"]
        let paths = ["/pagead/", "/api/stats/ads", "/ptracking", "/get_midroll_info", "/ad_data_204"]
        func escape(_ s: String) -> String { s.replacingOccurrences(of: ".", with: "\\.") }
        let filters = hosts.map { "^https?://([^/]+\\.)?" + escape($0) + "/" } + paths.map { "^https?://[^/]+" + escape($0) }
        let rules: [[String: Any]] = filters.map { ["trigger": ["url-filter": $0], "action": ["type": "block"]] }
        let data = (try? JSONSerialization.data(withJSONObject: rules)) ?? Data("[]".utf8)
        return String(data: data, encoding: .utf8) ?? "[]"
    }()
}
