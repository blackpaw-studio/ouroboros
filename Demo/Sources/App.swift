// SPDX-License-Identifier: Apache-2.0
import Ouroboros
import SwiftUI

/// The app's entry point. It stays compiled into the app: the agent edits the other files, and every edit replaces
/// `ContentView` on screen.
@main
struct OuroborosDemoApp: App {
    var body: some Scene {
        WindowGroup {
            Ouroboros(urlScheme: "ouroborosdemo") { ContentView() }
        }
    }
}
