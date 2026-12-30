import SwiftUI
import UIKit

/// Main iPhone, iPad & iPhone Duo browser + Co-Watching UI
/// (adaptive Dark/Light, >=44pt hit targets, WCAG AAA gold-ink contrast, crease-safe wide layout,
/// persistent WKWebView across Home toggles, and race-free single-sheet orchestration).
struct SideViewBrowserView: View {
    private enum ActiveSheet: Identifiable {
        case address
        case coWatch
        case paywall
        #if canImport(GroupActivities)
        case sharePlay(SideViewGroupActivity)
        #endif

        var id: String {
            switch self {
            case .address: return "address"
            case .coWatch: return "coWatch"
            case .paywall: return "paywall"
            #if canImport(GroupActivities)
            case .sharePlay(let a): return "sharePlay-\(a.id)"
            #endif
            }
        }
    }

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @StateObject private var store = SideViewBrowserStore()
    @StateObject private var web = CoBrowseWebCoordinator()
    @StateObject private var session = CoWatchSessionManager()
    @StateObject private var entitlements = EntitlementStore()

    @State private var homeSearchText: String = ""
    @State private var addressDraft: String = ""
    @State private var activeSheet: ActiveSheet? = nil
    @State private var pendingSheetAfterDismiss: ActiveSheet? = nil
    @State private var jsPromptInput: String = ""
    @State private var didConfigureBindings: Bool = false
    @FocusState private var isAddressSheetFocused: Bool

    private let speeds: [Double] = [0.75, 1.0, 1.25, 1.5, 2.0]

    var body: some View {
        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                ZStack(alignment: .top) {
                    // Persistent WKWebView stays alive across Home toggles (preserves DOM, playback & history!)
                    CoBrowseWebViewRepresentable(coordinator: web)
                        .ignoresSafeArea(edges: web.isCinemaZoomed ? .all : [])
                        .opacity(store.isHomeVisible ? 0 : 1)
                        .allowsHitTesting(!store.isHomeVisible)
                        .accessibilityHidden(store.isHomeVisible)

                    if store.isHomeVisible {
                        homeStartView
                    } else {
                        if web.isLoading {
                            ProgressView(value: max(0.08, web.progress))
                                .tint(SideViewTheme.brandGold)
                                .accessibilityHidden(true)
                        }

                        if let errMsg = web.loadErrorMessage {
                            webErrorOverlay(message: errMsg)
                        }

                        if web.isCinemaZoomed {
                            cinemaZoomOverlay
                        } else if let rem = session.freeRoomRemainingSeconds, rem <= 300, !session.isRoomUnlimited {
                            HStack {
                                Spacer()
                                Button {
                                    presentSheet(.paywall)
                                } label: {
                                    Label(
                                        L10n.tr("剩余 \(SyncLogic.formatDuration(Double(rem)))", en: "\(SyncLogic.formatDuration(Double(rem))) left"),
                                        systemImage: "timer"
                                    )
                                    .font(.caption.weight(.bold).monospacedDigit())
                                    .foregroundStyle(SideViewTheme.onGoldInk)
                                    .padding(.horizontal, 14)
                                    .frame(minWidth: 44, minHeight: 44)
                                    .background(SideViewTheme.brandGold.opacity(0.96), in: Capsule())
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(L10n.tr(
                                    "免费房间剩余 \(SyncLogic.formatDuration(Double(rem)))",
                                    en: "Free room time remaining \(SyncLogic.formatDuration(Double(rem)))"
                                ))
                                .accessibilityHint(L10n.tr("轻点两次升级 Pro 无限时长", en: "Double-tap to upgrade to Pro"))
                                .padding(.trailing, 12)
                                .padding(.top, 8)
                            }
                        }
                    }
                }

                if !store.isHomeVisible && !web.isCinemaZoomed {
                    bottomControlBar
                }
            }

            if let toast = store.toastMessage {
                Text(toast)
                    .font(.subheadline.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(SideViewTheme.brandGold.opacity(0.6), lineWidth: 1))
                    .shadow(color: .black.opacity(0.25), radius: 10)
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
                    .allowsHitTesting(false)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(
            reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.32, dampingFraction: 0.85),
            value: store.toastMessage
        )
        .statusBarHidden(web.isCinemaZoomed && !store.isHomeVisible)
        .sheet(item: $activeSheet, onDismiss: {
            if let next = pendingSheetAfterDismiss {
                pendingSheetAfterDismiss = nil
                activeSheet = next
            }
        }) { sheet in
            switch sheet {
            case .address:
                addressEntrySheet
            case .coWatch:
                CoWatchHubSheet(
                    session: session,
                    entitlements: entitlements,
                    currentURL: web.currentURLString ?? store.activeURLString,
                    currentTitle: web.currentTitle
                ) {
                    presentSheet(.paywall)
                }
            case .paywall:
                ProPaywallSheet(entitlements: entitlements)
            #if canImport(GroupActivities)
            case .sharePlay(let activity):
                SharePlaySharingSheet(activity: activity)
            #endif
            }
        }
        .alert(
            L10n.tr("网页提示", en: "Webpage Notice"),
            isPresented: Binding(
                get: { web.pendingJSDialog != nil },
                set: { isPresented in
                    if !isPresented {
                        web.pendingJSDialog?.cancelIfUnresolved()
                        web.pendingJSDialog = nil
                    }
                }
            ),
            presenting: web.pendingJSDialog
        ) { dialog in
            switch dialog.kind {
            case .alert:
                Button(L10n.tr("好", en: "OK")) {
                    dialog.resolveAlert()
                    web.clearPendingJSDialogIfMatches(dialog)
                }
            case .confirm:
                Button(L10n.tr("取消", en: "Cancel"), role: .cancel) {
                    dialog.resolveConfirm(false)
                    web.clearPendingJSDialogIfMatches(dialog)
                }
                Button(L10n.tr("确定", en: "OK")) {
                    dialog.resolveConfirm(true)
                    web.clearPendingJSDialogIfMatches(dialog)
                }
            case .prompt:
                TextField("", text: $jsPromptInput)
                Button(L10n.tr("取消", en: "Cancel"), role: .cancel) {
                    dialog.resolvePrompt(nil)
                    web.clearPendingJSDialogIfMatches(dialog)
                }
                Button(L10n.tr("确定", en: "OK")) {
                    dialog.resolvePrompt(jsPromptInput)
                    web.clearPendingJSDialogIfMatches(dialog)
                }
            }
        } message: { dialog in
            Text(dialog.message)
        }
        .onChange(of: web.pendingJSDialog?.id) { _ in
            if case .prompt(let defaultText, _) = web.pendingJSDialog?.kind {
                jsPromptInput = defaultText
            }
        }
        .onChange(of: session.showPaywallForRoomLimit) { triggered in
            if triggered {
                session.showPaywallForRoomLimit = false
                presentSheet(.paywall)
            }
        }
        #if canImport(GroupActivities)
        .onChange(of: session.sharePlay.pendingSharingActivity?.id) { _ in
            if let activity = session.sharePlay.pendingSharingActivity {
                session.sharePlay.pendingSharingActivity = nil
                presentSheet(.sharePlay(activity))
            }
        }
        #endif
        .onChange(of: entitlements.isProUnlocked) { unlocked in
            if unlocked { session.handleProUnlocked() }
        }
        .onChange(of: store.isHomeVisible) { _ in updateIdleTimer() }
        .onChange(of: web.hasActiveVideo) { _ in updateIdleTimer() }
        .onChange(of: session.mode) { _ in updateIdleTimer() }
        .onChange(of: scenePhase) { phase in
            session.isAppActive = (phase == .active)
            updateIdleTimer()
            if phase == .active {
                session.roomTransport.reconnectIfNeeded()
            }
        }
        .onAppear {
            configureBindingsIfNeeded()
            session.isAppActive = (scenePhase == .active)
            updateIdleTimer()
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .task {
            configureBindingsIfNeeded()
            await session.startSharePlayListener()
        }
    }

    private func presentSheet(_ sheet: ActiveSheet) {
        if activeSheet != nil {
            pendingSheetAfterDismiss = sheet
            activeSheet = nil
        } else {
            activeSheet = sheet
        }
    }

    private func updateIdleTimer() {
        let shouldKeepAwake = scenePhase == .active
            && !store.isHomeVisible
            && (web.hasActiveVideo || session.isSyncActive)
        UIApplication.shared.isIdleTimerDisabled = shouldKeepAwake
    }

    // MARK: - Overlays

    private var cinemaZoomOverlay: some View {
        HStack(spacing: 10) {
            Spacer()
            if session.isSyncActive {
                Button {
                    session.requestImmediateAlignment()
                } label: {
                    Label(
                        L10n.tr("对齐", en: "Sync"),
                        systemImage: "arrow.triangle.2.circlepath"
                    )
                    .font(.caption.weight(.bold))
                    .foregroundStyle(SideViewTheme.onGoldInk)
                    .padding(.horizontal, 14)
                    .frame(height: 44)
                    .background(SideViewTheme.brandGold, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.tr("立即对齐对方进度", en: "Align to partner timestamp"))
            }
            Button {
                web.toggleCinemaZoom()
            } label: {
                Image(systemName: "arrow.down.right.and.arrow.up.left")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(Color.black.opacity(0.65), in: Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.25), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.tr("退出影院满屏", en: "Exit Cinema Zoom"))
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
    }

    private func webErrorOverlay(message: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 40))
                .foregroundStyle(SideViewTheme.accentAmberText)
                .accessibilityHidden(true)
            Text(message)
                .font(.headline)
                .multilineTextAlignment(.center)
            if let urlStr = web.failedURL?.absoluteString ?? web.currentURLString {
                Text(SyncLogic.cleanHostLabel(from: urlStr))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            HStack(spacing: 12) {
                Button {
                    web.retryFailedLoad()
                } label: {
                    Label(L10n.tr("重试", en: "Retry"), systemImage: "arrow.clockwise")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(SideViewTheme.onGoldInk)
                        .padding(.horizontal, 20)
                        .frame(minHeight: 44)
                        .background(SideViewTheme.brandGold, in: Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    store.isHomeVisible = true
                } label: {
                    Text(L10n.tr("返回主页", en: "Home"))
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 18)
                        .frame(minHeight: 44)
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
    }

    // MARK: - Bottom Control Bar (Responsive: 320pt iPad Split View, 375pt iPhone SE, and Crease-Safe Duo >=540pt)

    private var bottomControlBar: some View {
        GeometryReader { geo in
            let isCompact = geo.size.width < 390
            let isCreaseWide = geo.size.width >= 540

            if isCreaseWide {
                // Strictly centered 36pt crease dead-zone (x = width/2 +/- 18pt) with balanced left/right counterweight halves
                let halfWidth = max(120, (geo.size.width - 16 - 36) / 2)
                HStack(spacing: 0) {
                    HStack(spacing: 6) {
                        backButton
                        homeButton
                        addressPill(isCompact: false)
                    }
                    .frame(width: halfWidth, alignment: .leading)

                    Spacer().frame(width: 36)

                    HStack(spacing: 8) {
                        Spacer(minLength: 0)
                        moreAndSpeedMenu(includeReload: false)
                        coWatchPillButton(isCompact: false)
                    }
                    .frame(width: halfWidth, alignment: .trailing)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: isCompact ? 4 : 6) {
                    backButton
                    homeButton
                    addressPill(isCompact: isCompact)
                    moreAndSpeedMenu(includeReload: isCompact)
                    coWatchPillButton(isCompact: isCompact)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(height: 56)
        .background(.bar)
    }

    private var backButton: some View {
        Button { web.goBack() } label: {
            Image(systemName: "chevron.left")
                .foregroundStyle(web.canGoBack ? .primary : .tertiary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!web.canGoBack)
        .accessibilityLabel(L10n.tr("上一页", en: "Back"))
    }

    private var homeButton: some View {
        Button { store.isHomeVisible = true } label: {
            Image(systemName: "house.fill")
                .foregroundStyle(.primary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.tr("主页", en: "Home"))
    }

    private func addressPill(isCompact: Bool) -> some View {
        HStack(spacing: 4) {
            Button {
                addressDraft = web.currentURLString ?? ""
                presentSheet(.address)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(SideViewTheme.accentAmberText)
                    Text(displayHost)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 2)
                }
                .padding(.leading, 12)
                .padding(.trailing, isCompact ? 10 : 2)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.tr("地址栏：\(displayHost)", en: "Address bar: \(displayHost)"))

            if !isCompact {
                Button { web.reload() } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.tr("刷新网页", en: "Reload page"))
            }
        }
        .frame(minHeight: 44)
        .background(.quaternary, in: Capsule())
    }

    private func coWatchPillButton(isCompact: Bool) -> some View {
        Button {
            presentSheet(.coWatch)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: session.isSyncActive ? "shareplay" : "person.2.fill")
                    .font(.caption.weight(.bold))
                Text(syncBadgeText)
                    .font(.caption.weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(session.isSyncActive ? SideViewTheme.onGoldInk : .white)
            .padding(.horizontal, isCompact ? 10 : 12)
            .frame(minWidth: 44, minHeight: 44)
            .background(
                session.isSyncActive ? SideViewTheme.brandGold : SideViewTheme.syncPink,
                in: Capsule()
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.tr("开启或管理同帧同看", en: "Co-Watch session hub"))
        .accessibilityValue(syncAccessibilityStatus)
    }

    private func moreAndSpeedMenu(includeReload: Bool) -> some View {
        let isCurrentBookmarked = store.isBookmarked(web.currentURLString)
        let showRateBadge = web.hasActiveVideo || abs(web.playbackRate - 1.0) > 0.02

        return Menu {
            if includeReload {
                Button { web.reload() } label: {
                    Label(L10n.tr("刷新网页", en: "Reload Page"), systemImage: "arrow.clockwise")
                }
            }
            if web.canGoForward {
                Button { web.goForward() } label: {
                    Label(L10n.tr("前进下一页", en: "Forward"), systemImage: "chevron.right")
                }
            }
            if includeReload || web.canGoForward {
                Divider()
            }
            ForEach(speeds, id: \.self) { rate in
                Button {
                    if abs(rate - 1.0) > 0.02 && !entitlements.isProUnlocked {
                        presentSheet(.paywall)
                    } else {
                        web.setPlaybackRate(rate)
                        store.showToast(L10n.tr("已切换 \(formatRate(rate)) 倍速", en: "Playback speed \(formatRate(rate))"))
                    }
                } label: {
                    if abs(rate - 1.0) > 0.02 && !entitlements.isProUnlocked {
                        Label("\(formatRate(rate)) · Pro", systemImage: "crown.fill")
                    } else if abs(web.playbackRate - rate) < 0.02 {
                        Label(formatRate(rate), systemImage: "checkmark")
                    } else {
                        Text(formatRate(rate))
                    }
                }
            }
            Divider()
            Button {
                let targetURL = web.currentURLString ?? store.activeURLString ?? ""
                let res = store.toggleBookmark(title: web.currentTitle, urlString: targetURL, isPro: entitlements.isProUnlocked)
                if res == .limitReached {
                    presentSheet(.paywall)
                }
            } label: {
                Label(
                    isCurrentBookmarked ? L10n.tr("取消收藏", en: "Remove Bookmark") : L10n.tr("收藏当前页", en: "Bookmark Page"),
                    systemImage: isCurrentBookmarked ? "star.fill" : "star"
                )
            }
            Button {
                web.toggleCinemaZoom()
            } label: {
                Label(L10n.tr("影院满屏", en: "Cinema Zoom"), systemImage: "arrow.up.left.and.arrow.down.right")
            }
        } label: {
            Group {
                if showRateBadge {
                    Text(formatRate(web.playbackRate))
                        .font(.caption.weight(.bold).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                } else {
                    Image(systemName: "ellipsis")
                        .font(.subheadline.weight(.bold))
                }
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 8)
            .frame(minWidth: 44, minHeight: 44)
            .background(.quaternary, in: Capsule())
            .contentShape(Rectangle())
        }
        .accessibilityLabel(L10n.tr("更多操作与倍速", en: "More options and playback speed"))
    }

    private var syncBadgeText: String {
        switch session.mode {
        case .none: return L10n.tr("同看", en: "Sync")
        case .roomConnecting: return L10n.tr("连线", en: "…")
        case .roomFailed: return L10n.tr("重连", en: "Retry")
        case .sharePlay(let n): return L10n.tr("\(n)人", en: "\(n)")
        case .roomCode(_, let p): return L10n.tr("\(p)人", en: "\(p)")
        }
    }

    private var syncAccessibilityStatus: String {
        switch session.mode {
        case .none: return L10n.tr("未开启", en: "Inactive")
        case .roomConnecting(let code, _): return L10n.tr("正在连接房间 \(code)", en: "Connecting room \(code)")
        case .roomFailed: return L10n.tr("连接中断", en: "Connection interrupted")
        case .sharePlay(let n): return L10n.tr("SharePlay 同看中，\(n) 人", en: "SharePlay active, \(n) participants")
        case .roomCode(let code, let p): return L10n.tr("房间 \(code)，\(p) 人", en: "Room \(code), \(p) watching")
        }
    }

    private var displayHost: String {
        if let str = web.currentURLString {
            return SyncLogic.cleanHostLabel(from: str)
        }
        return web.currentTitle
    }

    // MARK: - Home Start Screen (Inline Search + Live Session Pill + Crease-Safe & AX-Safe Grid)

    private var homeStartView: some View {
        GeometryReader { geo in
            let isWide = geo.size.width >= 540 || horizontalSizeClass == .regular
            let isAX = dynamicTypeSize.isAccessibilitySize
            // 1 column at AX Dynamic Type; 2 columns with 36pt crease dead-zone on wide/Duo screens.
            let gridColumns: [GridItem] = isAX
                ? [GridItem(.flexible())]
                : (isWide
                    ? [GridItem(.flexible(), spacing: 36), GridItem(.flexible(), spacing: 36)]
                    : [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)])

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    homeHeader(isAX: isAX)

                    // Live session status banner on Home (so connecting / active / failed room code is always visible!)
                    if session.isRoomPanelVisible {
                        homeSessionBanner
                    }

                    // Inline Search / URL Field
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(SideViewTheme.accentAmberText)
                        TextField(
                            L10n.tr("输入任意网址或搜索内容…", en: "Enter URL or search…"),
                            text: $homeSearchText
                        )
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .submitLabel(.go)
                        .onSubmit {
                            let target = homeSearchText
                            homeSearchText = ""
                            openInput(target)
                        }
                        if !homeSearchText.isEmpty {
                            Button {
                                homeSearchText = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(L10n.tr("清空输入", en: "Clear"))
                        }
                    }
                    .padding(.horizontal, 16)
                    .frame(minHeight: 50)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))

                    // First-30s 2-step cue (auto-hides once user browses or starts a session)
                    if !store.hasActivePage && !session.isRoomPanelVisible {
                        HStack(spacing: 10) {
                            Image(systemName: "sparkles")
                                .foregroundStyle(SideViewTheme.accentAmberText)
                                .accessibilityHidden(true)
                            Text(L10n.tr(
                                "1. 打开任意网页或视频  →  2. 点「开启同看」实时对齐",
                                en: "1. Open any webpage or video  →  2. Tap Co-Watch to sync in real time"
                            ))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
                    }

                    if store.hasActivePage {
                        Button {
                            store.isHomeVisible = false
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "arrow.uturn.backward.circle.fill")
                                    .font(.title2)
                                    .foregroundStyle(SideViewTheme.accentAmberText)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(L10n.tr("继续浏览", en: "Continue Browsing"))
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(SideViewTheme.accentAmberText)
                                    Text(store.activeTitle)
                                        .font(.subheadline.weight(.semibold))
                                        .lineLimit(1)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .foregroundStyle(.secondary)
                            }
                            .padding(14)
                            .background(SideViewTheme.brandGold.opacity(0.14), in: RoundedRectangle(cornerRadius: 16))
                        }
                        .buttonStyle(.plain)
                    }

                    // Bookmarks Grid
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Label(L10n.tr("收藏", en: "Bookmarks"), systemImage: "star.fill")
                                .font(.headline)
                            if !entitlements.isProUnlocked {
                                Text("\(store.bookmarks.count)/\(SideViewBrowserStore.freeBookmarkCap)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if !entitlements.isProUnlocked {
                                Button {
                                    presentSheet(.paywall)
                                } label: {
                                    Label("Pro", systemImage: "crown.fill")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(SideViewTheme.onGoldInk)
                                        .padding(.horizontal, 14)
                                        .frame(minWidth: 44, minHeight: 44)
                                        .background(SideViewTheme.brandGold, in: Capsule())
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(L10n.tr("升级 Syncly Pro", en: "Upgrade to Syncly Pro"))
                            }
                        }

                        if store.bookmarks.isEmpty {
                            Text(L10n.tr(
                                "暂无收藏网站，浏览网页时点底栏「•••」即可一键收藏。",
                                en: "No bookmarks yet. Tap ••• while browsing to bookmark any site."
                            ))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                        } else {
                            LazyVGrid(columns: gridColumns, spacing: 12) {
                                ForEach(store.bookmarks) { bm in
                                    Button {
                                        openInput(bm.urlString)
                                    } label: {
                                        HStack(spacing: 10) {
                                            ZStack {
                                                RoundedRectangle(cornerRadius: 12)
                                                    .fill(Color(hex: bm.accentHex).gradient)
                                                    .frame(width: 40, height: 40)
                                                Image(systemName: bm.iconName)
                                                    .font(.callout.weight(.semibold))
                                                    .foregroundStyle(.white)
                                            }
                                            .accessibilityHidden(true)
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(bm.title)
                                                    .font(.subheadline.weight(.semibold))
                                                    .lineLimit(1)
                                                Text(SyncLogic.cleanHostLabel(from: bm.urlString))
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                            }
                                            Spacer(minLength: 0)
                                        }
                                        .padding(12)
                                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityAction(named: L10n.tr("删除收藏", en: "Delete Bookmark")) {
                                        store.removeBookmark(bm)
                                    }
                                    .contextMenu {
                                        Button(role: .destructive) {
                                            store.removeBookmark(bm)
                                        } label: {
                                            Label(L10n.tr("删除收藏", en: "Delete Bookmark"), systemImage: "trash")
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // Recent History
                    if !store.history.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Label(L10n.tr("最近浏览", en: "Recent"), systemImage: "clock")
                                    .font(.headline)
                                Spacer()
                                Button(L10n.tr("清空", en: "Clear"), role: .destructive) {
                                    store.clearHistory()
                                }
                                .font(.caption.weight(.semibold))
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                            }
                            ForEach(store.history.prefix(6)) { item in
                                Button {
                                    openInput(item.urlString)
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.title)
                                                .font(.subheadline.weight(.medium))
                                                .lineLimit(1)
                                            Text(SyncLogic.cleanHostLabel(from: item.urlString))
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    .padding(12)
                                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
                .padding(20)
            }
            .background(.background)
        }
    }

    @ViewBuilder
    private func homeHeader(isAX: Bool) -> some View {
        let titleBlock = VStack(alignment: .leading, spacing: 3) {
            Text(L10n.tr("Syncly 同帧", en: "Syncly"))
                .font(.title2.bold())
            Text(L10n.tr("一起逛网页 · 自动对齐视频时间与倍速", en: "Co-browse together · Auto-sync video playback"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        let coWatchButton = Button {
            presentSheet(.coWatch)
        } label: {
            Label(
                session.isSyncActive
                    ? L10n.tr("同看中", en: "Synced")
                    : L10n.tr("开启同看", en: "Co-Watch"),
                systemImage: session.isSyncActive ? "shareplay" : "person.2.fill"
            )
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .foregroundStyle(session.isSyncActive ? SideViewTheme.onGoldInk : .white)
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .background(
                session.isSyncActive ? SideViewTheme.brandGold : SideViewTheme.syncPink,
                in: Capsule()
            )
        }
        .buttonStyle(.plain)
        .accessibilityValue(syncAccessibilityStatus)

        if isAX {
            VStack(alignment: .leading, spacing: 12) {
                titleBlock
                coWatchButton
            }
        } else {
            HStack(alignment: .center, spacing: 12) {
                titleBlock
                Spacer()
                coWatchButton
            }
        }
    }

    private var homeSessionBanner: some View {
        Button {
            presentSheet(.coWatch)
        } label: {
            HStack(spacing: 10) {
                switch session.mode {
                case .roomConnecting(let code, _):
                    ProgressView().controlSize(.small)
                    Text(L10n.tr(
                        "正在连接房间 \(SyncLogic.formatRoomCodeDisplay(code))…",
                        en: "Connecting room \(SyncLogic.formatRoomCodeDisplay(code))…"
                    ))
                    .font(.subheadline.weight(.medium))
                case .roomCode(let code, let peers):
                    Image(systemName: "person.2.fill")
                        .foregroundStyle(SideViewTheme.accentAmberText)
                    Text(
                        peers >= 2
                            ? L10n.tr("房间 \(SyncLogic.formatRoomCodeDisplay(code)) · \(peers) 人同看中", en: "Room \(SyncLogic.formatRoomCodeDisplay(code)) · \(peers) watching")
                            : L10n.tr("房间 \(SyncLogic.formatRoomCodeDisplay(code)) · 等待对方加入", en: "Room \(SyncLogic.formatRoomCodeDisplay(code)) · Waiting for partner")
                    )
                    .font(.subheadline.weight(.semibold))
                case .sharePlay(let n):
                    Image(systemName: "shareplay")
                        .foregroundStyle(SideViewTheme.accentEmeraldText)
                    Text(L10n.tr("FaceTime SharePlay 同看中（\(n) 人）", en: "FaceTime SharePlay Active (\(n))"))
                        .font(.subheadline.weight(.semibold))
                case .roomFailed(let code, _):
                    Image(systemName: "wifi.exclamationmark")
                        .foregroundStyle(SideViewTheme.accentAmberText)
                    Text(L10n.tr(
                        "房间 \(code.map(SyncLogic.formatRoomCodeDisplay) ?? "") 连接中断 · 点此重试",
                        en: "Room \(code.map(SyncLogic.formatRoomCodeDisplay) ?? "") disconnected · Tap to retry"
                    ))
                    .font(.subheadline.weight(.medium))
                case .none:
                    EmptyView()
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(14)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
    }

    private var addressEntrySheet: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(SideViewTheme.accentAmberText)
                        TextField(L10n.tr("输入网址或关键词", en: "Enter URL or search"), text: $addressDraft)
                            .focused($isAddressSheetFocused)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .submitLabel(.go)
                            .onSubmit {
                                activeSheet = nil
                                openInput(addressDraft)
                            }
                        if !addressDraft.isEmpty {
                            Button { addressDraft = "" } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(L10n.tr("清空网址", en: "Clear URL"))
                        }
                    }
                }

                if !store.bookmarks.isEmpty {
                    Section(L10n.tr("快速打开收藏", en: "Bookmarks")) {
                        ForEach(store.bookmarks.prefix(6)) { bm in
                            Button {
                                activeSheet = nil
                                openInput(bm.urlString)
                            } label: {
                                HStack {
                                    Image(systemName: bm.iconName)
                                        .foregroundStyle(Color(hex: bm.accentHex))
                                        .frame(width: 24)
                                    Text(bm.title).foregroundStyle(.primary)
                                    Spacer()
                                    Text(SyncLogic.cleanHostLabel(from: bm.urlString))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                }

                if !store.history.isEmpty {
                    Section(L10n.tr("最近浏览", en: "Recent")) {
                        ForEach(store.history.prefix(4)) { item in
                            Button {
                                activeSheet = nil
                                openInput(item.urlString)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title).foregroundStyle(.primary).lineLimit(1)
                                    Text(SyncLogic.cleanHostLabel(from: item.urlString))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(L10n.tr("打开网页", en: "Open Webpage"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("取消", en: "Cancel")) { activeSheet = nil }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.tr("前往", en: "Go")) {
                        activeSheet = nil
                        openInput(addressDraft)
                    }
                    .disabled(addressDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    isAddressSheetFocused = true
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: - Wiring

    private func openInput(_ raw: String, isRemote: Bool = false) {
        guard let url = SyncLogic.normalizeUserInputToURL(raw) else { return }
        store.activeURLString = url.absoluteString
        store.activeTitle = SyncLogic.cleanHostLabel(from: url.absoluteString)
        store.isHomeVisible = false
        web.load(url: url, isRemote: isRemote)
    }

    private func configureBindingsIfNeeded() {
        guard !didConfigureBindings else { return }
        didConfigureBindings = true

        session.isProUnlockedProvider = { [weak entitlements] in
            entitlements?.isProUnlocked ?? false
        }
        session.onCurrentURLProvider = { [weak web, weak store] in
            web?.currentURLString ?? store?.activeURLString
        }
        session.onToast = { [weak store] msg in store?.showToast(msg) }
        web.onToast = { [weak store] msg in store?.showToast(msg) }

        web.onNavigationCommitted = { [weak store, weak session] urlStr, title in
            store?.activeURLString = urlStr
            store?.activeTitle = title
            store?.recordHistory(title: title, urlString: urlStr)
            session?.broadcastNavigation(urlString: urlStr, title: title)
        }
        web.onRemoteRedirectCommitted = { [weak store, weak session] finalURL in
            store?.activeURLString = finalURL
            session?.updatePendingNavigateTargetForRedirect(finalURL)
        }
        web.onLocalScroll = { [weak web, weak session] ratioY in
            if let urlStr = web?.currentURLString {
                session?.broadcastScroll(urlString: urlStr, ratioY: ratioY)
            }
        }
        web.onLocalPointer = { [weak web, weak session] nx, ny in
            if let urlStr = web?.currentURLString {
                session?.broadcastPointer(urlString: urlStr, normX: nx, normY: ny)
            }
        }
        web.onLocalVideoEvent = { [weak web, weak store, weak session] cur, paused, rate in
            if let urlStr = web?.currentURLString ?? store?.activeURLString {
                session?.broadcastVideoState(
                    urlString: urlStr,
                    title: web?.currentTitle ?? "Syncly",
                    currentTime: cur,
                    isPaused: paused,
                    rate: rate
                )
            }
        }
        web.onVideoReady = { [weak web, weak session] in
            session?.applyPendingPostNavigateSyncIfNeeded(loadedURLString: web?.currentURLString)
        }

        session.onRemoteNavigate = { [weak web, weak store] url, title in
            guard let store = store, let web = web else { return }
            let cur = web.currentURLString ?? store.activeURLString
            if SyncLogic.shouldNavigate(currentURLString: cur, incomingURLString: url.absoluteString) {
                let label = title.isEmpty ? SyncLogic.cleanHostLabel(from: url.absoluteString) : title
                store.showToast(L10n.tr("对方打开了：\(label)", en: "Partner opened: \(label)"))
                store.activeURLString = url.absoluteString
                store.activeTitle = SyncLogic.cleanHostLabel(from: url.absoluteString)
                store.isHomeVisible = false
                web.load(url: url, isRemote: true)
            } else if store.isHomeVisible {
                store.isHomeVisible = false
            }
        }
        session.onRemoteScroll = { [weak web] ratioY in
            web?.applyRemoteScroll(ratioY)
        }
        session.onRemotePointer = { [weak web] nx, ny in
            web?.showPartnerPointer(normX: nx, normY: ny)
        }
        session.onRemoteVideoSync = { [weak web] sec, paused, rate, tol, didMutate in
            guard let web = web else {
                didMutate(false)
                return
            }
            web.applyRemoteVideo(targetSec: sec, isPaused: paused, rate: rate, tolerance: tol, completion: didMutate)
        }
        session.onProvideSnapshot = { [weak web, weak store] reply in
            let urlStr = web?.currentURLString ?? store?.activeURLString
            let title = web?.currentTitle ?? "Syncly"
            guard let web = web else {
                reply(urlStr, title, 0, false, 0, false, 1.0)
                return
            }
            web.fetchSnapshot { scrollY, hasVideo, cur, paused, rate in
                reply(urlStr, title, scrollY, hasVideo, cur, paused, rate)
            }
        }
    }

    private func formatRate(_ rate: Double) -> String {
        let rounded = (rate * 100).rounded() / 100
        if abs(rounded * 10 - (rounded * 10).rounded()) < 0.01 {
            return String(format: "%.1fx", rounded)
        }
        return String(format: "%.2fx", rounded)
    }
}
