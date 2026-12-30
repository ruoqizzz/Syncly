import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
#if canImport(GroupActivities)
import GroupActivities
#endif

#if canImport(GroupActivities) && canImport(UIKit)
/// Native Apple SharePlay invitation sheet (`GroupActivitySharingController`) for starting SharePlay
/// via FaceTime or Messages even when the user isn't currently on an active FaceTime call (HIG & Guideline 2.1).
@available(iOS 16.0, visionOS 1.0, *)
struct SharePlaySharingSheet: UIViewControllerRepresentable {
    let activity: SideViewGroupActivity

    func makeUIViewController(context: Context) -> UIViewController {
        do {
            return try GroupActivitySharingController(activity)
        } catch {
            let fallback = UIAlertController(
                title: L10n.tr("FaceTime SharePlay", en: "FaceTime SharePlay"),
                message: L10n.tr(
                    "请先接通 FaceTime 通话，或使用「6 位私密房间码」立即同看。",
                    en: "Start a FaceTime call first, or use a 6-Digit Room Code to sync immediately."
                ),
                preferredStyle: .alert
            )
            fallback.addAction(UIAlertAction(title: L10n.tr("好", en: "OK"), style: .default))
            return fallback
        }
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}
}
#endif

/// Unified SharePlay + 6-Digit Private Room Code sheet shared across iPhone, iPad, and Vision Pro.
struct CoWatchHubSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var session: CoWatchSessionManager
    @ObservedObject var entitlements: EntitlementStore
    let currentURL: String?
    let currentTitle: String
    var onOpenPaywall: () -> Void

    @State private var joinCodeInput: String = ""
    @State private var copiedRoomCode: Bool = false
    @State private var pasteErrorHint: String? = nil
    @FocusState private var isJoinCodeFocused: Bool
    #if DEBUG
    @State private var showAdvancedRelay: Bool = false
    @State private var relayDraft: String = ""
    #endif

    private static let privacyURL = URL(string: "https://ruoqizzz.github.io/Syncly/privacy.html")!
    private static let supportURL = URL(string: "https://ruoqizzz.github.io/Syncly/support.html")!

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    // Active / Connecting / Failed Room Status Banner (Room code NEVER vanishes mid-handshake!)
                    if session.isRoomPanelVisible {
                        Section {
                            VStack(alignment: .leading, spacing: 14) {
                                statusHeaderView

                                if let code = activeDisplayedRoomCode {
                                    roomCodeActionRow(code: code)
                                }

                                if let rem = session.freeRoomRemainingSeconds, !session.isRoomUnlimited {
                                    Text(L10n.tr(
                                        "免费体验剩余：\(SyncLogic.formatDuration(Double(rem)))（一人升级 Pro 双方即享无限时长）",
                                        en: "Free session remaining: \(SyncLogic.formatDuration(Double(rem))) (One Pro unlocks unlimited time for both)"
                                    ))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                } else if session.partnerUnlockedRoom && !entitlements.isProUnlocked {
                                    Label(
                                        L10n.tr("对方 Pro 已为本房间解锁无限时长", en: "Partner's Pro unlocked unlimited time for this room"),
                                        systemImage: "crown.fill"
                                    )
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(SideViewTheme.accentAmberText)
                                }

                                HStack(spacing: 12) {
                                    if session.isSyncActive {
                                        Button {
                                            session.requestImmediateAlignment()
                                            dismiss()
                                        } label: {
                                            Label(
                                                L10n.tr("一键对齐对方此刻", en: "Align to Partner Now"),
                                                systemImage: "arrow.triangle.2.circlepath"
                                            )
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(SideViewTheme.onGoldInk)
                                        .frame(maxWidth: .infinity, minHeight: 44)
                                        .background(SideViewTheme.brandGold, in: RoundedRectangle(cornerRadius: 12))
                                        .visionSheetHoverEffect(cornerRadius: 12)
                                        }
                                        .buttonStyle(.plain)
                                    } else if isRoomFailed {
                                        Button {
                                            session.retryRoomConnection()
                                        } label: {
                                            Label(
                                                L10n.tr("重试连接", en: "Retry Connection"),
                                                systemImage: "arrow.clockwise"
                                            )
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(SideViewTheme.onGoldInk)
                                            .frame(maxWidth: .infinity, minHeight: 44)
                                            .background(SideViewTheme.brandGold, in: RoundedRectangle(cornerRadius: 12))
                                            .visionSheetHoverEffect(cornerRadius: 12)
                                        }
                                        .buttonStyle(.plain)
                                    }

                                    Button(role: .destructive) {
                                        session.leaveAnySession()
                                    } label: {
                                        Text(L10n.tr("退出", en: "Leave"))
                                            .frame(minWidth: 68, minHeight: 44)
                                    }
                                    .buttonStyle(.bordered)
                                }
                            }
                            .padding(.vertical, 6)
                        } header: {
                            Text(L10n.tr("当前同看状态", en: "Active Session"))
                        }
                        .id("activeSession")
                    }

                    // Engine A: Native Apple FaceTime SharePlay (Always Free!)
                    Section {
                        Button {
                            dismiss()
                            session.toggleSharePlay(currentURL: currentURL, title: currentTitle)
                        } label: {
                            HStack(spacing: 14) {
                                Image(systemName: "shareplay")
                                    .font(.title2)
                                    .foregroundStyle(SideViewTheme.accentEmeraldText)
                                    .frame(width: 36)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(L10n.tr("FaceTime SharePlay 同看", en: "FaceTime SharePlay"))
                                        .font(.headline)
                                        .foregroundStyle(.primary)
                                    Text(L10n.tr(
                                        "永久免费 · 零服务器加密直连 · Vision Pro 支持并排空间影院",
                                        en: "Always free · End-to-end encrypted via Apple · Side-by-Side on Vision Pro"
                                    ))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 6)
                        }
                    } header: {
                        Text(L10n.tr("方式一 · 苹果原生 FaceTime", en: "Option 1 · Apple FaceTime"))
                    }

                    // Engine B: 6-Digit Private Room Code (hidden while a room is actively connected/connecting
                    // to prevent accidental second taps from destroying a shared code!)
                    if !isRoomActiveOrConnecting {
                        Section {
                            Button {
                                isJoinCodeFocused = false
                                pasteErrorHint = nil
                                copiedRoomCode = false
                                _ = session.createPrivateRoom()
                                withAnimation {
                                    proxy.scrollTo("activeSession", anchor: .top)
                                }
                            } label: {
                                HStack(spacing: 14) {
                                    Image(systemName: "plus.circle.fill")
                                        .font(.title2)
                                        .foregroundStyle(SideViewTheme.syncPink)
                                        .frame(width: 36)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(L10n.tr("创建 6 位私密房间码", en: "Create 6-Digit Room Code"))
                                            .font(.headline)
                                            .foregroundStyle(.primary)
                                        Text(
                                            entitlements.isProUnlocked
                                                ? L10n.tr("Pro 无限时长 · 语音通话也能实时同步", en: "Pro unlimited · Sync while talking on any voice call")
                                                : L10n.tr("免费体验 20 分钟/次 · 语音通话也能实时同步", en: "Free 20-min trial · Sync while talking on any voice call")
                                        )
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.vertical, 6)
                            }

                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 8) {
                                    TextField(
                                        L10n.tr("输入 6 位房间码", en: "Enter 6-digit code"),
                                        text: Binding(
                                            get: { joinCodeInput },
                                            set: { next in
                                                let filtered = String(next.filter { $0.isNumber }.prefix(6))
                                                joinCodeInput = filtered
                                                pasteErrorHint = nil
                                            }
                                        )
                                    )
                                    .focused($isJoinCodeFocused)
                                    #if os(iOS)
                                    .keyboardType(.numberPad)
                                    #endif
                                    .submitLabel(.join)
                                    .font(.body.monospacedDigit())
                                    .frame(minHeight: 44)
                                    .onSubmit {
                                        submitJoinCode()
                                    }

                                    PasteButton(payloadType: String.self) { items in
                                        if let first = items.first, let clean = SyncLogic.sanitizeRoomCode(first) {
                                            joinCodeInput = clean
                                            pasteErrorHint = nil
                                        } else {
                                            pasteErrorHint = L10n.tr("剪贴板中未找到 6 位数字房间码", en: "No 6-digit code found on clipboard.")
                                        }
                                    }
                                    .labelStyle(.iconOnly)
                                    .accessibilityLabel(L10n.tr("粘贴房间码", en: "Paste room code"))

                                    let isValid = SyncLogic.sanitizeRoomCode(joinCodeInput) != nil
                                    Button {
                                        submitJoinCode()
                                    } label: {
                                        Text(L10n.tr("加入", en: "Join"))
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(isValid ? Color.white : Color.secondary)
                                            .frame(minWidth: 56, minHeight: 44)
                                            .padding(.horizontal, 8)
                                            .background(
                                                isValid ? SideViewTheme.syncPink : Color.secondary.opacity(0.18),
                                                in: RoundedRectangle(cornerRadius: 10)
                                            )
                                            .contentShape(Rectangle())
                                            .visionSheetHoverEffect(cornerRadius: 10)
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(!isValid)
                                }

                                if let hint = pasteErrorHint {
                                    Text(hint)
                                        .font(.caption2)
                                        .foregroundStyle(SideViewTheme.accentAmberText)
                                }
                            }
                        } header: {
                            Text(L10n.tr("方式二 · 6 位私密房间码（免 FaceTime）", en: "Option 2 · 6-Digit Private Room (No FaceTime Needed)"))
                        } footer: {
                            Text(L10n.tr(
                                "房间码仅供两人临时同步网页与播放进度，无账号、无聊天、闲置后自动销毁。",
                                en: "Temporary room codes sync only your page and playback state for two people. Zero accounts, zero chat, auto-destroyed when idle."
                            ))
                        }
                    }

                    // Pro upgrade row
                    if !entitlements.isProUnlocked {
                        Section {
                            Button {
                                onOpenPaywall()
                            } label: {
                                HStack {
                                    Label(
                                        L10n.tr("升级 Syncly Pro 永久版", en: "Upgrade to Syncly Pro"),
                                        systemImage: "crown.fill"
                                    )
                                    .foregroundStyle(SideViewTheme.accentAmberText)
                                    Spacer()
                                    if let price = entitlements.localizedPrice {
                                        Text(price)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .frame(minHeight: 44)
                            }
                        }
                    }

                    // Privacy & Support links (App Store Guideline 1.5 & 5.1.1 transparency)
                    Section {
                        Link(destination: Self.privacyURL) {
                            Label(L10n.tr("隐私政策", en: "Privacy Policy"), systemImage: "hand.raised.fill")
                        }
                        Link(destination: Self.supportURL) {
                            Label(L10n.tr("技术支持与帮助", en: "Support & FAQ"), systemImage: "questionmark.circle")
                        }
                    }

                    #if DEBUG
                    Section {
                        DisclosureGroup("Developer Relay Override (DEBUG)", isExpanded: $showAdvancedRelay) {
                            TextField("wss://syncly-relay.syncly-relay.workers.dev", text: $relayDraft)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .font(.caption.monospaced())
                            Button("Save Relay URL") {
                                session.roomTransport.updateRelayBaseURL(relayDraft)
                                session.onToast?("Saved DEBUG relay URL")
                            }
                        }
                    }
                    #endif
                }
                #if os(iOS)
                .scrollDismissesKeyboard(.interactively)
                #endif
            }
            .navigationTitle(L10n.tr("Syncly 同帧", en: "Syncly Co-Watch"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("关闭", en: "Close")) { dismiss() }
                }
                #if os(iOS)
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button(L10n.tr("完成", en: "Done")) {
                        isJoinCodeFocused = false
                    }
                }
                #endif
            }
            #if DEBUG
            .onAppear {
                relayDraft = session.roomTransport.relayBaseURLString
            }
            #endif
        }
    }

    private func submitJoinCode() {
        isJoinCodeFocused = false
        if session.joinPrivateRoom(joinCodeInput) {
            joinCodeInput = ""
            dismiss()
        }
    }

    private var isRoomFailed: Bool {
        if case .roomFailed = session.mode { return true }
        return false
    }

    private var isRoomActiveOrConnecting: Bool {
        switch session.mode {
        case .roomCode, .roomConnecting: return true
        case .none, .sharePlay, .roomFailed: return false
        }
    }

    private var activeDisplayedRoomCode: String? {
        switch session.mode {
        case .roomCode(let code, _), .roomConnecting(let code, _):
            return code
        case .roomFailed(let code, _):
            return code
        case .none, .sharePlay:
            return nil
        }
    }

    @ViewBuilder
    private var statusHeaderView: some View {
        switch session.mode {
        case .sharePlay(let count):
            Label(
                L10n.tr("FaceTime SharePlay 同看中（\(count) 人）", en: "FaceTime SharePlay Active (\(count))"),
                systemImage: "shareplay"
            )
            .font(.headline)
            .foregroundStyle(SideViewTheme.accentEmeraldText)
        case .roomConnecting(_, let attempt):
            HStack(spacing: 8) {
                ProgressView()
                Text(
                    attempt == 0
                        ? L10n.tr("正在连接私密房间…", en: "Connecting private room…")
                        : L10n.tr("网络波动，正在自动重连（第 \(attempt) 次）…", en: "Reconnecting (attempt \(attempt))…")
                )
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
        case .roomCode(_, let peers):
            Text(
                peers >= 2
                    ? L10n.tr("私密房间已连接（\(peers) 人同看中）", en: "Private Room Connected (\(peers) watching)")
                    : L10n.tr("房间已就绪 · 发给对方输入房间码即可同看", en: "Room Ready · Share code for your partner to join")
            )
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
        case .roomFailed(_, let reason):
            Label(reason, systemImage: "wifi.exclamationmark")
                .font(.caption.weight(.medium))
                .foregroundStyle(SideViewTheme.accentAmberText)
        case .none:
            EmptyView()
        }
    }

    private func roomCodeActionRow(code: String) -> some View {
        let formatted = SyncLogic.formatRoomCodeDisplay(code)
        let shareMessage = L10n.tr(
            "加入我的 Syncly 同帧房间，房间码：\(formatted)",
            en: "Join my Syncly Co-Watch room with code: \(formatted)"
        )
        return VStack(alignment: .leading, spacing: 10) {
            Text(formatted)
                .font(.title.weight(.bold).monospaced())
                .foregroundStyle(SideViewTheme.accentAmberText)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .accessibilityLabel(code.map(String.init).joined(separator: " "))

            HStack(spacing: 10) {
                Button {
                    #if canImport(UIKit)
                    UIPasteboard.general.string = code
                    #if os(iOS)
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    #endif
                    #endif
                    copiedRoomCode = true
                    Task {
                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                        copiedRoomCode = false
                    }
                } label: {
                    Label(
                        copiedRoomCode
                            ? L10n.tr("已复制", en: "Copied")
                            : L10n.tr("复制", en: "Copy"),
                        systemImage: copiedRoomCode ? "checkmark" : "doc.on.doc"
                    )
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.bordered)
                .tint(copiedRoomCode ? SideViewTheme.accentEmeraldText : nil)
                .accessibilityLabel(L10n.tr("复制房间码", en: "Copy room code"))

                ShareLink(item: shareMessage) {
                    Label(L10n.tr("分享", en: "Share"), systemImage: "square.and.arrow.up")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.bordered)
                .accessibilityLabel(L10n.tr("分享房间码", en: "Share room code"))
            }
        }
    }
}

/// Clean StoreKit 2 lifetime Pro paywall (strictly dynamic `product.displayPrice`, zero hardcoded prices,
/// disabled purchase button until StoreKit returns a live price, zero third-party trademarks).
struct ProPaywallSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var entitlements: EntitlementStore

    private static let privacyURL = URL(string: "https://ruoqizzz.github.io/Syncly/privacy.html")!
    private static let supportURL = URL(string: "https://ruoqizzz.github.io/Syncly/support.html")!

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    Image(systemName: "sparkles.tv.fill")
                        .font(.system(size: 54))
                        .foregroundStyle(
                            LinearGradient(
                                colors: [SideViewTheme.brandGold, SideViewTheme.brandAmber],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .accessibilityHidden(true)
                        .padding(.top, 12)

                    VStack(spacing: 8) {
                        Text(L10n.tr("Syncly Pro 永久买断", en: "Syncly Pro Lifetime"))
                            .font(.title.bold())
                        Text(L10n.tr(
                            "一次买断，无自动续费 · 永久解锁全端 Pro 权益",
                            en: "One-time purchase, no subscription · Unlock Pro forever"
                        ))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    }

                    // Prominent Couple-Pro symmetry trust pill
                    Label(
                        L10n.tr("一人升级，私密房间双方均享无限时长", en: "One Pro unlocks unlimited rooms for both partners"),
                        systemImage: "heart.fill"
                    )
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(SideViewTheme.accentAmberText)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(SideViewTheme.brandGold.opacity(0.14), in: Capsule())

                    VStack(alignment: .leading, spacing: 14) {
                        proRow(
                            icon: "infinity",
                            title: L10n.tr("6 位私密房间码无限时长", en: "Unlimited 6-Digit Private Rooms"),
                            detail: L10n.tr("语音连麦 / 电话通话不限时实时同步，一人 Pro 双方通用", en: "Watch together over any voice call with no 20-min cap — shared with your partner")
                        )
                        proRow(
                            icon: "gauge.with.needle.fill",
                            title: L10n.tr("全档位倍速同步（0.75x ~ 2.0x）", en: "Synced Playback Speed (0.75x – 2.0x)"),
                            detail: L10n.tr("倍速调节丝滑同步，声音画面不漂移", en: "Smooth synced playback speed without audio drift")
                        )
                        proRow(
                            icon: "star.fill",
                            title: L10n.tr("无限自定义收藏", en: "Unlimited Bookmarks"),
                            detail: L10n.tr("突破免费 8 个收藏上限，常逛网站一键直达", en: "Go beyond the 8 free bookmarks limit for one-tap access")
                        )
                        proRow(
                            icon: "person.2.fill",
                            title: L10n.tr("支持 Apple 家庭共享", en: "Apple Family Sharing"),
                            detail: L10n.tr("iPhone、iPad、Vision Pro 三端通用", en: "Works across iPhone, iPad, and Apple Vision Pro")
                        )
                    }
                    .padding(20)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))

                    if entitlements.isProUnlocked {
                        VStack(spacing: 14) {
                            Label(
                                L10n.tr("你已拥有 Syncly Pro 永久权益", en: "You own Syncly Pro Lifetime"),
                                systemImage: "checkmark.seal.fill"
                            )
                            .font(.headline)
                            .foregroundStyle(SideViewTheme.accentEmeraldText)

                            Button {
                                dismiss()
                            } label: {
                                Text(L10n.tr("开始使用", en: "Done"))
                                    .font(.headline)
                                    .foregroundStyle(SideViewTheme.onGoldInk)
                                    .frame(maxWidth: .infinity, minHeight: 50)
                                    .background(SideViewTheme.brandGold, in: RoundedRectangle(cornerRadius: 14))
                                    .visionSheetHoverEffect(cornerRadius: 14)
                            }
                            .buttonStyle(.plain)
                        }
                    } else if let price = entitlements.localizedPrice {
                        Button {
                            Task { await entitlements.purchasePro() }
                        } label: {
                            HStack(spacing: 8) {
                                if entitlements.isPurchasing {
                                    ProgressView().tint(SideViewTheme.onGoldInk)
                                } else {
                                    Text(L10n.tr("永久解锁 Pro · \(price)", en: "Unlock Pro Forever · \(price)"))
                                        .font(.headline)
                                        .foregroundStyle(SideViewTheme.onGoldInk)
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .background(SideViewTheme.brandGold, in: RoundedRectangle(cornerRadius: 14))
                            .visionSheetHoverEffect(cornerRadius: 14)
                        }
                        .buttonStyle(.plain)
                        .disabled(entitlements.isPurchasing)
                    } else {
                        // Guideline 3.1.2: NEVER show an enabled buy CTA without a live localized StoreKit price.
                        Button {
                            Task { await entitlements.loadProductsAndReconcile() }
                        } label: {
                            HStack(spacing: 10) {
                                if entitlements.isLoadingProduct {
                                    ProgressView()
                                    Text(L10n.tr("正在从 App Store 获取价格…", en: "Loading price from App Store…"))
                                        .font(.subheadline.weight(.medium))
                                } else {
                                    Image(systemName: "arrow.clockwise")
                                    Text(L10n.tr("未能获取价格 · 点击重试", en: "Price unavailable · Tap to retry"))
                                        .font(.subheadline.weight(.semibold))
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                            .visionSheetHoverEffect(cornerRadius: 14)
                        }
                        .buttonStyle(.plain)
                        .disabled(entitlements.isLoadingProduct)
                    }

                    VStack(spacing: 6) {
                        Button {
                            Task { await entitlements.restorePurchases() }
                        } label: {
                            HStack(spacing: 6) {
                                if entitlements.isPurchasing {
                                    ProgressView().controlSize(.small)
                                }
                                Text(L10n.tr("恢复已购项目", en: "Restore Purchases"))
                            }
                        }
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(minHeight: 44)
                        .disabled(entitlements.isPurchasing)

                        Text(L10n.tr("提示：FaceTime SharePlay 永久免费使用", en: "Note: FaceTime SharePlay is always free"))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }

                    if let status = entitlements.statusMessage {
                        Text(status)
                            .font(.footnote)
                            .foregroundStyle(SideViewTheme.accentAmberText)
                            .multilineTextAlignment(.center)
                    }

                    HStack(spacing: 18) {
                        Link(L10n.tr("隐私政策", en: "Privacy Policy"), destination: Self.privacyURL)
                        Text("·").foregroundStyle(.tertiary)
                        Link(L10n.tr("技术支持", en: "Support"), destination: Self.supportURL)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
                }
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
                .padding(24)
            }
            .navigationTitle(L10n.tr("升级 Pro", en: "Upgrade to Pro"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("关闭", en: "Close")) { dismiss() }
                }
            }
            .onAppear {
                entitlements.clearStatusMessage()
            }
            .task {
                if entitlements.localizedPrice == nil {
                    await entitlements.loadProductsAndReconcile()
                }
            }
        }
    }

    private func proRow(icon: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(SideViewTheme.accentAmberText)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private extension View {
    @ViewBuilder
    func visionSheetHoverEffect(cornerRadius: CGFloat) -> some View {
        #if os(visionOS)
        self
            .contentShape(.hoverEffect, RoundedRectangle(cornerRadius: cornerRadius))
            .hoverEffect()
        #else
        self
        #endif
    }
}
