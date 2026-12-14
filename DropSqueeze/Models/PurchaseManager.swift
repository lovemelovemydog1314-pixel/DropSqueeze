import Combine
import Foundation
import StoreKit

enum ProProductID {
    static let annual = "com.muzi.dropsqueeze.pro.annual"
    static let lifetime = "com.muzi.dropsqueeze.pro.lifetime"
    static let all = [annual, lifetime]

    @MainActor static func localizedName(_ id: String) -> String? {
        switch id {
        case annual: return L10n.tr("Pro 年度订阅")
        case lifetime: return L10n.tr("Pro 终身买断")
        default: return nil
        }
    }

    @MainActor static func localizedDescription(_ id: String) -> String? {
        switch id {
        case annual: return L10n.tr("订阅期间享有全部 Pro 功能。")
        case lifetime: return L10n.tr("一次购买，永久享有全部 Pro 功能。")
        default: return nil
        }
    }
}

@MainActor
final class PurchaseManager: ObservableObject {
    @Published private(set) var products: [Product] = []
    @Published private(set) var isPro = false
    @Published private(set) var isLoadingProducts = false
    @Published private(set) var isPurchasing = false
    private var hasVerifiedEntitlement = false

    #if DEBUG
    static let debugSimulatedProKey = "DropSqueeze.DebugSimulatedPro"
    static var isRunningUnderTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    @Published var isDebugProOverrideEnabled = false {
        didSet {
            guard oldValue != isDebugProOverrideEnabled else { return }
            if !Self.isRunningUnderTests {
                UserDefaults.standard.set(isDebugProOverrideEnabled, forKey: Self.debugSimulatedProKey)
            }
            applyEffectiveEntitlement()
        }
    }

    init() {
        if !Self.isRunningUnderTests {
            let saved = UserDefaults.standard.bool(forKey: Self.debugSimulatedProKey)
            self.isDebugProOverrideEnabled = saved
            self.isPro = saved
        }
    }
    #endif
    private struct PurchaseStatus {
        let key: String
        let error: Error?
    }
    @Published private var status: PurchaseStatus?
    private(set) var statusMessage: String? {
        get {
            guard let status else { return nil }
            if let error = status.error { return L10n.tr(status.key, error.localizedDescription) }
            return L10n.tr(status.key)
        }
        set { status = newValue.map { PurchaseStatus(key: $0, error: nil) } }
    }

    private func setStatus(_ key: String, error: Error) {
        status = PurchaseStatus(key: key, error: error)
    }

    var onEntitlementChanged: ((Bool) -> Void)?

    private var transactionUpdatesTask: Task<Void, Never>?
    private var subscriptionStatusTask: Task<Void, Never>?

    deinit {
        transactionUpdatesTask?.cancel()
        subscriptionStatusTask?.cancel()
    }

    func start() {
        guard transactionUpdatesTask == nil else { return }
        transactionUpdatesTask = Task { [weak self] in
            for await result in Transaction.updates {
                guard !Task.isCancelled, let self else { return }
                await self.handleTransactionUpdate(result)
            }
        }
        subscriptionStatusTask = Task { [weak self] in
            for await _ in Product.SubscriptionInfo.Status.updates {
                guard !Task.isCancelled, let self else { return }
                await self.refreshEntitlements()
            }
        }
        Task { await loadProducts() }
    }

    func loadProducts() async {
        guard products.isEmpty, !isLoadingProducts else { return }
        isLoadingProducts = true
        defer { isLoadingProducts = false }
        do {
            let loaded = try await Product.products(for: ProProductID.all)
            products = loaded.sorted { left, right in
                left.id == ProProductID.lifetime && right.id != ProProductID.lifetime
            }
            if products.isEmpty {
                statusMessage = "商店暂时没有可用的 Pro 商品，请稍后重试。"
            } else {
                status = nil
            }
        } catch {
            setStatus("无法加载 App Store 商品：%@", error: error)
        }
    }

    func retryLoadingProducts() async {
        products = []
        statusMessage = nil
        await loadProducts()
    }

    func purchase(_ product: Product) async {
        guard !isPurchasing else { return }
        isPurchasing = true
        statusMessage = nil
        defer { isPurchasing = false }

        do {
            switch try await product.purchase() {
            case .success(let verification):
                let transaction = try verified(verification)
                await refreshEntitlements()
                await transaction.finish()
                statusMessage = isPro ? "DropSqueeze Pro 已解锁。" : "购买已完成，正在更新权限。"
            case .pending:
                statusMessage = "购买正在等待批准。"
            case .userCancelled:
                statusMessage = "已取消购买。"
            @unknown default:
                statusMessage = "App Store 返回了未知购买状态。"
            }
        } catch {
            setStatus("购买未完成：%@", error: error)
        }
    }

    func restorePurchases() async {
        guard !isPurchasing else { return }
        isPurchasing = true
        statusMessage = nil
        defer { isPurchasing = false }
        do {
            try await AppStore.sync()
            await refreshEntitlements()
            statusMessage = isPro ? "已恢复 Pro 购买。" : "没有找到可恢复的 Pro 购买。"
        } catch {
            setStatus("无法恢复购买：%@", error: error)
        }
    }

    func refreshEntitlements() async {
        let now = Date()
        var hasProEntitlement = false
        for await result in Transaction.currentEntitlements {
            guard case .verified(let transaction) = result else { continue }
            guard ProProductID.all.contains(transaction.productID),
                  transaction.revocationDate == nil,
                  !transaction.isUpgraded,
                  transaction.expirationDate.map({ $0 > now }) ?? true else {
                continue
            }
            hasProEntitlement = true
        }
        hasVerifiedEntitlement = hasProEntitlement
        applyEffectiveEntitlement()
    }

    private func applyEffectiveEntitlement() {
        let effectivePro: Bool
        #if DEBUG
        effectivePro = hasVerifiedEntitlement || isDebugProOverrideEnabled
        #else
        effectivePro = hasVerifiedEntitlement
        #endif
        guard isPro != effectivePro else { return }
        isPro = effectivePro
        onEntitlementChanged?(effectivePro)
    }

    private func handleTransactionUpdate(_ result: VerificationResult<Transaction>) async {
        do {
            let transaction = try verified(result)
            guard ProProductID.all.contains(transaction.productID) else { return }
            await refreshEntitlements()
            await transaction.finish()
        } catch {
            setStatus("无法验证 App Store 交易：%@", error: error)
        }
    }

    private func verified<T>(_ result: VerificationResult<T>) throws -> T {
        switch result {
        case .verified(let value): return value
        case .unverified(_, let error): throw error
        }
    }
}
