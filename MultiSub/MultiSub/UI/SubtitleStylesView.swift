//
//  SubtitleStylesView.swift
//  MultiSub
//
//  字幕外觀: live preview, 5 one-click minimalist presets, and a collapsed
//  DisclosureGroup for fine-grained customization.
//

import AppKit
import SwiftUI

@MainActor
struct SubtitleStylesView: View {
    private struct StylePreset: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let style: SubtitleStyle
    }

    @Environment(ConfigStore.self) private var configStore
    @State private var showCustomDetails = false

    private let fontOptions: [(title: String, cssValue: String)] = [
        ("預設（Netflix Sans）", SubtitleStyle.defaultFontFamily),
        ("系統預設", "-apple-system, system-ui, \"PingFang TC\", sans-serif"),
        ("襯線體", "Georgia, \"Noto Serif TC\", serif"),
    ]

    private static let presets: [StylePreset] = [
        StylePreset(
            id: "netflix",
            title: "Netflix 原生",
            subtitle: "無底色柔和陰影",
            style: SubtitleStyle()
        ),
        StylePreset(
            id: "classic",
            title: "經典雙語",
            subtitle: "半透明黑底白字",
            style: {
                var s = SubtitleStyle()
                s.backgroundOpacity = 0.5
                s.outlineStyle = "hard"
                return s
            }()
        ),
        StylePreset(
            id: "minimal",
            title: "極簡純白",
            subtitle: "無底色清晰描邊",
            style: {
                var s = SubtitleStyle()
                s.textColor = "#ffffff"
                s.backgroundColor = "#000000"
                s.backgroundOpacity = 0.0
                s.outlineEnabled = true
                s.outlineColor = "#000000"
                s.outlineStyle = "hard"
                s.fontFamily = "-apple-system, system-ui, \"PingFang TC\", sans-serif"
                s.lineHeight = 1.30
                s.boldEnabled = false
                return s
            }()
        ),
        StylePreset(
            id: "cinema",
            title: "電影院",
            subtitle: "暖黃襯線字體",
            style: {
                var s = SubtitleStyle()
                s.textColor = "#ffeb85"
                s.backgroundColor = "#000000"
                s.backgroundOpacity = 0.65
                s.outlineEnabled = true
                s.outlineColor = "#000000"
                s.outlineStyle = "hard"
                s.fontFamily = "Georgia, \"Noto Serif TC\", serif"
                s.lineHeight = 1.40
                s.boldEnabled = false
                return s
            }()
        ),
        StylePreset(
            id: "study",
            title: "學習專注",
            subtitle: "高對比加粗易讀",
            style: {
                var s = SubtitleStyle()
                s.textColor = "#ffffff"
                s.backgroundColor = "#111111"
                s.backgroundOpacity = 0.82
                s.outlineEnabled = false
                s.outlineColor = "#000000"
                s.outlineStyle = "hard"
                s.fontFamily = "-apple-system, system-ui, \"PingFang TC\", sans-serif"
                s.lineHeight = 1.50
                s.boldEnabled = true
                return s
            }()
        ),
    ]

    private static let outlineOffsets: [CGSize] = [
        CGSize(width: -1, height: -1), CGSize(width: 0, height: -1), CGSize(width: 1, height: -1),
        CGSize(width: -1, height: 0), CGSize(width: 1, height: 0),
        CGSize(width: -1, height: 1), CGSize(width: 0, height: 1), CGSize(width: 1, height: 1),
    ]

    private var styles: SubtitleStyle { configStore.config.styles }

    var body: some View {
        VStack(spacing: 0) {
            preview
                .padding([.horizontal, .top])
                .padding(.bottom, 8)

            Form {
                Section("快速風格") {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                        ForEach(Self.presets) { preset in
                            presetCard(preset)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section {
                    DisclosureGroup("自訂細節", isExpanded: $showCustomDetails) {
                        ColorPicker("字色", selection: textColorBinding, supportsOpacity: false)
                        Picker("字體", selection: fontFamilyBinding) {
                            ForEach(fontOptions, id: \.cssValue) { option in
                                Text(option.title).tag(option.cssValue)
                            }
                        }
                        HStack {
                            Text("行高")
                            Slider(value: lineHeightBinding, in: 1.0...2.0)
                            Text(String(format: "%.2f", styles.lineHeight))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        Toggle("粗體", isOn: boldEnabledBinding)

                        Divider()

                        ColorPicker("背景色", selection: backgroundColorBinding, supportsOpacity: false)
                        HStack {
                            Text("背景不透明度")
                            Slider(value: backgroundOpacityBinding, in: 0...1)
                            Text(String(format: "%.0f%%", styles.backgroundOpacity * 100))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }

                        Divider()

                        Toggle("啟用描邊", isOn: outlineEnabledBinding)
                        Picker("描邊樣式", selection: outlineStyleBinding) {
                            Text("柔和（Netflix 風格）").tag("soft")
                            Text("清晰硬邊").tag("hard")
                        }
                        .disabled(!styles.outlineEnabled)
                        ColorPicker("描邊顏色", selection: outlineColorBinding, supportsOpacity: false)
                            .disabled(!styles.outlineEnabled)

                        Divider()

                        HStack {
                            Spacer()
                            Button("還原預設") { resetStyles() }
                        }
                    }
                }
            }
            .formStyle(.grouped)
        }
    }

    // MARK: - Preset Card

    private func presetCard(_ preset: StylePreset) -> some View {
        let isSelected = styles == preset.style
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return Button {
            configStore.update { $0.styles = preset.style }
        } label: {
            HStack(spacing: 10) {
                Text("Aa")
                    .font(.system(size: 13, weight: preset.style.boldEnabled ? .bold : .medium))
                    .foregroundStyle(color(fromHex: preset.style.textColor))
                    .frame(width: 34, height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(DesignSystem.previewPlayerBackground)
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(color(fromHex: preset.style.backgroundColor).opacity(preset.style.backgroundOpacity))
                            )
                    )
                VStack(alignment: .leading, spacing: 1) {
                    Text(preset.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(preset.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(isSelected ? Color.accentColor.opacity(0.08) : Color.primary.opacity(0.03)))
            .overlay(shape.strokeBorder(isSelected ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: isSelected ? 1.5 : 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: - Live preview

    private var preview: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(DesignSystem.previewPlayerBackground)
            VStack(spacing: 4) {
                previewSubtitleLine("I never thought I'd see you\nagain after everything that happened.", size: Self.previewOriginalSize)
                previewSubtitleLine("沒想到經歷了那些事之後\n我還能再次見到你。", size: Self.previewOriginalSize * 0.8)
            }
            .padding(.bottom, 16)
        }
        .frame(height: 140)
    }

    private static let previewOriginalSize: CGFloat = 15

    private func previewSubtitleLine(_ text: String, size: CGFloat) -> some View {
        outlinedPreviewText(text, size: size)
            .padding(.horizontal, size * 0.45)
            .padding(.vertical, size * 0.08)
            .background(color(fromHex: styles.backgroundColor).opacity(styles.backgroundOpacity), in: RoundedRectangle(cornerRadius: size * 0.15))
    }

    private func outlinedPreviewText(_ text: String, size: CGFloat) -> some View {
        ZStack {
            if styles.outlineEnabled, styles.outlineStyle == "hard" {
                ForEach(Array(Self.outlineOffsets.enumerated()), id: \.offset) { _, offset in
                    previewTextBase(text, size: size)
                        .foregroundStyle(color(fromHex: styles.outlineColor))
                        .offset(offset)
                }
            }
            if styles.outlineEnabled, styles.outlineStyle != "hard" {
                softOutlinedText(text, size: size)
            } else {
                previewTextBase(text, size: size)
                    .foregroundStyle(color(fromHex: styles.textColor))
            }
        }
        .multilineTextAlignment(.center)
    }

    /// The soft outline as stacked blurred shadows, the same layers (in em,
    /// so scaled by the font size) as shared.js's `outlineShadow()` draws
    /// on Netflix: (y offset, blur, opacity).
    private static let softOutlineLayers: [(y: CGFloat, blur: CGFloat, opacity: Double)] = [
        (0, 0.04, 0.95), (0, 0.09, 0.85), (0.03, 0.18, 0.7), (0, 0.35, 0.45),
    ]

    private func softOutlinedText(_ text: String, size: CGFloat) -> some View {
        let outline = color(fromHex: styles.outlineColor)
        // CSS blur radius is twice the Gaussian's standard deviation;
        // SwiftUI's shadow radius is close to the CSS value halved.
        return Self.softOutlineLayers.reduce(AnyView(
            previewTextBase(text, size: size).foregroundStyle(color(fromHex: styles.textColor))
        )) { view, layer in
            AnyView(view.shadow(color: outline.opacity(layer.opacity), radius: layer.blur * size / 2, x: 0, y: layer.y * size))
        }
    }

    private func previewLineSpacing(size: CGFloat) -> CGFloat {
        CGFloat(styles.lineHeight - 1) * size
    }

    private func previewTextBase(_ text: String, size: CGFloat) -> some View {
        Text(text)
            .font(.system(size: size, weight: styles.boldEnabled ? .bold : .regular))
            .lineSpacing(previewLineSpacing(size: size))
    }

    // MARK: - Bindings

    private var textColorBinding: Binding<Color> {
        Binding(
            get: { color(fromHex: configStore.config.styles.textColor) },
            set: { newValue in configStore.update { $0.styles.textColor = hexString(from: newValue) } }
        )
    }

    private var backgroundColorBinding: Binding<Color> {
        Binding(
            get: { color(fromHex: configStore.config.styles.backgroundColor) },
            set: { newValue in configStore.update { $0.styles.backgroundColor = hexString(from: newValue) } }
        )
    }

    private var outlineColorBinding: Binding<Color> {
        Binding(
            get: { color(fromHex: configStore.config.styles.outlineColor) },
            set: { newValue in configStore.update { $0.styles.outlineColor = hexString(from: newValue) } }
        )
    }

    private var fontFamilyBinding: Binding<String> {
        Binding(
            get: {
                let current = configStore.config.styles.fontFamily
                return fontOptions.contains { $0.cssValue == current } ? current : fontOptions[0].cssValue
            },
            set: { newValue in configStore.update { $0.styles.fontFamily = newValue } }
        )
    }

    private var lineHeightBinding: Binding<Double> {
        Binding(
            get: { configStore.config.styles.lineHeight },
            set: { newValue in configStore.update { $0.styles.lineHeight = newValue } }
        )
    }

    private var boldEnabledBinding: Binding<Bool> {
        Binding(
            get: { configStore.config.styles.boldEnabled },
            set: { newValue in configStore.update { $0.styles.boldEnabled = newValue } }
        )
    }

    private var backgroundOpacityBinding: Binding<Double> {
        Binding(
            get: { configStore.config.styles.backgroundOpacity },
            set: { newValue in configStore.update { $0.styles.backgroundOpacity = newValue } }
        )
    }

    private var outlineStyleBinding: Binding<String> {
        Binding(
            get: { configStore.config.styles.outlineStyle == "hard" ? "hard" : "soft" },
            set: { newValue in configStore.update { $0.styles.outlineStyle = newValue } }
        )
    }

    private var outlineEnabledBinding: Binding<Bool> {
        Binding(
            get: { configStore.config.styles.outlineEnabled },
            set: { newValue in configStore.update { $0.styles.outlineEnabled = newValue } }
        )
    }

    // MARK: - Actions

    private func resetStyles() {
        configStore.update { $0.styles = SubtitleStyle() }
    }

    private func hexString(from color: Color) -> String {
        guard let rgb = NSColor(color).usingColorSpace(.deviceRGB) else { return "#ffffff" }
        let r = Int(round(rgb.redComponent * 255))
        let g = Int(round(rgb.greenComponent * 255))
        let b = Int(round(rgb.blueComponent * 255))
        return String(format: "#%02x%02x%02x", r, g, b)
    }

    private func color(fromHex hex: String) -> Color {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let value = UInt32(s, radix: 16) else { return .white }
        let r = Double((value >> 16) & 0xff) / 255
        let g = Double((value >> 8) & 0xff) / 255
        let b = Double(value & 0xff) / 255
        return Color(red: r, green: g, blue: b)
    }
}
