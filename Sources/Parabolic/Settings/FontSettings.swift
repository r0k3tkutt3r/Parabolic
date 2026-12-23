import SwiftUI
import AppKit
import ParabolicKit

struct FontSettings: View {
    @Environment(AppSettings.self) private var settings
    @Environment(\.theme) private var theme

    var body: some View {
        @Bindable var settings = settings
        SettingsScroll {
            SettingGroup("Transcript") {
                SettingRow(.transcriptFont) { title in
                    FamilyPicker(title: title, family: $settings.typography.transcript.family,
                                 families: Fonts.all, systemLabel: "System")
                }
                SettingRow(.transcriptSize) { SizeField(title: $0, size: $settings.typography.transcript.size) }
            }
            SettingGroup("Code") {
                SettingRow(.codeFont) { title in
                    FamilyPicker(title: title, family: $settings.typography.code.family,
                                 families: Fonts.monospaced, systemLabel: "System Monospaced")
                }
                SettingRow(.codeSize) { SizeField(title: $0, size: $settings.typography.code.size) }
            }
            SettingGroup("Preview") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Agents write their replies in this font, with `inline code` set apart.")
                        .font(settings.typography.body)
                        .foregroundStyle(theme[.textPrimary])
                    Text("let files = try load(root).sorted()")
                        .font(settings.typography.codeFont)
                        .foregroundStyle(theme[.textPrimary])
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(theme[.codeBackground], in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .padding(.vertical, 10)
            }
            SettingGroup("Interface") {
                SettingRow(.interfaceSize, "Sets the size of sidebar rows and controls.") { title in
                    Picker(title, selection: $settings.interfaceSize) {
                        ForEach(InterfaceSize.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
            }
        }
    }
}

private enum Fonts {
    static let all = NSFontManager.shared.availableFontFamilies.filter { !$0.hasPrefix(".") }.sorted()
    static let monospaced: [String] = {
        let names = NSFontManager.shared.availableFontNames(with: .fixedPitchFontMask) ?? []
        return Set(names.compactMap { NSFont(name: $0, size: 12)?.familyName })
            .filter { !$0.hasPrefix(".") }
            .sorted()
    }()
}

private struct FamilyPicker: View {
    let title: String
    @Binding var family: String?
    let families: [String]
    let systemLabel: String

    var body: some View {
        Picker(title, selection: $family) {
            Text(systemLabel).tag(String?.none)
            Divider()
            ForEach(families, id: \.self) { Text($0).tag(Optional($0)) }
        }
    }
}

private struct SizeField: View {
    let title: String
    @Binding var size: Double
    @Environment(\.theme) private var theme

    private static let sizes: ClosedRange<Double> = 9...28

    var body: some View {
        HStack(spacing: 6) {
            TextField(title, value: Binding(get: { size },
                                            set: { size = min(max($0, Self.sizes.lowerBound), Self.sizes.upperBound) }),
                      format: .number.precision(.fractionLength(0...1)))
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .frame(width: 48)
            Stepper(title, value: $size, in: Self.sizes, step: 0.5)
            Text("pt").foregroundStyle(theme[.textSecondary])
        }
    }
}
