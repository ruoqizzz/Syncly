import Foundation
#if canImport(UIKit)
import UIKit
#endif

struct SideViewBookmark: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var title: String
    var urlString: String
    var accentHex: String
    var iconName: String

    /// 100% App Store compliant neutral web & learning starter bookmarks (users can freely edit, delete, or add any site).
    static let defaults: [SideViewBookmark] = [
        SideViewBookmark(title: "Wikipedia", urlString: "https://www.wikipedia.org", accentHex: "#3B82F6", iconName: "book.fill"),
        SideViewBookmark(title: "TED Talks", urlString: "https://www.ted.com", accentHex: "#E11D48", iconName: "sparkles.tv.fill"),
        SideViewBookmark(title: "Vimeo", urlString: "https://vimeo.com", accentHex: "#0EA5E9", iconName: "play.rectangle.fill"),
        SideViewBookmark(title: "Bing", urlString: "https://www.bing.com", accentHex: "#10B981", iconName: "magnifyingglass")
    ]
}

struct SideViewHistoryItem: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var title: String
    var urlString: String
    var visitedAt: Date = Date()
}

private struct UncheckedDefaultsBox: @unchecked Sendable {
    let defaults: UserDefaults
}

@MainActor
final class SideViewBrowserStore: ObservableObject {
    @Published var isHomeVisible: Bool = true
    @Published var activeURLString: String? = nil
    @Published var activeTitle: String = "Syncly"
    @Published var bookmarks: [SideViewBookmark] = []
    @Published var history: [SideViewHistoryItem] = []
    @Published var toastMessage: String? = nil

    static let freeBookmarkCap = 8
    private let defaults: UserDefaults
    private let persistenceQueue = DispatchQueue(label: "com.ruoqi.syncly.persistence", qos: .utility)
    private let bookmarksKey = "syncly.bookmarks.v1"
    private let historyKey = "syncly.history.v1"
    private var toastTask: Task<Void, Never>?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        load()
    }

    var hasActivePage: Bool {
        activeURLString != nil
    }

    func canAddBookmark(isPro: Bool) -> Bool {
        isPro || bookmarks.count < Self.freeBookmarkCap
    }

    @discardableResult
    func addBookmark(title: String, urlString: String, isPro: Bool) -> Bool {
        let cleanURL = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanURL.isEmpty else { return false }
        let normKey = cleanURL.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        let finalTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (URL(string: cleanURL)?.host ?? cleanURL)
            : title.trimmingCharacters(in: .whitespacesAndNewlines)

        if let idx = bookmarks.firstIndex(where: { $0.urlString.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased() == normKey }) {
            bookmarks[idx].title = finalTitle
            persistBookmarks()
            showToast(L10n.tr("已更新收藏「\(finalTitle)」", en: "Updated bookmark “\(finalTitle)”"))
            return true
        }

        guard canAddBookmark(isPro: isPro) else { return false }
        bookmarks.insert(
            SideViewBookmark(title: finalTitle, urlString: cleanURL, accentHex: "#F5A623", iconName: "star.fill"),
            at: 0
        )
        if bookmarks.count > 100 {
            bookmarks = Array(bookmarks.prefix(100))
        }
        persistBookmarks()
        showToast(L10n.tr("已收藏「\(finalTitle)」", en: "Bookmarked “\(finalTitle)”"))
        return true
    }

    func removeBookmark(_ item: SideViewBookmark) {
        bookmarks.removeAll { $0.id == item.id }
        persistBookmarks()
    }

    func isBookmarked(_ urlString: String?) -> Bool {
        guard let str = urlString else { return false }
        let key = str.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        return bookmarks.contains { $0.urlString.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased() == key }
    }

    func recordHistory(title: String, urlString: String) {
        guard urlString.hasPrefix("http") else { return }
        let finalTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (URL(string: urlString)?.host ?? urlString)
            : title.trimmingCharacters(in: .whitespacesAndNewlines)
        history.removeAll { $0.urlString == urlString }
        history.insert(SideViewHistoryItem(title: finalTitle, urlString: urlString), at: 0)
        if history.count > 50 {
            history = Array(history.prefix(50))
        }
        persistHistory()
    }

    func clearHistory() {
        history.removeAll()
        persistHistory()
        showToast(L10n.tr("已清空历史记录", en: "History cleared"))
    }

    func showToast(_ message: String) {
        toastTask?.cancel()
        toastMessage = message
        #if canImport(UIKit)
        UIAccessibility.post(notification: .announcement, argument: message)
        #endif
        toastTask = Task {
            try? await Task.sleep(nanoseconds: 2_800_000_000)
            if !Task.isCancelled {
                toastMessage = nil
            }
        }
    }

    private func load() {
        if let data = defaults.data(forKey: bookmarksKey),
           let decoded = try? JSONDecoder().decode([SideViewBookmark].self, from: data),
           !decoded.isEmpty {
            bookmarks = decoded
        } else {
            bookmarks = SideViewBookmark.defaults
        }
        if let data = defaults.data(forKey: historyKey),
           let decoded = try? JSONDecoder().decode([SideViewHistoryItem].self, from: data) {
            history = decoded
        }
    }

    private func persistBookmarks() {
        let snapshot = bookmarks
        let box = UncheckedDefaultsBox(defaults: defaults)
        let key = bookmarksKey
        persistenceQueue.async {
            if let data = try? JSONEncoder().encode(snapshot) {
                box.defaults.set(data, forKey: key)
            }
        }
    }

    private func persistHistory() {
        let snapshot = history
        let box = UncheckedDefaultsBox(defaults: defaults)
        let key = historyKey
        persistenceQueue.async {
            if let data = try? JSONEncoder().encode(snapshot) {
                box.defaults.set(data, forKey: key)
            }
        }
    }
}
