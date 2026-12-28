import Foundation

/// Zero-dependency native URLSessionWebSocketTask transport for 6-digit Private Room Code sync
/// with capped exponential-backoff auto-reconnect and foreground recovery.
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
    var onPeerJoined: (() -> Void)?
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
    private var reconnectTask: Task<Void, Never>?
    private var activeRoomCode: String?
    private var reconnectAttempt: Int = 0
    private var userInitiatedDisconnect: Bool = false
    private let maxReconnectAttempts = 5
    private let defaults: UserDefaults
    private let relayURLKey = "syncly.relayBaseURL.v1"

    /// Configured via Info.plist `SynclyRelayBaseURL` (pointing to our deployed Cloudflare Workers Durable Object relay).
    static var defaultRelayURL: String {
        if let configured = Bundle.main.object(forInfoDictionaryKey: "SynclyRelayBaseURL") as? String {
            let trimmed = configured.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.lowercased().hasPrefix("wss://") || trimmed.lowercased().hasPrefix("ws://") {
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
        self.defaults = defaults
        let saved = defaults.string(forKey: relayURLKey)
        if let saved = saved, saved.lowercased().hasPrefix("wss://") || saved.lowercased().hasPrefix("ws://") {
            self.relayBaseURLString = saved
        } else {
            self.relayBaseURLString = Self.defaultRelayURL
        }
    }

    deinit {
        receiveTask?.cancel()
        pingTask?.cancel()
        reconnectTask?.cancel()
        webSocketTask?.cancel(with: .goingAway, reason: nil)
    }

    func updateRelayBaseURL(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("wss://") || trimmed.lowercased().hasPrefix("ws://") else { return }
        relayBaseURLString = trimmed
        defaults.set(trimmed, forKey: relayURLKey)
    }

    func createRoom() -> String {
        let code = SyncLogic.generateSixDigitRoomCode()
        startConnection(roomCode: code)
        return code
    }

    func joinRoom(_ rawCode: String) -> Bool {
        guard let clean = SyncLogic.sanitizeRoomCode(rawCode) else { return false }
        startConnection(roomCode: clean)
        return true
    }

    /// Re-establishes WebSocket immediately when returning from background (e.g. after switching to WeChat).
    func reconnectIfNeeded() {
        guard !userInitiatedDisconnect, let code = activeRoomCode else { return }
        switch state {
        case .failed, .reconnecting:
            reconnectAttempt = 0
            state = .connecting(roomCode: code)
            openSocket(roomCode: code)
        case .connected:
            webSocketTask?.sendPing { [weak self] err in
                if err != nil {
                    Task { @MainActor in
                        self?.handleSocketDrop(for: code)
                    }
                }
            }
        case .disconnected, .connecting:
            break
        }
    }

    func disconnect() {
        userInitiatedDisconnect = true
        reconnectTask?.cancel()
        reconnectTask = nil
        receiveTask?.cancel()
        receiveTask = nil
        pingTask?.cancel()
        pingTask = nil
        webSocketTask?.cancel(with: .normalClosure, reason: nil)
        webSocketTask = nil
        activeRoomCode = nil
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
                    self.handleSocketDrop(for: code)
                }
            }
        }
    }

    private func startConnection(roomCode: String) {
        disconnect()
        userInitiatedDisconnect = false
        activeRoomCode = roomCode
        reconnectAttempt = 0
        state = .connecting(roomCode: roomCode)
        openSocket(roomCode: roomCode)
    }

    private func openSocket(roomCode: String) {
        reconnectTask?.cancel()
        reconnectTask = nil
        receiveTask?.cancel()
        pingTask?.cancel()
        webSocketTask?.cancel(with: .goingAway, reason: nil)
        webSocketTask = nil

        let base = relayBaseURLString.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard !base.isEmpty,
              (base.lowercased().hasPrefix("wss://") || base.lowercased().hasPrefix("ws://")),
              let url = URL(string: "\(base)/room/\(roomCode)") else {
            state = .failed(
                roomCode: roomCode,
                reason: L10n.tr(
                    "请先部署 Syncly 转发服务或使用免费 FaceTime SharePlay",
                    en: "Room relay server not configured yet — use free FaceTime SharePlay or deploy the Worker."
                )
            )
            return
        }

        let ws = URLSession.shared.webSocketTask(with: url)
        self.webSocketTask = ws
        ws.resume()

        startReceiveLoop(ws: ws, roomCode: roomCode)
        startPingLoop(ws: ws, roomCode: roomCode)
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
                        self.handleSocketDrop(for: roomCode)
                    }
                    return
                }
            }
        }
    }

    private func handleEnvelope(_ env: RelayEnvelope, roomCode: String) {
        reconnectAttempt = 0
        if env.type == "presence" {
            let oldCount = peerCount
            let nextCount = max(1, env.peerCount ?? 1)
            state = .connected(roomCode: roomCode, peerCount: nextCount)
            if nextCount > oldCount && nextCount > 1 {
                onPeerJoined?()
            }
        } else if env.type == "sync", let pkt = env.packet {
            if !isConnected {
                state = .connected(roomCode: roomCode, peerCount: max(2, peerCount))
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
                            self.handleSocketDrop(for: roomCode)
                        }
                    }
                }
            }
        }
    }

    private func handleSocketDrop(for roomCode: String) {
        guard !userInitiatedDisconnect, activeRoomCode == roomCode else { return }
        receiveTask?.cancel()
        pingTask?.cancel()
        webSocketTask = nil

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
                self.openSocket(roomCode: roomCode)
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
