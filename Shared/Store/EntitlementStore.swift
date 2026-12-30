import Foundation
#if canImport(UIKit)
import UIKit
#endif
#if canImport(StoreKit)
import StoreKit
#endif

/// StoreKit 2 one-time Pro lifetime unlock (Non-Consumable + Family Sharing).
/// Strictly uses dynamic `product.displayPrice` (zero hardcoded prices), listens to
/// `Transaction.updates` from launch (Ask-to-Buy & refund reconciliation), and supports Restore Purchases.
@MainActor
final class EntitlementStore: ObservableObject {
    static let proLifetimeProductID = "com.ruoqi.syncly.pro.lifetime"

    @Published private(set) var isProUnlocked: Bool = false
    @Published private(set) var isPurchasing: Bool = false
    @Published private(set) var isLoadingProduct: Bool = false
    @Published private(set) var localizedPrice: String? = nil
    @Published var statusMessage: String? = nil

    #if canImport(StoreKit)
    private var proProduct: Product?
    private var updatesTask: Task<Void, Never>?
    private var initialLoadTask: Task<Void, Never>?
    #endif

    init() {
        #if canImport(StoreKit)
        updatesTask = Task { [weak self] in
            await self?.listenForTransactions()
        }
        initialLoadTask = Task { [weak self] in
            await self?.loadProductsAndReconcile()
        }
        #endif
    }

    deinit {
        #if canImport(StoreKit)
        updatesTask?.cancel()
        initialLoadTask?.cancel()
        #endif
    }

    func clearStatusMessage() {
        statusMessage = nil
    }

    func loadProductsAndReconcile() async {
        #if canImport(StoreKit)
        isLoadingProduct = true
        defer { isLoadingProduct = false }
        do {
            let products = try await Product.products(for: [Self.proLifetimeProductID])
            if let p = products.first {
                proProduct = p
                localizedPrice = p.displayPrice
            }
        } catch {
            // Storefront unavailable (offline); keep nil displayPrice gracefully
        }
        await refreshEntitlements()
        #endif
    }

    func refreshEntitlements() async {
        #if canImport(StoreKit)
        var unlocked = false
        for await result in Transaction.currentEntitlements {
            if case .verified(let tx) = result,
               tx.productID == Self.proLifetimeProductID,
               tx.revocationDate == nil {
                unlocked = true
            }
        }
        isProUnlocked = unlocked
        #endif
    }

    func purchasePro() async {
        #if canImport(StoreKit)
        guard !isPurchasing else { return }
        statusMessage = nil
        if proProduct == nil {
            await loadProductsAndReconcile()
        }
        guard let product = proProduct else {
            statusMessage = L10n.tr("暂时无法连接 App Store，请稍后再试", en: "Unable to reach the App Store. Please try again.")
            return
        }
        isPurchasing = true
        defer { isPurchasing = false }

        do {
            #if os(visionOS)
            guard let scene = UIApplication.shared.connectedScenes.first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene
                    ?? UIApplication.shared.connectedScenes.first as? UIWindowScene else {
                statusMessage = L10n.tr("暂时无法弹出购买确认窗口，请重试", en: "Unable to present purchase confirmation. Please retry.")
                return
            }
            let result = try await product.purchase(confirmIn: scene)
            #else
            let result = try await product.purchase()
            #endif
            switch result {
            case .success(let verification):
                if case .verified(let tx) = verification {
                    await tx.finish()
                    await refreshEntitlements()
                    statusMessage = L10n.tr("已永久解锁 Syncly Pro（支持家庭共享）", en: "Syncly Pro unlocked forever (Family Sharing supported).")
                } else {
                    statusMessage = L10n.tr("购买验证未通过，请稍后重试", en: "Purchase verification failed. Please retry.")
                }
            case .pending:
                statusMessage = L10n.tr("购买请求已提交，等待批准后自动生效", en: "Purchase pending approval.")
            case .userCancelled:
                break
            @unknown default:
                break
            }
        } catch {
            statusMessage = L10n.tr("购买未完成，请稍后重试", en: "Purchase did not complete. Please retry.")
        }
        #endif
    }

    func restorePurchases() async {
        #if canImport(StoreKit)
        guard !isPurchasing else { return }
        statusMessage = nil
        isPurchasing = true
        defer { isPurchasing = false }
        do {
            try await AppStore.sync()
            await refreshEntitlements()
            statusMessage = isProUnlocked
                ? L10n.tr("已恢复 Syncly Pro 永久权益", en: "Syncly Pro restored.")
                : L10n.tr("未找到历史购买记录", en: "No previous purchase found.")
        } catch {
            statusMessage = L10n.tr("恢复购买失败，请检查网络连接", en: "Restore failed. Please check your connection.")
        }
        #endif
    }

    #if canImport(StoreKit)
    private func listenForTransactions() async {
        for await update in Transaction.updates {
            if case .verified(let tx) = update {
                await tx.finish()
                await refreshEntitlements()
            }
        }
    }
    #endif
}
