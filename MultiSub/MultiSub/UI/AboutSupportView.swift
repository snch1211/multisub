//
//  AboutSupportView.swift
//  MultiSub
//
//  關於與支持:
//  - Section 1: Live free hosted AI usage stats (lines, videos, estimated USD & TWD cost)
//  - Section 2: Support MultiSub — strictly compliant with Apple App Store Review
//               Guideline 3.1.1 (native StoreKit 2 voluntary consumable tip jar
//               under #if APP_STORE with zero external donation links; optional
//               Buy Me a Coffee button only under #if !APP_STORE)
//  - Section 3: About MultiSub (version, MIT License, GitHub, Privacy Policy, credits)
//

import AppKit
import SwiftUI

@MainActor
struct AboutSupportView: View {
    @State private var usage: HostedUsageStats = HostedLLM.readUsage()
    #if APP_STORE
    @Environment(TipJarStore.self) private var tipJar
    #endif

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
        #if APP_STORE
        .task {
            await tipJar.loadProducts()
        }
        .onChange(of: tipJar.feedback) { _, newValue in
            switch newValue {
            case .none:
                break
            case .thankYou(let tier, _):
                ToastCenter.shared.show("感謝你的支持（\(tier.title)）！")
            case .cancelled:
                ToastCenter.shared.show("已取消打賞")
            case .pending:
                ToastCenter.shared.show("已送出購買請求，等待核准中")
            case .failed(let message, _):
                ToastCenter.shared.show(message, isError: true)
            }
        }
        #endif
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
            Text("內建 AI 的費用由作者自行支付。覺得好用的話，歡迎自由打賞分擔一點成本。純屬自願支持開發，所有功能完全免費。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            tipFeedbackRows
            tipProductsRows
            #endif
        }
    }

    #if APP_STORE
    @ViewBuilder
    private var tipFeedbackRows: some View {
        switch tipJar.feedback {
        case .thankYou(let tier, _):
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "heart.fill")
                    .foregroundStyle(MSBrand.accent)
                    .frame(width: 24, alignment: .center)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("非常感謝你的支持！")
                        .font(.subheadline.weight(.semibold))
                    Text("謝謝你的「\(tier.title)」，這份鼓勵會幫助 MultiSub 持續維護與改進。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 2)
        case .pending:
            HStack(spacing: 10) {
                Image(systemName: "clock")
                    .foregroundStyle(.secondary)
                    .frame(width: 24, alignment: .center)
                    .accessibilityHidden(true)
                Text("已送出購買請求，待核准完成後會自動生效。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .failed(let message, _):
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.circle")
                    .foregroundStyle(MSBrand.accent)
                    .frame(width: 24, alignment: .center)
                    .accessibilityHidden(true)
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .none, .cancelled:
            if tipJar.hasSupported {
                HStack(spacing: 10) {
                    Image(systemName: "heart.fill")
                        .font(.caption)
                        .foregroundStyle(MSBrand.accent)
                        .frame(width: 24, alignment: .center)
                        .accessibilityHidden(true)
                    Text("已支持過 MultiSub，謝謝你的鼓勵。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private var tipProductsRows: some View {
        switch tipJar.loadState {
        case .idle, .loading:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("正在載入打賞選項…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        case .loaded(let products):
            ForEach(products) { product in
                tipRow(for: product)
            }
        case .unavailable(let message):
            HStack(alignment: .center, spacing: 12) {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("重新載入") {
                    Task { await tipJar.loadProducts(force: true) }
                }
                .controlSize(.small)
            }
            .padding(.vertical, 2)
        }
    }

    private func tipRow(for product: TipProduct) -> some View {
        HStack(spacing: 12) {
            Image(systemName: product.tier.symbolName)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(product.tier == .large ? MSBrand.accent : .secondary)
                .frame(width: 24, alignment: .center)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(product.tier.title)
                    .font(.body.weight(.medium))
                Text(product.tier.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 12)

            Button {
                Task { await tipJar.purchase(product) }
            } label: {
                if tipJar.purchasingProductID == product.productID {
                    ProgressView()
                        .controlSize(.small)
                        .frame(minWidth: 58)
                } else {
                    Text(product.displayPrice)
                        .monospacedDigit()
                        .frame(minWidth: 58)
                }
            }
            .buttonStyle(.bordered)
            .disabled(tipJar.isPurchasing)
            .accessibilityLabel("\(product.tier.title)，\(product.displayPrice)")
        }
        .padding(.vertical, 2)
    }
    #endif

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
