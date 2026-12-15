// Checks for the Mac App Store StoreKit 2 Tip Jar (TipJarStore.swift),
// compiled with `-D APP_STORE` by tests/native/native.test.js.

import Foundation

var passed = 0
var failed = 0

struct CheckFailed: Error, CustomStringConvertible {
    let description: String
}

func test(_ name: String, _ body: () async throws -> Void) async {
    do {
        try await body()
        passed += 1
        print("ok   \(name)")
    } catch {
        failed += 1
        print("FAIL \(name)\n     \(error)")
    }
}

func expect<T: Equatable>(_ got: T, _ want: T, _ what: String = "", line: Int = #line) throws {
    guard got != want else { return }
    throw CheckFailed(description: "line \(line): \(what.isEmpty ? "" : what + ": ")got \(got), want \(want)")
}

// MARK: - Mock Backend

struct SimulatedLoadError: Error {}

actor MockTipBackend: TipJarBackend {
    var productsToReturn: [TipProduct] = []
    var shouldThrowOnLoad = false
    var nextOutcome: TipPurchaseOutcome = .userCancelled
    private(set) var loadCalls = 0
    private(set) var finishedTransactionIDs: [UInt64] = []

    private var onVerifiedHandler: (@Sendable (UInt64, String) async -> Void)?
    private var onUnverifiedHandler: (@Sendable (String) async -> Void)?

    func configure(products: [TipProduct], shouldThrow: Bool = false) {
        self.productsToReturn = products
        self.shouldThrowOnLoad = shouldThrow
    }

    func setNextOutcome(_ outcome: TipPurchaseOutcome) {
        self.nextOutcome = outcome
    }

    func loadProducts(bundleID: String) async throws -> [TipProduct] {
        loadCalls += 1
        if shouldThrowOnLoad { throw SimulatedLoadError() }
        return productsToReturn
    }

    func purchase(
        productID: String,
        onVerified: @escaping @Sendable (UInt64, String) async -> Void
    ) async -> TipPurchaseOutcome {
        switch nextOutcome {
        case .verified(let txID, let pid):
            await onVerified(txID, pid)
            finishedTransactionIDs.append(txID)
            return .verified(transactionID: txID, productID: pid)
        case .unverified(let msg):
            return .unverified(msg)
        case .userCancelled:
            return .userCancelled
        case .pending:
            return .pending
        case .failed(let msg):
            return .failed(msg)
        }
    }

    nonisolated func startTransactionUpdates(
        bundleID: String,
        onVerified: @escaping @Sendable (UInt64, String) async -> Void,
        onUnverified: @escaping @Sendable (String) async -> Void
    ) -> Task<Void, Never> {
        Task {
            await self.registerHandlers(onVerified: onVerified, onUnverified: onUnverified)
        }
    }

    private func registerHandlers(
        onVerified: @escaping @Sendable (UInt64, String) async -> Void,
        onUnverified: @escaping @Sendable (String) async -> Void
    ) {
        self.onVerifiedHandler = onVerified
        self.onUnverifiedHandler = onUnverified
    }

    func emitVerifiedUpdate(transactionID: UInt64, productID: String) async {
        await onVerifiedHandler?(transactionID, productID)
        finishedTransactionIDs.append(transactionID)
    }

    func emitUnverifiedUpdate(message: String) async {
        await onUnverifiedHandler?(message)
    }
}

let bundleID = "com.ncchen.multisub"

func makeSuite() -> (UserDefaults, String) {
    let name = "multisub.tipjar.test.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    return (defaults, name)
}

func sampleProducts(bundleID: String = bundleID) -> [TipProduct] {
    [
        TipProduct(tier: .small, productID: TipTier.small.productID(bundleID: bundleID), displayName: "小杯咖啡", displayPrice: "NT$60"),
        TipProduct(tier: .medium, productID: TipTier.medium.productID(bundleID: bundleID), displayName: "請喝杯拿鐵", displayPrice: "NT$150"),
        TipProduct(tier: .large, productID: TipTier.large.productID(bundleID: bundleID), displayName: "大力支持開發", displayPrice: "NT$330"),
    ]
}

// MARK: - Tests

@main
struct TipJarTestRunner {
    static func main() async {
        await test("TipTier product IDs follow <bundleId>.tip.<tier> in small/medium/large order") {
    try expect(TipTier.allCases, [.small, .medium, .large])
    try expect(
        TipTier.allProductIDs(bundleID: bundleID),
        [
            "com.ncchen.multisub.tip.small",
            "com.ncchen.multisub.tip.medium",
            "com.ncchen.multisub.tip.large",
        ]
    )
    try expect(
        TipTier.allProductIDs(bundleID: "com.example.fork"),
        [
            "com.example.fork.tip.small",
            "com.example.fork.tip.medium",
            "com.example.fork.tip.large",
        ]
    )
    try expect(TipTier.tier(forProductID: "com.ncchen.multisub.tip.medium", bundleID: bundleID), .medium)
    try expect(TipTier.tier(forProductID: "com.other.multisub.tip.medium", bundleID: bundleID), nil)
    for tier in TipTier.allCases {
        try expect(tier.title.isEmpty, false, "\(tier) title")
        try expect(tier.subtitle.isEmpty, false, "\(tier) subtitle")
        try expect(tier.symbolName.isEmpty, false, "\(tier) symbol")
    }
}

await test("loadProducts sorts products small->medium->large, ignores unknown IDs, and caches") {
    let (defaults, suiteName) = makeSuite()
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let backend = MockTipBackend()
    let expected = sampleProducts()
    let unknown = TipProduct(tier: .small, productID: "com.ncchen.multisub.other", displayName: "Other", displayPrice: "NT$1")
    await backend.configure(products: [expected[2], unknown, expected[0], expected[1]])

    let store = await MainActor.run {
        TipJarStore(bundleID: bundleID, backend: backend, defaults: defaults, startListener: false)
    }
    try expect(await MainActor.run { store.loadState }, .idle)

    await store.loadProducts()
    try expect(await MainActor.run { store.loadState }, .loaded(expected))
    try expect(await backend.loadCalls, 1)

    // Non-forced reload does not refetch once loaded.
    await store.loadProducts()
    try expect(await backend.loadCalls, 1)

    // Forced reload refetches.
    await store.loadProducts(force: true)
    try expect(await backend.loadCalls, 2)
}

await test("loadProducts handles empty catalog and StoreKit errors gracefully, and recovers on retry") {
    let (defaults, suiteName) = makeSuite()
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let backend = MockTipBackend()
    await backend.configure(products: [], shouldThrow: false)
    let store = await MainActor.run {
        TipJarStore(bundleID: bundleID, backend: backend, defaults: defaults, startListener: false)
    }

    await store.loadProducts()
    let emptyState = await MainActor.run { store.loadState }
    guard case .unavailable = emptyState else {
        throw CheckFailed(description: "expected .unavailable for empty catalog, got \(emptyState)")
    }

    await backend.configure(products: [], shouldThrow: true)
    await store.loadProducts(force: true)
    let errState = await MainActor.run { store.loadState }
    guard case .unavailable = errState else {
        throw CheckFailed(description: "expected .unavailable on error, got \(errState)")
    }

    let expected = sampleProducts()
    await backend.configure(products: expected, shouldThrow: false)
    await store.loadProducts(force: true)
    try expect(await MainActor.run { store.loadState }, .loaded(expected))
}

await test("verified purchase records supporter state, finishes transaction, persists, and deduplicates") {
    let (defaults, suiteName) = makeSuite()
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let backend = MockTipBackend()
    let products = sampleProducts()
    await backend.configure(products: products)
    await backend.setNextOutcome(.verified(transactionID: 9001, productID: products[1].productID))

    let store = await MainActor.run {
        TipJarStore(bundleID: bundleID, backend: backend, defaults: defaults, startListener: false)
    }
    await store.loadProducts()
    await store.purchase(products[1])

    try expect(await MainActor.run { store.isPurchasing }, false)
    try expect(await MainActor.run { store.supporterCount }, 1)
    try expect(await MainActor.run { store.hasSupported }, true)
    try expect(await MainActor.run { store.lastTipTier }, .medium)
    try expect(await backend.finishedTransactionIDs, [9001])

    let feedback = await MainActor.run { store.feedback }
    guard case .thankYou(let tier, _) = feedback else {
        throw CheckFailed(description: "expected .thankYou, got \(feedback)")
    }
    try expect(tier, .medium)

    // Duplicate transaction ID must not double-count.
    await MainActor.run {
        store.recordVerifiedTransaction(id: 9001, productID: products[1].productID)
    }
    try expect(await MainActor.run { store.supporterCount }, 1, "deduplicated")

    // Re-creating store with same defaults restores supporter state.
    let relaunched = await MainActor.run {
        TipJarStore(bundleID: bundleID, backend: backend, defaults: defaults, startListener: false)
    }
    try expect(await MainActor.run { relaunched.supporterCount }, 1)
    try expect(await MainActor.run { relaunched.hasSupported }, true)
    try expect(await MainActor.run { relaunched.lastTipTier }, .medium)
}

await test("cancelled, pending, unverified, and failed outcomes update feedback without granting support") {
    let (defaults, suiteName) = makeSuite()
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let backend = MockTipBackend()
    let products = sampleProducts()
    await backend.configure(products: products)
    let store = await MainActor.run {
        TipJarStore(bundleID: bundleID, backend: backend, defaults: defaults, startListener: false)
    }
    await store.loadProducts()

    // Cancelled twice -> distinct nonces
    await backend.setNextOutcome(.userCancelled)
    await store.purchase(products[0])
    let c1 = await MainActor.run { store.feedback }
    await store.purchase(products[0])
    let c2 = await MainActor.run { store.feedback }
    guard case .cancelled(let n1) = c1, case .cancelled(let n2) = c2 else {
        throw CheckFailed(description: "expected .cancelled twice, got \(c1) and \(c2)")
    }
    try expect(n2 > n1, true, "nonce increments on repeated cancel")

    // Pending (Ask to Buy)
    await backend.setNextOutcome(.pending)
    await store.purchase(products[0])
    let pendingFeedback = await MainActor.run { store.feedback }
    guard case .pending = pendingFeedback else {
        throw CheckFailed(description: "expected .pending")
    }

    // Unverified -> must NOT finish transaction
    await backend.setNextOutcome(.unverified("簽章驗證失敗"))
    await store.purchase(products[0])
    let unverifiedFeedback = await MainActor.run { store.feedback }
    guard case .failed(let msg, _) = unverifiedFeedback else {
        throw CheckFailed(description: "expected .failed on unverified")
    }
    try expect(msg, "簽章驗證失敗")
    try expect(await backend.finishedTransactionIDs, [], "unverified transaction is never finished")

    // Failed
    await backend.setNextOutcome(.failed("網路錯誤"))
    await store.purchase(products[0])
    let failedFeedback = await MainActor.run { store.feedback }
    guard case .failed(let errMsg, _) = failedFeedback else {
        throw CheckFailed(description: "expected .failed")
    }
    try expect(errMsg, "網路錯誤")
    try expect(await MainActor.run { store.supporterCount }, 0)
    try expect(await MainActor.run { store.isPurchasing }, false)
}

await test("background Transaction.updates finishes delayed Ask to Buy approvals and reports unverified") {
    let (defaults, suiteName) = makeSuite()
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let backend = MockTipBackend()
    let products = sampleProducts()
    let store = await MainActor.run {
        TipJarStore(bundleID: bundleID, backend: backend, defaults: defaults, startListener: true)
    }
    // Give the listener task a brief moment to register handlers.
    try? await Task.sleep(for: .milliseconds(30))

    await backend.emitVerifiedUpdate(transactionID: 7777, productID: products[2].productID)
    try expect(await MainActor.run { store.supporterCount }, 1)
    try expect(await MainActor.run { store.lastTipTier }, .large)
    try expect(await backend.finishedTransactionIDs, [7777])

    await backend.emitUnverifiedUpdate(message: "交易驗證失敗")
    let updateFeedback = await MainActor.run { store.feedback }
    guard case .failed(let msg, _) = updateFeedback else {
        throw CheckFailed(description: "expected .failed on unverified update")
    }
    try expect(msg, "交易驗證失敗")
}

        print("RESULT {\"passed\":\(passed),\"failed\":\(failed)}")
        exit(failed == 0 ? 0 : 1)
    }
}
