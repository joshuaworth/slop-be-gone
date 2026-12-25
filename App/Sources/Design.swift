import SwiftUI
import SlopEngine

// One token block for the whole app. Read these; do not invent parallel values.
// Art direction: the window is a pane of glass the agents have slimed. Slop hangs from the
// top and creeps down over a giant number; one press and a squeegee pulls down the whole
// pane, leaving it spotless, bright and wet, with the freed space written clean on the glass.

enum Palette {
    // Clean glass with daylight behind it (light) or a lit room at night (dark).
    static func glassTop(_ dark: Bool) -> Color { dark ? Color(red: 0.043, green: 0.059, blue: 0.051) : Color(red: 0.957, green: 0.969, blue: 0.933) }
    static func glassBottom(_ dark: Bool) -> Color { dark ? Color(red: 0.086, green: 0.110, blue: 0.094) : Color(red: 0.855, green: 0.898, blue: 0.835) }
    /// The light source behind the glass: a soft bloom, upper right.
    static func bloom(_ dark: Bool) -> Color { dark ? Color(red: 0.45, green: 0.72, blue: 0.58).opacity(0.22) : Color.white.opacity(0.95) }
    /// Type written on the glass.
    static func ink(_ dark: Bool) -> Color { dark ? Color(red: 0.925, green: 0.953, blue: 0.898) : Color(red: 0.063, green: 0.078, blue: 0.055) }
    static func inkSoft(_ dark: Bool) -> Color { ink(dark).opacity(0.62) }

    /// Each kind of slop is its own goo. sRGB 0...1.
    static func gooRGB(_ kind: SlopKind) -> SIMD3<Float> {
        switch kind {
        case .buildOutput, .rustBuild, .swiftBuild, .unityLibrary, .xcodeDerivedData: return SIMD3(0.62, 0.90, 0.20) // slime green
        case .dependencies: return SIMD3(1.00, 0.52, 0.16)  // orange
        case .toolCache: return SIMD3(0.96, 0.76, 0.27)     // amber
        case .simulator: return SIMD3(0.20, 0.82, 0.88)     // cyan
        case .worktree: return SIMD3(0.62, 0.50, 1.00)      // violet
        case .oldSymbols: return SIMD3(1.00, 0.36, 0.62)    // pink
        }
    }
    static func goo(_ kind: SlopKind) -> Color { let c = gooRGB(kind); return Color(red: Double(c.x), green: Double(c.y), blue: Double(c.z)) }
    static let slime = Color(red: 0.62, green: 0.90, blue: 0.20)
    static let slimeDeep = Color(red: 0.29, green: 0.54, blue: 0.09)

    // The squeegee.
    static let rubber = Color(red: 0.07, green: 0.07, blue: 0.075)
    static let channel = Color(red: 0.78, green: 0.80, blue: 0.79)   // aluminium
    static let grip = Color(red: 0.62, green: 0.90, blue: 0.20)

    // The receipt.
    static let paper = Color(red: 0.980, green: 0.972, blue: 0.945)
    static let paperInk = Color(red: 0.10, green: 0.10, blue: 0.09)
    static let stamp = Color(red: 0.82, green: 0.16, blue: 0.12)

    /// Groups kinds the way people think about them.
    static func family(_ kind: SlopKind) -> String {
        switch kind {
        case .buildOutput, .rustBuild, .swiftBuild, .unityLibrary, .xcodeDerivedData: return "Build leftovers"
        case .dependencies: return "Old package installs"
        case .toolCache: return "Download caches"
        case .simulator: return "Stock simulators"
        case .worktree: return "Abandoned checkouts"
        case .oldSymbols: return "Old crash symbols"
        }
    }
}

enum Motion {
    /// Things have mass: fast out, slow settle.
    static let settle = Animation.spring(response: 0.55, dampingFraction: 0.78)
    static let snap = Animation.spring(response: 0.28, dampingFraction: 0.7)
    static let heavy = Animation.spring(response: 0.9, dampingFraction: 0.86)
    /// Squeegee: lift off the sill and fly to the top of the pane.
    static let liftSeconds = 0.55
    /// The pull never finishes faster than this, however fast the files go.
    static let minPullSeconds = 2.4
    /// Slop pouring in after a scan.
    static let pourSeconds = 1.6
}

enum Typo {
    /// The display face: fat and soft, like the goo. Bundled (SIL OFL).
    static func display(_ size: CGFloat) -> Font { .custom("BagelFatOne-Regular", fixedSize: size) }
    static func text(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight) }
    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight, design: .monospaced) }
}

enum Layout {
    /// The window sill at the bottom: the squeegee rests here and goo falls into its gutter.
    static let sill: CGFloat = 84
    static let margin: CGFloat = 44
}
