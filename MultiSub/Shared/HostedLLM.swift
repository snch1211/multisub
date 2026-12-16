//
//  HostedLLM.swift
//  MultiSub
//
//  Built-in Free Hosted AI client backed by the MultiSub Cloudflare Worker.
//  Shared between the host app and the Safari extension.
//
//  Identifies this install with the SHA-256 of a random UUID kept in the
//  shared keychain group (no hardware identifiers). The signed bearer token
//  lives in the keychain too; only the latest daily quota snapshot and the
//  cumulative usage statistics stay in `hosted-state.json` inside the shared
//  App Group folder. Older builds kept the token in that file; it is scrubbed
//  on first read.
//

import CryptoKit
import Foundation
import Security

// MARK: - Data Models

struct HostedQuota: Codable, Equatable, Sendable {
    var scope: String
    var day: String
    var limit: Int
    var used: Int
    var remaining: Int
    var episodeCost: Int
    var movieCost: Int
    var episodesLeft: Int
    var moviesLeft: Int
    var resetAt: String
    var limitedBy: String

    init(
        scope: String = "daily",
        day: String = "",
        limit: Int = 6,
        used: Int = 0,
        remaining: Int = 6,
        episodeCost: Int = 1,
        movieCost: Int = 2,
        episodesLeft: Int = 6,
        moviesLeft: Int = 3,
        resetAt: String = "",
        limitedBy: String = "device"
    ) {
        self.scope = scope
        self.day = day
        self.limit = limit
        self.used = used
        self.remaining = remaining
        self.episodeCost = episodeCost
        self.movieCost = movieCost
        self.episodesLeft = episodesLeft
        self.moviesLeft = moviesLeft
        self.resetAt = resetAt
        self.limitedBy = limitedBy
    }

    enum CodingKeys: String, CodingKey {
        case scope, day, limit, used, remaining, episodeCost, movieCost, episodesLeft, moviesLeft, resetAt, limitedBy
    }

    init(from decoder: Swift.Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        scope = (try? c.decodeIfPresent(String.self, forKey: .scope)) ?? "daily"
        day = (try? c.decodeIfPresent(String.self, forKey: .day)) ?? ""
        limit = (try? c.decodeIfPresent(Int.self, forKey: .limit)) ?? 6
        used = (try? c.decodeIfPresent(Int.self, forKey: .used)) ?? 0
        remaining = (try? c.decodeIfPresent(Int.self, forKey: .remaining)) ?? max(0, limit - used)
        episodeCost = (try? c.decodeIfPresent(Int.self, forKey: .episodeCost)) ?? 1
        movieCost = (try? c.decodeIfPresent(Int.self, forKey: .movieCost)) ?? 2
        episodesLeft = (try? c.decodeIfPresent(Int.self, forKey: .episodesLeft)) ?? (episodeCost > 0 ? remaining / episodeCost : 0)
        moviesLeft = (try? c.decodeIfPresent(Int.self, forKey: .moviesLeft)) ?? (movieCost > 0 ? remaining / movieCost : 0)
        resetAt = (try? c.decodeIfPresent(String.self, forKey: .resetAt)) ?? ""
        limitedBy = (try? c.decodeIfPresent(String.self, forKey: .limitedBy)) ?? "device"
    }

    /// Plist-compatible dictionary for native messaging replies.
    var dictionary: [String: Any] {
        [
            "scope": scope,
            "day": day,
            "limit": limit,
            "used": used,
            "remaining": remaining,
            "episodeCost": episodeCost,
            "movieCost": movieCost,
            "episodesLeft": episodesLeft,
            "moviesLeft": moviesLeft,
            "resetAt": resetAt,
            "limitedBy": limitedBy,
        ]
    }
}

struct HostedUsageStats: Codable, Equatable, Sendable {
    /// Milliseconds since epoch when the hosted AI was first used (0 if never).
    var firstUsedAt: Double = 0
    var totalLines: Int = 0
    var totalRequests: Int = 0
    var totalInputTokens: Int = 0
    var totalOutputTokens: Int = 0
    var totalCostUsd: Double = 0
    /// Requests (and their lines) the server answered from its shared
    /// translation cache: someone already paid for that episode, so they
    /// cost nothing (usage is all zeros). Without these a device that only
    /// ever watched cached episodes shows US$0 with no explanation.
    var cachedRequests: Int = 0
    var cachedLines: Int = 0
    var seenMovieIds: [String] = []

    init() {}

    enum CodingKeys: String, CodingKey {
        case firstUsedAt, totalLines, totalRequests, totalInputTokens, totalOutputTokens, totalCostUsd,
             cachedRequests, cachedLines, seenMovieIds
    }

    /// Adds one metered reply. `costUsd` is the server's estimate for this
    /// request (0 for a cache hit).
    mutating func record(
        lineCount: Int, inputTokens: Int, outputTokens: Int, costUsd: Double,
        cached: Bool, movieId: String, nowMs: Double
    ) {
        if firstUsedAt <= 0 { firstUsedAt = nowMs }
        let lines = max(0, lineCount)
        totalLines += lines
        totalRequests += 1
        totalInputTokens += max(0, inputTokens)
        totalOutputTokens += max(0, outputTokens)
        if costUsd.isFinite { totalCostUsd += max(0, costUsd) }
        if cached {
            cachedRequests += 1
            cachedLines += lines
        }
        if !movieId.isEmpty, !seenMovieIds.contains(movieId) {
            seenMovieIds.append(movieId)
        }
    }

    init(from decoder: Swift.Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        firstUsedAt = (try? c.decodeIfPresent(Double.self, forKey: .firstUsedAt)) ?? 0
        totalLines = (try? c.decodeIfPresent(Int.self, forKey: .totalLines)) ?? 0
        totalRequests = (try? c.decodeIfPresent(Int.self, forKey: .totalRequests)) ?? 0
        totalInputTokens = (try? c.decodeIfPresent(Int.self, forKey: .totalInputTokens)) ?? 0
        totalOutputTokens = (try? c.decodeIfPresent(Int.self, forKey: .totalOutputTokens)) ?? 0
        totalCostUsd = (try? c.decodeIfPresent(Double.self, forKey: .totalCostUsd)) ?? 0
        cachedRequests = (try? c.decodeIfPresent(Int.self, forKey: .cachedRequests)) ?? 0
        cachedLines = (try? c.decodeIfPresent(Int.self, forKey: .cachedLines)) ?? 0
        seenMovieIds = (try? c.decodeIfPresent([String].self, forKey: .seenMovieIds)) ?? []
    }

    /// 「US$0.0123（約 NT$0.4）」 for the About page. Small amounts keep
    /// enough digits to not read as zero.
    var costText: String { Self.costText(usd: totalCostUsd) }

    static let twdPerUsd: Double = 32.0

    static func costText(usd raw: Double) -> String {
        let usd = raw.isFinite ? max(0, raw) : 0
        let twd = usd * twdPerUsd
        let usdText: String
        if usd == 0 { usdText = "US$0" }
        else if usd < 0.0001 { usdText = "不到 US$0.0001" }
        else if usd < 1 { usdText = String(format: "US$%.4f", usd) }
        else { usdText = String(format: "US$%.2f", usd) }
        let twdText: String
        if usd == 0 { twdText = "NT$0" }
        else if twd < 0.1 { twdText = "不到 NT$0.1" }
        else if twd < 10 { twdText = String(format: "約 NT$%.1f", twd) }
        else { twdText = "約 NT$\(Int(twd.rounded()))" }
        return "\(usdText)（\(twdText)）"
    }

    /// Why the cost may be low or zero, or nil when nothing came from cache.
    var cacheNote: String? {
        guard cachedLines > 0 else { return nil }
        if cachedRequests == totalRequests {
            return "這些字幕都已經有人用 AI 處理過，直接用伺服器上的共用結果，所以沒有花到 AI 費用。"
        }
        return "其中 \(cachedLines.formatted()) 句已經有人處理過，直接用伺服器上的共用結果，不另花 AI 費用。"
    }

    var dictionary: [String: Any] {
        [
            "firstUsedAt": firstUsedAt,
            "totalLines": totalLines,
            "totalRequests": totalRequests,
            "totalInputTokens": totalInputTokens,
            "totalOutputTokens": totalOutputTokens,
            "totalCostUsd": totalCostUsd,
            "cachedRequests": cachedRequests,
            "cachedLines": cachedLines,
            "seenMovieIds": seenMovieIds,
        ]
    }
}

struct HostedState: Codable, Equatable, Sendable {
    var deviceHash: String
    var token: String?
    var lastQuota: HostedQuota?
    var usage: HostedUsageStats

    init(
        deviceHash: String,
        token: String? = nil,
        lastQuota: HostedQuota? = nil,
        usage: HostedUsageStats = HostedUsageStats()
    ) {
        self.deviceHash = deviceHash
        self.token = token
        self.lastQuota = lastQuota
        self.usage = usage
    }

    enum CodingKeys: String, CodingKey {
        case deviceHash, token, lastQuota, usage
    }

    /// `token` is only ever decoded (legacy files from builds before the
    /// keychain move); it is never written back to disk.
    func encode(to encoder: Swift.Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(deviceHash, forKey: .deviceHash)
        try c.encodeIfPresent(lastQuota, forKey: .lastQuota)
        try c.encode(usage, forKey: .usage)
    }

    init(from decoder: Swift.Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        deviceHash = (try? c.decodeIfPresent(String.self, forKey: .deviceHash)) ?? ""
        token = try? c.decodeIfPresent(String.self, forKey: .token)
        lastQuota = try? c.decodeIfPresent(HostedQuota.self, forKey: .lastQuota)
        usage = (try? c.decodeIfPresent(HostedUsageStats.self, forKey: .usage)) ?? HostedUsageStats()
    }
}

struct HostedTestResult: Sendable, Equatable {
    let latencyMs: Int
    let sample: String
    let model: String
    let quota: HostedQuota?
}

// MARK: - Errors

enum HostedLLMError: Error, LocalizedError, Sendable, Equatable {
    case quotaExceeded(detail: String, quota: HostedQuota?)
    /// The server's short-term request limit (per device or network, per
    /// minute), not the daily quota. `retryAfter` is the server's
    /// Retry-After in seconds, when it sent one; the extension waits that
    /// long and tries again on its own.
    case rateLimited(String, retryAfter: Int? = nil)
    case authFailed(String)
    case network(String)
    case badResponse(String)
    case provider(Int, String)
    case badRequest(String)
    case consentRequired

    /// Stable error code shared with the extension JS and SwiftUI views.
    var code: String {
        switch self {
        case .quotaExceeded: return "quota-exceeded"
        case .rateLimited: return "rate-limited"
        case .authFailed: return "auth-failed"
        case .network: return "network"
        case .badResponse, .provider: return "provider-error"
        case .badRequest: return "bad-request"
        case .consentRequired: return "consent-required"
        }
    }

    var message: String {
        switch self {
        case .quotaExceeded(let detail, _):
            return detail.isEmpty
                ? "今日免費 AI 額度已用完（每日 6 集劇集或 3 部電影），明天會自動重置，或到設定填入自己的 API Key 繼續使用。"
                : detail
        case .rateLimited(let m, _), .authFailed(let m), .network(let m), .badResponse(let m), .provider(_, let m), .badRequest(let m):
            return m
        case .consentRequired:
            return "使用免費內建 AI 前，請先同意把字幕文字傳送到 MultiSub 伺服器處理。"
        }
    }

    var quota: HostedQuota? {
        if case .quotaExceeded(_, let q) = self { return q }
        return nil
    }

    /// Seconds the server asked to wait before the next request, if any.
    var retryAfter: Int? {
        if case .rateLimited(_, let seconds) = self { return seconds }
        return nil
    }

    var errorDescription: String? { message }
}

// MARK: - Client Actor

actor HostedLLM {
    static let shared = HostedLLM()

    static let baseURLString = "https://multisub-api.ncchen99.workers.dev"
    static let requestTimeout: TimeInterval = 60

    private var registerTask: Task<String, Error>?

    // MARK: - Shared State Helpers

    nonisolated static var stateFileURL: URL {
        MultiSubPaths.sharedRoot.appendingPathComponent("hosted-state.json")
    }

    nonisolated static var fallbackDeviceIDFileURL: URL {
        MultiSubPaths.sharedRoot.appendingPathComponent("hosted-device-id")
    }

    private nonisolated static let stateLock = NSLock()

    /// Fast synchronous read of cumulative hosted usage stats (safe from SwiftUI / appex).
    nonisolated static func readUsage() -> HostedUsageStats {
        loadState().usage
    }

    /// Fast synchronous read of the last known daily quota snapshot.
    nonisolated static func readCachedQuota() -> HostedQuota? {
        loadState().lastQuota
    }

    /// Movie IDs the server refuses outright: anything that is not a real
    /// title would otherwise pool every unidentified video under one key.
    nonisolated static let placeholderMovieIds: Set<String> = [
        "unknown", "fallback", "undefined", "null", "none", "nan", "default", "na", "n_a", "n-a",
    ]

    /// Sanitizes a raw movie ID to `/^[A-Za-z0-9_-]{1,64}$/`. Returns `""`
    /// when nothing usable is left or the ID is a placeholder; callers must
    /// refuse hosted calls in that case instead of inventing an ID.
    nonisolated static func sanitizeMovieId(_ raw: String?) -> String {
        guard let raw else { return "" }
        let filtered = raw.unicodeScalars.filter { scalar in
            scalar.isASCII && (
                (scalar.value >= 0x30 && scalar.value <= 0x39) || // 0-9
                (scalar.value >= 0x41 && scalar.value <= 0x5A) || // A-Z
                (scalar.value >= 0x61 && scalar.value <= 0x7A) || // a-z
                scalar == "_" || scalar == "-"
            )
        }
        let cleaned = String(String.UnicodeScalarView(filtered).prefix(64))
        if cleaned.isEmpty || isPlaceholderMovieId(cleaned) { return "" }
        return cleaned
    }

    nonisolated static func requireValidMovieId(_ raw: String?) throws -> String {
        let id = sanitizeMovieId(raw)
        guard !id.isEmpty else {
            throw HostedLLMError.badRequest("無法辨識這部影片，免費內建 AI 需要 Netflix 影片編號；請重新整理頁面再試一次。")
        }
        return id
    }

    nonisolated static func isPlaceholderMovieId(_ id: String) -> Bool {
        let lower = id.lowercased()
        if placeholderMovieIds.contains(lower) { return true }
        return lower.unicodeScalars.allSatisfy { $0 == "_" || $0 == "-" }
    }

    /// 64-char lowercase hex SHA-256 of this install's random device ID.
    /// Cached for the life of the process (P-13).
    nonisolated static func deviceHash() -> String {
        HostedSecrets.deviceHash()
    }

    nonisolated static func loadState() -> HostedState {
        let (state, needsRewrite) = decodeState(at: stateFileURL)
        if needsRewrite {
            // Rewrite once so a legacy plaintext token leaves the shared folder.
            return updateState { _ in }
        }
        return state
    }

    @discardableResult
    private nonisolated static func updateState(_ mutate: (inout HostedState) -> Void) -> HostedState {
        let url = stateFileURL
        var result = HostedState(deviceHash: deviceHash())
        coordinatedWrite(at: url) { writeURL in
            var state = loadState(from: writeURL)
            mutate(&state)
            state.token = nil
            if let data = try? JSONEncoder().encode(state) {
                try? data.write(to: writeURL, options: .atomic)
            }
            result = state
        }
        return result
    }

    private nonisolated static func loadState(from url: URL) -> HostedState {
        decodeState(at: url).state
    }

    private nonisolated static func decodeState(at url: URL) -> (state: HostedState, needsRewrite: Bool) {
        let hash = deviceHash()
        guard let data = try? Data(contentsOf: url),
              var decoded = try? JSONDecoder().decode(HostedState.self, from: data)
        else {
            return (HostedState(deviceHash: hash), false)
        }
        let changed = migrateLegacyState(&decoded, currentHash: hash)
        return (decoded, changed)
    }

    /// Legacy `hosted-state.json` files carried the bearer token in plaintext
    /// and a device hash derived from the hardware UUID. Usage statistics and
    /// the quota snapshot are kept; the token is dropped from disk (it was
    /// bound to the old hardware hash, so the next call registers again with
    /// the keychain ID). Returns `true` when the file needs rewriting.
    @discardableResult
    nonisolated static func migrateLegacyState(_ state: inout HostedState, currentHash: String) -> Bool {
        var changed = false
        if state.token != nil {
            state.token = nil
            changed = true
        }
        if state.deviceHash != currentHash {
            state.deviceHash = currentHash
            changed = true
        }
        return changed
    }

    private nonisolated static func coordinatedWrite(at url: URL, _ body: (URL) -> Void) {
        stateLock.lock()
        defer { stateLock.unlock() }
        var coordinationError: NSError?
        NSFileCoordinator(filePresenter: nil).coordinate(
            writingItemAt: url, options: .forMerging, error: &coordinationError
        ) { writeURL in
            body(writeURL)
        }
        if coordinationError != nil { body(url) }
    }

    private nonisolated static var appVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.3.0"
    }

    private nonisolated static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = requestTimeout
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    // MARK: - Public API

    func fetchQuota(timeout: TimeInterval? = nil) async throws -> HostedQuota {
        let data = try await authedRequest(path: "/v1/quota", method: "GET", body: nil, timeout: timeout)
        let decoded = try decode(QuotaResponse.self, from: data)
        Self.updateState { $0.lastQuota = decoded.quota }
        return decoded.quota
    }

    func testEngine(targetLang: String = "zh-TW") async throws -> HostedTestResult {
        let payload = TestRequest(targetLang: targetLang)
        let body = try JSONEncoder().encode(payload)
        let data = try await authedRequest(path: "/v1/test", method: "POST", body: body)
        let decoded = try decode(TestResponse.self, from: data)
        if let quota = decoded.quota {
            Self.updateState { $0.lastQuota = quota }
        }
        return HostedTestResult(
            latencyMs: decoded.latencyMs,
            sample: decoded.sample,
            model: decoded.model ?? "",
            quota: decoded.quota
        )
    }

    func translateLines(
        movieId: String,
        totalCues: Int?,
        isMovie: Bool?,
        lines: [String],
        targetLang: String,
        reference: [String?]?,
        glossary: [String: String]?
    ) async throws -> [String] {
        guard !lines.isEmpty else { return [] }
        let safeMovieId = try Self.requireValidMovieId(movieId)
        let payload = TranslateRequest(
            movieId: safeMovieId,
            totalCues: totalCues,
            isMovie: isMovie,
            lines: lines,
            targetLang: targetLang,
            reference: reference,
            glossary: glossary
        )
        let body = try JSONEncoder().encode(payload)
        let data = try await authedRequest(path: "/v1/translate", method: "POST", body: body)
        let decoded = try decode(TranslateResponse.self, from: data)
        recordMeteredCall(movieId: safeMovieId, lineCount: lines.count, usage: decoded.usage, cached: decoded.cached ?? false, quota: decoded.quota)
        return decoded.translations
    }

    func extractGlossary(
        movieId: String,
        totalCues: Int?,
        isMovie: Bool?,
        pairs: [(source: String, reference: String)],
        targetLang: String
    ) async throws -> [String: String] {
        guard !pairs.isEmpty else { return [:] }
        let safeMovieId = try Self.requireValidMovieId(movieId)
        let payload = GlossaryRequest(
            movieId: safeMovieId,
            totalCues: totalCues,
            isMovie: isMovie,
            pairs: pairs.map { GlossaryPair(source: $0.source, reference: $0.reference) },
            targetLang: targetLang
        )
        let body = try JSONEncoder().encode(payload)
        let data = try await authedRequest(path: "/v1/extract-glossary", method: "POST", body: body)
        let decoded = try decode(GlossaryResponse.self, from: data)
        recordMeteredCall(movieId: safeMovieId, lineCount: pairs.count, usage: decoded.usage, cached: decoded.cached ?? false, quota: decoded.quota)
        return decoded.glossary
    }

    func annotateLines(
        movieId: String,
        totalCues: Int?,
        isMovie: Bool?,
        lines: [String],
        context: [String],
        reference: [String?]?,
        candidates: [[String]]?,
        sourceLang: String,
        targetLang: String,
        level: String
    ) async throws -> [[Annotation]] {
        guard !lines.isEmpty else { return [] }
        let safeMovieId = try Self.requireValidMovieId(movieId)
        let payload = AnnotateRequest(
            movieId: safeMovieId,
            totalCues: totalCues,
            isMovie: isMovie,
            lines: lines,
            context: context,
            reference: reference,
            candidates: candidates,
            sourceLang: sourceLang,
            targetLang: targetLang,
            level: level
        )
        let body = try JSONEncoder().encode(payload)
        let data = try await authedRequest(path: "/v1/annotate", method: "POST", body: body)
        let decoded = try decode(AnnotateResponse.self, from: data)
        recordMeteredCall(movieId: safeMovieId, lineCount: lines.count, usage: decoded.usage, cached: decoded.cached ?? false, quota: decoded.quota)
        return decoded.annotations
    }

    func extractVocabSegment(
        movieId: String,
        totalCues: Int?,
        isMovie: Bool?,
        lines: [String],
        targetLang: String
    ) async throws -> [RawVocabEntry] {
        guard !lines.isEmpty else { return [] }
        let safeMovieId = try Self.requireValidMovieId(movieId)
        let payload = ExtractVocabRequest(
            movieId: safeMovieId,
            totalCues: totalCues,
            isMovie: isMovie,
            lines: lines,
            targetLang: targetLang
        )
        let body = try JSONEncoder().encode(payload)
        let data = try await authedRequest(path: "/v1/extract-vocab", method: "POST", body: body)
        let decoded = try decode(ExtractVocabResponse.self, from: data)
        recordMeteredCall(movieId: safeMovieId, lineCount: lines.count, usage: decoded.usage, cached: decoded.cached ?? false, quota: decoded.quota)
        return decoded.entries.compactMap { entry -> RawVocabEntry? in
            let word = entry.word.trimmingCharacters(in: .whitespacesAndNewlines)
            let lemma = entry.lemma.trimmingCharacters(in: .whitespacesAndNewlines)
            let defEn = entry.definitionEn.trimmingCharacters(in: .whitespacesAndNewlines)
            let trans = entry.translation.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !word.isEmpty, !lemma.isEmpty, !defEn.isEmpty, !trans.isEmpty else { return nil }
            return RawVocabEntry(
                word: word,
                lemma: lemma,
                pos: entry.pos.trimmingCharacters(in: .whitespacesAndNewlines),
                cefr: entry.cefr.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
                definitionEn: defEn,
                translation: trans,
                example: entry.example.trimmingCharacters(in: .whitespacesAndNewlines),
                exampleTranslation: entry.exampleTranslation.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
    }

    // MARK: - Auth & HTTP Transport

    private func ensureToken(forceRefresh: Bool = false, timeout: TimeInterval? = nil) async throws -> String {
        // H-3: no request (not even registration) before the user agreed.
        guard MultiSubConfig.load().hasHostedConsent else { throw HostedLLMError.consentRequired }
        if !forceRefresh, let existing = HostedSecrets.token(), !existing.isEmpty {
            return existing
        }
        if let inFlight = registerTask {
            return try await inFlight.value
        }
        let task = Task<String, Error> {
            let hash = Self.deviceHash()
            let payload = RegisterRequest(deviceHash: hash, platform: "safari", version: Self.appVersion)
            let body = try JSONEncoder().encode(payload)
            let (data, response) = try await Self.sendRaw(
                path: "/v1/register",
                method: "POST",
                token: nil,
                body: body,
                timeout: timeout
            )
            if !(200..<300).contains(response.statusCode) {
                throw Self.classifyError(status: response.statusCode, data: data)
            }
            let decoded = try Self.decodeResponse(RegisterResponse.self, from: data)
            guard decoded.ok, !decoded.token.isEmpty else {
                throw HostedLLMError.authFailed("無法註冊 MultiSub 免費 AI 服務。")
            }
            HostedSecrets.setToken(decoded.token)
            Self.updateState { state in
                state.deviceHash = hash
                if let quota = decoded.quota { state.lastQuota = quota }
            }
            return decoded.token
        }
        registerTask = task
        defer { registerTask = nil }
        return try await task.value
    }

    private func authedRequest(
        path: String,
        method: String,
        body: Data?,
        timeout: TimeInterval? = nil
    ) async throws -> Data {
        var token = try await ensureToken(forceRefresh: false, timeout: timeout)
        for attempt in 0..<2 {
            let (data, response) = try await Self.sendRaw(
                path: path,
                method: method,
                token: token,
                body: body,
                timeout: timeout
            )
            if (200..<300).contains(response.statusCode) {
                return data
            }
            if response.statusCode == 401 && attempt == 0 {
                HostedSecrets.clearToken()
                token = try await ensureToken(forceRefresh: true, timeout: timeout)
                continue
            }
            throw Self.classifyError(status: response.statusCode, data: data,
                                     retryAfter: response.value(forHTTPHeaderField: "Retry-After"))
        }
        throw HostedLLMError.authFailed("免費 AI 驗證失敗，請稍後再試。")
    }

    private nonisolated static func sendRaw(
        path: String,
        method: String,
        token: String?,
        body: Data?,
        timeout: TimeInterval?
    ) async throws -> (Data, HTTPURLResponse) {
        guard let url = URL(string: baseURLString + path) else {
            throw HostedLLMError.network("免費 AI 服務網址無效。")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout ?? requestTimeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw HostedLLMError.badResponse("免費 AI 服務回傳格式不正確。")
            }
            return (data, http)
        } catch let error as HostedLLMError {
            throw error
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw HostedLLMError.network(networkMessage(error))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw HostedLLMError.network("網路錯誤：\(error.localizedDescription)")
        }
    }

    /// Maps an error reply to a HostedLLMError. A 429 is the daily quota only
    /// when the server says so (`quota-exceeded`, or nothing left); any other
    /// 429 is the per-minute request limit, which passes by itself.
    nonisolated static func classifyError(status: Int, data: Data, retryAfter: String? = nil) -> HostedLLMError {
        let parsed = try? JSONDecoder().decode(ErrorEnvelope.self, from: data)
        let code = parsed?.error ?? ""
        let detail = parsed?.detail?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if let quota = parsed?.quota {
            updateState { $0.lastQuota = quota }
        }
        if code == "quota-exceeded" || (status == 429 && parsed?.quota?.remaining == 0) {
            return .quotaExceeded(detail: detail, quota: parsed?.quota)
        }
        if code == "rate-limited" || status == 429 {
            // The server's detail is English ("too many requests, slow down").
            return .rateLimited("請求太頻繁，稍後會自動重試。", retryAfter: parseRetryAfter(retryAfter))
        }
        if code == "auth-failed" || status == 401 || status == 403 {
            return .authFailed(detail.isEmpty ? "免費 AI 驗證失敗，請稍後再試。" : detail)
        }
        if !detail.isEmpty {
            return .provider(status, detail)
        }
        return .provider(status, "免費 AI 服務暫時出錯（HTTP \(status)），請稍後再試。")
    }

    /// Retry-After as whole seconds (the server sends delta-seconds, never a
    /// date); nil when missing or unusable.
    nonisolated static func parseRetryAfter(_ value: String?) -> Int? {
        guard let value, let seconds = Int(value.trimmingCharacters(in: .whitespaces)), seconds >= 0 else { return nil }
        return min(seconds, 24 * 3600)
    }

    private nonisolated static func networkMessage(_ error: URLError) -> String {
        switch error.code {
        case .timedOut:
            return "連線逾時，請檢查網路後再試。"
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
            return "沒有網路連線。"
        case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
            return "連不上 MultiSub 免費 AI 伺服器，請檢查網路。"
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot:
            return "無法建立安全連線。"
        default:
            return "網路錯誤（\(error.code.rawValue)）。"
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try Self.decodeResponse(type, from: data)
    }

    private nonisolated static func decodeResponse<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            if let envelope = try? JSONDecoder().decode(ErrorEnvelope.self, from: data), envelope.ok == false {
                throw classifyError(status: 502, data: data)
            }
            throw HostedLLMError.badResponse("免費 AI 服務回傳格式不正確。")
        }
    }

    private func recordMeteredCall(movieId: String, lineCount: Int, usage: WireUsageStats?, cached: Bool, quota: HostedQuota?) {
        let nowMs = (Date().timeIntervalSince1970 * 1000).rounded()
        Self.updateState { state in
            if let quota {
                state.lastQuota = quota
            }
            state.usage.record(
                lineCount: lineCount,
                inputTokens: usage?.inputTokens ?? 0,
                outputTokens: usage?.outputTokens ?? 0,
                costUsd: usage?.estimatedCostUsd ?? 0,
                cached: cached,
                movieId: movieId,
                nowMs: nowMs
            )
        }
    }
}

// MARK: - Wire Payloads

private struct RegisterRequest: Encodable {
    let deviceHash: String
    let platform: String
    let version: String
}

private struct RegisterResponse: Decodable {
    let ok: Bool
    let token: String
    let quota: HostedQuota?
}

private struct QuotaResponse: Decodable {
    let ok: Bool
    let quota: HostedQuota
}

private struct TestRequest: Encodable {
    let targetLang: String
}

private struct TestResponse: Decodable {
    let ok: Bool
    let latencyMs: Int
    let sample: String
    let model: String?
    let quota: HostedQuota?
}

private struct WireUsageStats: Decodable {
    let inputTokens: Int
    let outputTokens: Int
    let estimatedCostUsd: Double

    enum CodingKeys: String, CodingKey {
        case inputTokens, outputTokens, estimatedCostUsd
    }

    init(from decoder: Swift.Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        inputTokens = (try? c.decodeIfPresent(Int.self, forKey: .inputTokens)) ?? 0
        outputTokens = (try? c.decodeIfPresent(Int.self, forKey: .outputTokens)) ?? 0
        estimatedCostUsd = (try? c.decodeIfPresent(Double.self, forKey: .estimatedCostUsd)) ?? 0
    }
}

private struct TranslateRequest: Encodable {
    let movieId: String
    let totalCues: Int?
    let isMovie: Bool?
    let lines: [String]
    let targetLang: String
    let reference: [String?]?
    let glossary: [String: String]?
}

private struct TranslateResponse: Decodable {
    let ok: Bool
    let translations: [String]
    let model: String?
    let cached: Bool?
    let usage: WireUsageStats?
    let quota: HostedQuota?
}

private struct GlossaryPair: Encodable {
    let source: String
    let reference: String
}

private struct GlossaryRequest: Encodable {
    let movieId: String
    let totalCues: Int?
    let isMovie: Bool?
    let pairs: [GlossaryPair]
    let targetLang: String
}

private struct GlossaryResponse: Decodable {
    let ok: Bool
    let glossary: [String: String]
    let model: String?
    let cached: Bool?
    let usage: WireUsageStats?
    let quota: HostedQuota?
}

private struct AnnotateRequest: Encodable {
    let movieId: String
    let totalCues: Int?
    let isMovie: Bool?
    let lines: [String]
    let context: [String]
    let reference: [String?]?
    let candidates: [[String]]?
    let sourceLang: String
    let targetLang: String
    let level: String
}

private struct AnnotateResponse: Decodable {
    let ok: Bool
    let annotations: [[Annotation]]
    let model: String?
    let cached: Bool?
    let usage: WireUsageStats?
    let quota: HostedQuota?
}

private struct ExtractVocabRequest: Encodable {
    let movieId: String
    let totalCues: Int?
    let isMovie: Bool?
    let lines: [String]
    let targetLang: String
}

private struct WireVocabEntry: Decodable {
    let word: String
    let lemma: String
    let pos: String
    let cefr: String
    let definitionEn: String
    let translation: String
    let example: String
    let exampleTranslation: String

    enum CodingKeys: String, CodingKey {
        case word, lemma, pos, cefr, definitionEn, translation, example, exampleTranslation
    }

    init(from decoder: Swift.Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        word = (try? c.decodeIfPresent(String.self, forKey: .word)) ?? ""
        lemma = (try? c.decodeIfPresent(String.self, forKey: .lemma)) ?? ""
        pos = (try? c.decodeIfPresent(String.self, forKey: .pos)) ?? ""
        cefr = (try? c.decodeIfPresent(String.self, forKey: .cefr)) ?? ""
        definitionEn = (try? c.decodeIfPresent(String.self, forKey: .definitionEn)) ?? ""
        translation = (try? c.decodeIfPresent(String.self, forKey: .translation)) ?? ""
        example = (try? c.decodeIfPresent(String.self, forKey: .example)) ?? ""
        exampleTranslation = (try? c.decodeIfPresent(String.self, forKey: .exampleTranslation)) ?? ""
    }
}

private struct ExtractVocabResponse: Decodable {
    let ok: Bool
    let entries: [WireVocabEntry]
    let model: String?
    let cached: Bool?
    let usage: WireUsageStats?
    let quota: HostedQuota?
}

private struct ErrorEnvelope: Decodable {
    let ok: Bool?
    let error: String?
    let detail: String?
    let quota: HostedQuota?
}

// MARK: - Keychain-backed identity & token (M-2 / M-3)

/// Where the hosted device ID and bearer token are kept. The real store is
/// the shared data-protection keychain; tests swap in `HostedMemorySecrets`.
protocol HostedSecretBackend: AnyObject, Sendable {
    func read(_ account: String) -> String?
    /// Returns `false` when the value could not be stored persistently.
    @discardableResult func write(_ account: String, _ value: String) -> Bool
    func delete(_ account: String)
}

final class HostedKeychainSecrets: HostedSecretBackend, @unchecked Sendable {
    static let service = "MultiSub Hosted AI"

    func read(_ account: String) -> String? {
        var query = baseQuery(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let value = String(data: data, encoding: .utf8),
              !value.isEmpty
        else { return nil }
        return value
    }

    @discardableResult
    func write(_ account: String, _ value: String) -> Bool {
        let attributes: [String: Any] = [
            kSecValueData as String: Data(value.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        var status = SecItemUpdate(baseQuery(account) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var add = baseQuery(account)
            add.merge(attributes) { _, new in new }
            add[kSecAttrLabel as String] = "MultiSub – Hosted AI"
            status = SecItemAdd(add as CFDictionary, nil)
        }
        return status == errSecSuccess
    }

    func delete(_ account: String) {
        SecItemDelete(baseQuery(account) as CFDictionary)
    }

    private func baseQuery(_ account: String) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: account,
            kSecUseDataProtectionKeychain as String: true,
        ]
        if let group = AppIdentity.keychainAccessGroup {
            query[kSecAttrAccessGroup as String] = group
        }
        return query
    }
}

final class HostedMemorySecrets: HostedSecretBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]
    private let persistent: Bool

    init(persistent: Bool = true) { self.persistent = persistent }

    func read(_ account: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return values[account]
    }

    @discardableResult
    func write(_ account: String, _ value: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard persistent else { return false }
        values[account] = value
        return true
    }

    func delete(_ account: String) {
        lock.lock(); defer { lock.unlock() }
        values[account] = nil
    }
}

enum HostedSecrets {
    static let deviceIDAccount = "device-id"
    static let tokenAccount = "token"
    private static let hashPrefix = "multisub-safari-v2:"

    private static let lock = NSLock()
    nonisolated(unsafe) private static var backend: HostedSecretBackend = HostedKeychainSecrets()
    nonisolated(unsafe) private static var cachedDeviceID: String?
    nonisolated(unsafe) private static var cachedHash: String?
    nonisolated(unsafe) private static var cachedToken: String?
    /// Where the device ID goes when the keychain refuses it (builds signed
    /// without the keychain group, the native test harness). It is a random
    /// UUID, not a secret, so the App Group folder is an acceptable fallback.
    nonisolated(unsafe) private static var fallbackFileURL: () -> URL = { HostedLLM.fallbackDeviceIDFileURL }

    /// Test hook: swap the backend and forget every cached value.
    static func useBackend(_ newBackend: HostedSecretBackend, fallbackFile: URL? = nil) {
        lock.lock(); defer { lock.unlock() }
        backend = newBackend
        if let fallbackFile { fallbackFileURL = { fallbackFile } }
        cachedDeviceID = nil
        cachedHash = nil
        cachedToken = nil
    }

    /// Random per-install UUID. Read from the keychain, else from the legacy
    /// App Group file (and moved into the keychain), else generated.
    static func deviceID() -> String {
        lock.lock(); defer { lock.unlock() }
        if let cachedDeviceID { return cachedDeviceID }
        let id: String
        if let stored = backend.read(deviceIDAccount), isValidDeviceID(stored) {
            id = stored
        } else {
            let file = fallbackFileURL()
            let fromFile = (try? String(contentsOf: file, encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let candidate = fromFile.flatMap { isValidDeviceID($0) ? $0 : nil } ?? UUID().uuidString.lowercased()
            if backend.write(deviceIDAccount, candidate) {
                try? FileManager.default.removeItem(at: file)
                id = candidate
            } else if let raced = backend.read(deviceIDAccount), isValidDeviceID(raced) {
                // The app and the extension created one at the same moment;
                // the other process's item won, so share it.
                id = raced
            } else {
                try? Data(candidate.utf8).write(to: file, options: .atomic)
                id = candidate
            }
        }
        cachedDeviceID = id
        return id
    }

    static func deviceHash() -> String {
        if let hash = lock.withLock({ cachedHash }) { return hash }
        let id = deviceID()
        let digest = SHA256.hash(data: Data((hashPrefix + id).utf8))
        let hash = digest.map { String(format: "%02x", $0) }.joined()
        lock.withLock { cachedHash = hash }
        return hash
    }

    static func token() -> String? {
        lock.lock(); defer { lock.unlock() }
        if let cachedToken { return cachedToken }
        cachedToken = backend.read(tokenAccount)
        return cachedToken
    }

    /// Stores the token in the keychain; if that fails the token is kept in
    /// memory only (never in a plaintext file) and is re-registered next launch.
    static func setToken(_ token: String) {
        lock.lock(); defer { lock.unlock() }
        backend.write(tokenAccount, token)
        cachedToken = token
    }

    static func clearToken() {
        lock.lock(); defer { lock.unlock() }
        backend.delete(tokenAccount)
        cachedToken = nil
    }

    static func isValidDeviceID(_ value: String) -> Bool {
        UUID(uuidString: value) != nil
    }
}
