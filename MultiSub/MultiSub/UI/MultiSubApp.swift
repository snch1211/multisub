//
//  MultiSubApp.swift
//  MultiSub
//
//  SwiftUI lifecycle entry point. AppDelegate is kept via
//  NSApplicationDelegateAdaptor for the application(_:open:) /
//  pendingOpenURL handling (see AppDelegate.swift for the cold-start case
//  `.onOpenURL` can't cover) — deliberately not `.onOpenURL`.
//

#if DEBUG
import AppKit
#endif
import SwiftUI

@main
@MainActor
struct MultiSubApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var router: AppRouter
    @State private var configStore = ConfigStore()
    @State private var modelDownloadManager: ModelDownloadManager
    @State private var vocabExtractionManager: VocabExtractionManager
    #if APP_STORE
    // Mac App Store voluntary Consumable Tip Jar (StoreKit 2). Initialized at
    // launch so `Transaction.updates` finishes any pending/interrupted tips.
    @State private var tipJar = TipJarStore()
    #else
    // Direct (DMG) builds only: the App Store build updates through the
    // App Store and must not contain a self-updater.
    @State private var updateChecker = UpdateChecker()
    @State private var updateDownloadManager = UpdateDownloadManager()
    #endif

    init() {
        // The router hands `multisub://vocab` straight to the extraction
        // queue, so both exist before the first URL can be routed (the
        // router drains `AppDelegate.pendingOpenURL` in its init).
        let vocab = VocabExtractionManager()
        _vocabExtractionManager = State(initialValue: vocab)
        _router = State(initialValue: AppRouter(vocab: vocab))
        AppDelegate.vocabExtraction = vocab
        let downloads = ModelDownloadManager()
        _modelDownloadManager = State(initialValue: downloads)
        AppDelegate.modelDownloads = downloads
    }

    var body: some Scene {
        Window("MultiSub", id: "main") {
            rootView
                .modifier(MainWindowOpenerHandoff())
                // 760 used to be narrower than the sidebar's own
                // reserved minimum (190, see SidebarView's
                // navigationSplitViewColumnWidth) plus the vocab tab's inner
                // HSplitView minimums (episode list 200 + word pane 400) —
                // at the window's smallest size, NavigationSplitView had
                // nowhere to take that missing width from but the sidebar,
                // squeezing it below its own declared minimum. 860 covers
                // sidebar + vocab tab's content minimums with headroom for
                // the outer padding and split-view dividers.
                .frame(minWidth: 860, minHeight: 520)
        }
        // Drops the titlebar's "MultiSub" text + the hairline separator
        // beneath it (the sidebar's own brand row already states the name),
        // so content — including the sidebar — runs up to the traffic
        // lights instead of sitting below a separate title strip.
        .windowStyle(.hiddenTitleBar)
    }

    private var rootView: some View {
        let view = ContentView()
            .environment(router)
            .environment(configStore)
            .environment(modelDownloadManager)
            .environment(vocabExtractionManager)
        #if APP_STORE
        let channelView = view
            .environment(tipJar)
        #else
        let channelView = view
            .environment(updateChecker)
            .environment(updateDownloadManager)
        #endif

        #if DEBUG
        return channelView
            .preferredColorScheme(Self.debugColorScheme)
            .onAppear { Self.applyDebugAppearanceIfRequested() }
        #else
        return channelView
        #endif
    }

    #if DEBUG
    private static var debugColorScheme: ColorScheme? {
        switch ProcessInfo.processInfo.environment["MULTISUB_PREVIEW_APPEARANCE"]?.lowercased() {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }

    private static func applyDebugAppearanceIfRequested() {
        switch ProcessInfo.processInfo.environment["MULTISUB_PREVIEW_APPEARANCE"]?.lowercased() {
        case "light":
            NSApp.appearance = NSAppearance(named: .aqua)
        case "dark":
            NSApp.appearance = NSAppearance(named: .darkAqua)
        default:
            break
        }
    }
    #endif
}

/// Gives `AppDelegate` this window's `openWindow` action, so a
/// `multisub://` URL that arrives while the window is closed (the app keeps
/// running while vocabulary is being organized) can open it again.
private struct MainWindowOpenerHandoff: ViewModifier {
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content.onAppear {
            let openWindow = openWindow
            AppDelegate.openMainWindow = { openWindow(id: "main") }
        }
    }
}
