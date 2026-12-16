//
//  SidebarView.swift
//  MultiSub
//
//  Minimalist sidebar: brand row, 3 main destinations, and bottom-pinned 關於與支持.
//

import SwiftUI

@MainActor
struct SidebarView: View {
    @Bindable var router: AppRouter
    @Environment(VocabExtractionManager.self) private var vocab

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                BrandLogoView()
                Text("MultiSub")
                    .font(.headline)
                    .lineLimit(1)
            }
            .padding(.top, MSBrand.sidebarTopInset)
            .padding(.horizontal, 12)
            .padding(.bottom, 12)

            List(selection: mainSelectionBinding) {
                Label("一般設定", systemImage: "gearshape")
                    .tag(AppRouter.Tab.general)
                // A picture, not a letter symbol: the app's language is
                // zh-Hant, so "textformat" draws 「格式」 instead of Latin letters.
                Label("字幕外觀", systemImage: "paintpalette")
                    .tag(AppRouter.Tab.styles)
                HStack {
                    Label("生詞本", systemImage: "book")
                    Spacer(minLength: 4)
                    if vocab.isBusy {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityLabel("正在整理單字")
                    }
                }
                .tag(AppRouter.Tab.vocab)
            }

            Divider()
                .padding(.horizontal, 12)

            Button {
                router.selection = .about
            } label: {
                HStack(spacing: 8) {
                    Label("關於與支持", systemImage: "heart.circle")
                        .font(.body)
                        .foregroundStyle(router.selection == .about ? Color.accentColor : Color.primary)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(router.selection == .about ? Color.accentColor.opacity(0.14) : Color.clear)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 10)
            .padding(.vertical, 10)
            .accessibilityAddTraits(router.selection == .about ? .isSelected : [])
        }
        .navigationSplitViewColumnWidth(min: 190, ideal: 200, max: 220)
    }

    private var mainSelectionBinding: Binding<AppRouter.Tab?> {
        Binding(
            get: { router.selection == .about ? nil : router.selection },
            set: { newValue in
                if let newValue {
                    router.selection = newValue
                }
            }
        )
    }
}
