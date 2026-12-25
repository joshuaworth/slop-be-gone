import SwiftUI
import AppKit
import SlopEngine

@main
struct SlopBeGoneApp: App {
    @State private var model = AppModel(options: LaunchOptions(CommandLine.arguments))

    var body: some Scene {
        Window("Slop Be Gone", id: "main") {
            Group {
                if model.options.menuPreview { MenuPreview() } else { ContentView() }
            }
            .environment(model)
            .preferredColorScheme(model.options.scheme)
        }
        .defaultSize(width: 1100, height: 700)
        .windowStyle(.hiddenTitleBar)

        MenuBarExtra {
            MenuPanel().environment(model)
        } label: {
            Image(nsImage: MenuIcon.image(fill: min(1, Double(model.slopBytes) / 20_000_000_000)))
        }
        .menuBarExtraStyle(.window)
    }
}

/// --menu-preview: the menu bar icon (enlarged, at several fill levels) and the panel, in a
/// normal window, so they can be captured without clicking the menu bar.
struct MenuPreview: View {
    var body: some View {
        VStack(spacing: 30) {
            HStack(spacing: 30) {
                ForEach([0.0, 0.3, 0.7, 1.0], id: \.self) { f in
                    Image(nsImage: MenuIcon.image(fill: f)).interpolation(.high).resizable().scaledToFit().frame(height: 108)
                }
                ForEach([0.0, 0.7], id: \.self) { f in Image(nsImage: MenuIcon.image(fill: f)) }
            }
            MenuPanel().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)).shadow(radius: 20)
        }
        .frame(minWidth: 700, minHeight: 620)
    }
}
