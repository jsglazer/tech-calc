import SwiftUI
import TechCalcCore
import TechCalcUI

/// The macOS shell. It wires the model and hosts the shared screen; it contains no logic.
@main
struct TechCalcMacApp: App {
    /// One calculator for the whole app: the menu bar acts on it, and every window shows it.
    @State private var model = CalculatorModel.makeDefault()

    var body: some Scene {
        WindowGroup {
            CalculatorScreen(model: model)
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 720, height: 780)
        .commands {
            // Lands in the View menu, above the sidebar and full-screen items.
            CommandGroup(before: .sidebar) {
                Picker("Theme", selection: $model.theme) {
                    ForEach(AppTheme.allCases) { Text($0.displayName).tag($0) }
                }
                Divider()
            }
        }
    }
}
