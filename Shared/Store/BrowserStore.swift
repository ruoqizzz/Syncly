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

enum BookmarkMutationResult: Equatable {
    case added
    case updated
    case removed
    case limitReached
    case invalidURL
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
    static let maxHistoryItems = 50
    private let defaults: UserDefaults
    private let bookmarksKey = "syncly.bookmarks.v1"
    private let historyKey = "syncly.history.v1"
    private var toastTask: Task<Void, Never>?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        load()
    }

    deinit {
        toastTask?.cancel()
    }

    var hasActivePage: Bool {
        activeURLString != nil
    }

    func canAddBookmark(isPro: Bool) -> Bool {
        isPro || bookmarks.count < Self.freeBookmarkCap
    }

    private func normalizedBookmarkKey(_ raw: String) -> String? {
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: clean), SyncLogic.isSafeWebURL(url) else { return nil }
        return SyncLogic.normalizePageKey(from: url)
    }

    @discardableResult
    func addBookmarkResult(title: String, urlString: String, isPro: Bool) -> BookmarkMutationResult {
        let cleanURL = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let normKey = normalizedBookmarkKey(cleanURL) else { return .invalidURL }
        let finalTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? SyncLogic.cleanHostLabel(from: cleanURL)
            : title.trimmingCharacters(in: .whitespacesAndNewlines)

        if let idx = bookmarks.firstIndex(where: { normalizedBookmarkKey($0.urlString) == normKey }) {
            bookmarks[idx].title = finalTitle
            bookmarks[idx].urlString = cleanURL
            persistBookmarks()
            showToast(L10n.tr("已更新收藏「\(finalTitle)」", en: "Updated bookmark “\(finalTitle)”"))
            return .updated
        }

        guard canAddBookmark(isPro: isPro) else { return .limitReached }
        bookmarks.insert(
            SideViewBookmark(title: finalTitle, urlString: cleanURL, accentHex: "#F5A623", iconName: "star.fill"),
            at: 0
        )
        persistBookmarks()
        showToast(L10n.tr("已收藏「\(finalTitle)」", en: "Bookmarked “\(finalTitle)”"))
        return .added
    }

    @discardableResult
    func addBookmark(title: String, urlString: String, isPro: Bool) -> Bool {
        let res = addBookmarkResult(title: title, urlString: urlString, isPro: isPro)
        return res == .added || res == .updated
    }

    @discardableResult
    func toggleBookmark(title: String, urlString: String, isPro: Bool) -> BookmarkMutationResult {
        guard let normKey = normalizedBookmarkKey(urlString) else { return .invalidURL }
        if let existing = bookmarks.first(where: { normalizedBookmarkKey($0.urlString) == normKey }) {
            removeBookmark(existing)
            showToast(L10n.tr("已取消收藏「\(existing.title)」", en: "Removed bookmark “\(existing.title)”"))
            return .removed
        }
        return addBookmarkResult(title: title, urlString: urlString, isPro: isPro)
    }

    func removeBookmark(_ item: SideViewBookmark) {
        bookmarks.removeAll { $0.id == item.id }
        persistBookmarks()
    }

    func isBookmarked(_ urlString: String?) -> Bool {
        guard let str = urlString, let key = normalizedBookmarkKey(str) else { return false }
        return bookmarks.contains { normalizedBookmarkKey($0.urlString) == key }
    }

    func recordHistory(title: String, urlString: String) {
        let cleanURL = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: cleanURL), SyncLogic.isSafeWebURL(url) else { return }
        let finalTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? SyncLogic.cleanHostLabel(from: cleanURL)
            : title.trimmingCharacters(in: .whitespacesAndNewlines)
        let normKey = SyncLogic.normalizePageKey(from: url)
        history.removeAll {
            if let existingURL = URL(string: $0.urlString) {
                return SyncLogic.normalizePageKey(from: existingURL) == normKey
            }
            return $0.urlString == cleanURL
        }
        history.insert(SideViewHistoryItem(title: finalTitle, urlString: cleanURL), at: 0)
        if history.count > Self.maxHistoryItems {
            history = Array(history.prefix(Self.maxHistoryItems))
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
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_800_000_000)
            if !Task.isCancelled {
                self?.toastMessage = nil
            }
        }
    }

    private func load() {
        // Respect user deleting all bookmarks: only seed defaults on brand-new install when key is absent.
        if let data = defaults.data(forKey: bookmarksKey),
           let decoded = try? JSONDecoder().decode([SideViewBookmark].self, from: data) {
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
        if let data = try? JSONEncoder().encode(bookmarks) {
            defaults.set(data, forKey: bookmarksKey)
        }
    }

    private func persistHistory() {
        if let data = try? JSONEncoder().encode(history) {
            defaults.set(data, forKey: historyKey)
        }
    }
}
