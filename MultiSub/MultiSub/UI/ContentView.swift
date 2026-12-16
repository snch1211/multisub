//
//  ContentView.swift
//  MultiSub
//
//  Root NavigationSplitView: minimalist sidebar + the selected tab's detail view.
//

import SwiftUI

@MainActor
struct ContentView: View {
    @Environment(AppRouter.self) private var router
    #if !APP_STORE
    @Environment(UpdateChecker.self) private var updateChecker
    #endif

    var body: some View {
        NavigationSplitView {
            SidebarView(router: router)
        } detail: {
            switch router.selection {
            case .general:
                GeneralSettingsView()
            case .styles:
                SubtitleStylesView()
            case .vocab:
                VocabularyView()
            case .about:
                AboutSupportView()
            }
        }
        .toastHost()
        #if !APP_STORE
        .task { updateChecker.checkOnLaunchIfDue() }
        #endif
    }
}
