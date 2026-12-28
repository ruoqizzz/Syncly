import SwiftUI
import UIKit

/// Main iPhone, iPad & iPhone Duo browser + Co-Watching UI
/// (adaptive Dark/Light, >=44pt hit targets, WCAG AAA gold-ink contrast, crease-safe wide layout).
struct SideViewBrowserView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @StateObject private var store = SideViewBrowserStore()
    @StateObject private var web = CoBrowseWebCoordinator()
    @StateObject private var session = CoWatchSessionManager()
    @StateObject private var entitlements = EntitlementStore()

    @State private var homeSearchText: String = ""
    @State private var addressDraft: String = ""
    @State private var showAddressSheet: Bool = false
    @State private var showCoWatchSheet: Bool = false
    @State private var showPaywall: Bool = false
    @FocusState private var isAddressSheetFocused: Bool

    private let speeds: [Double] = [0.75, 1.0, 1.25, 1.5, 2.0]

    var body: some View {
        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                if store.isHomeVisible {
                    homeStartView
                } else {
                    ZStack(alignment: .top) {
                        CoBrowseWebViewRepresentable(coordinator: web)
                            .ignoresSafeArea(edges: web.isCinemaZoomed ? .all : [])

                        if web.isLoading {
                            ProgressView(value: max(0.08, web.progress))
                                .tint(SideViewTheme.brandGold)
                        }

                        if web.isCinemaZoomed {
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
                                        .frame(width: 44, height: 44)
                                        .background(.ultraThinMaterial, in: Circle())
                                }
                                .accessibilityLabel(L10n.tr("退出影院满屏", en: "Exit Cinema Zoom"))
                            }
                            .padding(.horizontal, 16)
                            .padding(.top, 12)
                        } else if let rem = session.freeRoomRemainingSeconds, rem <= 300, !session.isRoomUnlimited {
                            HStack {
                                Spacer()
                                Button {
                                    showPaywall = true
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
                                .padding(.trailing, 12)
                                .padding(.top, 8)
                            }
                        }
                    }

                    if !web.isCinemaZoomed {
                        bottomControlBar
                    }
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
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .sheet(isPresented: $showAddressSheet) {
            addressEntrySheet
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
        .onChange(of: session.showPaywallForRoomLimit) { triggered in
            if triggered {
                session.showPaywallForRoomLimit = false
                showPaywall = true
            }
        }
        .onChange(of: entitlements.isProUnlocked) { unlocked in
            if unlocked { session.handleProUnlocked() }
        }
        .onChange(of: store.isHomeVisible) { _ in updateIdleTimer() }
        .onChange(of: web.hasActiveVideo) { _ in updateIdleTimer() }
        .onChange(of: session.mode) { _ in updateIdleTimer() }
        .onChange(of: scenePhase) { phase in
            updateIdleTimer()
            if phase == .active {
                session.roomTransport.reconnectIfNeeded()
            }
        }
        .onAppear {
            configureBindings()
            updateIdleTimer()
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .task {
            await session.startSharePlayListener()
        }
    }

    private func updateIdleTimer() {
        let shouldKeepAwake = scenePhase == .active
            && !store.isHomeVisible
            && (web.hasActiveVideo || session.isSyncActive)
        UIApplication.shared.isIdleTimerDisabled = shouldKeepAwake
    }

    // MARK: - Bottom Control Bar (Every control >= 44pt hit target, fits 320pt iPad Split View & 375pt iPhone)

    private var bottomControlBar: some View {
        HStack(spacing: 4) {
            Button { web.goBack() } label: {
                Image(systemName: "chevron.left")
                    .frame(width: 44, height: 44)
            }
            .disabled(!web.canGoBack)
            .accessibilityLabel(L10n.tr("上一页", en: "Back"))

            Button { store.isHomeVisible = true } label: {
                Image(systemName: "house.fill")
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel(L10n.tr("主页", en: "Home"))

            // Unified Address + Trailing Reload Pill (gives 320pt Split View & 375pt iPhone generous host width)
            HStack(spacing: 4) {
                Button {
                    addressDraft = web.currentURLString ?? ""
                    showAddressSheet = true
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
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.tr("地址栏：\(displayHost)", en: "Address bar: \(displayHost)"))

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
            .frame(minHeight: 44)
            .background(.quaternary, in: Capsule())

            // Playback Speed & Browser Actions Menu
            Menu {
                if web.canGoForward {
                    Button { web.goForward() } label: {
                        Label(L10n.tr("前进下一页", en: "Forward"), systemImage: "chevron.right")
                    }
                    Divider()
                }
                ForEach(speeds, id: \.self) { rate in
                    Button {
                        if abs(rate - 1.0) > 0.02 && !entitlements.isProUnlocked {
                            showPaywall = true
                        } else {
                            web.setPlaybackRate(rate)
                            store.showToast(L10n.tr("已切换 \(formatRate(rate)) 倍速", en: "Playback speed \(formatRate(rate))"))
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
                Button {
                    web.toggleCinemaZoom()
                } label: {
                    Label(L10n.tr("影院满屏", en: "Cinema Zoom"), systemImage: "arrow.up.left.and.arrow.down.right")
                }
            } label: {
                Text(formatRate(web.playbackRate))
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(.primary)
                    .frame(minWidth: 44, minHeight: 44)
                    .background(.quaternary, in: Capsule())
            }
            .accessibilityLabel(L10n.tr("倍速与更多功能", en: "Playback speed and more"))

            // SharePlay & 6-Digit Room Hub CTA (WCAG AAA dark ink on gold when active)
            Button {
                showCoWatchSheet = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: session.isSyncActive ? "shareplay" : "person.2.fill")
                        .font(.caption.weight(.bold))
                    Text(syncBadgeText)
                        .font(.caption.weight(.bold))
                }
                .foregroundStyle(session.isSyncActive ? SideViewTheme.onGoldInk : .white)
                .padding(.horizontal, 12)
                .frame(minWidth: 44, minHeight: 44)
                .background(
                    session.isSyncActive ? SideViewTheme.brandGold : SideViewTheme.syncPink,
                    in: Capsule()
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.tr("开启或管理同帧同看", en: "Co-Watch session hub"))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(.bar)
    }

    private var syncBadgeText: String {
        switch session.mode {
        case .none: return L10n.tr("同看", en: "Sync")
        case .roomConnecting: return L10n.tr("连线", en: "…")
        case .sharePlay(let n): return L10n.tr("\(n)人", en: "\(n)")
        case .roomCode(_, let p): return L10n.tr("\(p)人", en: "\(p)")
        }
    }

    private var displayHost: String {
        if let str = web.currentURLString {
            return SyncLogic.cleanHostLabel(from: str)
        }
        return web.currentTitle
    }

    // MARK: - Home Start Screen (Inline Search + 2-Step Onboarding Cue + Crease-Safe Grid)

    private var homeStartView: some View {
        GeometryReader { geo in
            let isWide = geo.size.width >= 540 || horizontalSizeClass == .regular
            // On unfolded Duo / wide screens, a 2-column grid with 36pt center gutter keeps cards completely clear of the 32pt center crease.
            let gridColumns: [GridItem] = isWide
                ? [GridItem(.flexible(), spacing: 36), GridItem(.flexible(), spacing: 36)]
                : [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(L10n.tr("Syncly 同帧浏览", en: "Syncly"))
                                .font(.title2.bold())
                            Text(L10n.tr("一起逛网页 · 自动对齐视频时间与倍速", en: "Co-browse together · Auto-sync video playback"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            showCoWatchSheet = true
                        } label: {
                            Label(
                                session.isSyncActive
                                    ? L10n.tr("同看中", en: "Synced")
                                    : L10n.tr("开启同看", en: "Co-Watch"),
                                systemImage: session.isSyncActive ? "shareplay" : "person.2.fill"
                            )
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(session.isSyncActive ? SideViewTheme.onGoldInk : .white)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 44)
                            .background(
                                session.isSyncActive ? SideViewTheme.brandGold : SideViewTheme.syncPink,
                                in: Capsule()
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    // Inline Search / URL Field (zero unnecessary modal hop!)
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

                    // First-30s zero-clutter 2-step cue (auto-hides once user browses or joins a session)
                    if !store.hasActivePage && !session.isSyncActive {
                        HStack(spacing: 10) {
                            Image(systemName: "sparkles")
                                .foregroundStyle(SideViewTheme.accentAmberText)
                            Text(L10n.tr(
                                "1. 打开任意网页或视频  →  2. 点右上角「开启同看」实时对齐",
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
                            Label(L10n.tr("常用站点", en: "Bookmarks"), systemImage: "star.fill")
                                .font(.headline)
                            Spacer()
                            if !entitlements.isProUnlocked {
                                Button {
                                    showPaywall = true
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
                            }
                        }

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
        }
    }

    private var addressEntrySheet: some View {
        NavigationStack {
            VStack(spacing: 16) {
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
                            showAddressSheet = false
                            openInput(addressDraft)
                        }
                    if !addressDraft.isEmpty {
                        Button { addressDraft = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel(L10n.tr("清空网址", en: "Clear URL"))
                    }
                }
                .padding(14)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                Spacer()
            }
            .padding(20)
            .navigationTitle(L10n.tr("打开网页", en: "Open Webpage"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("取消", en: "Cancel")) { showAddressSheet = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.tr("前往", en: "Go")) {
                        showAddressSheet = false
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
        .presentationDetents([.medium])
    }

    // MARK: - Wiring

    private func openInput(_ raw: String, isRemote: Bool = false) {
        guard let url = SyncLogic.normalizeUserInputToURL(raw) else { return }
        store.activeURLString = url.absoluteString
        store.activeTitle = SyncLogic.cleanHostLabel(from: url.absoluteString)
        store.isHomeVisible = false
        web.load(url: url, isRemote: isRemote)
    }

    private func configureBindings() {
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
