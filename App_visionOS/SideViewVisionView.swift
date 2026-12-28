import SwiftUI

/// Native Apple Vision Pro spatial co-browsing & watch-together browser
/// wrapped in `NavigationStack` so the spatial window toolbar always renders reliably,
/// with `.sideBySide` FaceTime SharePlay spatial cinema + 6-digit private room code sync.
struct SideViewVisionView: View {
    @Environment(\.scenePhase) private var scenePhase

    @StateObject private var store = SideViewBrowserStore()
    @StateObject private var web = CoBrowseWebCoordinator()
    @StateObject private var session = CoWatchSessionManager()
    @StateObject private var entitlements = EntitlementStore()

    @State private var addressText: String = ""
    @State private var showCoWatchSheet: Bool = false
    @State private var showPaywall: Bool = false

    private let speeds: [Double] = [0.75, 1.0, 1.25, 1.5, 2.0]

    var body: some View {
        NavigationStack {
            ZStack(alignment: .top) {
                if store.isHomeVisible {
                    visionHome
                } else {
                    CoBrowseWebViewRepresentable(coordinator: web)
                        .ignoresSafeArea(edges: web.isCinemaZoomed ? .all : .bottom)
                }

                if !store.isHomeVisible && web.isLoading {
                    ProgressView(value: max(0.08, web.progress))
                        .tint(SideViewTheme.brandGold)
                        .padding(.horizontal, 24)
                        .padding(.top, 4)
                }

                if let toast = store.toastMessage {
                    Text(toast)
                        .font(.headline)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.top, 18)
                }

                if web.isCinemaZoomed && !store.isHomeVisible {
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
                } else if !store.isHomeVisible, let rem = session.freeRoomRemainingSeconds, rem <= 300, !session.isRoomUnlimited {
                    HStack {
                        Spacer()
                        Button {
                            showPaywall = true
                        } label: {
                            Label(
                                L10n.tr("剩余 \(SyncLogic.formatDuration(Double(rem)))", en: "\(SyncLogic.formatDuration(Double(rem))) left"),
                                systemImage: "timer"
                            )
                            .font(.subheadline.weight(.bold).monospacedDigit())
                            .foregroundStyle(SideViewTheme.onGoldInk)
                            .padding(.horizontal, 16)
                            .frame(minHeight: 44)
                            .background(SideViewTheme.brandGold, in: Capsule())
                            .hoverEffect()
                        }
                        .buttonStyle(.plain)
                        .padding(18)
                    }
                }
            }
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
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .frame(minWidth: 340, maxWidth: 520)
                        .background(.regularMaterial, in: Capsule())
                    }

                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Menu {
                            ForEach(speeds, id: \.self) { rate in
                                Button {
                                    if abs(rate - 1.0) > 0.02 && !entitlements.isProUnlocked {
                                        showPaywall = true
                                    } else {
                                        web.setPlaybackRate(rate)
                                        store.showToast(L10n.tr("已切换 \(formatRate(rate)) 倍速", en: "Speed \(formatRate(rate))"))
                                    }
                                } label: {
                                    HStack {
                                        Text(formatRate(rate))
                                        if abs(rate - 1.0) > 0.02 && !entitlements.isProUnlocked {
                                            Image(systemName: "crown.fill")
                                        } else if abs(web.playbackRate - rate) < 0.02 {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                            Divider()
                            Button {
                                if !store.addBookmark(title: web.currentTitle, urlString: web.currentURLString ?? "", isPro: entitlements.isProUnlocked) {
                                    showPaywall = true
                                }
                            } label: {
                                Label(L10n.tr("收藏当前页", en: "Bookmark Page"), systemImage: "star")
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
                            showCoWatchSheet = true
                        } label: {
                            Label(
                                session.isSyncActive
                                    ? L10n.tr("同看中", en: "Synced")
                                    : L10n.tr("同帧同看", en: "Co-Watch"),
                                systemImage: session.isSyncActive ? "shareplay" : "person.2.fill"
                            )
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(session.isSyncActive ? Color(hex: "#047857") : SideViewTheme.syncPink)
                    }
                }
            }
        }
        .sheet(isPresented: $showCoWatchSheet) {
            CoWatchHubSheet(
                session: session,
                entitlements: entitlements,
                currentURL: web.currentURLString ?? store.activeURLString,
                currentTitle: web.currentTitle
            ) {
                showPaywall = true
            }
        }
        .sheet(isPresented: $showPaywall) {
            ProPaywallSheet(entitlements: entitlements)
        }
        .onChange(of: web.currentURLString) { _, next in
            if let next { addressText = next }
        }
        .onChange(of: session.showPaywallForRoomLimit) { _, triggered in
            if triggered {
                session.showPaywallForRoomLimit = false
                showPaywall = true
            }
        }
        .onChange(of: entitlements.isProUnlocked) { _, unlocked in
            if unlocked { session.handleProUnlocked() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                session.roomTransport.reconnectIfNeeded()
            }
        }
        .onAppear {
            configureBindings()
        }
        .onDisappear {
            session.leaveAnySession()
            web.teardown()
        }
        .task {
            await session.startSharePlayListener()
        }
    }

    private var visionHome: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.tr("Syncly 同帧浏览", en: "Syncly"))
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
                        Button { showPaywall = true } label: {
                            Label("Pro", systemImage: "crown.fill")
                        }
                        .buttonStyle(.bordered)
                        .tint(SideViewTheme.brandGold)
                    }
                    Button { showCoWatchSheet = true } label: {
                        Label(
                            session.isSyncActive
                                ? L10n.tr("同看中", en: "Synced")
                                : L10n.tr("开启同帧同看", en: "Start Co-Watch"),
                            systemImage: session.isSyncActive ? "shareplay" : "person.2.fill"
                        )
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(SideViewTheme.syncPink)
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
                    }
                    .buttonStyle(.plain)
                }

                VStack(alignment: .leading, spacing: 14) {
                    Label(L10n.tr("常用站点", en: "Bookmarks"), systemImage: "star.fill")
                        .font(.title3.bold())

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
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button(role: .destructive) {
                                    store.removeBookmark(bm)
                                } label: {
                                    Label(L10n.tr("删除书签", en: "Delete Bookmark"), systemImage: "trash")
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

    private func configureBindings() {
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
        session.onRemoteVideoSync = { [weak web] sec, paused, rate, tol in
            web?.applyRemoteVideo(targetSec: sec, isPaused: paused, rate: rate, tolerance: tol)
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
