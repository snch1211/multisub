//
//  SafariSupport.swift
//  MultiSub
//
//  Safari-facing helpers shared by the onboarding page and 一般設定: the
//  extension's enabled state, opening its settings pane, opening Netflix
//  in Safari specifically, and plain-language text for SafariServices'
//  errors.
//

import AppKit
import SafariServices
import SwiftUI

/// The Safari extension is always "<app bundle id>.Extension" (see MultiSub.xcconfig).
let extensionBundleIdentifier = AppIdentity.extensionBundleID

enum SafariExtensionState: Equatable {
    case checking
    case enabled
    case disabled
    /// Safari couldn't report a state (e.g. the extension isn't registered
    /// yet because Safari hasn't seen this build). Carries what the user
    /// can do about it (`SafariErrorText.guidance`), never the raw error.
    case unknown(String)

    var isEnabled: Bool { self == .enabled }

    var color: Color {
        switch self {
        case .checking: return .secondary
        case .enabled: return MSBrand.ok
        case .disabled: return .orange
        case .unknown: return .red
        }
    }

    var text: String {
        switch self {
        case .checking: return "檢查中…"
        case .enabled: return "已啟用"
        case .disabled: return "尚未啟用"
        case .unknown: return "無法取得狀態"
        }
    }

    /// What to do next, shown under the status line.
    var guidance: String? {
        if case .unknown(let guidance) = self { return guidance }
        return nil
    }

    /// Asks Safari for the current state. Bridged through a continuation that
    /// resumes with plain values: the completion handler runs on an arbitrary
    /// queue, and `SFSafariExtensionState` itself isn't Sendable.
    static func fetch() async -> SafariExtensionState {
        await withCheckedContinuation { continuation in
            SFSafariExtensionManager.getStateOfSafariExtension(withIdentifier: extensionBundleIdentifier) { state, error in
                if let state {
                    continuation.resume(returning: state.isEnabled ? .enabled : .disabled)
                } else {
                    continuation.resume(returning: .unknown(SafariErrorText.guidance(for: error)))
                }
            }
        }
    }
}

/// Links shown in 一般設定 › 關於 and on the onboarding page. Set per build in
/// MultiSub.xcconfig (MULTISUB_PRIVACY_URL / MULTISUB_SOURCE_URL).
enum MultiSubLinks {
    static var privacyPolicy: URL? { url(forInfoKey: "MultiSubPrivacyPolicyURL") }
    static var sourceCode: URL? { url(forInfoKey: "MultiSubSourceURL") }
    static var issues: URL? { sourceCode?.appendingPathComponent("issues") }

    private static func url(forInfoKey key: String) -> URL? {
        guard let raw = Bundle.main.object(forInfoDictionaryKey: key) as? String,
              raw.hasPrefix("https://") else { return nil }
        return URL(string: raw)
    }
}

/// Plain-language guidance for SafariServices' errors, which on their own
/// read like "SFErrorDomain error 1". Codes are `SFErrorCode` from
/// SafariServices/SFError.h.
enum SafariErrorText {
    private static let restartSafari = "請結束 Safari（⌘Q）再重新打開，然後回到這裡。"

    static func guidance(for error: Error?) -> String {
        guard let error else { return "Safari 沒有回報原因。" + restartSafari }
        let nsError = error as NSError
        if nsError.domain == SFErrorDomain, let code = SFErrorCode(rawValue: nsError.code) {
            switch code {
            case .noExtensionFound:
                // Safari hasn't picked up this copy of the app yet: it scans
                // for extensions when it launches.
                return "Safari 還沒抓到 MultiSub。" + restartSafari
            case .loadingInterrupted:
                return "Safari 讀取 MultiSub 時中斷了。" + restartSafari
            case .noAttachmentFound:
                return "Safari 讀不到 MultiSub 的延伸功能。" + restartSafari
            @unknown default:
                break
            }
        }
        // Anything else: the same advice, plus the code for a bug report.
        return "Safari 沒有回應。" + restartSafari + "（\(nsError.domain) \(nsError.code)）"
    }
}

enum SafariLauncher {
    /// Opens Safari's 設定 › 延伸功能 with MultiSub selected. Returns what to
    /// tell the user when Safari can't (nil when it opened).
    static func openExtensionSettings() async -> String? {
        await withCheckedContinuation { continuation in
            SFSafariApplication.showPreferencesForExtension(withIdentifier: extensionBundleIdentifier) { error in
                continuation.resume(returning: error.map { SafariErrorText.guidance(for: $0) })
            }
        }
    }

    /// Opens Netflix's home page in Safari even when another browser is the
    /// default: MultiSub only exists as a Safari extension, so the default
    /// browser would show Netflix without any of it. Falls back to the
    /// default browser only if Safari can't be located at all.
    static func openNetflix() {
        guard let url = URL(string: "https://www.netflix.com/browse") else { return }
        guard let safari = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari") else {
            NSWorkspace.shared.open(url)
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open([url], withApplicationAt: safari, configuration: configuration) { _, _ in }
    }
}

/// Status on the left, the button to fix it on the right: one Form row,
/// shared by the onboarding page and 一般設定. When Safari can't report the
/// state, or can't open its settings, what to do about it goes underneath.
@MainActor
struct SafariExtensionRow: View {
    let state: SafariExtensionState

    @State private var openError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                StatusDot(color: state.color, text: state.text)
                    .lineLimit(2)
                Spacer(minLength: 8)
                Button("打開 Safari 設定") {
                    Task { openError = await SafariLauncher.openExtensionSettings() }
                }
            }
            if let guidance = openError ?? state.guidance {
                Text(guidance)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        // A state Safari did report means the earlier failure is over.
        .onChange(of: state) { _, newValue in
            if newValue == .enabled || newValue == .disabled { openError = nil }
        }
    }
}

// MARK: - First-run setup guide (一般設定)

/// The two things a first-time user must do in Safari, as numbered steps at
/// the top of 一般設定. Each step ticks itself off: the extension's state
/// comes from Safari, the Netflix permission from the first ping a Netflix
/// tab sends (`SetupProgress`). 收起 hides it for good once it's done; until
/// then it folds to one line that opens it again.
@MainActor
struct SetupGuideSection: View {
    let extensionState: SafariExtensionState
    let netflixAccessSeen: Bool
    @Binding var collapsed: Bool

    @State private var openError: String?

    private var stepOneDone: Bool { extensionState.isEnabled }
    private var stepTwoDone: Bool { netflixAccessSeen }
    private var allDone: Bool { stepOneDone && stepTwoDone }
    private var doneCount: Int { (stepOneDone ? 1 : 0) + (stepTwoDone ? 1 : 0) }

    var body: some View {
        if collapsed {
            if !allDone { foldedRow }
        } else {
            Section {
                SetupStepRow(
                    number: 1, symbol: "safari", done: stepOneDone,
                    title: "在 Safari 啟用 MultiSub",
                    detail: "打開 Safari「設定 › 延伸功能」，勾選 MultiSub。",
                    actionTitle: stepOneDone ? nil : "打開 Safari 設定",
                    onAction: openSafariSettings,
                    note: stepOneDone ? nil : (openError ?? extensionState.guidance)
                )
                SetupStepRow(
                    number: 2, symbol: "hand.tap", done: stepTwoDone,
                    title: "允許 MultiSub 讀取 Netflix",
                    detail: "到 netflix.com，點 Safari 工具列的 MultiSub 按鈕，選「在此網站一律允許」。之後打開的影片就會有雙語字幕。",
                    actionTitle: stepTwoDone ? nil : "在 Safari 打開 Netflix",
                    onAction: { SafariLauncher.openNetflix() },
                    note: nil
                ) {
                    if !stepTwoDone { PermissionMenuSketch() }
                }
            } header: {
                HStack {
                    Text("第一次使用")
                    Spacer()
                    Text(allDone ? "都設定好了" : "\(doneCount) / 2 完成")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            } footer: {
                HStack {
                    Spacer()
                    Button(allDone ? "完成，收起" : "先收起") {
                        withAnimation(.snappy) { collapsed = true }
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    private func openSafariSettings() {
        Task { openError = await SafariLauncher.openExtensionSettings() }
    }

    private var foldedRow: some View {
        Section {
            HStack(spacing: 10) {
                Image(systemName: "list.number")
                    .foregroundStyle(.secondary)
                Text("第一次使用的設定還差 \(2 - doneCount) 步")
                Spacer()
                Button("展開") {
                    withAnimation(.snappy) { collapsed = false }
                }
                .controlSize(.small)
            }
        }
    }
}

/// One numbered step: a badge (number, or a check once done), what to do,
/// and the button that does it.
@MainActor
private struct SetupStepRow<Extra: View>: View {
    let number: Int
    let symbol: String
    let done: Bool
    let title: String
    let detail: String
    let actionTitle: String?
    let onAction: () -> Void
    let note: String?
    @ViewBuilder var extra: () -> Extra

    init(number: Int, symbol: String, done: Bool, title: String, detail: String,
         actionTitle: String?, onAction: @escaping () -> Void, note: String?,
         @ViewBuilder extra: @escaping () -> Extra = { EmptyView() }) {
        self.number = number
        self.symbol = symbol
        self.done = done
        self.title = title
        self.detail = detail
        self.actionTitle = actionTitle
        self.onAction = onAction
        self.note = note
        self.extra = extra
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle()
                    .fill(done ? Color.primary.opacity(0.08) : MSBrand.accent.opacity(0.12))
                if done {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.secondary)
                } else {
                    Text("\(number)")
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundStyle(MSBrand.accent)
                }
            }
            .frame(width: 26, height: 26)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: symbol)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(title)
                        .fontWeight(.semibold)
                        .foregroundStyle(done ? .secondary : .primary)
                }
                if !done {
                    Text(detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    extra()
                        .padding(.top, 4)
                }
                if let note {
                    Text(note)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            if let actionTitle {
                Button(actionTitle, action: onAction)
            } else {
                Text("已完成")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("第 \(number) 步：\(title)\(done ? "，已完成" : "")")
    }
}

/// A small drawing of what to look for after clicking the toolbar button:
/// Safari's permission menu with 「在此網站一律允許」 picked.
@MainActor
private struct PermissionMenuSketch: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                BrandLogoView(scale: 0.5)
                Text("MultiSub 想讀取 netflix.com")
                    .font(.caption.weight(.semibold))
            }
            .padding(.bottom, 4)
            menuItem("允許一天", picked: false)
            menuItem("在此網站一律允許", picked: true)
        }
        .padding(8)
        .frame(maxWidth: 240, alignment: .leading)
        .background(.background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.separator))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Safari 選單：在此網站一律允許")
    }

    private func menuItem(_ text: String, picked: Bool) -> some View {
        Text(text)
            .font(.caption)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(picked ? Color.white : Color.primary)
            .background(picked ? Color.accentColor : Color.clear, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
    }
}
