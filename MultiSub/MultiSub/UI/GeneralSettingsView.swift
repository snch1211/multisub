//
//  GeneralSettingsView.swift
//  MultiSub
//
//  一般設定, one flat grouped Form (no boxes inside sections):
//  - 第一次使用: two numbered steps (enable the extension, allow Netflix)
//    that tick themselves off and fold away (SetupGuideSection)
//  - 字幕模式: three tiles with a mini preview, language, level (annotate only)
//  - AI 引擎: 內建 AI | 自備金鑰. The built-in AI is locked behind
//    「需要先同意使用條款」 until the data-use notice (also shown on first
//    launch) is agreed to; then today's quota shows as a meter (已用 N%).
//    Nothing is said about an engine that works.
//  - 快取與更新, collapsed
//

import AppKit
import SwiftUI

@MainActor
struct GeneralSettingsView: View {
    private enum PendingMemoryAction {
        case select(String)
        case download(String)

        var modelID: String {
            switch self {
            case .select(let id), .download(let id): return id
            }
        }
    }

    @Environment(ConfigStore.self) private var configStore
    @Environment(ModelDownloadManager.self) private var downloadManager
    @Environment(AppRouter.self) private var router
    #if !APP_STORE
    @Environment(UpdateChecker.self) private var updateChecker
    @Environment(UpdateDownloadManager.self) private var updateDownloadManager
    #endif

    // Safari extension banner
    @State private var extensionState: SafariExtensionState = .checking
    /// 第一次使用 guide: folded by the user; a step ticks itself off.
    @AppStorage("setupGuideCollapsed") private var setupGuideCollapsed = false
    @State private var netflixAccessSeen = SetupProgress.netflixAccessSeen

    // Hosted AI & Engine status
    @State private var engineStatus: EngineStatus?
    @State private var quota: HostedQuota? = HostedLLM.readCachedQuota()
    @State private var refreshingQuota = false
    @State private var testingHosted = false

    // AI engine: which half is shown, and the data-use notice (H-3)
    private enum EngineChoice: Hashable { case hosted, byok }
    @State private var engineChoice: EngineChoice = .hosted
    @State private var didChooseEngineView = false
    @State private var showConsentSheet = false
    @State private var consentFromGate = false
    /// 不同意 on the data-use notice; the first-launch notice isn't shown again.
    @AppStorage("hostedConsentDeclinedAt") private var hostedDeclinedAt: Double = 0

    // Collapsible advanced sections
    @State private var showAdvancedEngine = false
    @State private var showCacheMaintenance = false
    @State private var showCacheDetailSheet = false

    // Local MLX model management (inside advanced engine disclosure)
    @State private var selectedModelID = ""
    @State private var extraModelEntries: [ModelCatalogEntry] = []
    @State private var diskSizes: [String: Int64] = [:]
    @State private var unfinishedSizes: [String: Int64] = [:]
    @State private var showsDownloadableModels = false
    @State private var loadedModelID: String?
    @State private var pendingMemoryAction: PendingMemoryAction?
    @State private var showForceConfirm = false
    @State private var deleteBlockedMessage = ""
    @State private var showDeleteBlocked = false
    @State private var idleUnloadMinutes = MultiSubConfig.defaultIdleUnloadMinutes

    // Cache maintenance summary (inside cache & maintenance disclosure)
    @State private var cacheEntries: [CacheEntry] = []
    @State private var cacheSyncedAt: Date?
    @State private var cacheNote: String?
    @State private var showClearAllCacheConfirm = false

    private var prefs: SharedPrefs { configStore.config.prefs ?? SharedPrefs() }
    private var mode: SubtitleMode { SubtitleMode(rawValue: prefs.effectiveMode) ?? .netflix }
    private var targetLang: String { prefs.effectiveTargetLang }
    private var level: String { prefs.effectiveAnnotateLevel }

    private var isHostedActive: Bool {
        (engineStatus?.active ?? "hosted") == "hosted"
    }

    var body: some View {
        Form {
            if extensionState != .checking {
                SetupGuideSection(
                    extensionState: extensionState,
                    netflixAccessSeen: netflixAccessSeen,
                    collapsed: $setupGuideCollapsed
                )
            }

            subtitlePrefsSection
            aiEngineSection
            cacheMaintenanceSection
        }
        .formStyle(.grouped)
        .sheet(isPresented: $showConsentSheet) {
            HostedConsentSheet(onAgree: agreeToHostedConsent, onDecline: declineHostedConsent)
        }
        .sheet(isPresented: $showCacheDetailSheet) {
            VStack(spacing: 0) {
                HStack {
                    Text("快取明細")
                        .font(.headline)
                    Spacer()
                    Button("完成") {
                        showCacheDetailSheet = false
                        reloadCacheSummary()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .padding()
                Divider()
                CacheManagementView()
            }
            .frame(minWidth: 640, minHeight: 420)
        }
        .onChange(of: idleUnloadMinutes) { _, _ in commitIdleUnload() }
        .onChange(of: selectedModelID) { oldValue, newValue in handleModelSelection(oldValue: oldValue, newValue: newValue) }
        .onChange(of: configStore.config) { _, newValue in
            selectedModelID = newValue.modelID
            idleUnloadMinutes = newValue.idleUnloadMinutes
            Task { await refreshEngineStatus() }
        }
        .onChange(of: downloadManager.activeDownloadIDs) { _, _ in refreshDiskSizes() }
        .onChange(of: router.requestedExpandAdvancedEngine) { _, expand in
            if expand {
                engineChoice = .byok
                router.requestedExpandAdvancedEngine = false
            }
        }
        .onChange(of: router.requestedExpandCacheMaintenance) { _, expand in
            if expand {
                showCacheMaintenance = true
                router.requestedExpandCacheMaintenance = false
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task {
                extensionState = await SafariExtensionState.fetch()
                netflixAccessSeen = SetupProgress.netflixAccessSeen
                quota = HostedLLM.readCachedQuota()
                await refreshEngineStatus()
                reloadCacheSummary()
            }
        }
        .task {
            selectedModelID = configStore.config.modelID
            idleUnloadMinutes = configStore.config.idleUnloadMinutes
            if !didChooseEngineView {
                didChooseEngineView = true
                engineChoice = initialEngineChoice()
            }
            if router.requestedExpandAdvancedEngine {
                engineChoice = .byok
                router.requestedExpandAdvancedEngine = false
            }
            // First launch: the data-use notice, once (until agreed or declined).
            if !configStore.config.hasHostedConsent && hostedDeclinedAt == 0 {
                consentFromGate = false
                showConsentSheet = true
            }
            if router.requestedExpandCacheMaintenance {
                showCacheMaintenance = true
                router.requestedExpandCacheMaintenance = false
            }
            extensionState = await SafariExtensionState.fetch()
            await refreshEngineStatus()
            refreshAllModels()
            reloadCacheSummary()
            if downloadableEntries.contains(where: { downloadManager.downloads[$0.id] != nil }) {
                showsDownloadableModels = true
            }
            if quota == nil {
                await refreshQuotaFromServer()
            }
            while !Task.isCancelled {
                if !netflixAccessSeen { netflixAccessSeen = SetupProgress.netflixAccessSeen }
                await refreshLoadedModelState()
                refreshDiskSizes()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    // MARK: - 字幕模式

    private var subtitlePrefsSection: some View {
        Section {
            ModeTilePicker(selection: modeBinding)
                .padding(.vertical, 4)

            Picker("字幕語言", selection: targetLangBinding) {
                ForEach(languageOptions) { option in
                    Text(option.label).tag(option.id)
                }
            }

            if mode == .annotate {
                Picker("難字程度", selection: levelBinding) {
                    ForEach(SubtitleChoices.levels) { option in
                        Text(option.label).tag(option.id)
                    }
                }
                .pickerStyle(.segmented)
            }
        } header: {
            Text("字幕模式")
        }
    }

    // MARK: - AI 引擎

    private var aiEngineSection: some View {
        Section {
            Picker("AI 引擎", selection: engineChoiceBinding) {
                Label("內建 AI", systemImage: "sparkles").tag(EngineChoice.hosted)
                Label("自備金鑰", systemImage: "key").tag(EngineChoice.byok)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            switch engineChoice {
            case .hosted:
                hostedRows
            case .byok:
                EngineSetupView()
                DisclosureGroup("本機模型", isExpanded: $showAdvancedEngine) {
                    localModelsSubgroup
                }
            }
        } header: {
            Text("AI 引擎")
        }
        .alert(ModelMemoryAdvisor.confirmationTitle(sizeKnown: pendingSizeKnown), isPresented: $showForceConfirm) {
            Button(pendingIsDownload ? "仍要下載" : "仍要使用", role: .destructive) {
                switch pendingMemoryAction {
                case .select(let id): commitSelection(id)
                case .download(let id): downloadManager.start(modelID: id)
                case nil: break
                }
                pendingMemoryAction = nil
            }
            Button("取消", role: .cancel) { pendingMemoryAction = nil }
        } message: {
            Text(ModelMemoryAdvisor.confirmationMessage(sizeKnown: pendingSizeKnown))
        }
        .alert("無法刪除模型", isPresented: $showDeleteBlocked) {
            Button("好", role: .cancel) {}
        } message: {
            Text(deleteBlockedMessage)
        }
    }

    private var engineChoiceBinding: Binding<EngineChoice> {
        Binding(
            get: { engineChoice },
            set: { newValue in
                engineChoice = newValue
                // Picking the locked built-in AI brings up the notice right away.
                if newValue == .hosted && !configStore.config.hasHostedConsent {
                    consentFromGate = true
                    showConsentSheet = true
                }
            }
        )
    }

    /// The half in use; the built-in AI unless your own key or local model is
    /// set, or the notice was declined.
    private func initialEngineChoice() -> EngineChoice {
        switch configStore.config.engine {
        case .cloud, .local: return .byok
        case .hosted: return .hosted
        case .auto:
            if let active = engineStatus?.active, active != "hosted" { return .byok }
            return !configStore.config.hasHostedConsent && hostedDeclinedAt > 0 ? .byok : .hosted
        }
    }

    @ViewBuilder
    private var hostedRows: some View {
        if !configStore.config.hasHostedConsent {
            LabeledContent {
                Button {
                    consentFromGate = true
                    showConsentSheet = true
                } label: {
                    Label("需要先同意使用條款", systemImage: "lock")
                }
            } label: {
                Text("免費，不用金鑰")
                    .foregroundStyle(.secondary)
            }
        } else {
            HostedQuotaMeter(quota: quota)

            HStack(spacing: 10) {
                if !isHostedActive {
                    Button("改用內建 AI") { switchBackToHosted() }
                        .buttonStyle(.borderedProminent)
                }
                Button("測試連線") { runHostedTest() }
                    .disabled(testingHosted)
                Button("更新額度", systemImage: "arrow.clockwise") {
                    Task { await refreshQuotaFromServer(announce: true) }
                }
                .disabled(refreshingQuota)
                if testingHosted || refreshingQuota {
                    ProgressView().controlSize(.small)
                }
                Spacer()
            }
        }
    }

    @ViewBuilder
    private var localModelsSubgroup: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("這台 Mac 有 \(ModelCatalog.formatBytes(Int64(ProcessInfo.processInfo.physicalMemory))) 記憶體，橘燈表示偏大，紅燈表示可能跑不動。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.top, 2)

        if !downloadedEntries.isEmpty {
            Picker("選用本機模型", selection: $selectedModelID) {
                ForEach(downloadedEntries) { entry in
                    Text(rowLabel(for: entry)).tag(entry.id)
                }
            }
        }

        HStack {
            Button("在 Finder 中打開模型資料夾") { openModelsFolderInFinder() }
                .help("也可以自己把 MLX 格式的模型放進這個資料夾。")
            Button("重新整理", systemImage: "arrow.clockwise") { refreshAllModels() }
                .labelStyle(.iconOnly)
        }

        ForEach(sizeSorted(downloadedEntries)) { entry in
            modelRow(for: entry)
        }

        let downloadable = sizeSorted(downloadableEntries)
        if !downloadable.isEmpty {
            DisclosureGroup(downloadableTitle(downloadable), isExpanded: $showsDownloadableModels) {
                ForEach(downloadable) { entry in
                    modelRow(for: entry)
                }
            }
        }

        Stepper(value: $idleUnloadMinutes, in: 0...999) {
            TextField("本機模型閒置卸載（分鐘，0 為不卸載）", value: $idleUnloadMinutes, format: .number)
        }
    }

    // MARK: - Card 3: 快取與維護

    private var cacheMaintenanceSection: some View {
        Section {
            DisclosureGroup("快取與更新", isExpanded: $showCacheMaintenance) {
                // Cache summary & quick actions
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("翻譯快取：\(cacheEntries.count) 集 · \(formatCacheBytes(totalCacheBytes))")
                            .font(.subheadline.weight(.medium))
                        Text(cacheNote ?? cacheStalenessText(cacheSyncedAt))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("檢視明細") {
                        showCacheDetailSheet = true
                    }
                    Button("清除全部", role: .destructive) {
                        showClearAllCacheConfirm = true
                    }
                    .disabled(cacheEntries.isEmpty)
                    .confirmationDialog(
                        "確定要清除全部 \(cacheEntries.count) 集快取嗎？",
                        isPresented: $showClearAllCacheConfirm, titleVisibility: .visible
                    ) {
                        Button("清除全部", role: .destructive) { clearAllCache() }
                    } message: {
                        Text("無法復原。下次打開 Netflix 或 MultiSub 選單時才會真正刪除。")
                    }
                }

                #if !APP_STORE
                Divider()
                    .padding(.vertical, 2)

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        StatusDot(color: updateStatusColor, text: "軟體更新：\(updateStatusText)")
                        if updateChecker.status != .idle, let lastChecked = lastCheckedText {
                            Text(lastChecked)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 8)
                    if case .updateAvailable(let version, let htmlURL, let downloadURL) = updateChecker.status,
                       !updateDownloadManager.isDownloading {
                        Button("開始更新") { startUpdate(version: version, htmlURL: htmlURL, downloadURL: downloadURL) }
                    }
                    Button("檢查更新") { Task { await updateChecker.check() } }
                        .disabled(updateChecker.status == .checking)
                }

                if let downloadState = updateDownloadManager.state {
                    if downloadState.failed {
                        Text("下載失敗：\(downloadState.errorDescription ?? "")")
                            .font(.caption)
                            .foregroundStyle(.red)
                    } else if downloadState.completedFileURL != nil {
                        Text("安裝檔已打開，把 App 拖進「應用程式」取代舊版。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        HStack {
                            ProgressView(value: downloadState.progress)
                            Text(downloadState.progress, format: .percent.precision(.fractionLength(0)))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                #endif
            }
        }
    }

    // MARK: - Subtitle Preference Bindings

    private var languageOptions: [SubtitleChoices.Option] {
        let known = SubtitleChoices.languages
        guard !known.contains(where: { $0.id == targetLang }) else { return known }
        return known + [SubtitleChoices.Option(id: targetLang, label: targetLang, name: targetLang)]
    }

    private var modeBinding: Binding<SubtitleMode> {
        Binding(
            get: { mode },
            set: { newValue in setPrefs { $0.mode = newValue.rawValue } }
        )
    }

    private var targetLangBinding: Binding<String> {
        Binding(
            get: { targetLang },
            set: { newValue in setPrefs { $0.targetLang = newValue } }
        )
    }

    private var levelBinding: Binding<String> {
        Binding(
            get: { level },
            set: { newValue in setPrefs { $0.annotateLevel = newValue } }
        )
    }

    private func setPrefs(_ change: (inout SharedPrefs) -> Void) {
        configStore.update { config in
            var prefs = config.prefs ?? SharedPrefs()
            change(&prefs)
            prefs.updatedAt = SharedPrefs.nowMs
            config.prefs = prefs
        }
    }

    // MARK: - Hosted AI Actions

    private func refreshEngineStatus() async {
        engineStatus = await Translator.engineStatus(config: configStore.config)
    }

    /// 同意: the built-in AI may be used. From 「需要先同意使用條款」 it also
    /// becomes the engine; from the first-launch notice an engine already
    /// set up (your own key, a local model) stays.
    private func agreeToHostedConsent() {
        let fromGate = consentFromGate
        configStore.update { config in
            config.recordHostedConsent()
            if fromGate { config.engine = .hosted }
        }
        hostedDeclinedAt = 0
        showConsentSheet = false
        if fromGate { engineChoice = .hosted }
        Task {
            await refreshEngineStatus()
            await refreshQuotaFromServer()
        }
    }

    /// 不同意: only your own key or a local model; the built-in AI stays locked.
    private func declineHostedConsent() {
        hostedDeclinedAt = SharedPrefs.nowMs
        showConsentSheet = false
        if configStore.config.engine == .hosted {
            configStore.update { $0.engine = .auto }
        }
        engineChoice = .byok
        Task { await refreshEngineStatus() }
    }

    private func switchBackToHosted() {
        configStore.update { $0.engine = .hosted }
        Task {
            await refreshEngineStatus()
            await refreshQuotaFromServer()
        }
    }

    private func refreshQuotaFromServer(announce: Bool = false) async {
        guard configStore.config.hasHostedConsent else { return }
        refreshingQuota = true
        defer { refreshingQuota = false }
        do {
            let fresh = try await HostedLLM.shared.fetchQuota()
            quota = fresh
            if announce {
                ToastCenter.shared.show("額度已更新：今天還剩 \(max(0, fresh.remaining)) 點")
            }
        } catch {
            ToastCenter.shared.show("無法更新額度：\(error.localizedDescription)", isError: true)
        }
    }

    private func runHostedTest() {
        testingHosted = true
        let lang = targetLang
        Task {
            defer { testingHosted = false }
            do {
                let result = try await HostedLLM.shared.testEngine(targetLang: lang)
                if let q = result.quota { quota = q }
                let sec = String(format: "%.1f", Double(result.latencyMs) / 1000)
                ToastCenter.shared.show("連線正常（\(sec) 秒，試譯「\(result.sample)」）")
            } catch {
                ToastCenter.shared.show("測試失敗：\(error.localizedDescription)", isError: true)
            }
        }
    }

    // MARK: - Cache Helpers

    private var totalCacheBytes: Int { cacheEntries.reduce(0) { $0 + $1.bytes } }

    private func reloadCacheSummary() {
        let (loaded, synced) = CacheSync.loadIndex()
        cacheEntries = loaded
        cacheSyncedAt = synced
        cacheNote = nil
    }

    private func clearAllCache() {
        guard !cacheEntries.isEmpty else { return }
        CacheSync.queueDelete(CacheDeleteRequest(clearAll: true, groups: []))
        cacheEntries = []
        cacheNote = "已排入刪除，下次打開 Netflix 或 MultiSub 選單時生效。"
    }

    private func cacheStalenessText(_ syncedAt: Date?) -> String {
        guard let syncedAt else { return "還沒同步（打開 Netflix 後會自動同步）" }
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        formatter.locale = Locale(identifier: "zh_TW")
        return "最後同步：\(formatter.string(from: syncedAt))"
    }

    private func formatCacheBytes(_ bytes: Int) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        if bytes < 1024 * 1024 { return String(format: "%.1f KB", Double(bytes) / 1024) }
        return String(format: "%.1f MB", Double(bytes) / (1024 * 1024))
    }

    // MARK: - Local Model Helpers

    private func commitIdleUnload() {
        guard idleUnloadMinutes != configStore.config.idleUnloadMinutes else { return }
        let minutes = idleUnloadMinutes
        configStore.update { $0.idleUnloadMinutes = minutes }
    }

    private var allEntries: [ModelCatalogEntry] { ModelCatalog.entries + extraModelEntries }

    private var downloadedEntries: [ModelCatalogEntry] {
        allEntries.filter { Translator.isModelDownloaded($0.id) }
    }

    private var downloadableEntries: [ModelCatalogEntry] {
        allEntries.filter { !Translator.isModelDownloaded($0.id) }
    }

    private func downloadableTitle(_ entries: [ModelCatalogEntry]) -> String {
        let unfinished = entries.filter { unfinishedSize(for: $0.id) != nil }.count
        return unfinished == 0
            ? "可下載的模型（\(entries.count) 個）"
            : "可下載的模型（\(entries.count) 個，其中 \(unfinished) 個下載未完成）"
    }

    private func sizeSorted(_ entries: [ModelCatalogEntry]) -> [ModelCatalogEntry] {
        entries.sorted { (size(for: $0.id) ?? .max) < (size(for: $1.id) ?? .max) }
    }

    private func modelRow(for entry: ModelCatalogEntry) -> ModelRow {
        ModelRow(
            modelID: entry.id,
            label: rowLabel(for: entry),
            dotColor: dotColor(for: entry),
            isDownloaded: Translator.isModelDownloaded(entry.id),
            hasUnfinishedDownload: unfinishedSize(for: entry.id) != nil,
            onDelete: { deleteModel(entry) },
            onDownload: { requestDownload(entry) }
        )
    }

    private func size(for modelID: String) -> Int64? {
        Translator.isModelDownloaded(modelID)
            ? diskSizes[modelID]
            : downloadManager.sizeEstimates[modelID]?.bytes
    }

    private var pendingIsDownload: Bool {
        if case .download? = pendingMemoryAction { return true }
        return false
    }

    private var pendingSizeKnown: Bool {
        pendingMemoryAction.map { size(for: $0.modelID) != nil } ?? true
    }

    private func handleModelSelection(oldValue: String, newValue: String) {
        guard newValue != configStore.config.modelID else { return }
        if Translator.isModelDownloaded(newValue), diskSizes[newValue] == nil {
            diskSizes[newValue] = ModelCatalog.directorySize(modelID: newValue)
        }
        if ModelMemoryAdvisor.needsConfirmation(diskBytes: size(for: newValue)) {
            pendingMemoryAction = .select(newValue)
            showForceConfirm = true
            selectedModelID = oldValue
            return
        }
        commitSelection(newValue)
    }

    private func commitSelection(_ id: String) {
        selectedModelID = id
        configStore.update { $0.modelID = id }
    }

    private func requestDownload(_ entry: ModelCatalogEntry) {
        if ModelMemoryAdvisor.needsConfirmation(diskBytes: size(for: entry.id)) {
            pendingMemoryAction = .download(entry.id)
            showForceConfirm = true
            return
        }
        downloadManager.start(modelID: entry.id)
    }

    private func refreshLoadedModelState() async {
        loadedModelID = await Translator.shared.currentlyLoadedModelID
    }

    private func refreshAllModels() {
        extraModelEntries = ModelCatalog.discoverExtraModels()
        refreshDiskSizes(force: true)
        if showsDownloadableModels {
            for entry in downloadableEntries where downloadManager.sizeEstimates[entry.id] == .failed {
                downloadManager.retrySizeEstimate(modelID: entry.id)
            }
        }
    }

    private func refreshDiskSizes(force: Bool = false) {
        for entry in allEntries {
            guard Translator.isModelDownloaded(entry.id) else {
                diskSizes[entry.id] = nil
                unfinishedSizes[entry.id] = downloadManager.isDownloading(entry.id)
                    ? nil
                    : MultiSubPaths.unfinishedDownloadBytes(for: entry.id)
                continue
            }
            unfinishedSizes[entry.id] = nil
            if force || diskSizes[entry.id] == nil {
                diskSizes[entry.id] = ModelCatalog.directorySize(modelID: entry.id)
            }
        }
    }

    private func unfinishedSize(for modelID: String) -> Int64? {
        guard !downloadManager.isDownloading(modelID),
              let bytes = unfinishedSizes[modelID], bytes > 0
        else { return nil }
        return bytes
    }

    private func tier(for modelID: String) -> ModelMemoryTier? {
        size(for: modelID).map { ModelMemoryAdvisor.tier(diskBytes: $0) }
    }

    private func dotColor(for entry: ModelCatalogEntry) -> Color {
        switch tier(for: entry.id) {
        case .blocked?: return .red
        case .warning?: return .orange
        case .ok?, nil: return Translator.isModelDownloaded(entry.id) ? MSBrand.ok : .secondary
        }
    }

    private func rowLabel(for entry: ModelCatalogEntry) -> String {
        var parts = [entry.displayName]
        if let size = size(for: entry.id) {
            parts.append(ModelCatalog.formatBytes(size))
        } else if Translator.isModelDownloaded(entry.id) {
            parts.append("計算大小中…")
        } else {
            parts.append(downloadManager.sizePlaceholder(for: entry.id))
        }
        switch tier(for: entry.id) {
        case .ok?, nil: break
        case .warning?: parts.append("偏大")
        case .blocked?: parts.append("過大")
        }
        if let unfinished = unfinishedSize(for: entry.id) {
            parts.append("下載未完成（佔用 \(ModelCatalog.formatBytes(unfinished))）")
        }
        if entry.id == loadedModelID {
            parts.append("使用中")
        } else if entry.id == configStore.config.modelID {
            parts.append("已選用")
        }
        return parts.joined(separator: " — ")
    }

    private func deleteModel(_ entry: ModelCatalogEntry) {
        Task {
            if await Translator.shared.isBusy {
                deleteBlockedMessage = "這個模型正在翻譯或整理生詞本，請稍後再試。"
                showDeleteBlocked = true
                return
            }
            if await Translator.shared.currentlyLoadedModelID == entry.id {
                deleteBlockedMessage = "這個模型正在記憶體裡。換成其他模型，或等它閒置卸載後再刪除。"
                showDeleteBlocked = true
                return
            }
            if downloadManager.isDownloading(entry.id) {
                deleteBlockedMessage = "這個模型正在下載，請等下載結束再刪除。"
                showDeleteBlocked = true
                return
            }
            try? FileManager.default.removeItem(at: MultiSubPaths.modelRepoDirectory(for: entry.id))
            ModelDownloader.removePartialDownload(modelID: entry.id)
            diskSizes[entry.id] = nil
            unfinishedSizes[entry.id] = 0
            downloadManager.dismissError(modelID: entry.id)
            extraModelEntries.removeAll { $0.id == entry.id }
        }
    }

    private func openModelsFolderInFinder() {
        NSWorkspace.shared.open(MultiSubPaths.modelsRoot)
    }

    // MARK: - Software Update (Direct Builds Only)

    #if !APP_STORE
    private var lastCheckedText: String? {
        updateChecker.lastCheckedAt.map {
            "上次檢查：" + $0.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened)
                .locale(Locale(identifier: "zh_TW")))
        }
    }

    private var updateStatusText: String {
        switch updateChecker.status {
        case .idle: return lastCheckedText ?? "尚未檢查"
        case .checking: return "檢查中…"
        case .upToDate: return "已是最新版"
        case .updateAvailable(let version, _, _): return "有新版 v\(version) 可用"
        case .failed(let message): return message
        }
    }

    private var updateStatusColor: Color {
        switch updateChecker.status {
        case .idle, .checking: return .secondary
        case .upToDate: return MSBrand.ok
        case .updateAvailable: return .orange
        case .failed: return .red
        }
    }

    private func startUpdate(version: String, htmlURL: URL, downloadURL: URL?) {
        guard let downloadURL else {
            NSWorkspace.shared.open(htmlURL)
            return
        }
        updateDownloadManager.start(from: downloadURL, suggestedFileName: "MultiSub-\(version).dmg")
    }
    #endif
}

// MARK: - 字幕模式 tiles

/// Three side-by-side choices, each a short title over a mini preview of what
/// the video will show. Arrow keys move between them (radio group).
private struct ModeTilePicker: View {
    @Binding var selection: SubtitleMode
    @FocusState private var focused: SubtitleMode?

    var body: some View {
        HStack(spacing: 10) {
            ForEach(SubtitleMode.allCases) { mode in
                tile(mode)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("字幕模式")
        .onKeyPress(.leftArrow) { move(-1) }
        .onKeyPress(.rightArrow) { move(1) }
    }

    private func move(_ step: Int) -> KeyPress.Result {
        let all = SubtitleMode.allCases
        guard let i = all.firstIndex(of: selection) else { return .ignored }
        let next = all[(i + step + all.count) % all.count]
        selection = next
        focused = next
        return .handled
    }

    private func tile(_ mode: SubtitleMode) -> some View {
        let selected = selection == mode
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return Button {
            selection = mode
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                ModeMiniPreview(mode: mode)
                VStack(alignment: .leading, spacing: 2) {
                    Text(Self.title(mode))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(Self.blurb(mode))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .padding(.horizontal, 2)
            }
            .padding(6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(shape)
            .overlay(shape.strokeBorder(selected ? MSBrand.accent : Color.primary.opacity(0.12), lineWidth: selected ? 2 : 1))
            .overlay(alignment: .topTrailing) {
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, MSBrand.accent)
                        .font(.body)
                        .padding(10)
                }
            }
        }
        .buttonStyle(.plain)
        .focused($focused, equals: mode)
        .accessibilityLabel(Self.title(mode))
        .accessibilityHint(Self.blurb(mode))
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    static func title(_ mode: SubtitleMode) -> String {
        switch mode {
        case .netflix: return "Netflix 雙語"
        case .translate: return "AI 翻譯"
        case .annotate: return "生字標註"
        }
    }

    static func blurb(_ mode: SubtitleMode) -> String {
        switch mode {
        case .netflix: return "疊上官方字幕，不用 AI"
        case .translate: return "每部片都能有雙語字幕"
        case .annotate: return "在難字旁標上意思"
        }
    }
}

/// A dark "video" with the subtitle lines that mode draws.
private struct ModeMiniPreview: View {
    let mode: SubtitleMode

    var body: some View {
        ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(LinearGradient(colors: [Color(white: 0.2), Color(white: 0.08)], startPoint: .top, endPoint: .bottom))
            VStack(spacing: 3) {
                switch mode {
                case .netflix, .translate:
                    line(Text("Where are you going?"))
                    line(Text("你要去哪裡？"))
                case .annotate:
                    line(Text("That was a ") + Text("reckless").foregroundColor(.yellow).bold()
                        + Text(" 魯莽的").foregroundColor(.yellow).font(.system(size: 8)) + Text(" move."))
                }
            }
            .padding(.bottom, 8)
            if mode == .translate {
                Label("AI", systemImage: "sparkles")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(Capsule().fill(.white.opacity(0.14)))
                    .padding(6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .frame(height: 66)
        .accessibilityHidden(true)
    }

    private func line(_ text: Text) -> some View {
        text
            .font(.system(size: 10))
            .foregroundColor(.white)
            .lineLimit(1)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 3).fill(.black.opacity(0.55)))
    }
}

// MARK: - Today's free quota

/// 今日免費額度 as a bar of what's used, colored like the Safari popup's
/// meter: neutral while plenty is left, orange once two thirds is gone, the
/// brand red only when it's all used (red is the alarm color; no green next
/// to the red brand).
private struct HostedQuotaMeter: View {
    let quota: HostedQuota?

    var body: some View {
        let limit = max(1, quota?.limit ?? 6)
        let remaining = max(0, min(limit, quota?.remaining ?? limit))
        let used = limit - remaining
        let percent = Int((Double(used) / Double(limit) * 100).rounded())
        let full = used >= limit
        let low = !full && Double(used) / Double(limit) >= 0.66
        let fill: Color = full ? MSBrand.accent : (low ? .orange : Color.primary.opacity(0.55))
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("今日免費額度")
                Spacer()
                Text("已用 \(percent)%")
                    .monospacedDigit()
                    .fontWeight(.semibold)
                    .foregroundStyle(full ? MSBrand.accent : Color.primary)
            }
            ProgressView(value: Double(used), total: Double(limit))
                .tint(fill)
                .accessibilityLabel("今日免費額度")
                .accessibilityValue("已用 \(percent)%")
            Text(footnote(limit: limit))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    private func footnote(limit: Int) -> String {
        var text = "影集一集 1 點，電影 2 點，每天 \(limit) 點；同一部片當天重看不扣點。"
        if let raw = quota?.resetAt, let date = ISO8601DateFormatter().date(from: raw) {
            text = date.formatted(date: .omitted, time: .shortened) + " 重置。" + text
        }
        return text
    }
}

// MARK: - Data-use notice (H-3)

/// Shown on first launch and from 「需要先同意使用條款」. 同意 allows the
/// built-in AI; 不同意 leaves your own key or a local model.
private struct HostedConsentSheet: View {
    let onAgree: () -> Void
    let onDecline: () -> Void

    private let points = [
        "要翻譯的字幕文字、Netflix 影片編號和目標語言會送到 MultiSub 伺服器（multisub-api.ncchen99.workers.dev，Cloudflare 託管），再交給 Google Gemini 處理，必要時改用 Anthropic Claude。",
        "每日額度用這台 Mac 隨機產生的裝置代碼和加鹽雜湊過的 IP 計算，不保存原始 IP，用量紀錄隔天刪除。",
        "翻譯結果在伺服器快取最多 30 天，重看同一集時直接使用。快取裡沒有帳號或裝置資訊。",
        "不同意的話，可以改用自己的 API Key 或本機模型，字幕不會經過 MultiSub 伺服器。",
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label {
                Text("使用內建 AI 前，先看資料怎麼處理")
                    .font(.title3.weight(.semibold))
            } icon: {
                Image(systemName: "checkmark.shield")
                    .foregroundStyle(MSBrand.accent)
            }

            VStack(alignment: .leading, spacing: 10) {
                ForEach(points, id: \.self) { point in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•").foregroundStyle(.secondary)
                        Text(point)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .font(.callout)

            Divider()

            HStack {
                if let url = MultiSubLinks.privacyPolicy {
                    Link(destination: url) {
                        Label("隱私權政策", systemImage: "arrow.up.right.square")
                    }
                }
                Spacer()
                Button("不同意", action: onDecline)
                    .keyboardShortcut(.cancelAction)
                Button("同意並使用", action: onAgree)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(24)
        .frame(width: 460)
        .interactiveDismissDisabled()
    }
}
