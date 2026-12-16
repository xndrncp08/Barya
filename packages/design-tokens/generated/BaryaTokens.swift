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
    static let void = Color(uiColor: rgb(0x08090A))
    static let carbon = Color(uiColor: rgb(0x101214))
    static let graphite = Color(uiColor: rgb(0x181B1E))
    static let porcelain = Color(uiColor: rgb(0xF5F6F7))

    static let canvas = adaptive(0xF5F6F7, 0x08090A)
    static let surface = adaptive(0xFFFFFF, 0x101214)
    static let surfaceRaised = adaptive(0xEEF0F2, 0x181B1E)
    static let border = adaptive(0xD9DDE1, 0x2A2E32)
    static let text = adaptive(0x101214, 0xF2F4F5)
    static let muted = adaptive(0x525A62, 0xA0A6AD)
    static let instrument = adaptive(0x56606A, 0x858D95)
    static let primary = adaptive(0x101214, 0xC7EF59)
    static let onPrimary = adaptive(0xF5F6F7, 0x08090A)
    static let accent = adaptive(0xC7EF59, 0xC7EF59)
    static let onAccent = adaptive(0x101214, 0x08090A)
    static let positive = adaptive(0x11734A, 0x5FD3A0)
    static let negative = adaptive(0xB3261E, 0xFF7A6B)
    static let pending = adaptive(0x8A5A00, 0xF2C14E)
    static let warning = adaptive(0x8A5A00, 0xF2C14E)
    static let hypothetical = adaptive(0x2D5FB3, 0x8FB8FF)
    static let focus = adaptive(0x4A6400, 0xC7EF59)
    static let chartIncome = adaptive(0x11734A, 0x5FD3A0)
    static let chartExpense = adaptive(0xB3261E, 0xFF7A6B)
    static let chartProjection = adaptive(0x525A62, 0xA0A6AD)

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
