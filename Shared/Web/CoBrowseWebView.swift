import SwiftUI
import WebKit
#if canImport(UIKit)
import UIKit
#endif

/// Native representation of JavaScript `alert` / `confirm` / `prompt` dialogs surfaced safely in SwiftUI.
/// Guarantees via a lock-protected `deinit` safety net that WebKit's completion handler is ALWAYS invoked
/// exactly once — preventing `NSInternalInconsistencyException` (`SIGABRT`) even on window teardown or dialog replacement.
final class WebJSDialog: Identifiable, @unchecked Sendable {
    enum Kind {
        case alert(onDismiss: () -> Void)
        case confirm(onResolve: (Bool) -> Void)
        case prompt(defaultText: String, onResolve: (String?) -> Void)
    }

    let id = UUID()
    let message: String
    let kind: Kind
    private let lock = NSLock()
    private var resolved = false

    init(message: String, kind: Kind) {
        self.message = message
        self.kind = kind
    }

    deinit {
        cancelIfUnresolved()
    }

    private func claimResolution() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if resolved { return false }
        resolved = true
        return true
    }

    func resolveAlert() {
        guard claimResolution() else { return }
        if case .alert(let fn) = kind { Self.runOnMain(fn) }
    }

    func resolveConfirm(_ value: Bool) {
        guard claimResolution() else { return }
        if case .confirm(let fn) = kind { Self.runOnMain { fn(value) } }
    }

    func resolvePrompt(_ value: String?) {
        guard claimResolution() else { return }
        if case .prompt(_, let fn) = kind { Self.runOnMain { fn(value) } }
    }

    /// Ensures WebKit's completion handler is ALWAYS invoked if the dialog is replaced or deallocated.
    func cancelIfUnresolved() {
        guard claimResolution() else { return }
        switch kind {
        case .alert(let fn): Self.runOnMain(fn)
        case .confirm(let fn): Self.runOnMain { fn(false) }
        case .prompt(_, let fn): Self.runOnMain { fn(nil) }
        }
    }

    private static func runOnMain(_ block: @escaping () -> Void) {
        if Thread.isMainThread {
            block()
        } else {
            DispatchQueue.main.async(execute: block)
        }
    }
}

/// Shared public WKWebView controller powering iPhone, iPad, and Apple Vision Pro.
/// - Holds a strong `WKWebView` instance so cold-launch `load()` and Home toggles never blank or drop loads.
/// - Runs all JS in `WKContentWorld.defaultClient` (isolated from untrusted webpage JavaScript).
/// - Uses native `WKWebView` KVO on `\.url` for SPA routing with normalized-key deduping (zero `replaceState` loops).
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
    @Published var loadErrorMessage: String? = nil
    @Published var failedURL: URL? = nil
    @Published var pendingJSDialog: WebJSDialog? = nil

    var onNavigationCommitted: ((String, String) -> Void)?
    var onRemoteRedirectCommitted: ((String) -> Void)?
    var onLocalScroll: ((Double) -> Void)?
    var onLocalPointer: ((Double, Double) -> Void)?
    var onLocalVideoEvent: ((Double, Bool, Double) -> Void)?
    var onVideoReady: (() -> Void)?
    var onToast: ((String) -> Void)?

    /// Strongly retained so cold-launch loads & Home toggles preserve DOM, video playback, and back/forward history.
    private(set) var webView: WKWebView?
    private var observations: [NSKeyValueObservation] = []
    /// Keyed to the exact `WKNavigation` created by a remote load so superseded/cancelled loads never clobber it.
    private weak var remoteNavigation: WKNavigation?
    private var lastCommittedPageKey: String? = nil
    private var recentOOMReloadUptimes: [TimeInterval] = []

    deinit {
        observations.removeAll()
        // `pendingJSDialog` is automatically finalized on release via `WebJSDialog.deinit`.
    }

    func clearPendingJSDialogIfMatches(_ dialog: WebJSDialog) {
        if pendingJSDialog?.id == dialog.id {
            pendingJSDialog = nil
        }
    }

    func makeWebView() -> WKWebView {
        if let existing = webView { return existing }

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        config.allowsAirPlayForMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.preferences.javaScriptCanOpenWindowsAutomatically = false

        let ucc = config.userContentController
        ucc.add(WeakCoBrowseScriptProxy(target: self), contentWorld: .defaultClient, name: "sideView")
        ucc.addUserScript(
            WKUserScript(
                source: CoBrowseScripts.script,
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: false,
                in: .defaultClient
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
            wv.observe(\.canGoBack, options: [.new]) { [weak self] _, change in
                guard let val = change.newValue else { return }
                Task { @MainActor in self?.canGoBack = val }
            },
            wv.observe(\.canGoForward, options: [.new]) { [weak self] _, change in
                guard let val = change.newValue else { return }
                Task { @MainActor in self?.canGoForward = val }
            },
            wv.observe(\.isLoading, options: [.new]) { [weak self] _, change in
                guard let val = change.newValue else { return }
                Task { @MainActor in self?.isLoading = val }
            },
            wv.observe(\.estimatedProgress, options: [.new]) { [weak self] _, change in
                guard let val = change.newValue else { return }
                Task { @MainActor in self?.progress = val }
            },
            wv.observe(\.title, options: [.new]) { [weak self] _, change in
                if let t = change.newValue ?? nil, !t.isEmpty {
                    Task { @MainActor in self?.currentTitle = t }
                }
            },
            wv.observe(\.url, options: [.new]) { [weak self] _, change in
                let newURL = change.newValue ?? nil
                Task { @MainActor in
                    self?.handleObservedURLChange(newURL)
                }
            }
        ]

        self.webView = wv
        return wv
    }

    func load(url: URL, isRemote: Bool = false) {
        guard SyncLogic.isSafeWebURL(url) else { return }
        if isCinemaZoomed {
            exitCinemaZoomSilently()
        }
        hasActiveVideo = false
        playbackRate = 1.0
        loadErrorMessage = nil
        failedURL = nil
        currentURLString = url.absoluteString
        let wv = makeWebView()
        let nav = wv.load(URLRequest(url: url))
        remoteNavigation = isRemote ? nav : nil
    }

    func retryFailedLoad() {
        if let target = failedURL {
            load(url: target, isRemote: false)
        } else if let str = currentURLString, let url = URL(string: str), SyncLogic.isSafeWebURL(url) {
            load(url: url, isRemote: false)
        } else {
            reload()
        }
    }

    /// Cleanly pauses media and releases WebKit delegate/script handlers when tearing down a window.
    func teardown() {
        pendingJSDialog?.cancelIfUnresolved()
        pendingJSDialog = nil
        observations.removeAll()
        if let wv = webView {
            wv.stopLoading()
            wv.configuration.userContentController.removeScriptMessageHandler(forName: "sideView", contentWorld: .defaultClient)
            wv.loadHTMLString("", baseURL: nil)
            wv.navigationDelegate = nil
            wv.uiDelegate = nil
        }
        webView = nil
        isCinemaZoomed = false
        hasActiveVideo = false
        loadErrorMessage = nil
        failedURL = nil
        lastCommittedPageKey = nil
    }

    func goBack() {
        if isCinemaZoomed { exitCinemaZoomSilently() }
        loadErrorMessage = nil
        remoteNavigation = nil
        webView?.goBack()
    }

    func goForward() {
        if isCinemaZoomed { exitCinemaZoomSilently() }
        loadErrorMessage = nil
        remoteNavigation = nil
        webView?.goForward()
    }

    func reload() {
        if isCinemaZoomed { exitCinemaZoomSilently() }
        loadErrorMessage = nil
        remoteNavigation = nil
        if let wv = webView, wv.url != nil {
            wv.reload()
        } else if let str = currentURLString, let url = URL(string: str), SyncLogic.isSafeWebURL(url) {
            load(url: url, isRemote: false)
        }
    }

    func setPlaybackRate(_ rate: Double) {
        guard rate.isFinite, rate > 0 else { return }
        let clamped = min(max(rate, 0.5), 3.0)
        playbackRate = clamped
        guard let wv = webView else { return }
        wv.callAsyncJavaScript(
            "return window.__sideView ? window.__sideView.setPlaybackRate(rate) : null;",
            arguments: ["rate": clamped],
            in: nil,
            in: .defaultClient
        ) { [weak self] result in
            guard case .success(let value) = result,
                  let dict = value as? [String: Any] else { return }
            let cur = (dict["current"] as? Double) ?? ((dict["current"] as? NSNumber)?.doubleValue ?? 0)
            let paused = (dict["paused"] as? Bool) ?? ((dict["paused"] as? NSNumber)?.boolValue ?? false)
            let applied = (dict["rate"] as? Double) ?? ((dict["rate"] as? NSNumber)?.doubleValue ?? clamped)
            Task { @MainActor in
                self?.playbackRate = applied
                self?.onLocalVideoEvent?(cur, paused, applied)
            }
        }
    }

    func toggleCinemaZoom() {
        guard let wv = webView else { return }
        if isCinemaZoomed {
            exitCinemaZoomSilently()
        } else {
            wv.callAsyncJavaScript(
                "return window.__sideView ? window.__sideView.enterCinemaZoom() : false;",
                arguments: [:],
                in: nil,
                in: .defaultClient
            ) { [weak self] result in
                let ok: Bool
                if case .success(let value) = result {
                    ok = (value as? Bool) ?? ((value as? NSNumber)?.boolValue ?? false)
                } else {
                    ok = false
                }
                Task { @MainActor in
                    self?.isCinemaZoomed = ok
                    if !ok {
                        self?.onToast?(L10n.tr(
                            "未检测到可放大视频，请先开始播放画面",
                            en: "No playing video detected yet — start playing first."
                        ))
                    }
                }
            }
        }
    }

    private func exitCinemaZoomSilently() {
        isCinemaZoomed = false
        webView?.callAsyncJavaScript(
            "if (window.__sideView) { window.__sideView.exitCinemaZoom(); }",
            arguments: [:],
            in: nil,
            in: .defaultClient,
            completionHandler: nil
        )
    }

    func applyRemoteScroll(_ ratioY: Double) {
        guard ratioY.isFinite else { return }
        let clamped = min(max(ratioY, 0), 1)
        webView?.callAsyncJavaScript(
            "if (window.__sideView) { window.__sideView.applyRemoteScroll(ratioY); }",
            arguments: ["ratioY": clamped],
            in: nil,
            in: .defaultClient,
            completionHandler: nil
        )
    }

    func showPartnerPointer(normX: Double, normY: Double) {
        guard normX.isFinite, normY.isFinite, normX >= 0, normY >= 0 else { return }
        let cx = min(max(normX, 0), 1)
        let cy = min(max(normY, 0), 1)
        webView?.callAsyncJavaScript(
            "if (window.__sideView) { window.__sideView.showPartnerPointer(nx, ny); }",
            arguments: ["nx": cx, "ny": cy],
            in: nil,
            in: .defaultClient,
            completionHandler: nil
        )
    }

    func applyRemoteVideo(
        targetSec: Double,
        isPaused: Bool,
        rate: Double,
        tolerance: Double,
        completion: ((Bool) -> Void)? = nil
    ) {
        let safeSec = (targetSec.isFinite && targetSec >= 0) ? min(targetSec, SyncLogic.maxVideoTimeSeconds) : 0
        let safeRate = (rate.isFinite && rate > 0) ? min(max(rate, 0.5), 3.0) : 1.0
        let safeTol = (tolerance.isFinite && tolerance > 0.4) ? tolerance : 1.8
        playbackRate = safeRate
        guard let wv = webView else {
            completion?(false)
            return
        }
        wv.callAsyncJavaScript(
            "return window.__sideView ? window.__sideView.applyRemoteVideo(targetSec, shouldPause, targetRate, toleranceSec) : null;",
            arguments: [
                "targetSec": safeSec,
                "shouldPause": isPaused,
                "targetRate": safeRate,
                "toleranceSec": safeTol
            ],
            in: nil,
            in: .defaultClient
        ) { result in
            let mutated: Bool
            if case .success(let val) = result, let dict = val as? [String: Any] {
                mutated = (dict["mutated"] as? Bool) ?? ((dict["mutated"] as? NSNumber)?.boolValue ?? false)
            } else {
                mutated = false
            }
            Task { @MainActor in
                completion?(mutated)
            }
        }
    }

    /// Returns `(scrollY, hasVideo, currentTime, isPaused, playbackRate)`.
    func fetchSnapshot(completion: @escaping (Double, Bool, Double, Bool, Double) -> Void) {
        guard let wv = webView else {
            completion(0, false, 0, false, playbackRate)
            return
        }
        wv.callAsyncJavaScript(
            "return window.__sideView ? window.__sideView.getSnapshot() : null;",
            arguments: [:],
            in: nil,
            in: .defaultClient
        ) { [weak self] result in
            Task { @MainActor in
                if case .success(let value) = result, let dict = value as? [String: Any] {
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

    // MARK: - SPA Route Observation (Native WebKit KVO on \.url)

    private func handleObservedURLChange(_ newURL: URL?) {
        guard let newURL, SyncLogic.isSafeWebURL(newURL) else { return }
        let urlStr = newURL.absoluteString
        currentURLString = urlStr

        // Full document navigations are committed in `didFinish`; handle in-place SPA history transitions here.
        guard !isLoading else { return }
        let newKey = SyncLogic.normalizePageKey(from: newURL)
        guard newKey != lastCommittedPageKey else { return }
        lastCommittedPageKey = newKey

        if isCinemaZoomed {
            exitCinemaZoomSilently()
        }
        hasActiveVideo = false
        playbackRate = 1.0

        if remoteNavigation != nil {
            onRemoteRedirectCommitted?(urlStr)
        } else {
            onNavigationCommitted?(urlStr, currentTitle)
        }
    }

    // MARK: - WKNavigationDelegate & WKUIDelegate

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        let scheme = url.scheme?.lowercased() ?? ""
        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true

        // Safe web schemes
        if scheme == "http" || scheme == "https" {
            if navigationAction.targetFrame == nil {
                // User-initiated target="_blank" link opens in-place inside Syncly
                if navigationAction.navigationType == .linkActivated {
                    remoteNavigation = nil
                    webView.load(navigationAction.request)
                }
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
            return
        }

        // Allow harmless internal subframe helpers (e.g. about:blank, blob:, data: inside embedded players)
        if !isMainFrame && (scheme == "about" || scheme == "blob" || scheme == "data") {
            decisionHandler(.allow)
            return
        }

        // Safely hand off user-tapped mailto:/tel: links to the OS without mutating browser state
        if isMainFrame && navigationAction.navigationType == .linkActivated && (scheme == "mailto" || scheme == "tel") {
            #if canImport(UIKit)
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
            #endif
            decisionHandler(.cancel)
            return
        }

        // Block javascript:, file:, data:, itms-apps:, and unknown schemes on main frame
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        loadErrorMessage = nil
        if isCinemaZoomed {
            exitCinemaZoomSilently()
        }
        hasActiveVideo = false
        playbackRate = 1.0
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        loadErrorMessage = nil
        failedURL = nil
        if let url = webView.url, SyncLogic.isSafeWebURL(url) {
            currentURLString = url.absoluteString
            if let nav = navigation, nav === remoteNavigation {
                onRemoteRedirectCommitted?(url.absoluteString)
            }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if isCinemaZoomed {
            exitCinemaZoomSilently()
        }
        loadErrorMessage = nil
        failedURL = nil
        let wasRemote = (navigation != nil && navigation === remoteNavigation)
        if wasRemote {
            remoteNavigation = nil
        }
        if let url = webView.url, SyncLogic.isSafeWebURL(url) {
            let urlStr = url.absoluteString
            currentURLString = urlStr
            lastCommittedPageKey = SyncLogic.normalizePageKey(from: url)
            if wasRemote {
                onRemoteRedirectCommitted?(urlStr)
            } else {
                onNavigationCommitted?(urlStr, webView.title ?? urlStr)
            }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if let nav = navigation, nav === remoteNavigation {
            remoteNavigation = nil
        }
        presentNavigationErrorIfNeeded(error, failedURL: webView.url)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if let nav = navigation, nav === remoteNavigation {
            remoteNavigation = nil
        }
        let failing = (error as NSError).userInfo[NSURLErrorFailingURLErrorKey] as? URL ?? webView.url
        presentNavigationErrorIfNeeded(error, failedURL: failing)
    }

    private func presentNavigationErrorIfNeeded(_ error: Error, failedURL url: URL?) {
        let nsErr = error as NSError
        // Ignore harmless navigation cancellations (user clicked another link / WebKit policy redirect).
        if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled { return }
        if nsErr.domain == "WebKitErrorDomain" && nsErr.code == 102 { return }
        failedURL = url
        loadErrorMessage = friendlyErrorMessage(for: nsErr)
    }

    private func friendlyErrorMessage(for error: NSError) -> String {
        if error.domain == NSURLErrorDomain {
            switch error.code {
            case NSURLErrorNotConnectedToInternet, NSURLErrorDataNotAllowed:
                return L10n.tr("网络连接已断开，请检查网络后重试", en: "You appear to be offline. Check your connection and retry.")
            case NSURLErrorTimedOut:
                return L10n.tr("网页加载超时，请点击重试", en: "This page took too long to respond. Tap Retry.")
            case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
                return L10n.tr("找不到该网站地址，请检查拼写是否正确", en: "Couldn't find this website. Please check the URL.")
            case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateUntrusted,
                 NSURLErrorServerCertificateHasUnknownRoot, NSURLErrorServerCertificateHasBadDate:
                return L10n.tr("无法建立安全连接，该网站证书可能无效", en: "Unable to establish a secure connection to this site.")
            default:
                break
            }
        }
        return L10n.tr("网页暂时无法打开，请稍后重试", en: "This webpage couldn't be loaded right now.")
    }

    /// Graceful OOM recovery: auto-reload on jetsam, capped at 2 retries per 15s (monotonic clock).
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        isCinemaZoomed = false
        hasActiveVideo = false
        remoteNavigation = nil
        let now = ProcessInfo.processInfo.systemUptime
        recentOOMReloadUptimes = recentOOMReloadUptimes.filter { (now - $0) < 15.0 }
        if recentOOMReloadUptimes.count < 2 {
            recentOOMReloadUptimes.append(now)
            onToast?(L10n.tr("页面内存已释放，正在自动恢复…", en: "Web page reloaded after memory recovery…"))
            webView.reload()
        } else {
            failedURL = webView.url
            loadErrorMessage = L10n.tr(
                "该页面占用内存过高，已停止自动重载",
                en: "This page used too much memory; auto-reload paused."
            )
        }
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if navigationAction.targetFrame == nil,
           navigationAction.navigationType == .linkActivated,
           let url = navigationAction.request.url,
           SyncLogic.isSafeWebURL(url) {
            remoteNavigation = nil
            webView.load(navigationAction.request)
        }
        return nil
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping () -> Void
    ) {
        pendingJSDialog?.cancelIfUnresolved()
        pendingJSDialog = WebJSDialog(message: message, kind: .alert(onDismiss: completionHandler))
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (Bool) -> Void
    ) {
        pendingJSDialog?.cancelIfUnresolved()
        pendingJSDialog = WebJSDialog(message: message, kind: .confirm(onResolve: completionHandler))
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (String?) -> Void
    ) {
        pendingJSDialog?.cancelIfUnresolved()
        pendingJSDialog = WebJSDialog(
            message: prompt,
            kind: .prompt(defaultText: defaultText ?? "", onResolve: completionHandler)
        )
    }

    // MARK: - WKScriptMessageHandler (Isolated .defaultClient world)

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any],
              let type = body["type"] as? String else { return }

        switch type {
        case "scroll":
            guard message.frameInfo.isMainFrame else { return }
            if let ratioY = (body["ratioY"] as? Double) ?? (body["ratioY"] as? NSNumber)?.doubleValue,
               ratioY.isFinite {
                onLocalScroll?(min(max(ratioY, 0), 1))
            }
        case "pointer":
            guard message.frameInfo.isMainFrame else { return }
            let nx = (body["nx"] as? Double) ?? ((body["nx"] as? NSNumber)?.doubleValue ?? -1)
            let ny = (body["ny"] as? Double) ?? ((body["ny"] as? NSNumber)?.doubleValue ?? -1)
            if nx.isFinite, ny.isFinite, nx >= 0, nx <= 1, ny >= 0, ny <= 1 {
                onLocalPointer?(nx, ny)
            }
        case "videoEvent":
            hasActiveVideo = true
            let rawCur = (body["current"] as? Double) ?? ((body["current"] as? NSNumber)?.doubleValue ?? 0)
            let cur = (rawCur.isFinite && rawCur >= 0) ? min(rawCur, SyncLogic.maxVideoTimeSeconds) : 0
            let paused = (body["paused"] as? Bool) ?? ((body["paused"] as? NSNumber)?.boolValue ?? false)
            let rawRate = (body["rate"] as? Double) ?? ((body["rate"] as? NSNumber)?.doubleValue ?? 1.0)
            let rate = (rawRate.isFinite && rawRate > 0) ? min(max(rawRate, 0.5), 3.0) : 1.0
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
