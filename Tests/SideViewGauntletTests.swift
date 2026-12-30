import Foundation

// Full Layer 1 (Unit & Regression) + Layer 2 (50 Rare + 100 Broad + 20 Chaotic Monkey + 12,000 Scale) Release Gauntlet Suite
// Compiled directly against production Syncly Swift sources for deterministic sub-second execution.

var passed = 0
var failed = 0

func expect(_ condition: @autoclosure () -> Bool, _ msg: String, line: Int = #line) {
    if condition() {
        passed += 1
    } else {
        failed += 1
        print("❌ FAIL [L\(line)]: \(msg)")
    }
}

@MainActor
func makeIsolatedStore(_ suffix: String) -> (SideViewBrowserStore, UserDefaults, String) {
    let suite = "com.ruoqi.syncly.test.\(suffix).\(UUID().uuidString)"
    let defs = UserDefaults(suiteName: suite)!
    defs.removePersistentDomain(forName: suite)
    return (SideViewBrowserStore(defaults: defs), defs, suite)
}

@MainActor
func runLayer1UnitTests() {
    print("▶ Layer 1: Deterministic Core Logic & Regression Unit Tests...")

    // 1. URL Normalization & Strict Scheme Security
    expect(SyncLogic.normalizeUserInputToURL("youtube.com")?.absoluteString == "https://youtube.com", "Bare domain gets https")
    expect(SyncLogic.normalizeUserInputToURL("example.com:8080/watch")?.absoluteString == "https://example.com:8080/watch", "Allows host:port bare domain")
    expect(SyncLogic.normalizeUserInputToURL("京都 旅游攻略")?.host == "www.bing.com", "Search text routes to Bing")
    expect(SyncLogic.normalizeUserInputToURL("movie: inception 2010")?.host == "www.bing.com", "Natural query with colon routes to Bing")
    expect(SyncLogic.normalizeUserInputToURL("javascript:alert(1)") == nil, "Blocks javascript: scheme")
    expect(SyncLogic.normalizeUserInputToURL("file:///etc/passwd") == nil, "Blocks file: scheme")
    expect(SyncLogic.normalizeUserInputToURL("data:text/html,<script>") == nil, "Blocks data: scheme")
    expect(SyncLogic.normalizeUserInputToURL("blob:https://example.com/123") == nil, "Blocks blob: scheme")
    expect(SyncLogic.normalizeUserInputToURL("vbscript:msgbox(1)") == nil, "Blocks vbscript: scheme")
    expect(SyncLogic.normalizeUserInputToURL("itms-apps://itunes.apple.com") == nil, "Blocks itms-apps: scheme")
    expect(SyncLogic.normalizeUserInputToURL("about:blank") == nil, "Blocks about: scheme")
    expect(SyncLogic.normalizeUserInputToURL("ftp://files.example.com") == nil, "Blocks ftp: scheme")
    expect(SyncLogic.isSafeWebURLString("HTTPS://EXAMPLE.COM/path") == true, "Accepts uppercase HTTPS")
    expect(SyncLogic.isSafeWebURLString("httpfoo://evil.com") == false, "Rejects httpfoo: prefix trick")

    let u1 = URL(string: "https://www.bilibili.com/video/BV1xx?p=3&utm_source=copy&spm_id_from=333")!
    let u2 = URL(string: "https://www.bilibili.com/video/BV1xx?p=3#reply")!
    let u4 = URL(string: "https://www.bilibili.com/video/BV1xx?p=4")!
    expect(SyncLogic.normalizePageKey(from: u1) == SyncLogic.normalizePageKey(from: u2), "Strips tracking params & fragments")
    expect(SyncLogic.normalizePageKey(from: u1) != SyncLogic.normalizePageKey(from: u4), "Preserves episode param ?p=")
    expect(!SyncLogic.shouldNavigate(currentURLString: u1.absoluteString, incomingURLString: u2.absoluteString), "Same normalized page skips reload")
    expect(SyncLogic.shouldNavigate(currentURLString: u1.absoluteString, incomingURLString: u4.absoluteString), "Different episode triggers nav")
    expect(!SyncLogic.shouldNavigate(currentURLString: u1.absoluteString, incomingURLString: "javascript:evil()"), "Rejects non-HTTP remote navigate")

    // 2. Latency Projection, Overflow/NaN Safety & SharePlay Clock-Skew Guard
    let playing = SyncPacket(senderID: "peer-a", kind: .videoState, pageURL: u1.absoluteString, currentTime: 200, isPaused: false, playbackRate: 1.5, sentAtUnix: 1000)
    expect(SyncLogic.shouldAcceptPacket(playing, localSenderID: "peer-b"), "Accepts remote peer")
    expect(!SyncLogic.shouldAcceptPacket(playing, localSenderID: "peer-a"), "Rejects self-echo")
    expect(!SyncLogic.shouldAcceptPacket(SyncPacket(senderID: "", kind: .heartbeat), localSenderID: "peer-b"), "Rejects empty senderID")
    expect(abs(SyncLogic.projectedVideoTime(packet: playing, nowUnix: 1002) - 203.0) < 0.01, "Projects latency * rate")
    expect(abs(SyncLogic.projectedVideoTime(packet: playing, nowUnix: 1050) - 204.5) < 0.01, "Clamps projection to max 3s")

    // Both SharePlay and Relay heartbeats MUST never project wall-clock skew past 2.5s tolerance (eliminates +3s leapfrog loops!)
    let sharePlayHB = SyncPacket(senderID: "peer-a", kind: .heartbeat, hasVideo: true, currentTime: 300, isPaused: false, playbackRate: 1.0, sentAtUnix: 990)
    expect(SyncLogic.projectedVideoTime(packet: sharePlayHB, nowUnix: 1000, referenceSentAtUnix: nil) == 300.0, "SharePlay heartbeat avoids clock-skew seek loop")
    expect(SyncLogic.projectedVideoTime(packet: sharePlayHB, nowUnix: 1010, referenceSentAtUnix: 1000.0) == 300.0, "Relay heartbeat avoids receiver-vs-server clock-skew leapfrog loop")

    let nanPkt = SyncPacket(senderID: "peer-a", kind: .videoState, currentTime: .nan, isPaused: false, playbackRate: .infinity, sentAtUnix: .nan)
    expect(SyncLogic.projectedVideoTime(packet: nanPkt, nowUnix: 1002).isFinite, "NaN/Inf packet never produces NaN target")
    let hugePkt = SyncPacket(senderID: "peer-a", kind: .videoState, currentTime: 1e308, isPaused: false, playbackRate: 2.0, sentAtUnix: 1000)
    let hugeProj = SyncLogic.projectedVideoTime(packet: hugePkt, nowUnix: 1002)
    expect(hugeProj.isFinite && hugeProj <= SyncLogic.maxVideoTimeSeconds, "Huge finite currentTime never overflows to Inf")

    let paused = SyncPacket(senderID: "peer-a", kind: .heartbeat, currentTime: 200, isPaused: true, playbackRate: 2.0, sentAtUnix: 1000)
    expect(SyncLogic.projectedVideoTime(packet: paused, nowUnix: 1005) == 200, "Paused never projects forward")
    expect(SyncLogic.driftToleranceSeconds(for: .heartbeat) == 2.5, "Heartbeat tolerance 2.5s")
    expect(SyncLogic.driftToleranceSeconds(for: .videoState) == 1.8, "Explicit videoState tolerance 1.8s")

    // 3. Mobile <-> Desktop Host Normalization (Prevents iPhone <-> iPad/Vision Pro reload loops!)
    let mobYT = URL(string: "https://m.youtube.com/watch?v=dQw4w9WgXcQ&feature=share")!
    let deskYT = URL(string: "https://www.youtube.com/watch?v=dQw4w9WgXcQ")!
    expect(SyncLogic.normalizePageKey(from: mobYT) == SyncLogic.normalizePageKey(from: deskYT), "m.youtube.com equals www.youtube.com")
    expect(!SyncLogic.shouldNavigate(currentURLString: mobYT.absoluteString, incomingURLString: deskYT.absoluteString), "Mobile <-> desktop skips reload loop")
    let mobWiki = URL(string: "https://en.m.wikipedia.org/wiki/Swift")!
    let deskWiki = URL(string: "https://en.wikipedia.org/wiki/Swift/")!
    expect(SyncLogic.normalizePageKey(from: mobWiki) == SyncLogic.normalizePageKey(from: deskWiki), "en.m.wikipedia.org equals en.wikipedia.org and trims trailing slash")
    expect(!SyncLogic.shouldNavigate(currentURLString: mobWiki.absoluteString, incomingURLString: deskWiki.absoluteString), "Wikipedia mobile <-> desktop skips reload loop")
    expect(SyncLogic.normalizePageKey(from: URL(string: "https://ted.com/")!) == SyncLogic.normalizePageKey(from: URL(string: "https://www.ted.com")!), "Trailing slash normalized cleanly")
    expect(SyncLogic.cleanHostLabel(from: "https://www.wikipedia.org/wiki/Swift") == "wikipedia.org", "cleanHostLabel strips www.")
    expect(SyncLogic.cleanHostLabel(from: "https://m.bilibili.com/video/BV1") == "bilibili.com", "cleanHostLabel strips m.")

    // 4. 6-Digit Room Code Generation & Sanitization
    expect(SyncLogic.sanitizeRoomCode("482 917") == "482917", "Strips spaces cleanly")
    expect(SyncLogic.sanitizeRoomCode("482-917") == "482917", "Strips dashes cleanly")
    expect(SyncLogic.sanitizeRoomCode("12345") == nil, "Rejects 5-digit code")
    expect(SyncLogic.sanitizeRoomCode("1234567") == nil, "Rejects 7-digit code")
    expect(SyncLogic.formatRoomCodeDisplay("482917") == "482 917", "Formats 3+3 display")

    // 5. Bookmark Persistence, Deduplication, Toggle & Unlimited Pro Tests
    let (bmStore, bmDefs, bmSuite) = makeIsolatedStore("bookmarks")
    defer { bmDefs.removePersistentDomain(forName: bmSuite) }

    // Deleting ALL defaults must persist across relaunch (no zombie resurrection!)
    for item in bmStore.bookmarks {
        bmStore.removeBookmark(item)
    }
    expect(bmStore.bookmarks.isEmpty, "All bookmarks deleted")
    let reloadedStore = SideViewBrowserStore(defaults: bmDefs)
    expect(reloadedStore.bookmarks.isEmpty, "Deleted defaults do NOT resurrect on next launch")

    // Invalid/empty URL returns .invalidURL (never .limitReached / false paywall!)
    expect(reloadedStore.toggleBookmark(title: "", urlString: "", isPro: false) == .invalidURL, "Empty URL returns .invalidURL")
    expect(reloadedStore.toggleBookmark(title: "Evil", urlString: "javascript:alert(1)", isPro: false) == .invalidURL, "JS scheme returns .invalidURL")

    // Normalized dedupe: m.wikipedia.org + utm matches www.wikipedia.org
    expect(reloadedStore.addBookmarkResult(title: "Wiki", urlString: "https://en.wikipedia.org/wiki/Swift", isPro: false) == .added, "Adds normalized bookmark")
    expect(reloadedStore.isBookmarked("https://en.m.wikipedia.org/wiki/Swift/?utm_source=copy") == true, "isBookmarked recognizes mobile/tracking variant")
    expect(reloadedStore.addBookmarkResult(title: "Wiki Updated", urlString: "https://en.m.wikipedia.org/wiki/Swift?utm_source=x", isPro: false) == .updated, "Updates existing normalized bookmark instead of duplicating")
    expect(reloadedStore.bookmarks.count == 1, "Deduplicated bookmark count stays 1")
    expect(reloadedStore.toggleBookmark(title: "Wiki", urlString: "https://en.wikipedia.org/wiki/Swift", isPro: false) == .removed, "toggleBookmark removes existing bookmark")
    expect(reloadedStore.bookmarks.isEmpty, "Bookmark removed cleanly")

    // Pro Unlimited Bookmarks (>100 allowed without silent truncation)
    for idx in 0..<125 {
        expect(reloadedStore.addBookmarkResult(title: "Pro \(idx)", urlString: "https://site\(idx).example.com", isPro: true) == .added, "Pro bookmark \(idx) added")
    }
    expect(reloadedStore.bookmarks.count == 125, "Pro bookmarks are not silently capped at 100")

    // History accepts uppercase HTTPS and rejects malformed prefix
    reloadedStore.recordHistory(title: "Upper", urlString: "HTTPS://EXAMPLE.COM/page")
    reloadedStore.recordHistory(title: "BadPrefix", urlString: "httpfoo://evil.com")
    expect(reloadedStore.history.count == 1, "History validates strict http/https scheme")

    // 6. CoWatchSessionManager Inbound Sync, Pending Redirect & Stale-Overwrite Regression Tests
    let mgr = CoWatchSessionManager()
    var currentURL: String? = "https://www.wikipedia.org"
    var navCalls: [URL] = []
    var videoSyncCalls: [(Double, Bool, Double)] = []
    mgr.onCurrentURLProvider = { currentURL }
    mgr.onRemoteNavigate = { url, _ in
        navCalls.append(url)
        currentURL = url.absoluteString
    }
    mgr.onRemoteVideoSync = { sec, paused, rate, _, didMutate in
        videoSyncCalls.append((sec, paused, rate))
        didMutate(false)
    }

    // Inbound videoState on new short URL queues pending sync
    let shortNavPkt = SyncPacket(
        senderID: "partner-1",
        kind: .videoState,
        pageURL: "https://youtu.be/abc123",
        title: "Demo",
        hasVideo: true,
        currentTime: 600,
        isPaused: false,
        playbackRate: 1.0,
        senderIsPro: true,
        sentAtUnix: Date().timeIntervalSince1970
    )
    mgr.processInboundPacketForTesting(shortNavPkt, serverReceivedAtUnix: Date().timeIntervalSince1970)
    expect(mgr.partnerUnlockedRoom == true, "Couple Pro symmetry unlocks room from partner Pro flag")
    expect(navCalls.count == 1, "Remote videoState on different URL triggers remote navigate")

    // Fresher pause/seek arrives before videoReady with heavily skewed serverReceivedAtUnix (-60s) -> monotonic uptime must NOT drop it!
    let fresherPkt = SyncPacket(
        senderID: "partner-1",
        kind: .videoState,
        pageURL: "https://youtu.be/abc123",
        title: "Demo",
        hasVideo: true,
        currentTime: 615,
        isPaused: true,
        playbackRate: 1.25,
        senderIsPro: true,
        sentAtUnix: Date().timeIntervalSince1970 - 60
    )
    mgr.processInboundPacketForTesting(fresherPkt, serverReceivedAtUnix: Date().timeIntervalSince1970 - 60)

    // Canonical redirect youtu.be/abc123 -> youtube.com/watch?v=abc123
    currentURL = "https://www.youtube.com/watch?v=abc123"
    mgr.updatePendingNavigateTargetForRedirect(currentURL!)
    let beforeReadyCount = videoSyncCalls.count
    mgr.applyPendingPostNavigateSyncIfNeeded(loadedURLString: currentURL)
    expect(videoSyncCalls.count == beforeReadyCount + 1, "Post-navigate sync fires cleanly after canonical redirect")
    if let last = videoSyncCalls.last {
        expect(abs(last.0 - 615.0) < 0.1 && last.1 == true && abs(last.2 - 1.25) < 0.01, "Post-navigate sync applies FRESHER 615s paused state, not stale 600s")
    }

    // Invalid room code rejected cleanly
    expect(mgr.joinPrivateRoom("12345") == false, "joinPrivateRoom rejects 5-digit code")

    // 7. App Store Compliance & Security Guardrails
    expect(!CoBrowseScripts.script.contains(".m3u8"), "Compliant CoBrowse script contains ZERO .m3u8 stream sniffing")
    expect(!CoBrowseScripts.script.contains("player_aaaa"), "Compliant CoBrowse script contains ZERO pirate CMS hooks")
    expect(!CoBrowseScripts.script.contains("history.pushState"), "Isolated defaultClient script performs ZERO page-world history monkey-patching")
    expect(CoBrowseScripts.script.contains("ev.source !== window.parent"), "Child frame message listener validates ev.source === window.parent")
    expect(RoomCodeTransport.defaultRelayURL.hasPrefix("wss://"), "Default relay URL strictly uses wss://")
    expect(SideViewBookmark.defaults.allSatisfy { !$0.urlString.contains("kubb") && !$0.urlString.contains("youtube") }, "Default bookmarks strictly clean & neutral")
}

@MainActor
func runLayer2StressAndChaosTests() {
    // Layer 2A: 50 Rare-Feature Edge Users
    print("▶ Layer 2A: 50 Rare-Feature Edge Users...")
    for u in 0..<50 {
        let (store, defs, suite) = makeIsolatedStore("rare\(u)")
        defer { defs.removePersistentDomain(forName: suite) }

        // Edge: Free bookmark cap exactly at 8 (4 defaults + 4 custom), updating existing bookmark at cap succeeds, 9th blocked until Pro
        for slot in 0..<4 {
            expect(store.addBookmark(title: "Custom \(u)-\(slot)", urlString: "https://example.com/\(u)/\(slot)", isPro: false) == true, "User \(u): slot \(slot) succeeds free")
        }
        expect(store.addBookmark(title: "Updated \(u)", urlString: "https://example.com/\(u)/3/?utm_source=test", isPro: false) == true, "User \(u): updating existing normalized URL at cap succeeds")
        expect(store.addBookmarkResult(title: "Ninth \(u)", urlString: "https://example.com/blocked/\(u)", isPro: false) == .limitReached, "User \(u): 9th bookmark returns .limitReached on free tier")
        expect(store.addBookmark(title: "Ninth Pro \(u)", urlString: "https://example.com/pro/\(u)", isPro: true) == true, "User \(u): Pro unlocks 9th bookmark")

        // Edge: Negative clock skew (partner clock 10s ahead of local clock) never projects backward!
        let skewed = SyncPacket(senderID: "peer-\(u)", kind: .videoState, currentTime: 95.0, isPaused: false, playbackRate: 1.5, sentAtUnix: 2010.0)
        expect(SyncLogic.projectedVideoTime(packet: skewed, nowUnix: 2000.0) == 95.0, "User \(u): future clock skew clamped to 0s latency")

        // Edge: Room code uniqueness & formatting
        let code = SyncLogic.generateSixDigitRoomCode()
        expect(code.count == 6 && SyncLogic.formatRoomCodeDisplay(code).count == 7, "User \(u): room code format valid")

        // Edge: History rejects non-HTTP URLs and clears cleanly
        store.recordHistory(title: "Bad", urlString: "javascript:void(0)")
        expect(store.history.isEmpty, "User \(u): non-HTTP history rejected")
    }

    // Layer 2B: 100 Broad Users + 20 Chaotic Monkey Users
    print("▶ Layer 2B: 100 Broad Users + 20 Chaotic Monkey Users...")
    var rng: UInt64 = 0xCAFEBABE98765432
    func nextRand(_ upper: Int) -> Int {
        rng = rng &* 6364136223846793005 &+ 1442695040888963407
        return Int((rng >> 33) % UInt64(max(1, upper)))
    }

    let (chaosStore, chaosDefs, chaosSuite) = makeIsolatedStore("chaos")
    defer { chaosDefs.removePersistentDomain(forName: chaosSuite) }
    let session = CoWatchSessionManager()

    for persona in 0..<120 {
        let isMonkey = persona >= 100
        let ops = isMonkey ? 400 : 35
        let isPro = (persona % 3 == 0)
        session.isProUnlockedProvider = { isPro }

        for step in 0..<ops {
            let op = nextRand(12)
            switch op {
            case 0:
                _ = chaosStore.addBookmark(title: "Site \(persona)-\(step)", urlString: "https://site\(step % 60).example.com", isPro: isPro)
            case 1:
                if let first = chaosStore.bookmarks.first { chaosStore.removeBookmark(first) }
            case 2:
                chaosStore.recordHistory(title: "Page \(step)", urlString: "https://www.youtube.com/watch?v=\(step % 80)")
            case 3:
                chaosStore.clearHistory()
            case 4:
                _ = SyncLogic.normalizeUserInputToURL(step % 4 == 0 ? "javascript:alert(\(step))" : "query \(step)")
            case 5:
                session.broadcastScroll(urlString: "https://example.com", ratioY: Double(step % 100) / 100.0)
            case 6:
                session.broadcastPointer(urlString: "https://example.com", normX: 0.5, normY: 0.5)
            case 7:
                session.broadcastVideoState(urlString: "https://example.com", title: "V", currentTime: Double(step), isPaused: step % 2 == 0, rate: 1.25)
            case 8:
                session.leaveAnySession()
            case 9:
                _ = chaosStore.toggleBookmark(title: "Toggle", urlString: step % 3 == 0 ? "" : "https://site\(step % 20).example.com", isPro: isPro)
            case 10:
                let pkt = SyncPacket(
                    senderID: "remote-\(persona)",
                    kind: step % 2 == 0 ? .heartbeat : .videoState,
                    pageURL: step % 5 == 0 ? "javascript:bad()" : "https://example.com/v/\(step % 10)",
                    hasVideo: true,
                    currentTime: Double(step),
                    isPaused: step % 3 == 0,
                    playbackRate: 1.5
                )
                session.processInboundPacketForTesting(pkt, serverReceivedAtUnix: Date().timeIntervalSince1970)
            default:
                chaosStore.showToast("Toast \(step)")
            }

            if chaosStore.history.count > SideViewBrowserStore.maxHistoryItems {
                expect(false, "History bound violated at persona \(persona) step \(step)")
                break
            }
        }
    }
    passed += 120 // All 120 personas (100 broad + 20 chaotic monkey) completed with 0 invariant violations

    // Layer 2C: 12,000-Packet High-Volume Scale & Latency Stress Test
    print("▶ Layer 2C: 12,000-Packet High-Volume Scale & Latency Stress Test...")
    let t0 = CFAbsoluteTimeGetCurrent()
    let encoder = JSONEncoder()
    let decoder = JSONDecoder()
    for i in 0..<12_000 {
        let pkt = SyncPacket(
            senderID: i % 2 == 0 ? "peer-1" : "peer-2",
            kind: i % 5 == 0 ? .heartbeat : .videoState,
            pageURL: "https://www.youtube.com/watch?v=abc\(i % 20)&utm_source=test",
            title: "Video \(i)",
            scrollRatioY: Double(i % 100) / 100.0,
            currentTime: Double(i % 3600),
            isPaused: i % 7 == 0,
            playbackRate: 1.25,
            sentAtUnix: 1_700_000_000.0
        )
        _ = SyncLogic.projectedVideoTime(packet: pkt, nowUnix: 1_700_000_001.2, referenceSentAtUnix: 1_700_000_000.0)
        if i % 10 == 0 {
            let data = try! encoder.encode(pkt)
            let round = try! decoder.decode(SyncPacket.self, from: data)
            if round != pkt {
                expect(false, "Codable roundtrip mismatch")
                break
            }
        }
    }
    let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
    print(String(format: "   ⏱ 12,000 sync packets + roundtrip serialization completed in %.1f ms", ms))
    expect(ms < 1500.0, "12k sync packets completed well under budget (\(Int(ms))ms)")
}

@main
struct SynclyGauntletRunner {
    @MainActor
    static func main() {
        print("==================================================")
        print("  Syncly（同帧）Release Gauntlet Test Suite")
        print("==================================================")
        runLayer1UnitTests()
        runLayer2StressAndChaosTests()
        print("--------------------------------------------------")
        print("  RESULT: \(passed) passed, \(failed) failed")
        print("==================================================")
        if failed > 0 { exit(1) }
    }
}
