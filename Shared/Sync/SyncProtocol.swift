import Foundation

/// Wire protocol shared by BOTH Apple FaceTime SharePlay (GroupSessionMessenger)
/// and the 6-digit Private Room Code WebSocket relay.
struct SyncPacket: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case navigate
        case scroll
        case pointer
        case videoState
        case heartbeat
        case requestSync
    }

    let senderID: String
    let kind: Kind
    let pageURL: String
    let title: String
    let scrollRatioY: Double
    let pointerNormX: Double
    let pointerNormY: Double
    let hasVideo: Bool
    let currentTime: Double
    let isPaused: Bool
    let playbackRate: Double
    let senderIsPro: Bool
    let sentAtUnix: Double

    init(
        senderID: String,
        kind: Kind,
        pageURL: String = "",
        title: String = "",
        scrollRatioY: Double = 0,
        pointerNormX: Double = -1,
        pointerNormY: Double = -1,
        hasVideo: Bool = false,
        currentTime: Double = 0,
        isPaused: Bool = false,
        playbackRate: Double = 1.0,
        senderIsPro: Bool = false,
        sentAtUnix: Double = Date().timeIntervalSince1970
    ) {
        self.senderID = senderID
        self.kind = kind
        self.pageURL = pageURL
        self.title = title
        self.scrollRatioY = scrollRatioY
        self.pointerNormX = pointerNormX
        self.pointerNormY = pointerNormY
        self.hasVideo = hasVideo
        self.currentTime = currentTime
        self.isPaused = isPaused
        self.playbackRate = playbackRate
        self.senderIsPro = senderIsPro
        self.sentAtUnix = sentAtUnix
    }

    private enum CodingKeys: String, CodingKey {
        case senderID, kind, pageURL, title, scrollRatioY, pointerNormX, pointerNormY
        case hasVideo, currentTime, isPaused, playbackRate, senderIsPro, sentAtUnix
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        senderID = try c.decode(String.self, forKey: .senderID)
        kind = try c.decode(Kind.self, forKey: .kind)
        pageURL = try c.decodeIfPresent(String.self, forKey: .pageURL) ?? ""
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        scrollRatioY = try c.decodeIfPresent(Double.self, forKey: .scrollRatioY) ?? 0
        pointerNormX = try c.decodeIfPresent(Double.self, forKey: .pointerNormX) ?? -1
        pointerNormY = try c.decodeIfPresent(Double.self, forKey: .pointerNormY) ?? -1
        currentTime = try c.decodeIfPresent(Double.self, forKey: .currentTime) ?? 0
        isPaused = try c.decodeIfPresent(Bool.self, forKey: .isPaused) ?? false
        playbackRate = try c.decodeIfPresent(Double.self, forKey: .playbackRate) ?? 1.0
        hasVideo = try c.decodeIfPresent(Bool.self, forKey: .hasVideo) ?? (kind == .videoState)
        senderIsPro = try c.decodeIfPresent(Bool.self, forKey: .senderIsPro) ?? false
        sentAtUnix = try c.decodeIfPresent(Double.self, forKey: .sentAtUnix) ?? Date().timeIntervalSince1970
    }
}

/// Pure, deterministic sync math & URL/room-code normalization (100% unit-testable).
enum SyncLogic {
    private static let trackingPrefixes = ["utm_", "spm", "vd_source", "share_", "fbclid", "gclid", "from_spmid", "buvid"]
    private static let trackingExact: Set<String> = ["from", "ref", "source", "t", "timestamp", "feature", "si"]
    private static let equivalentHostPrefixes = ["www.", "m.", "mobile."]
    static let maxVideoTimeSeconds: Double = 604_800 // 7 days

    static func isSafeWebURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host,
              !host.isEmpty else {
            return false
        }
        return true
    }

    static func isSafeWebURLString(_ raw: String) -> Bool {
        guard let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return false
        }
        return isSafeWebURL(url)
    }

    /// Strips mobile/desktop subdomain variants (`m.`, `www.`, `mobile.`, and inner `.m.`/`.mobile.` like `en.m.wikipedia.org`),
    /// trailing slashes, fragments, and tracking params so iPhone and iPad/Vision Pro never enter a reload loop.
    static func normalizePageKey(from url: URL) -> String {
        guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url.absoluteString.lowercased()
        }
        comps.fragment = nil
        comps.scheme = comps.scheme?.lowercased()
        if var host = comps.host?.lowercased() {
            for prefix in equivalentHostPrefixes where host.hasPrefix(prefix) && host.count > prefix.count + 3 {
                host = String(host.dropFirst(prefix.count))
                break
            }
            host = host.replacingOccurrences(of: ".mobile.", with: ".")
            host = host.replacingOccurrences(of: ".m.", with: ".")
            comps.host = host
        }
        if comps.path.count > 1 && comps.path.hasSuffix("/") {
            while comps.path.count > 1 && comps.path.hasSuffix("/") {
                comps.path.removeLast()
            }
        } else if comps.path == "/" {
            comps.path = ""
        }
        if let items = comps.queryItems, !items.isEmpty {
            let kept = items.filter { item in
                let name = item.name.lowercased()
                if trackingExact.contains(name) { return false }
                for p in trackingPrefixes where name.hasPrefix(p) { return false }
                return true
            }.sorted { $0.name < $1.name }
            comps.queryItems = kept.isEmpty ? nil : kept
        }
        return comps.string ?? url.absoluteString.lowercased()
    }

    static func normalizeUserInputToURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()

        // Explicit http/https URL
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            guard let url = URL(string: trimmed), isSafeWebURL(url) else { return nil }
            return url
        }

        // Reject any explicit non-HTTP(S) URI scheme (e.g. javascript:, file:, data:, blob:, vbscript:, about:, itms-apps:)
        // while allowing host:port (contains dot before colon, digits after colon) or natural search queries containing spaces.
        if !trimmed.contains(" "), let colonIdx = trimmed.firstIndex(of: ":") {
            let prefix = String(trimmed[..<colonIdx])
            let afterColon = String(trimmed[trimmed.index(after: colonIdx)...])
            let isLikelyHostPort = prefix.contains(".") && afterColon.first?.isNumber == true
            let isValidSchemeToken = !prefix.isEmpty
                && prefix.first?.isLetter == true
                && prefix.allSatisfy { $0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == "." }
            if isValidSchemeToken && !isLikelyHostPort {
                return nil
            }
        }

        // Bare domain (e.g. wikipedia.org or example.com:8080/path)
        if !trimmed.contains(" "), trimmed.contains(".") {
            if let url = URL(string: "https://" + trimmed), isSafeWebURL(url) {
                return url
            }
        }

        // Fall back to safe HTTPS web search
        var comps = URLComponents(string: "https://www.bing.com/search")
        comps?.queryItems = [URLQueryItem(name: "q", value: trimmed)]
        return comps?.url
    }

    static func shouldNavigate(currentURLString: String?, incomingURLString: String) -> Bool {
        guard let incomingURL = URL(string: incomingURLString),
              isSafeWebURL(incomingURL) else {
            return false
        }
        guard let curStr = currentURLString, let curURL = URL(string: curStr) else {
            return true
        }
        return normalizePageKey(from: curURL) != normalizePageKey(from: incomingURL)
    }

    static func projectedVideoTime(packet: SyncPacket, nowUnix: Double, referenceSentAtUnix: Double? = nil) -> Double {
        let base: Double
        if packet.currentTime.isFinite && packet.currentTime >= 0 {
            base = min(packet.currentTime, maxVideoTimeSeconds)
        } else {
            base = 0
        }
        guard !packet.isPaused else { return base }
        let rate = (packet.playbackRate.isFinite && packet.playbackRate > 0)
            ? min(max(packet.playbackRate, 0.5), 3.0)
            : 1.0

        // Heartbeats are periodic drift checks with a 2.5s tolerance (far above WebSocket/SharePlay RTT).
        // Never add wall-clock subtraction on heartbeats, eliminating cross-device & receiver-vs-server clock-skew leapfrog loops.
        if packet.kind == .heartbeat {
            return base
        }

        let sentAt = referenceSentAtUnix ?? packet.sentAtUnix
        guard nowUnix.isFinite, sentAt.isFinite else { return base }
        let rawDelta = nowUnix - sentAt
        let latency = rawDelta.isFinite ? min(max(rawDelta, 0), 3.0) : 0
        let projected = base + latency * rate
        return projected.isFinite ? min(projected, maxVideoTimeSeconds) : base
    }

    static func driftToleranceSeconds(for kind: SyncPacket.Kind) -> Double {
        switch kind {
        case .heartbeat: return 2.5
        case .navigate, .videoState, .requestSync, .scroll, .pointer: return 1.8
        }
    }

    static func shouldAcceptPacket(_ packet: SyncPacket, localSenderID: String) -> Bool {
        guard !packet.senderID.isEmpty, packet.senderID != localSenderID else { return false }
        return true
    }

    static func generateSixDigitRoomCode() -> String {
        String(format: "%06d", Int.random(in: 100_000...999_999))
    }

    static func sanitizeRoomCode(_ raw: String) -> String? {
        let digits = raw.filter { $0.isNumber }
        guard digits.count == 6 else { return nil }
        return digits
    }

    static func formatRoomCodeDisplay(_ code: String) -> String {
        let digits = code.filter { $0.isNumber }
        guard digits.count == 6 else { return code }
        let idx = digits.index(digits.startIndex, offsetBy: 3)
        return "\(digits[..<idx]) \(digits[idx...])"
    }

    static func formatDuration(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "00:00" }
        let total = Int(min(seconds, maxVideoTimeSeconds))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%02d:%02d", m, s)
    }

    static func cleanHostLabel(from urlString: String) -> String {
        guard let host = URL(string: urlString)?.host, !host.isEmpty else { return urlString }
        let lower = host.lowercased()
        for prefix in ["www.", "m."] where lower.hasPrefix(prefix) && host.count > prefix.count + 3 {
            return String(host.dropFirst(prefix.count))
        }
        return host
    }
}
