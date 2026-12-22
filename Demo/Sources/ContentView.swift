// SPDX-License-Identifier: Apache-2.0
import SwiftUI

/// The app's root view. The agent edits it on the phone; `ContentView()` must keep working with no arguments.
struct ContentView: View {
    /// Saved across edits and launches.
    @AppStorage("tapCount") private var tapCount = 0

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 28) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Ouroboros Demo")
                        .font(Theme.titleFont)
                        .foregroundStyle(Theme.title)
                    Text("Tap the wand and ask for a change. This screen is rebuilt on your iPhone.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                CounterCard(count: $tapCount)
                Spacer()
            }
            .padding(24)
        }
    }
}
