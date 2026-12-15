//
//  TipJarStore.swift
//  MultiSub
//
//  Mac App Store voluntary Consumable Tip Jar built on StoreKit 2.
//  Compiled out completely in direct (DMG) builds (`#if APP_STORE`), which
//  keep Buy Me a Coffee and do not link StoreKit.
//
//  Guideline 3.1.1: tips are purely voluntary support for ongoing development
//  and free hosted AI costs; they unlock zero gated features.
//

#if APP_STORE
import Foundation
import Observation
import StoreKit

// MARK: - Catalog & State Types

/// Consumable tip tiers offered in the Mac App Store build.
/// Product IDs derive from `AppIdentity.appBundleID` (`<bundleId>.tip.<tier>`)
/// so forks signed by another team get matching IDs automatically.
enum TipTier: String, CaseIterable, Identifiable, Codable, Sendable {
    case small
    case medium
    case large

    var id: String { rawValue }

    func productID(bundleID: String = AppIdentity.appBundleID) -> String {
        "\(bundleID).tip.\(rawValue)"
    }

    static func allProductIDs(bundleID: String = AppIdentity.appBundleID) -> [String] {
        allCases.map { $0.productID(bundleID: bundleID) }
    }

    static func tier(forProductID productID: String, bundleID: String = AppIdentity.appBundleID) -> TipTier? {
        allCases.first { $0.productID(bundleID: bundleID) == productID }
    }

    var title: String {
        switch self {
        case .small: return "小杯咖啡"
        case .medium: return "請喝杯拿鐵"
        case .large: return "大力支持開發"
        }
    }

    var subtitle: String {
        switch self {
        case .small: return "一點心意，補貼免費 AI 伺服器成本"
        case .medium: return "支持日常維護與字幕功能改進"
        case .large: return "讓免費內建 AI 與開源開發走得更遠"
        }
    }

    var symbolName: String {
        switch self {
        case .small: return "cup.and.saucer"
        case .medium: return "mug"
        case .large: return "heart"
        }
    }
}

/// Display-ready tip product returned by StoreKit (or a test/preview backend).
struct TipProduct: Equatable, Identifiable, Sendable {
    let tier: TipTier
    let productID: String
    let displayName: String
    let displayPrice: String

    var id: String { productID }
}

enum TipLoadState: Equatable, Sendable {
    case idle
    case loading
    case loaded([TipProduct])
    case unavailable(String)
}

/// One-off purchase feedback shown after an action or delayed transaction update.
/// `nonce` distinguishes repeated identical events (e.g. cancelling twice in a row)
/// so SwiftUI `.onChange` observers still fire.
enum TipFeedback: Equatable, Sendable {
    case none
    case thankYou(tier: TipTier, nonce: Int)
    case cancelled(nonce: Int)
    case pending(nonce: Int)
    case failed(message: String, nonce: Int)
}

enum TipPurchaseOutcome: Equatable, Sendable {
    case verified(transactionID: UInt64, productID: String)
    case unverified(String)
    case userCancelled
    case pending
    case failed(String)
}

// MARK: - Backend Abstraction

protocol TipJarBackend: Sendable {
    func loadProducts(bundleID: String) async throws -> [TipProduct]

    /// Runs the purchase flow. When JWS verification succeeds, invokes
    /// `onVerified(transactionID, productID)` BEFORE calling `transaction.finish()`.
    /// Unverified transactions are never finished.
    func purchase(
        productID: String,
        onVerified: @escaping @Sendable (UInt64, String) async -> Void
    ) async -> TipPurchaseOutcome

    /// Starts background observation of `Transaction.updates` for unfinished or
    /// delayed (e.g. Ask to Buy) consumable tip transactions.
    func startTransactionUpdates(
        bundleID: String,
        onVerified: @escaping @Sendable (UInt64, String) async -> Void,
        onUnverified: @escaping @Sendable (String) async -> Void
    ) -> Task<Void, Never>
}

/// Production StoreKit 2 backend.
actor StoreKitTipBackend: TipJarBackend {
    private var productsByID: [String: Product] = [:]

    func loadProducts(bundleID: String) async throws -> [TipProduct] {
        let ids = TipTier.allProductIDs(bundleID: bundleID)
        let fetched = try await Product.products(for: ids)
        var byID: [String: Product] = [:]
        for product in fetched {
            byID[product.id] = product
        }
        productsByID = byID

        return TipTier.allCases.compactMap { tier in
            let id = tier.productID(bundleID: bundleID)
            guard let product = byID[id] else { return nil }
            return TipProduct(
                tier: tier,
                productID: product.id,
                displayName: product.displayName.isEmpty ? tier.title : product.displayName,
                displayPrice: product.displayPrice
            )
        }
    }

    func purchase(
        productID: String,
        onVerified: @escaping @Sendable (UInt64, String) async -> Void
    ) async -> TipPurchaseOutcome {
        let product: Product
        if let cached = productsByID[productID] {
            product = cached
        } else {
            guard let fetched = try? await Product.products(for: [productID]).first else {
                return .failed("找不到這個打賞項目，請重新載入後再試。")
            }
            productsByID[productID] = fetched
            product = fetched
        }

        do {
            let result = try await product.purchase()
            switch result {
            case .success(let verification):
                switch verification {
                case .verified(let transaction):
                    await onVerified(transaction.id, transaction.productID)
                    await transaction.finish()
                    return .verified(transactionID: transaction.id, productID: transaction.productID)
                case .unverified(_, let error):
                    return .unverified("交易驗證失敗（\(error.localizedDescription)）。")
                }
            case .userCancelled:
                return .userCancelled
            case .pending:
                return .pending
            @unknown default:
                return .failed("無法識別的購買狀態，請稍後再試。")
            }
        } catch let storeError as StoreKitError {
            return .failed(Self.friendlyErrorMessage(storeError))
        } catch {
            return .failed("無法完成打賞：\(error.localizedDescription)")
        }
    }

    nonisolated func startTransactionUpdates(
        bundleID: String,
        onVerified: @escaping @Sendable (UInt64, String) async -> Void,
        onUnverified: @escaping @Sendable (String) async -> Void
    ) -> Task<Void, Never> {
        let validIDs = Set(TipTier.allProductIDs(bundleID: bundleID))
        return Task.detached(priority: .background) {
            for await verification in Transaction.updates {
                if Task.isCancelled { break }
                switch verification {
                case .verified(let transaction):
                    guard validIDs.contains(transaction.productID) else { continue }
                    await onVerified(transaction.id, transaction.productID)
                    await transaction.finish()
                case .unverified(let transaction, let error):
                    guard validIDs.contains(transaction.productID) else { continue }
                    await onUnverified("交易驗證失敗（\(error.localizedDescription)）。")
                }
            }
        }
    }

    static func friendlyErrorMessage(_ error: StoreKitError) -> String {
        switch error {
        case .networkError:
            return "目前無法連線到 App Store，請檢查網路後再試。"
        case .systemError:
            return "App Store 暫時發生系統錯誤，請稍後再試。"
        case .userCancelled:
            return "已取消打賞。"
        case .notAvailableInStorefront:
            return "此地區的 App Store 目前尚未提供這個打賞項目。"
        case .notEntitled:
            return "目前帳號無法完成這筆購買。"
        default:
            return "無法完成打賞，請稍後再試。"
        }
    }
}

// MARK: - DEBUG Preview Backend (compiled out in Release)

#if DEBUG
/// Used only when `MULTISUB_PREVIEW_TIPJAR` is explicitly set in the process
/// environment during local UI verification / screenshot capture. Never compiled
/// into Release builds.
private struct PreviewTipJarBackend: TipJarBackend {
    let mode: String

    func loadProducts(bundleID: String) async throws -> [TipProduct] {
        if mode == "unavailable" { return [] }
        let prices: [TipTier: String] = [
            .small: "NT$60",
            .medium: "NT$150",
            .large: "NT$330",
        ]
        return TipTier.allCases.map { tier in
            TipProduct(
                tier: tier,
                productID: tier.productID(bundleID: bundleID),
                displayName: tier.title,
                displayPrice: prices[tier] ?? ""
            )
        }
    }

    func purchase(
        productID: String,
        onVerified: @escaping @Sendable (UInt64, String) async -> Void
    ) async -> TipPurchaseOutcome {
        let txID = UInt64(Date().timeIntervalSince1970 * 1000)
        await onVerified(txID, productID)
        return .verified(transactionID: txID, productID: productID)
    }

    func startTransactionUpdates(
        bundleID: String,
        onVerified: @escaping @Sendable (UInt64, String) async -> Void,
        onUnverified: @escaping @Sendable (String) async -> Void
    ) -> Task<Void, Never> {
        Task {}
    }
}
#endif

// MARK: - Listener Lifetime Box

/// Holds the background `Transaction.updates` task so `TipJarStore.deinit`
/// can cancel it cleanly without touching `@MainActor`-isolated properties.
private final class TransactionListenerToken: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<Void, Never>?

    func set(_ newTask: Task<Void, Never>) {
        lock.lock()
        let old = task
        task = newTask
        lock.unlock()
        old?.cancel()
    }

    deinit {
        lock.lock()
        let current = task
        task = nil
        lock.unlock()
        current?.cancel()
    }
}

// MARK: - Store

@Observable
@MainActor
final class TipJarStore {
    static let supporterCountDefaultsKey = "TipJarStore.supporterCount"
    static let lastTipTierDefaultsKey = "TipJarStore.lastTipTier"
    static let processedTransactionIDsDefaultsKey = "TipJarStore.processedTransactionIDs"
    private static let maxStoredTransactionIDs = 50

    let bundleID: String
    private(set) var loadState: TipLoadState = .idle
    private(set) var purchasingProductID: String?
    private(set) var feedback: TipFeedback = .none
    private(set) var supporterCount: Int = 0
    private(set) var lastTipTier: TipTier?

    var hasSupported: Bool { supporterCount > 0 }
    var isPurchasing: Bool { purchasingProductID != nil }

    private let backend: any TipJarBackend
    private let defaults: UserDefaults?
    private var processedTransactionIDs: [String] = []
    private var feedbackNonce = 0
    private let listenerToken = TransactionListenerToken()

    init(
        bundleID: String = AppIdentity.appBundleID,
        backend: (any TipJarBackend)? = nil,
        defaults: UserDefaults? = .standard,
        startListener: Bool = true
    ) {
        self.bundleID = bundleID

        #if DEBUG
        if backend == nil, let previewMode = ProcessInfo.processInfo.environment["MULTISUB_PREVIEW_TIPJAR"], !previewMode.isEmpty {
            self.backend = PreviewTipJarBackend(mode: previewMode)
            self.defaults = nil
            if previewMode == "thankyou" {
                self.supporterCount = 1
                self.lastTipTier = .medium
                self.feedbackNonce = 1
                self.feedback = .thankYou(tier: .medium, nonce: 1)
            } else if previewMode == "supporter" {
                self.supporterCount = 1
                self.lastTipTier = .small
            }
            return
        }
        #endif

        self.backend = backend ?? StoreKitTipBackend()
        self.defaults = defaults

        if let defaults {
            self.supporterCount = max(0, defaults.integer(forKey: Self.supporterCountDefaultsKey))
            if let raw = defaults.string(forKey: Self.lastTipTierDefaultsKey) {
                self.lastTipTier = TipTier(rawValue: raw)
            }
            self.processedTransactionIDs = defaults.stringArray(forKey: Self.processedTransactionIDsDefaultsKey) ?? []
        }

        if startListener {
            startTransactionListener()
        }
    }

    func loadProducts(force: Bool = false) async {
        if !force {
            switch loadState {
            case .loading, .loaded:
                return
            case .idle, .unavailable:
                break
            }
        }

        loadState = .loading
        do {
            let fetched = try await backend.loadProducts(bundleID: bundleID)
            let ordered = Self.orderedProducts(fetched, bundleID: bundleID)
            if ordered.isEmpty {
                loadState = .unavailable("目前無法取得 App Store 打賞選項，請確認網路連線後稍後再試。")
            } else {
                loadState = .loaded(ordered)
            }
        } catch {
            loadState = .unavailable("目前無法連線到 App Store，請確認網路連線後再試一次。")
        }
    }

    func purchase(_ product: TipProduct) async {
        guard purchasingProductID == nil else { return }
        purchasingProductID = product.productID
        defer { purchasingProductID = nil }

        let outcome = await backend.purchase(productID: product.productID) { [weak self] txID, productID in
            await self?.recordVerifiedTransaction(id: txID, productID: productID)
        }

        switch outcome {
        case .verified(let txID, let productID):
            recordVerifiedTransaction(id: txID, productID: productID)
        case .userCancelled:
            feedback = .cancelled(nonce: nextNonce())
        case .pending:
            feedback = .pending(nonce: nextNonce())
        case .unverified(let message), .failed(let message):
            feedback = .failed(message: message, nonce: nextNonce())
        }
    }

    func recordVerifiedTransaction(id transactionID: UInt64, productID: String) {
        guard let tier = TipTier.tier(forProductID: productID, bundleID: bundleID) else { return }
        let key = String(transactionID)
        guard !processedTransactionIDs.contains(key) else { return }

        processedTransactionIDs.append(key)
        if processedTransactionIDs.count > Self.maxStoredTransactionIDs {
            processedTransactionIDs.removeFirst(processedTransactionIDs.count - Self.maxStoredTransactionIDs)
        }
        supporterCount += 1
        lastTipTier = tier
        feedback = .thankYou(tier: tier, nonce: nextNonce())

        if let defaults {
            defaults.set(supporterCount, forKey: Self.supporterCountDefaultsKey)
            defaults.set(tier.rawValue, forKey: Self.lastTipTierDefaultsKey)
            defaults.set(processedTransactionIDs, forKey: Self.processedTransactionIDsDefaultsKey)
        }
    }

    func recordUnverifiedTransaction(message: String) {
        feedback = .failed(message: message, nonce: nextNonce())
    }

    func clearTransientFeedback() {
        feedback = .none
    }

    /// Sorts products to match `TipTier.allCases` and ignores unknown IDs.
    static func orderedProducts(_ products: [TipProduct], bundleID: String) -> [TipProduct] {
        var byTier: [TipTier: TipProduct] = [:]
        for product in products {
            guard let tier = TipTier.tier(forProductID: product.productID, bundleID: bundleID),
                  tier == product.tier
            else { continue }
            byTier[tier] = product
        }
        return TipTier.allCases.compactMap { byTier[$0] }
    }

    private func startTransactionListener() {
        let task = backend.startTransactionUpdates(
            bundleID: bundleID,
            onVerified: { [weak self] txID, productID in
                await self?.recordVerifiedTransaction(id: txID, productID: productID)
            },
            onUnverified: { [weak self] message in
                await self?.recordUnverifiedTransaction(message: message)
            }
        )
        listenerToken.set(task)
    }

    private func nextNonce() -> Int {
        feedbackNonce += 1
        return feedbackNonce
    }
}
#endif
