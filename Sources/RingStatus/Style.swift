import SwiftUI

extension Color {
    static let calmTeal = Color(red: 0.35, green: 0.78, blue: 0.86)
    static let calmViolet = Color(red: 0.47, green: 0.37, blue: 0.94)
}

extension Animation {
    /// Fast start, long settle: entrances and state changes.
    static func strongEaseOut(_ duration: Double) -> Animation {
        .timingCurve(0.23, 1, 0.32, 1, duration: duration)
    }
}

enum Format {
    /// The app's copy is English, so numbers and dates are too.
    static let locale = Locale(identifier: "en_US")

    /// "45 min", "7h 42m".
    static func duration(minutes: Int) -> String {
        minutes < 60 ? "\(minutes) min" : "\(minutes / 60)h \(minutes % 60)m"
    }

    /// Difference from the user's usual: "+0.3 °C", "−0.1 °C", "0.0 °C".
    static func temperature(_ deviation: Double, unit: UnitTemperature = UnitTemperature(forLocale: .current)) -> String {
        let value = tenths(deviation, unit)
        return (value > 0 ? "+" : value < 0 ? "−" : "") + String(format: "%.1f", Double(abs(value)) / 10) + " \(unit.symbol)"
    }

    /// Converts a difference, so without Fahrenheit's 32° offset.
    private static func tenths(_ celsius: Double, _ unit: UnitTemperature) -> Int {
        Int((celsius * (unit == .fahrenheit ? 1.8 : 1) * 10).rounded())
    }

    static func percent(_ share: Double) -> String { "\(Int((share * 100).rounded()))%" }

    /// "1:05", "0:28".
    static func countdown(_ seconds: Double) -> String {
        let whole = Int(seconds.rounded(.up))
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }
}
