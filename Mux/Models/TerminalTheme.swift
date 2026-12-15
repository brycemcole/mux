import UIKit
import SwiftTerm

enum TerminalTheme: String, Codable, CaseIterable, Identifiable, Sendable {
    case obsidian
    case midnight
    case forest
    case black
    case graphite
    case dusk
    case ember
    case paper
    case daylight
    case sand

    static var lightThemes: [TerminalTheme] { allCases.filter(\.isLight) }
    static var darkThemes: [TerminalTheme] { allCases.filter { !$0.isLight } }

    var id: String { rawValue }

    var name: String {
        switch self {
        case .obsidian: "Obsidian"
        case .midnight: "Midnight"
        case .forest: "Evergreen"
        case .black: "Black"
        case .graphite: "Graphite"
        case .dusk: "Dusk"
        case .ember: "Ember"
        case .paper: "Paper"
        case .daylight: "Daylight"
        case .sand: "Sand"
        }
    }

    var isLight: Bool {
        switch self {
        case .paper, .daylight, .sand: true
        default: false
        }
    }

    var backgroundColor: UIColor {
        switch self {
        case .obsidian: UIColor(red: 0.043, green: 0.051, blue: 0.071, alpha: 1)
        case .midnight: UIColor(red: 0.047, green: 0.067, blue: 0.125, alpha: 1)
        case .forest: UIColor(red: 0.047, green: 0.075, blue: 0.067, alpha: 1)
        case .black: UIColor(red: 0.000, green: 0.000, blue: 0.000, alpha: 1)
        case .graphite: UIColor(red: 0.094, green: 0.094, blue: 0.106, alpha: 1)
        case .dusk: UIColor(red: 0.071, green: 0.055, blue: 0.110, alpha: 1)
        case .ember: UIColor(red: 0.086, green: 0.063, blue: 0.047, alpha: 1)
        case .paper: UIColor(red: 0.969, green: 0.969, blue: 0.961, alpha: 1)
        case .daylight: UIColor(red: 1.000, green: 1.000, blue: 1.000, alpha: 1)
        case .sand: UIColor(red: 0.980, green: 0.961, blue: 0.918, alpha: 1)
        }
    }

    var foregroundColor: UIColor {
        switch self {
        case .obsidian: UIColor(red: 0.925, green: 0.941, blue: 0.965, alpha: 1)
        case .midnight: UIColor(red: 0.898, green: 0.929, blue: 0.980, alpha: 1)
        case .forest: UIColor(red: 0.902, green: 0.945, blue: 0.918, alpha: 1)
        case .black: UIColor(red: 0.898, green: 0.898, blue: 0.898, alpha: 1)
        case .graphite: UIColor(red: 0.894, green: 0.894, blue: 0.906, alpha: 1)
        case .dusk: UIColor(red: 0.918, green: 0.902, blue: 0.965, alpha: 1)
        case .ember: UIColor(red: 0.961, green: 0.918, blue: 0.867, alpha: 1)
        case .paper: UIColor(red: 0.118, green: 0.133, blue: 0.165, alpha: 1)
        case .daylight: UIColor(red: 0.067, green: 0.075, blue: 0.094, alpha: 1)
        case .sand: UIColor(red: 0.231, green: 0.200, blue: 0.161, alpha: 1)
        }
    }

    var cursorColor: UIColor {
        switch self {
        case .obsidian: UIColor(red: 0.310, green: 0.678, blue: 0.988, alpha: 1)
        case .midnight: UIColor(red: 0.439, green: 0.725, blue: 1.000, alpha: 1)
        case .forest: UIColor(red: 0.341, green: 0.839, blue: 0.592, alpha: 1)
        case .black: UIColor(red: 1.000, green: 1.000, blue: 1.000, alpha: 1)
        case .graphite: UIColor(red: 0.631, green: 0.631, blue: 0.667, alpha: 1)
        case .dusk: UIColor(red: 0.749, green: 0.580, blue: 1.000, alpha: 1)
        case .ember: UIColor(red: 0.984, green: 0.573, blue: 0.235, alpha: 1)
        case .paper: UIColor(red: 0.129, green: 0.451, blue: 0.882, alpha: 1)
        case .daylight: UIColor(red: 0.000, green: 0.478, blue: 1.000, alpha: 1)
        case .sand: UIColor(red: 0.761, green: 0.392, blue: 0.122, alpha: 1)
        }
    }

    var ansiPalette: [SwiftTerm.Color] {
        if isLight {
            return [
                Self.termColor(0x1E, 0x22, 0x2A),
                Self.termColor(0xC9, 0x2A, 0x2A),
                Self.termColor(0x2B, 0x8A, 0x3E),
                Self.termColor(0xB0, 0x72, 0x19),
                Self.termColor(0x19, 0x71, 0xC2),
                Self.termColor(0x86, 0x2E, 0x9C),
                Self.termColor(0x0B, 0x72, 0x85),
                Self.termColor(0x49, 0x50, 0x57),
                Self.termColor(0x86, 0x8E, 0x96),
                Self.termColor(0xE0, 0x31, 0x31),
                Self.termColor(0x2F, 0x9E, 0x44),
                Self.termColor(0xD9, 0x82, 0x2B),
                Self.termColor(0x1C, 0x7E, 0xD6),
                Self.termColor(0x9C, 0x36, 0xB5),
                Self.termColor(0x0C, 0x85, 0x99),
                Self.termColor(0x21, 0x25, 0x29)
            ]
        }

        return [
            Self.termColor(0x1C, 0x21, 0x2B),
            Self.termColor(0xF8, 0x71, 0x71),
            Self.termColor(0x4A, 0xDE, 0x80),
            Self.termColor(0xFB, 0xBF, 0x24),
            Self.termColor(0x60, 0xA5, 0xFA),
            Self.termColor(0xC0, 0x84, 0xFC),
            Self.termColor(0x22, 0xD3, 0xEE),
            Self.termColor(0xD1, 0xD5, 0xDB),
            Self.termColor(0x6B, 0x72, 0x80),
            Self.termColor(0xFC, 0xA5, 0xA5),
            Self.termColor(0x86, 0xEF, 0xAC),
            Self.termColor(0xFD, 0xE6, 0x8A),
            Self.termColor(0x93, 0xC5, 0xFD),
            Self.termColor(0xD8, 0xB4, 0xFE),
            Self.termColor(0x67, 0xE8, 0xF9),
            Self.termColor(0xF9, 0xFA, 0xFB)
        ]
    }

    private static func termColor(_ r: UInt16, _ g: UInt16, _ b: UInt16) -> SwiftTerm.Color {
        SwiftTerm.Color(red: r * 257, green: g * 257, blue: b * 257)
    }
}
