//
//  VocabularyView.swift
//  MultiSub
//
//  生詞本. Behavior ported from the old AppKit ViewController's vocabulary
//  tab (reloadVocabEpisodes/applyVocabFilter/deleteSelectedWordsTapped/
//  deleteEpisodeTapped). Organizing an episode is owned by
//  `VocabExtractionManager`; this view only shows its jobs (rows at the top
//  of the episode list, a progress view when one is selected) and follows
//  its `focus` to select a job when it's handed off and the episode once
//  its words are saved.
//  CEFR-column sort is simplified to
//  Table's native ascending/descending toggle (no third "unsorted" state —
//  SwiftUI's Table header tap doesn't expose one without extra machinery);
//  everything else is a straight port.
//
//  The episode list has its own search field + collapsible series/season
//  groups (default collapsed) + a sort control (最近整理新→舊/舊→新/劇名 A-Z).
//  Word search stays on the window's native `.searchable()`, which is what
//  gives it the Tahoe glass search-field look; the
//  episode-sort control lives in `.toolbar` for the same reason — only real
//  toolbar items get the native Liquid Glass button treatment, so it's a
//  `Menu` in a `ToolbarItem`, not a view-content control. Under this window's
//  `.hiddenTitleBar` style (see MultiSubApp), NSToolbar packs every item
//  leading-first with no default trailing anchor — a leading `ToolbarItem {
//  Spacer() }` before the sort menu is what actually pushes [sort][search]
//  to the trailing edge the user asked for; without it both sit right next
//  to the sidebar toggle with dead space to the window's right edge.
//  Episode search (`MSInlineSearchField`, DesignSystem.swift) is a styled
//  view-content control rather than a second `.searchable()` — only one can
//  occupy the toolbar, and this is meant to be a persistent panel-local
//  filter, not the window's primary search (same idiom as System Settings'
//  sidebar-list search). A NavigationSplitView + `.searchable(placement:
//  .sidebar)` was tried for this (would've made it a fully native sidebar
//  search field) but made the word-search `.searchable` vanish from the
//  toolbar entirely — two `.searchable`s on sibling NavigationSplitView
//  columns didn't coexist here — so this reverted back to the HSplitView +
//  MSInlineSearchField shape.
//  The "must select an episode first" restriction on word search is gone —
//  no selection now searches every episode's words, with a 集數 column
//  identifying the source.
//  Every word row and the detail card's word and example sentence have a
//  speaker button (`PronunciationPlayer`: the system voices, on-device).
//  The accent (美式/英式) is a toolbar menu, next to the sort menu.
//

import SwiftUI

extension VocabWord: Identifiable {
    /// `lemma` is unique within one episode's word list (extraction
    /// de-duplicates by lemma), so it doubles as a
    /// stable row identity without touching the shared model type.
    var id: String { lemma }
}

@MainActor
struct VocabularyView: View {
    private struct EpisodeRow: Identifiable {
        let file: VocabFile
        let displayTitle: String
        var id: String { file.movieId }
    }

    /// One row in the word table. Always carries its source episode so the
    /// optional 集數 column (cross-episode search) doesn't need a second row
    /// type — a single-episode Table just doesn't show that column.
    private struct WordRow: Identifiable {
        let word: VocabWord
        let episodeMovieId: String
        let episodeDisplayTitle: String
        /// The subtitle language the word came from, as Netflix reported
        /// it ("en", "en-US"…); picks the voice it is read in.
        let episodeSourceLang: String
        var id: String { "\(episodeMovieId)#\(word.lemma)" }
    }

    private enum EpisodeSortOption {
        case recentDesc, recentAsc, titleAZ
    }

    /// A saved episode, or a job that is queued, running or failed. Kept
    /// apart because re-organizing an episode shows both rows at once.
    private enum ListSelection: Hashable {
        case episode(String)
        case job(String)
    }

    private static let cefrLevels = ["A1", "A2", "B1", "B2", "C1", "C2"]

    @Environment(AppRouter.self) private var router
    @Environment(VocabExtractionManager.self) private var extractionManager

    @State private var episodes: [VocabFile] = []
    @State private var selection: ListSelection?
    @State private var cefrFilter: String?
    @State private var searchText = ""
    @State private var sortOrder: [KeyPathComparator<WordRow>] = []
    @State private var selectedWordIDs = Set<String>()
    @State private var showDeleteWordsConfirm = false
    @State private var showDeleteEpisodeConfirm = false

    // Episode list search/sort/collapse.
    @State private var episodeSearchText = ""
    @State private var episodeSortOption: EpisodeSortOption = .recentDesc
    /// Group label -> expanded. Absent means collapsed (default-collapsed,
    /// per user's pick), so this only ever needs to record exceptions.
    @State private var expandedGroups = Set<String>()

    @State private var pronunciation = PronunciationPlayer()
    @Environment(\.openURL) private var openURL
    @AppStorage(PronunciationPlayer.accentDefaultsKey) private var accent = PronunciationPlayer.Accent.american

    private var selectedMovieId: String? {
        if case .episode(let movieId)? = selection { return movieId }
        return nil
    }

    private var selectedEpisode: VocabFile? {
        episodes.first { $0.movieId == selectedMovieId }
    }

    private var selectedJob: VocabExtractionManager.Job? {
        guard case .job(let movieId)? = selection else { return nil }
        return extractionManager.jobs.first { $0.movieId == movieId }
    }

    /// No episode selected means "search everything" rather than
    /// "show nothing" — the old behavior required picking an episode first.
    private var filteredWordRows: [WordRow] {
        let query = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        let sourceEpisodes = selectedEpisode.map { [$0] } ?? episodes
        var rows = sourceEpisodes.flatMap { episode in
            episode.words.compactMap { word -> WordRow? in
                if let cefrFilter, word.cefr.uppercased() != cefrFilter { return nil }
                if !query.isEmpty {
                    let matches = word.word.lowercased().contains(query)
                        || word.lemma.lowercased().contains(query)
                        || word.translation.lowercased().contains(query)
                    guard matches else { return nil }
                }
                return WordRow(word: word, episodeMovieId: episode.movieId,
                               episodeDisplayTitle: episode.displayTitle, episodeSourceLang: episode.sourceLang)
            }
        }
        if !sortOrder.isEmpty { rows.sort(using: sortOrder) }
        return rows
    }

    private var selectedWordRow: WordRow? {
        guard selectedWordIDs.count == 1, let id = selectedWordIDs.first else { return nil }
        return filteredWordRows.first { $0.id == id }
    }

    var body: some View {
        Group {
            if episodes.isEmpty && extractionManager.jobs.isEmpty {
                ContentUnavailableView("還沒有生詞本", systemImage: "book",
                                       description: Text("看英文字幕的片時，在 Safari 工具列的 MultiSub 選單按「整理本集單字」。"))
            } else {
                HSplitView {
                    episodeList
                        .padding(.trailing)
                        .frame(minWidth: 200, idealWidth: 240, maxWidth: 320)
                    Group {
                        if let selectedJob {
                            jobDetail(selectedJob)
                        } else {
                            wordPane
                        }
                    }
                    .padding(.leading)
                    .frame(minWidth: 400)
                }
            }
        }
        .searchable(text: $searchText, placement: .toolbar, prompt: "搜尋單字")
        .toolbar {
            // Leading spacer item pushes the sort menu (and the trailing
            // .searchable field after it) to the window's right edge — see
            // the file header comment for why this is needed under
            // .hiddenTitleBar.
            ToolbarItem(placement: .primaryAction) {
                Spacer()
            }
            ToolbarItem(placement: .primaryAction) {
                accentMenu
            }
            ToolbarItem(placement: .primaryAction) {
                episodeSortMenu
            }
        }
        .padding()
        .onAppear {
            reloadEpisodes()
            applyFocus(extractionManager.focus, justAppeared: true)
        }
        // Driven by the manager's state rather than a callback into this
        // view, so a hand-off or a finished extraction is picked up whether
        // or not this tab was on screen when it happened.
        .onChange(of: extractionManager.focus) { _, newValue in
            applyFocus(newValue, justAppeared: false)
        }
        .onChange(of: selection) { _, _ in selectedWordIDs.removeAll() }
        // Switching accent mid-word would finish in the old voice.
        .onChange(of: accent) { _, _ in pronunciation.stop() }
        .onDisappear { pronunciation.stop() }
    }

    // MARK: - Toolbar: pronunciation accent

    private var accentMenu: some View {
        Menu("發音", systemImage: "speaker.wave.2") {
            Picker("發音", selection: $accent) {
                ForEach(PronunciationPlayer.Accent.allCases) { accent in
                    Text(accent.label).tag(accent)
                }
            }
            .pickerStyle(.inline)
            Section {
                if let name = pronunciation.voiceName(for: accent.rawValue) {
                    Text("目前語音：\(name)")
                }
                if !pronunciation.hasNaturalVoice(for: accent.rawValue) {
                    Button("下載更自然的聲音…") { openURL(PronunciationPlayer.spokenContentSettingsURL) }
                }
            } footer: {
                Text("想要像 Apple 翻譯那樣自然的聲音，可以在「系統設定 > 輔助使用 > 朗讀內容 > 系統聲音 > 管理聲音」下載英文的「高品質」或「優質」聲音（例如 Ava、Zoe），下載後會自動換用。")
            }
        }
        .help("發音")
    }

    /// The voice language for a word: the user's accent for English (the
    /// only language 整理本集單字 accepts today), otherwise the episode's own.
    private func voiceLanguage(for row: WordRow) -> String {
        let source = row.episodeSourceLang.trimmingCharacters(in: .whitespaces)
        return source.isEmpty || LanguageNames.isEnglish(source) ? accent.rawValue : source
    }

    // MARK: - Toolbar: episode sort menu, sits left of the native
    // word search field .searchable() places in the same toolbar.

    private var episodeSortMenu: some View {
        Menu("劇集排序", systemImage: "line.3.horizontal.decrease.circle") {
            Button("最近整理（新到舊）") { episodeSortOption = .recentDesc }
            Button("最近整理（舊到新）") { episodeSortOption = .recentAsc }
            Button("劇名（A–Z）") { episodeSortOption = .titleAZ }
        }
        .help("劇集排序")
    }

    // MARK: - Episode list (left)

    private var episodeList: some View {
        VStack(spacing: 8) {
            MSInlineSearchField(prompt: "搜尋劇集", text: $episodeSearchText)

            List(selection: $selection) {
                if !extractionManager.jobs.isEmpty {
                    Section {
                        ForEach(extractionManager.jobs) { job in
                            jobRow(job).tag(ListSelection.job(job.movieId))
                        }
                    }
                }
                ForEach(episodeGroups) { group in
                    switch group {
                    case .grouped(let label, let rows):
                        DisclosureGroup(label, isExpanded: expandedBinding(for: label)) {
                            ForEach(rows) { row in
                                Text("\(row.displayTitle)（\(row.file.words.count)）").tag(ListSelection.episode(row.id))
                            }
                        }
                    case .flat(let row):
                        Text("\(row.displayTitle)（\(row.file.words.count)）").tag(ListSelection.episode(row.id))
                    }
                }
            }
        }
    }

    /// A queued, running or failed episode at the top of the list.
    private func jobRow(_ job: VocabExtractionManager.Job) -> some View {
        HStack(spacing: 8) {
            if job.isActive {
                ProgressView()
                    .controlSize(.small)
            } else {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(job.displayTitle)
                    .lineLimit(1)
                Text(job.statusLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
            if job.canRetry {
                Button("重試") { extractionManager.retry(movieId: job.movieId) }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
            }
        }
        .help(job.statusLine)
        .accessibilityElement(children: .combine)
    }

    /// What the right pane shows while a job row is selected.
    private func jobDetail(_ job: VocabExtractionManager.Job) -> some View {
        VStack(spacing: 14) {
            switch job.phase {
            case .queued, .running:
                if job.phase == .running, job.total > 0 {
                    ProgressView(value: Double(job.done), total: Double(job.total))
                        .frame(maxWidth: 320)
                } else {
                    ProgressView()
                }
                Text(job.displayTitle)
                    .font(.title3.weight(.semibold))
                    .multilineTextAlignment(.center)
                Text(job.phase == .queued ? "排隊中，前一集整理完就開始" : job.statusLine)
                    .font(.headline)
                Text("從英文字幕挑出值得學的單字，附上翻譯和例句。約需幾分鐘，好了會出現在左邊。")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 400)
                if !job.engineName.isEmpty {
                    Text("AI 引擎：\(job.engineName)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            case .failed(_, let message):
                Image(systemName: "exclamationmark.triangle")
                    .font(.largeTitle)
                    .foregroundStyle(.orange)
                Text(job.displayTitle)
                    .font(.title3.weight(.semibold))
                    .multilineTextAlignment(.center)
                Text(message)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 400)
                HStack {
                    if job.needsEngineSetup {
                        Button("前往一般設定") { router.selection = .general }
                    }
                    if job.canRetry {
                        Button("重試") { extractionManager.retry(movieId: job.movieId) }
                    }
                    Button("移除") {
                        extractionManager.dismiss(movieId: job.movieId)
                        reloadEpisodes()
                    }
                }
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func expandedBinding(for label: String) -> Binding<Bool> {
        Binding(
            get: { expandedGroups.contains(label) },
            set: { isExpanded in
                if isExpanded { expandedGroups.insert(label) } else { expandedGroups.remove(label) }
            }
        )
    }

    private var episodeGroups: [RowGroup<EpisodeRow>] {
        buildRowGroups(
            filteredSortedEpisodes,
            groupKey: { "\($0.seriesTitle)|\($0.seasonNumber.map(String.init) ?? "")" },
            groupLabel: { seriesGroupLabel($0.seriesTitle, seasonNumber: $0.seasonNumber) },
            makeRow: { file, grouped in
                let title = grouped ? (file.episodeTitle?.isEmpty == false ? file.episodeTitle! : file.displayTitle) : file.displayTitle
                return EpisodeRow(file: file, displayTitle: title)
            }
        )
    }

    private var filteredSortedEpisodes: [VocabFile] {
        let query = episodeSearchText.trimmingCharacters(in: .whitespaces).lowercased()
        var list = episodes
        if !query.isEmpty {
            list = list.filter {
                $0.seriesTitle.lowercased().contains(query)
                    || ($0.episodeTitle?.lowercased().contains(query) ?? false)
                    || $0.displayTitle.lowercased().contains(query)
            }
        }
        switch episodeSortOption {
        case .recentDesc:
            list.sort { $0.createdAt > $1.createdAt }
        case .recentAsc:
            list.sort { $0.createdAt < $1.createdAt }
        case .titleAZ:
            list.sort { $0.seriesTitle.localizedStandardCompare($1.seriesTitle) == .orderedAscending }
        }
        return list
    }

    // MARK: - Word pane (right)

    private var wordPane: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("CEFR", selection: $cefrFilter) {
                Text("全部").tag(String?.none)
                ForEach(Self.cefrLevels, id: \.self) { level in
                    Text(level).tag(String?.some(level))
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 360)
            // The 360pt cap above sizes the control; this centers that
            // fixed-width control within the pane, over the Table below,
            // instead of leaving it pinned to the leading edge like the
            // parent VStack's `alignment: .leading` otherwise would.
            .frame(maxWidth: .infinity, alignment: .center)

            if filteredWordRows.isEmpty {
                // Give the empty state the same footprint the Table
                // would occupy (rather than its own compact intrinsic size)
                // so swapping between the two doesn't reflow the rest of the
                // pane, and make it non-interactive — it's a status message,
                // not a row — so a stray click can't trigger anything.
                ContentUnavailableView("沒有符合條件的單字", systemImage: "text.magnifyingglass")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
            } else {
                Table(filteredWordRows, selection: $selectedWordIDs, sortOrder: $sortOrder) {
                    TableColumn("單字", value: \.word.word) { row in
                        // The word keeps the column's leading edge, under
                        // its header; the speakers line up at the trailing
                        // edge instead of sitting in front of every word.
                        HStack(spacing: 4) {
                            Text(row.word.word)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            PronounceButton(text: row.word.word, id: "\(row.id)#word",
                                            language: voiceLanguage(for: row), player: pronunciation)
                        }
                    }
                    TableColumn("CEFR", value: \.word.cefr) { row in CEFRBadge(level: row.word.cefr) }
                        .width(60)
                    TableColumn("翻譯", value: \.word.translation)
                    // Only meaningful once results can span episodes.
                    if selectedEpisode == nil {
                        TableColumn("集數", value: \.episodeDisplayTitle)
                    }
                }
            }

            if let selectedWordRow {
                wordDetailCard(selectedWordRow)
            }

            HStack {
                Button("刪除所選單字") { showDeleteWordsConfirm = true }
                    .disabled(selectedWordIDs.isEmpty)
                    .confirmationDialog(
                        "確定要刪除所選的 \(selectedWordIDs.count) 個單字嗎？",
                        isPresented: $showDeleteWordsConfirm, titleVisibility: .visible
                    ) {
                        Button("刪除", role: .destructive) { deleteSelectedWords() }
                    } message: {
                        Text("此動作無法復原。")
                    }
                Button("刪除整集") { showDeleteEpisodeConfirm = true }
                    .disabled(selectedEpisode == nil)
                    .confirmationDialog(
                        selectedEpisode.map { "確定要刪除《\($0.displayTitle)》的整份生詞本嗎？" } ?? "",
                        isPresented: $showDeleteEpisodeConfirm, titleVisibility: .visible
                    ) {
                        Button("刪除", role: .destructive) { deleteEpisode() }
                    } message: {
                        Text(selectedEpisode.map { "此動作無法復原，共 \($0.words.count) 個單字會一併刪除。" } ?? "")
                    }
            }
        }
    }

    private func wordDetailCard(_ row: WordRow) -> some View {
        let word = row.word
        let language = voiceLanguage(for: row)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                CEFRBadge(level: word.cefr)
                Text("\(word.word) · \(word.pos)")
                    .font(.headline)
                // Same id as the row's button: they read the same thing,
                // so both show it playing.
                PronounceButton(text: word.word, id: "\(row.id)#word", language: language, player: pronunciation)
            }
            Text("英文解釋：\(word.definitionEn)")
            Text("翻譯：\(word.translation)")
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("例句：\(word.example)")
                PronounceButton(text: word.example, id: "\(row.id)#example", language: language, player: pronunciation)
            }
            Text("例句翻譯：\(word.exampleTranslation)")
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    // MARK: - Data flow

    private func reloadEpisodes(selecting movieId: String? = nil) {
        episodes = VocabStore.loadAll().sorted { $0.createdAt > $1.createdAt }
        if let movieId, episodes.contains(where: { $0.movieId == movieId }) {
            selection = .episode(movieId)
            return
        }
        switch selection {
        case .job(let id) where extractionManager.jobs.contains(where: { $0.movieId == id }):
            break
        case .episode(let id) where episodes.contains(where: { $0.movieId == id }):
            break
        default:
            selection = episodes.first.map { .episode($0.movieId) }
                ?? extractionManager.jobs.first.map { .job($0.movieId) }
        }
    }

    /// Selection can span multiple episodes (cross-episode search
    /// with nothing selected in the left list), so removal has to be grouped
    /// by source episode rather than assuming everything selected belongs to
    /// `selectedEpisode`.
    private func deleteSelectedWords() {
        let rowsToRemove = filteredWordRows.filter { selectedWordIDs.contains($0.id) }
        let lemmasByEpisode = Dictionary(grouping: rowsToRemove, by: \.episodeMovieId)
            .mapValues { Set($0.map { $0.word.lemma }) }
        for (movieId, lemmas) in lemmasByEpisode {
            guard var episode = episodes.first(where: { $0.movieId == movieId }) else { continue }
            episode.words.removeAll { lemmas.contains($0.lemma) }
            VocabStore.save(episode)
        }
        selectedWordIDs.removeAll()
        reloadEpisodes(selecting: selectedMovieId)
    }

    private func deleteEpisode() {
        guard let movieId = selectedMovieId else { return }
        VocabStore.delete(movieId: movieId)
        // Otherwise the popup keeps saying this episode is organized.
        VocabStatusStore.forgetDone(movieId: movieId)
        reloadEpisodes()
    }

    // MARK: - Following the extraction manager

    /// A hand-off selects its job row. Saved words reload the list and
    /// select the new episode, unless the user has moved on to another
    /// row since (the job row it replaces, or nothing, counts as "still
    /// watching"); a tab that just appeared has no earlier choice to keep.
    private func applyFocus(_ focus: VocabExtractionManager.Focus?, justAppeared: Bool) {
        guard let focus else { return }
        extractionManager.clearFocus()
        switch focus.target {
        case .job(let movieId):
            if extractionManager.jobs.contains(where: { $0.movieId == movieId }) {
                selection = .job(movieId)
            } else {
                reloadEpisodes(selecting: movieId)
            }
        case .episode(let movieId):
            let stillWatching = justAppeared || selection == nil || selection == .job(movieId)
            reloadEpisodes(selecting: stillWatching ? movieId : nil)
        }
    }
}
