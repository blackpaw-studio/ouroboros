// SPDX-License-Identifier: Apache-2.0
import SwiftUI

/// A card that shows a saved count and adds one on each tap.
struct CounterCard: View {
    @Binding var count: Int

    var body: some View {
        VStack(spacing: 16) {
            Text("\(count)")
                .font(.system(size: 64, weight: .bold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText())
                .foregroundStyle(Theme.accent)
            Text(count == 1 ? "tap" : "taps")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
            Button {
                withAnimation(.snappy) { count += 1 }
            } label: {
                Label("Add one", systemImage: "plus")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.accent)
            .controlSize(.large)
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous))
        .shadow(color: .black.opacity(0.06), radius: 12, y: 4)
    }
}
