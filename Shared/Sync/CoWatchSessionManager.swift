import Foundation
import Combine

/// Unified session coordinator driving BOTH Apple FaceTime SharePlay AND 6-digit Private Room Codes.
/// Handles targeted anti-echo suppression, latency/clock-skew compensation, Couple Pro symmetry,
/// monotonic pause-aware 20-min free room trial, and 1-tap resync.
@MainActor
final class CoWatchSessionManager: ObservableObject {
    enum ActiveMode: Equatable {
        case none
        case sharePlay(participants: Int)
        case roomConnecting(code: String, attempt: Int)
        case roomCode(code: String, peers: Int)
        case roomFailed(code: String?, reason: String)
    }

    @Published private(set) var mode: ActiveMode = .none
    @Published private(set) var freeRoomRemainingSeconds: Int? = nil
    @Published private(set) var partnerUnlockedRoom: Bool = false
    @Published var showPaywallForRoomLimit: Bool = false

    #if canImport(GroupActivities)
    let sharePlay = SharePlayTransport()
    #endif
    let roomTransport = RoomCodeTransport()

    /// Callbacks wired to CoBrowseWebView & UI
    var onRemoteNavigate: ((URL, String) -> Void)?
    var onRemoteScroll: ((Double) -> Void)?
    var onRemotePointer: ((Double, Double) -> Void)?
    /// `(targetSec, isPaused, rate, tolerance, didMutateCompletion)`
    var onRemoteVideoSync: ((Double, Bool, Double, Double, @escaping (Bool) -> Void) -> Void)?
    var onProvideSnapshot: ((@escaping (String?, String, Double, Bool, Double, Bool, Double) -> Void) -> Void)?
    var onCurrentURLProvider: (() -> String?)?
    var onToast: ((String) -> Void)?

    /// Entitlement hook: checked when running 6-digit private room sessions (FaceTime SharePlay is always unlimited!).
    var isProUnlockedProvider: () -> Bool = { false }

    /// Updated by root view's `scenePhase == .active` so background app suspension never over-deducts trial seconds.
    var isAppActive: Bool = true

    let localSenderID = UUID().uuidString

    // Separate targeted suppression windows so routine video sync NEVER blocks user navigation,
    // and routine zero-drift heartbeats NEVER drop user taps!
    private var suppressNavOutboundUntil: TimeInterval = 0
    private var suppressScrollOutboundUntil: TimeInterval = 0
    private var suppressVideoOutboundUntil: TimeInterval = 0

    private var pendingPostNavigatePacket: SyncPacket?
    private var pendingNavigateTargetKey: String?
    private var pendingPostNavigateReceivedUptime: TimeInterval = 0
    private var heartbeatTask: Task<Void, Never>?
    private var freeRoomTimerTask: Task<Void, Never>?
    private var warnedFiveMin = false
    private var warnedOneMin = false
    private var remainingQuotaByRoom: [String: Int] = [:]
    private var cancellables = Set<AnyCancellable>()

    static let freeRoomSessionLimitSeconds = 20 * 60

    var isSyncActive: Bool {
        switch mode {
        case .sharePlay, .roomCode: return true
        case .none, .roomConnecting, .roomFailed: return false
        }
    }

    var isRoomPanelVisible: Bool {
        mode != .none
    }

    var isRoomUnlimited: Bool {
        isProUnlockedProvider() || partnerUnlockedRoom
    }

    init() {
        wireTransports()
    }

    deinit {
        heartbeatTask?.cancel()
        freeRoomTimerTask?.cancel()
    }

    func startSharePlayListener() async {
        #if canImport(GroupActivities)
        await sharePlay.startListening()
        #endif
    }

    func toggleSharePlay(currentURL: String?, title: String) {
        if roomTransport.isConnected || roomTransport.currentRoomCode != nil {
            roomTransport.disconnect()
        }
        #if canImport(GroupActivities)
        sharePlay.startOrLeave(currentURL: currentURL, title: title)
        #endif
    }

    @discardableResult
    func createPrivateRoom() -> String {
        #if canImport(GroupActivities)
        if sharePlay.isActive { sharePlay.leave() }
        #endif
        partnerUnlockedRoom = false
        cancelFreeRoomCountdown(clearSavedQuota: false)
        let code = roomTransport.createRoom()
        onToast?(L10n.tr(
            "房间码 \(SyncLogic.formatRoomCodeDisplay(code)) 已生成，发给对方即可同看",
            en: "Room \(SyncLogic.formatRoomCodeDisplay(code)) created — share it with your partner."
        ))
        return code
    }

    @discardableResult
    func joinPrivateRoom(_ rawCode: String) -> Bool {
        // Validate room code BEFORE tearing down an active SharePlay session!
        guard let cleanCode = SyncLogic.sanitizeRoomCode(rawCode) else {
            onToast?(L10n.tr("请输入 6 位数字房间码", en: "Please enter a 6-digit room code."))
            return false
        }
        #if canImport(GroupActivities)
        if sharePlay.isActive { sharePlay.leave() }
        #endif
        guard roomTransport.joinRoom(cleanCode) else {
            onToast?(L10n.tr("请输入 6 位数字房间码", en: "Please enter a 6-digit room code."))
            return false
        }
        partnerUnlockedRoom = false
        cancelFreeRoomCountdown(clearSavedQuota: false)
        return true
    }

    func retryRoomConnection() {
        roomTransport.reconnectIfNeeded()
    }

    func leaveAnySession() {
        #if canImport(GroupActivities)
        if sharePlay.isActive { sharePlay.leave() }
        #endif
        if roomTransport.isConnected || roomTransport.currentRoomCode != nil {
            roomTransport.disconnect()
        }
        partnerUnlockedRoom = false
        cancelFreeRoomCountdown(clearSavedQuota: false)
        heartbeatTask?.cancel()
        heartbeatTask = nil
        pendingPostNavigatePacket = nil
        pendingNavigateTargetKey = nil
        pendingPostNavigateReceivedUptime = 0
        mode = .none
    }

    /// 1-tap "Align to Partner Now": requests the partner's exact current URL + video timestamp + speed.
    func requestImmediateAlignment() {
        guard isSyncActive else { return }
        let req = SyncPacket(senderID: localSenderID, kind: .requestSync, senderIsPro: isProUnlockedProvider())
        sendToActiveTransport(req)
        onToast?(L10n.tr("正在对齐对方当前画面与时间…", en: "Aligning with your partner's screen & timestamp…"))
    }

    func broadcastNavigation(urlString: String, title: String) {
        guard isSyncActive, !isNavOutboundSuppressed else { return }
        let pkt = SyncPacket(
            senderID: localSenderID,
            kind: .navigate,
            pageURL: urlString,
            title: title,
            senderIsPro: isProUnlockedProvider()
        )
        sendToActiveTransport(pkt)
    }

    func broadcastScroll(urlString: String, ratioY: Double) {
        guard isSyncActive, !isScrollOutboundSuppressed else { return }
        let pkt = SyncPacket(
            senderID: localSenderID,
            kind: .scroll,
            pageURL: urlString,
            scrollRatioY: ratioY,
            senderIsPro: isProUnlockedProvider()
        )
        sendToActiveTransport(pkt)
    }

    func broadcastPointer(urlString: String, normX: Double, normY: Double) {
        guard isSyncActive else { return }
        let pkt = SyncPacket(
            senderID: localSenderID,
            kind: .pointer,
            pageURL: urlString,
            pointerNormX: normX,
            pointerNormY: normY,
            senderIsPro: isProUnlockedProvider()
        )
        sendToActiveTransport(pkt)
    }

    func broadcastVideoState(urlString: String, title: String, currentTime: Double, isPaused: Bool, rate: Double) {
        guard isSyncActive, !isVideoOutboundSuppressed else { return }
        let pkt = SyncPacket(
            senderID: localSenderID,
            kind: .videoState,
            pageURL: urlString,
            title: title,
            hasVideo: true,
            currentTime: currentTime,
            isPaused: isPaused,
            playbackRate: rate,
            senderIsPro: isProUnlockedProvider()
        )
        sendToActiveTransport(pkt)
    }

    /// Updates `pendingNavigateTargetKey` when a remote short/canonical URL (e.g. `youtu.be` -> `youtube.com`)
    /// redirects on load so post-navigate video sync isn't dropped.
    func updatePendingNavigateTargetForRedirect(_ finalURLString: String) {
        guard pendingPostNavigatePacket != nil,
              let url = URL(string: finalURLString),
              SyncLogic.isSafeWebURL(url) else { return }
        pendingNavigateTargetKey = SyncLogic.normalizePageKey(from: url)
    }

    func applyPendingPostNavigateSyncIfNeeded(loadedURLString: String?) {
        guard let pending = pendingPostNavigatePacket, pending.hasVideo else { return }
        let nowUptime = ProcessInfo.processInfo.systemUptime
        let receivedUptime = pendingPostNavigateReceivedUptime > 0 ? pendingPostNavigateReceivedUptime : nowUptime
        let loadElapsed = max(0, nowUptime - receivedUptime)
        if loadElapsed > 20.0 {
            pendingPostNavigatePacket = nil
            pendingNavigateTargetKey = nil
            pendingPostNavigateReceivedUptime = 0
            return
        }
        if let loaded = loadedURLString,
           let loadedURL = URL(string: loaded),
           let targetKey = pendingNavigateTargetKey,
           SyncLogic.normalizePageKey(from: loadedURL) != targetKey {
            return
        }
        pendingPostNavigatePacket = nil
        pendingNavigateTargetKey = nil
        pendingPostNavigateReceivedUptime = 0
        let base = (pending.currentTime.isFinite && pending.currentTime >= 0)
            ? min(pending.currentTime, SyncLogic.maxVideoTimeSeconds)
            : 0
        let rate = (pending.playbackRate.isFinite && pending.playbackRate > 0)
            ? min(max(pending.playbackRate, 0.5), 3.0)
            : 1.0
        let targetSec = pending.isPaused
            ? base
            : min(base + min(loadElapsed, 20.0) * rate, SyncLogic.maxVideoTimeSeconds)
        markVideoInboundSuppression(1.1)
        onRemoteVideoSync?(targetSec, pending.isPaused, rate, 1.5) { _ in }
    }

    func handleProUnlocked() {
        cancelFreeRoomCountdown(clearSavedQuota: true)
        if isSyncActive {
            pushSnapshot(kind: .heartbeat)
        }
    }

    /// Exposed for deterministic unit & stress testing of inbound sync handling.
    func processInboundPacketForTesting(_ packet: SyncPacket, serverReceivedAtUnix: Double? = nil) {
        handleInbound(packet, serverReceivedAtUnix: serverReceivedAtUnix)
    }

    // MARK: - Private Wiring

    private var isNavOutboundSuppressed: Bool {
        ProcessInfo.processInfo.systemUptime < suppressNavOutboundUntil
    }

    private var isScrollOutboundSuppressed: Bool {
        ProcessInfo.processInfo.systemUptime < suppressScrollOutboundUntil
    }

    private var isVideoOutboundSuppressed: Bool {
        ProcessInfo.processInfo.systemUptime < suppressVideoOutboundUntil
    }

    private func markNavInboundSuppression(_ seconds: TimeInterval = 1.3) {
        let until = ProcessInfo.processInfo.systemUptime + seconds
        suppressNavOutboundUntil = max(suppressNavOutboundUntil, until)
        suppressVideoOutboundUntil = max(suppressVideoOutboundUntil, until)
    }

    private func markScrollInboundSuppression(_ seconds: TimeInterval = 0.5) {
        suppressScrollOutboundUntil = max(suppressScrollOutboundUntil, ProcessInfo.processInfo.systemUptime + seconds)
    }

    private func markVideoInboundSuppression(_ seconds: TimeInterval = 0.9) {
        suppressVideoOutboundUntil = max(suppressVideoOutboundUntil, ProcessInfo.processInfo.systemUptime + seconds)
    }

    private func wireTransports() {
        #if canImport(GroupActivities)
        sharePlay.onToast = { [weak self] msg in self?.onToast?(msg) }
        sharePlay.onSessionJoined = { [weak self] initialURL, title in
            guard let self = self else { return }
            if self.roomTransport.isConnected || self.roomTransport.currentRoomCode != nil {
                self.roomTransport.disconnect()
            }
            self.cancelFreeRoomCountdown(clearSavedQuota: false)
            self.refreshMode()
            self.startHeartbeatLoop()
            self.onToast?(L10n.tr(
                "FaceTime SharePlay 已连接 · 自动同步浏览与观影",
                en: "FaceTime SharePlay connected · Co-watching synced"
            ))
            if let url = URL(string: initialURL), SyncLogic.isSafeWebURL(url) {
                self.markNavInboundSuppression()
                self.onRemoteNavigate?(url, title)
            }
            self.sendToActiveTransport(SyncPacket(senderID: self.localSenderID, kind: .requestSync, senderIsPro: self.isProUnlockedProvider()))
        }
        sharePlay.onParticipantJoined = { [weak self] in
            self?.refreshMode()
            self?.pushSnapshot(kind: .videoState)
        }
        sharePlay.onSessionEnded = { [weak self] in
            self?.refreshMode()
        }
        sharePlay.onPacketReceived = { [weak self] pkt in
            self?.handleInbound(pkt, serverReceivedAtUnix: nil)
        }
        sharePlay.$participantCount
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshMode() }
            .store(in: &cancellables)
        #endif

        roomTransport.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] st in
                guard let self = self else { return }
                self.refreshMode()
                switch st {
                case .connected(let code, let peers):
                    self.startHeartbeatLoop()
                    if peers >= 2 {
                        self.startFreeRoomCountdownIfNeeded(roomCode: code)
                    }
                case .failed(_, let reason):
                    // Preserve remaining quota across transient disconnects so Retry cannot reset the 20-min trial.
                    self.pauseFreeRoomCountdown()
                    self.onToast?(reason)
                case .disconnected:
                    self.pauseFreeRoomCountdown()
                case .connecting, .reconnecting:
                    break
                }
            }
            .store(in: &cancellables)

        roomTransport.onInitialConnected = { [weak self] code, peers in
            guard let self = self else { return }
            if peers >= 2 {
                // Joiner arrived in an occupied room: request host's live state (never overwrite host!).
                self.startFreeRoomCountdownIfNeeded(roomCode: code)
                self.sendToActiveTransport(SyncPacket(senderID: self.localSenderID, kind: .requestSync, senderIsPro: self.isProUnlockedProvider()))
            }
        }
        roomTransport.onPeerJoined = { [weak self] in
            guard let self = self else { return }
            self.onToast?(L10n.tr("对方已加入房间 · 开始自动同步", en: "Partner joined · Sync active"))
            if let code = self.roomTransport.currentRoomCode {
                self.startFreeRoomCountdownIfNeeded(roomCode: code)
            }
            self.pushSnapshot(kind: .videoState)
        }
        roomTransport.onPeerLeft = { [weak self] in
            guard let self = self else { return }
            // Reset partner-derived Pro unlock if partner leaves so a different non-Pro partner cannot inherit it.
            self.partnerUnlockedRoom = false
            self.onToast?(L10n.tr("对方暂时离开了房间", en: "Partner left the room"))
        }
        roomTransport.onPacketReceived = { [weak self] pkt, serverTs in
            self?.handleInbound(pkt, serverReceivedAtUnix: serverTs)
        }
    }

    private func refreshMode() {
        #if canImport(GroupActivities)
        if sharePlay.isActive {
            mode = .sharePlay(participants: max(1, sharePlay.participantCount))
            return
        }
        #endif
        switch roomTransport.state {
        case .connected(let code, let peers):
            mode = .roomCode(code: code, peers: max(1, peers))
        case .connecting(let code):
            mode = .roomConnecting(code: code, attempt: 0)
        case .reconnecting(let code, let attempt):
            mode = .roomConnecting(code: code, attempt: attempt)
        case .failed(let code, let reason):
            mode = .roomFailed(code: code, reason: reason)
            heartbeatTask?.cancel()
            heartbeatTask = nil
        case .disconnected:
            mode = .none
            heartbeatTask?.cancel()
            heartbeatTask = nil
        }
    }

    private func handleInbound(_ packet: SyncPacket, serverReceivedAtUnix: Double?) {
        guard SyncLogic.shouldAcceptPacket(packet, localSenderID: localSenderID) else { return }

        // Couple Pro Symmetry: if either partner owns Pro, this room session is unlimited for both!
        if packet.senderIsPro && !partnerUnlockedRoom {
            partnerUnlockedRoom = true
            cancelFreeRoomCountdown(clearSavedQuota: false)
        }

        if packet.kind == .requestSync {
            pushSnapshot(kind: .videoState)
            return
        }

        let currentURL = onCurrentURLProvider?()

        switch packet.kind {
        case .navigate:
            if let url = URL(string: packet.pageURL),
               SyncLogic.shouldNavigate(currentURLString: currentURL, incomingURLString: packet.pageURL) {
                markNavInboundSuppression()
                pendingPostNavigatePacket = packet.hasVideo ? packet : nil
                pendingNavigateTargetKey = packet.hasVideo ? SyncLogic.normalizePageKey(from: url) : nil
                pendingPostNavigateReceivedUptime = packet.hasVideo ? ProcessInfo.processInfo.systemUptime : 0
                onRemoteNavigate?(url, packet.title)
            }
        case .scroll:
            markScrollInboundSuppression(0.5)
            onRemoteScroll?(packet.scrollRatioY)
        case .pointer:
            // Rendering partner halo never emits local scroll/nav/video events — do not suppress outbound.
            onRemotePointer?(packet.pointerNormX, packet.pointerNormY)
        case .videoState:
            if let url = URL(string: packet.pageURL),
               SyncLogic.shouldNavigate(currentURLString: currentURL, incomingURLString: packet.pageURL) {
                markNavInboundSuppression()
                pendingPostNavigatePacket = packet.hasVideo ? packet : nil
                pendingNavigateTargetKey = packet.hasVideo ? SyncLogic.normalizePageKey(from: url) : nil
                pendingPostNavigateReceivedUptime = packet.hasVideo ? ProcessInfo.processInfo.systemUptime : 0
                onRemoteNavigate?(url, packet.title)
                return
            }
            guard packet.hasVideo else { return }
            // If a post-navigate video seek is still waiting for the newly loaded page's <video>, keep it fresh!
            if pendingPostNavigatePacket != nil {
                pendingPostNavigatePacket = packet
                pendingPostNavigateReceivedUptime = ProcessInfo.processInfo.systemUptime
            }
            let projected = SyncLogic.projectedVideoTime(
                packet: packet,
                nowUnix: Date().timeIntervalSince1970,
                referenceSentAtUnix: serverReceivedAtUnix
            )
            let tol = SyncLogic.driftToleranceSeconds(for: .videoState)
            markVideoInboundSuppression(0.9)
            onRemoteVideoSync?(projected, packet.isPaused, packet.playbackRate, tol) { _ in }
        case .heartbeat:
            // Heartbeat NEVER forces page reloads and NEVER suppresses local user input unless corrective sync mutates playback!
            guard packet.hasVideo else { return }
            if let currentURL = currentURL,
               !packet.pageURL.isEmpty,
               SyncLogic.shouldNavigate(currentURLString: currentURL, incomingURLString: packet.pageURL) {
                return
            }
            let projected = SyncLogic.projectedVideoTime(
                packet: packet,
                nowUnix: Date().timeIntervalSince1970,
                referenceSentAtUnix: serverReceivedAtUnix
            )
            let tol = SyncLogic.driftToleranceSeconds(for: .heartbeat)
            onRemoteVideoSync?(projected, packet.isPaused, packet.playbackRate, tol) { [weak self] didMutate in
                if didMutate {
                    self?.markVideoInboundSuppression(0.7)
                }
            }
        case .requestSync:
            break
        }
    }

    private func pushSnapshot(kind: SyncPacket.Kind) {
        guard isSyncActive else { return }
        guard let provider = onProvideSnapshot else {
            let pkt = SyncPacket(
                senderID: localSenderID,
                kind: kind,
                senderIsPro: isProUnlockedProvider()
            )
            sendToActiveTransport(pkt)
            return
        }
        provider { [weak self] urlStr, title, scrollY, hasVideo, curTime, isPaused, rate in
            guard let self = self, self.isSyncActive else { return }
            let resolvedURL = urlStr ?? ""
            let pkt = SyncPacket(
                senderID: self.localSenderID,
                kind: kind,
                pageURL: resolvedURL,
                title: resolvedURL.isEmpty ? "" : title,
                scrollRatioY: resolvedURL.isEmpty ? 0 : scrollY,
                hasVideo: resolvedURL.isEmpty ? false : hasVideo,
                currentTime: (resolvedURL.isEmpty || !hasVideo) ? 0 : curTime,
                isPaused: (resolvedURL.isEmpty || !hasVideo) ? false : isPaused,
                playbackRate: (resolvedURL.isEmpty || !hasVideo) ? 1.0 : rate,
                senderIsPro: self.isProUnlockedProvider()
            )
            self.sendToActiveTransport(pkt)
        }
    }

    private func startHeartbeatLoop() {
        heartbeatTask?.cancel()
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                guard !Task.isCancelled, let self = self, self.isSyncActive else { continue }
                if !self.isVideoOutboundSuppressed {
                    self.pushSnapshot(kind: .heartbeat)
                }
            }
        }
    }

    private func pauseFreeRoomCountdown() {
        freeRoomTimerTask?.cancel()
        freeRoomTimerTask = nil
    }

    private func cancelFreeRoomCountdown(clearSavedQuota: Bool) {
        freeRoomTimerTask?.cancel()
        freeRoomTimerTask = nil
        freeRoomRemainingSeconds = nil
        warnedFiveMin = false
        warnedOneMin = false
        if clearSavedQuota {
            remainingQuotaByRoom.removeAll()
        }
    }

    private func startFreeRoomCountdownIfNeeded(roomCode: String) {
        if isRoomUnlimited {
            cancelFreeRoomCountdown(clearSavedQuota: false)
            return
        }
        guard freeRoomTimerTask == nil else { return }

        let startingSeconds = remainingQuotaByRoom[roomCode] ?? Self.freeRoomSessionLimitSeconds
        if remainingQuotaByRoom.count >= 20, remainingQuotaByRoom[roomCode] == nil {
            remainingQuotaByRoom.removeAll()
        }
        remainingQuotaByRoom[roomCode] = startingSeconds
        freeRoomRemainingSeconds = startingSeconds
        warnedFiveMin = startingSeconds <= 300
        warnedOneMin = startingSeconds <= 60

        freeRoomTimerTask = Task { [weak self] in
            var lastUptime = ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, let self = self else { return }
                let nowUptime = ProcessInfo.processInfo.systemUptime
                // Clamp per-tick delta (1...2s) so app suspension or clock changes never drain trial unfairly.
                let elapsed = min(max(Int(round(nowUptime - lastUptime)), 1), 2)
                lastUptime = nowUptime

                if self.isRoomUnlimited {
                    self.cancelFreeRoomCountdown(clearSavedQuota: false)
                    return
                }
                // Pause remaining countdown fairly whenever backgrounded or partner temporarily drops.
                guard self.isAppActive, self.roomTransport.peerCount >= 2 else { continue }
                guard let currentRem = self.freeRoomRemainingSeconds else { return }
                let remaining = max(0, currentRem - elapsed)
                self.freeRoomRemainingSeconds = remaining
                self.remainingQuotaByRoom[roomCode] = remaining

                if remaining <= 300 && remaining > 60 && !self.warnedFiveMin {
                    self.warnedFiveMin = true
                    self.onToast?(L10n.tr(
                        "免费房间还剩 5 分钟 · 一人升级 Pro 双方即可无限同看",
                        en: "5 min left in free room · One Pro unlocks unlimited time for both"
                    ))
                } else if remaining <= 60 && remaining > 0 && !self.warnedOneMin {
                    self.warnedOneMin = true
                    self.onToast?(L10n.tr(
                        "免费房间还剩 1 分钟 · FaceTime SharePlay 永久免费",
                        en: "1 min left in free room · FaceTime SharePlay is always free"
                    ))
                } else if remaining == 0 {
                    self.cancelFreeRoomCountdown(clearSavedQuota: false)
                    self.remainingQuotaByRoom[roomCode] = 0
                    self.roomTransport.disconnect()
                    self.showPaywallForRoomLimit = true
                    self.onToast?(L10n.tr(
                        "本次 20 分钟免费体验已结束，升级 Pro 即可无限畅享",
                        en: "20-minute free session ended. Upgrade to Pro for unlimited room sync."
                    ))
                    return
                }
            }
        }
    }

    private func sendToActiveTransport(_ packet: SyncPacket) {
        #if canImport(GroupActivities)
        if sharePlay.isActive {
            sharePlay.send(packet)
            return
        }
        #endif
        if roomTransport.isConnected {
            roomTransport.send(packet)
        }
    }
}
