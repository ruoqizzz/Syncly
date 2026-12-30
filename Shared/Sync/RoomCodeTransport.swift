import Foundation

/// Zero-dependency native URLSessionWebSocketTask transport for 6-digit Private Room Code sync
/// with strict Release TLS (`wss://`), collision-safe room creation, handshake timeout,
/// socket-identity fencing, and capped exponential-backoff auto-reconnect.
@MainActor
final class RoomCodeTransport: ObservableObject {
    enum ConnectionState: Equatable {
        case disconnected
        case connecting(roomCode: String)
        case reconnecting(roomCode: String, attempt: Int)
        case connected(roomCode: String, peerCount: Int)
        case failed(roomCode: String?, reason: String)
    }

    @Published private(set) var state: ConnectionState = .disconnected
    @Published var relayBaseURLString: String

    var onPacketReceived: ((SyncPacket, Double?) -> Void)?
    /// Fired ONLY when an already-connected peer sees a new partner join (never on the joiner's initial connect).
    var onPeerJoined: (() -> Void)?
    /// Fired ONLY on the initial transition into `.connected` for the current socket.
    var onInitialConnected: ((String, Int) -> Void)?
    var onPeerLeft: (() -> Void)?
    var onDisconnected: (() -> Void)?

    private struct RelayEnvelope: Codable {
        var type: String
        var peerCount: Int?
        var packet: SyncPacket?
        var serverReceivedAtUnix: Double?
    }

    private var webSocketTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var connectTimeoutTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var activeRoomCode: String?
    private var isCreatingFreshRoom: Bool = false
    private var createCollisionRetries: Int = 0
    private var reconnectAttempt: Int = 0
    private var userInitiatedDisconnect: Bool = false
    private let maxReconnectAttempts = 5
    private let maxCreateCollisionRetries = 3
    private let handshakeTimeoutSeconds: UInt64 = 10
    #if DEBUG
    private let defaults: UserDefaults
    private let relayURLKey = "syncly.relayBaseURL.v1"
    #endif

    /// Strictly requires `wss://` in Release; DEBUG builds may point to local `ws://` relays.
    static func isAllowedRelayURL(_ raw: String) -> Bool {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        #if DEBUG
        return lower.hasPrefix("wss://") || lower.hasPrefix("ws://")
        #else
        return lower.hasPrefix("wss://")
        #endif
    }

    /// Configured via Info.plist `SynclyRelayBaseURL` (Cloudflare Workers Durable Object relay).
    static var defaultRelayURL: String {
        if let configured = Bundle.main.object(forInfoDictionaryKey: "SynclyRelayBaseURL") as? String {
            let trimmed = configured.trimmingCharacters(in: .whitespacesAndNewlines)
            if isAllowedRelayURL(trimmed) {
                return trimmed
            }
        }
        return "wss://syncly-relay.syncly-relay.workers.dev"
    }

    var isConnected: Bool {
        if case .connected = state { return true }
        return false
    }

    var isConnectingOrReconnecting: Bool {
        switch state {
        case .connecting, .reconnecting: return true
        default: return false
        }
    }

    var currentRoomCode: String? {
        switch state {
        case .connecting(let code), .reconnecting(let code, _), .connected(let code, _):
            return code
        case .failed(let code, _):
            return code ?? activeRoomCode
        case .disconnected:
            return nil
        }
    }

    var peerCount: Int {
        if case .connected(_, let count) = state { return count }
        return 0
    }

    init(defaults: UserDefaults = .standard) {
        #if DEBUG
        self.defaults = defaults
        if let saved = defaults.string(forKey: relayURLKey), Self.isAllowedRelayURL(saved) {
            self.relayBaseURLString = saved
        } else {
            self.relayBaseURLString = Self.defaultRelayURL
        }
        #else
        _ = defaults
        self.relayBaseURLString = Self.defaultRelayURL
        #endif
    }

    deinit {
        receiveTask?.cancel()
        pingTask?.cancel()
        connectTimeoutTask?.cancel()
        reconnectTask?.cancel()
        webSocketTask?.cancel(with: .goingAway, reason: nil)
    }

    #if DEBUG
    func updateRelayBaseURL(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isAllowedRelayURL(trimmed) else { return }
        relayBaseURLString = trimmed
        defaults.set(trimmed, forKey: relayURLKey)
    }
    #endif

    func createRoom() -> String {
        let code = SyncLogic.generateSixDigitRoomCode()
        startConnection(roomCode: code, isCreate: true)
        return code
    }

    func joinRoom(_ rawCode: String) -> Bool {
        guard let clean = SyncLogic.sanitizeRoomCode(rawCode) else { return false }
        startConnection(roomCode: clean, isCreate: false)
        return true
    }

    /// Re-establishes WebSocket immediately when returning from background (e.g., after switching apps).
    func reconnectIfNeeded() {
        guard !userInitiatedDisconnect, let code = activeRoomCode else { return }
        switch state {
        case .failed, .reconnecting, .connecting:
            reconnectAttempt = 0
            state = .connecting(roomCode: code)
            openSocket(roomCode: code, action: "join")
        case .connected:
            guard let ws = webSocketTask else {
                handleSocketDrop(for: code, failedSocket: nil)
                return
            }
            ws.sendPing { [weak self] err in
                if err != nil {
                    Task { @MainActor in
                        guard let self = self, self.webSocketTask === ws else { return }
                        self.handleSocketDrop(for: code, failedSocket: ws)
                    }
                }
            }
        case .disconnected:
            break
        }
    }

    func disconnect() {
        userInitiatedDisconnect = true
        reconnectTask?.cancel()
        reconnectTask = nil
        connectTimeoutTask?.cancel()
        connectTimeoutTask = nil
        receiveTask?.cancel()
        receiveTask = nil
        pingTask?.cancel()
        pingTask = nil
        webSocketTask?.cancel(with: .normalClosure, reason: nil)
        webSocketTask = nil
        activeRoomCode = nil
        isCreatingFreshRoom = false
        createCollisionRetries = 0
        reconnectAttempt = 0
        state = .disconnected
        onDisconnected?()
    }

    func send(_ packet: SyncPacket) {
        guard isConnected, let ws = webSocketTask, let code = activeRoomCode else { return }
        let env = RelayEnvelope(type: "sync", peerCount: nil, packet: packet, serverReceivedAtUnix: nil)
        guard let data = try? JSONEncoder().encode(env),
              let text = String(data: data, encoding: .utf8) else { return }
        ws.send(.string(text)) { [weak self] error in
            if error != nil {
                Task { @MainActor in
                    guard let self = self, self.webSocketTask === ws else { return }
                    self.handleSocketDrop(for: code, failedSocket: ws)
                }
            }
        }
    }

    private func startConnection(roomCode: String, isCreate: Bool) {
        disconnect()
        userInitiatedDisconnect = false
        activeRoomCode = roomCode
        isCreatingFreshRoom = isCreate
        createCollisionRetries = 0
        reconnectAttempt = 0
        state = .connecting(roomCode: roomCode)
        openSocket(roomCode: roomCode, action: isCreate ? "create" : "join")
    }

    private func openSocket(roomCode: String, action: String) {
        reconnectTask?.cancel()
        reconnectTask = nil
        connectTimeoutTask?.cancel()
        connectTimeoutTask = nil
        receiveTask?.cancel()
        pingTask?.cancel()
        webSocketTask?.cancel(with: .goingAway, reason: nil)
        webSocketTask = nil

        let base = relayBaseURLString.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard !base.isEmpty,
              Self.isAllowedRelayURL(base),
              let url = URL(string: "\(base)/room/\(roomCode)?action=\(action)") else {
            state = .failed(
                roomCode: roomCode,
                reason: L10n.tr(
                    "私密房间服务暂时不可用，请稍后重试或改用免费 FaceTime SharePlay",
                    en: "Private room sync is temporarily unavailable. Please try again or use free FaceTime SharePlay."
                )
            )
            return
        }

        let ws = URLSession.shared.webSocketTask(with: url)
        self.webSocketTask = ws
        ws.resume()

        startConnectTimeout(ws: ws, roomCode: roomCode)
        startReceiveLoop(ws: ws, roomCode: roomCode)
        startPingLoop(ws: ws, roomCode: roomCode)
    }

    private func startConnectTimeout(ws: URLSessionWebSocketTask, roomCode: String) {
        connectTimeoutTask?.cancel()
        let timeout = handshakeTimeoutSeconds
        connectTimeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: timeout * 1_000_000_000)
            guard !Task.isCancelled, let self = self, self.webSocketTask === ws else { return }
            if !self.isConnected {
                self.handleSocketDrop(for: roomCode, failedSocket: ws)
            }
        }
    }

    private func startReceiveLoop(ws: URLSessionWebSocketTask, roomCode: String) {
        receiveTask?.cancel()
        receiveTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let message = try await ws.receive()
                    guard let self = self, self.webSocketTask === ws else { return }
                    let rawData: Data?
                    switch message {
                    case .string(let s): rawData = Data(s.utf8)
                    case .data(let d): rawData = d
                    @unknown default: rawData = nil
                    }
                    if let data = rawData,
                       let env = try? JSONDecoder().decode(RelayEnvelope.self, from: data) {
                        self.handleEnvelope(env, roomCode: roomCode)
                    }
                } catch {
                    guard let self = self, self.webSocketTask === ws else { return }
                    if !Task.isCancelled {
                        // If a fresh room creation collided with an occupied code (409), silently roll a fresh 6-digit code.
                        if self.isCreatingFreshRoom && !self.isConnected,
                           let httpResponse = ws.response as? HTTPURLResponse,
                           httpResponse.statusCode == 409,
                           self.createCollisionRetries < self.maxCreateCollisionRetries {
                            self.createCollisionRetries += 1
                            let freshCode = SyncLogic.generateSixDigitRoomCode()
                            self.activeRoomCode = freshCode
                            self.state = .connecting(roomCode: freshCode)
                            self.openSocket(roomCode: freshCode, action: "create")
                            return
                        }
                        if !self.isConnected,
                           let httpResponse = ws.response as? HTTPURLResponse,
                           httpResponse.statusCode == 429 {
                            self.cancelActiveSocketTasks()
                            self.state = .failed(
                                roomCode: roomCode,
                                reason: L10n.tr(
                                    "该私密房间已满员（最多 2 人），请确认房间码或新建房间",
                                    en: "This private room is full (2 people max). Check the code or create a new room."
                                )
                            )
                            return
                        }
                        self.handleSocketDrop(for: roomCode, failedSocket: ws)
                    }
                    return
                }
            }
        }
    }

    private func handleEnvelope(_ env: RelayEnvelope, roomCode: String) {
        connectTimeoutTask?.cancel()
        connectTimeoutTask = nil
        reconnectAttempt = 0
        isCreatingFreshRoom = false

        let wasAlreadyConnected = isConnected

        if env.type == "presence" {
            let oldCount = peerCount
            let nextCount = max(1, env.peerCount ?? 1)
            state = .connected(roomCode: roomCode, peerCount: nextCount)
            if !wasAlreadyConnected {
                onInitialConnected?(roomCode, nextCount)
            } else if nextCount > oldCount && nextCount > 1 {
                onPeerJoined?()
            } else if nextCount < oldCount && nextCount < 2 {
                onPeerLeft?()
            }
        } else if env.type == "sync", let pkt = env.packet {
            if !wasAlreadyConnected {
                let nextCount = max(2, peerCount)
                state = .connected(roomCode: roomCode, peerCount: nextCount)
                onInitialConnected?(roomCode, nextCount)
            }
            onPacketReceived?(pkt, env.serverReceivedAtUnix)
        }
    }

    private func startPingLoop(ws: URLSessionWebSocketTask, roomCode: String) {
        pingTask?.cancel()
        pingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                guard !Task.isCancelled, let self = self, self.webSocketTask === ws else { return }
                ws.sendPing { [weak self] err in
                    if err != nil {
                        Task { @MainActor in
                            guard let self = self, self.webSocketTask === ws else { return }
                            self.handleSocketDrop(for: roomCode, failedSocket: ws)
                        }
                    }
                }
            }
        }
    }

    private func cancelActiveSocketTasks() {
        connectTimeoutTask?.cancel()
        connectTimeoutTask = nil
        receiveTask?.cancel()
        receiveTask = nil
        pingTask?.cancel()
        pingTask = nil
        webSocketTask?.cancel(with: .goingAway, reason: nil)
        webSocketTask = nil
    }

    private func handleSocketDrop(for roomCode: String, failedSocket: URLSessionWebSocketTask?) {
        guard !userInitiatedDisconnect, activeRoomCode == roomCode else { return }
        if let failedSocket, webSocketTask !== failedSocket { return }
        cancelActiveSocketTasks()

        if reconnectAttempt < maxReconnectAttempts {
            reconnectAttempt += 1
            let attempt = reconnectAttempt
            state = .reconnecting(roomCode: roomCode, attempt: attempt)
            let delaySeconds = UInt64(min(1 << (attempt - 1), 16))
            reconnectTask?.cancel()
            reconnectTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: delaySeconds * 1_000_000_000)
                guard !Task.isCancelled, let self = self,
                      !self.userInitiatedDisconnect,
                      self.activeRoomCode == roomCode else { return }
                self.openSocket(roomCode: roomCode, action: "join")
            }
        } else {
            state = .failed(
                roomCode: roomCode,
                reason: L10n.tr(
                    "房间连接暂时中断，可点击重试或改用 FaceTime SharePlay",
                    en: "Room connection interrupted. Tap Retry or switch to FaceTime SharePlay."
                )
            )
        }
    }
}
