import Foundation
import Combine
#if canImport(GroupActivities)
import GroupActivities

@available(iOS 16.0, visionOS 1.0, macOS 13.0, *)
struct SideViewGroupActivity: GroupActivity, Identifiable {
    static let activityIdentifier = "com.ruoqi.syncly.app.cowatch"

    var id: String { "\(initialPageURL)|\(title)" }
    var initialPageURL: String
    var title: String

    var metadata: GroupActivityMetadata {
        var meta = GroupActivityMetadata()
        meta.type = .watchTogether
        meta.title = title.isEmpty
            ? L10n.tr("Syncly 同帧", en: "Syncly Co-Watch")
            : L10n.tr("Syncly 同帧 · \(title)", en: "Syncly · \(title)")
        meta.subtitle = L10n.tr("实时同步网页浏览与视频播放进度", en: "Real-time co-browsing & video playback sync")
        if let url = URL(string: initialPageURL), SyncLogic.isSafeWebURL(url) {
            meta.fallbackURL = url
        }
        return meta
    }
}

@available(iOS 16.0, visionOS 1.0, macOS 13.0, *)
@MainActor
final class SharePlayTransport: ObservableObject {
    @Published private(set) var isActive: Bool = false
    @Published private(set) var isEligible: Bool = false
    @Published private(set) var participantCount: Int = 0
    /// When the user taps SharePlay outside an active FaceTime call, populated so UI presents
    /// Apple's native `GroupActivitySharingController` (SharePlay HIG & Guideline 2.1).
    @Published var pendingSharingActivity: SideViewGroupActivity? = nil

    var onPacketReceived: ((SyncPacket) -> Void)?
    var onSessionJoined: ((String, String) -> Void)?
    var onParticipantJoined: (() -> Void)?
    var onSessionEnded: (() -> Void)?
    var onToast: ((String) -> Void)?

    private let observer = GroupStateObserver()
    private var session: GroupSession<SideViewGroupActivity>?
    private var messenger: GroupSessionMessenger?
    private var tasks: [Task<Void, Never>] = []
    private var observerCancellables = Set<AnyCancellable>()
    private var sessionCancellables = Set<AnyCancellable>()
    private var isListening = false
    private var isActivating = false

    init() {
        isEligible = observer.isEligibleForGroupSession
        observer.$isEligibleForGroupSession
            .receive(on: DispatchQueue.main)
            .sink { [weak self] val in self?.isEligible = val }
            .store(in: &observerCancellables)
    }

    deinit {
        for t in tasks { t.cancel() }
        sessionCancellables.removeAll()
        observerCancellables.removeAll()
    }

    func startListening() async {
        guard !isListening else { return }
        isListening = true
        defer { isListening = false }
        for await newSession in SideViewGroupActivity.sessions() {
            guard !Task.isCancelled else { break }
            attach(session: newSession)
        }
    }

    func startOrLeave(currentURL: String?, title: String) {
        if isActive {
            leave()
            return
        }
        guard !isActivating else { return }
        let safeURL: String
        if let currentURL, SyncLogic.isSafeWebURLString(currentURL) {
            safeURL = currentURL
        } else {
            safeURL = "https://www.wikipedia.org"
        }
        let activity = SideViewGroupActivity(initialPageURL: safeURL, title: title)

        // When not currently in an active FaceTime call, immediately present Apple's native SharePlay
        // sharing sheet (`GroupActivitySharingController`) so the user can start via FaceTime or Messages.
        if !isEligible {
            pendingSharingActivity = activity
            return
        }

        isActivating = true
        Task { [weak self] in
            guard let self = self else { return }
            defer { self.isActivating = false }
            let result = await activity.prepareForActivation()
            switch result {
            case .activationPreferred:
                do {
                    _ = try await activity.activate()
                } catch {
                    self.pendingSharingActivity = activity
                }
            case .activationDisabled:
                self.pendingSharingActivity = activity
            case .cancelled:
                break
            @unknown default:
                break
            }
        }
    }

    func send(_ packet: SyncPacket) {
        guard isActive, let messenger = messenger else { return }
        Task {
            try? await messenger.send(packet)
        }
    }

    func leave() {
        session?.leave()
        teardown()
        onSessionEnded?()
    }

    private func attach(session newSession: GroupSession<SideViewGroupActivity>) {
        teardown()
        self.session = newSession
        let sessionID = newSession.id
        let newMessenger = GroupSessionMessenger(session: newSession)
        self.messenger = newMessenger

        newSession.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                guard let self = self, self.session?.id == sessionID else { return }
                switch state {
                case .joined:
                    self.isActive = true
                    self.pendingSharingActivity = nil
                    self.onSessionJoined?(newSession.activity.initialPageURL, newSession.activity.title)
                case .invalidated:
                    self.teardown()
                    self.onSessionEnded?()
                case .waiting:
                    break
                @unknown default:
                    break
                }
            }
            .store(in: &sessionCancellables)

        newSession.$activeParticipants
            .receive(on: DispatchQueue.main)
            .sink { [weak self] participants in
                guard let self = self, self.session?.id == sessionID else { return }
                let old = self.participantCount
                self.participantCount = participants.count
                // Only broadcast snapshot when an ALREADY-JOINED participant sees someone new arrive (old >= 1).
                if old >= 1 && participants.count > old {
                    self.onParticipantJoined?()
                }
            }
            .store(in: &sessionCancellables)

        let rxTask = Task { [weak self] in
            for await (packet, _) in newMessenger.messages(of: SyncPacket.self) {
                guard !Task.isCancelled, let self = self, self.session?.id == sessionID else { break }
                self.onPacketReceived?(packet)
            }
        }
        tasks.append(rxTask)

        #if os(visionOS)
        // visionOS HIG: configure `.sideBySide` on `systemCoordinator` BEFORE calling `join()`,
        // and keep `supportsGroupImmersiveSpace = false` because Syncly is a WindowGroup app.
        let joinTask = Task { [weak self] in
            if let coord = await newSession.systemCoordinator {
                var cfg = SystemCoordinator.Configuration()
                cfg.supportsGroupImmersiveSpace = false
                cfg.spatialTemplatePreference = .sideBySide
                coord.configuration = cfg
            }
            guard !Task.isCancelled, self?.session?.id == sessionID else { return }
            newSession.join()
        }
        tasks.append(joinTask)
        #else
        newSession.join()
        #endif
    }

    private func teardown() {
        for t in tasks { t.cancel() }
        tasks.removeAll()
        sessionCancellables.removeAll()
        session = nil
        messenger = nil
        isActive = false
        participantCount = 0
    }
}
#endif
