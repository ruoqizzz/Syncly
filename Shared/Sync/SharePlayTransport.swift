import Foundation
import Combine
#if canImport(GroupActivities)
import GroupActivities

@available(iOS 16.0, visionOS 1.0, macOS 13.0, *)
struct SideViewGroupActivity: GroupActivity {
    static let activityIdentifier = "com.ruoqi.syncly.app.cowatch"

    var initialPageURL: String
    var title: String

    var metadata: GroupActivityMetadata {
        var meta = GroupActivityMetadata()
        meta.type = .watchTogether
        meta.title = title.isEmpty
            ? L10n.tr("Syncly 同帧同看", en: "Syncly Co-Watch")
            : L10n.tr("同帧同看 · \(title)", en: "Co-Watch · \(title)")
        meta.subtitle = L10n.tr("实时同步网页浏览与视频播放进度", en: "Real-time co-browsing & video playback sync")
        if let url = URL(string: initialPageURL) {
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
        for await newSession in SideViewGroupActivity.sessions() {
            attach(session: newSession)
        }
    }

    func startOrLeave(currentURL: String?, title: String) {
        if isActive {
            leave()
            return
        }
        let targetURL = currentURL ?? "https://www.wikipedia.org"
        let activity = SideViewGroupActivity(initialPageURL: targetURL, title: title)
        Task {
            let result = await activity.prepareForActivation()
            switch result {
            case .activationPreferred:
                do {
                    _ = try await activity.activate()
                } catch {
                    onToast?(L10n.tr("未能开启 SharePlay：请确认正在 FaceTime 通话中", en: "Unable to start SharePlay. Make sure you are on a FaceTime call."))
                }
            case .activationDisabled:
                onToast?(L10n.tr("请先接通 FaceTime，或使用「6 位私密房间码」立即同看", en: "Start a FaceTime call first, or use a 6-Digit Room Code."))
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
        let newMessenger = GroupSessionMessenger(session: newSession)
        self.messenger = newMessenger

        #if os(visionOS)
        let spatialTask = Task {
            if let coord = await newSession.systemCoordinator {
                var cfg = SystemCoordinator.Configuration()
                cfg.supportsGroupImmersiveSpace = true
                cfg.spatialTemplatePreference = .sideBySide
                coord.configuration = cfg
            }
        }
        tasks.append(spatialTask)
        #endif

        newSession.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                guard let self = self else { return }
                switch state {
                case .joined:
                    self.isActive = true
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
                guard let self = self else { return }
                let old = self.participantCount
                self.participantCount = participants.count
                if participants.count > old && participants.count > 1 {
                    self.onParticipantJoined?()
                }
            }
            .store(in: &sessionCancellables)

        let rxTask = Task { [weak self] in
            for await (packet, _) in newMessenger.messages(of: SyncPacket.self) {
                guard let self = self else { break }
                self.onPacketReceived?(packet)
            }
        }
        tasks.append(rxTask)

        newSession.join()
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
