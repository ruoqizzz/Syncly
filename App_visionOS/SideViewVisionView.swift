import SwiftUI

/// Native Apple Vision Pro spatial co-browsing & watch-together browser
/// wrapped in `NavigationStack` with `.sideBySide` FaceTime SharePlay spatial cinema,
/// 6-digit private room sync, `.hoverEffect()` eye-tracking polish, persistent WKWebView,
/// and race-free single-sheet orchestration.
struct SideViewVisionView: View {
    private enum ActiveSheet: Identifiable {
        case coWatch
        case paywall
        #if canImport(GroupActivities)
        case sharePlay(SideViewGroupActivity)
        #endif

        var id: String {
            switch self {
            case .coWatch: return "coWatch"
            case .paywall: return "paywall"
            #if canImport(GroupActivities)
            case .sharePlay(let a): return "sharePlay-\(a.id)"
            #endif
            }
        }
    }

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @StateObject private var store = SideViewBrowserStore()
    @StateObject private var web = CoBrowseWebCoordinator()
    @StateObject private var session = CoWatchSessionManager()
    @StateObject private var entitlements = EntitlementStore()

    @State private var addressText: String = ""
    @State private var activeSheet: ActiveSheet? = nil
    @State private var pendingSheetAfterDismiss: ActiveSheet? = nil
    @State private var jsPromptInput: String = ""
    @State private var didConfigureBindings: Bool = false

    private let speeds: [Double] = [0.75, 1.0, 1.25, 1.5, 2.0]

    var body: some View {
        NavigationStack {
            ZStack(alignment: .top) {
                // Persistent WKWebView stays alive across Home toggles (preserves DOM, playback & history!)
                CoBrowseWebViewRepresentable(coordinator: web)
                    .ignoresSafeArea(edges: web.isCinemaZoomed ? .all : .bottom)
                    .opacity(store.isHomeVisible ? 0 : 1)
                    .allowsHitTesting(!store.isHomeVisible)
                    .accessibilityHidden(store.isHomeVisible)

                if store.isHomeVisible {
                    visionHome
                } else {
                    if web.isLoading {
                        ProgressView(value: max(0.08, web.progress))
                            .tint(SideViewTheme.brandGold)
                            .padding(.horizontal, 24)
                            .padding(.top, 4)
                            .accessibilityHidden(true)
                    }

                    if let errMsg = web.loadErrorMessage {
                        visionErrorOverlay(message: errMsg)
                    }

                    if web.isCinemaZoomed {
                        HStack(spacing: 12) {
                            Spacer()
                            if session.isSyncActive {
                                Button {
                                    session.requestImmediateAlignment()
                                } label: {
                                    Label(
                                        L10n.tr("对齐对方", en: "Align Now"),
                                        systemImage: "arrow.triangle.2.circlepath"
                                    )
                                    .foregroundStyle(SideViewTheme.onGoldInk)
                                    .padding(.horizontal, 16)
                                    .frame(minHeight: 44)
                                    .background(SideViewTheme.brandGold, in: Capsule())
                                    .contentShape(.hoverEffect, Capsule())
                                    .hoverEffect()
                                }
                                .buttonStyle(.plain)
                            }
                            Button {
                                web.toggleCinemaZoom()
                            } label: {
                                Label(
                                    L10n.tr("退出影院满屏", en: "Exit Cinema Zoom"),
                                    systemImage: "arrow.down.right.and.arrow.up.left"
                                )
                            }
                            .buttonStyle(.bordered)
                        }
                        .padding(20)
                    } else if let rem = session.freeRoomRemainingSeconds, rem <= 300, !session.isRoomUnlimited {
                        let remText = SyncLogic.formatDuration(Double(rem))
                        HStack {
                            Spacer()
                            Button {
                                presentSheet(.paywall)
                            } label: {
                                Label(
                                    L10n.tr("剩余 \(remText)", en: "\(remText) left"),
                                    systemImage: "timer"
                                )
                                .font(.subheadline.weight(.bold).monospacedDigit())
                                .foregroundStyle(SideViewTheme.onGoldInk)
                                .padding(.horizontal, 16)
                                .frame(minHeight: 44)
                                .background(SideViewTheme.brandGold, in: Capsule())
                                .contentShape(.hoverEffect, Capsule())
                                .hoverEffect()
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(L10n.tr("免费房间剩余 \(remText)", en: "Free room time remaining \(remText)"))
                            .accessibilityHint(L10n.tr("轻点升级 Pro 无限时长", en: "Tap to upgrade to Pro"))
                            .padding(18)
                        }
                    }
                }

                // Toast ALWAYS renders above Cinema Zoom & overlays, with hit-testing disabled
                if let toast = store.toastMessage {
                    Text(toast)
                        .font(.headline)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(Capsule().strokeBorder(SideViewTheme.brandGold.opacity(0.6), lineWidth: 1))
                        .padding(.top, 18)
                        .allowsHitTesting(false)
                        .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(
                reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.32, dampingFraction: 0.85),
                value: store.toastMessage
            )
            .toolbar {
                if !web.isCinemaZoomed {
                    ToolbarItemGroup(placement: .topBarLeading) {
                        Button {
                            if store.isHomeVisible {
                                if store.hasActivePage { store.isHomeVisible = false }
                            } else {
                                store.isHomeVisible = true
                            }
                        } label: {
                            Image(systemName: store.isHomeVisible ? "play.rectangle" : "house.fill")
                        }
                        .disabled(store.isHomeVisible && !store.hasActivePage)
                        .accessibilityLabel(store.isHomeVisible ? L10n.tr("返回网页", en: "Return to Webpage") : L10n.tr("主页", en: "Home"))

                        Button { web.goBack() } label: { Image(systemName: "chevron.left") }
                            .disabled(store.isHomeVisible || !web.canGoBack)
                            .accessibilityLabel(L10n.tr("上一页", en: "Back"))

                        Button { web.goForward() } label: { Image(systemName: "chevron.right") }
                            .disabled(store.isHomeVisible || !web.canGoForward)
                            .accessibilityLabel(L10n.tr("下一页", en: "Forward"))

                        Button { web.reload() } label: { Image(systemName: "arrow.clockwise") }
                            .disabled(store.isHomeVisible)
                            .accessibilityLabel(L10n.tr("刷新网页", en: "Reload"))
                    }

                    ToolbarItem(placement: .principal) {
                        HStack(spacing: 10) {
                            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                            TextField(
                                L10n.tr("输入网址或搜索内容…", en: "Enter URL or search…"),
                                text: $addressText
                            )
                            .textFieldStyle(.plain)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .submitLabel(.go)
                            .onSubmit { openInput(addressText) }

                            if !addressText.isEmpty {
                                Button {
                                    addressText = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(.secondary)
                                        .frame(minWidth: 44, minHeight: 44)
                                        .contentShape(.hoverEffect, Circle())
                                        .hoverEffect()
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(L10n.tr("清空网址", en: "Clear URL"))
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .frame(minWidth: 340, maxWidth: 520)
                        .background(.regularMaterial, in: Capsule())
                    }

                    ToolbarItemGroup(placement: .topBarTrailing) {
                        let isBookmarked = store.isBookmarked(web.currentURLString)
                        Menu {
                            ForEach(speeds, id: \.self) { rate in
                                Button {
                                    if abs(rate - 1.0) > 0.02 && !entitlements.isProUnlocked {
                                        presentSheet(.paywall)
                                    } else {
                                        web.setPlaybackRate(rate)
                                        store.showToast(L10n.tr("已切换 \(formatRate(rate)) 倍速", en: "Speed \(formatRate(rate))"))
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
                                    isBookmarked ? L10n.tr("取消收藏", en: "Remove Bookmark") : L10n.tr("收藏当前页", en: "Bookmark Page"),
                                    systemImage: isBookmarked ? "star.fill" : "star"
                                )
                            }
                        } label: {
                            Text(formatRate(web.playbackRate))
                                .font(.subheadline.weight(.bold).monospacedDigit())
                        }
                        .disabled(store.isHomeVisible)
                        .accessibilityLabel(L10n.tr("播放倍速与收藏", en: "Playback speed and bookmarks"))

                        Button { web.toggleCinemaZoom() } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                        }
                        .disabled(store.isHomeVisible)
                        .accessibilityLabel(L10n.tr("影院满屏", en: "Cinema Zoom"))

                        Button {
                            presentSheet(.coWatch)
                        } label: {
                            Label(
                                session.isSyncActive
                                    ? L10n.tr("同看中", en: "Synced")
                                    : L10n.tr("同帧同看", en: "Co-Watch"),
                                systemImage: session.isSyncActive ? "shareplay" : "person.2.fill"
                            )
                            .foregroundStyle(session.isSyncActive ? SideViewTheme.onGoldInk : .white)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(session.isSyncActive ? SideViewTheme.brandGold : SideViewTheme.syncPink)
                    }
                }
            }
        }
        .sheet(item: $activeSheet, onDismiss: {
            if let next = pendingSheetAfterDismiss {
                pendingSheetAfterDismiss = nil
                activeSheet = next
            }
        }) { sheet in
            switch sheet {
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
        .onChange(of: web.pendingJSDialog?.id) { _, _ in
            if case .prompt(let defaultText, _) = web.pendingJSDialog?.kind {
                jsPromptInput = defaultText
            }
        }
        .onChange(of: web.currentURLString) { _, next in
            if !store.isHomeVisible, let next {
                addressText = next
            }
        }
        .onChange(of: store.isHomeVisible) { _, isHome in
            if isHome {
                addressText = ""
            } else if let cur = web.currentURLString ?? store.activeURLString {
                addressText = cur
            }
        }
        .onChange(of: session.showPaywallForRoomLimit) { _, triggered in
            if triggered {
                session.showPaywallForRoomLimit = false
                presentSheet(.paywall)
            }
        }
        #if canImport(GroupActivities)
        .onChange(of: session.sharePlay.pendingSharingActivity?.id) { _, _ in
            if let activity = session.sharePlay.pendingSharingActivity {
                session.sharePlay.pendingSharingActivity = nil
                presentSheet(.sharePlay(activity))
            }
        }
        #endif
        .onChange(of: entitlements.isProUnlocked) { _, unlocked in
            if unlocked { session.handleProUnlocked() }
        }
        .onChange(of: scenePhase) { _, phase in
            session.isAppActive = (phase == .active)
            if phase == .active {
                session.roomTransport.reconnectIfNeeded()
            }
        }
        .onAppear {
            configureBindingsIfNeeded()
            session.isAppActive = (scenePhase == .active)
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

    private func visionErrorOverlay(message: String) -> some View {
        VStack(spacing: 18) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 46))
                .foregroundStyle(SideViewTheme.accentAmberText)
                .accessibilityHidden(true)
            Text(message)
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
            HStack(spacing: 14) {
                Button {
                    web.retryFailedLoad()
                } label: {
                    Label(L10n.tr("重试", en: "Retry"), systemImage: "arrow.clockwise")
                        .foregroundStyle(SideViewTheme.onGoldInk)
                        .padding(.horizontal, 22)
                        .frame(minHeight: 44)
                        .background(SideViewTheme.brandGold, in: Capsule())
                        .contentShape(.hoverEffect, Capsule())
                        .hoverEffect()
                }
                .buttonStyle(.plain)

                Button {
                    store.isHomeVisible = true
                } label: {
                    Text(L10n.tr("返回主页", en: "Home"))
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(36)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial)
    }

    private var visionHome: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.tr("Syncly 同帧", en: "Syncly"))
                            .font(.largeTitle.bold())
                        Text(L10n.tr(
                            "FaceTime 空间并排影院 · 6 位私密房间实时同步",
                            en: "FaceTime Side-by-Side Spatial Cinema · 6-Digit Private Room Sync"
                        ))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !entitlements.isProUnlocked {
                        Button { presentSheet(.paywall) } label: {
                            Label("Pro", systemImage: "crown.fill")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(SideViewTheme.onGoldInk)
                                .padding(.horizontal, 18)
                                .frame(minHeight: 44)
                                .background(SideViewTheme.brandGold, in: Capsule())
                                .contentShape(.hoverEffect, Capsule())
                                .hoverEffect()
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.tr("升级 Syncly Pro", en: "Upgrade to Syncly Pro"))
                    }
                }

                if store.hasActivePage {
                    Button {
                        store.isHomeVisible = false
                    } label: {
                        HStack(spacing: 14) {
                            Image(systemName: "arrow.uturn.backward.circle.fill")
                                .font(.title2)
                                .foregroundStyle(SideViewTheme.accentAmberText)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L10n.tr("继续浏览", en: "Continue Browsing"))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(SideViewTheme.accentAmberText)
                                Text(store.activeTitle)
                                    .font(.headline)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(.secondary)
                        }
                        .padding(18)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
                        .contentShape(.hoverEffect, RoundedRectangle(cornerRadius: 18))
                        .hoverEffect()
                    }
                    .buttonStyle(.plain)
                }

                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 8) {
                        Label(L10n.tr("收藏", en: "Bookmarks"), systemImage: "star.fill")
                            .font(.title3.bold())
                        if !entitlements.isProUnlocked {
                            Text("\(store.bookmarks.count)/\(SideViewBrowserStore.freeBookmarkCap)")
                                .font(.callout.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }

                    if store.bookmarks.isEmpty {
                        Text(L10n.tr(
                            "暂无收藏网站，浏览网页时在右上角倍速菜单中即可一键收藏。",
                            en: "No bookmarks yet. Bookmark any webpage from the top-right toolbar menu."
                        ))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(18)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 18)], spacing: 18) {
                            ForEach(store.bookmarks) { bm in
                                Button { openInput(bm.urlString) } label: {
                                    HStack(spacing: 14) {
                                        ZStack {
                                            RoundedRectangle(cornerRadius: 14)
                                                .fill(Color(hex: bm.accentHex).gradient)
                                                .frame(width: 50, height: 50)
                                            Image(systemName: bm.iconName)
                                                .font(.title3)
                                                .foregroundStyle(.white)
                                        }
                                        .accessibilityHidden(true)
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(bm.title).font(.headline).lineLimit(1)
                                            Text(SyncLogic.cleanHostLabel(from: bm.urlString))
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                    }
                                    .padding(16)
                                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
                                    .contentShape(.hoverEffect, RoundedRectangle(cornerRadius: 18))
                                    .hoverEffect()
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

                if !store.history.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Label(L10n.tr("最近浏览", en: "Recent"), systemImage: "clock")
                                .font(.title3.bold())
                            Spacer()
                            Button(L10n.tr("清空", en: "Clear"), role: .destructive) {
                                store.clearHistory()
                            }
                        }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 14)], spacing: 14) {
                            ForEach(store.history.prefix(6)) { item in
                                Button { openInput(item.urlString) } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.title).font(.subheadline.weight(.medium)).lineLimit(1)
                                            Text(SyncLogic.cleanHostLabel(from: item.urlString))
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                                    }
                                    .padding(14)
                                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                                    .contentShape(.hoverEffect, RoundedRectangle(cornerRadius: 14))
                                    .hoverEffect()
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .padding(36)
        }
    }

    private func openInput(_ raw: String, isRemote: Bool = false) {
        guard let url = SyncLogic.normalizeUserInputToURL(raw) else { return }
        addressText = url.absoluteString
        store.activeURLString = url.absoluteString
        store.activeTitle = SyncLogic.cleanHostLabel(from: url.absoluteString)
        store.isHomeVisible = false
        web.load(url: url, isRemote: isRemote)
    }

    private func configureBindingsIfNeeded() {
        guard !didConfigureBindings else { return }
        didConfigureBindings = true

        session.isProUnlockedProvider = { [weak entitlements] in entitlements?.isProUnlocked ?? false }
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
            if let urlStr = web?.currentURLString { session?.broadcastScroll(urlString: urlStr, ratioY: ratioY) }
        }
        web.onLocalPointer = { [weak web, weak session] nx, ny in
            if let urlStr = web?.currentURLString { session?.broadcastPointer(urlString: urlStr, normX: nx, normY: ny) }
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
        session.onRemoteScroll = { [weak web] ratioY in web?.applyRemoteScroll(ratioY) }
        session.onRemotePointer = { [weak web] nx, ny in web?.showPartnerPointer(normX: nx, normY: ny) }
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
