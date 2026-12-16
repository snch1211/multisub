//
//  DesignSystem.swift
//  MultiSub
//
//  The *only* place `if #available(macOS 26.0, *)` may
//  appear. Feature views call these wrappers instead of branching themselves.
//

import SwiftUI

enum MSBrand {
    /// Hardcoded-color exception #1 — brand accent: the sidebar logo's
    /// lower bar, a few icons, and the free-quota meter once it's used up.
    /// Never on buttons/controls.
    static let accent = Color(red: 0.898, green: 0.137, blue: 0.184)

    /// "Done / working" states (saved, downloaded, enabled). Ink rather than
    /// green: red is the brand and the one alarm color, and green next to it
    /// clashed. Matches `--ok` in the Safari popup and the Chrome extension.
    static let ok = Color.primary.opacity(0.75)

    /// Clearance for the sidebar's brand row under `.windowStyle(.hiddenTitleBar)`
    /// (see `MultiSubApp`), which stops reserving that space for us the way a
    /// normal toolbar/titlebar would. Matches the traffic-light control strip's
    /// height on current macOS; named here (instead of a bare literal in
    /// `SidebarView`) since it'd need revisiting if that strip's height changes.
    static let sidebarTopInset: CGFloat = 28
}

enum DesignSystem {
    /// `MULTISUB_FORCE_LEGACY_UI=1` forces the macOS 15.0 fallback path even
    /// on a macOS 26 dev machine (no 15.x hardware to
    /// test on otherwise). DEBUG-only so a Release build can't be forced.
    static var forceLegacyUI: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.environment["MULTISUB_FORCE_LEGACY_UI"] == "1"
        #else
        return false
        #endif
    }

    /// Hardcoded-color exception #2 — the subtitle-styles tab's
    /// fake player background. Must render as a dark player frame
    /// regardless of system light/dark mode, so it's exempt from the
    /// semantic-color rule (same exception `ViewController.buildStylesTab`
    /// used via `NSColor(calibratedWhite:alpha:)`). Raised from 0.1 to 0.32 — the user found near-black too dark to
    /// distinguish a black/semi-transparent overlay background against it.
    static let previewPlayerBackground = Color(white: 0.32)
}

/// Status indicator: a semantic-colored 8pt dot + label.
@MainActor
struct StatusDot: View {
    let color: Color
    let text: String

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
            Text(text)
        }
        // Without this, VoiceOver reads the dot and the label as two
        // separate elements (the dot itself as an unlabeled shape).
        .accessibilityElement(children: .combine)
    }
}

/// A search field that lives in view content rather than the window
/// toolbar — for panel-local search (e.g. filtering one list among several
/// in a split view), where the usual `.searchable()` toolbar field
/// doesn't apply because only one `.searchable()` can occupy the window's
/// toolbar at a time. Mirrors System Settings' sidebar-list search field
/// (magnifying glass + clear button in a rounded, materialed capsule)
/// instead of a plain bordered `TextField`, which doesn't read as native.
@MainActor
struct MSInlineSearchField: View {
    let prompt: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜尋")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// CEFR level pill, colored from easy (green) to hard (red).
@MainActor
struct CEFRBadge: View {
    let level: String

    private var colors: (background: Color, foreground: Color) {
        switch level.uppercased() {
        case "A1": return (.green, .white)
        case "A2": return (.teal, .white)
        case "B1": return (.blue, .white)
        case "B2": return (.yellow, .black)
        case "C1": return (.orange, .black)
        case "C2": return (.red, .white)
        default: return (.gray, .white)
        }
    }

    var body: some View {
        Text(level.uppercased())
            .font(.caption.bold())
            .foregroundStyle(colors.foreground)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(colors.background, in: Capsule())
    }
}

// MARK: - Toast

/// One-off results (測試連線, 已儲存, errors) as a small capsule at the
/// bottom of the window that leaves by itself, like the Chrome options page.
/// Errors stay longer; hovering keeps a toast up.
@MainActor
@Observable
final class ToastCenter {
    static let shared = ToastCenter()

    struct Toast: Equatable, Identifiable {
        let id = UUID()
        let text: String
        let isError: Bool
    }

    private(set) var current: Toast?
    private var hideTask: Task<Void, Never>?

    func show(_ text: String, isError: Bool = false) {
        let toast = Toast(text: text, isError: isError)
        withAnimation(.snappy) { current = toast }
        arm(seconds: isError ? 7 : 3.2)
    }

    func hold() { hideTask?.cancel() }

    func arm(seconds: Double = 1.6) {
        hideTask?.cancel()
        let id = current?.id
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, self.current?.id == id else { return }
            withAnimation(.easeOut(duration: 0.2)) { self.current = nil }
        }
    }

    func dismiss() {
        hideTask?.cancel()
        withAnimation(.easeOut(duration: 0.2)) { current = nil }
    }
}

@MainActor
private struct ToastHost: ViewModifier {
    @State private var center = ToastCenter.shared

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if let toast = center.current {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: toast.isError ? "exclamationmark.circle.fill" : "checkmark")
                        .foregroundStyle(toast.isError ? Color(red: 1, green: 0.54, blue: 0.5) : .white)
                    Text(toast.text)
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                .font(.callout)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .frame(maxWidth: 460)
                .background(Color(white: 0.13).opacity(0.94), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .shadow(color: .black.opacity(0.2), radius: 12, y: 4)
                .padding(.bottom, 24)
                .padding(.horizontal, 16)
                .id(toast.id)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .onHover { inside in inside ? center.hold() : center.arm() }
                .onTapGesture { center.dismiss() }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isStaticText)
                .onAppear {
                    AccessibilityNotification.Announcement(toast.text).post()
                }
            }
        }
    }
}

extension View {
    /// Shows `ToastCenter.shared` toasts over this view.
    func toastHost() -> some View { modifier(ToastHost()) }
}
