// SPDX-License-Identifier: Apache-2.0
import SwiftUI

@main
struct CalculatorApp: App {
    @StateObject private var model = CalculatorModel()

    var body: some Scene {
        WindowGroup {
            CalculatorView(model: model)
        }
    }
}
