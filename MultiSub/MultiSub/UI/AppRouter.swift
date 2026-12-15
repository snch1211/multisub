//
//  AppRouter.swift
//  MultiSub
//
//  @Observable sidebar navigation state + multisub:// URL routing.
//  Drains AppDelegate.pendingOpenURL and subscribes to .multiSubOpenURL —
//  see AppDelegate's doc comment for why a notification alone isn't enough.
//

import Foundation

@Observable
@MainActor
final class AppRouter {
    enum Tab: Hashable {
        case general, styles, vocab, about
    }

    /// Default landing tab: 一般設定 (with Built-in Free Hosted AI ready out of the box).
    var selection: Tab = .general
    /// Set by `multisub://engine` (or popup deep-links) to auto-expand the
    /// advanced engine DisclosureGroup in 一般設定.
    var requestedExpandAdvancedEngine = false
    /// Set by `multisub://engine` to open the engine setup on a specific tab.
    var requestedEngineTab: EngineSetupTab?
    /// Set by `multisub://cache` to auto-expand the cache & maintenance
    /// DisclosureGroup in 一般設定.
    var requestedExpandCacheMaintenance = false

    /// `multisub://vocab?movieId=...` hands the episode straight to the
    /// extraction queue, whichever tab or window is showing (or none).
    private let vocab: VocabExtractionManager

    init(vocab: VocabExtractionManager) {
        self.vocab = vocab
        self.selection = .general
        #if DEBUG
        switch ProcessInfo.processInfo.environment["MULTISUB_INITIAL_TAB"]?.lowercased() {
        case "about": self.selection = .about
        case "styles": self.selection = .styles
        case "vocab": self.selection = .vocab
        default: break
        }
        #endif
        NotificationCenter.default.addObserver(
            forName: .multiSubOpenURL, object: nil, queue: .main
        ) { [weak self] note in
            guard let url = note.userInfo?["url"] as? URL else { return }
            MainActor.assumeIsolated { self?.handle(url: url) }
        }
        if let pending = AppDelegate.pendingOpenURL {
            AppDelegate.pendingOpenURL = nil
            handle(url: pending)
        }
    }

    private func handle(url: URL) {
        switch url.host {
        case "welcome", "general":
            selection = .general
        case "engine":
            selection = .general
            requestedExpandAdvancedEngine = true
            let tabParam = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "tab" })?.value
            requestedEngineTab = tabParam == "cloud" ? .cloud : .local
        case "cache":
            selection = .general
            requestedExpandCacheMaintenance = true
        case "styles":
            selection = .styles
        case "about":
            selection = .about
        case "vocab":
            selection = .vocab
            if let movieId = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "movieId" })?.value {
                vocab.request(movieId: movieId)
            }
        default:
            break
        }
    }
}
