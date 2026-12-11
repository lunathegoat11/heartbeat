import SwiftUI
import HeartbeatKit

/// Colour themes. Each one sets the accent and the colours of every chart.
enum Theme: String, CaseIterable, Identifiable {
    case classic, ocean, ember, forest, grape

    var id: String { rawValue }

    var name: String {
        switch self {
        case .classic: "Classic"
        case .ocean: "Ocean"
        case .ember: "Ember"
        case .forest: "Forest"
        case .grape: "Grape"
        }
    }

    var accent: Color {
        switch self {
        case .classic: .accentColor
        case .ocean: Color(red: 0.05, green: 0.55, blue: 0.75)
        case .ember: Color(red: 0.92, green: 0.42, blue: 0.13)
        case .forest: Color(red: 0.18, green: 0.6, blue: 0.35)
        case .grape: Color(red: 0.55, green: 0.3, blue: 0.85)
        }
    }

    var cpu: Color { accent }

    var memory: Color {
        switch self {
        case .classic: .purple
        case .ocean: Color(red: 0.2, green: 0.75, blue: 0.7)
        case .ember: Color(red: 0.85, green: 0.25, blue: 0.4)
        case .forest: Color(red: 0.55, green: 0.7, blue: 0.2)
        case .grape: Color(red: 0.85, green: 0.35, blue: 0.65)
        }
    }

    var incoming: Color {
        switch self {
        case .classic: .blue
        case .ocean: Color(red: 0.1, green: 0.4, blue: 0.85)
        case .ember: Color(red: 0.95, green: 0.65, blue: 0.15)
        case .forest: Color(red: 0.1, green: 0.5, blue: 0.5)
        case .grape: Color(red: 0.4, green: 0.4, blue: 0.95)
        }
    }

    var outgoing: Color {
        switch self {
        case .classic: .orange
        case .ocean: Color(red: 0.4, green: 0.85, blue: 0.95)
        case .ember: Color(red: 0.7, green: 0.2, blue: 0.1)
        case .forest: Color(red: 0.75, green: 0.6, blue: 0.2)
        case .grape: Color(red: 0.95, green: 0.55, blue: 0.75)
        }
    }

    var gpu: Color {
        switch self {
        case .classic: .teal
        case .ocean: Color(red: 0.25, green: 0.6, blue: 0.95)
        case .ember: Color(red: 0.95, green: 0.5, blue: 0.3)
        case .forest: Color(red: 0.3, green: 0.75, blue: 0.5)
        case .grape: Color(red: 0.7, green: 0.45, blue: 0.95)
        }
    }
}

/// How numbers are shown, from Settings.
struct Units: Equatable {
    /// Network in bits per second instead of bytes.
    var networkBits = false
    /// App CPU as a share of the whole Mac instead of one core.
    var cpuPerMac = false
    var fahrenheit = false
    var cores = 1

    func appCPU(_ value: Double) -> String {
        Format.percent(cpuPerMac ? value / Double(max(cores, 1)) : value, decimals: 1)
    }

    func temperature(_ celsius: Double?) -> String {
        guard let celsius else { return "–" }
        return fahrenheit ? String(format: "%.0f °F", celsius * 9 / 5 + 32) : String(format: "%.0f °C", celsius)
    }

    func network(_ bytesPerSecond: Double) -> String {
        networkBits ? Format.bits(bytesPerSecond) : Format.rate(bytesPerSecond)
    }
}

extension EnvironmentValues {
    @Entry var theme: Theme = .classic
    @Entry var units = Units()
}

/// Reads theme and unit settings and hands them to every view below it.
struct ThemedRoot<Content: View>: View {
    @Environment(MonitorStore.self) private var store
    @AppStorage("theme") private var themeName = Theme.classic.rawValue
    @AppStorage("networkUnits") private var networkUnits = "bytes"
    @AppStorage("cpuScale") private var cpuScale = "core"
    @AppStorage("temperatureUnit") private var temperatureUnit = "celsius"
    @ViewBuilder var content: Content

    var body: some View {
        let theme = Theme(rawValue: themeName) ?? .classic
        content
            .environment(\.theme, theme)
            .environment(\.units, Units(networkBits: networkUnits == "bits",
                                        cpuPerMac: cpuScale == "mac",
                                        fahrenheit: temperatureUnit == "fahrenheit",
                                        cores: store.snapshot?.cpu.perCore.count ?? 1))
            .tint(theme.accent)
    }
}
