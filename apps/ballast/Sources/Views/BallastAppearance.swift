// BallastAppearance — Preserve the user's device-local appearance preference.
// INVARIANT: The system controls appearance unless the user chooses an override.
// WHY: Existing accents survive the transition to one screen.
import SwiftUI

enum BallastAccent {
    static let presets = ["tide", "cobalt", "copper", "graphite"]

    static func color(_ name: String, _ scheme: ColorScheme) -> Color {
        let dark = scheme == .dark
        switch name {
        case "cobalt": return dark ? Color(red: 0.48, green: 0.69, blue: 1) : Color(red: 0.14, green: 0.34, blue: 0.81)
        case "copper": return dark ? Color(red: 1, green: 0.64, blue: 0.42) : Color(red: 0.67, green: 0.29, blue: 0.10)
        case "graphite": return dark ? Color(white: 0.84) : Color(white: 0.27)
        case "tide": return dark ? Color(red: 0.43, green: 0.88, blue: 0.79) : Color(red: 0, green: 0.45, blue: 0.40)
        default:
            let hue = min(1, max(0, Double(name) ?? 0.46))
            return Color(hue: hue, saturation: dark ? 0.5 : 0.88, brightness: dark ? 1 : 0.46)
        }
    }
}

struct BallastAppearance: ViewModifier {
    @AppStorage("ballast.accent") private var accent = "tide"
    @AppStorage("ballast.appearance") private var mode = "System"
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        let override: ColorScheme? = mode == "Light" ? .light : mode == "Dark" ? .dark : nil
        content.tint(BallastAccent.color(accent, override ?? scheme))
            .preferredColorScheme(override)
    }
}

struct BallastAppearanceSettings: View {
    @AppStorage("ballast.accent") private var accent = "tide"
    @AppStorage("ballast.appearance") private var mode = "System"
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Section("Appearance") {
            Picker("Appearance", selection: $mode) {
                ForEach(["System", "Light", "Dark"], id: \.self) { Text($0) }
            }.pickerStyle(.segmented)
            HStack {
                ForEach(BallastAccent.presets, id: \.self) { name in
                    Button { accent = name } label: {
                        Circle().fill(BallastAccent.color(name, scheme)).frame(width: 32, height: 32)
                            .overlay { if accent == name { Image(systemName: "checkmark").bold().foregroundStyle(scheme == .dark ? Color.black : .white) } }
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }.buttonStyle(.plain).accessibilityLabel(name.capitalized)
                        .accessibilityAddTraits(accent == name ? .isSelected : [])
                }
                ColorPicker("Custom color", selection: Binding(get: {
                    BallastAccent.color(accent, scheme)
                }, set: { color in
                    var hue: CGFloat = 0, saturation: CGFloat = 0
                    if UIColor(color).getHue(&hue, saturation: &saturation, brightness: nil, alpha: nil) {
                        accent = saturation < 0.05 ? "graphite" : String(Double(hue))
                    }
                }), supportsOpacity: false).labelsHidden().frame(maxWidth: .infinity)
            }
        }
    }
}
