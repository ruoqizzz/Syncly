import SwiftUI
#if canImport(UIKit)
import UIKit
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
    #if DEBUG
    @State private var showAdvancedRelay: Bool = false
    @State private var relayDraft: String = ""
    #endif

    private static let privacyURL = URL(string: "https://ruoqizzz.github.io/Syncly/privacy.html")!
    private static let supportURL = URL(string: "https://ruoqizzz.github.io/Syncly/support.html")!

    var body: some View {
        NavigationStack {
            List {
                // Active / Connecting / Failed Room Status Banner (Room code NEVER vanishes mid-handshake!)
                if session.isRoomPanelVisible || isRoomFailed {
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
                                    }
                                    .buttonStyle(.plain)
                                }

                                Button(role: .destructive) {
                                    session.leaveAnySession()
                                } label: {
                                    Text(L10n.tr("退出", en: "Leave"))
                                        .frame(minWidth: 64, minHeight: 44)
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                        .padding(.vertical, 6)
                    } header: {
                        Text(L10n.tr("当前同看状态", en: "Active Session"))
                    }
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

                // Engine B: 6-Digit Private Room Code (Works with WeChat Voice / Phone Call!)
                Section {
                    Button {
                        _ = session.createPrivateRoom()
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
                                        ? L10n.tr("Pro 无限时长 · 语音连麦也能实时同步", en: "Pro unlimited · Sync while talking on any voice call")
                                        : L10n.tr("免费体验 20 分钟/次 · 语音连麦也能实时同步", en: "Free 20-min trial · Sync while talking on any voice call")
                                )
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 6)
                    }

                    HStack(spacing: 8) {
                        TextField(
                            L10n.tr("输入 6 位房间码", en: "Enter 6-digit code"),
                            text: $joinCodeInput
                        )
                        #if os(iOS)
                        .keyboardType(.numberPad)
                        #endif
                        .font(.body.monospacedDigit())
                        .frame(minHeight: 44)

                        PasteButton(payloadType: String.self) { items in
                            if let first = items.first, let clean = SyncLogic.sanitizeRoomCode(first) {
                                joinCodeInput = clean
                            }
                        }
                        .labelStyle(.iconOnly)
                        .accessibilityLabel(L10n.tr("粘贴房间码", en: "Paste room code"))

                        Button {
                            if session.joinPrivateRoom(joinCodeInput) {
                                joinCodeInput = ""
                                dismiss()
                            }
                        } label: {
                            Text(L10n.tr("加入", en: "Join"))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(minWidth: 56, minHeight: 44)
                                .padding(.horizontal, 8)
                                .background(
                                    SyncLogic.sanitizeRoomCode(joinCodeInput) == nil
                                        ? Color.secondary.opacity(0.35)
                                        : SideViewTheme.syncPink,
                                    in: RoundedRectangle(cornerRadius: 10)
                                )
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(SyncLogic.sanitizeRoomCode(joinCodeInput) == nil)
                    }
                } header: {
                    Text(L10n.tr("方式二 · 6 位私密房间码（免 FaceTime）", en: "Option 2 · 6-Digit Private Room (No FaceTime Needed)"))
                } footer: {
                    Text(L10n.tr(
                        "房间码仅供两人临时同步网页与播放进度，无账号、无聊天、闲置后自动销毁。",
                        en: "Temporary room codes sync only your page and playback state. Zero accounts, zero chat, auto-destroyed when idle."
                    ))
                }

                // Pro upgrade row
                if !entitlements.isProUnlocked {
                    Section {
                        Button {
                            dismiss()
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
                        TextField("wss://relay.syncly.app", text: $relayDraft)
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
            .navigationTitle(L10n.tr("Syncly 同帧同看", en: "Syncly Co-Watch"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("关闭", en: "Close")) { dismiss() }
                }
            }
            #if DEBUG
            .onAppear {
                relayDraft = session.roomTransport.relayBaseURLString
            }
            #endif
        }
    }

    private var isRoomFailed: Bool {
        if case .failed = session.roomTransport.state { return true }
        return false
    }

    private var activeDisplayedRoomCode: String? {
        switch session.mode {
        case .roomCode(let code, _), .roomConnecting(let code, _):
            return code
        case .none:
            if case .failed(let code, _) = session.roomTransport.state { return code }
            return nil
        case .sharePlay:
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
                    : L10n.tr("房间已就绪 · 等待对方输入房间码加入", en: "Room Ready · Waiting for partner to join")
            )
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
        case .none:
            if case .failed(_, let reason) = session.roomTransport.state {
                Label(reason, systemImage: "wifi.exclamationmark")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    private func roomCodeActionRow(code: String) -> some View {
        let formatted = SyncLogic.formatRoomCodeDisplay(code)
        let shareMessage = L10n.tr(
            "加入我的 Syncly 同帧同看房间，房间码：\(formatted)",
            en: "Join my Syncly Co-Watch room with code: \(formatted)"
        )
        return HStack(spacing: 10) {
            Text(formatted)
                .font(.system(size: 30, weight: .bold, design: .monospaced))
                .foregroundStyle(SideViewTheme.accentAmberText)
                .minimumScaleFactor(0.8)
                .accessibilityLabel(code.map(String.init).joined(separator: " "))
            Spacer()
            Button {
                #if canImport(UIKit)
                UIPasteboard.general.string = code
                #endif
                session.onToast?(L10n.tr("已复制 6 位房间码", en: "Room code copied"))
            } label: {
                Image(systemName: "doc.on.doc")
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.bordered)
            .accessibilityLabel(L10n.tr("复制房间码", en: "Copy room code"))

            ShareLink(item: shareMessage) {
                Image(systemName: "square.and.arrow.up")
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.bordered)
            .accessibilityLabel(L10n.tr("分享房间码", en: "Share room code"))
        }
    }
}

/// Clean StoreKit 2 lifetime Pro paywall (strictly dynamic `product.displayPrice`, zero hardcoded prices,
/// disabled purchase button until StoreKit returns a live price).
struct ProPaywallSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var entitlements: EntitlementStore

    private static let privacyURL = URL(string: "https://ruoqizzz.github.io/Syncly/privacy.html")!
    private static let supportURL = URL(string: "https://ruoqizzz.github.io/Syncly/support.html")!

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    Image(systemName: "sparkles.tv.fill")
                        .font(.system(size: 54))
                        .foregroundStyle(
                            LinearGradient(
                                colors: [SideViewTheme.brandGold, SideViewTheme.brandAmber],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .padding(.top, 12)

                    VStack(spacing: 8) {
                        Text(L10n.tr("Syncly Pro 永久买断", en: "Syncly Pro Lifetime"))
                            .font(.title.bold())
                        Text(L10n.tr(
                            "一次买断，无自动续费 · 一人解锁，私密房间双方均享无限时长",
                            en: "One-time purchase, no subscription · One Pro unlocks unlimited rooms for both partners"
                        ))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    }

                    VStack(alignment: .leading, spacing: 14) {
                        proRow(
                            icon: "infinity",
                            title: L10n.tr("6 位私密房间码无限时长", en: "Unlimited 6-Digit Private Rooms"),
                            detail: L10n.tr("微信语音 / 电话连麦不限时实时同步，一人 Pro 双方通用", en: "Watch together over any voice call with no 20-min cap — shared with your partner")
                        )
                        proRow(
                            icon: "gauge.with.needle.fill",
                            title: L10n.tr("全档位倍速同步（0.75x ~ 2.0x）", en: "Synced Playback Speed (0.75x – 2.0x)"),
                            detail: L10n.tr("音画时钟锁定，双方节奏完全一致", en: "A/V clock-locked playback speed kept in sync on both screens")
                        )
                        proRow(
                            icon: "star.fill",
                            title: L10n.tr("无限自定义收藏夹", en: "Unlimited Bookmarks"),
                            detail: L10n.tr("突破免费 8 个书签上限，常逛网站一键直达", en: "Go beyond the 8 free bookmarks limit for one-tap access")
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
                        Label(
                            L10n.tr("你已拥有 Syncly Pro 永久权益", en: "You own Syncly Pro Lifetime"),
                            systemImage: "checkmark.seal.fill"
                        )
                        .font(.headline)
                        .foregroundStyle(SideViewTheme.accentEmeraldText)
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
                        }
                        .buttonStyle(.plain)
                        .disabled(entitlements.isLoadingProduct)
                    }

                    Button(L10n.tr("恢复已购项目", en: "Restore Purchases")) {
                        Task { await entitlements.restorePurchases() }
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(minHeight: 44)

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
