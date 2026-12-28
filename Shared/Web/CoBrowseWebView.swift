import SwiftUI
import WebKit

/// Shared public WKWebView controller powering iPhone, iPad, and Apple Vision Pro.
@MainActor
final class CoBrowseWebCoordinator: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false
    @Published var isLoading: Bool = false
    @Published var progress: Double = 0
    @Published var currentURLString: String? = nil
    @Published var currentTitle: String = "Syncly"
    @Published var hasActiveVideo: Bool = false
    @Published var isCinemaZoomed: Bool = false
    @Published var playbackRate: Double = 1.0

    var onNavigationCommitted: ((String, String) -> Void)?
    var onLocalScroll: ((Double) -> Void)?
    var onLocalPointer: ((Double, Double) -> Void)?
    var onLocalVideoEvent: ((Double, Bool, Double) -> Void)?
    var onVideoReady: (() -> Void)?
    var onToast: ((String) -> Void)?

    weak var webView: WKWebView?
    private var observations: [NSKeyValueObservation] = []
    private var isRemoteNavigationInFlight: Bool = false
    private var recentOOMReloadTimestamps: [TimeInterval] = []

    func makeWebView() -> WKWebView {
        if let existing = webView { return existing }

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        config.allowsAirPlayForMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.preferences.javaScriptCanOpenWindowsAutomatically = true

        let ucc = config.userContentController
        ucc.add(WeakCoBrowseScriptProxy(target: self), name: "sideView")
        ucc.addUserScript(
            WKUserScript(
                source: CoBrowseScripts.script,
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: false
            )
        )

        let wv = WKWebView(frame: .zero, configuration: config)
        wv.navigationDelegate = self
        wv.uiDelegate = self
        #if os(iOS)
        wv.allowsBackForwardNavigationGestures = true
        #endif
        wv.isOpaque = false
        wv.backgroundColor = .clear
        wv.scrollView.backgroundColor = .clear

        observations = [
            wv.observe(\.canGoBack, options: [.new]) { [weak self] view, _ in
                Task { @MainActor in self?.canGoBack = view.canGoBack }
            },
            wv.observe(\.canGoForward, options: [.new]) { [weak self] view, _ in
                Task { @MainActor in self?.canGoForward = view.canGoForward }
            },
            wv.observe(\.isLoading, options: [.new]) { [weak self] view, _ in
                Task { @MainActor in self?.isLoading = view.isLoading }
            },
            wv.observe(\.estimatedProgress, options: [.new]) { [weak self] view, _ in
                Task { @MainActor in self?.progress = view.estimatedProgress }
            },
            wv.observe(\.title, options: [.new]) { [weak self] view, _ in
                Task { @MainActor in
                    if let t = view.title, !t.isEmpty { self?.currentTitle = t }
                }
            },
            wv.observe(\.url, options: [.new]) { [weak self] view, _ in
                Task { @MainActor in self?.currentURLString = view.url?.absoluteString }
            }
        ]

        self.webView = wv
        return wv
    }

    func load(url: URL, isRemote: Bool = false) {
        isCinemaZoomed = false
        hasActiveVideo = false
        isRemoteNavigationInFlight = isRemote
        currentURLString = url.absoluteString
        webView?.load(URLRequest(url: url))
    }

    /// Cleanly pauses media and releases WebKit delegate/script handlers when closing a visionOS window.
    func teardown() {
        observations.removeAll()
        if let wv = webView {
            wv.stopLoading()
            wv.configuration.userContentController.removeScriptMessageHandler(forName: "sideView")
            wv.loadHTMLString("", baseURL: nil)
            wv.navigationDelegate = nil
            wv.uiDelegate = nil
        }
        webView = nil
        isCinemaZoomed = false
        hasActiveVideo = false
    }

    func goBack() {
        isCinemaZoomed = false
        isRemoteNavigationInFlight = false
        webView?.goBack()
    }

    func goForward() {
        isCinemaZoomed = false
        isRemoteNavigationInFlight = false
        webView?.goForward()
    }

    func reload() {
        isCinemaZoomed = false
        isRemoteNavigationInFlight = false
        webView?.reload()
    }

    func setPlaybackRate(_ rate: Double) {
        playbackRate = rate
        webView?.evaluateJavaScript("window.__sideView ? window.__sideView.setPlaybackRate(\(rate)) : null") { [weak self] result, _ in
            guard let self = self, let dict = result as? [String: Any] else { return }
            let cur = (dict["current"] as? Double) ?? ((dict["current"] as? NSNumber)?.doubleValue ?? 0)
            let paused = (dict["paused"] as? Bool) ?? ((dict["paused"] as? NSNumber)?.boolValue ?? false)
            let applied = (dict["rate"] as? Double) ?? ((dict["rate"] as? NSNumber)?.doubleValue ?? rate)
            Task { @MainActor in
                self.playbackRate = applied
                self.onLocalVideoEvent?(cur, paused, applied)
            }
        }
    }

    func toggleCinemaZoom() {
        guard let wv = webView else { return }
        if isCinemaZoomed {
            isCinemaZoomed = false
            wv.evaluateJavaScript("window.__sideView && window.__sideView.exitCinemaZoom();", completionHandler: nil)
        } else {
            wv.evaluateJavaScript("window.__sideView ? window.__sideView.enterCinemaZoom() : false") { [weak self] res, _ in
                Task { @MainActor in
                    let ok = (res as? Bool) ?? ((res as? NSNumber)?.boolValue ?? false)
                    self?.isCinemaZoomed = ok
                    if !ok {
                        self?.onToast?(L10n.tr(
                            "未检测到可放大视频，请先开始播放画面",
                            en: "No expandable HTML5 video found yet — start playing first."
                        ))
                    }
                }
            }
        }
    }

    func applyRemoteScroll(_ ratioY: Double) {
        guard ratioY.isFinite else { return }
        let clamped = min(max(ratioY, 0), 1)
        webView?.evaluateJavaScript("window.__sideView && window.__sideView.applyRemoteScroll(\(clamped));", completionHandler: nil)
    }

    func showPartnerPointer(normX: Double, normY: Double) {
        guard normX.isFinite, normY.isFinite else { return }
        webView?.evaluateJavaScript("window.__sideView && window.__sideView.showPartnerPointer(\(normX), \(normY));", completionHandler: nil)
    }

    func applyRemoteVideo(targetSec: Double, isPaused: Bool, rate: Double, tolerance: Double) {
        let safeSec = targetSec.isFinite && targetSec >= 0 ? targetSec : 0
        let safeRate = rate.isFinite && rate > 0 ? rate : 1.0
        let safeTol = tolerance.isFinite && tolerance > 0.4 ? tolerance : 1.8
        let pausedFlag = isPaused ? "true" : "false"
        playbackRate = safeRate
        webView?.evaluateJavaScript(
            "window.__sideView && window.__sideView.applyRemoteVideo(\(safeSec), \(pausedFlag), \(safeRate), \(safeTol));",
            completionHandler: nil
        )
    }

    /// Returns `(scrollY, hasVideo, currentTime, isPaused, playbackRate)`.
    func fetchSnapshot(completion: @escaping (Double, Bool, Double, Bool, Double) -> Void) {
        guard let wv = webView else {
            completion(0, false, 0, false, playbackRate)
            return
        }
        wv.evaluateJavaScript("window.__sideView ? window.__sideView.getSnapshot() : null") { [weak self] result, _ in
            Task { @MainActor in
                if let dict = result as? [String: Any] {
                    let scrollY = (dict["scrollY"] as? Double) ?? ((dict["scrollY"] as? NSNumber)?.doubleValue ?? 0)
                    let hasVideo = (dict["hasVideo"] as? Bool) ?? ((dict["hasVideo"] as? NSNumber)?.boolValue ?? false)
                    let cur = (dict["current"] as? Double) ?? ((dict["current"] as? NSNumber)?.doubleValue ?? 0)
                    let paused = (dict["paused"] as? Bool) ?? ((dict["paused"] as? NSNumber)?.boolValue ?? false)
                    let rate = (dict["rate"] as? Double) ?? ((dict["rate"] as? NSNumber)?.doubleValue ?? (self?.playbackRate ?? 1.0))
                    completion(scrollY, hasVideo, cur, paused, rate)
                } else {
                    completion(0, false, 0, false, self?.playbackRate ?? 1.0)
                }
            }
        }
    }

    // MARK: - WKNavigationDelegate & WKUIDelegate

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if navigationAction.targetFrame == nil, navigationAction.request.url != nil {
            webView.load(navigationAction.request)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isCinemaZoomed = false
        let wasRemote = isRemoteNavigationInFlight
        isRemoteNavigationInFlight = false
        if let urlStr = webView.url?.absoluteString {
            currentURLString = urlStr
            if !wasRemote {
                onNavigationCommitted?(urlStr, webView.title ?? urlStr)
            }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        isRemoteNavigationInFlight = false
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        isRemoteNavigationInFlight = false
    }

    /// Graceful OOM recovery: auto-reload on jetsam, capped at 2 retries per 15s to prevent crash loops on malformed pages.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        isCinemaZoomed = false
        hasActiveVideo = false
        let now = Date().timeIntervalSince1970
        recentOOMReloadTimestamps = recentOOMReloadTimestamps.filter { (now - $0) < 15.0 }
        if recentOOMReloadTimestamps.count < 2 {
            recentOOMReloadTimestamps.append(now)
            onToast?(L10n.tr("页面内存已释放，正在自动恢复…", en: "Web page reloaded after memory recovery…"))
            webView.reload()
        } else {
            onToast?(L10n.tr("该页面占用内存过高，已停止自动重载", en: "This page used too much memory; auto-reload paused."))
        }
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil {
            webView.load(navigationAction.request)
        }
        return nil
    }

    // MARK: - WKScriptMessageHandler

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any],
              let type = body["type"] as? String else { return }

        switch type {
        case "spaNavigate":
            if let urlStr = body["url"] as? String {
                currentURLString = urlStr
                isCinemaZoomed = false
                hasActiveVideo = false
                onNavigationCommitted?(urlStr, (body["title"] as? String) ?? currentTitle)
            }
        case "scroll":
            if let ratioY = (body["ratioY"] as? Double) ?? (body["ratioY"] as? NSNumber)?.doubleValue {
                onLocalScroll?(ratioY)
            }
        case "pointer":
            let nx = (body["nx"] as? Double) ?? ((body["nx"] as? NSNumber)?.doubleValue ?? -1)
            let ny = (body["ny"] as? Double) ?? ((body["ny"] as? NSNumber)?.doubleValue ?? -1)
            if nx >= 0 && ny >= 0 {
                onLocalPointer?(nx, ny)
            }
        case "videoEvent":
            hasActiveVideo = true
            let cur = (body["current"] as? Double) ?? ((body["current"] as? NSNumber)?.doubleValue ?? 0)
            let paused = (body["paused"] as? Bool) ?? ((body["paused"] as? NSNumber)?.boolValue ?? false)
            let rate = (body["rate"] as? Double) ?? ((body["rate"] as? NSNumber)?.doubleValue ?? 1.0)
            playbackRate = rate
            onLocalVideoEvent?(cur, paused, rate)
        case "videoReady":
            hasActiveVideo = true
            onVideoReady?()
        case "autoplayBlocked":
            onToast?(L10n.tr(
                "轻点视频画面即可同步播放与开启声音",
                en: "Tap the video once to start synced playback with audio."
            ))
        default:
            break
        }
    }
}

private final class WeakCoBrowseScriptProxy: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

struct CoBrowseWebViewRepresentable: UIViewRepresentable {
    @ObservedObject var coordinator: CoBrowseWebCoordinator

    func makeUIView(context: Context) -> WKWebView {
        coordinator.makeWebView()
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
