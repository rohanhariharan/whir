import AppKit
import SwiftUI

struct AppearanceSettings: View {
    @State private var appearance = Preferences.appearance
    @State private var scheme = Preferences.colorScheme
    @Environment(\.colorScheme) private var shown
    @State private var icon = AppIcon.current
    @State private var family = Preferences.textFamily
    @State private var size = Preferences.textSize
    @State private var spacing = Preferences.lineSpacing

    private var isDefault: Bool {
        family == nil && size == Preferences.defaultTextSize && spacing == Preferences.defaultLineSpacing
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    ForEach(Preferences.Appearance.allCases, id: \.self) { choice in
                        AppearanceCard(choice: choice, isSelected: appearance == choice) { appearance = choice }
                    }
                }
                .padding(.vertical, 6)
                .onChange(of: appearance) { _, value in Preferences.appearance = value }
                HStack(spacing: 6) {
                    SettingLabel(title: "App icon", detail: "In the Dock while Whir is open.")
                    Spacer()
                    ForEach(AppIcon.allCases, id: \.self) { choice in
                        IconChoice(icon: choice, isSelected: icon == choice) { icon = choice }
                    }
                }
                .onChange(of: icon) { _, value in AppIcon.current = value }
            }

            Section("Theme") {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
                    ForEach(ColorScheme.all, id: \.id) { choice in
                        ThemeChoice(scheme: choice, dark: shown == .dark, isSelected: scheme == choice.id) { scheme = choice.id }
                    }
                }
                .padding(.vertical, 6)
                .onChange(of: scheme) { _, value in Preferences.colorScheme = value }
            }

            Section {
                Picker("Font", selection: $family) {
                    Text("Default (Fira Code)").tag(String?.none)
                    Divider()
                    ForEach(families, id: \.self) { Text($0).tag(String?.some($0)) }
                }
                .onChange(of: family) { _, value in Preferences.textFamily = value }
                LabeledContent("Size") {
                    HStack(spacing: 8) {
                        Text("\(Int(size)) pt").monospacedDigit()
                        Stepper("Size", value: $size, in: Preferences.textSizes, step: 1)
                            .labelsHidden()
                            .accessibilityValue("\(Int(size)) points")
                    }
                }
                .onChange(of: size) { _, value in Preferences.textSize = value }
                LabeledContent("Line spacing") {
                    HStack(spacing: 10) {
                        Slider(value: $spacing, in: Preferences.lineSpacings)
                            .labelsHidden()
                            .frame(width: 180)
                            .accessibilityLabel("Line spacing")
                        Text("\(Int((spacing * 100).rounded()))%")
                            .monospacedDigit()
                            .frame(width: 40, alignment: .trailing)
                    }
                }
                .onChange(of: spacing) { _, value in
                    let step = (value * 20).rounded() / 20
                    if step != value { spacing = step }
                    if step != Preferences.lineSpacing { Preferences.lineSpacing = step }
                }
                // Last, so that growing doesn't move the controls from under the pointer.
                TextPreview(family: family, size: size, spacing: spacing)
            } header: {
                Text("Terminal text")
            } footer: {
                if !isDefault {
                    Button("Reset Text") {
                        family = nil
                        size = Preferences.defaultTextSize
                        spacing = Preferences.defaultLineSpacing
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }
    }

    /// A chosen font stays in the list even if it has since been removed.
    private var families: [String] {
        guard let family, !Fonts.families.contains(family) else { return Fonts.families }
        return Fonts.families + [family]
    }
}

private struct IconChoice: View {
    let icon: AppIcon
    let isSelected: Bool
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            if let picture = icon.picture {
                Image(nsImage: picture)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 44, height: 44)
                    .padding(4)
                    .overlay {
                        if isSelected { RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(.tint, lineWidth: 2) }
                    }
                    .contentShape(.rect)
            }
        }
        .buttonStyle(.plain)
        .help(icon == .standard ? "Standard" : "Inverted")
        .accessibilityLabel(icon == .standard ? "Standard" : "Inverted")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Whir in miniature, in the colours you would get.
private struct AppearanceCard: View {
    let choice: Preferences.Appearance
    let isSelected: Bool
    let choose: () -> Void

    private var title: String {
        switch choice {
        case .system: return "Match Mac"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    var body: some View {
        Button(action: choose) {
            VStack(spacing: 8) {
                picture
                    .frame(height: 88)
                    .clipShape(.rect(cornerRadius: 9))
                    .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(.primary.opacity(0.14)) }
                    .padding(4)
                    .overlay {
                        if isSelected { RoundedRectangle(cornerRadius: 13).strokeBorder(.tint, lineWidth: 2) }
                    }
                Text(title)
                    .fontWeight(isSelected ? .semibold : .regular)
                    .foregroundStyle(isSelected ? .primary : .secondary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder private var picture: some View {
        switch choice {
        case .light: MiniWindow(theme: Theme(isDark: false))
        case .dark: MiniWindow(theme: Theme(isDark: true))
        case .system:
            MiniWindow(theme: Theme(isDark: false))
                .overlay { MiniWindow(theme: Theme(isDark: true)).clipShape(Diagonal()) }
        }
    }

    private struct Diagonal: Shape {
        func path(in rect: CGRect) -> Path {
            Path { path in
                path.move(to: CGPoint(x: rect.width * 0.62, y: 0))
                path.addLine(to: CGPoint(x: rect.width, y: 0))
                path.addLine(to: CGPoint(x: rect.width, y: rect.height))
                path.addLine(to: CGPoint(x: rect.width * 0.38, y: rect.height))
                path.closeSubpath()
            }
        }
    }
}

private struct MiniWindow: View {
    let theme: Theme

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 3) {
                    ForEach(0..<3, id: \.self) { _ in Circle().fill(Color(theme.tertiary)).frame(width: 4, height: 4) }
                }
                .padding(.bottom, 4)
                line(theme.tertiary, 18)
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color(theme.selected))
                    .frame(height: 10)
                    .overlay(alignment: .leading) { line(theme.ink, 16).padding(.leading, 4) }
                line(theme.tertiary, 22).padding(.leading, 4)
            }
            .padding(7)
            .frame(width: 44, alignment: .topLeading)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) { line(theme.finished, 8); line(theme.ink, 30) }
                line(theme.secondary, 46)
                line(theme.secondary, 34)
                HStack(spacing: 4) { line(theme.finished, 8); Rectangle().fill(Color(theme.cursor)).frame(width: 4, height: 7) }
            }
            .padding(9)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(theme.pane), in: .rect(cornerRadius: 5))
            .padding([.vertical, .trailing], 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(theme.chrome))
    }

    private func line(_ color: NSColor, _ width: CGFloat) -> some View {
        Capsule().fill(Color(color)).frame(width: width, height: 3)
    }
}

/// Three lines of a terminal, set exactly as the panes set them.
private struct TextPreview: View {
    @Environment(\.colorScheme) private var scheme
    let family: String?
    let size: Double
    let spacing: Double

    var body: some View {
        let theme = Theme(isDark: scheme == .dark)
        let regular = Fonts.mono(family: family, size: size)
        let bold = Font(Fonts.mono(family: family, size: size, bold: true))
        let height = Fonts.lineHeight(regular, spacing: spacing)
        let prompt = Text("~/shop ").foregroundColor(Color(theme.cursor))
            + Text("\u{e0a0} main ").foregroundColor(Color(theme.finished))
        VStack(alignment: .leading, spacing: 0) {
            Group {
                prompt + Text("$ npm test")
                Text("✗ 2 ferns: $36, got $1818").foregroundColor(Color(theme.failed))
                Text("1 failed").font(bold) + Text(", 12 passed (0.8s)").foregroundColor(Color(theme.secondary))
            }
            .lineLimit(1)
            .fixedSize()
            .frame(height: height)
        }
        .font(Font(regular))
        .foregroundStyle(Color(theme.ink))
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 92, alignment: .leading)
        .background(Color(theme.pane))
        .clipShape(.rect(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.1)) }
        .accessibilityHidden(true)
    }
}

/// A theme as a pane would show it: its page, a line of text, and the colours
/// programs print in.
private struct ThemeChoice: View {
    let scheme: ColorScheme
    let dark: Bool
    let isSelected: Bool
    let choose: () -> Void

    private var variant: ColorScheme.Variant { dark ? scheme.dark : scheme.light }
    private func color(_ v: UInt32) -> Color { Color(nsColor: Palette.hex(v)) }

    var body: some View {
        Button(action: choose) {
            VStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 4) {
                        Text("~").foregroundStyle(color(variant.named[4]))
                        Text("git status").foregroundStyle(color(variant.ink))
                    }
                    .font(.system(size: 10, design: .monospaced))
                    HStack(spacing: 4) {
                        ForEach([1, 2, 3, 4, 5, 6], id: \.self) { index in
                            RoundedRectangle(cornerRadius: 2).fill(color(variant.named[index])).frame(width: 9, height: 9)
                        }
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, minHeight: 56, alignment: .topLeading)
                .background(color(variant.pane), in: .rect(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.14)) }
                .padding(3)
                .overlay {
                    if isSelected { RoundedRectangle(cornerRadius: 11).strokeBorder(.tint, lineWidth: 2) }
                }
                Text(scheme.name).font(.system(size: 12))
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(scheme.name)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
