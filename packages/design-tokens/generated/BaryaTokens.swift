// Generated from tokens.json
import SwiftUI
import UIKit

// Colors are immutable and Sendable, so views rendered off the main actor can read them.
nonisolated enum BaryaTokens {
    static let forest = Color(uiColor: rgb(0x123628))
    static let deepJade = Color(uiColor: rgb(0x202A26))
    static let citron = Color(uiColor: rgb(0xC7EF59))
    static let parchment = Color(uiColor: rgb(0xE9E4D5))
    static let copper = Color(uiColor: rgb(0xBF8652))
    static let obsidian = Color(uiColor: rgb(0x101713))

    static let canvas = adaptive(0xF5F1E6, 0x101713)
    static let surface = adaptive(0xFCFAF3, 0x18221B)
    static let surfaceRaised = adaptive(0xEFEBDF, 0x202A26)
    static let border = adaptive(0xD9D3C4, 0x3C4E40)
    static let text = adaptive(0x142D21, 0xF4EFDF)
    static let muted = adaptive(0x4F5D52, 0xB6C2B4)
    static let primary = adaptive(0x123628, 0xC7EF59)
    static let onPrimary = adaptive(0xF7F1DF, 0x123628)
    static let accent = adaptive(0xC7EF59, 0xC7EF59)
    static let onAccent = adaptive(0x123628, 0x123628)
    static let positive = adaptive(0x286143, 0x9FDA93)
    static let negative = adaptive(0x963C33, 0xF29A8C)
    static let pending = adaptive(0x765023, 0xE9BE81)
    static let focus = adaptive(0x386443, 0xC7EF59)
    static let chartIncome = adaptive(0x41734C, 0xA9D681)
    static let chartExpense = adaptive(0x9B483C, 0xEF9D89)
    static let chartProjection = adaptive(0x85623C, 0xD5A272)

    private static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            rgb(traits.userInterfaceStyle == .dark ? dark : light)
        })
    }

    private static func rgb(_ value: UInt32) -> UIColor {
        UIColor(
            red: CGFloat((value >> 16) & 0xff) / 255,
            green: CGFloat((value >> 8) & 0xff) / 255,
            blue: CGFloat(value & 0xff) / 255,
            alpha: 1
        )
    }
}
