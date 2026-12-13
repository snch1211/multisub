//
//  AboutSupportView.swift
//  MultiSub
//
//  關於與支持:
//  - Section 1: Live free hosted AI usage stats (lines, videos, estimated USD & TWD cost)
//  - Section 2: Support MultiSub — strictly compliant with Apple App Store Review
//               Guideline 3.1.1 (zero external donation links/mentions under #if APP_STORE;
//               optional Buy Me a Coffee button only under #if !APP_STORE)
//  - Section 3: About MultiSub (version, MIT License, GitHub, Privacy Policy, credits)
//

import AppKit
import SwiftUI

@MainActor
struct AboutSupportView: View {
    @State private var usage: HostedUsageStats = HostedLLM.readUsage()

    private static var versionText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version)（\(build)）"
    }

    var body: some View {
        Form {
            usageSection
            supportSection
            aboutSection
        }
        .formStyle(.grouped)
        .onAppear {
            usage = HostedLLM.readUsage()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            usage = HostedLLM.readUsage()
        }
    }

    // MARK: - Section 1: Free AI Usage Stats

    private var usageSection: some View {
        Section("免費 AI 使用統計") {
            LabeledContent("已處理字幕", value: "\(usage.totalLines.formatted()) 句")
            LabeledContent("已觀看影片", value: "\(usage.seenMovieIds.count) 部")
            LabeledContent("累計 AI 費用") {
                Text(usage.costText)
                    .monospacedDigit()
            }
            if let note = usage.cacheNote {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Section 2: Support MultiSub (Guideline 3.1.1 Compliant)

    private var supportSection: some View {
        Section("支持 MultiSub") {
            #if !APP_STORE
            VStack(alignment: .leading, spacing: 12) {
                Text("內建 AI 的費用由作者自己支付。覺得好用的話，歡迎贊助一點 AI 成本。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Button {
                    NSWorkspace.shared.open(AppIdentity.supportCoffeeURL)
                } label: {
                    Label("Buy Me a Coffee", systemImage: "cup.and.saucer")
                        .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
            .padding(.vertical, 4)
            #else
            // TODO: Integrate StoreKit 2 Consumable Tip Jar Product IDs when App Store Connect Paid Apps agreement is active
            VStack(alignment: .leading, spacing: 8) {
                Text("感謝你使用 MultiSub。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 4)
            #endif
        }
    }

    // MARK: - Section 3: About MultiSub

    private var aboutSection: some View {
        Section("關於 MultiSub") {
            LabeledContent("版本", value: Self.versionText)
            LabeledContent("授權條款", value: "MIT License")
            LabeledContent("原作者致謝", value: "snch1211")
            if let url = MultiSubLinks.sourceCode {
                Link("原始碼（GitHub）", destination: url)
            }
            if let url = MultiSubLinks.issues {
                Link("回報問題", destination: url)
            }
            if let url = MultiSubLinks.privacyPolicy {
                Link("隱私權政策", destination: url)
            }
        }
    }
}
